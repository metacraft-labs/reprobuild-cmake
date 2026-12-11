/* Distributed under the OSI-approved BSD 3-Clause License.  See accompanying
   file LICENSE.rst or https://cmake.org/licensing for details.  */
#pragma once

#include "cmConfigure.h" // IWYU pragma: keep

#include <functional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include <cm/optional>

#include "cmCustomCommandLines.h"
#include "cmListFileCache.h"

class cmCustomCommand;
class cmGeneratorTarget;
class cmLocalGenerator;

class cmCustomCommandGenerator
{
public:
  // The part of one evaluated argument of a command line that a generator
  // expression naming targets evaluated to: bytes [Begin, End) of the
  // argument, the config the expression was evaluated for, and the targets
  // it named (cmCompiledGeneratorExpression::GetTargets).  When the
  // command config and the output config differ, a command can name one
  // target for each of them, say `$<TARGET_FILE:gen>` (output config) and
  // `$<COMMAND_CONFIG:$<TARGET_FILE:gen>>` (command config), and both may
  // evaluate to the same string.  These ranges tell a generator that
  // rewrites a target's location per config which config each occurrence
  // was evaluated for.
  struct TargetRange
  {
    std::string::size_type Begin;
    std::string::size_type End;
    std::string Config;
    std::vector<cmGeneratorTarget const*> Targets;
  };

private:
  std::string GetInternalDepfileName(std::string const&,
                                     std::string const&) const;

  cmCustomCommand const* CC;
  std::string OutputConfig;
  std::string CommandConfig;
  std::string Target;
  cmLocalGenerator* LG;
  bool OldStyle;
  bool MakeVars;
  cmCustomCommandLines CommandLines;
  // For each command line, the TargetRange list of each of its arguments.
  std::vector<std::vector<std::vector<TargetRange>>> ArgumentTargetRanges;
  std::vector<std::vector<std::string>> EmulatorsWithArguments;
  std::vector<std::string> Outputs;
  std::vector<std::string> Byproducts;
  std::vector<std::string> Depends;
  std::string WorkingDirectory;
  std::set<BT<std::pair<std::string, bool>>> Utilities;
  std::function<std::string(std::string const&, std::string const&)>
    ComputeInternalDepfile;

  void FillEmulatorsWithArguments();
  std::vector<std::string> GetCrossCompilingEmulator(unsigned int c) const;
  char const* GetArgv0Location(unsigned int c) const;

public:
  cmCustomCommandGenerator(
    cmCustomCommand const& cc, std::string config, cmLocalGenerator* lg,
    bool transformDepfile = true, cm::optional<std::string> crossConfig = {},
    std::function<std::string(std::string const&, std::string const&)>
      computeInternalDepfile = {});
  cmCustomCommandGenerator(cmCustomCommandGenerator const&) = delete;
  cmCustomCommandGenerator(cmCustomCommandGenerator&&) = default;
  cmCustomCommandGenerator& operator=(cmCustomCommandGenerator const&) =
    delete;
  cmCustomCommandGenerator& operator=(cmCustomCommandGenerator&&) = default;
  cmCustomCommand const& GetCC() const { return *(this->CC); }
  unsigned int GetNumberOfCommands() const;
  std::string GetCommand(unsigned int c) const;
  void AppendArguments(unsigned int c, std::string& cmd) const;
  // The argv that command `c` runs, unescaped: the cross-compiling
  // emulator and its arguments (if any), then argv[0] resolved as
  // GetCommand/AppendArguments resolve it, then every argument with its
  // generator expressions evaluated for the (command, output) config pair.
  // Joining GetCommand(c) and AppendArguments(c) quotes exactly these
  // strings, so a generator that launches a command directly instead of
  // through a shell can use this and run what the shell would have run.
  // `targetRanges`, when given, receives the TargetRange list of each
  // returned string: none for the emulator and its arguments, one that
  // covers argv[0] when it is the plain name of an executable target
  // resolved to its location for the command config, and for every other
  // argument the ranges recorded while evaluating it.
  std::vector<std::string> GetArgv(
    unsigned int c,
    std::vector<std::vector<TargetRange>>* targetRanges = nullptr) const;
  // One argument of a command line written as AppendArguments writes it.
  std::string EscapeArgument(std::string const& arg) const;
  cm::optional<std::string> GetComment() const;
  std::string GetWorkingDirectory() const;
  std::vector<std::string> const& GetOutputs() const;
  std::vector<std::string> const& GetByproducts() const;
  std::vector<std::string> const& GetDepends() const;
  std::set<BT<std::pair<std::string, bool>>> const& GetUtilities() const;
  bool HasOnlyEmptyCommandLines() const;
  std::string GetDepfile() const;
  std::string GetFullDepfile() const;
  std::string GetInternalDepfile() const;

  std::string const& GetOutputConfig() const { return this->OutputConfig; }
  std::string const& GetCommandConfig() const { return this->CommandConfig; }
};
