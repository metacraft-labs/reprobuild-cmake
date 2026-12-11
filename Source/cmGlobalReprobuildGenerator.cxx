/* Distributed under the OSI-approved BSD 3-Clause License.  See accompanying
   file LICENSE.rst or https://cmake.org/licensing for details.  */

#include "cmGlobalReprobuildGenerator.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <deque>
#include <functional>
#include <iostream>
#include <map>
#include <set>
#include <sstream>
#include <tuple>
#include <utility>
#include <vector>

#include <cm/memory>
#include <cmext/algorithm>

#include <cm3p/json/value.h>
#include <cm3p/json/writer.h>

#include "cmsys/Directory.hxx"
#include "cmsys/FStream.hxx"

#include "cmComputeLinkInformation.h"
#include "cmCryptoHash.h"
#include "cmCustomCommand.h"
#include "cmCustomCommandGenerator.h"
#include "cmDocumentationEntry.h"
#include "cmDyndepCollation.h"
#include "cmFileSetMetadata.h"
#include "cmGeneratedFileStream.h"
#include "cmGeneratorExpression.h"
#include "cmGeneratorFileSet.h"
#include "cmGeneratorFileSets.h"
#include "cmGeneratorTarget.h"
#include "cmGlobalGeneratorFactory.h"
#include "cmImportedCxxModuleInfo.h"
#include "cmLinkLineComputer.h"
#include "cmLinkLineDeviceComputer.h"
#include "cmList.h"
#include "cmLocalGenerator.h"
#include "cmLocalReprobuildGenerator.h"
#include "cmMakefile.h"
#include "cmOutputConverter.h"
#include "cmPolicies.h"
#include "cmSourceFile.h"
#include "cmState.h"
#include "cmStateTypes.h"
#include "cmStringAlgorithms.h"
#include "cmSystemTools.h"
#include "cmTarget.h"
#include "cmValue.h"
#include "cmake.h"

namespace {
std::string ReprobuildEscape(std::string const& value)
{
  std::string out;
  out.reserve(value.size() + 8);
  out.push_back('"');
  for (char ch : value) {
    switch (ch) {
      case '\\':
        out += "\\\\";
        break;
      case '"':
        out += "\\\"";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        out.push_back(ch);
        break;
    }
  }
  out.push_back('"');
  return out;
}

std::string ReprobuildJsonEscape(std::string const& value)
{
  std::string out;
  out.reserve(value.size() + 8);
  out.push_back('"');
  for (unsigned char ch : value) {
    switch (ch) {
      case '\\':
        out += "\\\\";
        break;
      case '"':
        out += "\\\"";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (ch < 0x20) {
          out += "\\u00";
          static char const hex[] = "0123456789abcdef";
          out.push_back(hex[(ch >> 4) & 0xf]);
          out.push_back(hex[ch & 0xf]);
        } else {
          out.push_back(static_cast<char>(ch));
        }
        break;
    }
  }
  out.push_back('"');
  return out;
}

std::string ReprobuildSafeId(std::string value);

// Canonicalise CMake TryCompile ephemeral tokens out of any string that
// downstream code is going to hash. CMake mints a fresh `cmTC_<hex>` target
// name for each try_compile() invocation; without canonicalisation, two
// projects asking the same CMake check (e.g. CheckIncludeFile sys/types.h)
// produce action ids and commandStats ids that differ only in that hex
// suffix, defeating the action cache.
//
// We rewrite every `cmTC_<hex>` token to a fixed `cmTC_tryCompile` token.
// The hex suffix is exactly 24 lowercase hex chars in practice (libcmake's
// `cmSystemTools::RandomSeed`-derived id, see cmCoreTryCompile.cxx) but we
// accept any non-empty run of [0-9a-fA-F] for forward-compatibility. We
// stop at the first non-hex character so adjacent non-hex text (e.g. a
// `.dir/` or `.exe` suffix) is preserved verbatim.
//
// Per Provider-Compile-Tiering.md §"Cache Scope" Phase 1 fingerprint
// canonicalisation requirements.
std::string ReprobuildCanonicaliseTryCompileTokens(std::string const& input)
{
  std::string out;
  out.reserve(input.size());
  std::size_t i = 0;
  while (i < input.size()) {
    // Look for the literal "cmTC_" sentinel and verify a non-empty hex
    // suffix follows. The sentinel itself is preserved; the hex run is
    // replaced with the canonical "tryCompile".
    if (i + 5 <= input.size() && input.compare(i, 5, "cmTC_") == 0) {
      std::size_t hexStart = i + 5;
      std::size_t j = hexStart;
      while (j < input.size()) {
        char c = input[j];
        bool isHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
          (c >= 'A' && c <= 'F');
        if (!isHex) {
          break;
        }
        ++j;
      }
      // Real cmTC ids are >= 8 hex chars in modern CMake; insist on >= 4 to
      // avoid spurious matches against e.g. "cmTC_abc.cmake" where the tail
      // is an alphabetic identifier.
      if (j - hexStart >= 4) {
        out.append("cmTC_tryCompile");
        i = j;
        continue;
      }
    }
    out.push_back(input[i]);
    ++i;
  }
  return out;
}

// Returns the user-level reprobuild store root that hosts cross-project
// content-addressed assets (action cache, CAS, and our TryCompile source
// mirror). Mirrors the engine's resolveActionCacheRoot precedence
// (Cache-Scope.milestones §"Cache-root split"):
//   1. ${REPROBUILD_STORE_ROOT}
//   2. ${REPRO_STORE_ROOT} (compat alias)
//   3. Platform default
//      - Windows: %LOCALAPPDATA%\repro
//      - macOS:   $HOME/Library/Caches/repro
//      - Linux:   $XDG_CACHE_HOME/repro, else $HOME/.cache/repro
// Returns empty string if none can be resolved (e.g. no HOME) — callers
// must treat that as "no shared store available" and fall back to per-project
// paths rather than synthesizing one.
std::string ReprobuildSharedStoreRoot()
{
  if (cm::optional<std::string> v =
        cmSystemTools::GetEnvVar("REPROBUILD_STORE_ROOT")) {
    if (!v->empty()) {
      return *v;
    }
  }
  if (cm::optional<std::string> v =
        cmSystemTools::GetEnvVar("REPRO_STORE_ROOT")) {
    if (!v->empty()) {
      return *v;
    }
  }
#ifdef _WIN32
  if (cm::optional<std::string> v = cmSystemTools::GetEnvVar("LOCALAPPDATA")) {
    if (!v->empty()) {
      return cmStrCat(*v, "\\repro");
    }
  }
  return std::string();
#elif defined(__APPLE__)
  if (cm::optional<std::string> v = cmSystemTools::GetEnvVar("HOME")) {
    if (!v->empty()) {
      return cmStrCat(*v, "/Library/Caches/repro");
    }
  }
  return std::string();
#else
  if (cm::optional<std::string> v =
        cmSystemTools::GetEnvVar("XDG_CACHE_HOME")) {
    if (!v->empty()) {
      return cmStrCat(*v, "/repro");
    }
  }
  if (cm::optional<std::string> v = cmSystemTools::GetEnvVar("HOME")) {
    if (!v->empty()) {
      return cmStrCat(*v, "/.cache/repro");
    }
  }
  return std::string();
#endif
}

// Whether a TryCompile source may be compiled from a copy in the store's
// canonical-source directory (below) without changing what the compiler
// sees. A copy differs from the original only in the directory it sits in,
// and that directory is where the compiler looks first for a quoted
// #include (likewise a Fortran INCLUDE line or an assembler .include). So a
// copy is only equivalent when the source refers to nothing beside it:
//
//  - Only sources the try_compile wrote into its own binary (scratch) dir are
//    candidates: SOURCE_FROM_CONTENT / _VAR / _FILE, which is how every
//    CMake check module hands over its generated probe. Theirs is the only
//    path that changes with each configure. A source given by path keeps it:
//    ${CMAKE_ROOT}/Modules/CMakeCCompilerABI.c already has the same path in
//    every project configured by this CMake, and it includes
//    CMakeCompilerABI.h from its own directory -- copying it alone made the
//    compiler ABI probe fail on every configure, leaving CMAKE_SIZEOF_VOID_P
//    and the implicit include/link directories unset. The same goes for a
//    source in a project's tree or a project-mode try_compile.
//  - A scratch source that mentions the name of anything else in the scratch
//    dir is not staged either: one try_compile can write several sources
//    there, and one may include another. The test is a plain, case-folded
//    substring match on the file's bytes, so it holds for every language and
//    errs only towards compiling the source where it is.
bool ReprobuildTryCompileSourceIsRelocatable(std::string const& sourcePath,
                                             std::string const& scratchDir)
{
  std::string const sourceDir = cmSystemTools::GetFilenamePath(sourcePath);
  if (scratchDir.empty() ||
      !cmSystemTools::ComparePath(sourceDir, scratchDir)) {
    return false;
  }
  cmsys::ifstream in(sourcePath.c_str(), std::ios::in | std::ios::binary);
  if (!in) {
    return false;
  }
  std::ostringstream contentStream;
  contentStream << in.rdbuf();
  std::string const content = cmSystemTools::LowerCase(contentStream.str());
  std::string const sourceName =
    cmSystemTools::LowerCase(cmSystemTools::GetFilenameName(sourcePath));
  cmsys::Directory dir;
  if (!dir.Load(sourceDir)) {
    return false;
  }
  for (unsigned long i = 0; i < dir.GetNumberOfFiles(); ++i) {
    std::string const name = cmSystemTools::LowerCase(dir.GetFile(i));
    if (name == "." || name == ".." || name == sourceName) {
      continue;
    }
    if (content.find(name) != std::string::npos) {
      return false;
    }
  }
  return true;
}

// Stage a TryCompile test source through a content-addressed canonical
// location under the user-level reprobuild store so two projects asking the
// same CMake check probe (e.g. check_include_file(sys/types.h)) emit
// byte-identical compile-action input paths. The Reprobuild engine's strong
// fingerprint hashes input.path + content; per-project scratch paths defeat
// cross-project reuse even when the content is identical, so re-routing the
// path through a single content-addressed location is what makes a second
// project's identical probe actually hit the action cache.
//
// Failure modes (store root missing, source unreadable, copy fails) silently
// fall back to the original per-project path — the canonical-source step is
// a pure optimization, never load-bearing.
//
// Per Cache-Scope.milestones §"Cross-project reuse: canonical source path"
// and Provider-Compile-Tiering.md §"Cache Scope".
std::string ReprobuildCanonicaliseTryCompileSourcePath(
  std::string const& originalPath)
{
  if (originalPath.empty() || !cmSystemTools::FileExists(originalPath, true)) {
    return originalPath;
  }
  std::string const storeRoot = ReprobuildSharedStoreRoot();
  if (storeRoot.empty()) {
    return originalPath;
  }
  cmCryptoHash hash(cmCryptoHash::AlgoSHA256);
  std::string const digest = hash.HashFile(originalPath);
  if (digest.empty()) {
    return originalPath;
  }
  // 128 bits of digest is ample collision resistance for a user-local cache
  // and keeps the resulting path short — relevant on Windows where the
  // compiler still has to spell the path on its command line.
  std::string const shortDigest = digest.substr(0, 32);
  std::string const baseName = cmSystemTools::GetFilenameName(originalPath);
  std::string const canonicalDir =
    cmStrCat(storeRoot, "/cmake-trycompile-sources/", shortDigest);
  std::string const canonicalPath = cmStrCat(canonicalDir, "/", baseName);
  if (cmSystemTools::FileExists(canonicalPath, true)) {
    return canonicalPath;
  }
  if (!cmSystemTools::MakeDirectory(canonicalDir)) {
    return originalPath;
  }
  // CopyFileIfDifferent is idempotent and tolerant of two concurrent CMake
  // processes staging the same probe source at the same time — both writers
  // produce byte-identical destinations.
  if (!cmSystemTools::CopyFileIfDifferent(originalPath, canonicalPath)) {
    return originalPath;
  }
  return canonicalPath;
}

// Encodes the Tier 2a TryCompile metadata envelope written next to
// reprobuild.nim in each try_compile() scratch dir. The byte layout must
// stay in lockstep with the Nim decoder in
// ``libs/repro_cmake_trycompile/src/repro_cmake_trycompile.nim``.
//
// Format (little-endian, length-prefixed):
//   magic        "RBCT"
//   version      u16  (= 5, or 6 for a relocatable try_compile project)
//   payloadLen   u32
//   payload {
//     usedTools  : string-seq
//     pools      : u32 count + each (name: string, capacity: u32)
//     actions    : u32 count + each TryCompileAction
//     targetName : string
//     targetActionIds : string-seq
//     -- v2+ appends further fields; see the Nim decoder for the
//        version-gated tail (v3 adds the cross-config target model).
//   }
//
// The version is a HARD GATE, not a hint: the decoder rejects anything
// above ``TryCompileMetadataVersion`` outright (currently 6, accepting
// 1-6). A `repro` older than the envelope this generator writes fails
// the configure with "unsupported trycompile.rbsz version", so the two
// sides must be bumped together.
//
// TryCompileAction matches the Nim decoder's struct field-for-field.
namespace ReprobuildTryCompileEnvelope {

void AppendU16Le(std::string& out, std::uint16_t v)
{
  out.push_back(static_cast<char>(v & 0xff));
  out.push_back(static_cast<char>((v >> 8) & 0xff));
}

void AppendU32Le(std::string& out, std::uint32_t v)
{
  out.push_back(static_cast<char>(v & 0xff));
  out.push_back(static_cast<char>((v >> 8) & 0xff));
  out.push_back(static_cast<char>((v >> 16) & 0xff));
  out.push_back(static_cast<char>((v >> 24) & 0xff));
}

void AppendString(std::string& out, std::string const& s)
{
  AppendU32Le(out, static_cast<std::uint32_t>(s.size()));
  out.append(s);
}

void AppendStringSeq(std::string& out, std::vector<std::string> const& items)
{
  AppendU32Le(out, static_cast<std::uint32_t>(items.size()));
  for (auto const& s : items) {
    AppendString(out, s);
  }
}

void AppendBool(std::string& out, bool v)
{
  out.push_back(static_cast<char>(v ? 1 : 0));
}

} // namespace ReprobuildTryCompileEnvelope

std::string ReprobuildSafeId(std::string value)
{
  // Canonicalise CMake TryCompile random tokens BEFORE the [^A-Za-z0-9_.-]
  // replacement. The canonicalisation walks the literal "cmTC_<hex>"
  // substrings; doing it before character normalization keeps the match
  // logic free of post-replacement quirks. Non-TryCompile inputs are
  // unchanged because they do not contain the sentinel + hex suffix
  // pattern.
  value = ReprobuildCanonicaliseTryCompileTokens(value);
  for (char& ch : value) {
    unsigned char uch = static_cast<unsigned char>(ch);
    if (!std::isalnum(uch) && ch != '_' && ch != '-' && ch != '.') {
      ch = '_';
    }
  }
  if (value.empty()) {
    value = "action";
  }
  return value;
}

std::string ReprobuildCommandStatsId(std::string const& id)
{
  constexpr std::size_t maxCommandStatsIdBytes = 64;
  // The commandStats id is also user-visible bench stats output. Canonicalise
  // the TryCompile random suffix on the way in so two probes for the same
  // CMake check aggregate into one metric line. Since `id` typically comes
  // from ReprobuildSafeId() it is already canonicalised, but defend against
  // callers that compose ids out of band.
  std::string canonical = ReprobuildCanonicaliseTryCompileTokens(id);
  if (canonical.size() <= maxCommandStatsIdBytes) {
    return canonical;
  }
  cmCryptoHash hash(cmCryptoHash::AlgoSHA256);
  std::string const suffix = hash.HashString(canonical).substr(0, 16);
  return cmStrCat(
    canonical.substr(0, maxCommandStatsIdBytes - suffix.size() - 1), "-",
    suffix);
}

std::string ReprobuildRspQuote(std::string const& value)
{
  if (value.empty()) {
    return "\"\"";
  }
  bool needsQuotes = false;
  for (char ch : value) {
    // GCC's response-file reader takes `'` as a quote too; inside the
    // double quotes written below it is literal.
    if (std::isspace(static_cast<unsigned char>(ch)) || ch == '"' ||
        ch == '\\' || ch == '\'') {
      needsQuotes = true;
      break;
    }
  }
  if (!needsQuotes) {
    return value;
  }
  std::string out = "\"";
  for (char ch : value) {
    if (ch == '"' || ch == '\\') {
      out.push_back('\\');
    }
    out.push_back(ch);
  }
  out.push_back('"');
  return out;
}

// Quotes one response-file argument for a program that reads its response
// file with the Windows command-line rules (link.exe, lld-link, lib.exe,
// llvm-lib, clang-cl): a backslash is literal unless it precedes a double
// quote.
std::string ReprobuildRspQuoteWindows(std::string const& value)
{
  if (value.empty()) {
    return "\"\"";
  }
  if (value.find_first_of(" \t\r\n\"") == std::string::npos) {
    return value;
  }
  std::string out = "\"";
  std::size_t backslashes = 0;
  for (char ch : value) {
    if (ch == '\\') {
      ++backslashes;
    } else if (ch == '"') {
      out.append(backslashes + 1, '\\');
      backslashes = 0;
    } else {
      backslashes = 0;
    }
    out.push_back(ch);
  }
  out.append(backslashes, '\\');
  out.push_back('"');
  return out;
}

// Quotes one response-file argument for ispc, whose reader (ArgFactory in
// ispc's src/args.cpp) toggles a quoted run at each `"` or `'` and takes a
// backslash literally everywhere, so no character can be escaped. An
// argument is written in single quotes, and an apostrophe in it closes them
// and is written as `"'"`.
std::string ReprobuildRspQuoteIspc(std::string const& value)
{
  if (value.empty()) {
    return "''";
  }
  if (value.find_first_of(" \t\r\n\v\f\"'") == std::string::npos) {
    return value;
  }
  std::string out = "'";
  for (char ch : value) {
    if (ch == '\'') {
      out += "'\"'\"'";
    } else {
      out.push_back(ch);
    }
  }
  out.push_back('\'');
  return out;
}

// The headers ispc writes beside the `-h` header when it compiles for more
// than one target: one per ISA, named by inserting `_<isa>` before the last
// extension of the header's file name, as it names the per-target objects
// (`-h kernel_ispc.h` gives `kernel_ispc_sse2.h`, `kernel_ispc_sse4.h`).
// `isaSuffixes` are the strings `detail::ComputeISPCObjectSuffixes` returns,
// which are the ISA names ispc uses for both. ispc
// (`lGetTargetFileName` in its src/module.cpp) inserts before the last `.` of
// the whole path it was given and appends when there is none. Only the file
// name is considered here, which differs from ispc only for an extensionless
// header in a directory whose name has a `.`, such as CMake's object
// directory; ispc then names a directory that does not exist and the compile
// fails, so there is no file to declare.
std::vector<std::string> ReprobuildISPCPerTargetHeaders(
  std::string const& headerPath, std::vector<std::string> const& isaSuffixes)
{
  std::string::size_type const nameStart = headerPath.find_last_of('/');
  std::string::size_type const dot = headerPath.rfind('.');
  bool const hasExtension = dot != std::string::npos &&
    (nameStart == std::string::npos || dot > nameStart);
  std::string const stem =
    hasExtension ? headerPath.substr(0, dot) : headerPath;
  std::string const extension =
    hasExtension ? headerPath.substr(dot) : std::string();
  std::vector<std::string> headers;
  headers.reserve(isaSuffixes.size());
  for (std::string const& isa : isaSuffixes) {
    headers.push_back(cmStrCat(stem, '_', isa, extension));
  }
  return headers;
}

// How the program that reads a response file splits it into arguments.
enum class ReprobuildRspQuoting
{
  // GCC's reader (libiberty's expandargv), which Clang's GNU-frontend
  // driver and swiftc share: `"` and `'` quote and a backslash escapes the
  // next character.
  Gnu,
  // nvcc's `--options-file` (measured, nvcc 12.9). Its reader splits the
  // file at whitespace outside double quotes and takes a backslash as an
  // escape, so an argument written by GCC's rules reaches nvcc as it would
  // from the command line, as long as it holds no double quote. A `"` in an
  // argument is then read again, by rules that depend on the option it
  // belongs to. `-DV="x"` on the command line defines V as `"x"`; written
  // by GCC's rules (`"-DV=\"x\""`) it defines V as `x`. The spelling that
  // gives `-D` and `-Xcompiler` what their command line gives them
  // (`-DV=\\\"x\\\"`) gives an `-o` value `a"b"c` as `a\b\c`, and none
  // found gives `-o` a double quote. No spelling gives nvcc every such
  // argument as its command line does, so a line holding one keeps its full
  // length (ReprobuildRspCanCarry). CMake's Ninja generator avoids the
  // question by putting only includes, libraries and objects in nvcc's file
  // (CMAKE_CUDA_USE_RESPONSE_FILE_FOR_*, NVIDIA.cmake).
  Nvcc,
  // The Windows command-line rules: link.exe, lld-link, lib.exe and
  // llvm-lib.
  Windows,
  // The Windows command-line rules, read by a compiler driver with the MSVC
  // frontend (clang-cl). Such a driver also marks the end of each line of a
  // response file, so an option and its value (`-o <obj>`) must share one:
  // the file is written as a single line, as the command line would be. See
  // `MarkEOLs` in clang's tools/driver/driver.cpp.
  WindowsDriver,
  // ispc: see ReprobuildRspQuoteIspc.
  Ispc,
};

// True when a response file read by `quoting`'s rules can give its program
// `arg` exactly as the command line does. Only nvcc's reader has arguments
// it cannot be given (see ReprobuildRspQuoting::Nvcc).
bool ReprobuildRspCanCarry(ReprobuildRspQuoting quoting,
                           std::string const& arg)
{
  return quoting != ReprobuildRspQuoting::Nvcc ||
    arg.find('"') == std::string::npos;
}

bool ReprobuildWriteResponseFile(std::string const& path,
                                 std::vector<std::string> const& args,
                                 ReprobuildRspQuoting quoting)
{
  cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(path));
  cmsys::ofstream out(path.c_str());
  if (!out) {
    return false;
  }
  bool const singleLine = quoting == ReprobuildRspQuoting::WindowsDriver;
  bool first = true;
  for (std::string const& arg : args) {
    if (singleLine && !first) {
      out << ' ';
    }
    first = false;
    switch (quoting) {
      case ReprobuildRspQuoting::Gnu:
      case ReprobuildRspQuoting::Nvcc:
        out << ReprobuildRspQuote(arg);
        break;
      case ReprobuildRspQuoting::Windows:
      case ReprobuildRspQuoting::WindowsDriver:
        out << ReprobuildRspQuoteWindows(arg);
        break;
      case ReprobuildRspQuoting::Ispc:
        out << ReprobuildRspQuoteIspc(arg);
        break;
    }
    if (!singleLine) {
      out << "\n";
    }
  }
  if (singleLine) {
    out << "\n";
  }
  return true;
}

std::string ReprobuildNimIdent(std::string const& prefix, std::size_t index,
                               std::string const& value)
{
  std::string out = cmStrCat(prefix, index);
  bool pendingSeparator = true;
  for (char ch : value) {
    unsigned char uch = static_cast<unsigned char>(ch);
    if (std::isalnum(uch)) {
      if (pendingSeparator && out.back() != '_') {
        out.push_back('_');
      }
      out.push_back(ch);
      pendingSeparator = false;
    } else {
      pendingSeparator = true;
    }
  }
  while (!out.empty() && out.back() == '_') {
    out.pop_back();
  }
  return out;
}

void ReprobuildWriteStringArray(cmsys::ofstream& out,
                                std::vector<std::string> const& values)
{
  out << "@[";
  char const* sep = "";
  for (std::string const& value : values) {
    out << sep << ReprobuildEscape(value);
    sep = ", ";
  }
  out << "]";
}

std::string ReprobuildRelativeTo(std::string const& root,
                                 std::string const& path)
{
  std::string normalizedRoot = cmSystemTools::CollapseFullPath(root);
  std::string normalizedPath = cmSystemTools::CollapseFullPath(path);
  std::string prefix = normalizedRoot;
  if (!cmHasSuffix(prefix, "/")) {
    prefix += "/";
  }
  if (normalizedPath == normalizedRoot) {
    return ".";
  }
  if (normalizedPath.rfind(prefix, 0) == 0) {
    return normalizedPath.substr(prefix.size());
  }
  return normalizedPath;
}

// The path a Fortran source is preprocessed to, which its compile then
// reads. It is named as the Ninja generator names it
// (cmNinjaTargetGenerator::GetPreprocessedFilePath): the object path with
// its object extension replaced by `-pp.<source extension>`, so that the
// compiler, which picks the language from the extension, reads it as
// Fortran in the source's own form (fixed or free). An extension beginning
// with `F` is lowered and `.fpp` becomes `.f`, because some compilers
// preprocess a file so named, and this one is already preprocessed.
// (`<obj>.ddi.i`, the name this generator used before, is preprocessed C to
// gfortran.)
std::string ReprobuildFortranPreprocessedPath(std::string const& objRel,
                                              std::string const& objName,
                                              std::string const& objExt,
                                              std::string const& sourceExt)
{
  std::string ppExt = sourceExt;
  if (cmHasPrefix(ppExt, 'F')) {
    ppExt = cmSystemTools::LowerCase(ppExt);
  }
  if (ppExt == "fpp") {
    ppExt = "f";
  }
  // objRel ends with objName (it is the object directory, made relative to
  // the build directory, followed by the object name); strip the object
  // extension where the name carries it.
  std::string stem = objRel;
  if (!objExt.empty() && cmHasSuffix(objName, objExt) &&
      cmHasSuffix(stem, objExt)) {
    stem.resize(stem.size() - objExt.size());
  }
  return cmStrCat(stem, "-pp.", ppExt);
}

void ReprobuildAppendParsed(std::vector<std::string>& out,
                            std::string const& flags)
{
  if (flags.empty()) {
    return;
  }
  std::vector<std::string> parsed;
#ifdef _WIN32
  cmSystemTools::ParseWindowsCommandLine(flags.c_str(), parsed);
#else
  cmSystemTools::ParseUnixCommandLine(flags.c_str(), parsed);
#endif
  cm::append(out, parsed);
}

std::string ReprobuildCompilerVar(std::string const& lang)
{
  return cmStrCat("CMAKE_", lang, "_COMPILER");
}

// ---------------------------------------------------------------------------
// The DECLARED action `PATH`.
//
// Every build edge this generator emits used to run with the developer's
// login `PATH`, inherited. Reprobuild's own census on the zlib benchmark
// read `PATH: 0 hermetic (keyed by value), 37 inherited (passthrough)` --
// 37 of 37. Three things follow from that, worst first:
//
//   1. REPRODUCIBILITY. Two developers with different login `PATH`s record
//      different input sets for the same action, so the same source tree
//      produces different cache keys and no entry is ever shared. That is
//      the property Reprobuild exists to provide.
//   2. COST. The search space is the developer's, not the project's. One
//      stale entry (`/home/zahary/.pixi/bin`, under the macOS autofs
//      `/home` map) cost ~14 ms per no-op build, 27% of the measured
//      parity gap against Ninja -- because `clang` probes every `PATH`
//      entry for its linker driver `arm64-apple-darwin-ld` and every miss
//      is recorded as an observed input of `link-*`. Ninja pays none of
//      it: it records the files it USED, not the ones it searched.
//   3. CORRECTNESS. An action's search space depends on who ran it, so a
//      build can succeed for one developer and fail for another on `PATH`
//      ordering alone.
//
// The value below is DERIVED FROM WHAT CMAKE ALREADY RESOLVED -- the
// compiler for each enabled language and the binutils family CMake found
// during `CMakeFindBinUtils`, then the program directories those tools name
// when they are wrapper scripts (`ReprobuildAddScriptToolDirs`) -- rather
// than invented. `cmake` itself is on
// it because custom commands routinely call `${CMAKE_COMMAND} -E`, and the
// generator's own wrapper directory is on it because that is where the
// `*.repro-tool-profile` sidecars the engine resolves live.
//
// WHAT HAPPENS WHEN A TOOL IS NOT ON IT: the spawn fails loudly, and in
// no case does it fall back to the ambient `PATH`. The no-fallback half is
// the load-bearing one and it is verified two ways --
// `prependPathDirsToArgvEnv` reads `if pathSeen: pathValue else:
// getEnv("PATH")`, so a declaration sets `pathSeen` and the host value is
// never read; and `launchChildEnv`'s passthrough block skips every name
// the action declares. A fallback would defeat the whole point, because it
// would be exactly the unkeyed channel this closes.
//
// AN EARLIER REVISION OF THIS COMMENT CLAIMED A MEASURED DIAGNOSTIC HERE
// (a `posix_spawn failed` / `dsymutil command failed` pair, from limiting
// `PATH` to the clang wrapper directory alone). IT DOES NOT REPRODUCE, and
// the reason is worth keeping: the engine prepends the tool directories the
// solved graph resolved at launch time, on top of whatever this value
// declares, so narrowing this value alone does not narrow what the child
// actually searches. Measured under that configuration the link SUCCEEDS
// and probes exactly three directories -- this one plus two graph-resolved
// ones -- and nothing from the caller's `PATH`.
//
// So do not treat this value as the child's whole search path, and do not
// reintroduce a "measured" failure example without re-running it: the one
// that was here read as evidence and was not.
//
// ESCAPE HATCHES, all opt-in, all read from the cache/`CMakeLists.txt`:
//
//   REPROBUILD_CMAKE_ACTION_PATH        replace the derived value outright
//   REPROBUILD_CMAKE_ACTION_PATH_EXTRA  append directories to it
//   REPROBUILD_CMAKE_INHERIT_PATH       declare nothing (pre-change
//                                       behavior: actions inherit and say
//                                       so via passthrough)
//
// Opting out is VISIBLE rather than silent: it puts the project back in
// the `inherited (passthrough)` column of the build header's env census,
// which is the same line that made this defect findable in the first
// place.
char const ReprobuildActionPathVar[] = "REPROBUILD_CMAKE_ACTION_PATH";
char const ReprobuildActionPathExtraVar[] =
  "REPROBUILD_CMAKE_ACTION_PATH_EXTRA";
char const ReprobuildInheritPathVar[] = "REPROBUILD_CMAKE_INHERIT_PATH";

char ReprobuildPathListSeparator()
{
#ifdef _WIN32
  return ';';
#else
  return ':';
#endif
}

// Add `dir` to `dirs` if it is a usable, not-already-present directory.
// Rejects the empty string, CMake's `*-NOTFOUND` sentinel, and relative
// paths -- a relative entry on `PATH` resolves against the action's CWD,
// which would reintroduce exactly the caller-dependence this removes.
void ReprobuildAddPathDir(std::vector<std::string>& dirs,
                          std::string const& dir)
{
  if (dir.empty() || cmIsNOTFOUND(dir)) {
    return;
  }
  if (!cmSystemTools::FileIsFullPath(dir)) {
    return;
  }
  std::string normalized = dir;
  // Strip a trailing slash so `<d>` and `<d>/` cannot both be emitted.
  while (normalized.size() > 1 &&
         (normalized.back() == '/' || normalized.back() == '\\')) {
    normalized.pop_back();
  }
  if (std::find(dirs.begin(), dirs.end(), normalized) != dirs.end()) {
    return;
  }
  dirs.push_back(normalized);
}

// Add the directory holding the program named by cache/definition `var`,
// and remember the program in `programs` so the directories it runs from
// itself can be added after every configured tool's own directory (see
// `ReprobuildAddScriptToolDirs`).
void ReprobuildAddProgramDir(std::vector<std::string>& dirs,
                             std::vector<std::string>& programs,
                             cmMakefile* mf, std::string const& var)
{
  std::string const program = mf->GetSafeDefinition(var);
  if (program.empty() || cmIsNOTFOUND(program)) {
    return;
  }
  ReprobuildAddPathDir(dirs, cmSystemTools::GetFilenamePath(program));
  if (cmSystemTools::FileIsFullPath(program) &&
      std::find(programs.begin(), programs.end(), program) ==
        programs.end()) {
    programs.push_back(program);
  }
}

// WHAT A CONFIGURED TOOL RUNS. A configured tool is often not the program
// itself but a script wrapping it -- every Nix compiler is one
// (`cc-wrapper`, `swift-wrapper`, `binutils-wrapper`) -- and a wrapper runs
// programs of its own. Under the Ninja generator it finds them on the
// caller's `PATH`; under this generator an action has only the declared
// `PATH`, so the declaration must hold them, or the action dies with
// "command not found" (exit 127). Nixpkgs' `swiftc` is the measured case:
// it runs `basename` on its 24th line, before it sets its own `PATH` to
// coreutils and gnugrep, so `compile-*-Swift` failed with
// "basename: command not found" (reprobuild-pm issue
// 2026-11-23-reprobuild-cmake-action-path-omits-what-a-wrapped-swiftc-runs).
//
// The directories are READ FROM THE SCRIPT ITSELF, never from the caller's
// `PATH`: a script states what it runs by naming it -- its interpreter on
// the `#!` line, the programs it executes by absolute path, the directories
// it puts on `PATH` -- so the result is a function of the configured tool's
// own bytes, as reproducible as the rest of the declaration. A token of the
// script's text contributes when it is an absolute path that names
//
//   - an existing directory named `bin` or `sbin`, which is added; or
//   - an executable regular file in such a directory, whose directory is
//     added and which is itself read in turn, since it may be a script that
//     wraps a further program (at most `ReprobuildMaxScriptToolFiles`
//     scripts are read, the configured programs first).
//
// Paths elsewhere (`/tmp`, `/dev/null`, a `lib` or `libexec` directory, a
// header) are not program directories and are left out, so the declaration
// does not fill up with every path a wrapper happens to mention. A program
// file that does not start with `#!` is a binary and contributes nothing
// beyond its own directory, which the caller already added.
//
// What this cannot see is a program a script finds through a variable it
// builds at run time or through `/usr/bin/env <name>`; such a toolchain
// still needs `REPROBUILD_CMAKE_ACTION_PATH_EXTRA`.
std::size_t const ReprobuildMaxScriptToolFiles = 32;
// A wrapper script is a few KiB to a few tens of KiB; a "script" larger than
// this is not one worth reading for program names.
std::size_t const ReprobuildMaxScriptToolBytes = 1024 * 1024;

bool ReprobuildIsProgramDirName(std::string const& dir)
{
  std::string const name = cmSystemTools::GetFilenameName(dir);
  return name == "bin" || name == "sbin";
}

// The text of `program` when it is a `#!` script of a sane size, else "".
// The first two bytes are read on their own, so a binary (a real compiler,
// `bash`, `lldb`) costs a two-byte read rather than a megabyte.
std::string ReprobuildReadScriptText(std::string const& program)
{
  cmsys::ifstream in(program.c_str(), std::ios::in | std::ios::binary);
  if (!in) {
    return std::string();
  }
  char magic[2] = { 0, 0 };
  in.read(magic, 2);
  if (in.gcount() != 2 || magic[0] != '#' || magic[1] != '!') {
    return std::string();
  }
  std::string text(ReprobuildMaxScriptToolBytes + 1, '\0');
  text[0] = '#';
  text[1] = '!';
  in.read(&text[2], static_cast<std::streamsize>(text.size() - 2));
  text.resize(2 + static_cast<std::size_t>(in.gcount()));
  if (text.size() > ReprobuildMaxScriptToolBytes) {
    return std::string();
  }
  return text;
}

// The characters an absolute path in a script can be made of, as far as
// this scan is concerned. Quotes, `=`, `$`, `:` (the `PATH` separator),
// whitespace and shell punctuation end a token, so `PATH="/a/bin:/b/bin"`
// yields `/a/bin` and `/b/bin`, and `prog=/x/bin/tool` yields `/x/bin/tool`.
bool ReprobuildIsScriptPathChar(char ch)
{
  return std::isalnum(static_cast<unsigned char>(ch)) || ch == '/' ||
    ch == '_' || ch == '.' || ch == '-' || ch == '+' || ch == '@';
}

// Add the program directories the configured `programs` run from
// themselves. Breadth-first, so every configured program is read before
// any program one of them names: the budget of scripts read
// (`ReprobuildMaxScriptToolFiles`) can then only cut off a deep chain of
// nested wrappers, never a configured tool listed after a wrapper that
// names many programs. Only `#!` scripts count against it; a binary costs a
// two-byte read and is never read again.
void ReprobuildAddScriptToolDirs(std::vector<std::string>& dirs,
                                 std::vector<std::string> const& programs)
{
  std::deque<std::string> queue(programs.begin(), programs.end());
  std::set<std::string> seen(programs.begin(), programs.end());
  std::size_t scriptsRead = 0;
  while (!queue.empty() && scriptsRead < ReprobuildMaxScriptToolFiles) {
    std::string const program = queue.front();
    queue.pop_front();
    std::string const text = ReprobuildReadScriptText(program);
    if (text.empty()) {
      continue;
    }
    ++scriptsRead;
    std::size_t pos = 0;
    while (pos < text.size()) {
      if (!ReprobuildIsScriptPathChar(text[pos])) {
        ++pos;
        continue;
      }
      std::size_t end = pos;
      while (end < text.size() && ReprobuildIsScriptPathChar(text[end])) {
        ++end;
      }
      std::string token = text.substr(pos, end - pos);
      pos = end;
      if (token.size() < 2 || token[0] != '/') {
        continue;
      }
      while (token.size() > 1 && token.back() == '/') {
        token.pop_back();
      }
      if (cmSystemTools::FileIsDirectory(token)) {
        if (ReprobuildIsProgramDirName(token)) {
          ReprobuildAddPathDir(dirs, token);
        }
        continue;
      }
      std::string const dir = cmSystemTools::GetFilenamePath(token);
      if (ReprobuildIsProgramDirName(dir) &&
          cmSystemTools::FileIsExecutable(token)) {
        ReprobuildAddPathDir(dirs, dir);
        if (seen.insert(token).second) {
          queue.push_back(token);
        }
      }
    }
  }
}

// The toolchain-probe variables CMake fills in during language enablement
// (`CMakeFindBinUtils.cmake` and friends). Every one of these is a path
// CMake itself resolved, so the resulting `PATH` is a function of the
// configured toolchain rather than of the shell that ran `cmake`.
char const* const ReprobuildBinUtilVars[] = {
  "CMAKE_LINKER",
  "CMAKE_AR",
  "CMAKE_RANLIB",
  "CMAKE_STRIP",
  "CMAKE_NM",
  "CMAKE_OBJCOPY",
  "CMAKE_OBJDUMP",
  "CMAKE_ADDR2LINE",
  "CMAKE_READELF",
  "CMAKE_DLLTOOL",
  "CMAKE_MT",
  "CMAKE_RC_COMPILER",
  "CMAKE_INSTALL_NAME_TOOL",
  "CMAKE_TAPI",
  "CMAKE_LINKER_LINK",
  "CMAKE_LINKER_LLD",
};

// The whole declared `PATH` for this project's actions, or the empty
// string when the project opted back into inheritance.
std::string ReprobuildDeclaredActionPath(
  cmMakefile* mf, std::set<std::string> const& usedLanguages,
  std::string const& wrapperDir, std::string const& cmakeCommand)
{
  if (mf->IsOn(ReprobuildInheritPathVar)) {
    return std::string();
  }

  std::vector<std::string> dirs;
  std::string const explicitPath =
    mf->GetSafeDefinition(ReprobuildActionPathVar);
  if (!explicitPath.empty()) {
    // Verbatim: a project that spells the search path out owns it, and
    // silently appending to it would make the declaration a half-truth.
    for (std::string const& entry :
         cmTokenize(explicitPath, ReprobuildPathListSeparator(),
                    cmTokenizerMode::New)) {
      ReprobuildAddPathDir(dirs, entry);
    }
  } else {
    std::vector<std::string> programs;
    ReprobuildAddPathDir(dirs, wrapperDir);
    for (std::string const& lang : usedLanguages) {
      ReprobuildAddProgramDir(dirs, programs, mf,
                              ReprobuildCompilerVar(lang));
      ReprobuildAddProgramDir(dirs, programs, mf,
                              cmStrCat("CMAKE_", lang, "_COMPILER_AR"));
      ReprobuildAddProgramDir(dirs, programs, mf,
                              cmStrCat("CMAKE_", lang, "_COMPILER_RANLIB"));
      ReprobuildAddProgramDir(dirs, programs, mf,
                              cmStrCat("CMAKE_", lang, "_COMPILER_LINKER"));
    }
    for (char const* var : ReprobuildBinUtilVars) {
      ReprobuildAddProgramDir(dirs, programs, mf, var);
    }
    if (!cmakeCommand.empty()) {
      ReprobuildAddPathDir(dirs, cmSystemTools::GetFilenamePath(cmakeCommand));
    }
    // What the configured tools themselves run, after every configured
    // tool's own directory, so a program a wrapper's directory also holds
    // never shadows the one CMake resolved.
    ReprobuildAddScriptToolDirs(dirs, programs);
  }

  std::string const extra =
    mf->GetSafeDefinition(ReprobuildActionPathExtraVar);
  if (!extra.empty()) {
    // A CMake list (`;`-separated) so `set(... "a;b")` and
    // `list(APPEND ...)` both work; on Windows that is also the native
    // PATH separator, so both spellings land the same way.
    for (std::string const& entry :
         cmTokenize(extra, ';', cmTokenizerMode::New)) {
      ReprobuildAddPathDir(dirs, entry);
    }
  }

  std::string result;
  for (std::string const& dir : dirs) {
    if (!result.empty()) {
      result.push_back(ReprobuildPathListSeparator());
    }
    result += dir;
  }
  return result;
}

std::string ReprobuildToolId(std::string const& lang)
{
  if (lang == "CUDA") {
    return "reprobuild-cmake-cuda";
  }
  if (lang == "CXX") {
    return "reprobuild-cmake-cxx";
  }
  if (lang == "Fortran") {
    return "reprobuild-cmake-fortran";
  }
  if (lang == "ISPC") {
    return "reprobuild-cmake-ispc";
  }
  if (lang == "Swift") {
    return "reprobuild-cmake-swift";
  }
  return "reprobuild-cmake-cc";
}

std::string ReprobuildShellSingleQuote(std::string const& value)
{
  std::string out = "'";
  for (char ch : value) {
    if (ch == '\'') {
      out += "'\\''";
    } else {
      out.push_back(ch);
    }
  }
  out += "'";
  return out;
}

// Each of `args` single-quoted for POSIX sh, joined by spaces: the arguments
// of a command line the generator writes into a wrapper script, each of which
// the shell must pass to the program as one argument, unchanged, whatever
// characters it holds (whitespace, quotes, `$`, backticks, backslashes).
std::string ReprobuildShellJoin(std::vector<std::string> const& args)
{
  std::string out;
  for (std::string const& arg : args) {
    if (!out.empty()) {
      out += ' ';
    }
    out += ReprobuildShellSingleQuote(arg);
  }
  return out;
}

// The `command` of a compile_commands.json entry: `program` and `args`, the
// argv the compile action runs, as "a single shell-escaped string"
// (https://clang.llvm.org/docs/JSONCompilationDatabase.html), so that a tool
// reading the database (clangd, clang-tidy, an IDE) splits it back into
// exactly these words, whatever characters each holds.
//
// The database's readers split `command` by the host's rules (clang's
// JSONCompilationDatabase: POSIX shell words, or the Windows command-line
// rules on a Windows host), so each word is escaped for the host:
//
// - POSIX: a word made only of characters no shell treats specially is
//   written bare, as compile lines usually are; any other word (including the
//   empty one) is single-quoted, which leaves every character but the quote
//   itself literal (ReprobuildShellSingleQuote). This is stricter than
//   cmOutputConverter's quoting, which leaves `?`, `[` and `{` bare for the
//   shell to glob or brace-expand.
// - Windows: the CommandLineToArgvW rules cmOutputConverter applies for
//   every generator. Its EscapeForShell writes a shell operator (`>`, `&&`,
//   ...) bare on purpose, for custom commands; a compile's argument is never
//   an operator, so one is quoted here like any other word.
std::string ReprobuildCompileDatabaseCommand(
  std::string const& program, std::vector<std::string> const& args)
{
  std::string out;
  auto append = [&out](std::string const& word) {
    if (!out.empty()) {
      out += ' ';
    }
#if defined(_WIN32)
    if (cmOutputConverter::IsShellOperator(word)) {
      out += cmStrCat('"', word, '"');
    } else {
      out += cmOutputConverter::EscapeForShell(word, 0);
    }
#else
    bool const bare = !word.empty() &&
      word.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                             "abcdefghijklmnopqrstuvwxyz"
                             "0123456789_@%+=:,./-") == std::string::npos;
    out += bare ? word : ReprobuildShellSingleQuote(word);
#endif
  };
  append(program);
  for (std::string const& arg : args) {
    append(arg);
  }
  return out;
}

// Quote a tool path or argument for a `cmd.exe` batch file. Batch has no
// general escaping for a `"` *inside* a quoted string, but tool paths and
// the structured argv we emit here are filesystem paths / plain flags that
// never contain an embedded double quote (the POSIX wrapper bodies confirm
// this: they only ever single-quote whole paths/args). Should one ever
// appear, "" is the closest cmd.exe approximation.
std::string ReprobuildBatchQuote(std::string const& value)
{
  std::string out;
  out.reserve(value.size() + 2);
  out.push_back('"');
  for (char ch : value) {
    if (ch == '"') {
      out += "\"\"";
    } else {
      out.push_back(ch);
    }
  }
  out.push_back('"');
  return out;
}

// Emit the Windows `.cmd` shim beside an extensionless POSIX wrapper script.
//
// Windows cannot CreateProcess the `#!/bin/sh` body directly, and repro's
// PATH resolution deliberately skips extensionless files (they cannot be
// launched as Win32 apps), so a sibling `.cmd` -- discoverable via PATHEXT --
// is required.
//
// When `nativeBody` is non-empty it is a self-contained batch program that
// invokes the real tool directly (no `sh`, no delegation to the script body):
// every build action then costs one CreateProcess instead of
// cmd.exe -> MSYS sh.exe -> script -> tool. When it is empty (wrappers whose
// bodies are genuine multi-step POSIX shell) we fall back to running the
// sibling script through `sh`; `%~dpn0` is this .cmd's path minus its
// extension, i.e. the sibling wrapper script.
bool ReprobuildFinalizeWrapper(std::string const& path,
                               std::string const& nativeBody = std::string())
{
  if (!cmSystemTools::SetPermissions(path.c_str(), 0755).IsSuccess()) {
    return false;
  }
#ifdef _WIN32
  std::string const shimPath = cmStrCat(path, ".cmd");
  // cmd.exe batch files use CRLF line endings; open in binary mode so the
  // \r\n we write is preserved verbatim.
  cmsys::ofstream shim(shimPath.c_str(), std::ios::out | std::ios::binary);
  if (!shim) {
    return false;
  }
  shim << "@echo off\r\n";
  if (nativeBody.empty()) {
    shim << "sh \"%~dpn0\" %*\r\n";
  } else {
    shim << nativeBody;
    if (!cmHasSuffix(nativeBody, "\r\n")) {
      shim << "\r\n";
    }
  }
  shim.close();
#else
  static_cast<void>(nativeBody);
#endif
  return true;
}

// Native batch body for a passthrough wrapper: run the tool (optionally with
// a fixed launcher prefix) forwarding all arguments. Mirrors the POSIX body
// `exec [launcher...] '<tool>' "$@"`.
std::string ReprobuildNativePassthroughBody(
  std::vector<std::string> const& launcher, std::string const& executable)
{
  std::string body;
  for (std::string const& arg : launcher) {
    body += ReprobuildBatchQuote(arg);
    body.push_back(' ');
  }
  body += ReprobuildBatchQuote(executable);
  body += " %*\r\n";
  return body;
}

bool ReprobuildWriteWrapper(std::string const& path,
                            std::string const& executable)
{
  cmsys::ofstream wrapper(path.c_str());
  if (!wrapper) {
    return false;
  }
  wrapper << "#!/bin/sh\n";
  wrapper << "exec " << ReprobuildShellSingleQuote(executable) << " \"$@\"\n";
  wrapper.close();
  return ReprobuildFinalizeWrapper(
    path, ReprobuildNativePassthroughBody({}, executable));
}

std::string ReprobuildParentPath(std::string const& path)
{
  std::string::size_type slash = path.find_last_of("/\\");
  if (slash == std::string::npos) {
    return std::string();
  }
  return path.substr(0, slash);
}

std::string ReprobuildBaseName(std::string const& path)
{
  std::string::size_type slash = path.find_last_of("/\\");
  if (slash == std::string::npos) {
    return path;
  }
  return path.substr(slash + 1);
}

std::string ReprobuildNixStorePath(std::string const& path)
{
  std::string const normalized = cmSystemTools::ToNormalizedPathOnDisk(path);
  std::string const prefix = "/nix/store/";
  if (normalized.rfind(prefix, 0) != 0) {
    return std::string();
  }
  std::string::size_type slash = normalized.find('/', prefix.size());
  if (slash == std::string::npos) {
    return normalized;
  }
  return normalized.substr(0, slash);
}

bool ReprobuildWriteToolProfile(std::string const& wrapperPath,
                                std::string const& executable,
                                std::string const& portabilityMode,
                                bool canRunExecutableDirectly)
{
  std::string const profilePath = wrapperPath + ".repro-tool-profile";
  cmsys::ofstream profile(profilePath.c_str());
  if (!profile) {
    return false;
  }
  std::string const executablePath = executable.empty()
    ? wrapperPath
    : cmSystemTools::ToNormalizedPathOnDisk(executable);
  std::string const storePath = ReprobuildNixStorePath(executablePath);
  bool const portable = portabilityMode == "nix" && !storePath.empty();
  std::string const installMethod = portable ? "nix" : "path";
  std::string const binDir = ReprobuildParentPath(
    canRunExecutableDirectly ? executablePath : wrapperPath);
  std::string const declared =
    !storePath.empty() && executablePath.rfind(storePath + "/", 0) == 0
    ? executablePath.substr(storePath.size() + 1)
    : ReprobuildBaseName(executablePath);
  profile << "reprobuild-tool-profile-v1\n";
  profile << "installMethod=" << installMethod << "\n";
  profile << "packageId=" << (portable ? storePath : executablePath) << "\n";
  profile << "nixSelector=" << (portable ? cmStrCat("store:", storePath) : "")
          << "\n";
  profile << "declaredExecutablePath=" << declared << "\n";
  profile << "selectedStorePath=" << (portable ? storePath : "") << "\n";
  profile << "lockIdentity=" << (portable ? storePath : executablePath)
          << "\n";
  profile << "realizationBoundary=" << (portable ? storePath : "") << "\n";
  profile << "pathSearchList=" << binDir << "\n";
  profile << "resolvedExecutablePath="
          << (canRunExecutableDirectly ? executablePath : wrapperPath) << "\n";
  profile << "adapterStrength=" << (portable ? "strong" : "weak") << "\n";
  profile << "cachePortability=" << (portable ? "portable" : "local-only")
          << "\n";
  profile.close();
  return true;
}

bool ReprobuildWriteLaunchedWrapper(std::string const& path,
                                    std::vector<std::string> const& launcher,
                                    std::string const& executable)
{
  cmsys::ofstream wrapper(path.c_str());
  if (!wrapper) {
    return false;
  }
  wrapper << "#!/bin/sh\n";
  wrapper << "exec";
  for (std::string const& arg : launcher) {
    wrapper << " " << ReprobuildShellSingleQuote(arg);
  }
  wrapper << " " << ReprobuildShellSingleQuote(executable) << " \"$@\"\n";
  wrapper.close();
  return ReprobuildFinalizeWrapper(
    path, ReprobuildNativePassthroughBody(launcher, executable));
}

bool ReprobuildWriteCommandScript(std::string const& path,
                                  std::string const& workingDirectory,
                                  std::vector<std::string> const& commands)
{
  cmsys::ofstream wrapper(path.c_str());
  if (!wrapper) {
    return false;
  }
  wrapper << "#!/bin/sh\n";
  wrapper << "set -e\n";
  wrapper << "if [ \"${1:-}\" = \"--version\" ]; then echo 1.0; exit 0; fi\n";
  if (!workingDirectory.empty()) {
    wrapper << "cd " << ReprobuildShellSingleQuote(workingDirectory) << "\n";
  }
  for (std::string const& command : commands) {
    wrapper << command << "\n";
  }
  wrapper.close();
  return ReprobuildFinalizeWrapper(path);
}

// Whether the compiler of `lang` writes the GCC-format depfile the compile
// action reads as its dependency evidence.
bool ReprobuildCompilerUsesMakeDepfile(cmMakefile const* mf,
                                       std::string const& lang)
{
  // The generator asks for the depfile itself: Fortran through its scan
  // action, ISPC with `-M -MT <obj> -MF <dep>` on the compile line. ispc
  // (the only ISPC compiler) writes a GCC-format depfile on every
  // generator, so CMAKE_ISPC_DEPENDS_USE_COMPILER is not consulted:
  // Compiler/Intel-ISPC.cmake sets it, and CMAKE_ISPC_DEPFILE_FORMAT, for the
  // Makefile generators only, where it chooses between ispc's depfile and
  // CMake's own scanner. This generator has no scanner to choose.
  if (lang == "Fortran" || lang == "ISPC") {
    return true;
  }
  std::string const id =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_ID"));
  return id == "GNU" || id == "Clang" || id == "AppleClang" || id == "NVIDIA";
}

bool ReprobuildCompilerIsMsvc(cmMakefile const* mf, std::string const& lang)
{
  return mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_ID")) ==
    "MSVC";
}

// True when the compiler driver for `lang` takes cl.exe's command-line
// syntax: cl.exe itself, or clang-cl (compiler id Clang, frontend variant
// MSVC). Such a driver reads `-MD`/`-MT` as its runtime-library switches and
// an unknown `/`-prefixed token as a file name, so neither the GNU depfile
// flags nor the linker options CMake's Windows-MSVC module spells for the
// linker itself (CMAKE_<LANG>_LINK_MODE LINKER) may be handed to it bare.
bool ReprobuildDriverHasMsvcFrontend(cmMakefile const* mf,
                                     std::string const& lang)
{
  return ReprobuildCompilerIsMsvc(mf, lang) ||
    mf->GetSafeDefinition(
      cmStrCat("CMAKE_", lang, "_COMPILER_FRONTEND_VARIANT")) == "MSVC";
}

// True when CMake's own link rule for `lang` runs the linker itself rather
// than the compiler driver (CMAKE_<LANG>_LINK_MODE LINKER: clang-cl and
// cl.exe), so that it spells every linker option for the linker (`/debug`,
// `/subsystem:console`, `-LIBPATH:`, ...). The link edge then runs that
// linker too, with what the rule passes it; see the link action below.
bool ReprobuildLinkRunsMsvcLinker(cmMakefile const* mf,
                                  std::string const& lang)
{
  return ReprobuildDriverHasMsvcFrontend(mf, lang) &&
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_LINK_MODE")) == "LINKER";
}

// How a program is told to read its arguments from a response file, as
// CMake's own rules for its language say (the flag variables below, which
// CMake's Ninja generator reads the same way): the arguments that name the
// file, and the rules its reader quotes by. A program that reads none has
// `Reads` false; its action then keeps its full line and declares no
// response file, because a declared input the process never opens is not
// evidence of anything.
struct ReprobuildResponseFileReader
{
  bool Reads = false;
  // The flag, split into arguments. When the flag ends in whitespace
  // (`--options-file `, nvcc) the path is an argument of its own; otherwise
  // it is appended to the flag's last argument (`@`, `-Wl,@`).
  std::vector<std::string> FlagArgs;
  bool PathIsOwnArgument = false;
  ReprobuildRspQuoting Quoting = ReprobuildRspQuoting::Gnu;

  // True when this reader reads a response file and the file can give its
  // program every argument of `args` as the command line would. When it
  // cannot, the action keeps its full line.
  bool Carries(std::vector<std::string> const& args) const
  {
    if (!this->Reads) {
      return false;
    }
    return std::all_of(args.begin(), args.end(),
                       [this](std::string const& arg) {
                         return ReprobuildRspCanCarry(this->Quoting, arg);
                       });
  }

  // The arguments that replace the line moved into `rsp`.
  std::vector<std::string> Argv(std::string const& rsp) const
  {
    std::vector<std::string> argv = this->FlagArgs;
    if (this->PathIsOwnArgument || argv.empty()) {
      argv.push_back(rsp);
    } else {
      argv.back() += rsp;
    }
    return argv;
  }
};

ReprobuildResponseFileReader ReprobuildResponseFileReaderFromFlag(
  std::string const& flag, ReprobuildRspQuoting quoting)
{
  ReprobuildResponseFileReader reader;
  if (flag.empty()) {
    return reader;
  }
  cmSystemTools::ParseUnixCommandLine(flag.c_str(), reader.FlagArgs);
  if (reader.FlagArgs.empty()) {
    return reader;
  }
  reader.Reads = true;
  reader.PathIsOwnArgument =
    std::isspace(static_cast<unsigned char>(flag.back())) != 0;
  reader.Quoting = quoting;
  return reader;
}

// The rules a compiler driver for `lang` reads a response file by.
ReprobuildRspQuoting ReprobuildCompilerRspQuoting(cmMakefile const* mf,
                                                  std::string const& lang)
{
  if (lang == "ISPC") {
    return ReprobuildRspQuoting::Ispc;
  }
  if (mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_ID")) ==
      "NVIDIA") {
    return ReprobuildRspQuoting::Nvcc;
  }
  return ReprobuildDriverHasMsvcFrontend(mf, lang)
    ? ReprobuildRspQuoting::WindowsDriver
    : ReprobuildRspQuoting::Gnu;
}

// The compiler of `lang` reads CMAKE_<LANG>_RESPONSE_FILE_FLAG (nvcc:
// `--options-file `, NVIDIA.cmake), `@` when that is empty, except a CUDA
// compiler, which reads none unless its module names the flag (Clang's does
// not), and RC, which reads none. As cmNinjaTargetGenerator's compile rule.
ReprobuildResponseFileReader ReprobuildCompileResponseFileReader(
  cmMakefile const* mf, std::string const& lang)
{
  if (lang == "RC") {
    return {};
  }
  std::string flag =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_RESPONSE_FILE_FLAG"));
  if (flag.empty() && lang != "CUDA") {
    flag = "@";
  }
  return ReprobuildResponseFileReaderFromFlag(
    flag, ReprobuildCompilerRspQuoting(mf, lang));
}

// True when the link flag `flag` makes the compiler driver hand the response
// file to the linker instead of reading it: `-Wl,@` (Windows-GNU.cmake, for
// GCC 3), `-Xlinker ` (TIClang.cmake), `-xldarg @` (NAG-Fortran.cmake), or
// any flag that starts with the language's CMAKE_<LANG>_LINKER_WRAPPER_FLAG.
// CMake's Ninja generator can use such a flag because it puts only the
// objects and libraries in the file, which the linker accepts too. This
// generator moves the driver's whole line there, and the linker does not
// accept the driver's options, so a link with such a flag is treated as
// reading no response file.
bool ReprobuildRspFlagForwardsToLinker(cmMakefile const* mf,
                                       std::string const& lang,
                                       std::string const& flag)
{
  std::vector<std::string> prefixes = { "-Wl,", "-Xlinker", "-xldarg" };
  cmList const wrapper{ mf->GetSafeDefinition(
    cmStrCat("CMAKE_", lang, "_LINKER_WRAPPER_FLAG")) };
  if (!wrapper.empty()) {
    std::string const wrapperFlag = cmTrimWhitespace(wrapper.front());
    if (!wrapperFlag.empty()) {
      prefixes.push_back(wrapperFlag);
    }
  }
  std::vector<std::string> flagArgs;
  cmSystemTools::ParseUnixCommandLine(flag.c_str(), flagArgs);
  for (std::string const& arg : flagArgs) {
    for (std::string const& prefix : prefixes) {
      if (cmHasPrefix(arg, prefix)) {
        return true;
      }
    }
  }
  return false;
}

// The program a link edge runs reads CMAKE_<LANG>_RESPONSE_FILE_ARCHIVE_FLAG
// (a static library) or CMAKE_<LANG>_RESPONSE_FILE_LINK_FLAG, `@` when
// neither is defined; one defined empty means it reads none, and so does one
// that hands the file to the linker (ReprobuildRspFlagForwardsToLinker,
// unless the program is the MSVC linker or librarian itself). A CUDA link
// reads none unless the flag is defined (NVIDIA.cmake defines it only for
// the compile and the device link). As cmNinjaNormalTargetGenerator. When
// the language's driver has the MSVC frontend the program is an MSVC tool
// (link.exe, lld-link, lib.exe, llvm-lib: `msvcTool`) or that driver; each
// reads by the Windows rules.
ReprobuildResponseFileReader ReprobuildLinkResponseFileReader(
  cmMakefile const* mf, std::string const& lang, cmStateEnums::TargetType type,
  bool msvcTool)
{
  if (lang == "RC") {
    return {};
  }
  cmValue flag;
  if (type == cmStateEnums::STATIC_LIBRARY) {
    flag = mf->GetDefinition(
      cmStrCat("CMAKE_", lang, "_RESPONSE_FILE_ARCHIVE_FLAG"));
  }
  if (!flag) {
    flag =
      mf->GetDefinition(cmStrCat("CMAKE_", lang, "_RESPONSE_FILE_LINK_FLAG"));
  }
  if (!flag && lang == "CUDA") {
    return {};
  }
  if (flag && !msvcTool &&
      ReprobuildRspFlagForwardsToLinker(mf, lang, *flag)) {
    return {};
  }
  ReprobuildRspQuoting quoting = ReprobuildRspQuoting::Gnu;
  if (msvcTool) {
    quoting = ReprobuildRspQuoting::Windows;
  } else if (ReprobuildDriverHasMsvcFrontend(mf, lang)) {
    quoting = ReprobuildRspQuoting::WindowsDriver;
  }
  return ReprobuildResponseFileReaderFromFlag(flag ? *flag : std::string("@"),
                                              quoting);
}

// The response file of action `id`, relative to the build root. Named after
// the action id, which is stable, rather than the Nim variable, whose
// ordinal shifts when a target is added earlier in the project: the path is
// on the command line and a declared input, so a renamed file would change
// the edge's key. An id too long for a file name is shortened and keeps a
// digest of the whole id, so two long ids still name two files.
std::string ReprobuildResponseFilePath(std::string const& id)
{
  constexpr std::size_t maxStemBytes = 200;
  std::string stem = id;
  if (stem.size() > maxStemBytes) {
    cmCryptoHash hash(cmCryptoHash::AlgoSHA256);
    std::string const suffix = hash.HashString(id).substr(0, 16);
    stem =
      cmStrCat(stem.substr(0, maxStemBytes - suffix.size() - 1), "-", suffix);
  }
  return cmStrCat("CMakeFiles/reprobuild/rsp/", stem, ".rsp");
}

// The program database an MSVC-style link line (link.exe, lld-link) writes,
// or the empty string when it writes none. Each `/debug` option applies in
// turn: `/debug`, `/debug:full`, `/debug:fastlink`, `/debug:ghash` and
// `/debug:noghash` turn the PDB on and `/debug:none` turns it off. lld-link's
// `/debug:dwarf` and `/debug:symtab` (and their `no` forms) leave it as it
// was (measured, lld-link 18.1.3). A value this does not know counts as
// turning it on, so that a wrong guess shows as a declared output that is
// missing, never as an undeclared write. The path is the last `/pdb:` on the
// line: the generator's own, unless the project's flags name another.
std::string ReprobuildMsvcLinkPdb(std::vector<std::string> const& args)
{
  bool writes = false;
  std::string path;
  for (std::string const& arg : args) {
    if (arg.size() < 5 || (arg[0] != '/' && arg[0] != '-')) {
      continue;
    }
    std::string const option = cmSystemTools::LowerCase(arg.substr(1));
    if (option == "debug") {
      writes = true;
    } else if (cmHasLiteralPrefix(option, "debug:")) {
      // lld-link takes a comma-separated list; each item applies in turn.
      for (std::string const& kind :
           cmSystemTools::SplitString(option.substr(6), ',')) {
        if (kind == "none") {
          writes = false;
        } else if (kind != "dwarf" && kind != "symtab" && kind != "nodwarf" &&
                   kind != "nosymtab") {
          writes = true;
        }
      }
    } else if (cmHasLiteralPrefix(option, "pdb:")) {
      path = arg.substr(5);
    }
  }
  return writes ? path : std::string();
}

// Appends the flags that make the compiler write a GCC-format depfile of
// `objRel` to `depRel`. A GNU-frontend compiler gets `-MD -MT -MF`. An
// MSVC-frontend driver gets CMAKE_DEPFILE_FLAGS_<LANG>, the flags CMake's
// platform module defines for it and its Ninja generator uses (clang-cl:
// `-clang:-MD -clang:-MT<DEP_TARGET> -clang:-MF<DEP_FILE>`), with the
// placeholders substituted per argument so paths are never re-split.
// Returns false when an MSVC-frontend driver has no such flags.
bool ReprobuildAppendDepfileFlags(std::vector<std::string>& args,
                                  cmMakefile const* mf,
                                  std::string const& lang,
                                  std::string const& objRel,
                                  std::string const& depRel)
{
  if (!ReprobuildDriverHasMsvcFrontend(mf, lang)) {
    args.push_back("-MD");
    args.push_back("-MT");
    args.push_back(objRel);
    args.push_back("-MF");
    args.push_back(depRel);
    return true;
  }
  // cl.exe's own flags (`/showIncludes`, format `msvc`) are not a depfile.
  std::string const format =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_DEPFILE_FORMAT"));
  if (!format.empty() && format != "gcc") {
    return false;
  }
  std::string const flags =
    mf->GetSafeDefinition(cmStrCat("CMAKE_DEPFILE_FLAGS_", lang));
  std::vector<std::string> parsed;
  ReprobuildAppendParsed(parsed, flags);
  if (parsed.empty()) {
    return false;
  }
  for (std::string& arg : parsed) {
    cmSystemTools::ReplaceString(arg, "<DEP_TARGET>", objRel);
    cmSystemTools::ReplaceString(arg, "<DEP_FILE>", depRel);
    args.push_back(std::move(arg));
  }
  return true;
}

// ---------------------------------------------------------------------------
// The import library of an MSVC-ABI link is an OBLIGATORY output.
//
// A consumer of a DLL names its import library as a link input whether or
// not the DLL exports anything, so the link edge must always produce it.
// lld-link and GNU ld (`--out-implib`) always write one -- for an image that
// exports nothing, an import library holding only the import descriptor --
// but MSVC link.exe writes none in that case. The link edge therefore runs
// as `cmake -E __reprobuild_link_with_import_library` (implemented by
// cmGlobalReprobuildGenerator::RunLinkWithImportLibrary below), which links
// and then, only when no import library was written, creates the empty one
// the other linkers would have written. Specified in reprobuild-pm
// spec/CMake-Reprobuild-Generator.md, "Link And Archive Actions" >
// "Import libraries".
//
// The empty library is built from a module-definition file that names the
// image and has an empty EXPORTS section:
//   https://learn.microsoft.com/en-us/cpp/build/reference/module-definition-dot-def-files
//   https://learn.microsoft.com/en-us/cpp/build/reference/library
//   https://learn.microsoft.com/en-us/cpp/build/reference/exports
// ---------------------------------------------------------------------------

// The machine an import library is written for, in the spelling of each
// tool that can write one.
struct ReprobuildImportLibraryMachine
{
  // lib.exe / link.exe /MACHINE: values.
  std::string Msvc;
  // llvm-dlltool -m values.
  std::string Dlltool;
};

// Maps CMAKE_<LANG>_COMPILER_ARCHITECTURE_ID (CMakePlatformId.h.in spells
// the MSVC-ABI targets x64, X86, ARM64, ARM64EC and ARMV<n>[I]) to the
// machine. Returns false for a target this function cannot name, which the
// caller reports instead of guessing.
bool ReprobuildImportLibraryMachineFor(std::string const& architectureId,
                                       ReprobuildImportLibraryMachine& out)
{
  std::string const arch = cmSystemTools::LowerCase(architectureId);
  if (arch == "x64" || arch == "amd64" || arch == "x86_64") {
    out = { "X64", "i386:x86-64" };
  } else if (arch == "x86" || arch == "i386" || arch == "i686") {
    out = { "X86", "i386" };
  } else if (arch == "arm64ec") {
    out = { "ARM64EC", "arm64ec" };
  } else if (arch == "arm64" || arch == "aarch64") {
    out = { "ARM64", "arm64" };
  } else if (arch == "arm" || cmHasLiteralPrefix(arch, "armv")) {
    out = { "ARM", "arm" };
  } else {
    return false;
  }
  return true;
}

// The lower-cased file name of `path` without an `.exe` suffix, so that a
// tool can be recognized by name on every host.
std::string ReprobuildToolStem(std::string const& path)
{
  std::string name =
    cmSystemTools::LowerCase(cmSystemTools::GetFilenameName(path));
  if (cmHasLiteralSuffix(name, ".exe")) {
    name.resize(name.size() - 4);
  }
  return name;
}

// True for `llvm-dlltool` and its versioned spellings (`llvm-dlltool-18`).
bool ReprobuildIsLlvmDlltool(std::string const& path)
{
  std::string const stem = ReprobuildToolStem(path);
  return stem == "llvm-dlltool" || cmHasLiteralPrefix(stem, "llvm-dlltool-");
}

// The command that writes an empty import library `importLibrary` from the
// module-definition file `defFile`, using a tool CMake already resolved for
// this toolchain. In order of preference:
//
//  1. llvm-dlltool: CMAKE_DLLTOOL, or the llvm-dlltool beside an llvm-lib
//     CMAKE_AR (LLVM installs both side by side). LLVM writes import
//     libraries without timestamps, and lld-link writes its own import
//     library with the same writer (llvm::object::writeImportLibrary), so
//     for an image that exports nothing the bytes equal what lld-link
//     writes.
//  2. The MSVC librarian: lib.exe as CMAKE_AR, else the MSVC linker in
//     /LIB mode (CMAKE_<LANG>_COMPILER_LINKER when its id is MSVC, or a
//     `link` CMAKE_LINKER), which is the same tool. `/Brepro` (accepted,
//     but not documented, by lib.exe) zeroes the timestamps, so the library
//     is byte-for-byte reproducible. lib.exe also writes `<name>.exp`
//     beside it, which is not reproducible; RunLinkWithImportLibrary
//     removes it again.
//     https://learn.microsoft.com/en-us/cpp/build/reference/overview-of-lib
//     https://learn.microsoft.com/en-us/cpp/build/reference/building-an-import-library-and-export-file
//
// Returns an empty vector, with `error` set, when the toolchain offers no
// such tool or the target machine cannot be named.
std::vector<std::string> ReprobuildEmptyImportLibraryCommand(
  cmMakefile const* mf, std::string const& lang, std::string const& defFile,
  std::string const& importLibrary, std::string& error)
{
  std::string const architectureId = mf->GetSafeDefinition(
    cmStrCat("CMAKE_", lang, "_COMPILER_ARCHITECTURE_ID"));
  ReprobuildImportLibraryMachine machine;
  if (!ReprobuildImportLibraryMachineFor(architectureId, machine)) {
    error = cmStrCat("the target machine is unknown (CMAKE_", lang,
                     "_COMPILER_ARCHITECTURE_ID is \"", architectureId, "\")");
    return {};
  }

  std::string dlltool;
  std::string const declaredDlltool = mf->GetSafeDefinition("CMAKE_DLLTOOL");
  std::string const ar = mf->GetSafeDefinition("CMAKE_AR");
  if (ReprobuildIsLlvmDlltool(declaredDlltool)) {
    dlltool = declaredDlltool;
  } else if (cmHasLiteralPrefix(ReprobuildToolStem(ar), "llvm-lib")) {
    std::string const sibling =
      cmStrCat(cmSystemTools::GetFilenamePath(ar), "/llvm-dlltool",
               cmSystemTools::GetExecutableExtension());
    if (cmSystemTools::FileExists(sibling, true)) {
      dlltool = sibling;
    }
  }
  if (!dlltool.empty()) {
    return {
      dlltool, "-m", machine.Dlltool, "-d", defFile, "-l", importLibrary
    };
  }

  std::vector<std::string> librarian;
  if (ReprobuildToolStem(ar) == "lib") {
    librarian = { ar };
  } else {
    std::string linker;
    if (mf->GetSafeDefinition(
          cmStrCat("CMAKE_", lang, "_COMPILER_LINKER_ID")) == "MSVC") {
      linker =
        mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_LINKER"));
    }
    if (linker.empty()) {
      for (char const* var : { "CMAKE_LINKER_LINK", "CMAKE_LINKER" }) {
        std::string const candidate = mf->GetSafeDefinition(var);
        if (ReprobuildToolStem(candidate) == "link") {
          linker = candidate;
          break;
        }
      }
    }
    if (!linker.empty()) {
      librarian = { linker, "/LIB" };
    }
  }
  if (librarian.empty()) {
    error = "the toolchain resolved neither llvm-dlltool (CMAKE_DLLTOOL, or "
            "beside an llvm-lib CMAKE_AR) nor the MSVC librarian (lib.exe "
            "as CMAKE_AR, or the MSVC linker)";
    return {};
  }
  cm::append(librarian,
             std::vector<std::string>{ "/NOLOGO", "/Brepro",
                                       cmStrCat("/DEF:", defFile),
                                       cmStrCat("/OUT:", importLibrary),
                                       cmStrCat("/MACHINE:", machine.Msvc) });
  return librarian;
}

// Writes the module-definition file for an empty import library of the
// image `imageName`: `LIBRARY` for a DLL, `NAME` for an executable, and an
// EXPORTS section with no entries. The name is quoted so that a file name
// with spaces stays one token; Windows file names cannot contain `"`.
// Rewritten only when its content changes, so its timestamp stays stable.
bool ReprobuildWriteEmptyImportDefinition(std::string const& path,
                                          std::string const& imageName,
                                          bool isDll)
{
  cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(path));
  cmGeneratedFileStream def(path);
  if (!def) {
    return false;
  }
  def.SetCopyIfDifferent(true);
  def << "; The import library this image has when it exports nothing.\n"
      << "; Written by the CMake Reprobuild generator; used only when the\n"
      << "; linker writes no import library itself.\n"
      << (isDll ? "LIBRARY" : "NAME") << " \"" << imageName << "\"\n"
      << "EXPORTS\n";
  bool const written = static_cast<bool>(def);
  // Close() reports whether it REPLACED the file, which it does not when
  // the content is unchanged; that is success here, not failure.
  def.Close();
  return written && cmSystemTools::FileExists(path, true);
}

std::string ReprobuildPoolProperty(cmGeneratorTarget* gt,
                                   cmSourceFile const* source,
                                   std::string const& targetProperty,
                                   std::string const& sourceProperty)
{
  if (source != nullptr) {
    if (cmValue value = source->GetProperty(sourceProperty)) {
      return *value;
    }
  }
  if (cmValue value = gt->GetProperty(targetProperty)) {
    return *value;
  }
  return std::string();
}

void ReprobuildAppendCleanFile(std::set<std::string>& cleanFiles,
                               std::string const& binaryDir,
                               std::string const& path)
{
  if (path.empty()) {
    return;
  }
  cleanFiles.insert(cmSystemTools::CollapseFullPath(path, binaryDir));
}

void ReprobuildAppendUnique(std::vector<std::string>& values,
                            std::string const& value)
{
  if (!value.empty() &&
      std::find(values.begin(), values.end(), value) == values.end()) {
    values.push_back(value);
  }
}

void ReprobuildAppendOptionList(std::vector<std::string>& args,
                                std::string const& options)
{
  if (options.empty()) {
    return;
  }
  cmList list{ options };
  for (std::string const& option : list) {
    if (!option.empty()) {
      args.push_back(option);
    }
  }
}

std::string ReprobuildOutputPath(std::string const& binaryDir,
                                 std::string const& baseDir,
                                 std::string const& path);
std::string ReprobuildConfigFullPath(std::string const& binaryDir,
                                     std::string const& fullPath,
                                     std::string const& config,
                                     bool multiConfig);
std::string ReprobuildCustomCommandPath(std::string const& binaryDir,
                                        std::string const& baseDir,
                                        std::string const& path);
std::string ReprobuildCustomCommandFullPath(std::string const& binaryDir,
                                            std::string const& fullPath);

std::string ReprobuildSwiftCompileModeName(cmSwiftCompileMode mode)
{
  switch (mode) {
    case cmSwiftCompileMode::Unknown:
      return "unknown";
    case cmSwiftCompileMode::Wholemodule:
      return "wholemodule";
    case cmSwiftCompileMode::Incremental:
      return "incremental";
    case cmSwiftCompileMode::Singlefile:
      return "singlefile";
  }
  return "unknown";
}

// Match compiler placeholder expansion: the language's target option is a
// prefix, which may join the target (--target=) or end in a separating space.
// Keep it with compiler invocations, before user flags, on compiles and links;
// archive tools do not accept compiler target options.
void ReprobuildAppendCompilerTargetArgs(std::vector<std::string>& args,
                                        cmMakefile const* mf,
                                        std::string const& lang)
{
  std::string const target =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_TARGET"));
  std::string const option =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILE_OPTIONS_TARGET"));
  if (!target.empty() && !option.empty()) {
    ReprobuildAppendParsed(args, cmStrCat(option, target));
  }
}

void ReprobuildAppendCommonCompileArgs(std::vector<std::string>& args,
                                       cmLocalGenerator* lg,
                                       cmGeneratorTarget* gt,
                                       std::string const& config,
                                       std::string const& lang)
{
  ReprobuildAppendCompilerTargetArgs(args, lg->GetMakefile(), lang);
  std::string flags;
  lg->GetTargetCompileFlags(gt, config, lang, flags, "");
  ReprobuildAppendParsed(args, flags);

  std::vector<std::string> definitions;
  gt->GetCompileDefinitions(definitions, config, lang);
  for (std::string const& def : definitions) {
    args.push_back(cmStrCat("-D", def));
  }

  std::vector<std::string> includes;
  lg->GetIncludeDirectories(includes, gt, lang, config);
  for (std::string const& include : includes) {
    args.push_back(cmStrCat("-I", include));
  }
}

void ReprobuildAppendSourcePropertyCompileArgs(std::vector<std::string>& args,
                                               cmLocalGenerator* lg,
                                               cmGeneratorTarget* gt,
                                               cmSourceFile const* source,
                                               std::string const& config,
                                               std::string const& lang)
{
  cmGeneratorExpressionInterpreter genexInterpreter(lg, config, gt, lang);

  std::string const compileFlagsProp("COMPILE_FLAGS");
  if (cmValue compileFlags = source->GetProperty(compileFlagsProp)) {
    ReprobuildAppendParsed(
      args, genexInterpreter.Evaluate(*compileFlags, compileFlagsProp));
  }

  std::string const compileOptionsProp("COMPILE_OPTIONS");
  if (cmValue compileOptions = source->GetProperty(compileOptionsProp)) {
    ReprobuildAppendOptionList(
      args, genexInterpreter.Evaluate(*compileOptions, compileOptionsProp));
  }

  if (auto const* fileSet =
        gt->GetGeneratorFileSets()->GetFileSetForSource(config, source)) {
    auto options = fileSet->BelongsTo(gt)
      ? fileSet->GetCompileOptions(config, lang)
      : fileSet->GetInterfaceCompileOptions(config, lang);
    for (BT<std::string> const& option : options) {
      ReprobuildAppendOptionList(args, option.Value);
    }
  }
}

std::string ReprobuildSwiftOutputMapPath(std::string const& binaryDir,
                                         cmGeneratorTarget* gt,
                                         std::string const& config,
                                         bool multiConfig)
{
  std::string const suffix =
    config.empty() ? std::string() : cmStrCat("/", config);
  return ReprobuildConfigFullPath(
    binaryDir,
    cmStrCat(gt->GetSupportDirectory(), suffix, "/output-file-map.json"),
    config, multiConfig);
}

std::string ReprobuildSwiftDepsPath(std::string const& binaryDir,
                                    cmGeneratorTarget* gt,
                                    cmSourceFile const* source,
                                    std::string const& objectRel)
{
  if (source) {
    if (cmValue value = source->GetProperty("Swift_DEPENDENCIES_FILE")) {
      return ReprobuildOutputPath(
        binaryDir, gt->Makefile->GetCurrentBinaryDirectory(), *value);
    }
  }
  return cmStrCat(objectRel, ".swiftdeps");
}

std::string ReprobuildSwiftDiagnosticsPath(std::string const& binaryDir,
                                           cmGeneratorTarget* gt,
                                           cmSourceFile const* source,
                                           std::string const& objectRel)
{
  if (source) {
    if (cmValue value = source->GetProperty("Swift_DIAGNOSTICS_FILE")) {
      return ReprobuildOutputPath(
        binaryDir, gt->Makefile->GetCurrentBinaryDirectory(), *value);
    }
  }
  return cmStrCat(objectRel, ".dia");
}

bool ReprobuildWriteSwiftOutputMap(
  std::string const& path, std::string const& binaryDir, cmGeneratorTarget* gt,
  std::vector<cmSourceFile const*> const& swiftSources,
  std::vector<std::string> const& objectRels, std::string const& config)
{
  cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(path));
  cmsys::ofstream out(path.c_str());
  if (!out) {
    return false;
  }
  std::string targetDepsPath;
  if (cmValue value = gt->GetProperty("Swift_DEPENDENCIES_FILE")) {
    targetDepsPath = ReprobuildOutputPath(
      binaryDir, gt->Makefile->GetCurrentBinaryDirectory(), *value);
  } else {
    std::string const suffix =
      config.empty() ? std::string() : cmStrCat("/", config);
    targetDepsPath =
      ReprobuildRelativeTo(binaryDir,
                           cmStrCat(gt->GetSupportDirectory(), suffix, "/",
                                    gt->GetName(), ".swiftdeps"));
  }
  out << "{\n"
      << "  \"\": {\n"
      << "    \"swift-dependencies\": " << ReprobuildJsonEscape(targetDepsPath)
      << "\n"
      << "  }";
  for (std::size_t i = 0; i < swiftSources.size(); ++i) {
    std::string const& objectRel = objectRels[i];
    std::string const depRel = cmStrCat(objectRel, ".d");
    out << ",\n  " << ReprobuildJsonEscape(swiftSources[i]->GetFullPath())
        << ": {\n"
        << "    \"object\": " << ReprobuildJsonEscape(objectRel) << ",\n"
        << "    \"dependencies\": " << ReprobuildJsonEscape(depRel) << ",\n"
        << "    \"swift-dependencies\": "
        << ReprobuildJsonEscape(ReprobuildSwiftDepsPath(
             binaryDir, gt, swiftSources[i], objectRel))
        << ",\n"
        << "    \"diagnostics\": "
        << ReprobuildJsonEscape(ReprobuildSwiftDiagnosticsPath(
             binaryDir, gt, swiftSources[i], objectRel))
        << "\n"
        << "  }";
  }
  out << "\n}\n";
  return true;
}

std::vector<std::string> ReprobuildEvaluateCleanFiles(
  cmLocalGenerator* lg, std::string const& config, cmValue value)
{
  if (!value) {
    return {};
  }
  cmList files{ cmGeneratorExpression::Evaluate(*value, lg, config) };
  return std::vector<std::string>(files.begin(), files.end());
}

std::string ReprobuildOutputPath(std::string const& binaryDir,
                                 std::string const& baseDir,
                                 std::string const& path)
{
  return ReprobuildRelativeTo(binaryDir,
                              cmSystemTools::CollapseFullPath(path, baseDir));
}

std::string ReprobuildCustomDepfilePath(std::string const& binaryDir,
                                        cmLocalGenerator* lg,
                                        cmCustomCommandGenerator const& ccg)
{
  std::string depfile = ccg.GetDepfile();
  if (depfile.empty()) {
    return std::string();
  }
  std::string const base = ccg.GetWorkingDirectory().empty()
    ? lg->GetCurrentBinaryDirectory()
    : ccg.GetWorkingDirectory();
  return ReprobuildOutputPath(binaryDir, base, depfile);
}

// Rewrites the argv of one command of a custom command in place; the second
// argument is the index of the command's own argv[0] (after any emulator).
using ReprobuildArgvRewrite =
  std::function<void(std::vector<std::string>&, std::size_t)>;

// One argument of a custom command as a wrapper script writes it. The
// wrapper is a `#!/bin/sh` script the engine runs directly, so the argument
// is escaped for that shell and for nothing else.
//
// `cmCustomCommandGenerator::EscapeArgument` cannot be used for a VERBATIM
// argument: it escapes for the generator's build tool, and with
// `LinkScriptShell` false that means `Shell_Flag_Make`, which writes each
// `$` as `$$` for a make tool (or Ninja) to turn back into `$`. No such
// tool stands between this script and `sh`, so `a$b` reached the command
// as `a$` (`\$` then the empty `$b`). It also writes a `$(VAR)` make
// variable reference bare, which `sh` runs as a command substitution.
// Instead a VERBATIM argument is single-quoted, which `sh` hands over byte
// for byte, `$(VAR)` included, so the wrapper runs the argv an inlined
// action runs and the Ninja generators run. A shell operator stays bare, as
// `cmOutputConverter::EscapeForShell` leaves it for every generator, so
// `COMMAND gen > out` still redirects.
//
// A non-VERBATIM argument keeps CMake's old-style escaping (only spaces
// escaped, no `$$`), so the shell interprets it as it does under every
// generator.
std::string ReprobuildCustomCommandArgument(
  cmCustomCommandGenerator const& ccg, std::string const& arg)
{
  if (ccg.GetCC().GetEscapeOldStyle()) {
    return ccg.EscapeArgument(arg);
  }
  if (cmOutputConverter::IsShellOperator(arg)) {
    return arg;
  }
  return ReprobuildShellSingleQuote(arg);
}

// The shell command lines of `ccg`'s commands for a wrapper script: each is
// `cmCustomCommandGenerator::GetArgv`, passed through `rewrite` when given,
// each argument quoted by ReprobuildCustomCommandArgument. Building the
// lines from the argv, not from GetCommand and AppendArguments, lets
// `rewrite` see each argument and its position, so the wrapper and an
// inlined action (which runs the rewritten argv directly) run the same
// command.
std::vector<std::string> ReprobuildCustomCommandLines(
  cmCustomCommandGenerator const& ccg, bool echoComment,
  std::string const& defaultWorkingDirectory,
  ReprobuildArgvRewrite const& rewrite = {})
{
  std::vector<std::string> commandLines;
  if (echoComment) {
    if (cm::optional<std::string> comment = ccg.GetComment()) {
      commandLines.push_back(
        cmStrCat("echo ", ReprobuildShellSingleQuote(*comment)));
    }
  }
  for (unsigned int i = 0; i < ccg.GetNumberOfCommands(); ++i) {
    std::string workingDirectory = ccg.GetWorkingDirectory();
    if (workingDirectory.empty()) {
      workingDirectory = defaultWorkingDirectory;
    }
    std::string commandLine;
    if (!workingDirectory.empty()) {
      commandLine += "cd ";
      commandLine += ReprobuildShellSingleQuote(workingDirectory);
      commandLine += " && ";
    }
    std::size_t commandIndex = 0;
    std::vector<std::string> argv = ccg.GetArgv(i, &commandIndex);
    if (rewrite) {
      rewrite(argv, commandIndex);
    }
    commandLine += ReprobuildShellSingleQuote(argv.front());
    for (std::size_t j = 1; j < argv.size(); ++j) {
      commandLine += " ";
      commandLine += ReprobuildCustomCommandArgument(ccg, argv[j]);
    }
    commandLines.push_back(commandLine);
  }
  return commandLines;
}

// Whether `arg`, written into a wrapper script the way
// `cmCustomCommandGenerator::AppendArguments` writes a non-VERBATIM
// argument (only spaces backslash-escaped), reaches the command as exactly
// `arg`. An empty argument disappears, and any other POSIX sh special
// character is interpreted: `>` redirects, `$X` expands, `*` globs, `;`
// chains, a leading `~` or `#` is a home path or a comment, and `NAME=v`
// as the first word is an assignment. Ninja and Makefile generators run
// such a command through `/bin/sh -c`, so an argument that fails this test
// does not mean what it says, and the command cannot be launched directly.
// https://pubs.opengroup.org/onlinepubs/9799919799/utilities/V3_chap02.html
bool ReprobuildOldStyleArgumentIsLiteral(std::string const& arg, bool first)
{
  if (arg.empty() || arg.front() == '~' || arg.front() == '#') {
    return false;
  }
  if (first && arg.find('=') != std::string::npos) {
    return false;
  }
  return arg.find_first_of("|&;<>()$`\\\"'*?[]{}!^%\t\n\r") ==
    std::string::npos;
}

// The argv command `c` of `ccg` runs, for launching it directly
// (`inlineExecCall`) instead of through a wrapper script. Returns empty when
// the command cannot be launched directly with the meaning it has in a
// shell, so the caller keeps the wrapper.
//
// The argv is `cmCustomCommandGenerator::GetArgv`: the cross-compiling
// emulator, argv[0] resolved to the executable target's location for the
// command config, and every argument with its generator expressions
// evaluated for the (command, output) config pair. It is what the wrapper
// script quotes, so the two paths run the same command. Before this the
// arguments were copied from the custom command's raw command line, so
// `$<CONFIG>`, `$<TARGET_FILE:...>`, `$<COMMAND_CONFIG:...>` and
// `$<OUTPUT_CONFIG:...>` reached the tool as literal text, and an emulator's
// own arguments were dropped.
//
// VERBATIM arguments are single-quoted in the wrapper, so the shell hands
// them over unchanged, with one exception every generator makes on
// purpose: a shell operator (`>`, `|`, `&&`, ...) is written bare, so
// `COMMAND gen > out` redirects, and keeps the wrapper. A `$(VAR)` in a
// VERBATIM argument is literal text in the wrapper too (see
// ReprobuildCustomCommandArgument), so it does not keep the wrapper.
// Non-VERBATIM arguments are written with only spaces escaped, and are
// inlined only when each is literal (see
// ReprobuildOldStyleArgumentIsLiteral).
std::vector<std::string> ReprobuildCustomCommandArgv(
  cmCustomCommandGenerator const& ccg, unsigned int c,
  std::size_t& commandIndex)
{
  if (c >= ccg.GetNumberOfCommands() || ccg.GetCommand(c).empty()) {
    return {};
  }
  cmCustomCommand const& cc = ccg.GetCC();
  std::vector<std::string> argv = ccg.GetArgv(c, &commandIndex);
  for (std::size_t j = 0; j < argv.size(); ++j) {
    std::string const& arg = argv[j];
    if (cmOutputConverter::IsShellOperator(arg)) {
      return {};
    }
    if (cc.GetEscapeOldStyle() &&
        !ReprobuildOldStyleArgumentIsLiteral(arg, j == 0)) {
      return {};
    }
  }
  return argv;
}

// Replaces every occurrence of the path `from` in `text` with `to`, where
// the occurrence is a whole path: the characters on either side of it are
// not ones a path component can continue with. A plain substring replace
// would also rewrite `<dir>/gen` inside `<dir>/generated.c` or
// `<dir>/gen/out.txt`.
void ReprobuildReplacePath(std::string& text, std::string const& from,
                           std::string const& to)
{
  if (from.empty()) {
    return;
  }
  auto continuesPath = [](char ch) {
    return std::isalnum(static_cast<unsigned char>(ch)) || ch == '.' ||
      ch == '_' || ch == '-' || ch == '+' || ch == '~' || ch == '/';
  };
  std::string::size_type pos = 0;
  while ((pos = text.find(from, pos)) != std::string::npos) {
    std::string::size_type const after = pos + from.size();
    bool const boundaryBefore = pos == 0 || !continuesPath(text[pos - 1]);
    bool const boundaryAfter =
      after == text.size() || !continuesPath(text[after]);
    if (boundaryBefore && boundaryAfter) {
      text.replace(pos, from.size(), to);
      pos += to.size();
    } else {
      pos = after;
    }
  }
}

bool ReprobuildWriteDyndepActionMap(
  std::string const& path,
  std::vector<std::pair<std::string, std::string>> const& entries)
{
  cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(path));
  cmsys::ofstream out(path.c_str());
  if (!out) {
    return false;
  }
  for (auto const& entry : entries) {
    out << entry.first << "\t" << entry.second << "\n";
  }
  return true;
}

// The target dependency information `cmake -E cmake_ninja_dyndep` collates a
// target's scanner outputs with, as the Ninja generator writes it
// (cmNinjaTargetGenerator::WriteTargetDependInfo).
//
// `linkedTargetDirs` are the directories holding the module maps of the
// targets whose modules this target's compiles may import, and
// `nativeTargetDir`, for a BMI-only target CMake synthesized from a target of
// this project, that target's (see ReprobuildCxxModuleCollation).
// `compileOutputs` maps each source the target compiles to the file its
// compile writes, the `-o` its scan is given too: the scanner names that file
// as the primary output, so the collation's entries are keyed by it. The C++
// module entries say which sources provide the module of a CXX_MODULES file
// set, with its visibility, and which compiles write only a BMI. BMI
// installation and module metadata for exports are not generated, so
// `bmi-installation` and `exports` stay empty.
bool ReprobuildWriteTargetDependInfo(
  std::string const& path, cmGeneratorTarget* gt, cmLocalGenerator* lg,
  std::string const& lang, std::string const& config,
  std::vector<std::string> const& linkedTargetDirs,
  std::string const& nativeTargetDir,
  std::map<cmSourceFile const*, std::string> const& compileOutputs)
{
  cmMakefile const* mf = lg->GetMakefile();
  Json::Value tdi(Json::objectValue);
  tdi["language"] = lang;
  tdi["compiler-id"] =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_ID"));
  tdi["compiler-simulate-id"] =
    mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_SIMULATE_ID"));
  tdi["compiler-frontend-variant"] = mf->GetSafeDefinition(
    cmStrCat("CMAKE_", lang, "_COMPILER_FRONTEND_VARIANT"));
  std::string moduleDir;
  if (lang == "Fortran") {
    moduleDir = gt->GetFortranModuleDirectory(mf->GetHomeOutputDirectory());
  } else {
    moduleDir = gt->ObjectDirectory;
  }
  if (moduleDir.empty()) {
    moduleDir = mf->GetCurrentBinaryDirectory();
  }
  tdi["module-dir"] = moduleDir;
  if (lang == "Fortran") {
    tdi["submodule-sep"] =
      mf->GetSafeDefinition("CMAKE_Fortran_SUBMODULE_SEP");
    tdi["submodule-ext"] =
      mf->GetSafeDefinition("CMAKE_Fortran_SUBMODULE_EXT");
  }
  tdi["dir-cur-bld"] = mf->GetCurrentBinaryDirectory();
  tdi["dir-cur-src"] = mf->GetCurrentSourceDirectory();
  tdi["dir-top-bld"] = mf->GetHomeOutputDirectory();
  tdi["dir-top-src"] = mf->GetHomeDirectory();
  Json::Value& includeDirs = tdi["include-dirs"] = Json::arrayValue;
  std::vector<std::string> includes;
  lg->GetIncludeDirectories(includes, gt, lang, config);
  for (std::string const& include : includes) {
    includeDirs.append(include);
  }
  Json::Value& linkedDirs = tdi["linked-target-dirs"] = Json::arrayValue;
  for (std::string const& dir : linkedTargetDirs) {
    linkedDirs.append(dir);
  }
  tdi["forward-modules-from-target-dirs"] = Json::arrayValue;
  if (!nativeTargetDir.empty()) {
    tdi["native-target-dir"] = nativeTargetDir;
  }
  if (lang == "CXX") {
    auto const outputFor = [&compileOutputs](cmSourceFile const* source,
                                             std::string const&) {
      auto const it = compileOutputs.find(source);
      return it != compileOutputs.end() ? it->second : std::string();
    };
    cmDyndepGeneratorCallbacks callbacks;
    callbacks.ObjectFilePath = outputFor;
    callbacks.BmiFilePath = outputFor;
    Json::Value collation(Json::objectValue);
    cmDyndepCollation::AddCollationInformation(collation, gt, config,
                                               callbacks);
    tdi["sources"] = collation["sources"];
    tdi["cxx-modules"] = collation["cxx-modules"];
  } else {
    tdi["sources"] = Json::objectValue;
    tdi["cxx-modules"] = Json::objectValue;
  }
  tdi["bmi-installation"] = Json::nullValue;
  tdi["exports"] = Json::arrayValue;

  cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(path));
  cmsys::ofstream out(path.c_str());
  if (!out) {
    return false;
  }
  out << tdi;
  return static_cast<bool>(out);
}

// Where `cmake -E cmake_ninja_dyndep` writes a target's dyndep file. It
// writes the target's collated module map beside it, as `<lang>Modules.json`,
// and the targets that import the target's modules read that map from the
// directory they name in their `linked-target-dirs`. The file is therefore
// one per target: it lies in the target's support directory, where the
// Ninja generator puts it.
std::string ReprobuildDyndepCollationPath(std::string const& binaryDir,
                                          cmGeneratorTarget const* gt,
                                          std::string const& lang,
                                          std::string const& config,
                                          bool multiConfig)
{
  return ReprobuildConfigFullPath(
    binaryDir, cmStrCat(gt->GetSupportDirectory(), "/", lang, ".dd"), config,
    multiConfig);
}

std::string ReprobuildCollatedModuleMapPath(std::string const& ddRel,
                                            std::string const& lang)
{
  return cmStrCat(cmSystemTools::GetFilenamePath(ddRel), "/", lang,
                  "Modules.json");
}

// The file a BMI-only compile writes, named as the Ninja generator names it
// (cmNinjaTargetGenerator::GetBmiFilePath): in the target's object
// directory, after the module the source provides when the target's
// IMPORTED_CXX_MODULES_<CONFIG> lists it, and after the source's path
// otherwise.
std::string ReprobuildBmiOnlyOutputPath(std::string const& binaryDir,
                                        cmGeneratorTarget const* gt,
                                        cmSourceFile const* source,
                                        std::string const& config,
                                        bool multiConfig)
{
  ImportedCxxModuleLookup lookup;
  lookup.Initialize(gt->GetSafeProperty(
    cmStrCat("IMPORTED_CXX_MODULES_", cmSystemTools::UpperCase(config))));
  return ReprobuildConfigFullPath(
    binaryDir,
    cmStrCat(gt->GetObjectDirectory(config),
             lookup.BmiNameForSource(source->GetFullPath())),
    config, multiConfig);
}

// A compile whose C++ source is scanned for module dependencies, as the
// target loop of cmGlobalReprobuildGenerator::Generate emits it: the source,
// the file the compile writes (an object, or the BMI of a BMI-only source),
// the scanner output beside that file, the compile's action, and whether the
// source is in a CXX_MODULES file set. Only such a source can provide a
// module that another target imports.
struct ReprobuildCxxScannedCompile
{
  std::string SourcePath;
  std::string OutputRel;
  std::string DdiRel;
  std::string ActionId;
  bool InModuleFileSet = false;
};

std::vector<ReprobuildCxxScannedCompile> ReprobuildCxxScannedCompiles(
  std::string const& binaryDir, cmGeneratorTarget* gt,
  std::string const& config, std::string const& configSuffix, bool multiConfig)
{
  std::vector<ReprobuildCxxScannedCompile> compiles;
  auto const add = [&](cmSourceFile const* source, std::string outputRel) {
    ReprobuildCxxScannedCompile compile;
    compile.SourcePath = source->GetFullPath();
    compile.DdiRel = cmStrCat(outputRel, ".ddi");
    compile.ActionId = ReprobuildSafeId(
      cmStrCat("compile-", gt->GetName(), "-", outputRel, configSuffix));
    cmGeneratorFileSet const* fs = gt->GetFileSetForSource(config, source);
    compile.InModuleFileSet =
      fs && fs->GetType() == cm::FileSetMetadata::CXX_MODULES;
    compile.OutputRel = std::move(outputRel);
    compiles.push_back(std::move(compile));
  };
  std::vector<cmSourceFile const*> sources;
  gt->GetObjectSources(sources, config);
  for (cmSourceFile const* source : sources) {
    if (source->GetLanguage() == "CXX" &&
        gt->NeedDyndepForSource("CXX", config, source)) {
      add(source,
          ReprobuildConfigFullPath(binaryDir,
                                   cmStrCat(gt->GetObjectDirectory(config),
                                            gt->GetObjectName(source)),
                                   config, multiConfig));
    }
  }
  std::vector<cmSourceFile const*> bmiOnlySources;
  gt->GetCxxModuleSources(bmiOnlySources, config);
  for (cmSourceFile const* source : bmiOnlySources) {
    add(
      source,
      ReprobuildBmiOnlyOutputPath(binaryDir, gt, source, config, multiConfig));
  }
  return compiles;
}

// The targets whose C++ modules a target's compiles may import: the targets
// in its link closure that have C++ module sources, each replaced by the
// BMI-only target CMake synthesized for the importer where there is one, as
// cmCommonTargetGenerator::GetLinkedTargetDirectories selects them for the
// Ninja generator's collation.
std::vector<cmGeneratorTarget*> ReprobuildLinkedCxxModuleTargets(
  cmGlobalGenerator const* gg, cmGeneratorTarget const* gt,
  std::string const& config)
{
  std::vector<cmGeneratorTarget*> linked;
  cmComputeLinkInformation* cli = gt->GetLinkInformation(config);
  if (!cli) {
    return linked;
  }
  auto const findSyntheticTarget =
    [gt,
     &config](cmGeneratorTarget const* linkee) -> cmGeneratorTarget const* {
    auto const& synthDeps = gt->GetSyntheticDeps(config);
    auto const it = synthDeps.find(linkee);
    if (it != synthDeps.end() && !it->second.empty()) {
      return it->second.front();
    }
    // A target linked through another one may have its BMI-only target
    // among the synthetic dependencies of that one's.
    std::vector<cmGeneratorTarget const*> pending;
    std::set<cmGeneratorTarget const*> visited;
    for (auto const& dep : synthDeps) {
      for (cmGeneratorTarget const* synth : dep.second) {
        if (synth && visited.insert(synth).second) {
          pending.push_back(synth);
        }
      }
    }
    while (!pending.empty()) {
      cmGeneratorTarget const* current = pending.back();
      pending.pop_back();
      auto const& transitive = current->GetSyntheticDeps(config);
      auto const found = transitive.find(linkee);
      if (found != transitive.end() && !found->second.empty()) {
        return found->second.front();
      }
      for (auto const& entry : transitive) {
        for (cmGeneratorTarget const* synth : entry.second) {
          if (synth && visited.insert(synth).second) {
            pending.push_back(synth);
          }
        }
      }
    }
    return nullptr;
  };
  std::set<cmGeneratorTarget const*> emitted;
  auto const addLinkedTarget = [&](cmGeneratorTarget const* linkee) {
    if (!linkee) {
      return;
    }
    cmGeneratorTarget const* mapped = linkee;
    if (cmGeneratorTarget const* synth = findSyntheticTarget(linkee)) {
      mapped = synth;
    }
    if (!mapped->IsImported() &&
        // A target built after this one, in a cycle of static libraries,
        // provides nothing this one can import.
        gg->TargetOrderIndexLess(mapped, gt) &&
        (mapped->GetType() != cmStateEnums::INTERFACE_LIBRARY ||
         mapped->IsSynthetic()) &&
        mapped->HaveCxx20ModuleSources() && emitted.insert(mapped).second) {
      linked.push_back(const_cast<cmGeneratorTarget*>(mapped));
    }
  };
  for (cmComputeLinkInformation::Item const& item : cli->GetItems()) {
    addLinkedTarget(item.Target);
  }
  for (cmGeneratorTarget const* target : cli->GetExternalObjectTargets()) {
    addLinkedTarget(target);
  }
  return linked;
}

// How a target's C++ module collation reaches the modules of other targets.
//
// `cmake -E cmake_ninja_dyndep` reads the module map of each target named in
// `LinkedTargetDirs` (and, for a BMI-only target CMake synthesized from a
// target of this project, the map of that target, `NativeTargetDir`), so the
// collation depends on the collations that write them (`CollationDeps`,
// `CollationInputs`). The fragment converter resolves each module a scanned
// source imports to the compile that writes its BMI, among the scanner
// outputs it is given: it is given, beside the target's own, those of the
// compiles that may provide a module to the target or to a provider of one
// (`ImportableCompiles`, the CXX_MODULES sources of the linked targets and
// of theirs), one compile per source, since it rejects two providers of a
// module. A compile that imports from a linked target reads a BMI an action
// of that target writes; the BMI-producing compiles of the linked targets
// (`ProviderCompileIds`) are therefore dependencies of the target's scanned
// compiles, as the Ninja generator orders a target's compiles after the
// BMI-only targets it links, and the dependencies the fragment adds then
// name actions of the selected graph.
struct ReprobuildCxxModuleCollation
{
  std::vector<std::string> LinkedTargetDirs;
  std::string NativeTargetDir;
  std::vector<std::string> CollationDeps;
  std::vector<std::string> CollationInputs;
  std::vector<std::string> ProviderCompileIds;
  std::vector<ReprobuildCxxScannedCompile> ImportableCompiles;
};

ReprobuildCxxModuleCollation ReprobuildCxxModuleCollationFor(
  cmGlobalGenerator const* gg, std::string const& binaryDir,
  cmGeneratorTarget* gt, std::string const& config,
  std::string const& configSuffix, bool multiConfig)
{
  ReprobuildCxxModuleCollation collation;
  std::string const lang = "CXX";
  auto const scannedCompiles = [&](cmGeneratorTarget* target) {
    return ReprobuildCxxScannedCompiles(binaryDir, target, config,
                                        configSuffix, multiConfig);
  };
  // A target with no scanned compile has no collation and no module map; the
  // targets the Reprobuild generator emits a collation for are the others.
  auto const addCollationOf = [&](cmGeneratorTarget const* target) {
    std::string const ddRel = ReprobuildDyndepCollationPath(
      binaryDir, target, lang, config, multiConfig);
    ReprobuildAppendUnique(
      collation.CollationDeps,
      ReprobuildSafeId(
        cmStrCat("dyndep-", target->GetName(), "-", lang, configSuffix)));
    ReprobuildAppendUnique(collation.CollationInputs,
                           ReprobuildCollatedModuleMapPath(ddRel, lang));
    return cmStrCat(binaryDir, "/", cmSystemTools::GetFilenamePath(ddRel));
  };

  // CMake synthesizes a BMI-only target of a module library for each target
  // that imports from it (and for each of those that links it again), so
  // several of the targets reached here may compile the same module source.
  // The compile the converter is given for a source is the one the module
  // map `cmake -E cmake_ninja_dyndep` collates names: the target's own, else
  // the last linked target's, as a later linked target's module map entry
  // replaces an earlier one's. A source no linked target compiles is taken
  // from the first target that compiles it among those the linked targets
  // link; the converter needs it only to resolve their own imports.
  std::set<std::string> ownSources;
  for (ReprobuildCxxScannedCompile const& compile : scannedCompiles(gt)) {
    ownSources.insert(compile.SourcePath);
  }
  std::map<std::string, std::size_t> importableBySource;
  auto const addImportable = [&](ReprobuildCxxScannedCompile compile,
                                 bool replaceEarlier) {
    if (!compile.InModuleFileSet || ownSources.count(compile.SourcePath)) {
      return;
    }
    auto const found = importableBySource.find(compile.SourcePath);
    if (found == importableBySource.end()) {
      importableBySource.emplace(compile.SourcePath,
                                 collation.ImportableCompiles.size());
      collation.ImportableCompiles.push_back(std::move(compile));
    } else if (replaceEarlier) {
      collation.ImportableCompiles[found->second] = std::move(compile);
    }
  };

  std::set<cmGeneratorTarget const*> visited = { gt };
  std::deque<cmGeneratorTarget*> pending;
  for (cmGeneratorTarget* linked :
       ReprobuildLinkedCxxModuleTargets(gg, gt, config)) {
    std::vector<ReprobuildCxxScannedCompile> compiles =
      scannedCompiles(linked);
    if (compiles.empty()) {
      continue;
    }
    collation.LinkedTargetDirs.push_back(addCollationOf(linked));
    for (ReprobuildCxxScannedCompile& compile : compiles) {
      if (compile.InModuleFileSet) {
        ReprobuildAppendUnique(collation.ProviderCompileIds, compile.ActionId);
      }
      addImportable(std::move(compile), true);
    }
    if (visited.insert(linked).second) {
      pending.push_back(linked);
    }
  }
  while (!pending.empty()) {
    cmGeneratorTarget* current = pending.front();
    pending.pop_front();
    for (cmGeneratorTarget* next :
         ReprobuildLinkedCxxModuleTargets(gg, current, config)) {
      if (!visited.insert(next).second) {
        continue;
      }
      std::vector<ReprobuildCxxScannedCompile> compiles =
        scannedCompiles(next);
      if (compiles.empty()) {
        continue;
      }
      for (ReprobuildCxxScannedCompile& compile : compiles) {
        addImportable(std::move(compile), false);
      }
      pending.push_back(next);
    }
  }
  for (ReprobuildCxxScannedCompile const& compile :
       collation.ImportableCompiles) {
    ReprobuildAppendUnique(collation.CollationInputs, compile.DdiRel);
  }

  // The target CMake synthesized this one from may itself be a BMI-only
  // target, which the Reprobuild generator collates too.
  if (gt->IsSynthetic()) {
    cmGeneratorTarget* native =
      gt->GetLocalGenerator()->FindGeneratorTargetToUse(
        gt->Target->GetTemplateName());
    if (native && !native->IsImported() &&
        (native->GetType() != cmStateEnums::INTERFACE_LIBRARY ||
         (native->IsSynthetic() && native->HaveCxx20ModuleSources())) &&
        !scannedCompiles(native).empty()) {
      collation.NativeTargetDir = addCollationOf(native);
    }
  }
  return collation;
}

struct ReprobuildAction
{
  std::string Id;
  std::string Var;
  std::string ToolId;
  std::vector<std::string> Args;
  std::vector<std::string> Inputs;
  std::vector<std::string> Outputs;
  std::vector<std::string> OptionalOutputs;
  std::vector<std::string> Deps;
  std::string Depfile;
  std::string DynamicDepsFile;
  std::string Pool;
  std::string ResponseFile;
  std::string CompileDirectory;
  std::string CompileCommand;
  std::string CompileFile;
  bool Cacheable = true;

  // When `Inline` is true, the action is emitted as
  // `inlineExecCall(@argv, cwd)` instead of `publicCliCall(<package>, …)`,
  // and no synthetic per-action package is added to `uses:` or written as a
  // wrapper script. The engine's `reprobuild.builtin.exec` lowering takes
  // over and launches `InlineArgv` directly. Used for CMake custom commands
  // and other build edges whose absolute argv is fully known at generate
  // time and that do not need a typed-tool identity.
  bool Inline = false;
  std::vector<std::string> InlineArgv;
  std::string InlineCwd;
};

// Moves the tail `rspArgs` of `action`'s line into a response file read by
// `reader`: writes the file, declares it as an input, and starts the process
// with the reader's flag and the file in place of those arguments, both in
// `Args` (the tool-profile path) and in the inline argv, which ends with
// them. Returns false when the file cannot be written.
bool ReprobuildMoveLineToResponseFile(
  ReprobuildAction& action, std::vector<std::string> const& rspArgs,
  ReprobuildResponseFileReader const& reader, std::string const& binaryDir,
  std::string& error)
{
  action.ResponseFile = ReprobuildResponseFilePath(action.Id);
  std::string const rspFull = cmStrCat(binaryDir, "/", action.ResponseFile);
  if (!ReprobuildWriteResponseFile(rspFull, rspArgs, reader.Quoting)) {
    error = cmStrCat("Could not write Reprobuild response file: ", rspFull);
    return false;
  }
  std::vector<std::string> const rspArgv = reader.Argv(action.ResponseFile);
  action.Args = rspArgv;
  action.Inputs.push_back(action.ResponseFile);
  if (action.Inline && action.InlineArgv.size() > rspArgs.size() &&
      std::equal(rspArgs.rbegin(), rspArgs.rend(),
                 action.InlineArgv.rbegin())) {
    action.InlineArgv.resize(action.InlineArgv.size() - rspArgs.size());
    cm::append(action.InlineArgv, rspArgv);
  } else if (action.Inline) {
    error = cmStrCat("Reprobuild cannot pass action '", action.Id,
                     "' its response file: its inline line does not end "
                     "with the arguments the response file holds.");
    return false;
  }
  return true;
}

struct ReprobuildHcrObject
{
  std::string Source;
  std::string Object;
  std::string CompileAction;
  std::string Language;
};

struct ReprobuildTarget
{
  std::string BaseName;
  std::string Name;
  std::string Var;
  std::string OutputConfig;
  std::string CommandConfig;
  std::vector<ReprobuildAction> CustomActions;
  std::vector<ReprobuildAction> CompileActions;
  std::vector<ReprobuildAction> PreBuildActions;
  std::vector<ReprobuildAction> PreLinkActions;
  std::vector<ReprobuildAction> SymlinkActions;
  std::vector<ReprobuildAction> PostBuildActions;
  ReprobuildAction LinkAction;
  ReprobuildAction UtilityAction;
  std::vector<std::string> ObjectOutputs;
  std::vector<std::string> TargetDeps;
  std::vector<ReprobuildHcrObject> HcrObjects;
  std::string HcrProfile;
  std::string HcrLinkOutput;
  std::string HcrLinkGraph;
  std::string HcrLinkGraphAction;
  bool IsUtility = false;
  bool HasLinkAction = false;
  bool IncludeInAll = true;
  bool IsCrossConfig = false;
  bool HcrEnabled = false;
};

struct ReprobuildPool
{
  std::string Name;
  unsigned int Capacity = 1;
};

struct ReprobuildConfigPair
{
  std::string OutputConfig;
  std::string CommandConfig;
  bool IsCrossConfig = false;
};

std::string ReprobuildConfigSuffix(std::string const& outputConfig,
                                   std::string const& commandConfig,
                                   bool multiConfig)
{
  if (!multiConfig) {
    return "";
  }
  if (outputConfig == commandConfig) {
    return cmStrCat("-", outputConfig);
  }
  return cmStrCat("-", outputConfig, "-from-", commandConfig);
}

std::string ReprobuildTargetName(std::string const& baseName,
                                 std::string const& outputConfig,
                                 std::string const& commandConfig,
                                 bool multiConfig)
{
  if (!multiConfig) {
    return baseName;
  }
  if (outputConfig == commandConfig) {
    return cmStrCat(baseName, ":", outputConfig);
  }
  return cmStrCat(baseName, ":", outputConfig, ":", commandConfig);
}

std::string ReprobuildConfigPath(std::string const& rel,
                                 std::string const& config, bool multiConfig)
{
  if (!multiConfig || config.empty() || rel.empty() ||
      cmSystemTools::FileIsFullPath(rel)) {
    return rel;
  }
  if (rel == config || cmHasPrefix(rel, cmStrCat(config, "/"))) {
    return rel;
  }
  if (cmHasLiteralPrefix(rel, "CMakeFiles/reprobuild/")) {
    return rel;
  }
  std::string::size_type dirPos = rel.find(".dir/");
  if (cmHasLiteralPrefix(rel, "CMakeFiles/") && dirPos != std::string::npos) {
    dirPos += 5;
    if (cmHasPrefix(rel.substr(dirPos), cmStrCat(config, "/"))) {
      return rel;
    }
    return cmStrCat(rel.substr(0, dirPos), config, "/", rel.substr(dirPos));
  }
  return cmStrCat(config, "/", rel);
}

std::string ReprobuildConfigFullPath(std::string const& binaryDir,
                                     std::string const& fullPath,
                                     std::string const& config,
                                     bool multiConfig)
{
  std::string rel = ReprobuildRelativeTo(binaryDir, fullPath);
  return ReprobuildConfigPath(rel, config, multiConfig);
}

// M27: Path resolver for ``add_custom_command`` OUTPUT/BYPRODUCTS/DEPENDS
// and for ``add_library(... external.obj)`` source paths whose file is
// produced by a user-controlled COMMAND argv (i.e. an attached custom
// command). For these paths Reprobuild must NOT add a per-config
// subdirectory prefix: the user-controlled COMMAND writes to the literal
// path the user specified for OUTPUT, and any other Reprobuild emission
// that references the same artifact (the link-line external-object input,
// the clean-files list, the dep-graph input edge of a downstream custom
// command) has to agree with that literal path. If the user wants
// per-config outputs they must include ``$<CONFIG>`` (or another genex
// that varies by config) in the OUTPUT path explicitly — exactly how the
// stock Visual Studio, Xcode and Ninja Multi-Config generators behave.
//
// Before M27 we passed these paths through ``ReprobuildConfigPath``,
// which unconditionally prepended ``<config>/`` to any path that did not
// already start with the config name. That created a mismatch with the
// COMMAND argv: e.g. zlib's MinGW resource-compile step emits
// ``windres -o ${CMAKE_CURRENT_BINARY_DIR}/zlib1rc.obj`` (writing to
// ``<binDir>/zlib1rc.obj``) but the OUTPUT declaration and the link-line
// external-object input both resolved to ``<binDir>/Debug/zlib1rc.obj``,
// breaking the multi-config link with "no such file or directory".
std::string ReprobuildCustomCommandPath(std::string const& binaryDir,
                                        std::string const& baseDir,
                                        std::string const& path)
{
  return ReprobuildOutputPath(binaryDir, baseDir, path);
}

std::string ReprobuildCustomCommandFullPath(std::string const& binaryDir,
                                            std::string const& fullPath)
{
  return ReprobuildRelativeTo(binaryDir, fullPath);
}

bool ReprobuildListSubsetWithAll(std::set<std::string> const& all,
                                 std::set<std::string> const& defaults,
                                 std::vector<std::string> const& items,
                                 std::set<std::string>& result)
{
  result.clear();
  for (std::string const& item : items) {
    if (item == "all") {
      if (items.size() == 1) {
        result = defaults;
      } else {
        return false;
      }
    } else if (all.count(item)) {
      result.insert(item);
    } else {
      return false;
    }
  }
  return true;
}

bool ReprobuildStringHasFlag(std::vector<std::string> const& args,
                             std::string const& flag)
{
  return std::find(args.begin(), args.end(), flag) != args.end();
}

bool ReprobuildContainsLtoFlag(std::vector<std::string> const& args)
{
  for (std::string const& arg : args) {
    if (arg == "-flto" || cmHasLiteralPrefix(arg, "-flto=") ||
        arg == "-fuse-linker-plugin" || arg == "/GL") {
      return true;
    }
  }
  return false;
}

bool ReprobuildContainsNoDebugFlag(std::vector<std::string> const& args)
{
  for (std::string const& arg : args) {
    if (arg == "-g0" || arg == "/DEBUG:NONE") {
      return true;
    }
  }
  return false;
}

bool ReprobuildCompilerSupportsHcr(std::string const& compilerId)
{
  return compilerId == "GNU" || compilerId == "Clang" ||
    compilerId == "AppleClang";
}

bool ReprobuildTargetHcrEnabled(cmGeneratorTarget const* gt,
                                cmMakefile const* mf)
{
  if (cmValue prop = gt->GetProperty("REPROBUILD_HCR")) {
    return cmIsOn(*prop);
  }
  return mf->IsOn("CMAKE_REPROBUILD_HCR");
}

void ReprobuildAppendHcrCompilePolicy(std::vector<std::string>& args)
{
  if (!ReprobuildStringHasFlag(args, "-g")) {
    args.push_back("-g");
  }
  if (!ReprobuildStringHasFlag(args, "-fpatchable-function-entry=2,0")) {
    args.push_back("-fpatchable-function-entry=2,0");
  }
  if (!ReprobuildStringHasFlag(args, "-fno-inline")) {
    args.push_back("-fno-inline");
  }
  if (!ReprobuildStringHasFlag(args, "-fno-optimize-sibling-calls")) {
    args.push_back("-fno-optimize-sibling-calls");
  }
}

bool ReprobuildLooksLikeMakeProgram(std::string const& path)
{
  std::string const name =
    cmSystemTools::LowerCase(cmSystemTools::GetFilenameName(path));
  return name == "make" || name == "gmake" || name == "nmake" ||
    name == "nmake.exe" || name == "mingw32-make" ||
    name == "mingw32-make.exe" || name == "wmake" || name == "wmake.exe" ||
    name == "jom" || name == "jom.exe";
}

std::string ReprobuildCliFromEnv()
{
  if (cm::optional<std::string> reproEnv =
        cmSystemTools::GetEnvVar("REPROBUILD_REPRO")) {
    if (!reproEnv->empty() && cmSystemTools::FileExists(*reproEnv, true)) {
      return *reproEnv;
    }
  }
  return std::string();
}

std::string ReprobuildFindCliOnPath()
{
#ifdef _WIN32
  std::string makeProgram = cmSystemTools::FindProgram("repro.exe");
  if (makeProgram.empty()) {
    makeProgram = cmSystemTools::FindProgram("repro");
  }
  return makeProgram;
#else
  return cmSystemTools::FindProgram("repro");
#endif
}

std::string ReprobuildFindNativeMakeOnPath()
{
#ifdef _WIN32
  return std::string();
#else
  for (char const* candidate : { "gmake", "make", "smake" }) {
    std::string makeProgram = cmSystemTools::FindProgram(candidate);
    if (!makeProgram.empty()) {
      return makeProgram;
    }
  }
  return std::string();
#endif
}

bool ReprobuildCliSupportsProviderPriming(std::string const& repro)
{
  if (repro.empty()) {
    return false;
  }
  std::vector<std::string> command = { repro, "capabilities",
                                       "--format=json" };
  std::string output;
  int ret = 0;
  bool const ok = cmSystemTools::RunSingleCommand(
    command, &output, nullptr, &ret, nullptr, cmSystemTools::OUTPUT_NONE);
  return ok && ret == 0 &&
    output.find("\"provider-cache-priming\"") != std::string::npos;
}

// `repro capabilities --format=json` for one CLI path, or "" when it cannot
// be asked. Asked once per CLI path: every try_compile of a configure runs in
// this process.
std::string const& ReprobuildCliCapabilities(std::string const& repro)
{
  static std::map<std::string, std::string> answers;
  auto known = answers.find(repro);
  if (known != answers.end()) {
    return known->second;
  }
  std::vector<std::string> command = { repro, "capabilities",
                                       "--format=json" };
  std::string output;
  int ret = 0;
  bool const ok = cmSystemTools::RunSingleCommand(
    command, &output, nullptr, &ret, nullptr, cmSystemTools::OUTPUT_NONE);
  return answers.emplace(repro, ok && ret == 0 ? output : std::string())
    .first->second;
}

// Whether `repro build` takes `--action-output=all`, which prints every
// action's captured stdout and stderr, succeeded actions included. A
// try_compile needs it: CMake reads the compiler's implicit include and link
// directories out of the compiler's `-v` output in the build tool's output,
// and without the flag a successful `repro build` prints none of it. A `repro`
// that predates the flag would reject it and fail every try_compile, so it is
// passed only when `repro capabilities` lists `build-action-output`.
bool ReprobuildCliSupportsActionOutput(std::string const& repro)
{
  return ReprobuildCliCapabilities(repro).find("\"build-action-output\"") !=
    std::string::npos;
}

// Whether a try_compile's actions may be served from the action cache.
// A hit must print the output its record's run captured, as a run would
// (reprobuild-pm spec/Provider-Compile-Tiering.md, "A TryCompile hit must
// replay the probe's output"): CMake computes the compiler's implicit
// directories and every check_* FAIL_REGEX verdict from that output, and a
// hit that printed nothing would make the configure differ from a cold one.
// `repro capabilities` lists `build-action-output-replay` when its hits do.
// Only then does the generator pass `--restore-cached-outputs`, without
// which a probe in a fresh scratch directory re-runs on a hit (its records
// are otherwise metadata-only and cannot put the outputs in place).
bool ReprobuildCliReplaysCachedActionOutput(std::string const& repro)
{
  return ReprobuildCliCapabilities(repro).find(
           "\"build-action-output-replay\"") != std::string::npos;
}

// Whether the `repro` that will build this project reads a v6
// `trycompile.rbsz`, whose `relocatable` flag keys a try_compile project's
// actions independently of the per-invocation scratch directory they run
// in (reprobuild-pm issue 2026-10-10,
// "trycompile-edge-cache-key-is-unique-to-its-configure"). A `repro` that
// does not list `trycompile-relocatable-probes` rejects v6 and gets v5.
bool ReprobuildCliRelocatesProbes(std::string const& repro)
{
  return ReprobuildCliCapabilities(repro).find(
           "\"trycompile-relocatable-probes\"") != std::string::npos;
}

// The `repro` a try_compile build is handed: the same resolution as
// `GenerateBuildCommand`.
std::string ReprobuildCliForTryCompile(cmMakefile* mf)
{
  std::string repro = ReprobuildCliFromEnv();
  std::string const makeProgram = mf->GetSafeDefinition("CMAKE_MAKE_PROGRAM");
  if (repro.empty() && !makeProgram.empty() && !cmIsNOTFOUND(makeProgram) &&
      !ReprobuildLooksLikeMakeProgram(makeProgram)) {
    repro = makeProgram;
  }
  if (repro.empty()) {
    repro = ReprobuildFindCliOnPath();
  }
  return repro;
}

// The name of the program that turns `cmake -E cmake_ninja_dyndep`'s
// scanner output into the dynamic-dependency fragment the engine loads
// (reprobuild's `apps/repro-cmake-dyndep-fragment`).
std::string ReprobuildDyndepFragmentConverterName()
{
  return cmStrCat("repro-cmake-dyndep-fragment",
                  cmSystemTools::GetExecutableExtension());
}

// The dyndep fragment converter of the Reprobuild installation `repro`
// belongs to, or "" when that installation has none. Every release installs
// the converter in the directory that holds `repro`, as it does
// `repro-cmake-trycompile-provider`, which the engine resolves the same way
// (reprobuild-pm spec/CMake-Reprobuild-Generator.md, "Dynamic
// Dependencies"). `repro` may itself be a link into that directory (a Nix
// profile, a symlink on PATH), so the directory of the path it resolves to
// is tried after its own.
//
// The result is an absolute path written into the dyndep wrapper. Neither
// the action's PATH nor any fixed location is consulted: a converter found
// there would belong to some other installation, or to no one.
std::string ReprobuildDyndepFragmentConverter(std::string const& repro)
{
  if (repro.empty() || !cmSystemTools::FileIsFullPath(repro)) {
    return std::string();
  }
  std::string const name = ReprobuildDyndepFragmentConverterName();
  for (std::string const& cli :
       { repro, cmSystemTools::GetRealPath(repro) }) {
    std::string const candidate =
      cmStrCat(cmSystemTools::GetFilenamePath(cli), "/", name);
    if (cmSystemTools::FileExists(candidate, true)) {
      return candidate;
    }
  }
  return std::string();
}
}

cmGlobalReprobuildGenerator::cmGlobalReprobuildGenerator(cmake* cm)
  : cmGlobalUnixMakefileGenerator3(cm)
{
}

cmGlobalReprobuildGenerator::~cmGlobalReprobuildGenerator() = default;

int cmGlobalReprobuildGenerator::RunLinkWithImportLibrary(
  std::vector<std::string> const& args)
{
  // args: <cmake> <command> <import-library> <create...> -- <link...>
  std::string const command = LinkWithImportLibraryCommand();
  auto const createBegin =
    args.begin() + std::min<std::size_t>(args.size(), 3);
  auto const separator = std::find(createBegin, args.end(), std::string("--"));
  if (args.size() < 3 || args[2].empty() || separator == createBegin ||
      separator == args.end() || separator + 1 == args.end()) {
    std::cerr << command << ": usage: cmake -E " << command
              << " <import-library> <create-command...> -- "
                 "<link-command...>\n";
    return 1;
  }
  std::string const& importLibrary = args[2];
  std::vector<std::string> const create(createBegin, separator);
  std::vector<std::string> const link(separator + 1, args.end());

  // A library left by an earlier link must not stand in for this one: when
  // this link exports nothing, link.exe leaves an existing file untouched,
  // and that file would describe exports the new image no longer has.
  cmsys::Status const removed = cmSystemTools::RemoveFile(importLibrary);
  if (!removed) {
    std::cerr << command << ": cannot remove the previous import library "
              << importLibrary << ": " << removed.GetString() << '\n';
    return 1;
  }

  int linkResult = 0;
  if (!cmSystemTools::RunSingleCommand(link, nullptr, nullptr, &linkResult,
                                       nullptr,
                                       cmSystemTools::OUTPUT_PASSTHROUGH)) {
    std::cerr << command << ": could not run the link command: "
              << cmSystemTools::PrintSingleCommand(link) << '\n';
    return 1;
  }
  if (linkResult != 0) {
    return linkResult;
  }
  if (cmSystemTools::FileExists(importLibrary, true)) {
    // The linker wrote it (an image with exports, or lld-link / GNU ld).
    return 0;
  }

  // The MSVC librarian writes an export file beside the library it creates
  // (`<name>.exp` for `/OUT:<name>.lib`). Nothing consumes it, its bytes are
  // not reproducible even under /Brepro, and a file the edge leaves behind
  // without declaring it keeps the engine from restoring the edge's outputs
  // from the cache (reprobuild's S7 complete-output-evidence gate). So an
  // export file the create command writes is removed again; one that was
  // already there is not this step's to touch.
  std::string const exportFile = cmStrCat(
    cmSystemTools::GetFilenamePath(importLibrary).empty()
      ? std::string()
      : cmStrCat(cmSystemTools::GetFilenamePath(importLibrary), '/'),
    cmSystemTools::GetFilenameWithoutLastExtension(importLibrary), ".exp");
  bool const exportFileExisted = cmSystemTools::FileExists(exportFile, true);

  int createResult = 0;
  if (!cmSystemTools::RunSingleCommand(create, nullptr, nullptr, &createResult,
                                       nullptr,
                                       cmSystemTools::OUTPUT_PASSTHROUGH)) {
    std::cerr << command
              << ": could not run the command that creates the empty import "
                 "library: "
              << cmSystemTools::PrintSingleCommand(create) << '\n';
    return 1;
  }
  if (createResult != 0) {
    std::cerr << command << ": creating the empty import library "
              << importLibrary << " failed with exit code " << createResult
              << ": " << cmSystemTools::PrintSingleCommand(create) << '\n';
    return createResult;
  }
  if (!cmSystemTools::FileExists(importLibrary, true)) {
    std::cerr << command << ": " << cmSystemTools::PrintSingleCommand(create)
              << " exited 0 without writing " << importLibrary << '\n';
    return 1;
  }
  if (!exportFileExisted && cmSystemTools::FileExists(exportFile, true)) {
    cmsys::Status const removedExport = cmSystemTools::RemoveFile(exportFile);
    if (!removedExport) {
      std::cerr << command << ": cannot remove the export file " << exportFile
                << " the librarian wrote: " << removedExport.GetString()
                << '\n';
      return 1;
    }
  }
  return 0;
}

bool cmGlobalReprobuildGenerator::FindMakeProgram(cmMakefile* mf)
{
  // The Reprobuild generator emits provider metadata that the `repro` CLI
  // (the "reprobuild" build tool) consumes. The parent class
  // cmGlobalUnixMakefileGenerator3 inherits FindMakeProgramFile =
  // "CMakeUnixFindMake.cmake", which searches for gmake/make/smake. That
  // search yields nothing on Windows and is semantically wrong for this
  // generator on every platform. Instead, resolve `repro` itself as the make
  // program. Order of resolution:
  //   1. CMAKE_MAKE_PROGRAM already set by the caller (e.g. -D on cmdline)
  //   2. $REPROBUILD_REPRO env var (set by the develop wrapper)
  //   3. `repro` (or `repro.exe` on Windows) on PATH
  std::string const current = mf->GetSafeDefinition("CMAKE_MAKE_PROGRAM");
  if (mf->GetDefinition("CMAKE_MAKE_PROGRAM").IsOff() ||
      ReprobuildLooksLikeMakeProgram(current)) {
    std::string makeProgram = ReprobuildCliFromEnv();
    if (makeProgram.empty()) {
      makeProgram = ReprobuildFindCliOnPath();
    }
    if (!makeProgram.empty()) {
      mf->AddCacheDefinition("CMAKE_MAKE_PROGRAM", makeProgram,
                             "Reprobuild CLI", cmStateEnums::FILEPATH);
    }
  }
  return this->cmGlobalGenerator::FindMakeProgram(mf);
}

std::unique_ptr<cmGlobalGeneratorFactory>
cmGlobalReprobuildGenerator::NewFactory()
{
  return std::unique_ptr<cmGlobalGeneratorFactory>(
    new cmGlobalGeneratorSimpleFactory<cmGlobalReprobuildGenerator>());
}

cmDocumentationEntry cmGlobalReprobuildGenerator::GetDocumentation()
{
  return { cmGlobalReprobuildGenerator::GetActualName(),
           "Generates Reprobuild provider metadata." };
}

std::unique_ptr<cmLocalGenerator>
cmGlobalReprobuildGenerator::CreateLocalGenerator(cmMakefile* mf)
{
  return std::unique_ptr<cmLocalGenerator>(
    cm::make_unique<cmLocalReprobuildGenerator>(this, mf));
}

void cmGlobalReprobuildGenerator::EnableLanguage(
  std::vector<std::string> const& languages, cmMakefile* mf, bool optional)
{
  if (this->IsMultiConfig()) {
    mf->InitCMAKE_CONFIGURATION_TYPES("Debug;Release;RelWithDebInfo");
  }

  // The compiler checks below run before CMake's own language modules, so
  // that a missing CUDA, ISPC or Swift toolchain is reported in the
  // generator's words rather than by CMakeDetermine<LANG>Compiler.cmake. A
  // try_compile project (CMakeTestCUDACompiler.cmake's ABI check, say) is
  // not given CMAKE_<LANG>_COMPILER at this point: cmGlobalGenerator reads
  // it from the parent's CMake<LANG>Compiler.cmake later, in the call at
  // the end of this function. Its toolchain is the one the parent project
  // has already passed these checks with, so they are made only there;
  // otherwise a compiler named by CMAKE_<LANG>_COMPILER and absent from
  // PATH fails every try_compile.
  bool const checkToolchains = !this->GetCMakeInstance()->GetIsInTryCompile();
  for (std::string const& lang : languages) {
    // Windows: `RC` is auto-enabled by Windows-MSVC.cmake / Windows-GNU.cmake
    // whenever C or CXX is enabled. The Reprobuild generator doesn't produce
    // metadata for resource files itself, but allowing RC through here lets
    // any project that calls `project(foo C)` succeed on Windows. Resource
    // files (.rc) won't reach the per-source whitelist below unless the
    // project explicitly adds them to a target; until that path needs
    // metadata support, leaving RC out of the source-language whitelist is
    // fine.
    if (lang != "NONE" && lang != "C" && lang != "CXX" && lang != "Fortran" &&
        lang != "CUDA" && lang != "ISPC" && lang != "Swift" && lang != "ASM" &&
        lang != "RC") {
      mf->IssueMessage(
        MessageType::FATAL_ERROR,
        cmStrCat(
          "The Reprobuild generator supports only the C, CXX, "
          "Fortran, CUDA, ISPC, Swift, ASM, and RC languages; language '",
          lang, "' is not supported."));
      cmSystemTools::SetFatalErrorOccurred();
      return;
    }
    if (checkToolchains && lang == "CUDA") {
      if (mf->GetSafeDefinition("CMAKE_REPROBUILD_CUDA_PROFILE") ==
          "ClangFatbinary") {
        std::string const compiler =
          mf->GetSafeDefinition("CMAKE_CUDA_COMPILER");
        if (compiler.empty() ||
            cmSystemTools::GetFilenameName(compiler).find("clang") ==
              std::string::npos) {
          mf->IssueMessage(MessageType::FATAL_ERROR,
                           "Reprobuild profile unavailable: Clang CUDA "
                           "fatbinary and registration-stub profile requires "
                           "an explicit Clang CUDA compiler.");
          cmSystemTools::SetFatalErrorOccurred();
          return;
        }
      }
      std::string compiler = mf->GetSafeDefinition("CMAKE_CUDA_COMPILER");
      if (compiler.empty()) {
        compiler = cmSystemTools::FindProgram("nvcc");
      }
      if (compiler.empty()) {
        mf->IssueMessage(MessageType::FATAL_ERROR,
                         "Reprobuild profile unavailable: CUDA compiler "
                         "and device-link toolchain were not found.");
        cmSystemTools::SetFatalErrorOccurred();
        return;
      }
    }
    if (checkToolchains && lang == "ISPC") {
      std::string compiler = mf->GetSafeDefinition("CMAKE_ISPC_COMPILER");
      if (compiler.empty()) {
        compiler = cmSystemTools::FindProgram("ispc");
      }
      if (compiler.empty()) {
        mf->IssueMessage(MessageType::FATAL_ERROR,
                         "Reprobuild profile unavailable: ISPC compiler "
                         "was not found.");
        cmSystemTools::SetFatalErrorOccurred();
        return;
      }
    }
    if (checkToolchains && lang == "Swift") {
      std::string compiler = mf->GetSafeDefinition("CMAKE_Swift_COMPILER");
      if (compiler.empty()) {
        compiler = cmSystemTools::FindProgram("swiftc");
      }
      if (compiler.empty()) {
        mf->IssueMessage(MessageType::FATAL_ERROR,
                         "Reprobuild profile unavailable: Swift compiler "
                         "was not found.");
        cmSystemTools::SetFatalErrorOccurred();
        return;
      }
    }
  }

  this->cmGlobalUnixMakefileGenerator3::EnableLanguage(languages, mf,
                                                       optional);
}

bool cmGlobalReprobuildGenerator::IsMultiConfig() const
{
  cmake* cm = this->GetCMakeInstance();
  cmState* state = cm ? cm->GetState() : nullptr;
  if (!state) {
    return false;
  }
  for (std::string const& var :
       { "CMAKE_CONFIGURATION_TYPES", "CMAKE_DEFAULT_BUILD_TYPE",
         "CMAKE_DEFAULT_CONFIGS", "CMAKE_CROSS_CONFIGS" }) {
    if (cmValue value = state->GetCacheEntryValue(var)) {
      if (!value->empty()) {
        return true;
      }
    }
  }
  return false;
}

bool cmGlobalReprobuildGenerator::InspectConfigTypeVariables()
{
  if (!this->IsMultiConfig()) {
    this->CrossConfigs.clear();
    this->DefaultConfigs.clear();
    this->DefaultFileConfig.clear();
    return true;
  }

  std::vector<std::string> configsList =
    this->Makefiles.front()->GetGeneratorConfigs(
      cmMakefile::IncludeEmptyConfig);
  std::set<std::string> configs(configsList.cbegin(), configsList.cend());
  configs.erase("");
  if (configs.empty()) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      "CMAKE_CONFIGURATION_TYPES must contain at least one configuration.");
    return false;
  }

  this->DefaultFileConfig =
    this->Makefiles.front()->GetSafeDefinition("CMAKE_DEFAULT_BUILD_TYPE");
  if (this->DefaultFileConfig.empty()) {
    for (std::string const& config : configsList) {
      if (!config.empty()) {
        this->DefaultFileConfig = config;
        break;
      }
    }
  }
  if (!configs.count(this->DefaultFileConfig)) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("The configuration specified by CMAKE_DEFAULT_BUILD_TYPE (",
               this->DefaultFileConfig,
               ") is not present in CMAKE_CONFIGURATION_TYPES"));
    return false;
  }

  cmList crossConfigsList{ this->Makefiles.front()->GetSafeDefinition(
    "CMAKE_CROSS_CONFIGS") };
  std::set<std::string> crossConfigs;
  if (!ReprobuildListSubsetWithAll(configs, configs, crossConfigsList,
                                   crossConfigs)) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      "CMAKE_CROSS_CONFIGS is not a subset of CMAKE_CONFIGURATION_TYPES");
    return false;
  }
  this->CrossConfigs = crossConfigs;

  std::string defaultConfigsString =
    this->Makefiles.front()->GetSafeDefinition("CMAKE_DEFAULT_CONFIGS");
  if (defaultConfigsString.empty()) {
    defaultConfigsString = this->DefaultFileConfig;
  }
  if (!defaultConfigsString.empty() &&
      defaultConfigsString != this->DefaultFileConfig &&
      (this->DefaultFileConfig.empty() || this->CrossConfigs.empty())) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      "CMAKE_DEFAULT_CONFIGS cannot be used without CMAKE_DEFAULT_BUILD_TYPE "
      "or CMAKE_CROSS_CONFIGS");
    return false;
  }

  cmList defaultConfigsList(defaultConfigsString);
  std::set<std::string> allowedDefaults = this->CrossConfigs;
  allowedDefaults.insert(this->DefaultFileConfig);
  std::set<std::string> defaultConfigs;
  if (!ReprobuildListSubsetWithAll(allowedDefaults, this->CrossConfigs,
                                   defaultConfigsList, defaultConfigs)) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      "CMAKE_DEFAULT_CONFIGS is not a subset of CMAKE_CROSS_CONFIGS");
    return false;
  }
  this->DefaultConfigs = defaultConfigs;
  if (this->DefaultConfigs.empty()) {
    this->DefaultConfigs.insert(this->DefaultFileConfig);
  }

  return true;
}

std::string cmGlobalReprobuildGenerator::GetDefaultBuildConfig() const
{
  return this->IsMultiConfig() ? std::string() : "Debug";
}

void cmGlobalReprobuildGenerator::Generate()
{
  this->cmGlobalUnixMakefileGenerator3::Generate();
  if (cmSystemTools::GetErrorOccurredFlag()) {
    return;
  }

  // M19: Multi-config outer try_compile probes (e.g. check_type_size,
  // check_struct_has_member) inject a $<UPPER_CASE:$<CONFIG>> suffix into the
  // file(GENERATE) call CMake writes in the inner try_compile project's
  // CMakeLists.txt (cmCoreTryCompile.cxx ~line 981). Reprobuild's inner-build
  // path runs as a single-config UnixMakefile-derived generator (see
  // GenerateBuildCommand's BuildTryCompile::Yes branch which delegates to a
  // native make program), so the inner project's $<CONFIG> resolves to an
  // empty string and the per-config location file is written as
  // "<target>__loc" (two underscores) instead of
  // "<target>_<UPPER_CONFIG>_loc".
  //
  // The outer cmCoreTryCompile::FindOutputFile then looks for
  // "<target>_<UPPER_CONFIG>_loc" (with the empty-config fallback resolving
  // to "DEBUG"), fails to find it, and the COPY_FILE probe reports
  // "Unable to find the recorded try_compile output location". For example
  // zlib's CheckTypeSize off64_t probe fails with a missing
  // cmTC_<hash>_DEBUG_loc file.
  //
  // Fix: after the inner generate writes the empty-config "<target>__loc"
  // files, mirror each one to the per-config path the outer expects so the
  // COPY_FILE family of probes finds the recorded output location.
  this->WriteTryCompilePerConfigLocFiles();

  this->WriteProviderMetadata();
}

void cmGlobalReprobuildGenerator::WriteTryCompilePerConfigLocFiles()
{
  // Only relevant inside a try_compile-spawned inner cmake instance.
  cmake* cm = this->GetCMakeInstance();
  if (!cm || !cm->GetIsInTryCompile()) {
    return;
  }
  if (this->LocalGenerators.empty()) {
    return;
  }

  // The outer cmake added the $<UPPER_CASE:$<CONFIG>> genex only when the
  // outer generator was multi-config. The inner Reprobuild generator's
  // IsMultiConfig() is cache-driven and the multi-config cache entries are
  // not propagated to inner projects, so the inner project sees itself as
  // single-config — file(GENERATE) wrote "<target>__loc" with an empty
  // config. Detect that case by checking for the empty-config _loc files on
  // disk; if none exist (e.g. outer was single-config and no perConfigGenex
  // was added), there is nothing to mirror.
  std::string const binaryDir = cm->GetHomeOutputDirectory();
  if (binaryDir.empty()) {
    return;
  }

  // Resolve the per-config suffix the outer cmCoreTryCompile::FindOutputFile
  // will look for. Mirror CMake's logic: the suffix is
  // UpperCase(CMAKE_TRY_COMPILE_CONFIGURATION) when that variable is set on
  // the outer (which cmMakefile::TryCompile copies into the inner cache as
  // CMAKE_BUILD_TYPE), else the literal "DEBUG" fallback
  // (cmCoreTryCompile.cxx's TryCompileDefaultConfig).
  std::string config =
    this->LocalGenerators.front()->GetMakefile()->GetSafeDefinition(
      "CMAKE_BUILD_TYPE");
  if (config.empty()) {
    config = "DEBUG";
  } else {
    config = cmSystemTools::UpperCase(config);
  }

  // Iterate every target in every local generator (inner try_compile
  // projects are typically a single executable, but be defensive — any
  // CMake probe could in principle declare additional helper targets).
  std::set<std::string> seenTargets;
  for (auto const& lg : this->LocalGenerators) {
    for (auto const& gtPtr : lg->GetGeneratorTargets()) {
      cmGeneratorTarget* gt = gtPtr.get();
      if (!gt) {
        continue;
      }
      std::string const& name = gt->GetName();
      if (name.empty() || !seenTargets.insert(name).second) {
        continue;
      }
      // file(GENERATE)'s OUTPUT in the inner project is
      // "${CMAKE_BINARY_DIR}/<target>_$<UPPER_CASE:$<CONFIG>>_loc" — with the
      // genex resolving to empty in the single-config inner project, this is
      // "<binaryDir>/<target>__loc". Skip targets that have no source _loc
      // (e.g. INTERFACE / UTILITY targets that try_compile never tags).
      std::string const sourcePath = cmStrCat(binaryDir, '/', name, "__loc");
      if (!cmSystemTools::FileExists(sourcePath, true)) {
        continue;
      }
      std::string const destPath =
        cmStrCat(binaryDir, '/', name, '_', config, "_loc");
      if (sourcePath == destPath) {
        continue;
      }
      // CopyFileAlways overwrites stale per-config _loc files left over from
      // previous probes that landed in the same scratch dir (try_compile
      // mints a fresh scratch dir per invocation, but cmTC_<hash> directory
      // reuse can happen for stereotyped probes via try_compile caching).
      cmSystemTools::CopyFileAlways(sourcePath, destPath);
    }
  }
}

void cmGlobalReprobuildGenerator::PrimeProviderMetadata()
{
  if (this->GetCMakeInstance()->GetIsInTryCompile()) {
    return;
  }

  if (this->LocalGenerators.empty()) {
    return;
  }

  std::string const binaryDir =
    this->GetCMakeInstance()->GetHomeOutputDirectory();
  std::string const providerDir =
    cmStrCat(binaryDir, "/CMakeFiles/reprobuild");
  std::string const wrapperDir = cmStrCat(providerDir, "/bin");
  std::string const providerFile = cmStrCat(binaryDir, "/reprobuild.nim");
  std::string const metadataFile = cmStrCat(providerDir, "/provider.meta");
  if (!cmSystemTools::FileExists(providerFile, true) ||
      !cmSystemTools::FileExists(metadataFile, true)) {
    return;
  }

  std::string repro = ReprobuildCliFromEnv();
  if (repro.empty()) {
    std::string const makeProgram =
      this->LocalGenerators.front()->GetMakefile()->GetSafeDefinition(
        "CMAKE_MAKE_PROGRAM");
    if (!makeProgram.empty() && !ReprobuildLooksLikeMakeProgram(makeProgram)) {
      repro = makeProgram;
    }
  }
  if (repro.empty()) {
    repro = ReprobuildFindCliOnPath();
  }
  if (repro.empty()) {
    return;
  }
  if (!ReprobuildCliSupportsProviderPriming(repro)) {
    return;
  }

  std::vector<std::string> env = cmSystemTools::GetEnvironmentVariables();
  auto setEnv = [&env](std::string const& key, std::string const& value) {
    std::string const prefix = key + "=";
    for (std::string& entry : env) {
      if (entry.rfind(prefix, 0) == 0) {
        entry = prefix + value;
        return;
      }
    }
    env.push_back(prefix + value);
  };

  std::string oldPath;
  if (cm::optional<std::string> envPath = cmSystemTools::GetEnvVar("PATH")) {
    oldPath = *envPath;
  }
#ifdef _WIN32
  setEnv("PATH", cmStrCat(wrapperDir, ";", oldPath));
#else
  setEnv("PATH", cmStrCat(wrapperDir, ":", oldPath));
#endif

  std::vector<std::string> command = {
    repro,
    "build",
    "--tool-provisioning=path",
    cmStrCat("--work-root=", providerDir),
    "--prepare-only",
    "--skip-cmake-regeneration",
    "--progress=none",
    "--measure=none",
    "--no-write-report",
    "--log=quiet",
  };

  std::string output;
  std::string error;
  int ret = 0;
  bool const ok = cmSystemTools::RunSingleCommand(
    command, &output, &error, &ret, binaryDir.c_str(),
    cmSystemTools::OUTPUT_NONE, cmDuration::zero(), cmProcessOutput::Auto,
    env);
  if (!ok || ret != 0) {
    std::ostringstream message;
    message << "Reprobuild provider preparation failed while running: "
            << cmSystemTools::PrintSingleCommand(command);
    if (!output.empty()) {
      message << "\nstdout:\n" << output;
    }
    if (!error.empty()) {
      message << "\nstderr:\n" << error;
    }
    this->GetCMakeInstance()->IssueMessage(MessageType::FATAL_ERROR,
                                           message.str());
  }
}

// Serializes one ReprobuildAction into the trycompile.rbsz binary envelope
// using the field order that the Nim decoder in
// ``libs/repro_cmake_trycompile/src/repro_cmake_trycompile.nim`` expects.
// ``poolUnits`` is hard-coded to 1 to mirror ``writeAction`` in
// ``WriteProviderMetadata`` below.
static void ReprobuildAppendTryCompileAction(std::string& out,
                                             ReprobuildAction const& action)
{
  using namespace ReprobuildTryCompileEnvelope;
  AppendString(out, action.Id);
  AppendBool(out, action.Inline);
  AppendStringSeq(out, action.InlineArgv);
  AppendString(out, action.InlineCwd);
  AppendString(out, action.ToolId);
  AppendStringSeq(out, action.Args);
  AppendStringSeq(out, action.Deps);
  AppendStringSeq(out, action.Inputs);
  AppendStringSeq(out, action.Outputs);
  AppendString(out, action.Pool);
  AppendU32Le(out, 1u);
  AppendString(out, action.Depfile);
  AppendString(out, action.DynamicDepsFile);
  AppendBool(out, action.Cacheable);
  AppendString(out, ReprobuildCommandStatsId(action.Id));
  AppendStringSeq(out, action.OptionalOutputs);
}

// Describes one build target (or aggregate) in the v2/v3 metadata envelope.
struct ReprobuildTryCompileTargetDescriptor
{
  std::string Name;
  std::vector<std::string> ActionIds;
  std::vector<std::string> ChildTargets;
  bool IsAggregate = false;
};

// v3 only: describes a per-config or cross-config aggregate emitted by
// multi-config CMake builds. Mirrors ``CrossConfigTargetDef`` in
// ``libs/repro_cmake_trycompile/src/repro_cmake_trycompile.nim`` — byte
// layout must stay in lockstep with the Nim encoder.
struct ReprobuildTryCompileCrossConfigDescriptor
{
  std::string Name;
  std::string ConfigName;
  std::string BaseName;
  std::vector<std::string> ChildTargets;
};

// Writes ``trycompile.rbsz`` (legacy name retained — also used for main
// CMake-generated projects under Tier 2c) next to ``reprobuild.nim``. The
// engine routes any work-dir containing this marker to the pre-built
// ``repro-cmake-trycompile-provider`` binary, skipping the per-project
// provider compile entirely. Returns true on success; on failure the
// generator continues with just ``reprobuild.nim`` (the slow path) —
// emission is a pure optimization, not load-bearing for correctness.
//
// v1 envelopes (TryCompile single-target form) are still written for
// stereotyped try_compile() probes. v2 envelopes carry the main project's
// multi-target shape — including aggregates and the default target — so
// the direct provider can synthesize the full build graph without
// compiling per-project reprobuild.nim. v3 extends v2 with cross-config
// descriptors so multi-config CMake builds (CMAKE_CROSS_CONFIGS,
// CMAKE_DEFAULT_CONFIGS) can also route through the direct provider.
//
// v4 adds `actionEnv`: the environment entries every action in the
// envelope declares, `KEY=VALUE`, applied uniformly by the direct
// provider. Today it carries exactly one entry, the declared `PATH` --
// see `ReprobuildDeclaredActionPath`. It is a PAYLOAD-level field rather
// than a per-action one on purpose: the claim being made is "every edge
// of this project runs with this search path", and a per-action field is
// a field some future action-construction site can forget to set.
//
// v5 appends each action's conditional output candidates after commandStatsId.
// Older readers must not silently turn those paths into unrecorded byproducts.
//
// v6 appends a payload-level `relocatable` flag: every action of a
// try_compile project computes the same thing in any scratch directory, so
// the engine keys its argv relative to the cwd (outside its anchors) and the
// cwd by depth, and two configures share a probe's result. Written only for
// such a project, and only when `repro capabilities` lists
// `trycompile-relocatable-probes`.
//
// A reader of version N MUST reject version N+1 (the cross-config target
// shape, and now the env, would otherwise be invisible and the slow path
// would silently disappear); the Nim decoder enforces that.
static bool ReprobuildWriteTryCompileMetadata(
  std::string const& path, std::vector<std::string> const& usedTools,
  std::vector<ReprobuildPool> const& pools,
  std::vector<ReprobuildAction const*> const& actions,
  std::vector<ReprobuildTryCompileTargetDescriptor> const& targets,
  std::string const& defaultTargetName,
  std::vector<std::string> const& crossConfigs,
  std::vector<ReprobuildTryCompileCrossConfigDescriptor> const&
    crossConfigTargets,
  std::vector<std::string> const& defaultConfigs,
  std::vector<std::string> const& actionEnv, bool relocatable)
{
  using namespace ReprobuildTryCompileEnvelope;
  std::string payload;
  AppendStringSeq(payload, usedTools);
  AppendU32Le(payload, static_cast<std::uint32_t>(pools.size()));
  for (auto const& pool : pools) {
    AppendString(payload, pool.Name);
    AppendU32Le(payload, pool.Capacity);
  }
  AppendU32Le(payload, static_cast<std::uint32_t>(actions.size()));
  for (auto const* action : actions) {
    ReprobuildAppendTryCompileAction(payload, *action);
  }
  AppendU32Le(payload, static_cast<std::uint32_t>(targets.size()));
  for (auto const& target : targets) {
    AppendString(payload, target.Name);
    AppendStringSeq(payload, target.ActionIds);
    AppendStringSeq(payload, target.ChildTargets);
    AppendBool(payload, target.IsAggregate);
  }
  AppendString(payload, defaultTargetName);
  // v3 trailer: cross-config descriptors. Mirrors the
  // ``encodeTryCompileMetadata`` Nim encoder field-for-field.
  AppendStringSeq(payload, crossConfigs);
  AppendU32Le(payload, static_cast<std::uint32_t>(crossConfigTargets.size()));
  for (auto const& crossTarget : crossConfigTargets) {
    AppendString(payload, crossTarget.Name);
    AppendString(payload, crossTarget.ConfigName);
    AppendString(payload, crossTarget.BaseName);
    AppendStringSeq(payload, crossTarget.ChildTargets);
  }
  AppendStringSeq(payload, defaultConfigs);
  // v4 trailer: the env every action declares.
  AppendStringSeq(payload, actionEnv);
  // v6 trailer: the project's actions are relocatable. Written, and the
  // version raised to 6, only for a relocatable try_compile project whose
  // `repro` reads v6; every other envelope stays v5, byte for byte.
  if (relocatable) {
    AppendBool(payload, true);
  }

  std::string envelope = "RBCT";
  AppendU16Le(envelope, relocatable ? 6 : 5);
  AppendU32Le(envelope, static_cast<std::uint32_t>(payload.size()));
  envelope.append(payload);

  if (!cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(path))) {
    return false;
  }
  cmsys::ofstream out(path.c_str(), std::ios::binary);
  if (!out) {
    return false;
  }
  out.write(envelope.data(), static_cast<std::streamsize>(envelope.size()));
  return out.good();
}

void cmGlobalReprobuildGenerator::WriteProviderMetadata()
{
  std::string const binaryDir =
    this->GetCMakeInstance()->GetHomeOutputDirectory();
  std::string const providerDir =
    cmStrCat(binaryDir, "/CMakeFiles/reprobuild");
  if (!cmSystemTools::MakeDirectory(providerDir)) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not create Reprobuild provider directory: ",
               providerDir));
    return;
  }
  std::string const wrapperDir = cmStrCat(providerDir, "/bin");
  if (!cmSystemTools::MakeDirectory(wrapperDir)) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not create Reprobuild wrapper directory: ", wrapperDir));
    return;
  }
  if (!cmSystemTools::MakeDirectory(cmStrCat(providerDir, "/deps"))) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not create Reprobuild dependency directory: ",
               providerDir, "/deps"));
    return;
  }

  std::vector<ReprobuildTarget> buildTargets;
  std::vector<ReprobuildPool> pools;
  std::map<std::string, std::set<std::string>> cleanFilesByConfig;
  std::set<std::string> usedLanguages;
  std::set<std::string> usedTools;
  // M27: dedup custom-command output claims across configs. A custom
  // command whose OUTPUT path is config-independent (the typical zlib
  // ``add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/zlib1rc.obj)``
  // case) is emitted twice under Reprobuild's multi-config configPairs
  // loop — once for ``app:Debug`` and once for ``app:Release``. Both
  // emissions declare the same Outputs entry, which makes the fragment
  // validator reject the manifest with ``duplicate owned effect claim``.
  // We mirror Ninja Multi-Config's ``SeenCustomCommand`` registry by
  // tracking which OUTPUT paths have already been claimed; subsequent
  // emissions remain in the graph as no-op sequencing actions but do
  // NOT re-claim the artifact. Downstream consumers reach the artifact
  // through their ``Inputs`` (the literal artifact path), which the
  // engine resolves to whichever action actually claims the output.
  std::set<std::string> emittedCustomOutputs;
  std::string const toolPortabilityMode = this->LocalGenerators.empty()
    ? std::string()
    : this->LocalGenerators.front()->GetMakefile()->GetSafeDefinition(
        "REPROBUILD_CMAKE_TOOL_PORTABILITY");
  bool sawImportLibraryOutput = false;
  bool sawLinkDepfile = false;
  bool sawSymlinkOutput = false;
  bool sawCudaDeviceLink = false;
  bool sawCudaClangFatbinary = false;
  bool sawISPCMultiOutput = false;
  bool sawSwiftOutputMap = false;
  bool sawSwiftSplit = false;
  bool sawAppleBundle = false;
  bool const multiConfig = this->IsMultiConfig();
  cmLocalGenerator* rootLg = this->LocalGenerators.front().get();
  // The Reprobuild CLI that builds this project, and the dyndep fragment
  // converter of its installation, which every dyndep wrapper runs.
  std::string const fragmentConverterCli =
    ReprobuildCliForTryCompile(rootLg->GetMakefile());
  std::string const fragmentConverter =
    ReprobuildDyndepFragmentConverter(fragmentConverterCli);
  cmMakefile* rootMf = this->LocalGenerators.front()->GetMakefile();
  // A try_compile project whose `repro` keys its actions relocatably
  // (`ReprobuildCliRelocatesProbes`): its envelope is v6 with the
  // `relocatable` flag, its declared `PATH` leaves out the scratch wrapper
  // directory, and its compiles declare their depfiles as outputs, so a
  // probe served from another configure's record finds every file it needs.
  bool const relocatableProbe =
    this->GetCMakeInstance()->GetIsInTryCompile() &&
    ReprobuildCliRelocatesProbes(ReprobuildCliForTryCompile(rootMf));
  if (!this->GetCMakeInstance()->GetState()->GetCacheEntryValue(
        "CMAKE_REPROBUILD_HCR")) {
    rootMf->AddCacheDefinition(
      "CMAKE_REPROBUILD_HCR", "OFF",
      "Enable Reprobuild hot-code-reload metadata and support profile flags.",
      cmStateEnums::BOOL);
  }
  std::vector<std::string> configs;
  if (multiConfig) {
    configs = rootMf->GetGeneratorConfigs(cmMakefile::ExcludeEmptyConfig);
  } else {
    configs.push_back(rootMf->GetSafeDefinition("CMAKE_BUILD_TYPE"));
  }
  std::set<std::string> nativeCommandConfigTargets;
  if (multiConfig && !this->CrossConfigs.empty()) {
    auto recordCommandConfigUtilities = [&](cmLocalGenerator* lg,
                                            cmCustomCommand const& cc) {
      for (std::string const& config : configs) {
        cmCustomCommandGenerator ccg(cc, config, lg);
        for (auto const& utility : ccg.GetUtilities()) {
          if (!utility.Value.second) {
            continue;
          }
          cmGeneratorTarget* utilityTarget =
            lg->FindGeneratorTargetToUse(utility.Value.first);
          if (utilityTarget &&
              utilityTarget->GetType() == cmStateEnums::EXECUTABLE &&
              !utilityTarget->IsImported()) {
            nativeCommandConfigTargets.insert(utilityTarget->GetName());
          }
        }
      }
    };
    for (auto const& lg : this->LocalGenerators) {
      for (auto const& gtPtr : lg->GetGeneratorTargets()) {
        cmGeneratorTarget* gt = gtPtr.get();
        std::vector<cmCustomCommand> commands = gt->GetPreBuildCommands();
        cm::append(commands, gt->GetPreLinkCommands());
        cm::append(commands, gt->GetPostBuildCommands());
        for (cmCustomCommand const& cc : commands) {
          recordCommandConfigUtilities(lg.get(), cc);
        }
        std::vector<cmSourceFile const*> customCommandSources;
        gt->GetCustomCommands(customCommandSources, configs.front());
        for (cmSourceFile const* customSource : customCommandSources) {
          if (cmCustomCommand const* cc = customSource->GetCustomCommand()) {
            recordCommandConfigUtilities(lg.get(), *cc);
          }
        }
        if (gt->GetType() == cmStateEnums::UTILITY) {
          std::vector<cmSourceFile*> utilitySources;
          gt->GetSourceFiles(utilitySources, configs.front());
          for (cmSourceFile const* source : utilitySources) {
            if (cmCustomCommand const* cc = source->GetCustomCommand()) {
              recordCommandConfigUtilities(lg.get(), *cc);
            }
          }
        }
      }
    }
  }
  std::vector<ReprobuildConfigPair> configPairs;
  if (multiConfig && !this->CrossConfigs.empty()) {
    std::set<std::string> allConfigs(configs.begin(), configs.end());
    std::set<std::pair<std::string, std::string>> seenPairs;
    for (std::string const& commandConfig : configs) {
      for (std::string const& outputConfig : this->CrossConfigs) {
        if (outputConfig == commandConfig || !allConfigs.count(outputConfig)) {
          continue;
        }
        if (seenPairs.insert({ outputConfig, commandConfig }).second) {
          configPairs.push_back(
            ReprobuildConfigPair{ outputConfig, commandConfig, true });
        }
      }
    }
    for (std::string const& config : configs) {
      configPairs.push_back(ReprobuildConfigPair{ config, config, false });
    }
  } else {
    for (std::string const& config : configs) {
      configPairs.push_back(ReprobuildConfigPair{ config, config, false });
    }
  }
  std::size_t nextActionVar = 0;
  std::size_t nextTargetVar = 0;

  pools.push_back(ReprobuildPool{ "console", 1 });
  if (cmValue poolProp =
        this->GetCMakeInstance()->GetState()->GetGlobalProperty("JOB_POOLS")) {
    cmList entries{ *poolProp };
    for (std::string const& entry : entries) {
      std::string::size_type eq = entry.find('=');
      if (eq == std::string::npos || eq == 0 || eq + 1 >= entry.size()) {
        this->GetCMakeInstance()->IssueMessage(
          MessageType::FATAL_ERROR,
          cmStrCat("Invalid Reprobuild JOB_POOLS entry '", entry,
                   "'; expected name=capacity."));
        return;
      }
      char* end = nullptr;
      unsigned long capacity = std::strtoul(entry.c_str() + eq + 1, &end, 10);
      if (end == entry.c_str() + eq + 1 || *end != '\0' || capacity == 0) {
        this->GetCMakeInstance()->IssueMessage(
          MessageType::FATAL_ERROR,
          cmStrCat("Invalid Reprobuild JOB_POOLS capacity in '", entry, "'."));
        return;
      }
      pools.push_back(ReprobuildPool{ entry.substr(0, eq),
                                      static_cast<unsigned int>(capacity) });
    }
  }

  for (ReprobuildConfigPair const& configPair : configPairs) {
    std::string const& config = configPair.OutputConfig;
    std::string const& commandConfig = configPair.CommandConfig;
    std::string const configSuffix =
      ReprobuildConfigSuffix(config, commandConfig, multiConfig);
    bool const declareOutputs = !configPair.IsCrossConfig;
    std::set<std::string>& cleanFiles = cleanFilesByConfig[config];
    for (auto const& lg : this->LocalGenerators) {
      // CMake resolves an executable target to its location without a
      // config directory, while this generator links each config's
      // artifact into `<config>/`. `commandConfigArgvRewrite(ccg)` rewrites
      // each non-imported executable an argv names to the artifact of the
      // config it is evaluated for, for both the wrapper's command lines and
      // an inlined argv, so the two run the same executable:
      //
      // - argv[0] for the command config when CMake recorded a
      //   command-config use of that target, as it does for a bare target
      //   name or `$<TARGET_FILE:...>` there (it evaluates the command
      //   itself for the command config); else for the output config
      //   (`$<OUTPUT_CONFIG:$<TARGET_FILE:...>>`).
      // - any other argument for the output config when CMake recorded an
      //   output-config use, as it does for `$<TARGET_FILE:...>` in an
      //   argument; else for the command config
      //   (`$<COMMAND_CONFIG:$<TARGET_FILE:...>>`).
      //
      // The uses are recorded per custom command, not per argument, and
      // both configs' unprefixed paths are the same string, so a command
      // that names one target for both configs in the same position (two
      // arguments, or argv[0] and an argument against these defaults) gets
      // the default for that position.
      auto commandConfigArgvRewrite =
        [&](cmCustomCommandGenerator const& ccg) -> ReprobuildArgvRewrite {
        if (!multiConfig) {
          return {};
        }
        struct ExecutableUses
        {
          bool Command = false;
          bool Output = false;
        };
        std::map<cmGeneratorTarget*, ExecutableUses> uses;
        for (auto const& utility : ccg.GetUtilities()) {
          cmGeneratorTarget* utilityTarget =
            lg->FindGeneratorTargetToUse(utility.Value.first);
          if (!utilityTarget ||
              utilityTarget->GetType() != cmStateEnums::EXECUTABLE ||
              utilityTarget->IsImported()) {
            continue;
          }
          ExecutableUses& use = uses[utilityTarget];
          (utility.Value.second ? use.Command : use.Output) = true;
        }
        if (uses.empty()) {
          return {};
        }
        return [uses, &binaryDir, commandConfig, config](
                 std::vector<std::string>& argv, std::size_t commandIndex) {
          for (std::size_t j = 0; j < argv.size(); ++j) {
            for (auto const& entry : uses) {
              std::string const& depConfig = j == commandIndex
                ? (entry.second.Command ? commandConfig : config)
                : (entry.second.Output ? config : commandConfig);
              std::string const oldPath = entry.first->GetFullPath(depConfig);
              std::string const newPath = cmStrCat(
                binaryDir, "/",
                ReprobuildConfigFullPath(binaryDir, oldPath, depConfig, true));
              if (oldPath != newPath) {
                ReprobuildReplacePath(argv[j], oldPath, newPath);
              }
            }
          }
        };
      };
      // Resolves one DEPENDS entry of a custom command to the input path it
      // names, relative to the build tree, the way the Ninja generators
      // resolve it: a target name is looked up for the command config
      // (cmLocalNinjaGenerator::AppendCustomCommandDeps receives the
      // config the command runs in). In a multi-config tree a
      // non-imported executable's artifact is the one this generator links
      // into `<command config>/`, and `linkDep` is set to the action that
      // links it, so the input has a producer. Returns false when the
      // entry names no dependency.
      auto resolveCustomCommandDepend =
        [&](cmCustomCommandGenerator const& ccg, cmCustomCommand const& cc,
            std::string const& dep, std::string& input,
            std::string& linkDep) -> bool {
        linkDep.clear();
        std::string realDep;
        if (!lg->GetRealDependency(dep, ccg.GetCommandConfig(), realDep,
                                   cc.GetCMP0212Status())) {
          return false;
        }
        cmGeneratorTarget* depTarget =
          lg->FindGeneratorTargetToUse(cmSystemTools::GetFilenameName(dep));
        if (multiConfig && depTarget &&
            depTarget->GetType() == cmStateEnums::EXECUTABLE &&
            !depTarget->IsImported() &&
            realDep ==
              depTarget->GetFullPath(ccg.GetCommandConfig(),
                                     cmStateEnums::RuntimeBinaryArtifact,
                                     /*realname=*/true)) {
          std::string const& depConfig = ccg.GetCommandConfig();
          input = ReprobuildConfigFullPath(binaryDir, realDep, depConfig,
                                           multiConfig);
          linkDep = ReprobuildSafeId(cmStrCat(
            "link-", depTarget->GetName(),
            ReprobuildConfigSuffix(depConfig, depConfig, multiConfig)));
          return true;
        }
        input = ReprobuildCustomCommandPath(
          binaryDir, lg->GetCurrentBinaryDirectory(), realDep);
        return true;
      };
      for (auto const& gtPtr : lg->GetGeneratorTargets()) {
        cmGeneratorTarget* gt = gtPtr.get();
        auto const type = gt->GetType();
        // An INTERFACE library builds nothing, except the BMI-only target
        // CMake synthesizes for each target that imports C++ modules from a
        // target it links: that one compiles the BMIs the importer reads.
        bool const isBmiOnlyTarget = type == cmStateEnums::INTERFACE_LIBRARY &&
          gt->IsSynthetic() && gt->HaveCxx20ModuleSources();
        if ((type == cmStateEnums::INTERFACE_LIBRARY && !isBmiOnlyTarget) ||
            type == cmStateEnums::GLOBAL_TARGET ||
            type == cmStateEnums::UNKNOWN_LIBRARY) {
          continue;
        }
        bool const isNativeCommandConfigTarget =
          nativeCommandConfigTargets.count(gt->GetName()) > 0;
        if (multiConfig && !this->CrossConfigs.empty()) {
          if (configPair.IsCrossConfig && isNativeCommandConfigTarget) {
            continue;
          }
        }
        if (type == cmStateEnums::UTILITY) {
          std::vector<cmCustomCommand> utilityCommands =
            gt->GetPreBuildCommands();
          cm::append(utilityCommands, gt->GetPostBuildCommands());
          std::vector<std::string> commandLines;
          bool usesTerminal = false;
          std::string jobPool;
          std::vector<std::string> utilityInputs;
          std::vector<std::string> utilityLinkDeps;
          std::vector<std::string> utilityOutputs;
          std::string utilityDepfile;
          auto appendCustomCommand = [&](cmCustomCommand const& cc) {
            cmCustomCommandGenerator ccg(cc, commandConfig, lg.get(), false,
                                         config);
            if (utilityDepfile.empty()) {
              utilityDepfile =
                ReprobuildCustomDepfilePath(binaryDir, lg.get(), ccg);
            }
            // M27: custom-command OUTPUT/BYPRODUCTS/DEPENDS are NOT
            // config-prefixed. The user-controlled COMMAND argv writes to
            // the path the user specified for OUTPUT; any other reference to
            // the same artifact must agree with that literal path. Outputs
            // are also deduplicated across configs so the fragment
            // validator does not reject the manifest when a single utility
            // command is fanned out over multiple configurations.
            for (std::string const& output : ccg.GetOutputs()) {
              std::string const outRel = ReprobuildCustomCommandPath(
                binaryDir, lg->GetCurrentBinaryDirectory(), output);
              if (emittedCustomOutputs.insert(outRel).second) {
                utilityOutputs.push_back(outRel);
              }
              ReprobuildAppendCleanFile(cleanFiles, binaryDir, outRel);
            }
            for (std::string const& byproduct : ccg.GetByproducts()) {
              std::string const byRel = ReprobuildCustomCommandPath(
                binaryDir, lg->GetCurrentBinaryDirectory(), byproduct);
              if (emittedCustomOutputs.insert(byRel).second) {
                utilityOutputs.push_back(byRel);
              }
              ReprobuildAppendCleanFile(cleanFiles, binaryDir, byRel);
            }
            for (std::string const& dep : ccg.GetDepends()) {
              std::string input;
              std::string linkDep;
              if (resolveCustomCommandDepend(ccg, cc, dep, input, linkDep)) {
                utilityInputs.push_back(std::move(input));
                if (!linkDep.empty()) {
                  ReprobuildAppendUnique(utilityLinkDeps, linkDep);
                }
              }
            }
            if (cc.GetUsesTerminal()) {
              usesTerminal = true;
            } else if (jobPool.empty() && !cc.GetJobPool().empty()) {
              jobPool = cc.GetJobPool();
            }
            cm::append(commandLines,
                       ReprobuildCustomCommandLines(
                         ccg, true, lg->GetCurrentBinaryDirectory(),
                         commandConfigArgvRewrite(ccg)));
          };
          for (cmCustomCommand const& cc : utilityCommands) {
            appendCustomCommand(cc);
          }
          std::vector<cmSourceFile*> utilitySources;
          gt->GetSourceFiles(utilitySources, config);
          for (cmSourceFile const* source : utilitySources) {
            if (cmCustomCommand const* cc = source->GetCustomCommand()) {
              appendCustomCommand(*cc);
            }
          }
          if (commandLines.empty()) {
            continue;
          }

          ReprobuildTarget target;
          target.BaseName = gt->GetName();
          target.Name = ReprobuildTargetName(gt->GetName(), config,
                                             commandConfig, multiConfig);
          target.OutputConfig = config;
          target.CommandConfig = commandConfig;
          target.IsCrossConfig = configPair.IsCrossConfig;
          target.Var =
            ReprobuildNimIdent("target", nextTargetVar++, target.Name);
          target.IsUtility = true;
          target.IncludeInAll = !configPair.IsCrossConfig &&
            !gt->GetPropertyAsBool("EXCLUDE_FROM_ALL");
          if (!configPair.IsCrossConfig) {
            for (auto const& utility : gt->GetUtilities()) {
              target.TargetDeps.push_back(utility.Value.first);
            }
          }
          target.UtilityAction.Id =
            ReprobuildSafeId(cmStrCat("custom-", gt->GetName(), configSuffix));
          target.UtilityAction.Var = ReprobuildNimIdent(
            "action", nextActionVar++, target.UtilityAction.Id);
          target.UtilityAction.ToolId = ReprobuildSafeId(
            cmStrCat("reprobuild-cmake-", target.UtilityAction.Var));
          target.UtilityAction.Pool = usesTerminal ? "console" : jobPool;
          target.UtilityAction.Inputs = utilityInputs;
          for (std::string const& linkDep : utilityLinkDeps) {
            ReprobuildAppendUnique(target.UtilityAction.Deps, linkDep);
          }
          if (declareOutputs) {
            target.UtilityAction.Outputs = utilityOutputs;
            target.UtilityAction.Depfile = utilityDepfile;
          }
          target.UtilityAction.Cacheable = false;
          std::string const wrapperPath =
            cmStrCat(wrapperDir, "/", target.UtilityAction.ToolId);
          if (!ReprobuildWriteCommandScript(wrapperPath, "", commandLines)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Could not write Reprobuild custom target wrapper: ",
                       wrapperPath));
            return;
          }
          usedTools.insert(target.UtilityAction.ToolId);
          buildTargets.push_back(std::move(target));
          continue;
        }
        if (type != cmStateEnums::EXECUTABLE &&
            type != cmStateEnums::STATIC_LIBRARY &&
            type != cmStateEnums::SHARED_LIBRARY &&
            type != cmStateEnums::MODULE_LIBRARY &&
            type != cmStateEnums::OBJECT_LIBRARY && !isBmiOnlyTarget) {
          this->GetCMakeInstance()->IssueMessage(
            MessageType::FATAL_ERROR,
            cmStrCat("The Reprobuild generator M4 slice supports executable, "
                     "static library, shared library, module library, and "
                     "object library targets; target '",
                     gt->GetName(), "' has unsupported type ",
                     cmState::GetTargetTypeName(type), "."));
          return;
        }

        if (gt->IsImported()) {
          continue;
        }

        if (!lg->GetMakefile()->IsOn("APPLE") &&
            (gt->GetPropertyAsBool("MACOSX_BUNDLE") ||
             gt->GetPropertyAsBool("FRAMEWORK") ||
             gt->GetPropertyAsBool("BUNDLE"))) {
          this->GetCMakeInstance()->IssueMessage(
            MessageType::FATAL_ERROR,
            cmStrCat(
              "Reprobuild profile unavailable: Apple bundle, framework, "
              "or CFBundle target '",
              gt->GetName(), "' requires an Apple platform."));
          return;
        }

        if (gt->IsAppBundleOnApple() || gt->IsFrameworkOnApple() ||
            gt->IsCFBundleOnApple() || gt->IsArchivedAIXSharedLibrary()) {
          if (gt->IsArchivedAIXSharedLibrary()) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Reprobuild profile unavailable: archived AIX shared "
                       "libraries are not supported by the current target "
                       "profile; target '",
                       gt->GetName(), "' has type ",
                       cmState::GetTargetTypeName(type), "."));
            return;
          }
        }

        ReprobuildTarget target;
        target.BaseName = gt->GetName();
        target.Name = ReprobuildTargetName(gt->GetName(), config,
                                           commandConfig, multiConfig);
        target.OutputConfig = config;
        target.CommandConfig = commandConfig;
        target.IsCrossConfig = configPair.IsCrossConfig;
        target.Var =
          ReprobuildNimIdent("target", nextTargetVar++, target.Name);
        // A BMI-only target is built for the targets that import from it,
        // whose compiles depend on its actions.
        target.IncludeInAll = !configPair.IsCrossConfig && !isBmiOnlyTarget &&
          !gt->GetPropertyAsBool("EXCLUDE_FROM_ALL");
        target.HcrEnabled = ReprobuildTargetHcrEnabled(gt, lg->GetMakefile());
        if (target.HcrEnabled) {
          target.HcrProfile = "clang-gcc-debug-patchable-no-lto-v1";
          if (type == cmStateEnums::STATIC_LIBRARY ||
              type == cmStateEnums::OBJECT_LIBRARY) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Reprobuild HCR profile unavailable for target '",
                       gt->GetName(),
                       "': HCR requires an executable, shared library, or "
                       "module library link target, not ",
                       cmState::GetTargetTypeName(type), "."));
            return;
          }
          if (gt->GetPropertyAsBool("INTERPROCEDURAL_OPTIMIZATION")) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Reprobuild HCR profile unavailable for target '",
                       gt->GetName(),
                       "': interprocedural optimization/LTO is incompatible "
                       "with HCR object-to-link metadata."));
            return;
          }
        }
        if (!configPair.IsCrossConfig) {
          for (auto const& utility : gt->GetUtilities()) {
            target.TargetDeps.push_back(utility.Value.first);
          }
        }

        std::vector<cmSourceFile const*> customCommandSources;
        gt->GetCustomCommands(customCommandSources, config);
        std::set<cmCustomCommand const*> emittedCustomCommands;
        unsigned int customIndex = 0;
        for (cmSourceFile const* customSource : customCommandSources) {
          cmCustomCommand const* cc = customSource->GetCustomCommand();
          if (cc == nullptr || !emittedCustomCommands.insert(cc).second) {
            continue;
          }
          cmCustomCommandGenerator ccg(*cc, commandConfig, lg.get(), false,
                                       config);
          std::vector<std::string> commandLines = ReprobuildCustomCommandLines(
            ccg, true, lg->GetCurrentBinaryDirectory(),
            commandConfigArgvRewrite(ccg));
          if (commandLines.empty()) {
            continue;
          }

          ReprobuildAction custom;
          // M27: custom-command OUTPUT/BYPRODUCTS/DEPENDS are NOT
          // config-prefixed (see ReprobuildCustomCommandPath rationale).
          std::string const primaryOutput = ccg.GetOutputs().empty()
            ? cmStrCat("custom-", gt->GetName(), "-", customIndex)
            : ReprobuildCustomCommandPath(binaryDir,
                                          lg->GetCurrentBinaryDirectory(),
                                          ccg.GetOutputs().front());
          custom.Id =
            ReprobuildSafeId(cmStrCat("custom-command-", gt->GetName(), "-",
                                      primaryOutput, configSuffix));
          custom.Var =
            ReprobuildNimIdent("action", nextActionVar++, custom.Id);
          custom.ToolId =
            ReprobuildSafeId(cmStrCat("reprobuild-cmake-", custom.Var));
          custom.Pool = cc->GetUsesTerminal() ? "console" : cc->GetJobPool();
          custom.Cacheable = declareOutputs;
          // M27: dedup OUTPUT/BYPRODUCT claims across configs. The same
          // unprefixed binary-tree path may be reached twice (once per
          // ``configPair``) — the second emission must NOT re-claim the
          // artifact. We still keep the action wired for sequencing so any
          // Deps that reference the per-config custom-command Id continue
          // to resolve.
          for (std::string const& output : ccg.GetOutputs()) {
            std::string const outRel = ReprobuildCustomCommandPath(
              binaryDir, lg->GetCurrentBinaryDirectory(), output);
            if (declareOutputs && emittedCustomOutputs.insert(outRel).second) {
              custom.Outputs.push_back(outRel);
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, outRel);
          }
          for (std::string const& byproduct : ccg.GetByproducts()) {
            std::string const byRel = ReprobuildCustomCommandPath(
              binaryDir, lg->GetCurrentBinaryDirectory(), byproduct);
            if (declareOutputs && emittedCustomOutputs.insert(byRel).second) {
              custom.Outputs.push_back(byRel);
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, byRel);
          }
          // If every Output was deduplicated away the action no longer
          // produces any artifact and must not be advertised as cacheable
          // either — the fragment validator would otherwise reject an
          // action whose claims are missing but whose declared depfile
          // expects to be populated by a fresh run.
          if (custom.Outputs.empty()) {
            custom.Cacheable = false;
          }
          for (std::string const& dep : ccg.GetDepends()) {
            std::string input;
            std::string linkDep;
            if (resolveCustomCommandDepend(ccg, *cc, dep, input, linkDep)) {
              custom.Inputs.push_back(std::move(input));
              if (!linkDep.empty()) {
                ReprobuildAppendUnique(custom.Deps, linkDep);
              }
            }
          }
          for (auto const& utility : ccg.GetUtilities()) {
            cmGeneratorTarget* utilityTarget =
              lg->FindGeneratorTargetToUse(utility.Value.first);
            if (utilityTarget &&
                utilityTarget->GetType() == cmStateEnums::EXECUTABLE &&
                !utilityTarget->IsImported()) {
              std::string const depConfig =
                utility.Value.second ? commandConfig : config;
              ReprobuildAppendUnique(
                custom.Deps,
                ReprobuildSafeId(cmStrCat(
                  "link-", utilityTarget->GetName(),
                  ReprobuildConfigSuffix(depConfig, depConfig, multiConfig))));
            }
          }
          if (declareOutputs) {
            custom.Depfile =
              ReprobuildCustomDepfilePath(binaryDir, lg.get(), ccg);
          }
          if (!custom.Depfile.empty()) {
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, custom.Depfile);
          }

          // Inline-exec fast path: a single-command custom command with no
          // declared comment-echo and no working-directory rewrite can be
          // emitted as `inlineExecCall(argv, cwd)` instead of a synthetic
          // package + shell wrapper. The lowered binary graph then holds
          // the literal argv per edge and the engine launches the tool
          // directly. Multi-command and comment-echo custom commands fall
          // back to the legacy wrapper-script path below for now (the
          // engine only knows how to inline a single argv per builtin
          // exec action; chaining multiple shell statements still needs
          // the wrapper).
          bool inlined = false;
          if (ccg.GetNumberOfCommands() == 1 &&
              !ccg.GetComment().has_value()) {
            // The command starts in WORKING_DIRECTORY, or in the current
            // binary directory when it names none, as for every CMake
            // generator; the wrapper `cd`s there. The engine resolves an
            // action's declared inputs and outputs, which are relative to
            // the build root, against the action's cwd, so only a command
            // that starts in the build root is launched directly.
            std::string const startDir = cmSystemTools::CollapseFullPath(
              ccg.GetWorkingDirectory().empty()
                ? lg->GetCurrentBinaryDirectory()
                : ccg.GetWorkingDirectory(),
              lg->GetCurrentBinaryDirectory());
            std::size_t commandIndex = 0;
            std::vector<std::string> inlineArgv =
              startDir == cmSystemTools::CollapseFullPath(binaryDir)
              ? ReprobuildCustomCommandArgv(ccg, 0, commandIndex)
              : std::vector<std::string>();
            if (!inlineArgv.empty()) {
              if (ReprobuildArgvRewrite const rewrite =
                    commandConfigArgvRewrite(ccg)) {
                rewrite(inlineArgv, commandIndex);
              }
              custom.Inline = true;
              custom.InlineArgv = std::move(inlineArgv);
              custom.InlineCwd = startDir;
              inlined = true;
            }
          }
          if (!inlined) {
            std::string const wrapperPath =
              cmStrCat(wrapperDir, "/", custom.ToolId);
            if (!ReprobuildWriteCommandScript(wrapperPath, "", commandLines)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Could not write Reprobuild custom command wrapper: ",
                         wrapperPath));
              return;
            }
            usedTools.insert(custom.ToolId);
          }
          target.CustomActions.push_back(std::move(custom));
          ++customIndex;
        }

        if (gt->IsBundleOnApple()) {
          sawAppleBundle = true;
          std::vector<cmSourceFile const*> macContentSources;
          std::vector<cmSourceFile const*> headerSources;
          gt->GetHeaderSources(headerSources, config);
          cm::append(macContentSources, headerSources);
          std::vector<cmSourceFile const*> extraSources;
          gt->GetExtraSources(extraSources, config);
          cm::append(macContentSources, extraSources);
          unsigned int macContentIndex = 0;
          for (cmSourceFile const* macSource : macContentSources) {
            cmGeneratorTarget::SourceFileFlags flags =
              gt->GetTargetSourceFileFlags(macSource);
            if (flags.Type == cmGeneratorTarget::SourceFileTypeNormal ||
                flags.MacFolder == nullptr || *flags.MacFolder == '\0') {
              continue;
            }
            std::string const macDir =
              cmStrCat(gt->GetMacContentDirectory(
                         config, cmStateEnums::RuntimeBinaryArtifact),
                       "/", flags.MacFolder);
            std::string const outputFull = cmStrCat(
              macDir, "/",
              cmSystemTools::GetFilenameName(macSource->GetFullPath()));
            std::string const outputRel = ReprobuildConfigFullPath(
              binaryDir, outputFull, config, multiConfig);
            ReprobuildAction content;
            content.Id =
              ReprobuildSafeId(cmStrCat("bundle-content-", gt->GetName(), "-",
                                        macContentIndex++, configSuffix));
            content.Var =
              ReprobuildNimIdent("action", nextActionVar++, content.Id);
            content.ToolId =
              ReprobuildSafeId(cmStrCat("reprobuild-cmake-", content.Var));
            content.Inputs = { macSource->GetFullPath() };
            content.Cacheable = declareOutputs;
            if (declareOutputs) {
              content.Outputs = { outputRel };
            }
            std::vector<std::string> lines;
            lines.push_back(cmStrCat(
              ReprobuildShellSingleQuote(cmSystemTools::GetCMakeCommand()),
              " -E make_directory ", ReprobuildShellSingleQuote(macDir)));
            lines.push_back(cmStrCat(
              ReprobuildShellSingleQuote(cmSystemTools::GetCMakeCommand()),
              cmSystemTools::FileIsDirectory(macSource->GetFullPath())
                ? " -E copy_directory "
                : " -E copy ",
              ReprobuildShellSingleQuote(macSource->GetFullPath()), " ",
              ReprobuildShellSingleQuote(outputFull)));
            std::string const wrapperPath =
              cmStrCat(wrapperDir, "/", content.ToolId);
            if (!ReprobuildWriteCommandScript(wrapperPath, binaryDir, lines)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Could not write Reprobuild bundle content wrapper: ",
                         wrapperPath));
              return;
            }
            usedTools.insert(content.ToolId);
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, outputRel);
            target.CustomActions.push_back(std::move(content));
          }
        }

        std::vector<cmSourceFile const*> sources;
        gt->GetObjectSources(sources, config);
        // The C++ module sources whose compile writes only a BMI: those of a
        // BMI-only target (cmGeneratorTarget::GetCxxModuleSources).
        std::vector<cmSourceFile const*> bmiOnlySources;
        gt->GetCxxModuleSources(bmiOnlySources, config);
        if (sources.empty() && bmiOnlySources.empty()) {
          this->GetCMakeInstance()->IssueMessage(
            MessageType::FATAL_ERROR,
            cmStrCat("The Reprobuild generator M4 slice requires normal "
                     "target '",
                     gt->GetName(),
                     "' to have at least one C or CXX source."));
          return;
        }

        std::map<std::string, std::string> pchActionIds;
        bool targetHasCudaSources = false;
        for (cmSourceFile const* source : sources) {
          if (source->GetLanguage() == "CUDA") {
            targetHasCudaSources = true;
          }
          if (!source->IsPchSource()) {
            continue;
          }
          std::string const objFull = cmStrCat(gt->GetObjectDirectory(config),
                                               gt->GetObjectName(source));
          std::string const objRel =
            ReprobuildConfigFullPath(binaryDir, objFull, config, multiConfig);
          pchActionIds[source->GetFullPath()] = ReprobuildSafeId(
            cmStrCat("compile-", gt->GetName(), "-", objRel, configSuffix));
        }
        // nvcc with the MSVC host compiler (Windows: CMake records
        // CMAKE_CUDA_SIMULATE_ID MSVC, Compiler/NVIDIA.cmake) is refused.
        // Its compile, link and device-link lines are Windows-NVIDIA-
        // CUDA.cmake's, spelled for link.exe and cl.exe, and the edges
        // below spell the nvcc lines of the other platforms.
        if (targetHasCudaSources &&
            lg->GetMakefile()->GetSafeDefinition("CMAKE_CUDA_COMPILER_ID") ==
              "NVIDIA" &&
            lg->GetMakefile()->GetSafeDefinition("CMAKE_CUDA_SIMULATE_ID") ==
              "MSVC") {
          this->GetCMakeInstance()->IssueMessage(
            MessageType::FATAL_ERROR,
            cmStrCat("Reprobuild profile unavailable: CUDA target '",
                     gt->GetName(),
                     "' is compiled by nvcc with the MSVC host compiler, "
                     "which the Reprobuild generator does not support."));
          return;
        }

        std::map<std::string, std::vector<std::string>> dyndepDdis;
        std::map<std::string, std::vector<std::pair<std::string, std::string>>>
          dyndepActionMaps;
        std::map<std::string, std::vector<std::string>> dyndepScanActions;
        // The file each compile writes, by source (see
        // ReprobuildWriteTargetDependInfo).
        std::map<cmSourceFile const*, std::string> compileOutputRels;
        std::vector<std::string> linkObjects;
        std::vector<cmSourceFile const*> swiftSources;
        std::vector<std::string> swiftObjectRels;
        for (cmSourceFile const* source : sources) {
          if (source->GetLanguage() != "Swift") {
            continue;
          }
          std::string const objFull = cmStrCat(gt->GetObjectDirectory(config),
                                               gt->GetObjectName(source));
          std::string const objRel =
            ReprobuildConfigFullPath(binaryDir, objFull, config, multiConfig);
          swiftSources.push_back(source);
          swiftObjectRels.push_back(objRel);
          linkObjects.push_back(objRel);
          ReprobuildAppendCleanFile(cleanFiles, binaryDir, objRel);
          ReprobuildAppendCleanFile(cleanFiles, binaryDir,
                                    cmStrCat(objRel, ".d"));
          ReprobuildAppendCleanFile(
            cleanFiles, binaryDir,
            ReprobuildSwiftDepsPath(binaryDir, gt, source, objRel));
          ReprobuildAppendCleanFile(
            cleanFiles, binaryDir,
            ReprobuildSwiftDiagnosticsPath(binaryDir, gt, source, objRel));
          cmSystemTools::MakeDirectory(
            cmSystemTools::GetFilenamePath(cmStrCat(binaryDir, "/", objRel)));
        }
        if (!swiftSources.empty()) {
          cmMakefile const* mf = lg->GetMakefile();
          usedLanguages.insert("Swift");
          std::vector<std::string> swiftArgs;
          ReprobuildAppendCommonCompileArgs(swiftArgs, lg.get(), gt, config,
                                            "Swift");
          if (gt->GetType() != cmStateEnums::EXECUTABLE) {
            swiftArgs.push_back("-parse-as-library");
          }
          swiftArgs.push_back("-module-name");
          swiftArgs.push_back(gt->GetSwiftModuleName());
          cm::optional<cmSwiftCompileMode> swiftMode =
            lg->GetSwiftCompileMode(gt, config);
          bool const splitSwift = swiftMode.has_value();
          if (swiftMode) {
            std::string const mode =
              ReprobuildSwiftCompileModeName(*swiftMode);
            if (mode == "wholemodule") {
              swiftArgs.push_back("-whole-module-optimization");
            } else if (mode == "incremental") {
              swiftArgs.push_back("-incremental");
            } else if (mode == "singlefile") {
              swiftArgs.push_back("-driver-use-frontend-path");
              swiftArgs.push_back(
                mf->GetSafeDefinition("CMAKE_Swift_COMPILER"));
            }
          }
          std::string const ofmRel =
            ReprobuildSwiftOutputMapPath(binaryDir, gt, config, multiConfig);
          std::string const ofmFull = cmStrCat(binaryDir, "/", ofmRel);
          if (!ReprobuildWriteSwiftOutputMap(ofmFull, binaryDir, gt,
                                             swiftSources, swiftObjectRels,
                                             config)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Could not write Reprobuild Swift output map: ",
                       ofmFull));
            return;
          }
          sawSwiftOutputMap = true;
          ReprobuildAppendCleanFile(cleanFiles, binaryDir, ofmRel);
          swiftArgs.push_back("-output-file-map");
          swiftArgs.push_back(ofmRel);
          swiftArgs.push_back("-emit-dependencies");
          swiftArgs.push_back("-serialize-diagnostics");
          swiftArgs.push_back("-c");
          for (cmSourceFile const* swiftSource : swiftSources) {
            swiftArgs.push_back(swiftSource->GetFullPath());
          }

          bool const emitModuleSeparately = splitSwift &&
            gt->GetProperty("Swift_SEPARATE_MODULE_EMISSION").IsOn();
          std::string const swiftModuleRel = ReprobuildConfigFullPath(
            binaryDir, gt->GetSwiftModulePath(config), config, multiConfig);
          if (!swiftModuleRel.empty()) {
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, swiftModuleRel);
          }
          std::string emitModuleActionId;
          if (emitModuleSeparately && !swiftModuleRel.empty()) {
            sawSwiftSplit = true;
            ReprobuildAction emitModule;
            emitModule.Id = ReprobuildSafeId(
              cmStrCat("emit-module-", gt->GetName(), configSuffix));
            emitModule.Var =
              ReprobuildNimIdent("action", nextActionVar++, emitModule.Id);
            emitModule.ToolId = ReprobuildToolId("Swift");
            usedTools.insert(emitModule.ToolId);
            emitModule.Args = swiftArgs;
            emitModule.Args.insert(emitModule.Args.begin(), "-emit-module");
            emitModule.Args.push_back("-emit-module-path");
            emitModule.Args.push_back(swiftModuleRel);
            for (cmSourceFile const* swiftSource : swiftSources) {
              emitModule.Inputs.push_back(swiftSource->GetFullPath());
            }
            emitModule.Inputs.push_back(ofmRel);
            if (declareOutputs) {
              emitModule.Outputs = { swiftModuleRel };
            } else {
              emitModule.Cacheable = false;
            }
            emitModule.CompileDirectory = binaryDir;
            emitModule.CompileFile = swiftSources.front()->GetFullPath();
            emitModule.CompileCommand = ReprobuildCompileDatabaseCommand(
              mf->GetSafeDefinition(ReprobuildCompilerVar("Swift")),
              emitModule.Args);
            emitModuleActionId = emitModule.Id;
            target.CustomActions.push_back(std::move(emitModule));
          } else if (!swiftModuleRel.empty()) {
            swiftArgs.push_back("-emit-module");
            swiftArgs.push_back("-emit-module-path");
            swiftArgs.push_back(swiftModuleRel);
          }

          ReprobuildAction swiftCompile;
          swiftCompile.Id = ReprobuildSafeId(
            cmStrCat("compile-", gt->GetName(), "-Swift", configSuffix));
          swiftCompile.Var =
            ReprobuildNimIdent("action", nextActionVar++, swiftCompile.Id);
          swiftCompile.ToolId = ReprobuildToolId("Swift");
          usedTools.insert(swiftCompile.ToolId);
          swiftCompile.Args = swiftArgs;
          for (cmSourceFile const* swiftSource : swiftSources) {
            swiftCompile.Inputs.push_back(swiftSource->GetFullPath());
          }
          swiftCompile.Inputs.push_back(ofmRel);
          if (!emitModuleActionId.empty()) {
            swiftCompile.Deps.push_back(emitModuleActionId);
          }
          if (declareOutputs) {
            swiftCompile.Outputs = swiftObjectRels;
            for (std::size_t i = 0; i < swiftSources.size(); ++i) {
              swiftCompile.Outputs.push_back(
                cmStrCat(swiftObjectRels[i], ".d"));
              swiftCompile.Outputs.push_back(ReprobuildSwiftDepsPath(
                binaryDir, gt, swiftSources[i], swiftObjectRels[i]));
              swiftCompile.Outputs.push_back(ReprobuildSwiftDiagnosticsPath(
                binaryDir, gt, swiftSources[i], swiftObjectRels[i]));
            }
            if (!emitModuleSeparately && !swiftModuleRel.empty()) {
              swiftCompile.Outputs.push_back(swiftModuleRel);
            }
          } else {
            swiftCompile.Cacheable = false;
          }
          swiftCompile.Pool =
            ReprobuildPoolProperty(gt, nullptr, "JOB_POOL_COMPILE", "");
          swiftCompile.CompileDirectory = binaryDir;
          swiftCompile.CompileFile = swiftSources.front()->GetFullPath();
          swiftCompile.CompileCommand = ReprobuildCompileDatabaseCommand(
            mf->GetSafeDefinition(ReprobuildCompilerVar("Swift")),
            swiftCompile.Args);
          target.CompileActions.push_back(std::move(swiftCompile));
        }
        std::vector<std::pair<cmSourceFile const*, bool>> compiledSources;
        for (cmSourceFile const* source : sources) {
          compiledSources.emplace_back(source, false);
        }
        for (cmSourceFile const* source : bmiOnlySources) {
          compiledSources.emplace_back(source, true);
        }
        for (auto const& compiledSource : compiledSources) {
          cmSourceFile const* source = compiledSource.first;
          bool const bmiOnly = compiledSource.second;
          std::string const lang = source->GetLanguage();
          if (lang == "Swift") {
            continue;
          }
          if (bmiOnly && lang != "CXX") {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("The C++ module source '", source->GetFullPath(),
                       "' of target '", gt->GetName(), "' is a '", lang,
                       "' source; a BMI-only compile needs a CXX source."));
            return;
          }
          if (target.HcrEnabled && lang != "C" && lang != "CXX") {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Reprobuild HCR profile unavailable for target '",
                       gt->GetName(), "': source '", source->GetFullPath(),
                       "' uses language '", lang,
                       "'; the current HCR support profile accepts only C "
                       "and CXX object sources."));
            return;
          }
          if (lang != "C" && lang != "CXX" && lang != "Fortran" &&
              lang != "CUDA" && lang != "ISPC") {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat(
                "The Reprobuild generator supports only C, CXX, "
                "Fortran, CUDA, ISPC, and Swift object sources; source '",
                source->GetFullPath(), "' uses language '", lang, "'."));
            return;
          }
          usedLanguages.insert(lang);

          cmMakefile const* mf = lg->GetMakefile();
          if (lang != "Fortran" && ReprobuildCompilerIsMsvc(mf, lang)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              "The Reprobuild generator M3 slice does not support MSVC "
              "/showIncludes dependency reports yet; refusing to build "
              "without "
              "recognized dependency evidence.");
            return;
          }
          if (lang != "Fortran" &&
              !ReprobuildCompilerUsesMakeDepfile(mf, lang)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat(
                "The Reprobuild generator M3 slice supports depfiles "
                "only for compilers that write a GCC-format depfile "
                "(GCC-compatible C/CXX/CUDA compilers, ispc); ", lang,
                " compiler id '",
                mf->GetSafeDefinition(
                  cmStrCat("CMAKE_", lang, "_COMPILER_ID")),
                "' is not supported."));
            return;
          }

          // The compile of a BMI-only source writes the BMI, which nothing
          // links.
          std::string const objRel = bmiOnly
            ? ReprobuildBmiOnlyOutputPath(binaryDir, gt, source, config,
                                          multiConfig)
            : ReprobuildConfigFullPath(binaryDir,
                                       cmStrCat(gt->GetObjectDirectory(config),
                                                gt->GetObjectName(source)),
                                       config, multiConfig);
          std::string const depRel = cmStrCat(objRel, ".d");
          compileOutputRels[source] = objRel;
          bool const scansCxxModules = lang == "CXX" &&
            (bmiOnly || gt->NeedDyndepForSource(lang, config, source));
          if (!bmiOnly &&
              (!source->IsPchSource() || mf->IsOn("CMAKE_LINK_PCH"))) {
            linkObjects.push_back(objRel);
          }
          ReprobuildAppendCleanFile(cleanFiles, binaryDir, objRel);
          ReprobuildAppendCleanFile(cleanFiles, binaryDir, depRel);
          std::vector<std::string> languageByproducts;
          if (lang == "ISPC") {
            std::string ispcSource =
              cmSystemTools::GetFilenameWithoutLastExtension(
                gt->GetObjectName(source));
            ispcSource =
              cmSystemTools::GetFilenameWithoutLastExtension(ispcSource);
            std::string headerDir = gt->GetObjectDirectory(config);
            if (cmValue prop = gt->GetProperty("ISPC_HEADER_DIRECTORY")) {
              headerDir =
                cmStrCat(lg->GetCurrentBinaryDirectory(), "/", *prop);
            }
            std::string const headerSuffix =
              gt->GetSafeProperty("ISPC_HEADER_SUFFIX");
            std::string const headerRel = ReprobuildConfigFullPath(
              binaryDir, cmStrCat(headerDir, "/", ispcSource, headerSuffix),
              config, multiConfig);
            languageByproducts.push_back(headerRel);
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, headerRel);
            std::vector<std::string> suffixes =
              detail::ComputeISPCObjectSuffixes(gt);
            // ispc writes a header and an object per target only when it
            // compiles for more than one; for a single instruction set the
            // `-o` object and the `-h` header are all it writes, as the
            // Ninja generator's `ispcSuffixes.size() > 1` guard reflects.
            if (suffixes.size() > 1) {
              std::vector<std::string> extraObjects =
                detail::ComputeISPCExtraObjects(gt->GetObjectName(source),
                                                gt->GetObjectDirectory(config),
                                                suffixes);
              for (std::string const& extraObject : extraObjects) {
                std::string const extraRel = ReprobuildConfigFullPath(
                  binaryDir, extraObject, config, multiConfig);
                languageByproducts.push_back(extraRel);
                ReprobuildAppendUnique(linkObjects, extraRel);
                ReprobuildAppendCleanFile(cleanFiles, binaryDir, extraRel);
                sawISPCMultiOutput = true;
              }
              // The per-target headers are generated headers, declared and
              // cleaned like the `-h` header and the per-target objects so
              // a cache hit restores them and `clean` removes them.
              // Upstream's Ninja generator leaves them undeclared.
              for (std::string const& targetHeaderRel :
                   ReprobuildISPCPerTargetHeaders(headerRel, suffixes)) {
                languageByproducts.push_back(targetHeaderRel);
                ReprobuildAppendCleanFile(cleanFiles, binaryDir,
                                          targetHeaderRel);
              }
            }
          }
          cmSystemTools::MakeDirectory(
            cmSystemTools::GetFilenamePath(cmStrCat(binaryDir, "/", objRel)));
          std::string sourcePath = source->GetFullPath();
          std::string sourceArg = sourcePath;
          std::string const binaryPrefix = cmStrCat(binaryDir, "/");
          // M27: when a binary-tree source file is produced by an attached
          // ``add_custom_command`` whose OUTPUT path is config-independent,
          // the COMMAND argv writes to the literal user-specified path.
          // The compile input must agree — otherwise gcc opens a path that
          // does not exist (the ``<binDir>/<config>/<file>`` rewrite below
          // is what the broken path looked like before the fix). We use
          // the same ``emittedCustomOutputs`` set the custom-command
          // emission populates for dedup: anything claimed there is the
          // canonical unprefixed location the COMMAND writes to.
          bool sourceLivesAtUnprefixedPath = false;
          if (multiConfig && sourcePath.rfind(binaryPrefix, 0) == 0) {
            std::string const sourceRel =
              ReprobuildRelativeTo(binaryDir, sourcePath);
            if (emittedCustomOutputs.count(sourceRel) > 0) {
              sourceLivesAtUnprefixedPath = true;
              sourcePath = sourceRel;
            }
          }
          if (multiConfig && !sourceLivesAtUnprefixedPath &&
              source->GetFullPath().rfind(binaryPrefix, 0) == 0) {
            sourcePath = ReprobuildConfigFullPath(
              binaryDir, source->GetFullPath(), config, true);
            sourceArg = cmStrCat(binaryDir, "/", sourcePath);
          }
          // TryCompile test sources live under each project's per-invocation
          // <binary_dir>/CMakeFiles/CMakeScratch/TryCompile-<random>/ scratch
          // dir, so projects with byte-identical probe content compile-hash
          // to distinct strong-fingerprint inputs and never share the action
          // cache. Stage the source through a content-addressed path under
          // the user-level reprobuild store so two projects asking the same
          // CMake check actually hit. The path move is symmetric — both
          // action.Inputs and the compiler-argv entry sourceArg adopt the
          // canonical path so weak and strong fingerprints both line up.
          // Only a source that needs nothing beside it is moved; see
          // ReprobuildTryCompileSourceIsRelocatable.
          if (this->GetCMakeInstance()->GetIsInTryCompile() &&
              ReprobuildTryCompileSourceIsRelocatable(source->GetFullPath(),
                                                      binaryDir)) {
            std::string const canonicalPath =
              ReprobuildCanonicaliseTryCompileSourcePath(sourceArg);
            if (canonicalPath != sourceArg) {
              sourcePath = canonicalPath;
              sourceArg = canonicalPath;
            }
          }

          std::vector<std::string> args;
          ReprobuildAppendCompilerTargetArgs(args, mf, lang);
          std::string explicitLanguageFlags;
          gt->AddExplicitLanguageFlags(explicitLanguageFlags, *source);
          ReprobuildAppendParsed(args, explicitLanguageFlags);

          std::string flags;
          lg->GetTargetCompileFlags(gt, config, lang, flags, "");
          ReprobuildAppendParsed(args, flags);
          ReprobuildAppendSourcePropertyCompileArgs(args, lg.get(), gt, source,
                                                    config, lang);

          std::vector<std::string> definitions;
          gt->GetCompileDefinitions(definitions, config, lang);
          for (std::string const& def : definitions) {
            args.push_back(cmStrCat("-D", def));
          }

          std::vector<std::string> includes;
          lg->GetIncludeDirectories(includes, gt, lang, config);
          // Where the include flags start: a Fortran compile puts the
          // source's own directory first among them (below).
          std::size_t const includeArgsBegin = args.size();
          for (std::string const& include : includes) {
            args.push_back(cmStrCat("-I", include));
          }

          std::map<std::string, std::string> pchSources;
          std::vector<std::string> pchArchs = gt->GetPchArchs(config, lang);
          for (std::string const& arch : pchArchs) {
            std::string const pchSource = gt->GetPchSource(config, lang, arch);
            if (!pchSource.empty()) {
              pchSources[pchSource] = arch;
            }
          }
          bool const sourceUsesPch = !pchSources.empty() &&
            !source->GetProperty("SKIP_PRECOMPILE_HEADERS");
          if (sourceUsesPch) {
            std::string pchOptions;
            auto const pchIt = pchSources.find(source->GetFullPath());
            if (pchIt != pchSources.end()) {
              pchOptions =
                gt->GetPchCreateCompileOptions(config, lang, pchIt->second);
            } else {
              pchOptions = gt->GetPchUseCompileOptions(config, lang);
            }
            ReprobuildAppendOptionList(args, pchOptions);
          }

          if (target.HcrEnabled) {
            std::string const compilerId =
              mf->GetSafeDefinition(cmStrCat("CMAKE_", lang, "_COMPILER_ID"));
            if (!ReprobuildCompilerSupportsHcr(compilerId)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild HCR profile unavailable for target '",
                         gt->GetName(), "': compiler id '", compilerId,
                         "' does not support the current debug-info and "
                         "patchable-function-entry HCR profile."));
              return;
            }
            if (ReprobuildContainsNoDebugFlag(args)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild HCR profile unavailable for target '",
                         gt->GetName(),
                         "': debug information was explicitly disabled by "
                         "compile flags."));
              return;
            }
            if (ReprobuildContainsLtoFlag(args)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild HCR profile unavailable for target '",
                         gt->GetName(),
                         "': LTO flags are incompatible with HCR affected "
                         "object lookup."));
              return;
            }
            ReprobuildAppendHcrCompilePolicy(args);
          }

          // The file a Fortran source is preprocessed to, and the input of
          // its compile (see ReprobuildFortranPreprocessedPath).
          std::string const fortranPreprocessedRel = lang == "Fortran"
            ? ReprobuildFortranPreprocessedPath(
                objRel, gt->GetObjectName(source),
                this->GetLanguageOutputExtension(*source),
                source->GetExtension())
            : std::string();
          if (lang == "Fortran") {
            std::string const& ppRel = fortranPreprocessedRel;
            std::string const ddiRel = cmStrCat(objRel, ".ddi");
            std::string const scanDepRel = cmStrCat(ppRel, ".d");

            ReprobuildAction scan;
            scan.Id = ReprobuildSafeId(
              cmStrCat("scan-", gt->GetName(), "-", objRel, configSuffix));
            scan.Var = ReprobuildNimIdent("action", nextActionVar++, scan.Id);
            scan.ToolId =
              ReprobuildSafeId(cmStrCat("reprobuild-cmake-", scan.Var));
            std::vector<std::string> scanLines;
            scanLines.push_back(
              cmStrCat(ReprobuildShellSingleQuote(
                         mf->GetSafeDefinition(ReprobuildCompilerVar(lang))),
                       " -cpp -E ", ReprobuildShellJoin(args), " ",
                       ReprobuildShellSingleQuote(sourceArg), " -o ",
                       ReprobuildShellSingleQuote(ppRel)));
            std::string const tdiRel =
              cmStrCat("CMakeFiles/reprobuild/dyndep/", target.Var, "-", lang,
                       "DependInfo.json");
            scanLines.push_back(cmStrCat(
              ReprobuildShellSingleQuote(cmSystemTools::GetCMakeCommand()),
              " -E cmake_ninja_depends --tdi=",
              ReprobuildShellSingleQuote(tdiRel),
              " --lang=Fortran --src=", ReprobuildShellSingleQuote(ppRel),
              " --out=", ReprobuildShellSingleQuote(ppRel),
              " --dep=", ReprobuildShellSingleQuote(scanDepRel),
              " --obj=", ReprobuildShellSingleQuote(objRel),
              " --ddi=", ReprobuildShellSingleQuote(ddiRel),
              " --src-orig=", ReprobuildShellSingleQuote(sourceArg)));
            std::string const scanWrapper =
              cmStrCat(wrapperDir, "/", scan.ToolId);
            if (!ReprobuildWriteCommandScript(scanWrapper, binaryDir,
                                              scanLines)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat(
                  "Could not write Reprobuild Fortran scanner wrapper: ",
                  scanWrapper));
              return;
            }
            usedTools.insert(scan.ToolId);
            scan.Inputs = { sourcePath, tdiRel };
            if (declareOutputs) {
              scan.Outputs = { ppRel, ddiRel };
              scan.Depfile = scanDepRel;
            } else {
              scan.Cacheable = false;
            }
            dyndepDdis[lang].push_back(ddiRel);
            dyndepScanActions[lang].push_back(scan.Id);
            dyndepActionMaps[lang].push_back(
              { objRel,
                ReprobuildSafeId(cmStrCat("compile-", gt->GetName(), "-",
                                          objRel, configSuffix)) });
            target.CustomActions.push_back(std::move(scan));

            // The compile reads the scan's preprocessed source, as the Ninja
            // generator's does (cmNinjaTargetGenerator::WriteObjectBuildStatement
            // when the source is explicitly preprocessed): with the
            // language's post-process flag (`-fpreprocessed` for GNU), and
            // with the original source's directory first among the include
            // directories, so that a Fortran INCLUDE line, which the
            // preprocessor leaves to the compiler, still finds a file beside
            // the source rather than beside the preprocessed copy.
            args.insert(
              args.begin() + static_cast<std::ptrdiff_t>(includeArgsBegin),
              cmStrCat("-I",
                       cmSystemTools::GetParentDirectory(
                         source->GetFullPath())));
            ReprobuildAppendParsed(
              args,
              mf->GetSafeDefinition(
                cmStrCat("CMAKE_", lang, "_POSTPROCESS_FLAG")));
            args.push_back("-o");
            args.push_back(objRel);
            args.push_back("-c");
            args.push_back(ppRel);
          } else if (lang == "ISPC") {
            args.push_back("-M");
            args.push_back("-MT");
            args.push_back(objRel);
            args.push_back("-MF");
            args.push_back(depRel);
            args.push_back("-o");
            args.push_back(objRel);
            args.push_back("--emit-obj");
            args.push_back(sourceArg);
            if (!languageByproducts.empty()) {
              args.push_back("-h");
              args.push_back(languageByproducts.front());
            }
          } else {
            if (lang == "CUDA" &&
                gt->GetPropertyAsBool("CUDA_SEPARABLE_COMPILATION")) {
              ReprobuildAppendParsed(
                args, mf->GetSafeDefinition("_CMAKE_CUDA_RDC_FLAG"));
            }
            if (scansCxxModules) {
              std::string const ddiRel = cmStrCat(objRel, ".ddi");
              std::string const scanDepRel = cmStrCat(ddiRel, ".d");
              ReprobuildAction scan;
              scan.Id = ReprobuildSafeId(
                cmStrCat("scan-", gt->GetName(), "-", objRel, configSuffix));
              scan.Var =
                ReprobuildNimIdent("action", nextActionVar++, scan.Id);
              scan.ToolId =
                ReprobuildSafeId(cmStrCat("reprobuild-cmake-", scan.Var));
              std::string const scanner =
                mf->GetSafeDefinition("CMAKE_CXX_COMPILER_CLANG_SCAN_DEPS");
              if (scanner.empty()) {
                this->GetCMakeInstance()->IssueMessage(
                  MessageType::FATAL_ERROR,
                  "The Reprobuild generator M6 CXX module path requires "
                  "CMAKE_CXX_COMPILER_CLANG_SCAN_DEPS.");
                return;
              }
              // As CMAKE_CXX_SCANDEP_SOURCE (Compiler/Clang-CXX.cmake): an
              // MSVC-frontend driver takes the output and dependency
              // options only behind `-clang:`. Bare, clang-cl reads `-MT`
              // and `-MD` as its runtime-library switches and writes no
              // depfile.
              std::string const clangOption =
                ReprobuildDriverHasMsvcFrontend(mf, lang) ? "-clang:" : "";
              std::vector<std::string> scanLines;
              scanLines.push_back(cmStrCat(
                ReprobuildShellSingleQuote(scanner), " -format=p1689 -- ",
                ReprobuildShellSingleQuote(
                  mf->GetSafeDefinition(ReprobuildCompilerVar(lang))),
                " ", ReprobuildShellJoin(args), " -x c++ ",
                ReprobuildShellSingleQuote(sourceArg), " -c ", clangOption,
                "-o ",
                ReprobuildShellSingleQuote(cmStrCat(clangOption, objRel)), " ",
                clangOption, "-MT ",
                ReprobuildShellSingleQuote(cmStrCat(clangOption, ddiRel)), " ",
                clangOption, "-MD ", clangOption, "-MF ",
                ReprobuildShellSingleQuote(cmStrCat(clangOption, scanDepRel)),
                " > ", ReprobuildShellSingleQuote(ddiRel)));
              std::string const scanWrapper =
                cmStrCat(wrapperDir, "/", scan.ToolId);
              if (!ReprobuildWriteCommandScript(scanWrapper, binaryDir,
                                                scanLines)) {
                this->GetCMakeInstance()->IssueMessage(
                  MessageType::FATAL_ERROR,
                  cmStrCat("Could not write Reprobuild CXX scanner wrapper: ",
                           scanWrapper));
                return;
              }
              usedTools.insert(scan.ToolId);
              scan.Inputs = { sourcePath };
              if (declareOutputs) {
                scan.Outputs = { ddiRel };
                scan.Depfile = scanDepRel;
              } else {
                scan.Cacheable = false;
              }
              dyndepDdis[lang].push_back(ddiRel);
              dyndepScanActions[lang].push_back(scan.Id);
              dyndepActionMaps[lang].push_back(
                { objRel,
                  ReprobuildSafeId(cmStrCat("compile-", gt->GetName(), "-",
                                            objRel, configSuffix)) });
              target.CustomActions.push_back(std::move(scan));
              std::string modmapFlag =
                mf->GetSafeDefinition("CMAKE_CXX_MODULE_MAP_FLAG");
              cmSystemTools::ReplaceString(modmapFlag, "<MODULE_MAP_FILE>",
                                           cmStrCat(objRel, ".modmap"));
              ReprobuildAppendParsed(args, modmapFlag);
            }
            if (!ReprobuildAppendDepfileFlags(args, mf, lang, objRel,
                                              depRel)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("The Reprobuild generator needs a GCC-format "
                         "depfile from the ",
                         lang,
                         " compiler, whose MSVC frontend defines no "
                         "CMAKE_DEPFILE_FLAGS_",
                         lang,
                         " for one; refusing to build without recognized "
                         "dependency evidence."));
              return;
            }
            if (bmiOnly) {
              // The rest of the compiler's BMI-only rule, after its flags:
              // `-o <OBJECT> --precompile <SOURCE>` for Clang
              // (Compiler/Clang-CXX.cmake).
              std::string bmiRule =
                mf->GetSafeDefinition("CMAKE_CXX_COMPILE_BMI");
              std::string::size_type const flagsAt = bmiRule.find("<FLAGS>");
              if (flagsAt == std::string::npos) {
                this->GetCMakeInstance()->IssueMessage(
                  MessageType::FATAL_ERROR,
                  cmStrCat("The Reprobuild generator compiles the BMI of "
                           "C++ module source '",
                           source->GetFullPath(), "' for target '",
                           gt->GetName(),
                           "' with CMAKE_CXX_COMPILE_BMI, which the CXX "
                           "compiler does not define with <FLAGS>."));
                return;
              }
              std::vector<std::string> bmiTail;
              ReprobuildAppendParsed(bmiTail, bmiRule.substr(flagsAt + 7));
              for (std::string& arg : bmiTail) {
                std::string other = arg;
                cmSystemTools::ReplaceString(other, "<OBJECT>", "");
                cmSystemTools::ReplaceString(other, "<SOURCE>", "");
                if (other.find('<') != std::string::npos) {
                  this->GetCMakeInstance()->IssueMessage(
                    MessageType::FATAL_ERROR,
                    cmStrCat("The Reprobuild generator cannot spell the "
                             "CMAKE_CXX_COMPILE_BMI rule '",
                             bmiRule, "' for target '", gt->GetName(), "': '",
                             arg, "' follows <FLAGS>."));
                  return;
                }
                cmSystemTools::ReplaceString(arg, "<OBJECT>", objRel);
                cmSystemTools::ReplaceString(arg, "<SOURCE>", sourceArg);
              }
              cm::append(args, bmiTail);
            } else {
              args.push_back("-o");
              args.push_back(objRel);
              args.push_back("-c");
              args.push_back(sourceArg);
            }
          }

          ReprobuildAction action;
          action.Id = ReprobuildSafeId(
            cmStrCat("compile-", gt->GetName(), "-", objRel, configSuffix));
          action.Var =
            ReprobuildNimIdent("action", nextActionVar++, action.Id);
          action.ToolId = ReprobuildToolId(lang);
          std::string const launcher =
            lg->GetRuleLauncher(gt, "RULE_LAUNCH_COMPILE", config);
          if (!launcher.empty()) {
            std::vector<std::string> launcherArgs;
            if (launcher.find(';') != std::string::npos) {
              cmList launcherList{ launcher };
              launcherArgs.assign(launcherList.begin(), launcherList.end());
            } else {
              ReprobuildAppendParsed(launcherArgs, launcher);
            }
            if (!launcherArgs.empty()) {
              action.ToolId =
                ReprobuildSafeId(cmStrCat("reprobuild-cmake-", action.Var));
              std::string const wrapperPath =
                cmStrCat(wrapperDir, "/", action.ToolId);
              if (!ReprobuildWriteLaunchedWrapper(
                    wrapperPath, launcherArgs,
                    mf->GetSafeDefinition(ReprobuildCompilerVar(lang)))) {
                this->GetCMakeInstance()->IssueMessage(
                  MessageType::FATAL_ERROR,
                  cmStrCat(
                    "Could not write Reprobuild compiler launcher wrapper: ",
                    wrapperPath));
                return;
              }
            }
          }
          usedTools.insert(action.ToolId);
          action.Args = args;
          // Tier 2a + 2c: lift every C/CXX compile action to inline-exec.
          // The compiler binary is fully resolved by CMake's language
          // detection (CMAKE_<LANG>_COMPILER), so the action is
          // self-contained and does not need a typed tool profile. This
          // makes the action runnable by the direct provider without going
          // through resolveAndWriteIdentity, AND lets the slow-path
          // engine skip per-action tool-profile lookups for compiles.
          // Fortran is excluded because its scan/dyndep machinery still
          // assumes tool-profile lookup.
          if (lang != "Fortran") {
            std::string const compilerPath =
              mf->GetSafeDefinition(ReprobuildCompilerVar(lang));
            if (!compilerPath.empty()) {
              action.Inline = true;
              action.InlineArgv.clear();
              // If a per-target RULE_LAUNCH_COMPILE launcher was configured,
              // prepend its argv. The wrapper script the slow path writes
              // (ReprobuildWriteLaunchedWrapper) effectively runs
              // ``<launcher_argv> <compiler> "$@"`` — inline-exec mirrors
              // that with the launcher argv directly in the action's argv.
              if (!launcher.empty()) {
                std::vector<std::string> launcherInline;
                if (launcher.find(';') != std::string::npos) {
                  cmList launcherList{ launcher };
                  launcherInline.assign(launcherList.begin(),
                                        launcherList.end());
                } else {
                  ReprobuildAppendParsed(launcherInline, launcher);
                }
                for (std::string const& part : launcherInline) {
                  action.InlineArgv.push_back(part);
                }
              }
              action.InlineArgv.push_back(compilerPath);
              for (std::string const& arg : args) {
                action.InlineArgv.push_back(arg);
              }
              action.InlineCwd = binaryDir;
            }
          }
          if (lang == "Fortran") {
            action.Inputs = { fortranPreprocessedRel };
          } else {
            action.Inputs = { sourcePath };
          }
          if (declareOutputs) {
            action.Outputs = { objRel };
            cm::append(action.Outputs, languageByproducts);
          } else {
            action.Cacheable = false;
          }
          // ORDER AGAINST THIS TARGET'S CUSTOM COMMANDS, ALWAYS -- this used
          // to live in the `else` above, so it applied only when the action
          // did NOT declare its outputs (`declareOutputs` is `!IsCrossConfig`,
          // i.e. false only in the cross-config case). In the ordinary
          // single-config build, which is nearly every build, a compile action
          // was emitted with no ordering edge to the commands generating its
          // own sources.
          //
          // WHY THAT IS NOT CAUGHT BY THE DEPFILE. A source that includes a
          // GENERATED header has no recorded dependency on it until a depfile
          // exists, and no depfile exists until the source has compiled once.
          // So on a clean build nothing orders the compile after the
          // generator:
          // `-j1` passes because the generator happens to be scheduled first,
          // and `-j8` races and fails with the generated header "not found".
          // Green on a developer's machine, intermittently red in CI.
          //
          // Ninja does not have this problem because CMake emits an explicit
          // order-only (`||`) edge from every object in a target to that
          // target's custom commands. This is that edge. It is unconditional
          // because the ordering requirement does not depend on whether the
          // action declares outputs or is cacheable -- only on the fact that
          // something in this target may generate a source this compile reads.
          for (ReprobuildAction const& custom : target.CustomActions) {
            ReprobuildAppendUnique(action.Deps, custom.Id);
          }
          if (declareOutputs && lang != "Fortran") {
            action.Depfile = depRel;
            // A relocatable probe's compile is served by RESTORING its
            // outputs into a fresh scratch directory, and the engine stores
            // no payloads for an action that leaves an undeclared file
            // behind (reprobuild's S7 gate): the depfile it writes beside
            // the object is that file. Its content names the object
            // cwd-relatively and the source and headers absolutely under
            // the store and the toolchain, so it is the same file in every
            // scratch directory and restoring it is exact.
            if (relocatableProbe) {
              ReprobuildAppendUnique(action.Outputs, depRel);
            }
          }
          if (declareOutputs && (lang == "Fortran" || scansCxxModules)) {
            action.DynamicDepsFile = cmStrCat("CMakeFiles/reprobuild/dyndep/",
                                              target.Var, "-", lang, ".rbdyn");
            if (lang == "CXX") {
              action.Inputs.push_back(cmStrCat(objRel, ".modmap"));
            }
          }
          if (sourceUsesPch) {
            for (std::string const& arch : pchArchs) {
              std::string const pchHeader =
                gt->GetPchHeader(config, lang, arch);
              if (!pchHeader.empty()) {
                action.Inputs.push_back(pchHeader);
              }
              std::string const pchSource =
                gt->GetPchSource(config, lang, arch);
              if (!source->IsPchSource() && !pchSource.empty()) {
                std::string const pchFile = gt->GetPchFile(config, lang, arch);
                if (!pchFile.empty()) {
                  action.Inputs.push_back(pchFile);
                }
                auto const pchAction = pchActionIds.find(pchSource);
                if (pchAction != pchActionIds.end()) {
                  action.Deps.push_back(pchAction->second);
                }
              }
            }
          }
          if (source->IsPchSource()) {
            action.Pool = ReprobuildPoolProperty(
              gt, source, "JOB_POOL_PRECOMPILE_HEADER", "JOB_POOL_COMPILE");
          } else {
            action.Pool = ReprobuildPoolProperty(
              gt, source, "JOB_POOL_COMPILE", "JOB_POOL_COMPILE");
          }
          action.CompileDirectory = binaryDir;
          action.CompileFile = sourceArg;
          action.CompileCommand = ReprobuildCompileDatabaseCommand(
            mf->GetSafeDefinition(ReprobuildCompilerVar(lang)), args);
          // A line too long for the command line goes to a response file
          // when the compiler reads one, and the process is started with it
          // (`@<rsp>`, nvcc's `--options-file <rsp>`). A compiler that reads
          // none, or whose reader cannot be given one of the arguments as
          // its command line gives it (nvcc: an argument holding `"`), keeps
          // its full line and declares no response file.
          std::string const argsText = cmJoin(args, " ");
          ReprobuildResponseFileReader const compileRsp =
            ReprobuildCompileResponseFileReader(mf, lang);
          if (argsText.size() > 2048 && compileRsp.Carries(args)) {
            std::string rspError;
            if (!ReprobuildMoveLineToResponseFile(action, args, compileRsp,
                                                  binaryDir, rspError)) {
              this->GetCMakeInstance()->IssueMessage(MessageType::FATAL_ERROR,
                                                     rspError);
              return;
            }
          }
          if (target.HcrEnabled && (lang == "C" || lang == "CXX")) {
            target.HcrObjects.push_back(
              ReprobuildHcrObject{ sourcePath, objRel, action.Id, lang });
          }
          target.CompileActions.push_back(std::move(action));
        }

        for (auto const& item : dyndepDdis) {
          std::string const& lang = item.first;
          std::vector<std::string> const& ddis = item.second;
          if (ddis.empty()) {
            continue;
          }
          std::string const stem =
            cmStrCat("CMakeFiles/reprobuild/dyndep/", target.Var, "-", lang);
          std::string const tdiRel = cmStrCat(stem, "DependInfo.json");
          std::string const mapRel = cmStrCat(stem, ".map");
          std::string const ddRel = ReprobuildDyndepCollationPath(
            binaryDir, gt, lang, config, multiConfig);
          std::string const moduleMapRel =
            ReprobuildCollatedModuleMapPath(ddRel, lang);
          std::string const fragmentRel = cmStrCat(stem, ".rbdyn");
          cmSystemTools::MakeDirectory(
            cmStrCat(binaryDir, "/", cmSystemTools::GetFilenamePath(ddRel)));
          ReprobuildCxxModuleCollation collation;
          if (lang == "CXX") {
            collation = ReprobuildCxxModuleCollationFor(
              this, binaryDir, gt, config, configSuffix, multiConfig);
          }
          std::vector<std::pair<std::string, std::string>> actionMap =
            dyndepActionMaps[lang];
          std::vector<std::string> converterDdis = ddis;
          for (ReprobuildCxxScannedCompile const& compile :
               collation.ImportableCompiles) {
            actionMap.emplace_back(compile.OutputRel, compile.ActionId);
            converterDdis.push_back(compile.DdiRel);
          }
          if (!ReprobuildWriteTargetDependInfo(
                cmStrCat(binaryDir, "/", tdiRel), gt, lg.get(), lang, config,
                collation.LinkedTargetDirs, collation.NativeTargetDir,
                compileOutputRels) ||
              !ReprobuildWriteDyndepActionMap(cmStrCat(binaryDir, "/", mapRel),
                                              actionMap)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Could not write Reprobuild ", lang,
                       " dyndep metadata for target ", gt->GetName()));
            return;
          }

          ReprobuildAction dyndep;
          dyndep.Id = ReprobuildSafeId(
            cmStrCat("dyndep-", gt->GetName(), "-", lang, configSuffix));
          dyndep.Var =
            ReprobuildNimIdent("action", nextActionVar++, dyndep.Id);
          dyndep.ToolId =
            ReprobuildSafeId(cmStrCat("reprobuild-cmake-", dyndep.Var));
          dyndep.Deps = dyndepScanActions[lang];
          for (std::string const& dep : collation.CollationDeps) {
            ReprobuildAppendUnique(dyndep.Deps, dep);
          }
          dyndep.Inputs = ddis;
          dyndep.Inputs.push_back(tdiRel);
          dyndep.Inputs.push_back(mapRel);
          for (std::string const& input : collation.CollationInputs) {
            ReprobuildAppendUnique(dyndep.Inputs, input);
          }
          if (declareOutputs) {
            dyndep.Outputs = { ddRel, fragmentRel, moduleMapRel };
            if (lang == "CXX") {
              for (auto const& mapEntry : dyndepActionMaps[lang]) {
                dyndep.Outputs.push_back(cmStrCat(mapEntry.first, ".modmap"));
              }
            }
          }
          dyndep.Cacheable = false;

          std::vector<std::string> dyndepLines;
          std::string command = cmStrCat(
            ReprobuildShellSingleQuote(cmSystemTools::GetCMakeCommand()),
            " -E cmake_ninja_dyndep --tdi=",
            ReprobuildShellSingleQuote(tdiRel), " --lang=", lang);
          if (lang == "CXX") {
            std::string modmapFormat = lg->GetMakefile()->GetSafeDefinition(
              "CMAKE_CXX_MODULE_MAP_FORMAT");
            if (modmapFormat.empty()) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                "The Reprobuild generator M6 CXX module path requires "
                "CMAKE_CXX_MODULE_MAP_FORMAT.");
              return;
            }
            command += cmStrCat(" --modmapfmt=", modmapFormat);
          }
          command += cmStrCat(" --dd=", ReprobuildShellSingleQuote(ddRel));
          for (std::string const& ddi : ddis) {
            command += " ";
            command += ReprobuildShellSingleQuote(ddi);
          }
          dyndepLines.push_back(command);
          // The converter comes from the Reprobuild installation that
          // builds this project, by absolute path. Without one, the wrapper
          // fails and names what it looked for: a fragment that is never
          // written fails the build closed, and nothing the action's PATH
          // happens to hold is run in the converter's place.
          if (fragmentConverter.empty()) {
            dyndepLines.push_back(cmStrCat(
              "echo ",
              ReprobuildShellSingleQuote(cmStrCat(
                "reprobuild-cmake: there is no ",
                ReprobuildDyndepFragmentConverterName(),
                " beside the Reprobuild CLI ",
                fragmentConverterCli.empty() ? std::string("(none found)")
                                             : fragmentConverterCli,
                "; configure with CMAKE_MAKE_PROGRAM or REPROBUILD_REPRO "
                "naming the repro of a complete Reprobuild installation")),
              " >&2; exit 127"));
          } else {
            std::string fragmentCommand = cmStrCat(
              ReprobuildShellSingleQuote(fragmentConverter), " --out ",
              ReprobuildShellSingleQuote(fragmentRel), " --map ",
              ReprobuildShellSingleQuote(mapRel));
            for (std::string const& ddi : converterDdis) {
              fragmentCommand += " ";
              fragmentCommand += ReprobuildShellSingleQuote(ddi);
            }
            dyndepLines.push_back(fragmentCommand);
          }
          std::string const dyndepWrapper =
            cmStrCat(wrapperDir, "/", dyndep.ToolId);
          if (!ReprobuildWriteCommandScript(dyndepWrapper, binaryDir,
                                            dyndepLines)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Could not write Reprobuild dyndep wrapper: ",
                       dyndepWrapper));
            return;
          }
          usedTools.insert(dyndep.ToolId);
          for (ReprobuildAction& compile : target.CompileActions) {
            if (compile.DynamicDepsFile == fragmentRel) {
              ReprobuildAppendUnique(compile.Deps, dyndep.Id);
              for (std::string const& provider :
                   collation.ProviderCompileIds) {
                ReprobuildAppendUnique(compile.Deps, provider);
              }
            }
          }
          target.CustomActions.push_back(std::move(dyndep));
        }

        auto objectOutputFor = [&](cmGeneratorTarget* objectTarget,
                                   cmSourceFile const* source) {
          return ReprobuildConfigFullPath(
            binaryDir,
            cmStrCat(objectTarget->GetObjectDirectory(config),
                     objectTarget->GetObjectName(source)),
            config, multiConfig);
        };
        auto appendObjectLibraryOutputs =
          [&](cmGeneratorTarget* objectTarget,
              std::vector<std::string>& objects,
              std::vector<std::string>& deps) {
            std::vector<cmSourceFile const*> objectSources;
            objectTarget->GetObjectSources(objectSources, config);
            for (cmSourceFile const* objectSource : objectSources) {
              std::string const objRel =
                objectOutputFor(objectTarget, objectSource);
              ReprobuildAppendUnique(objects, objRel);
              ReprobuildAppendUnique(
                deps,
                ReprobuildSafeId(cmStrCat("compile-", objectTarget->GetName(),
                                          "-", objRel, configSuffix)));
            }
          };

        auto appendCustomEventActions =
          [&](std::vector<cmCustomCommand> const& commands,
              std::string const& stage,
              std::vector<ReprobuildAction>& actions) {
            unsigned int eventIndex = 0;
            for (cmCustomCommand const& cc : commands) {
              cmCustomCommandGenerator ccg(cc, commandConfig, lg.get(), false,
                                           config);
              std::vector<std::string> commandLines =
                ReprobuildCustomCommandLines(ccg, false, std::string(),
                                             commandConfigArgvRewrite(ccg));
              if (commandLines.empty()) {
                continue;
              }

              ReprobuildAction event;
              event.Id = ReprobuildSafeId(cmStrCat(
                stage, "-", gt->GetName(), "-", eventIndex++, configSuffix));
              event.Var =
                ReprobuildNimIdent("action", nextActionVar++, event.Id);
              event.ToolId =
                ReprobuildSafeId(cmStrCat("reprobuild-cmake-", event.Var));
              event.Pool = cc.GetUsesTerminal() ? "console" : cc.GetJobPool();
              event.Inputs = ccg.GetDepends();
              event.Cacheable = false;
              for (std::string const& byproduct : ccg.GetByproducts()) {
                ReprobuildAppendCleanFile(
                  cleanFiles, lg->GetCurrentBinaryDirectory(), byproduct);
                if (declareOutputs) {
                  event.Outputs.push_back(ReprobuildRelativeTo(
                    binaryDir,
                    cmSystemTools::CollapseFullPath(
                      byproduct, lg->GetCurrentBinaryDirectory())));
                }
              }
              std::string const wrapperPath =
                cmStrCat(wrapperDir, "/", event.ToolId);
              if (!ReprobuildWriteCommandScript(wrapperPath, "",
                                                commandLines)) {
                this->GetCMakeInstance()->IssueMessage(
                  MessageType::FATAL_ERROR,
                  cmStrCat("Could not write Reprobuild build-event wrapper: ",
                           wrapperPath));
                return false;
              }
              usedTools.insert(event.ToolId);
              actions.push_back(std::move(event));
            }
            return true;
          };

        if (!appendCustomEventActions(gt->GetPreBuildCommands(), "pre-build",
                                      target.PreBuildActions) ||
            !appendCustomEventActions(gt->GetPreLinkCommands(), "pre-link",
                                      target.PreLinkActions) ||
            !appendCustomEventActions(gt->GetPostBuildCommands(), "post-build",
                                      target.PostBuildActions)) {
          return;
        }
        for (ReprobuildAction& compile : target.CompileActions) {
          for (ReprobuildAction const& preBuild : target.PreBuildActions) {
            ReprobuildAppendUnique(compile.Deps, preBuild.Id);
          }
        }

        for (ReprobuildAction const& compile : target.CompileActions) {
          target.ObjectOutputs.insert(target.ObjectOutputs.end(),
                                      compile.Outputs.begin(),
                                      compile.Outputs.end());
        }

        std::vector<std::string> cudaDeviceLinkActionIds;
        // Whether the target has a device link step is CMake's decision
        // (cmLinkLineDeviceComputer.cxx, which the Makefile and Ninja
        // generators ask too): CUDA_RESOLVE_DEVICE_SYMBOLS when it is set,
        // otherwise separable compilation in an executable or a shared
        // library, or a linked library that needs one. A static library is
        // device linked only on request.
        if (targetHasCudaSources && requireDeviceLinking(*gt, *lg, config)) {
          cmMakefile const* mf = lg->GetMakefile();
          if (mf->GetSafeDefinition("CMAKE_REPROBUILD_CUDA_PROFILE") ==
                "ClangFatbinary" &&
              mf->GetSafeDefinition("CMAKE_CUDA_COMPILER_ID") != "Clang" &&
              mf->GetSafeDefinition("CMAKE_CUDA_COMPILER_ID") !=
                "AppleClang") {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              "Reprobuild profile unavailable: Clang CUDA fatbinary and "
              "registration-stub profile requires a Clang CUDA compiler.");
            return;
          }
          std::string const deviceObjRel = ReprobuildConfigFullPath(
            binaryDir,
            cmStrCat(gt->GetObjectDirectory(config), "cmake_device_link",
                     mf->GetSafeDefinition("CMAKE_CUDA_OUTPUT_EXTENSION")),
            config, multiConfig);
          ReprobuildAction deviceLink;
          deviceLink.Id = ReprobuildSafeId(
            cmStrCat("device-link-", gt->GetName(), configSuffix));
          deviceLink.Var =
            ReprobuildNimIdent("action", nextActionVar++, deviceLink.Id);
          deviceLink.ToolId = ReprobuildToolId("CUDA");
          usedTools.insert(deviceLink.ToolId);
          std::string const cudaCompilerId =
            mf->GetSafeDefinition("CMAKE_CUDA_COMPILER_ID");
          if (cudaCompilerId == "Clang" || cudaCompilerId == "AppleClang") {
            std::string architecturesStr =
              gt->GetSafeProperty("CUDA_ARCHITECTURES");
            if (cmIsOff(architecturesStr)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                "CUDA_SEPARABLE_COMPILATION on Clang requires "
                "CUDA_ARCHITECTURES to be set.");
              return;
            }
            cmList architectures{ architecturesStr };
            if (architectures.empty()) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                "Reprobuild profile unavailable: Clang CUDA fatbinary and "
                "registration-stub flow requires CUDA_ARCHITECTURES.");
              return;
            }
            std::string const cudaDeviceLinker =
              mf->GetSafeDefinition("CMAKE_CUDA_DEVICE_LINKER");
            std::string const cudaFatbinary =
              mf->GetSafeDefinition("CMAKE_CUDA_FATBINARY");
            if (cudaDeviceLinker.empty() || cudaFatbinary.empty()) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                "Reprobuild profile unavailable: Clang CUDA fatbinary and "
                "registration-stub tools were not found.");
              return;
            }
            std::string const dlinkToolId =
              ReprobuildSafeId("reprobuild-cmake-cuda-device-linker");
            std::string const fatbinaryToolId =
              ReprobuildSafeId("reprobuild-cmake-cuda-fatbinary");
            if (!ReprobuildWriteWrapper(cmStrCat(wrapperDir, "/", dlinkToolId),
                                        cudaDeviceLinker) ||
                !ReprobuildWriteWrapper(
                  cmStrCat(wrapperDir, "/", fatbinaryToolId), cudaFatbinary)) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                "Could not write Reprobuild Clang CUDA tool wrappers.");
              return;
            }
            usedTools.insert(dlinkToolId);
            usedTools.insert(fatbinaryToolId);

            std::string const registerRel =
              ReprobuildConfigFullPath(binaryDir,
                                       cmStrCat(gt->GetObjectDirectory(config),
                                                "cmake_cuda_register.h"),
                                       config, multiConfig);
            std::string const fatbinRel = ReprobuildConfigFullPath(
              binaryDir,
              cmStrCat(gt->GetObjectDirectory(config), "cmake_cuda_fatbin.h"),
              config, multiConfig);
            std::vector<std::string> cubinRels;
            std::vector<std::string> cubinActionIds;
            for (std::string const& architectureKind : architectures) {
              std::string const architecture =
                architectureKind.substr(0, architectureKind.find('-'));
              std::string const cubinRel = ReprobuildConfigFullPath(
                binaryDir,
                cmStrCat(gt->GetObjectDirectory(config), "sm_", architecture,
                         ".cubin"),
                config, multiConfig);
              ReprobuildAction cubinLink;
              cubinLink.Id =
                ReprobuildSafeId(cmStrCat("cuda-device-link-", gt->GetName(),
                                          "-sm-", architecture, configSuffix));
              cubinLink.Var =
                ReprobuildNimIdent("action", nextActionVar++, cubinLink.Id);
              cubinLink.ToolId = dlinkToolId;
              cubinLink.Args = { cmStrCat("-arch=sm_", architecture) };
              if (cubinRels.empty()) {
                cubinLink.Args.push_back(
                  cmStrCat("--register-link-binaries=", registerRel));
              }
              cubinLink.Args.push_back("-o");
              cubinLink.Args.push_back(cubinRel);
              cm::append(cubinLink.Args, linkObjects);
              cubinLink.Inputs = linkObjects;
              for (ReprobuildAction const& compile : target.CompileActions) {
                ReprobuildAppendUnique(cubinLink.Deps, compile.Id);
              }
              if (declareOutputs) {
                cubinLink.Outputs = { cubinRel };
                if (cubinRels.empty()) {
                  cubinLink.Outputs.push_back(registerRel);
                }
              } else {
                cubinLink.Cacheable = false;
              }
              ReprobuildAppendCleanFile(cleanFiles, binaryDir, cubinRel);
              if (cubinRels.empty()) {
                ReprobuildAppendCleanFile(cleanFiles, binaryDir, registerRel);
              }
              cubinRels.push_back(cubinRel);
              cubinActionIds.push_back(cubinLink.Id);
              target.CustomActions.push_back(std::move(cubinLink));
            }

            ReprobuildAction fatbinary;
            fatbinary.Id = ReprobuildSafeId(
              cmStrCat("cuda-fatbinary-", gt->GetName(), configSuffix));
            fatbinary.Var =
              ReprobuildNimIdent("action", nextActionVar++, fatbinary.Id);
            fatbinary.ToolId = fatbinaryToolId;
            fatbinary.Args = { "-64", "-cmdline=--compile-only",
                               "-compress-all", "-link",
                               cmStrCat("--embedded-fatbin=", fatbinRel) };
            for (std::size_t i = 0; i < cubinRels.size(); ++i) {
              std::string const architecture =
                architectures[i].substr(0, architectures[i].find('-'));
              fatbinary.Args.push_back(cmStrCat(
                "-im=profile=sm_", architecture, ",file=", cubinRels[i]));
              fatbinary.Inputs.push_back(cubinRels[i]);
              fatbinary.Deps.push_back(cubinActionIds[i]);
            }
            if (declareOutputs) {
              fatbinary.Outputs = { fatbinRel };
            } else {
              fatbinary.Cacheable = false;
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, fatbinRel);
            std::string const fatbinaryActionId = fatbinary.Id;
            target.CustomActions.push_back(std::move(fatbinary));

            ReprobuildAction stubCompile;
            stubCompile.Id = ReprobuildSafeId(cmStrCat(
              "cuda-registration-stub-", gt->GetName(), configSuffix));
            stubCompile.Var =
              ReprobuildNimIdent("action", nextActionVar++, stubCompile.Id);
            stubCompile.ToolId = ReprobuildToolId("CUDA");
            usedTools.insert(stubCompile.ToolId);
            ReprobuildAppendCommonCompileArgs(stubCompile.Args, lg.get(), gt,
                                              config, "CUDA");
            cmLinkLineDeviceComputer deviceLinkComputer(
              lg.get(), lg->GetStateSnapshot().GetDirectory());
            std::string linkLibs;
            std::string linkFlags;
            std::string frameworkPath;
            std::string linkPath;
            lg->GetDeviceLinkFlags(deviceLinkComputer, config, linkLibs,
                                   linkFlags, frameworkPath, linkPath, gt);
            ReprobuildAppendParsed(stubCompile.Args, linkFlags);
            // CMAKE_CUDA_DEVICE_LINK_COMPILE's definitions, as the compiler
            // receives them once a shell has read the rule's text: this
            // argv runs with no shell, so the rule's `=\"\"` is an empty
            // value and its `=\\"<file>\\"` a quoted file name. link.stub
            // includes the two files by those names, and a quoted #include
            // is searched from link.stub's own directory first, so `-I.`
            // finds them from the build root the edge runs in.
            stubCompile.Args.push_back(
              "-D__CUDA_INCLUDE_COMPILER_INTERNAL_HEADERS__");
            stubCompile.Args.push_back("-D__NV_EXTRA_INITIALIZATION=");
            stubCompile.Args.push_back("-D__NV_EXTRA_FINALIZATION=");
            stubCompile.Args.push_back(
              cmStrCat("-DREGISTERLINKBINARYFILE=\"", registerRel, "\""));
            stubCompile.Args.push_back(
              cmStrCat("-DFATBINFILE=\"", fatbinRel, "\""));
            stubCompile.Args.push_back("-I.");
            ReprobuildAppendParsed(
              stubCompile.Args,
              mf->GetSafeDefinition("_CMAKE_COMPILE_AS_CUDA_FLAG"));
            std::string const linkStub =
              cmStrCat(mf->GetSafeDefinition(
                         "CMAKE_CUDA_COMPILER_TOOLKIT_LIBRARY_ROOT"),
                       "/bin/crt/link.stub");
            stubCompile.Args.push_back("-c");
            stubCompile.Args.push_back(linkStub);
            stubCompile.Args.push_back("-o");
            stubCompile.Args.push_back(deviceObjRel);
            stubCompile.Inputs = { fatbinRel, registerRel, linkStub };
            stubCompile.Deps = { fatbinaryActionId };
            if (declareOutputs) {
              stubCompile.Outputs = { deviceObjRel };
            } else {
              stubCompile.Cacheable = false;
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, deviceObjRel);
            cudaDeviceLinkActionIds.push_back(stubCompile.Id);
            target.CustomActions.push_back(std::move(stubCompile));
            ReprobuildAppendUnique(linkObjects, deviceObjRel);
            sawCudaDeviceLink = true;
            sawCudaClangFatbinary = true;
          } else {
            // nvcc's device link, as CMakeCUDAInformation.cmake's
            // CMAKE_CUDA_DEVICE_LINK_EXECUTABLE and _LIBRARY rules spell it
            // (the two are the same line) and the Ninja generator fills it
            // (cmNinjaNormalTargetGenerator::WriteNvidiaDeviceLinkStatement):
            //
            //   <CMAKE_CUDA_COMPILER> ${_CMAKE_CUDA_EXTRA_FLAGS}
            //     <LANGUAGE_COMPILE_FLAGS> <LINK_FLAGS>
            //     ${CMAKE_CUDA_COMPILE_OPTIONS_PIC}
            //     ${_CMAKE_CUDA_EXTRA_DEVICE_LINK_FLAGS} -shared -dlink
            //     <OBJECTS> -o <TARGET> <LINK_LIBRARIES>
            //     ${__IMPLICIT_DLINK_FLAGS}
            //
            // The compile flags carry the architectures to link for, and the
            // libraries are the linked static libraries whose relocatable
            // device code this step resolves; without them a kernel calling
            // a library's __device__ function is an undefined reference.
            std::string deviceLangFlags;
            lg->AddLanguageFlagsForLinking(deviceLangFlags, gt, "CUDA",
                                           config);
            cmLinkLineDeviceComputer deviceLinkLineComputer(
              rootLg, rootLg->GetStateSnapshot().GetDirectory());
            std::string deviceLinkLibs;
            std::string deviceLinkFlags;
            std::string deviceFrameworkPath;
            std::string deviceLinkPath;
            lg->GetDeviceLinkFlags(deviceLinkLineComputer, config,
                                   deviceLinkLibs, deviceLinkFlags,
                                   deviceFrameworkPath, deviceLinkPath, gt);
            ReprobuildAppendParsed(
              deviceLink.Args,
              mf->GetSafeDefinition("_CMAKE_CUDA_EXTRA_FLAGS"));
            ReprobuildAppendParsed(deviceLink.Args, deviceLangFlags);
            ReprobuildAppendParsed(deviceLink.Args, deviceLinkFlags);
            ReprobuildAppendParsed(
              deviceLink.Args,
              mf->GetSafeDefinition("CMAKE_CUDA_COMPILE_OPTIONS_PIC"));
            ReprobuildAppendParsed(
              deviceLink.Args,
              mf->GetSafeDefinition("_CMAKE_CUDA_EXTRA_DEVICE_LINK_FLAGS"));
            deviceLink.Args.push_back("-shared");
            deviceLink.Args.push_back("-dlink");
            cm::append(deviceLink.Args, linkObjects);
            deviceLink.Args.push_back("-o");
            deviceLink.Args.push_back(deviceObjRel);
            ReprobuildAppendParsed(deviceLink.Args, deviceLinkLibs);
            // __IMPLICIT_DLINK_FLAGS: the CUDA implicit link directories that
            // are not the host's and hold the device libraries (CMake tests
            // for libcurand_static.a).
            {
              cmList const hostDirs{ mf->GetSafeDefinition(
                "CMAKE_CUDA_HOST_IMPLICIT_LINK_DIRECTORIES") };
              for (std::string const& dir : cmList{ mf->GetSafeDefinition(
                     "CMAKE_CUDA_IMPLICIT_LINK_DIRECTORIES") }) {
                if (!cm::contains(hostDirs, dir) &&
                    cmSystemTools::FileExists(
                      cmStrCat(dir, "/libcurand_static.a"))) {
                  deviceLink.Args.push_back(cmStrCat("-L", dir));
                }
              }
            }
            deviceLink.Inputs = linkObjects;
            for (ReprobuildAction const& compile : target.CompileActions) {
              ReprobuildAppendUnique(deviceLink.Deps, compile.Id);
            }
            // The linked libraries of this project are built by their own
            // link edges: inputs of this one, and its predecessors.
            cmComputeLinkInformation* deviceCli =
              gt->GetLinkInformation(config);
            if (deviceCli) {
              for (cmComputeLinkInformation::Item const& item :
                   deviceCli->GetItems()) {
                cmGeneratorTarget const* dep = item.Target;
                if (!dep || dep->IsImported() ||
                    (dep->GetType() != cmStateEnums::STATIC_LIBRARY &&
                     dep->GetType() != cmStateEnums::SHARED_LIBRARY &&
                     dep->GetType() != cmStateEnums::MODULE_LIBRARY)) {
                  continue;
                }
                cmStateEnums::ArtifactType const artifact =
                  dep->HasImportLibrary(config)
                  ? cmStateEnums::ImportLibraryArtifact
                  : cmStateEnums::RuntimeBinaryArtifact;
                ReprobuildAppendUnique(
                  deviceLink.Inputs,
                  ReprobuildConfigPath(
                    ReprobuildRelativeTo(
                      binaryDir, dep->GetFullPath(config, artifact, true)),
                    config, multiConfig));
                ReprobuildAppendUnique(
                  deviceLink.Deps,
                  ReprobuildSafeId(
                    cmStrCat("link-", dep->GetName(), configSuffix)));
              }
            }
            if (declareOutputs) {
              deviceLink.Outputs = { deviceObjRel };
            } else {
              deviceLink.Cacheable = false;
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, deviceObjRel);
            cudaDeviceLinkActionIds.push_back(deviceLink.Id);
            target.CustomActions.push_back(std::move(deviceLink));
            ReprobuildAppendUnique(linkObjects, deviceObjRel);
            sawCudaDeviceLink = true;
          }
        }

        if (type == cmStateEnums::OBJECT_LIBRARY || isBmiOnlyTarget) {
          buildTargets.push_back(std::move(target));
          continue;
        }

        std::string linkLang = gt->GetLinkerLanguage(config);
        if (linkLang != "C" && linkLang != "CXX") {
          linkLang = sources.front()->GetLanguage();
        }
        usedLanguages.insert(linkLang);

        target.LinkAction.Id =
          ReprobuildSafeId(cmStrCat("link-", gt->GetName(), configSuffix));
        target.LinkAction.Var =
          ReprobuildNimIdent("action", nextActionVar++, target.LinkAction.Id);
        target.LinkAction.Pool =
          ReprobuildPoolProperty(gt, nullptr, "JOB_POOL_LINK", "");
        for (ReprobuildAction const& compile : target.CompileActions) {
          ReprobuildAppendUnique(target.LinkAction.Deps, compile.Id);
        }
        for (std::string const& deviceLinkAction : cudaDeviceLinkActionIds) {
          ReprobuildAppendUnique(target.LinkAction.Deps, deviceLinkAction);
        }
        for (ReprobuildAction& preLink : target.PreLinkActions) {
          for (ReprobuildAction const& compile : target.CompileActions) {
            ReprobuildAppendUnique(preLink.Deps, compile.Id);
          }
        }

        std::vector<std::string> linkDependencyActions;
        std::vector<std::string> linkLibraryInputs;
        auto appendLinkedTarget = [&](cmGeneratorTarget const* depTargetConst,
                                      bool includeObjectLibraryOutputs) {
          cmGeneratorTarget* depTarget =
            const_cast<cmGeneratorTarget*>(depTargetConst);
          if (!depTarget || depTarget->IsImported()) {
            return;
          }
          auto depType = depTarget->GetType();
          if (type == cmStateEnums::STATIC_LIBRARY &&
              depType != cmStateEnums::OBJECT_LIBRARY) {
            return;
          }
          if (depType == cmStateEnums::OBJECT_LIBRARY) {
            if (includeObjectLibraryOutputs) {
              appendObjectLibraryOutputs(depTarget, linkObjects,
                                         linkDependencyActions);
            }
            return;
          }
          if (depType == cmStateEnums::STATIC_LIBRARY ||
              depType == cmStateEnums::SHARED_LIBRARY ||
              depType == cmStateEnums::MODULE_LIBRARY ||
              depType == cmStateEnums::EXECUTABLE) {
            cmStateEnums::ArtifactType artifact =
              depTarget->HasImportLibrary(config)
              ? cmStateEnums::ImportLibraryArtifact
              : cmStateEnums::RuntimeBinaryArtifact;
            std::string const depPath = ReprobuildRelativeTo(
              binaryDir, depTarget->GetFullPath(config, artifact, true));
            ReprobuildAppendUnique(
              linkLibraryInputs,
              ReprobuildConfigPath(depPath, config, multiConfig));
            ReprobuildAppendUnique(
              linkDependencyActions,
              ReprobuildSafeId(
                cmStrCat("link-", depTarget->GetName(), configSuffix)));
          }
        };

        // M27: external objects whose underlying source file is produced by
        // an attached ``add_custom_command`` must use the literal path the
        // command writes to (no per-config subdir). Reprobuild does NOT
        // rewrite the COMMAND argv, so the on-disk path is exactly what the
        // user spelled in OUTPUT. Other external objects (raw .obj source
        // files added as ``add_library`` inputs that Reprobuild does NOT
        // build itself) likewise live at the literal path the user provided
        // — there is no Reprobuild-controlled per-config artifact for them.
        // Either way the right link-line input is the unprefixed path. We
        // continue to call ``ReprobuildConfigFullPath`` for object-library
        // outputs above (handled via ``appendLinkedTarget`` — those DO live
        // under ``<config>/`` because Reprobuild itself writes them).
        auto appendExternalObjectLinkInput = [&](cmSourceFile const* sf) {
          ReprobuildAppendUnique(
            linkObjects,
            ReprobuildCustomCommandFullPath(binaryDir, sf->GetFullPath()));
        };
        std::vector<cmSourceFile const*> externalObjects;
        gt->GetExternalObjects(externalObjects, config);
        for (cmSourceFile const* externalObject : externalObjects) {
          std::string const& objLib = externalObject->GetObjectLibrary();
          if (!objLib.empty()) {
            appendLinkedTarget(lg->FindGeneratorTargetToUse(objLib), true);
          } else {
            appendExternalObjectLinkInput(externalObject);
          }
        }
        if (cmComputeLinkInformation* cli = gt->GetLinkInformation(config)) {
          for (cmComputeLinkInformation::Item const& item : cli->GetItems()) {
            if (item.Target) {
              appendLinkedTarget(item.Target, false);
            } else if (item.ObjectSource) {
              std::string const& objLib =
                item.ObjectSource->GetObjectLibrary();
              if (!objLib.empty()) {
                appendLinkedTarget(lg->FindGeneratorTargetToUse(objLib), true);
              } else {
                appendExternalObjectLinkInput(item.ObjectSource);
              }
            }
          }
        }
        // The module-definition file the link line names (`/DEF:` from
        // CMAKE_LINK_DEF_FILE_FLAG, which GetTargetFlags adds below). When
        // CMake generates it -- WINDOWS_EXPORT_ALL_SYMBOLS, or more than one
        // `.def` source -- an action of its own writes it before the link,
        // as Ninja's pre-link `cmake -E __create_def` step does
        // (cmNinjaNormalTargetGenerator::WriteLinkStatement). Otherwise it
        // is the target's one `.def` source. Either way the link declares
        // it as an input. See spec/CMake-Reprobuild-Generator.md
        // (reprobuild-pm), "Generated module-definition files".
        std::string moduleDefinitionInput;
        std::string moduleDefinitionLinkPath;
        if (cmGeneratorTarget::ModuleDefinitionInfo const* mdi =
              gt->GetModuleDefinitionInfo(config)) {
          if (!mdi->DefFile.empty()) {
            moduleDefinitionLinkPath =
              ReprobuildRelativeTo(binaryDir, mdi->DefFile);
            moduleDefinitionInput = mdi->DefFileGenerated
              ? ReprobuildConfigFullPath(binaryDir, mdi->DefFile, config,
                                         multiConfig)
              : moduleDefinitionLinkPath;
          }
          if (mdi->DefFileGenerated) {
            ReprobuildAction createDef;
            createDef.Id = ReprobuildSafeId(
              cmStrCat("create-def-", gt->GetName(), configSuffix));
            createDef.Var =
              ReprobuildNimIdent("action", nextActionVar++, createDef.Id);
            // What `__create_def` reads, one path per line: the target's
            // objects when it exports all its symbols (only `.obj` files,
            // as Ninja lists them), then its `.def` sources, which it
            // merges. Written at generate time beside the `.def`, only when
            // its content changes.
            std::string const objectList =
              cmStrCat(moduleDefinitionInput, ".objs");
            std::vector<std::string> listed;
            if (mdi->WindowsExportAllSymbols) {
              for (std::string const& object : linkObjects) {
                if (cmHasLiteralSuffix(object, ".obj")) {
                  listed.push_back(object);
                }
              }
            }
            for (cmSourceFile const* defSource : mdi->Sources) {
              listed.push_back(defSource->GetFullPath());
            }
            std::string const objectListFull =
              cmStrCat(binaryDir, "/", objectList);
            cmSystemTools::MakeDirectory(
              cmSystemTools::GetFilenamePath(objectListFull));
            {
              cmGeneratedFileStream fout(objectListFull);
              fout.SetCopyIfDifferent(true);
              for (std::string const& path : listed) {
                fout << path << "\n";
              }
              if (!fout) {
                this->GetCMakeInstance()->IssueMessage(
                  MessageType::FATAL_ERROR,
                  cmStrCat("Could not write the Reprobuild module-definition "
                           "object list: ",
                           objectListFull));
                return;
              }
            }
            createDef.Inputs = listed;
            createDef.Inputs.push_back(objectList);
            // A cross-config link declares no outputs; neither does the
            // step before it, which is then not cached (as its symlink step).
            if (declareOutputs) {
              createDef.Outputs = { moduleDefinitionInput };
            } else {
              createDef.Cacheable = false;
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir,
                                      moduleDefinitionInput);
            createDef.Inline = true;
            createDef.InlineArgv = {
              cmSystemTools::GetCMakeCommand(), "-E",
              cmGlobalReprobuildGenerator::CreateModuleDefinitionCommand(),
              moduleDefinitionInput, objectList
            };
            // Off Windows `__create_def` reads COFF symbols with llvm-nm
            // (bindexplib.cxx); on Windows it reads the objects itself and
            // uses nm only for LLVM bitcode. Ninja passes CMAKE_NM the same
            // way.
            std::string const nm =
              lg->GetMakefile()->GetSafeDefinition("CMAKE_NM");
            if (!nm.empty()) {
              createDef.InlineArgv.push_back(cmStrCat("--nm=", nm));
            }
#ifndef _WIN32
            else if (mdi->WindowsExportAllSymbols) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild cannot write the module-definition file "
                         "of target '",
                         gt->GetName(),
                         "' (WINDOWS_EXPORT_ALL_SYMBOLS): off Windows, "
                         "CMake reads the objects' symbols with llvm-nm, "
                         "and CMAKE_NM is not set."));
              return;
            }
#endif
            createDef.InlineCwd = binaryDir;
            for (ReprobuildAction const& compile : target.CompileActions) {
              ReprobuildAppendUnique(createDef.Deps, compile.Id);
            }
            for (std::string const& deviceLinkAction :
                 cudaDeviceLinkActionIds) {
              ReprobuildAppendUnique(createDef.Deps, deviceLinkAction);
            }
            // Object-library objects are built by other targets' compiles,
            // which linkDependencyActions names; Ninja also runs the step
            // after the target's own pre-link commands.
            for (std::string const& depAction : linkDependencyActions) {
              ReprobuildAppendUnique(createDef.Deps, depAction);
            }
            for (ReprobuildAction const& preLink : target.PreLinkActions) {
              ReprobuildAppendUnique(createDef.Deps, preLink.Id);
            }
            target.PreLinkActions.push_back(std::move(createDef));
          }
        }
        for (std::string const& depAction : linkDependencyActions) {
          for (ReprobuildAction& preLink : target.PreLinkActions) {
            ReprobuildAppendUnique(preLink.Deps, depAction);
          }
          ReprobuildAppendUnique(target.LinkAction.Deps, depAction);
        }
        for (ReprobuildAction const& preLink : target.PreLinkActions) {
          ReprobuildAppendUnique(target.LinkAction.Deps, preLink.Id);
        }

        std::string const output = ReprobuildConfigFullPath(
          binaryDir, gt->GetFullPath(config), config, multiConfig);
        std::string const realOutput = ReprobuildConfigFullPath(
          binaryDir,
          gt->GetFullPath(config, cmStateEnums::RuntimeBinaryArtifact, true),
          config, multiConfig);
        ReprobuildAppendCleanFile(cleanFiles, binaryDir, output);
        ReprobuildAppendCleanFile(cleanFiles, binaryDir, realOutput);
        if (gt->IsBundleOnApple()) {
          std::string plistFull;
          if (gt->IsAppBundleOnApple()) {
            plistFull = cmStrCat(gt->GetDirectory(config), "/",
                                 gt->GetAppBundleDirectory(
                                   config, cmGeneratorTarget::ContentLevel),
                                 "/Info.plist");
          } else if (gt->IsFrameworkOnApple()) {
            plistFull = cmStrCat(
              gt->GetDirectory(config), "/",
              gt->GetFrameworkDirectory(config, cmGeneratorTarget::FullLevel),
              "/Resources/Info.plist");
          } else if (gt->IsCFBundleOnApple()) {
            plistFull = cmStrCat(gt->GetDirectory(config), "/",
                                 gt->GetCFBundleDirectory(
                                   config, cmGeneratorTarget::ContentLevel),
                                 "/Info.plist");
          }
          if (!plistFull.empty()) {
            ReprobuildAppendCleanFile(
              cleanFiles, binaryDir,
              ReprobuildConfigFullPath(binaryDir, plistFull, config,
                                       multiConfig));
          }
        }
        cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(
          cmStrCat(binaryDir, "/", realOutput)));

        if (type == cmStateEnums::STATIC_LIBRARY) {
          std::string const arTool =
            lg->GetMakefile()->GetSafeDefinition("CMAKE_AR");
          std::string const ranlibTool =
            lg->GetMakefile()->GetSafeDefinition("CMAKE_RANLIB");
          if (arTool.empty()) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Missing CMAKE_AR while writing static library target ",
                       gt->GetName()));
            return;
          }
          // Inline-exec: emit a single `ar rcs <output> <objects…>`
          // invocation. The flags collapse what the old multi-step shell
          // wrapper did
          // (`rm -f output; ar qc output objects…; ranlib output`) into one
          // direct call: `r` replaces matching members (so re-runs don't
          // accumulate duplicates the way `qc` would), `c` suppresses the
          // "creating archive" warning, and `s` writes the symbol table —
          // i.e. ar performs its own ranlib step. CMAKE_RANLIB is not invoked
          // separately on the modern toolchains the bench exercises; if an
          // AIX-style toolchain ever needs a follow-up ranlib edge we can
          // add it as a second inline-exec depending on this one.
          std::vector<std::string> archiveArgv = { arTool };
          if (ReprobuildDriverHasMsvcFrontend(lg->GetMakefile(), linkLang)) {
            // The librarian of an MSVC-frontend toolchain (lib.exe,
            // llvm-lib) reads `rcs` as an input file. Its line is CMake's
            // CMAKE_<LANG>_CREATE_STATIC_LIBRARY (Windows-MSVC.cmake):
            // `<CMAKE_AR> /nologo<platform flags> <LINK_FLAGS> /out:<TARGET>
            // <OBJECTS>`. `/out:` replaces the library, so a re-run
            // accumulates nothing. The platform flags are the rule's
            // machine flag under policy CMP0197 NEW.
            cmMakefile const* arMf = lg->GetMakefile();
            ReprobuildAppendParsed(archiveArgv,
                                   arMf->GetSafeDefinition("CMAKE_CL_NOLOGO"));
            ReprobuildAppendParsed(
              archiveArgv, arMf->GetSafeDefinition("_PLATFORM_ARCHIVE_FLAGS"));
            std::string staticLibraryFlags;
            lg->GetStaticLibraryFlags(staticLibraryFlags, config, linkLang,
                                      gt);
            ReprobuildAppendParsed(archiveArgv, staticLibraryFlags);
            archiveArgv.push_back(cmStrCat("/out:", output));
          } else {
            archiveArgv.push_back("rcs");
            archiveArgv.push_back(output);
          }
          cm::append(archiveArgv, linkObjects);
          if (ReprobuildDriverHasMsvcFrontend(lg->GetMakefile(), linkLang)) {
            // The arguments after the program, for the response file a
            // long line is passed in (below).
            target.LinkAction.Args.assign(archiveArgv.begin() + 1,
                                          archiveArgv.end());
          }
          target.LinkAction.Inline = true;
          target.LinkAction.InlineArgv = std::move(archiveArgv);
          target.LinkAction.Inputs = linkObjects;
          if (declareOutputs) {
            target.LinkAction.Outputs = { output };
          }
        } else {
          usedTools.insert(ReprobuildToolId(linkLang));
          std::string flags;
          std::string linkFlags;
          std::string linkLibs;
          std::string frameworkPath;
          std::string linkPath;
          // Reprobuild runs actions from the build root.  Use the root local
          // generator for link-line path conversion so CMake does not emit
          // library references relative to a target subdirectory.
          cmLinkLineComputer linkLineComputer(
            rootLg, rootLg->GetStateSnapshot().GetDirectory());
          lg->GetTargetFlags(&linkLineComputer, config, linkLibs, flags,
                             linkFlags, frameworkPath, linkPath, gt);
          lg->AppendDependencyInfoLinkerFlags(linkFlags, gt, config, linkLang);
          if (cmComputeLinkInformation* cli = gt->GetLinkInformation(config)) {
            std::string const rpath = linkLineComputer.ComputeRPath(*cli);
            if (!rpath.empty()) {
              if (!linkFlags.empty()) {
                linkFlags += " ";
              }
              linkFlags += rpath;
            }
          }
          std::vector<std::string> linkArgs;
          // CMAKE_<LANG>_LINK_MODE LINKER (clang-cl, cl.exe): CMake's own
          // rule runs the linker it resolved, not the compiler driver, and
          // spells every option for that linker. This edge does the same.
          // The driver cannot stand in: it runs its own default linker
          // (clang-cl takes a linker name in `-fuse-ld=`, not the path
          // CMake resolved), it reads an unknown `/`-prefixed token as a
          // file name, and it adds library directories of its own. The
          // line is the rule's (CMAKE_<LANG>_LINK_EXECUTABLE and
          // CMAKE_<LANG>_CREATE_SHARED_LIBRARY in Windows-MSVC.cmake):
          //
          //   <linker> /nologo <objects> /out:<image> /pdb:<pdb> [/dll]
          //     /version:<major>.<minor> <platform flags> <linker flags>
          //     <library paths> <libraries> [/IMPLIB:<lib>]
          //
          // A driver-mode frontend (IntelLLVM outside Visual Studio)
          // already wraps its linker options and keeps the driver line.
          bool const msvcLinkerLine =
            ReprobuildLinkRunsMsvcLinker(lg->GetMakefile(), linkLang);
          // The program run by the link edge: the linker for a LINKER-mode
          // link, the compiler driver otherwise.
          std::string linkProgram = lg->GetMakefile()->GetSafeDefinition(
            ReprobuildCompilerVar(linkLang));
          // A CUDA image is linked as CMake's rules for its compiler spell
          // it. nvcc's (CMakeCUDAInformation.cmake) run the host link
          // launcher, the host C++ compiler nvcc reports
          // (Internal/CMakeNVCCParseImplicitInfo.cmake):
          //
          //   <CMAKE_CUDA_HOST_LINK_LAUNCHER> <LINK_FLAGS> <OBJECTS>
          //     -o <TARGET> <LINK_LIBRARIES> <host implicit links>
          //
          // That rule has no <FLAGS>: the CUDA flags are nvcc's
          // (`--generate-code=...`), which the host compiler refuses, and
          // so is Linux-NVIDIA-CUDA.cmake's verbose link flag `-Wl,-v`,
          // which nvcc would refuse. Clang's (Compiler/Clang-CUDA.cmake)
          // run the CUDA compiler with its flags, as a C++ link does:
          //
          //   <CMAKE_CUDA_COMPILER> <FLAGS> <LINK_FLAGS> <OBJECTS>
          //     -o <TARGET> <LINK_LIBRARIES> <host implicit links>
          //
          // Both end with the host implicit links (`__IMPLICIT_LINKS`): the
          // toolkit's library directories, where the CUDA runtime CMake
          // adds to <LINK_LIBRARIES> is found. An MSVC-frontend link keeps
          // the MSVC linker line.
          bool const cudaLink = linkLang == "CUDA" && !msvcLinkerLine;
          bool const cudaHostLink = cudaLink &&
            lg->GetMakefile()->GetSafeDefinition("CMAKE_CUDA_COMPILER_ID") ==
              "NVIDIA";
          std::vector<std::string> cudaHostImplicitLinks;
          if (cudaHostLink) {
            std::string const launcher = lg->GetMakefile()->GetSafeDefinition(
              "CMAKE_CUDA_HOST_LINK_LAUNCHER");
            if (launcher.empty()) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild cannot link CUDA target '", gt->GetName(),
                         "': CMake determined no CUDA host link launcher "
                         "(CMAKE_CUDA_HOST_LINK_LAUNCHER is not set)."));
              return;
            }
            linkProgram = launcher;
          }
          if (cudaLink) {
            cmMakefile const* linkMf = lg->GetMakefile();
            for (std::string const& dir : cmList{ linkMf->GetSafeDefinition(
                   "CMAKE_CUDA_HOST_IMPLICIT_LINK_DIRECTORIES") }) {
              cudaHostImplicitLinks.push_back(cmStrCat("-L", dir));
            }
            for (std::string const& lib : cmList{ linkMf->GetSafeDefinition(
                   "CMAKE_CUDA_HOST_IMPLICIT_LINK_LIBRARIES") }) {
              cudaHostImplicitLinks.push_back(
                lib.find('/') != std::string::npos ? lib
                                                   : cmStrCat("-l", lib));
            }
          }
          // Set when the link writes a program database: its path, which
          // the edge declares.
          std::string linkPdb;
          if (msvcLinkerLine) {
            linkProgram = gt->GetLinkerTool(linkLang, config);
            if (linkProgram.empty()) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild cannot link target '", gt->GetName(),
                         "': CMake resolved no linker for ", linkLang,
                         " (CMAKE_LINKER is not set)."));
              return;
            }
          } else if (!cudaHostLink) {
            ReprobuildAppendCompilerTargetArgs(linkArgs, lg->GetMakefile(),
                                               linkLang);
            ReprobuildAppendParsed(linkArgs, flags);
          }
          if (!msvcLinkerLine) {
            ReprobuildAppendParsed(linkArgs, linkFlags);
            ReprobuildAppendParsed(linkArgs, frameworkPath);
            ReprobuildAppendParsed(linkArgs, linkPath);
          }
          if (linkLang == "Swift") {
            std::string swiftFlags;
            lg->GetTargetCompileFlags(gt, config, "Swift", swiftFlags, "");
            ReprobuildAppendParsed(linkArgs, swiftFlags);
            if (type == cmStateEnums::EXECUTABLE) {
              linkArgs.push_back("-emit-executable");
            } else if (type == cmStateEnums::SHARED_LIBRARY ||
                       type == cmStateEnums::MODULE_LIBRARY) {
              linkArgs.push_back("-emit-library");
            }
          }
          if (gt->HasSOName(config)) {
            cmGeneratorTarget::Names const names = gt->GetLibraryNames(config);
            std::string soname = names.SharedObject;
            if (gt->GetType() == cmStateEnums::SHARED_LIBRARY) {
              soname =
                cmStrCat(gt->GetInstallNameDirForBuildTree(config), soname);
            }
            std::string const soFlag =
              lg->GetMakefile()->GetSONameFlag(linkLang);
            if (!soFlag.empty()) {
              if (std::isspace(static_cast<unsigned char>(soFlag.back())) ||
                  !cmHasSuffix(soFlag, ",")) {
                std::string trimmed = soFlag;
                while (
                  !trimmed.empty() &&
                  std::isspace(static_cast<unsigned char>(trimmed.back()))) {
                  trimmed.pop_back();
                }
                linkArgs.push_back(trimmed);
                linkArgs.push_back(soname);
              } else {
                linkArgs.push_back(cmStrCat(soFlag, soname));
              }
            }
          }
          if (msvcLinkerLine) {
            cmMakefile const* linkMf = lg->GetMakefile();
            ReprobuildAppendParsed(
              linkArgs, linkMf->GetSafeDefinition("CMAKE_CL_NOLOGO"));
            cm::append(linkArgs, linkObjects);
            linkArgs.push_back(cmStrCat("/out:", realOutput));
            // `/pdb:` names the program database at CMake's configured
            // path (PDB_OUTPUT_DIRECTORY, PDB_NAME); without it the linker
            // would choose a path beside the image.
            std::string const pdbPath =
              ReprobuildConfigFullPath(binaryDir,
                                       cmStrCat(gt->GetPDBDirectory(config),
                                                "/", gt->GetPDBName(config)),
                                       config, multiConfig);
            linkArgs.push_back(cmStrCat("/pdb:", pdbPath));
            // The rule tells the linker to write a DLL (`_DLL_DRIVER`); no
            // flag variable carries it.
            if (type == cmStateEnums::SHARED_LIBRARY ||
                type == cmStateEnums::MODULE_LIBRARY) {
              linkArgs.push_back(
                linkMf->GetSafeDefinition("CMAKE_SYSTEM_NAME") ==
                    "WindowsKernelModeDriver"
                  ? "-driver"
                  : "/dll");
            }
            int versionMajor = 0;
            int versionMinor = 0;
            gt->GetTargetVersion(versionMajor, versionMinor);
            linkArgs.push_back(
              cmStrCat("/version:", versionMajor, ".", versionMinor));
            // Windows-MSVC.cmake writes these into the rule text only: the
            // machine flag under policy CMP0197 NEW, and the subsystem
            // flags of WindowsCE and WindowsKernelModeDriver.
            ReprobuildAppendParsed(
              linkArgs, linkMf->GetSafeDefinition("_PLATFORM_LINK_FLAGS"));
            ReprobuildAppendParsed(linkArgs, linkFlags);
            ReprobuildAppendParsed(linkArgs, frameworkPath);
            ReprobuildAppendParsed(linkArgs, linkPath);
            ReprobuildAppendParsed(linkArgs, linkLibs);
            // The project's flags may name another program database: the
            // last `/pdb:` wins. The path is the linker's, relative to the
            // build root the edge runs in.
            std::string const writtenPdb = ReprobuildMsvcLinkPdb(linkArgs);
            if (!writtenPdb.empty()) {
              linkPdb = ReprobuildConfigFullPath(
                binaryDir,
                cmSystemTools::CollapseFullPath(writtenPdb, binaryDir), "",
                false);
              cmSystemTools::MakeDirectory(cmSystemTools::GetFilenamePath(
                cmStrCat(binaryDir, "/", linkPdb)));
              ReprobuildAppendCleanFile(cleanFiles, binaryDir, linkPdb);
            }
          } else {
            linkArgs.push_back("-o");
            linkArgs.push_back(realOutput);
            cm::append(linkArgs, linkObjects);
            ReprobuildAppendParsed(linkArgs, linkLibs);
            cm::append(linkArgs, cudaHostImplicitLinks);
          }
          if (target.HcrEnabled && ReprobuildContainsLtoFlag(linkArgs)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Reprobuild HCR profile unavailable for target '",
                       gt->GetName(),
                       "': link flags request LTO/linker-plugin behavior, "
                       "which is incompatible with HCR linkgraph evidence."));
            return;
          }
          // A multi-config build keeps the generated module-definition file
          // in the configuration's directory, where its action writes it;
          // the flag CMake spelled names the configuration-less path.
          if (moduleDefinitionInput != moduleDefinitionLinkPath) {
            for (std::string& arg : linkArgs) {
              if (cmHasSuffix(arg, moduleDefinitionLinkPath)) {
                arg = cmStrCat(
                  arg.substr(0, arg.size() - moduleDefinitionLinkPath.size()),
                  moduleDefinitionInput);
              }
            }
          }
          target.LinkAction.ToolId = ReprobuildToolId(linkLang);
          target.LinkAction.Args = linkArgs;
          target.LinkAction.Inputs = linkObjects;
          for (std::string const& linkLibraryInput : linkLibraryInputs) {
            ReprobuildAppendUnique(target.LinkAction.Inputs, linkLibraryInput);
          }
          if (!moduleDefinitionInput.empty()) {
            ReprobuildAppendUnique(target.LinkAction.Inputs,
                                   moduleDefinitionInput);
          }
          if (declareOutputs) {
            target.LinkAction.Outputs = { realOutput };
            if (!linkPdb.empty()) {
              target.LinkAction.Outputs.push_back(linkPdb);
            }
          }
          // Set below for an MSVC-ABI link with an import library: the
          // command that creates an empty import library at
          // `guaranteedImportLibrary` when the linker writes none.
          std::string guaranteedImportLibrary;
          std::vector<std::string> createEmptyImportLibrary;
          if (gt->HasImportLibrary(config)) {
            std::string const importOutput = ReprobuildRelativeTo(
              binaryDir,
              gt->GetFullPath(config, cmStateEnums::ImportLibraryArtifact,
                              true));
            std::string const importOutputConfig =
              ReprobuildConfigPath(importOutput, config, multiConfig);
            if (!importOutput.empty()) {
              ReprobuildAppendCleanFile(cleanFiles, binaryDir,
                                        importOutputConfig);
              sawImportLibraryOutput = true;
              // The driver-based link command hand-built above carries no
              // import library flag, unlike CMake's
              // CMAKE_<LANG>_CREATE_SHARED_LIBRARY rule. A GNU-family linker
              // would therefore produce the DLL but never the import library
              // (.dll.a) declared as an output just above, so a consumer
              // opening that output fails. Emit the flag explicitly. Its
              // explicit /IMPLIB also preserves custom archive directories.
              //
              // The import library is an obligatory output under every
              // linker. MSVC link.exe writes none for an image that exports
              // nothing, so an MSVC-ABI link runs through
              // `cmake -E __reprobuild_link_with_import_library`, which
              // creates the empty library lld-link and GNU ld would have
              // written (see ReprobuildEmptyImportLibraryCommand). Every
              // MSVC-ABI link gets the step, not only link.exe ones: which
              // linker the compiler driver runs depends on its defaults,
              // `-fuse-ld`, LINKER_TYPE and user flags, and when the linker
              // did write the library the step changes nothing.
              std::string const linkerId =
                lg->GetMakefile()->GetSafeDefinition(
                  cmStrCat("CMAKE_", linkLang, "_COMPILER_ID"));
              std::string const linkerSimId =
                lg->GetMakefile()->GetSafeDefinition(
                  cmStrCat("CMAKE_", linkLang, "_SIMULATE_ID"));
              bool const gnuStyleLinker = linkerId == "GNU" ||
                ((linkerId == "Clang" || linkerId == "AppleClang") &&
                 linkerSimId != "MSVC");
              bool const msvcStyleLinker =
                linkerId == "MSVC" || linkerSimId == "MSVC";
              if (declareOutputs) {
                ReprobuildAppendUnique(target.LinkAction.Outputs,
                                       importOutputConfig);
              }
              if (gnuStyleLinker) {
                target.LinkAction.Args.push_back(
                  cmStrCat("-Wl,--out-implib,", importOutputConfig));
              } else if (msvcStyleLinker) {
                // Where the action invokes the compiler driver, pass the
                // option to its linker by the driver's frontend convention: an
                // MSVC-frontend driver gets `/link`, a GNU-frontend driver
                // `-Xlinker`. A LINKER-mode line already runs the linker
                // and takes the option as it is.
                if (!msvcLinkerLine) {
                  std::string const frontend =
                    lg->GetMakefile()->GetSafeDefinition(cmStrCat(
                      "CMAKE_", linkLang, "_COMPILER_FRONTEND_VARIANT"));
                  target.LinkAction.Args.push_back(
                    linkerId == "MSVC" || frontend == "MSVC" ? "/link"
                                                             : "-Xlinker");
                }
                target.LinkAction.Args.push_back(
                  cmStrCat("/IMPLIB:", importOutputConfig));

                // Named after the action id, which is stable, rather than
                // the Nim variable, whose ordinal shifts when a target is
                // added earlier in the project: the path is a declared
                // input, so a renamed file would change this edge's key.
                std::string const defRel =
                  cmStrCat("CMakeFiles/reprobuild/empty-import/",
                           target.LinkAction.Id, ".def");
                if (!ReprobuildWriteEmptyImportDefinition(
                      cmStrCat(binaryDir, "/", defRel),
                      cmSystemTools::GetFilenameName(realOutput),
                      type != cmStateEnums::EXECUTABLE)) {
                  this->GetCMakeInstance()->IssueMessage(
                    MessageType::FATAL_ERROR,
                    cmStrCat("Could not write the Reprobuild empty import "
                             "library definition: ",
                             binaryDir, "/", defRel));
                  return;
                }
                std::string createError;
                createEmptyImportLibrary = ReprobuildEmptyImportLibraryCommand(
                  lg->GetMakefile(), linkLang, defRel, importOutputConfig,
                  createError);
                if (createEmptyImportLibrary.empty()) {
                  this->GetCMakeInstance()->IssueMessage(
                    MessageType::FATAL_ERROR,
                    cmStrCat("Reprobuild cannot guarantee the import library ",
                             importOutputConfig, " of target '", gt->GetName(),
                             "': ", createError,
                             ". The MSVC linker writes no import library for "
                             "an image that exports nothing, so the link "
                             "step creates an empty one."));
                  return;
                }
                guaranteedImportLibrary = importOutputConfig;
                target.LinkAction.Inputs.push_back(defRel);
              }
            }
          }
          if (declareOutputs && gt->HasLinkDependencyFile(config)) {
            target.LinkAction.Depfile = lg->GetLinkDependencyFile(gt, config);
            ReprobuildAppendCleanFile(cleanFiles, binaryDir,
                                      target.LinkAction.Depfile);
            sawLinkDepfile = true;
          }
          // Tier 2a + 2c: lift the link action to inline-exec. The compiler
          // path is fully resolved (CMAKE_<LANG>_COMPILER) and the action is
          // self-contained. Build InlineArgv from target.LinkAction.Args
          // AFTER the HasImportLibrary block above has appended its
          // -Wl,--out-implib flag, so InlineArgv stays a faithful copy of
          // the final argv list.
          {
            std::string const& linkerPath = linkProgram;
            if (!linkerPath.empty()) {
              target.LinkAction.Inline = true;
              target.LinkAction.InlineArgv.clear();
              if (!guaranteedImportLibrary.empty()) {
                // Two steps in one edge: link, then create the empty import
                // library if the linker wrote none. One edge, because the
                // import library belongs to the link that names it.
                target.LinkAction.InlineArgv = {
                  cmSystemTools::GetCMakeCommand(), "-E",
                  cmGlobalReprobuildGenerator::LinkWithImportLibraryCommand(),
                  guaranteedImportLibrary
                };
                cm::append(target.LinkAction.InlineArgv,
                           createEmptyImportLibrary);
                target.LinkAction.InlineArgv.emplace_back("--");
              }
              target.LinkAction.InlineArgv.push_back(linkerPath);
              for (std::string const& arg : target.LinkAction.Args) {
                target.LinkAction.InlineArgv.push_back(arg);
              }
              target.LinkAction.InlineCwd = binaryDir;
            } else if (!guaranteedImportLibrary.empty()) {
              this->GetCMakeInstance()->IssueMessage(
                MessageType::FATAL_ERROR,
                cmStrCat("Reprobuild cannot guarantee the import library ",
                         guaranteedImportLibrary, " of target '",
                         gt->GetName(), "': CMAKE_", linkLang,
                         "_COMPILER is not set."));
              return;
            }
          }
        }
        if (!declareOutputs) {
          target.LinkAction.Cacheable = false;
        }
        target.HasLinkAction = true;

        if (type == cmStateEnums::SHARED_LIBRARY && output != realOutput) {
          cmGeneratorTarget::Names const names = gt->GetLibraryNames(config);
          std::string const soName = ReprobuildRelativeTo(
            binaryDir,
            cmStrCat(gt->GetDirectory(config), "/", names.SharedObject));
          ReprobuildAction symlinkAction;
          symlinkAction.Id = ReprobuildSafeId(
            cmStrCat("symlink-", gt->GetName(), configSuffix));
          symlinkAction.Var =
            ReprobuildNimIdent("action", nextActionVar++, symlinkAction.Id);
          // Inline-exec both symlink flavors: a framework's
          // "Versions/Current" shortcut uses `cmake -E create_symlink`, an
          // ordinary shared-library soname chain uses `cmake -E
          // cmake_symlink_library`. Both are single direct cmake.exe
          // invocations — no shell, no wrapper script.
          std::string const cmakeCmd = cmSystemTools::GetCMakeCommand();
          symlinkAction.Inline = true;
          symlinkAction.InlineCwd = binaryDir;
          if (gt->IsFrameworkOnApple()) {
            std::string const frameworkLinkTarget = cmStrCat(
              "Versions/Current/", cmSystemTools::GetFilenameName(realOutput));
            symlinkAction.InlineArgv = { cmakeCmd, "-E", "create_symlink",
                                         frameworkLinkTarget, output };
          } else {
            symlinkAction.InlineArgv = {
              cmakeCmd,   "-E",   "cmake_symlink_library",
              realOutput, soName, output
            };
          }
          symlinkAction.Inputs = { realOutput };
          if (declareOutputs) {
            symlinkAction.Outputs = { output };
          } else {
            symlinkAction.Cacheable = false;
          }
          if (soName != output && soName != realOutput) {
            if (declareOutputs) {
              symlinkAction.Outputs.insert(symlinkAction.Outputs.begin(),
                                           soName);
            }
            ReprobuildAppendCleanFile(cleanFiles, binaryDir, soName);
          }
          ReprobuildAppendCleanFile(cleanFiles, binaryDir, output);
          symlinkAction.Deps = { target.LinkAction.Id };
          sawSymlinkOutput = true;
          target.SymlinkActions.push_back(std::move(symlinkAction));
        }

        if (target.HcrEnabled) {
          if (target.HcrObjects.empty()) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Reprobuild HCR profile unavailable for target '",
                       gt->GetName(),
                       "': no C or CXX object compile actions were available "
                       "for affected object lookup."));
            return;
          }
          ReprobuildAction linkGraph;
          linkGraph.Id = ReprobuildSafeId(
            cmStrCat("hcr-linkgraph-", gt->GetName(), configSuffix));
          linkGraph.Var =
            ReprobuildNimIdent("action", nextActionVar++, linkGraph.Id);
          linkGraph.ToolId =
            ReprobuildSafeId(cmStrCat("reprobuild-cmake-", linkGraph.Var));
          linkGraph.Inputs = { realOutput };
          linkGraph.Cacheable = false;
          std::string const linkGraphRel = cmStrCat(
            "CMakeFiles/reprobuild/hcr/", linkGraph.Var, ".linkgraph");
          if (declareOutputs) {
            linkGraph.Outputs = { linkGraphRel };
          }
          // The wrapper runs with the declared action `PATH` only (see
          // `ReprobuildActionPathVar`): the wrapper directory, the
          // toolchain's and binutils' directories and cmake's `bin`, and no
          // coreutils. So it uses nothing else: shell builtins, `nm`,
          // `readelf` and `otool` from the toolchain (each guarded by
          // `command -v`, as is `file`, which that `PATH` need not hold),
          // and cmake by absolute path for the directory and the rename.
          // `mkdir`, `dirname`, `head` and `mv` are not on that `PATH`.
          // Spec: reprobuild-pm spec/CMake-Reprobuild-Generator.md, "Hot
          // Code Reloading" (helper actions the generator writes).
          std::string const linkGraphDir =
            cmSystemTools::GetFilenamePath(linkGraphRel);
          std::string const cmakeCmd =
            ReprobuildShellSingleQuote(cmSystemTools::GetCMakeCommand());
          std::vector<std::string> lines;
          // `first N`: copy at most N lines of stdin, the last one even
          // without a trailing newline; a builtin-only `head -N`.
          lines.emplace_back(
            "first() { n=0; while [ \"$n\" -lt \"$1\" ] && "
            "{ IFS= read -r l || [ -n \"$l\" ]; }; do "
            "printf '%s\\n' \"$l\"; n=$((n + 1)); l=; done; }");
          lines.push_back(
            cmStrCat("out=", ReprobuildShellSingleQuote(linkGraphRel),
                     "; bin=", ReprobuildShellSingleQuote(realOutput),
                     "; tmp=\"$out.tmp\""));
          lines.push_back(cmStrCat(cmakeCmd, " -E make_directory ",
                                   ReprobuildShellSingleQuote(linkGraphDir)));
          lines.push_back(
            cmStrCat("{ printf '%s\\n' "
                     "'schema_id=reprobuild.hcr.linkgraph-evidence.v1'; "
                     "printf 'target=%s\\n' ",
                     ReprobuildShellSingleQuote(target.Name),
                     "; printf 'binary=%s\\n' \"$bin\"; "
                     "if command -v file >/dev/null 2>&1; then "
                     "printf '%s\\n' 'file_begin'; file \"$bin\"; "
                     "printf '%s\\n' 'file_end'; fi; "
                     "if command -v nm >/dev/null 2>&1; then "
                     "printf '%s\\n' 'symbols_begin'; "
                     "nm -an \"$bin\" 2>&1 | first 200; "
                     "printf '%s\\n' 'symbols_end'; fi; "
                     "if command -v otool >/dev/null 2>&1; then "
                     "printf '%s\\n' 'load_commands_begin'; "
                     "otool -l \"$bin\" 2>&1 | first 400; "
                     "printf '%s\\n' 'load_commands_end'; "
                     "elif command -v readelf >/dev/null 2>&1; then "
                     "printf '%s\\n' 'elf_symbols_begin'; "
                     "readelf -Ws \"$bin\" 2>&1 | first 400; "
                     "printf '%s\\n' 'elf_symbols_end'; fi; "
                     "} > \"$tmp\"; test -s \"$tmp\""));
          lines.push_back(cmStrCat(cmakeCmd, " -E rename \"$tmp\" \"$out\""));
          std::string const wrapperPath =
            cmStrCat(wrapperDir, "/", linkGraph.ToolId);
          if (!ReprobuildWriteCommandScript(wrapperPath, binaryDir, lines)) {
            this->GetCMakeInstance()->IssueMessage(
              MessageType::FATAL_ERROR,
              cmStrCat("Could not write Reprobuild HCR linkgraph wrapper: ",
                       wrapperPath));
            return;
          }
          usedTools.insert(linkGraph.ToolId);
          target.HcrLinkOutput = realOutput;
          target.HcrLinkGraph = linkGraphRel;
          target.HcrLinkGraphAction = linkGraph.Id;
          ReprobuildAppendCleanFile(cleanFiles, binaryDir, linkGraphRel);
          target.PostBuildActions.insert(target.PostBuildActions.begin(),
                                         std::move(linkGraph));
        }

        std::string finalDep = target.LinkAction.Id;
        if (!target.SymlinkActions.empty()) {
          finalDep = target.SymlinkActions.back().Id;
        }
        for (ReprobuildAction& postBuild : target.PostBuildActions) {
          ReprobuildAppendUnique(postBuild.Deps, finalDep);
          finalDep = postBuild.Id;
        }
        std::string const linkArgsText = cmJoin(target.LinkAction.Args, " ");
        // A line too long for the command line goes to a response file when
        // the program the edge runs reads one, quoted by that program's
        // rules, and the process is started with it. That program is the
        // MSVC linker or librarian, or the compiler driver of the link
        // language; the archive of any other toolchain runs `ar`, whose line
        // the generator keeps whole. A program that reads none (a CUDA link)
        // keeps its full line and declares no response file.
        bool const msvcFrontend =
          ReprobuildDriverHasMsvcFrontend(lg->GetMakefile(), linkLang);
        bool const archiveRunsAr =
          type == cmStateEnums::STATIC_LIBRARY && !msvcFrontend;
        // The MSVC librarian, or the MSVC linker of a LINKER-mode link.
        bool const msvcTool = type == cmStateEnums::STATIC_LIBRARY
          ? msvcFrontend
          : ReprobuildLinkRunsMsvcLinker(lg->GetMakefile(), linkLang);
        ReprobuildResponseFileReader const linkRsp =
          ReprobuildLinkResponseFileReader(lg->GetMakefile(), linkLang, type,
                                           msvcTool);
        if (!archiveRunsAr && linkArgsText.size() > 2048 &&
            linkRsp.Carries(target.LinkAction.Args)) {
          std::vector<std::string> const rspArgs = target.LinkAction.Args;
          std::string rspError;
          if (!ReprobuildMoveLineToResponseFile(
                target.LinkAction, rspArgs, linkRsp, binaryDir, rspError)) {
            this->GetCMakeInstance()->IssueMessage(MessageType::FATAL_ERROR,
                                                   rspError);
            return;
          }
        }

        for (std::string const& cleanFile : ReprobuildEvaluateCleanFiles(
               lg.get(), config, gt->GetProperty("ADDITIONAL_CLEAN_FILES"))) {
          ReprobuildAppendCleanFile(
            cleanFiles, lg->GetCurrentBinaryDirectory(), cleanFile);
        }
        // M27: clean files generated from custom-command OUTPUT/BYPRODUCTS
        // use the literal user-specified path (no config prefix) — must
        // agree with the corresponding ``custom.Outputs`` declarations and
        // with where the COMMAND argv actually writes the artifact.
        std::vector<cmSourceFile const*> customCommands;
        gt->GetCustomCommands(customCommands, config);
        for (cmSourceFile const* sf : customCommands) {
          cmCustomCommandGenerator ccg(*sf->GetCustomCommand(), commandConfig,
                                       lg.get(), false, config);
          for (std::string const& customOutput : ccg.GetOutputs()) {
            ReprobuildAppendCleanFile(
              cleanFiles, binaryDir,
              ReprobuildCustomCommandPath(
                binaryDir, lg->GetCurrentBinaryDirectory(), customOutput));
          }
          for (std::string const& byproduct : ccg.GetByproducts()) {
            ReprobuildAppendCleanFile(
              cleanFiles, binaryDir,
              ReprobuildCustomCommandPath(
                binaryDir, lg->GetCurrentBinaryDirectory(), byproduct));
          }
        }
        std::vector<cmCustomCommand> buildEventCommands =
          gt->GetPreBuildCommands();
        cm::append(buildEventCommands, gt->GetPreLinkCommands());
        cm::append(buildEventCommands, gt->GetPostBuildCommands());
        for (cmCustomCommand const& cc : buildEventCommands) {
          cmCustomCommandGenerator ccg(cc, commandConfig, lg.get(), false,
                                       config);
          for (std::string const& byproduct : ccg.GetByproducts()) {
            ReprobuildAppendCleanFile(
              cleanFiles, binaryDir,
              ReprobuildCustomCommandPath(
                binaryDir, lg->GetCurrentBinaryDirectory(), byproduct));
          }
        }
        buildTargets.push_back(std::move(target));
      }

      for (std::string const& cleanFile : ReprobuildEvaluateCleanFiles(
             lg.get(), config,
             lg->GetMakefile()->GetProperty("ADDITIONAL_CLEAN_FILES"))) {
        ReprobuildAppendCleanFile(cleanFiles, lg->GetCurrentBinaryDirectory(),
                                  cleanFile);
      }
    }
  }

  auto terminalActionIds = [](ReprobuildTarget const& target) {
    std::vector<std::string> ids;
    if (target.IsUtility) {
      ids.push_back(target.UtilityAction.Id);
      return ids;
    }
    if (!target.PostBuildActions.empty()) {
      ids.push_back(target.PostBuildActions.back().Id);
    } else if (!target.SymlinkActions.empty()) {
      ids.push_back(target.SymlinkActions.back().Id);
    } else if (target.HasLinkAction) {
      ids.push_back(target.LinkAction.Id);
    } else {
      for (ReprobuildAction const& action : target.CompileActions) {
        ids.push_back(action.Id);
      }
      if (ids.empty()) {
        for (ReprobuildAction const& action : target.CustomActions) {
          ids.push_back(action.Id);
        }
      }
    }
    return ids;
  };
  auto appendInitialDeps = [](ReprobuildTarget& target,
                              std::vector<std::string> const& deps) {
    if (deps.empty()) {
      return;
    }
    if (target.IsUtility) {
      for (std::string const& dep : deps) {
        ReprobuildAppendUnique(target.UtilityAction.Deps, dep);
      }
      return;
    }
    std::vector<ReprobuildAction*> initialActions;
    if (!target.CustomActions.empty()) {
      for (ReprobuildAction& action : target.CustomActions) {
        initialActions.push_back(&action);
      }
    } else if (!target.PreBuildActions.empty()) {
      for (ReprobuildAction& action : target.PreBuildActions) {
        initialActions.push_back(&action);
      }
    } else if (!target.CompileActions.empty()) {
      for (ReprobuildAction& action : target.CompileActions) {
        initialActions.push_back(&action);
      }
    } else if (target.HasLinkAction) {
      initialActions.push_back(&target.LinkAction);
    }
    for (ReprobuildAction* action : initialActions) {
      for (std::string const& dep : deps) {
        ReprobuildAppendUnique(action->Deps, dep);
      }
    }
  };

  std::map<std::string, std::vector<std::string>> targetTerminals;
  for (ReprobuildTarget const& target : buildTargets) {
    targetTerminals[target.Name] = terminalActionIds(target);
  }
  for (ReprobuildTarget& target : buildTargets) {
    std::vector<std::string> deps;
    for (std::string const& depName : target.TargetDeps) {
      std::string const depTargetName = ReprobuildTargetName(
        depName, target.OutputConfig, target.CommandConfig, multiConfig);
      // A build event may name its own TARGET_FILE. Its position in the
      // target's action chain already orders that reference; feeding the
      // terminal action back into the initial actions creates a cycle.
      if (depTargetName == target.Name) {
        continue;
      }
      auto const it = targetTerminals.find(depTargetName);
      if (it != targetTerminals.end()) {
        cm::append(deps, it->second);
      }
    }
    appendInitialDeps(target, deps);
  }

  std::vector<std::string> allTargetDeps;
  for (ReprobuildTarget const& target : buildTargets) {
    if (target.IncludeInAll) {
      cm::append(allTargetDeps, terminalActionIds(target));
    }
  }

  // All builtin targets (install, install/local, install/strip, preinstall,
  // test, package, help, rebuild_cache) emit a single direct command, so they
  // collapse to `inlineExecCall(@argv, cwd=binaryDir)` — no per-target
  // synthetic package, no shell wrapper, no entry in `uses:`. The engine's
  // `reprobuild.builtin.exec` lowering launches the argv directly.
  auto addBuiltinTarget =
    [&](std::string const& name, std::vector<std::string> const& argv,
        std::vector<std::string> const& deps, bool usesTerminal) {
      ReprobuildTarget target;
      target.Name = name;
      target.Var = ReprobuildNimIdent("target", nextTargetVar++, name);
      target.IsUtility = true;
      target.IncludeInAll = false;
      target.UtilityAction.Id = ReprobuildSafeId(cmStrCat("builtin-", name));
      target.UtilityAction.Var =
        ReprobuildNimIdent("action", nextActionVar++, target.UtilityAction.Id);
      target.UtilityAction.Pool = usesTerminal ? "console" : "";
      target.UtilityAction.Deps = deps;
      target.UtilityAction.Cacheable = false;
      target.UtilityAction.Inline = true;
      target.UtilityAction.InlineArgv = argv;
      target.UtilityAction.InlineCwd = binaryDir;
      buildTargets.push_back(std::move(target));
      return true;
    };

  std::string const cmakeCmd = cmSystemTools::GetCMakeCommand();
  std::string const ctestCmd = cmSystemTools::GetCTestCommand();
  std::string const cpackCmd = cmSystemTools::GetCPackCommand();
  std::vector<std::string> helpTargets = { "all", "default", "clean" };
  auto addHelpTargetName = [&helpTargets](std::string const& name) {
    ReprobuildAppendUnique(helpTargets, name);
  };
  // `help` lists the project's own targets as well as the builtins, as
  // Ninja's `help` does (spec: reprobuild-pm
  // spec/CMake-Reprobuild-Generator.md, "Builtin Utility Targets": "`help`
  // should list CMake primary targets"). At this point `buildTargets` holds
  // only the project's targets; the builtins are appended below.
  for (ReprobuildTarget const& target : buildTargets) {
    addHelpTargetName(target.Name);
  }
  bool const skipInstallRules = rootMf->IsOn("CMAKE_SKIP_INSTALL_RULES");
  if (!skipInstallRules &&
      cmSystemTools::FileExists(cmStrCat(binaryDir, "/cmake_install.cmake"))) {
    if (!addBuiltinTarget("install", { cmakeCmd, "-P", "cmake_install.cmake" },
                          allTargetDeps, true) ||
        !addBuiltinTarget("install/local",
                          { cmakeCmd, "-DCMAKE_INSTALL_LOCAL_ONLY=1", "-P",
                            "cmake_install.cmake" },
                          {}, true) ||
        !addBuiltinTarget("install/strip",
                          { cmakeCmd, "-DCMAKE_INSTALL_DO_STRIP=1", "-P",
                            "cmake_install.cmake" },
                          allTargetDeps, true) ||
        !addBuiltinTarget(
          "preinstall", { cmakeCmd, "-E", "echo", "Built target preinstall" },
          allTargetDeps, false)) {
      return;
    }
    addHelpTargetName("install");
    addHelpTargetName("install/local");
    addHelpTargetName("install/strip");
    addHelpTargetName("preinstall");
  }
  if (rootMf->IsOn("CMAKE_TESTING_ENABLED")) {
    std::vector<std::string> testDeps = allTargetDeps;
    if (cmValue noall =
          rootMf->GetDefinition("CMAKE_SKIP_TEST_ALL_DEPENDENCY")) {
      if (noall.IsOn()) {
        testDeps.clear();
      }
    }
    cmList ctestArgs(rootMf->GetDefinition("CMAKE_CTEST_ARGUMENTS"));
    std::vector<std::string> testArgv = { ctestCmd };
    for (std::string const& arg : ctestArgs) {
      testArgv.push_back(arg);
    }
    if (!addBuiltinTarget("test", testArgv, testDeps, true)) {
      return;
    }
    addHelpTargetName("test");
  }
  if (cmSystemTools::FileExists(cmStrCat(binaryDir, "/CPackConfig.cmake"))) {
    std::vector<std::string> packageDeps;
    if (cmValue noPackageAll =
          rootMf->GetDefinition("CMAKE_SKIP_PACKAGE_ALL_DEPENDENCY")) {
      if (noPackageAll.IsOff()) {
        packageDeps = allTargetDeps;
      }
    } else {
      packageDeps = allTargetDeps;
    }
    if (!addBuiltinTarget("package",
                          { cpackCmd, "--config", "./CPackConfig.cmake" },
                          packageDeps, false)) {
      return;
    }
    addHelpTargetName("package");
  }
  if (cmSystemTools::FileExists(
        cmStrCat(binaryDir, "/CPackSourceConfig.cmake"))) {
    if (!addBuiltinTarget(
          "package_source",
          { cpackCmd, "--config", "./CPackSourceConfig.cmake" }, {}, false)) {
      return;
    }
    addHelpTargetName("package_source");
  }
  addHelpTargetName("help");
  addHelpTargetName("rebuild_cache");
  // `help`: use `cmake -E echo` instead of a shell `echo` so the action runs
  // directly without a cmd.exe / sh.exe interpreter — cmake.exe is always
  // available since the user just invoked it.
  if (!addBuiltinTarget("help",
                        { cmakeCmd, "-E", "echo",
                          cmStrCat("The Reprobuild generator provides: ",
                                   cmJoin(helpTargets, " ")) },
                        {}, false) ||
      !addBuiltinTarget("rebuild_cache",
                        { cmakeCmd, "--regenerate-during-build", "-S",
                          this->GetCMakeInstance()->GetHomeDirectory(), "-B",
                          binaryDir },
                        {}, true)) {
    return;
  }

  if (buildTargets.empty()) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      "The Reprobuild generator M4 slice requires at least one buildable "
      "target.");
    return;
  }

  for (std::string const& lang : usedLanguages) {
    std::string const compiler =
      this->LocalGenerators.front()->GetMakefile()->GetSafeDefinition(
        ReprobuildCompilerVar(lang));
    if (compiler.empty()) {
      this->GetCMakeInstance()->IssueMessage(
        MessageType::FATAL_ERROR,
        cmStrCat("Missing compiler path for language ", lang,
                 " while writing Reprobuild provider."));
      return;
    }
    // Only the sidecar (`<toolId>.repro-tool-profile`) is written. The
    // engine's PATH-only resolver looks for the sidecar directly on PATH
    // (libs/repro_tool_profiles/src/repro_tool_profiles.nim:
    // findToolProfileSidecarOnPath), so no on-disk wrapper executable is
    // needed as a PATH marker. The sidecar carries the real compiler
    // path; the build action's argv[0] is the compiler, launched
    // directly.
    std::string const wrapperPath =
      cmStrCat(wrapperDir, "/", ReprobuildToolId(lang));
    if (!ReprobuildWriteToolProfile(wrapperPath, compiler, toolPortabilityMode,
                                    true)) {
      this->GetCMakeInstance()->IssueMessage(
        MessageType::FATAL_ERROR,
        cmStrCat("Could not write Reprobuild compiler tool profile for ",
                 lang));
      return;
    }
  }
  // Archive (ar+ranlib) and symlink helpers were previously published as
  // synthetic packages (`reprobuild-cmake-ar-ranlib`,
  // `reprobuild-cmake-symlink`) backed by multi-step shell wrappers. Both
  // are now emitted as `inlineExecCall` actions in the per-target loop
  // above — the static-library link is one direct `ar rcs <output>
  // <objects…>` invocation, and the soname chain / framework shortcut is
  // one direct `cmake -E (cmake_symlink_library|create_symlink) …` call.
  // No wrappers, no synthetic packages, no entries in `uses:`.

  // The declared action `PATH` -- see `ReprobuildDeclaredActionPath` for
  // where the directories come from and what happens when one is missing.
  //
  // Computed ONCE, here, and consumed by BOTH emitters below
  // (`writeAction` for `reprobuild.nim`, the envelope trailer for
  // `trycompile.rbsz`). One value with two write sites is the only shape
  // in which no future action-construction site can forget to carry it:
  // this function constructs `ReprobuildAction` values in dozens of
  // places — compiles, links, symlinks, pre-build / pre-link /
  // post-build events, custom commands, dyndep and module scans, device
  // links, utility targets — and a per-action field would have to be set
  // at every one of them. The sibling defect in `repro_cli_support` was
  // exactly this shape: a fourth lowering site ~400 lines from the other
  // three was missed by a sweep of "the lowering sites".
  //
  // A relocatable try_compile project (`relocatableProbe`) leaves its
  // wrapper directory off: that directory lies inside the per-invocation
  // scratch directory, the declared `PATH` is keyed by value, and a probe's
  // actions are all inline-exec with absolute tool paths, so nothing in them
  // finds a program there (it holds only tool profiles).
  std::string const declaredActionPath = ReprobuildDeclaredActionPath(
    rootMf, usedLanguages, relocatableProbe ? std::string() : wrapperDir,
    cmSystemTools::GetCMakeCommand());

  std::set<std::string> allCleanFiles;
  for (auto const& entry : cleanFilesByConfig) {
    allCleanFiles.insert(entry.second.begin(), entry.second.end());
  }
  std::string const cleanManifestFile =
    cmStrCat(providerDir, "/clean.manifest");
  cmsys::ofstream cleanManifest(cleanManifestFile.c_str());
  if (!cleanManifest) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not write Reprobuild clean manifest: ",
               cleanManifestFile));
    return;
  }
  for (std::string const& path : allCleanFiles) {
    cleanManifest << path << "\n";
  }
  std::map<std::string, std::string> cleanManifestByConfig;
  if (multiConfig) {
    for (auto const& entry : cleanFilesByConfig) {
      std::string const configCleanManifestFile =
        cmStrCat(providerDir, "/clean-", entry.first, ".manifest");
      cmsys::ofstream configCleanManifest(configCleanManifestFile.c_str());
      if (!configCleanManifest) {
        this->GetCMakeInstance()->IssueMessage(
          MessageType::FATAL_ERROR,
          cmStrCat("Could not write Reprobuild clean manifest: ",
                   configCleanManifestFile));
        return;
      }
      for (std::string const& path : entry.second) {
        configCleanManifest << path << "\n";
      }
      cleanManifestByConfig[entry.first] = configCleanManifestFile;
    }
  }

  std::string const metadataFile = cmStrCat(providerDir, "/provider.meta");
  cmsys::ofstream metadata(metadataFile.c_str());
  if (!metadata) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not write Reprobuild provider metadata: ",
               metadataFile));
    return;
  }

  metadata << "generator=Reprobuild\n";
  metadata << "provider_version=3\n";
  metadata << "m2_action_state=generated\n";
  metadata << "m3_action_state=generated\n";
  metadata << "m4_action_state=generated\n";
  metadata << "m4_import_library_outputs="
           << (sawImportLibraryOutput ? "generated" : "not_applicable_on_host")
           << "\n";
  metadata << "m4_debug_symbol_outputs=not_applicable_on_host\n";
  metadata << "m4_link_depfiles="
           << (sawLinkDepfile ? "generated" : "unsupported_by_toolchain")
           << "\n";
  metadata << "m4_symlink_outputs="
           << (sawSymlinkOutput ? "generated" : "not_required_by_targets")
           << "\n";
  metadata << "m8_cuda_device_link="
           << (sawCudaDeviceLink ? "generated" : "not_required_by_targets")
           << "\n";
  metadata << "m8_cuda_clang_fatbinary="
           << (sawCudaClangFatbinary ? "generated" : "not_required_by_targets")
           << "\n";
  metadata << "m8_ispc_multiple_outputs="
           << (sawISPCMultiOutput ? "generated" : "not_required_by_targets")
           << "\n";
  metadata << "m8_swift_output_maps="
           << (sawSwiftOutputMap ? "generated" : "not_required_by_targets")
           << "\n";
  metadata << "m8_swift_split="
           << (sawSwiftSplit ? "generated" : "not_required_by_targets")
           << "\n";
  metadata << "m8_apple_bundles="
           << (sawAppleBundle ? "generated" : "not_applicable_on_host")
           << "\n";
  metadata << "source_dir=" << this->GetCMakeInstance()->GetHomeDirectory()
           << "\n";
  metadata << "binary_dir=" << binaryDir << "\n";
  metadata << "provider_root=" << providerDir << "\n";
  metadata << "wrapper_path=" << wrapperDir << "\n";
  metadata << "clean_manifest=" << cleanManifestFile << "\n";
  metadata << "cmake_regeneration=enabled\n";
  metadata << "cmake_regeneration_suppressed="
           << (this->GlobalSettingIsOn("CMAKE_SUPPRESS_REGENERATION")
                 ? "true"
                 : "false")
           << "\n";
  metadata << "cmake_command=" << cmSystemTools::GetCMakeCommand() << "\n";
  metadata << "cmake_regeneration_check_file=CMakeFiles/Makefile.cmake\n";
  metadata << "cmake_regeneration_glob_verify="
           << cmStrCat(binaryDir, "/CMakeFiles/VerifyGlobs.cmake") << "\n";
  metadata << "cmake_regeneration_provider_file="
           << cmStrCat(binaryDir, "/reprobuild.nim") << "\n";
  metadata << "cmake_regeneration_provider_state="
           << cmStrCat(providerDir, "/provider.last") << "\n";
  if (multiConfig) {
    metadata << "configurations=" << cmJoin(configs, ",") << "\n";
    metadata << "default_build_type=" << this->DefaultFileConfig << "\n";
    std::vector<std::string> defaultConfigs(this->DefaultConfigs.begin(),
                                            this->DefaultConfigs.end());
    metadata << "default_configs=" << cmJoin(defaultConfigs, ",") << "\n";
    std::vector<std::string> crossConfigs(this->CrossConfigs.begin(),
                                          this->CrossConfigs.end());
    metadata << "cross_configs=" << cmJoin(crossConfigs, ",") << "\n";
    for (auto const& entry : cleanManifestByConfig) {
      metadata << "clean_manifest_" << entry.first << "=" << entry.second
               << "\n";
    }
  }
  metadata << "default_target=all\n";

  std::vector<std::string> languages;
  this->GetEnabledLanguages(languages);
  metadata << "enabled_languages=" << cmJoin(languages, ",") << "\n";
  std::vector<std::string> targetNames;
  std::vector<std::string> hcrTargetNames;
  for (ReprobuildTarget const& target : buildTargets) {
    targetNames.push_back(target.Name);
    if (target.HcrEnabled) {
      hcrTargetNames.push_back(target.Name);
    }
  }
  metadata << "targets=all,default," << cmJoin(targetNames, ",") << "\n";
  metadata << "m10_hcr_targets="
           << (hcrTargetNames.empty() ? "not_enabled" : "generated") << "\n";
  metadata << "hcr_targets=" << cmJoin(hcrTargetNames, ",") << "\n";
  std::string const hcrMetadataFile =
    cmStrCat(providerDir, "/hcr.metadata.json");
  metadata << "hcr_metadata=" << hcrMetadataFile << "\n";

  cmsys::ofstream hcrMetadata(hcrMetadataFile.c_str());
  if (!hcrMetadata) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not write Reprobuild HCR metadata: ", hcrMetadataFile));
    return;
  }
  hcrMetadata << "{\n"
              << "  \"schemaId\": \"reprobuild.cmake.hcr.metadata.v1\",\n"
              << "  \"binaryDir\": " << ReprobuildJsonEscape(binaryDir)
              << ",\n"
              << "  \"sourceDir\": "
              << ReprobuildJsonEscape(
                   this->GetCMakeInstance()->GetHomeDirectory())
              << ",\n"
              << "  \"targets\": [";
  char const* hcrTargetSep = "";
  for (ReprobuildTarget const& target : buildTargets) {
    if (!target.HcrEnabled) {
      continue;
    }
    hcrMetadata << hcrTargetSep << "\n    {\n"
                << "      \"name\": " << ReprobuildJsonEscape(target.Name)
                << ",\n"
                << "      \"profile\": "
                << ReprobuildJsonEscape(target.HcrProfile) << ",\n"
                << "      \"linkAction\": "
                << ReprobuildJsonEscape(target.LinkAction.Id) << ",\n"
                << "      \"linkOutput\": "
                << ReprobuildJsonEscape(target.HcrLinkOutput) << ",\n"
                << "      \"linkGraphAction\": "
                << ReprobuildJsonEscape(target.HcrLinkGraphAction) << ",\n"
                << "      \"linkGraph\": "
                << ReprobuildJsonEscape(target.HcrLinkGraph) << ",\n"
                << "      \"objects\": [";
    char const* hcrObjectSep = "";
    for (ReprobuildHcrObject const& object : target.HcrObjects) {
      hcrMetadata << hcrObjectSep << "\n        {\n"
                  << "          \"source\": "
                  << ReprobuildJsonEscape(object.Source) << ",\n"
                  << "          \"object\": "
                  << ReprobuildJsonEscape(object.Object) << ",\n"
                  << "          \"compileAction\": "
                  << ReprobuildJsonEscape(object.CompileAction) << ",\n"
                  << "          \"language\": "
                  << ReprobuildJsonEscape(object.Language) << "\n"
                  << "        }";
      hcrObjectSep = ",";
    }
    hcrMetadata << "\n      ]\n"
                << "    }";
    hcrTargetSep = ",";
  }
  hcrMetadata << "\n  ]\n"
              << "}\n";

  std::string const providerFile = cmStrCat(binaryDir, "/reprobuild.nim");
  cmsys::ofstream provider(providerFile.c_str());
  if (!provider) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not write generated Reprobuild provider: ",
               providerFile));
    return;
  }
  provider << "import repro_project_dsl\n\n";
  provider << "package cmakeReprobuild:\n"
           << "  uses:\n";
  // Each use is declared WITHOUT a version range. A wrapper stands for
  // whichever tool CMake selected, and the project states no version for it,
  // so any range written here would be invented. Reprobuild holds a declared
  // range against the tool's `--version` report, and the placeholder
  // `>=1.0 <2.0` this used to emit refused every real compiler (gcc 14 is
  // not in it). The version is still probed and keyed into the tool's
  // profile; it is just not refused.
  for (std::string const& tool : usedTools) {
    provider << "    " << ReprobuildEscape(tool) << "\n";
  }
  provider << "\n  build:\n";
  for (ReprobuildPool const& pool : pools) {
    provider << "    discard buildPool(" << ReprobuildEscape(pool.Name) << ", "
             << pool.Capacity << "'u32)\n";
  }
  auto writeAction = [&provider,
                      &declaredActionPath](ReprobuildAction const& action) {
    provider << "    let " << action.Var << " = buildAction("
             << ReprobuildEscape(action.Id) << ", ";
    if (action.Inline) {
      provider << "inlineExecCall(";
      ReprobuildWriteStringArray(provider, action.InlineArgv);
      if (!action.InlineCwd.empty()) {
        provider << ", cwd = " << ReprobuildEscape(action.InlineCwd);
      }
      provider << ")";
    } else {
      provider << "publicCliCall(" << ReprobuildEscape(action.ToolId) << ", "
               << ReprobuildEscape(action.ToolId) << ", \"\", "
               << ReprobuildEscape(cmStrCat(action.ToolId, ".call"))
               << ", @[cliArgSeq(\"args\", ";
      ReprobuildWriteStringArray(provider, action.Args);
      provider << ", cpkPositional, 0)])";
    }
    provider << ", deps = ";
    ReprobuildWriteStringArray(provider, action.Deps);
    provider << ", inputs = ";
    ReprobuildWriteStringArray(provider, action.Inputs);
    provider << ", outputs = ";
    ReprobuildWriteStringArray(provider, action.Outputs);
    if (!action.OptionalOutputs.empty()) {
      provider << ", optionalOutputs = ";
      ReprobuildWriteStringArray(provider, action.OptionalOutputs);
    }
    provider << ", pool = " << ReprobuildEscape(action.Pool)
             << ", poolUnits = 1'u32";
    if (!action.Depfile.empty()) {
      provider << ", depfile = " << ReprobuildEscape(action.Depfile)
               << ", dependencyPolicy = makeDepfilePolicy("
               << ReprobuildEscape(action.Depfile) << ")";
    } else {
      // `automaticMonitorPolicy` is the spec baseline for opaque tools
      // (Reprobuild-Development M17), and it is what the in-tree
      // `c_cpp_cmake` convention emits for exactly these edges. The
      // engine monitors the process's real read-set instead of trusting
      // the statically declared `inputs` above.
      //
      // This used to emit `declaredOnlyDependencyPolicy()`, which
      // reprobuild REMOVED as an unapproved soundness hole: it did no
      // runtime monitoring yet still marked the action complete and
      // cacheable, so a changed input silently skipped a rebuild. Do
      // not reintroduce a declared-only policy here -- an action with
      // no monitorable evidence must declare a depfile (the branch
      // above) or be marked non-cacheable, never be completed on its
      // declared inputs.
      provider << ", dependencyPolicy = automaticMonitorPolicy()";
    }
    if (!action.DynamicDepsFile.empty()) {
      provider << ", dynamicDepsFile = "
               << ReprobuildEscape(action.DynamicDepsFile);
    }
    provider << ", cacheable = " << (action.Cacheable ? "true" : "false");
    if (!declaredActionPath.empty()) {
      // DECLARED, not inherited. The engine keys a `PATH` an action
      // declares BY VALUE (`keyedOnActionEnvironment` renders a declared
      // variable's bytes into the key; a passthrough one contributes only
      // its NAME), which is exactly the difference between "this edge ran
      // with some search path" and "this edge ran with THIS search path".
      provider << ", env = @[(\"PATH\", "
               << ReprobuildEscape(declaredActionPath) << ")]";
    }
    provider << ", commandStatsId = "
             << ReprobuildEscape(ReprobuildCommandStatsId(action.Id)) << ")\n";
  };
  for (ReprobuildTarget const& target : buildTargets) {
    if (target.IsUtility) {
      writeAction(target.UtilityAction);
      provider << "    let " << target.Var << " = target("
               << ReprobuildEscape(target.Name) << ", "
               << target.UtilityAction.Var << ")\n";
    } else {
      std::vector<std::string> actionVars;
      for (ReprobuildAction const& action : target.CustomActions) {
        writeAction(action);
        actionVars.push_back(action.Var);
      }
      for (ReprobuildAction const& action : target.PreBuildActions) {
        writeAction(action);
        actionVars.push_back(action.Var);
      }
      for (ReprobuildAction const& action : target.CompileActions) {
        writeAction(action);
        actionVars.push_back(action.Var);
      }
      for (ReprobuildAction const& action : target.PreLinkActions) {
        writeAction(action);
        actionVars.push_back(action.Var);
      }
      if (target.HasLinkAction) {
        writeAction(target.LinkAction);
        actionVars.push_back(target.LinkAction.Var);
      }
      for (ReprobuildAction const& action : target.SymlinkActions) {
        writeAction(action);
        actionVars.push_back(action.Var);
      }
      for (ReprobuildAction const& action : target.PostBuildActions) {
        writeAction(action);
        actionVars.push_back(action.Var);
      }
      // The target names every action it owns, in the order
      // `pushTarget` lists them in the `trycompile.rbsz` envelope, so both
      // descriptions declare the same members (Provider-Compile-Tiering.md
      // §"2c"). This matters beyond selection: a `target(...)` naming
      // exactly one action renames that action to the target's name, and
      // the action id is part of its cache key. Naming a plain library's or
      // executable's link alone here renamed `link-<target>` to `<target>`
      // on this route only, so a build that read this file and one that
      // read the envelope keyed the same link under two ids.
      provider << "    let " << target.Var << " = target("
               << ReprobuildEscape(target.Name) << ", @[";
      char const* actionSep = "";
      for (std::string const& actionVar : actionVars) {
        provider << actionSep << actionVar;
        actionSep = ", ";
      }
      provider << "])\n";
    }
  }
  if (multiConfig) {
    using TargetConfigKey = std::tuple<std::string, std::string, std::string>;
    std::map<TargetConfigKey, std::string> targetVarsByConfig;
    std::map<std::string, std::vector<ReprobuildTarget const*>>
      nativeTargetsByBase;
    std::vector<ReprobuildTarget const*> nativeAllTargets;
    for (ReprobuildTarget const& target : buildTargets) {
      if (!target.BaseName.empty()) {
        targetVarsByConfig.emplace(TargetConfigKey{ target.BaseName,
                                                    target.OutputConfig,
                                                    target.CommandConfig },
                                   target.Var);
        if (!target.IsCrossConfig) {
          nativeTargetsByBase[target.BaseName].push_back(&target);
        }
      }
      if (target.IncludeInAll && !target.IsCrossConfig) {
        nativeAllTargets.push_back(&target);
      }
    }
    auto commandConfigTargetVar =
      [&](std::string const& baseName, std::string const& outputConfig,
          std::string const& commandConfig) -> std::string {
      auto const it = targetVarsByConfig.find(
        TargetConfigKey{ baseName, outputConfig, commandConfig });
      if (it != targetVarsByConfig.end()) {
        return it->second;
      }
      return "";
    };

    for (std::string const& config : configs) {
      std::string const var = ReprobuildNimIdent("target", nextTargetVar++,
                                                 cmStrCat("all-", config));
      provider << "    let " << var << " = aggregate("
               << ReprobuildEscape(cmStrCat("all:", config))
               << ", targets = @[";
      char const* targetSep = "";
      for (ReprobuildTarget const& target : buildTargets) {
        if (!target.IncludeInAll || target.OutputConfig != config ||
            target.IsCrossConfig) {
          continue;
        }
        provider << targetSep << target.Var;
        targetSep = ", ";
      }
      provider << "])\n";
      provider << "    discard exportTarget("
               << ReprobuildEscape(cmStrCat("default:", config)) << ", " << var
               << ")\n";
    }

    for (auto const& entry : nativeTargetsByBase) {
      if (!this->CrossConfigs.empty()) {
        for (std::string const& commandConfig : configs) {
          std::string const var =
            ReprobuildNimIdent("target", nextTargetVar++,
                               cmStrCat(entry.first, "-all-", commandConfig));
          provider << "    let " << var << " = aggregate("
                   << ReprobuildEscape(
                        cmStrCat(entry.first, ":all:", commandConfig))
                   << ", targets = @[";
          char const* targetSep = "";
          for (std::string const& outputConfig : this->CrossConfigs) {
            std::string const targetVar =
              commandConfigTargetVar(entry.first, outputConfig, commandConfig);
            if (targetVar.empty()) {
              continue;
            }
            provider << targetSep << targetVar;
            targetSep = ", ";
          }
          provider << "])\n";
        }

        std::string const var = ReprobuildNimIdent(
          "target", nextTargetVar++, cmStrCat(entry.first, "-all"));
        provider << "    let " << var << " = aggregate("
                 << ReprobuildEscape(cmStrCat(entry.first, ":all"))
                 << ", targets = @[";
        char const* targetSep = "";
        for (std::string const& outputConfig : this->CrossConfigs) {
          std::string const targetVar = commandConfigTargetVar(
            entry.first, outputConfig, this->DefaultFileConfig);
          if (targetVar.empty()) {
            continue;
          }
          provider << targetSep << targetVar;
          targetSep = ", ";
        }
        provider << "])\n";
        continue;
      }

      for (std::string const& commandConfig : configs) {
        std::string const var =
          ReprobuildNimIdent("target", nextTargetVar++,
                             cmStrCat(entry.first, "-all-", commandConfig));
        provider << "    let " << var << " = aggregate("
                 << ReprobuildEscape(
                      cmStrCat(entry.first, ":all:", commandConfig))
                 << ", targets = @[";
        char const* targetSep = "";
        for (ReprobuildTarget const* target : entry.second) {
          provider << targetSep << target->Var;
          targetSep = ", ";
        }
        provider << "])\n";
      }

      std::string const var = ReprobuildNimIdent(
        "target", nextTargetVar++, cmStrCat(entry.first, "-all"));
      provider << "    let " << var << " = aggregate("
               << ReprobuildEscape(cmStrCat(entry.first, ":all"))
               << ", targets = @[";
      char const* targetSep = "";
      for (ReprobuildTarget const* target : entry.second) {
        provider << targetSep << target->Var;
        targetSep = ", ";
      }
      provider << "])\n";
    }
    for (auto const& entry : nativeTargetsByBase) {
      std::string const var = ReprobuildNimIdent(
        "target", nextTargetVar++, cmStrCat(entry.first, "-default"));
      provider << "    let " << var << " = aggregate("
               << ReprobuildEscape(entry.first) << ", targets = @[";
      char const* targetSep = "";
      for (std::string const& outputConfig : this->DefaultConfigs) {
        std::string const targetVar = commandConfigTargetVar(
          entry.first, outputConfig, this->DefaultFileConfig);
        if (targetVar.empty()) {
          continue;
        }
        provider << targetSep << targetVar;
        targetSep = ", ";
      }
      provider << "])\n";
    }

    provider << "    let allTarget = aggregate(\"all\", targets = @[";
    char const* targetSep = "";
    for (std::string const& config : this->DefaultConfigs) {
      for (ReprobuildTarget const* target : nativeAllTargets) {
        if (target->OutputConfig != config || target->BaseName.empty()) {
          continue;
        }
        std::string const targetVar = commandConfigTargetVar(
          target->BaseName, config, this->DefaultFileConfig);
        if (targetVar.empty()) {
          continue;
        }
        provider << targetSep << targetVar;
        targetSep = ", ";
      }
    }
    provider << "])\n"
             << "    discard exportTarget(\"default\", allTarget)\n"
             << "    defaultTarget(allTarget)\n";
  } else {
    provider << "    let allTarget = aggregate(\"all\", targets = @[";
    char const* targetSep = "";
    for (ReprobuildTarget const& target : buildTargets) {
      if (!target.IncludeInAll) {
        continue;
      }
      provider << targetSep << target.Var;
      targetSep = ", ";
    }
    provider << "])\n"
             << "    discard exportTarget(\"default\", allTarget)\n"
             << "    defaultTarget(allTarget)\n";
  }

  std::string const compileCommandsFile =
    cmStrCat(binaryDir, "/compile_commands.json");
  cmsys::ofstream compileCommands(compileCommandsFile.c_str());
  if (!compileCommands) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not write compile_commands.json: ",
               compileCommandsFile));
    return;
  }
  compileCommands << "[\n";
  char const* sep = "";
  for (ReprobuildTarget const& target : buildTargets) {
    if (target.IsUtility) {
      continue;
    }
    for (ReprobuildAction const& action : target.CompileActions) {
      compileCommands << sep << "  {\n"
                      << "    \"directory\": "
                      << ReprobuildJsonEscape(action.CompileDirectory) << ",\n"
                      << "    \"command\": "
                      << ReprobuildJsonEscape(action.CompileCommand) << ",\n"
                      << "    \"file\": "
                      << ReprobuildJsonEscape(action.CompileFile) << "\n"
                      << "  }";
      sep = ",\n";
    }
  }
  compileCommands << "\n]\n";

  std::string const launcherStateFile =
    cmStrCat(providerDir, "/launcher-state.txt");
  cmsys::ofstream launcherState(launcherStateFile.c_str());
  if (!launcherState) {
    this->GetCMakeInstance()->IssueMessage(
      MessageType::FATAL_ERROR,
      cmStrCat("Could not write Reprobuild launcher state: ",
               launcherStateFile));
    return;
  }
  launcherState << "action_state=generated\n";
  launcherState << "provider=" << providerFile << "\n";
  launcherState << "targets=all,default," << cmJoin(targetNames, ",") << "\n";

  // Tier 2a + 2c: emit ``trycompile.rbsz`` next to ``reprobuild.nim`` for
  // every CMake-generated project. The engine routes any work-dir
  // containing this marker to the pre-built
  // ``repro-cmake-trycompile-provider`` binary, skipping the per-project
  // provider compile entirely.
  //
  // Multi-config builds (``CMAKE_CROSS_CONFIGS`` /
  // ``CMAKE_DEFAULT_CONFIGS``) emit a v3 envelope that carries the
  // per-config and cross-config aggregates the slow path used to emit
  // exclusively into ``reprobuild.nim``. Single-config still emits a v3
  // envelope but with empty cross-config trailers (so v2 readers also
  // reject it — the bump is observable per spec).
  //
  // ``reprobuild.nim`` is still written alongside ``trycompile.rbsz``
  // so older ``repro`` binaries fall back transparently.
  //
  // Per Provider-Compile-Tiering.md §"2a/2c".
  {
    std::vector<std::string> directUsedTools(usedTools.begin(),
                                             usedTools.end());
    std::vector<ReprobuildAction const*> directActions;
    auto pushAction = [&](ReprobuildAction const& action) {
      directActions.push_back(&action);
    };

    // Collect every action attached to each build target, in the same
    // declaration order ``writeAction`` uses when emitting reprobuild.nim.
    // Skipping the loop's action-list construction would let the direct
    // provider miss pre-build / pre-link / symlink / post-build steps that
    // CMake legitimately attaches to library targets. Each descriptor's
    // members are exactly the members the same target's `target(...)`
    // names in reprobuild.nim: a one-member target renames its action, so
    // any difference would give an action a different id on each route.
    std::vector<ReprobuildTryCompileTargetDescriptor> directTargets;
    auto pushTarget = [&](ReprobuildTarget const& target) {
      ReprobuildTryCompileTargetDescriptor descriptor;
      descriptor.Name = target.Name;
      descriptor.IsAggregate = false;
      if (target.IsUtility) {
        pushAction(target.UtilityAction);
        descriptor.ActionIds.push_back(target.UtilityAction.Id);
      } else {
        for (ReprobuildAction const& action : target.CustomActions) {
          pushAction(action);
          descriptor.ActionIds.push_back(action.Id);
        }
        for (ReprobuildAction const& action : target.PreBuildActions) {
          pushAction(action);
          descriptor.ActionIds.push_back(action.Id);
        }
        for (ReprobuildAction const& action : target.CompileActions) {
          pushAction(action);
          descriptor.ActionIds.push_back(action.Id);
        }
        for (ReprobuildAction const& action : target.PreLinkActions) {
          pushAction(action);
          descriptor.ActionIds.push_back(action.Id);
        }
        if (target.HasLinkAction) {
          pushAction(target.LinkAction);
          descriptor.ActionIds.push_back(target.LinkAction.Id);
        }
        for (ReprobuildAction const& action : target.SymlinkActions) {
          pushAction(action);
          descriptor.ActionIds.push_back(action.Id);
        }
        for (ReprobuildAction const& action : target.PostBuildActions) {
          pushAction(action);
          descriptor.ActionIds.push_back(action.Id);
        }
      }
      directTargets.push_back(std::move(descriptor));
    };
    for (ReprobuildTarget const& target : buildTargets) {
      pushTarget(target);
    }

    // v3 cross-config descriptors. Empty in single-config builds — that
    // path's "all" aggregate still goes into ``directTargets`` below.
    std::vector<std::string> envelopeCrossConfigs;
    std::vector<ReprobuildTryCompileCrossConfigDescriptor>
      crossConfigDescriptors;
    std::vector<std::string> envelopeDefaultConfigs;
    std::string defaultTargetName = "all";

    if (multiConfig) {
      envelopeCrossConfigs = configs;
      envelopeDefaultConfigs = std::vector<std::string>(
        this->DefaultConfigs.begin(), this->DefaultConfigs.end());

      // Mirror the per-config "all:<Config>" aggregate the slow path
      // emits into ``reprobuild.nim``. Each entry references the
      // per-config build targets in ``directTargets``.
      for (std::string const& config : configs) {
        ReprobuildTryCompileCrossConfigDescriptor descriptor;
        descriptor.Name = cmStrCat("all:", config);
        descriptor.ConfigName = config;
        descriptor.BaseName.clear();
        for (ReprobuildTarget const& target : buildTargets) {
          if (!target.IncludeInAll || target.OutputConfig != config ||
              target.IsCrossConfig) {
            continue;
          }
          descriptor.ChildTargets.push_back(target.Name);
        }
        crossConfigDescriptors.push_back(std::move(descriptor));
      }

      // Per-base-name aggregates. Group config-qualified targets by
      // BaseName, then emit either CrossConfigs-fanout descriptors (one
      // per command-config plus the unsuffixed cross-config rollup) or
      // a per-config-config plus a default-config rollup, mirroring the
      // slow-path branches above.
      using TargetConfigKey =
        std::tuple<std::string, std::string, std::string>;
      std::map<TargetConfigKey, std::string> targetNamesByConfig;
      std::map<std::string, std::vector<ReprobuildTarget const*>>
        nativeTargetsByBase;
      for (ReprobuildTarget const& target : buildTargets) {
        if (!target.BaseName.empty()) {
          targetNamesByConfig.emplace(TargetConfigKey{ target.BaseName,
                                                       target.OutputConfig,
                                                       target.CommandConfig },
                                      target.Name);
          if (!target.IsCrossConfig) {
            nativeTargetsByBase[target.BaseName].push_back(&target);
          }
        }
      }
      auto commandConfigTargetName =
        [&](std::string const& baseName, std::string const& outputConfig,
            std::string const& commandConfig) -> std::string {
        auto const it = targetNamesByConfig.find(
          TargetConfigKey{ baseName, outputConfig, commandConfig });
        if (it != targetNamesByConfig.end()) {
          return it->second;
        }
        return "";
      };

      for (auto const& entry : nativeTargetsByBase) {
        if (!this->CrossConfigs.empty()) {
          for (std::string const& commandConfig : configs) {
            ReprobuildTryCompileCrossConfigDescriptor descriptor;
            descriptor.Name = cmStrCat(entry.first, ":all:", commandConfig);
            descriptor.ConfigName = commandConfig;
            descriptor.BaseName = entry.first;
            for (std::string const& outputConfig : this->CrossConfigs) {
              std::string const targetName = commandConfigTargetName(
                entry.first, outputConfig, commandConfig);
              if (targetName.empty()) {
                continue;
              }
              descriptor.ChildTargets.push_back(targetName);
            }
            crossConfigDescriptors.push_back(std::move(descriptor));
          }

          ReprobuildTryCompileCrossConfigDescriptor allDescriptor;
          allDescriptor.Name = cmStrCat(entry.first, ":all");
          allDescriptor.ConfigName.clear();
          allDescriptor.BaseName = entry.first;
          for (std::string const& outputConfig : this->CrossConfigs) {
            std::string const targetName = commandConfigTargetName(
              entry.first, outputConfig, this->DefaultFileConfig);
            if (targetName.empty()) {
              continue;
            }
            allDescriptor.ChildTargets.push_back(targetName);
          }
          crossConfigDescriptors.push_back(std::move(allDescriptor));
          continue;
        }

        for (std::string const& commandConfig : configs) {
          ReprobuildTryCompileCrossConfigDescriptor descriptor;
          descriptor.Name = cmStrCat(entry.first, ":all:", commandConfig);
          descriptor.ConfigName = commandConfig;
          descriptor.BaseName = entry.first;
          for (ReprobuildTarget const* target : entry.second) {
            descriptor.ChildTargets.push_back(target->Name);
          }
          crossConfigDescriptors.push_back(std::move(descriptor));
        }

        ReprobuildTryCompileCrossConfigDescriptor allDescriptor;
        allDescriptor.Name = cmStrCat(entry.first, ":all");
        allDescriptor.ConfigName.clear();
        allDescriptor.BaseName = entry.first;
        for (ReprobuildTarget const* target : entry.second) {
          allDescriptor.ChildTargets.push_back(target->Name);
        }
        crossConfigDescriptors.push_back(std::move(allDescriptor));
      }

      // Per-base-name default-config rollup (the unsuffixed ``<base>``
      // target). The slow path emits this in a separate loop AFTER the
      // per-base-name aggregates regardless of CrossConfigs — mirror that
      // here so v3 envelopes carry the same set of aggregate names.
      for (auto const& entry : nativeTargetsByBase) {
        ReprobuildTryCompileCrossConfigDescriptor defaultDescriptor;
        defaultDescriptor.Name = entry.first;
        defaultDescriptor.ConfigName.clear();
        defaultDescriptor.BaseName = entry.first;
        for (std::string const& outputConfig : this->DefaultConfigs) {
          std::string const targetName = commandConfigTargetName(
            entry.first, outputConfig, this->DefaultFileConfig);
          if (targetName.empty()) {
            continue;
          }
          defaultDescriptor.ChildTargets.push_back(targetName);
        }
        crossConfigDescriptors.push_back(std::move(defaultDescriptor));
      }

      // Top-level cross-config ``all`` rollup mirroring the slow path's
      // ``allTarget = aggregate("all", targets = @[...])``. The slow
      // path enumerates ``(DefaultConfigs × nativeAllTargets)`` so the
      // ``all`` aggregate references the leaf per-config build targets
      // directly. We match that shape here.
      ReprobuildTryCompileCrossConfigDescriptor crossAllDescriptor;
      crossAllDescriptor.Name = "all";
      crossAllDescriptor.ConfigName.clear();
      crossAllDescriptor.BaseName.clear();
      for (std::string const& config : this->DefaultConfigs) {
        for (ReprobuildTarget const& target : buildTargets) {
          if (!target.IncludeInAll || target.IsCrossConfig ||
              target.OutputConfig != config || target.BaseName.empty()) {
            continue;
          }
          std::string const targetName = commandConfigTargetName(
            target.BaseName, config, this->DefaultFileConfig);
          if (targetName.empty()) {
            continue;
          }
          crossAllDescriptor.ChildTargets.push_back(targetName);
        }
      }
      crossConfigDescriptors.push_back(std::move(crossAllDescriptor));
    } else {
      // Single-config: the synthetic "all" aggregate matches the
      // ``aggregate("all", targets = @[...])`` block in reprobuild.nim.
      ReprobuildTryCompileTargetDescriptor allDescriptor;
      allDescriptor.Name = "all";
      allDescriptor.IsAggregate = true;
      for (ReprobuildTarget const& target : buildTargets) {
        if (!target.IncludeInAll) {
          continue;
        }
        allDescriptor.ChildTargets.push_back(target.Name);
      }
      directTargets.push_back(std::move(allDescriptor));
    }

    std::string const tryCompileMetadataFile =
      cmStrCat(binaryDir, "/trycompile.rbsz");
    // The SAME `declaredActionPath` the slow-path `writeAction` emits.
    // Both emitters read one variable; a divergence between the two
    // would mean the direct provider and the compiled provider disagreed
    // about what an action's environment is, and they are cached under
    // different keys, so the disagreement would be invisible.
    std::vector<std::string> directActionEnv;
    if (!declaredActionPath.empty()) {
      directActionEnv.push_back(cmStrCat("PATH=", declaredActionPath));
    }
    if (!ReprobuildWriteTryCompileMetadata(
          tryCompileMetadataFile, directUsedTools, pools, directActions,
          directTargets, defaultTargetName, envelopeCrossConfigs,
          crossConfigDescriptors, envelopeDefaultConfigs, directActionEnv,
          relocatableProbe)) {
      // Best-effort: log a non-fatal message and continue. The
      // reprobuild.nim slow-path remains available.
      this->GetCMakeInstance()->IssueMessage(
        MessageType::WARNING,
        cmStrCat("Could not write Reprobuild trycompile metadata "
                 "(falling back to per-project provider compile): ",
                 tryCompileMetadataFile));
    }
  }
}

std::vector<cmGlobalGenerator::GeneratedMakeCommand>
cmGlobalReprobuildGenerator::GenerateBuildCommand(
  std::string const& makeProgram, std::string const& projectName,
  std::string const& projectDir, std::vector<std::string> const& targetNames,
  std::string const& config, int jobs, bool verbose,
  cmBuildOptions buildOptions, std::vector<std::string> const& makeOptions,
  BuildTryCompile isInTryCompile)
{
  (void)jobs;
  (void)verbose;

  bool cleanTarget = buildOptions.Clean;
  for (std::string const& targetName : targetNames) {
    if (targetName == "clean") {
      cleanTarget = true;
      break;
    }
  }
  if (isInTryCompile == BuildTryCompile::Yes) {
    std::string const nativeMake = ReprobuildFindNativeMakeOnPath();
    if (!nativeMake.empty()) {
      return this->cmGlobalUnixMakefileGenerator3::GenerateBuildCommand(
        nativeMake, projectName, projectDir, targetNames, config, jobs,
        verbose, buildOptions, makeOptions, isInTryCompile);
    }
  }
  if (cleanTarget) {
    GeneratedMakeCommand cleanCommand;
    cleanCommand.Add(cmSystemTools::GetCMakeCommand());
    cleanCommand.Add("--reprobuild-launch");
    cleanCommand.Add(projectDir);
    cleanCommand.Add("--action=clean");
    cleanCommand.Add(cmStrCat("--project=", projectName));
    if (!config.empty()) {
      cleanCommand.Add(cmStrCat("--config=", config));
    }
    return { std::move(cleanCommand) };
  }

  std::string const effectiveConfig =
    this->IsMultiConfig() ? config : std::string();
  auto selectedTarget = [&effectiveConfig](std::string const& targetName) {
    std::string normalizedTarget = targetName;
    if (cmHasSuffix(normalizedTarget, "/fast")) {
      normalizedTarget.resize(normalizedTarget.size() - 5);
    }
    if (effectiveConfig.empty()) {
      return normalizedTarget;
    }
    if (normalizedTarget.empty()) {
      return cmStrCat("all:", effectiveConfig);
    }
    if (normalizedTarget == "all" || normalizedTarget == "default") {
      return cmStrCat(normalizedTarget, ":", effectiveConfig);
    }
    std::string::size_type colon = normalizedTarget.find(':');
    if (colon == std::string::npos) {
      return cmStrCat(normalizedTarget, ":", effectiveConfig);
    }
    std::string const suffix = normalizedTarget.substr(colon + 1);
    if (suffix == "all") {
      return cmStrCat(normalizedTarget, ":", effectiveConfig);
    }
    if (suffix == effectiveConfig || suffix.find(':') != std::string::npos) {
      return normalizedTarget;
    }
    return cmStrCat(normalizedTarget, ":", effectiveConfig);
  };

  // A try_compile build is handed an EMPTY make program; the cache's
  // CMAKE_MAKE_PROGRAM is what names the `repro` then, as it does for the
  // Makefile generators (`SelectMakeProgram`). This must be the same `repro`
  // `ReprobuildCliForTryCompile` asked for its capabilities when the
  // envelope was written, or a v6 envelope could reach a `repro` that
  // rejects it.
  std::string const selectedMake = this->SelectMakeProgram(makeProgram);
  std::string repro = ReprobuildCliFromEnv();
  if (repro.empty() && !selectedMake.empty() &&
      !cmIsNOTFOUND(selectedMake) &&
      !ReprobuildLooksLikeMakeProgram(selectedMake)) {
    repro = selectedMake;
  }
  if (repro.empty()) {
    repro = ReprobuildFindCliOnPath();
  }
  if (repro.empty()) {
    repro = "repro";
  }
  std::vector<std::string> targets;
  if (targetNames.empty()) {
    targets.emplace_back(selectedTarget(std::string()));
  } else {
    for (std::string const& targetName : targetNames) {
      if (!targetName.empty() && targetName != "clean") {
        targets.emplace_back(selectedTarget(targetName));
      }
    }
  }

  std::vector<GeneratedMakeCommand> commands;
  for (std::string const& target : targets) {
    GeneratedMakeCommand makeCommand;
    makeCommand.Add(repro);
    makeCommand.Add("build");
    if (!target.empty()) {
      makeCommand.Add(cmStrCat(projectDir, "#", target));
    }
    makeCommand.Add("--tool-provisioning=path");
    makeCommand.Add(
      cmStrCat("--work-root=", projectDir, "/CMakeFiles/reprobuild"));
    if (isInTryCompile == BuildTryCompile::Yes) {
      makeCommand.Add("--progress=none");
      makeCommand.Add("--measure=none");
      makeCommand.Add("--no-write-report");
      makeCommand.Add("--log=quiet");
      // The compiler's own output, which CMake parses for implicit
      // directories and check_* FAIL_REGEX matching; see
      // ReprobuildCliSupportsActionOutput.
      if (ReprobuildCliSupportsActionOutput(repro)) {
        makeCommand.Add("--action-output=all");
        // Served from cache only by a `repro` whose hits replay the
        // probe's output; see ReprobuildCliReplaysCachedActionOutput.
        if (ReprobuildCliReplaysCachedActionOutput(repro)) {
          makeCommand.Add("--restore-cached-outputs");
        }
      }
    } else {
      makeCommand.Add("--log=actions");
    }
    // The native build-tool options: what `cmake --build <dir> -- <opts>`
    // hands the build tool, which every generator passes through and the
    // Ninja generator appends to its `ninja` line
    // (https://cmake.org/cmake/help/latest/manual/cmake.1.html#build-a-project).
    // They go last, in the order given, and unfiltered: `repro build`
    // judges them, and an option it rejects fails the build with its own
    // diagnostic. This is how a caller asks for what `repro build` does
    // only on request, such as `--write-report` (reprobuild-pm
    // spec/CMake-Reprobuild-Generator.md, "Generator Selection And Build
    // Command"). The clean command above is CMake's own launcher, not
    // `repro`, and takes none of them.
    makeCommand.Add(makeOptions.begin(), makeOptions.end());
    commands.emplace_back(std::move(makeCommand));
  }
  return commands;
}
