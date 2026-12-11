# Protects: a compile or link line too long for the command line (over 2048
# characters) is passed in the response file the action declares. The process
# is started with that file, in the spelling its program reads (`@<rsp>`;
# nvcc's `--options-file <rsp>`), and the file quotes each argument by the
# rules that program reads it with. A program that reads no response file
# keeps its full line and declares none: a link whose response-file flag is
# defined empty, or hands the file to the linker (`-Wl,@`), which does not
# accept the driver's options the generator would move into it. (A CUDA link
# is another: its rule defines no response-file flag.)
# The response file is named after the action id, which does not move when a
# target is added to the project.
#
# Before the fix, a compile action wrote and declared `<Var>-<n>.rsp` but
# started the compiler with the full line it had copied before, so the
# declared input was never read; a CUDA or Swift link did the same. A Swift
# compile, and the action that emits a Swift module on its own, wrote no
# response file at all: the rule was never applied to their lines. A Swift
# link's file was quoted by GCC's rules, which swiftc (swift-driver) does
# not read by: it took the `'` of `"-I/in c'l"` as a quote and parted the
# argument, dropped a line starting with `//`, and split at a no-break
# space.
#
# Defect record: reprobuild-pm
# issues/2026-11-20-reprobuild-cmake-long-lines-bypass-their-response-file.md
# and, for nvcc's options file being quoted by GCC's rules whatever its
# arguments held,
# issues/2026-11-23-reprobuild-cmake-quotes-nvcc-response-files-by-gccs-rules.md
# Spec: reprobuild-pm spec/CMake-Reprobuild-Generator.md, "Response Files".
#
# TEST_TOOLCHAIN selects one compiler family per registered test, so that
# each runs where its compiler is installed:
#
#   gnu       gcc, g++ and gfortran: C, CXX and Fortran compiles, a C++
#             link, and two C links that read no response file.
#   clang     clang and clang++ (GNU frontend): C and CXX compiles, a link.
#   clang-cl  clang-cl (MSVC frontend): C compiles, Windows quoting.
#   ispc      ispc compiles, linked by a C compiler.
#   swift     swiftc compiles, which import the probe header and modules in
#             directories named with a no-break space and passed as a
#             `//` argument, a module emitted by an action of its own
#             (Swift_SEPARATE_MODULE_EMISSION), a link, and four
#             compiles that keep their full line, each holding an
#             argument swift-driver's reader cannot be given. TEST_SWIFTC
#             must read its response file itself (swift-driver, not a
#             wrapper that expands the file first); the case checks that
#             before anything else.
#   cuda      nvcc compiles (`--options-file <rsp>`), a compile whose
#             line holds a double quote, which nvcc's options file cannot
#             give it and which keeps its full line, and a CUDA link, which
#             reads no response file.
#
# Each compile and link named above is run for real, from the argv the
# generated provider holds, in the build directory, as the engine would run
# it. Nothing is mocked. Two stand-ins:
# - The compilers' identities are forced (CMAKE_<LANG>_COMPILER_FORCED)
#   because CMake's compiler checks run try_compile through the Reprobuild
#   generator, which needs a repro engine this argv test does not run (as in
#   msvc-frontend-driver.cmake). Identification is upstream CMake, not under
#   test. For CUDA, forcing skips only the try_compile checks: CMake still
#   identifies nvcc by running it, which is how it learns the host link
#   launcher and the toolkit's library directories.
# - Actions run directly rather than through repro, which would add an engine
#   build and nothing this test asserts: the argv and the files are the
#   generator's output, and running them is what the engine does with them.
#
# The include directory each compile names contains a space, an apostrophe
# and a double quote, and the compiles of C and C++ carry a
# definition holding a backslash. A response file quoted by the wrong rules
# loses the header or changes the definition, and the compile fails.
cmake_minimum_required(VERSION 3.29)
foreach(required IN ITEMS TEST_CMAKE TEST_BINARY_ROOT TEST_TOOLCHAIN)
  if(NOT DEFINED ${required})
    message(FATAL_ERROR "${required} is required")
  endif()
endforeach()
file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
set(source "${TEST_BINARY_ROOT}/src")
set(binary "${TEST_BINARY_ROOT}/build")
file(MAKE_DIRECTORY "${source}")

function(require)
  foreach(var IN LISTS ARGN)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for TEST_TOOLCHAIN=${TEST_TOOLCHAIN}")
    endif()
  endforeach()
endfunction()

# Forty include (or library) directories with long names: about 3,500
# characters of line, well over the generator's 2048-character threshold.
set(long_dirs)
foreach(n RANGE 1 40)
  list(APPEND long_dirs "${source}/a_directory_with_a_deliberately_long_name_for_the_response_file_${n}")
endforeach()
file(MAKE_DIRECTORY ${long_dirs})
string(REPLACE ";" "]] [[" long_dirs_cmake "[[${long_dirs}]]")

# The directory with the header every compile includes.
set(probe_dir_name [[in c'l "d" sp]])
set(probe_dir "${source}/${probe_dir_name}")
file(MAKE_DIRECTORY "${probe_dir}")
file(WRITE "${probe_dir}/probe.h" "#define PROBE_VALUE 7\n")
# The definition's value is the C string literal "x\\y": three characters.
set(probe_definition [[PROBE_TEXT="x\\y"]])
set(c_source [[
#include "probe.h"
typedef char probe_text_has_one_backslash[sizeof(PROBE_TEXT) == 4 ? 1 : -1];
int probe_value(void) { return PROBE_VALUE; }
]])

function(json_array_to_list json out_var)
  string(JSON length LENGTH "${json}")
  set(items)
  if(length GREATER 0)
    math(EXPR last "${length} - 1")
    foreach(i RANGE 0 ${last})
      string(JSON item GET "${json}" ${i})
      list(APPEND items "${item}")
    endforeach()
  endif()
  set(${out_var} "${items}" PARENT_SCOPE)
endfunction()

# Configures the project in `source` with the given cache entries and reads
# every action of the generated provider: its argv (the inline argv, or the
# arguments a tool-profile call passes after its program) and its declared
# inputs. PATH holds only the toolchain's directories (`run_path`, set by
# each toolchain below): a reconfigure primes the provider with a `repro`
# found on PATH, which this test does not run.
set(tool_env "${CMAKE_COMMAND}" -E env --unset=REPROBUILD_REPRO)
find_program(test_make NAMES make REQUIRED)
function(configure_and_read)
  string(JOIN ":" path ${run_path})
  execute_process(COMMAND ${tool_env} "PATH=${path}" "${TEST_CMAKE}" -S "${source}" -B "${binary}" -G Reprobuild
    "-DCMAKE_MAKE_PROGRAM=${test_make}" ${ARGN}
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "configure failed: ${out}\n${err}")
  endif()
  file(STRINGS "${binary}/reprobuild.nim" lines ENCODING UTF-8 REGEX "buildAction\\(\"(compile|emit-module|link)-")
  set(ids)
  foreach(line IN LISTS lines)
    if(line MATCHES "buildAction\\(\"([^\"]+)\", inlineExecCall\\(@(\\[.*\\])(, cwd = \"[^\"]*\")?\\), deps = @\\[[^]]*\\], inputs = @(\\[[^]]*\\]), outputs = ")
      set(kind inline)
      set(inputs_json "${CMAKE_MATCH_4}")
    elseif(line MATCHES "buildAction\\(\"([^\"]+)\", publicCliCall\\(.*cliArgSeq\\(\"args\", @(\\[.*\\]), cpkPositional, 0\\)\\]\\), deps = @\\[[^]]*\\], inputs = @(\\[[^]]*\\]), outputs = ")
      set(kind tool)
      set(inputs_json "${CMAKE_MATCH_3}")
    else()
      message(FATAL_ERROR "Unreadable action: ${line}")
    endif()
    set(id "${CMAKE_MATCH_1}")
    json_array_to_list("${CMAKE_MATCH_2}" argv)
    json_array_to_list("${inputs_json}" inputs)
    set_property(GLOBAL PROPERTY kind_${id} "${kind}")
    set_property(GLOBAL PROPERTY argv_${id} "${argv}")
    set_property(GLOBAL PROPERTY inputs_${id} "${inputs}")
    list(APPEND ids "${id}")
  endforeach()
  set_property(GLOBAL PROPERTY action_ids "${ids}")
endfunction()

# The ids of the configured actions whose id matches `regex`; fails unless
# there are `count` of them.
function(actions_matching regex count out_var)
  get_property(ids GLOBAL PROPERTY action_ids)
  list(FILTER ids INCLUDE REGEX "${regex}")
  list(LENGTH ids n)
  if(NOT n EQUAL count)
    message(FATAL_ERROR "Expected ${count} actions matching ${regex}; saw ${n}: ${ids}")
  endif()
  set(${out_var} "${ids}" PARENT_SCOPE)
endfunction()

# Asserts that action `id` starts its program with exactly `before` followed
# by its response file, which is named after the id, exists and is a
# declared input; `program` is the inline argv's first element, or empty for
# a tool-profile call.
function(expect_response_file id program prefix)
  get_property(kind GLOBAL PROPERTY kind_${id})
  get_property(argv GLOBAL PROPERTY argv_${id})
  get_property(inputs GLOBAL PROPERTY inputs_${id})
  set(rsp "CMakeFiles/reprobuild/rsp/${id}.rsp")
  set(expected ${program} ${ARGN} "${prefix}${rsp}")
  if(NOT argv STREQUAL expected)
    message(FATAL_ERROR "${id} is not started with its response file.\n  expected: ${expected}\n  argv:     ${argv}")
  endif()
  if(NOT rsp IN_LIST inputs)
    message(FATAL_ERROR "${id} does not declare its response file ${rsp}: ${inputs}")
  endif()
  if(NOT EXISTS "${binary}/${rsp}")
    message(FATAL_ERROR "${id}'s response file ${rsp} was not written.")
  endif()
endfunction()

# Asserts that action `id` keeps its full line and declares and writes no
# response file.
function(expect_no_response_file id)
  get_property(argv GLOBAL PROPERTY argv_${id})
  get_property(inputs GLOBAL PROPERTY inputs_${id})
  string(JOIN " " line ${argv})
  string(LENGTH "${line}" line_length)
  if(line_length LESS 2048)
    message(FATAL_ERROR "${id}'s line is ${line_length} characters, too short to test: ${argv}")
  endif()
  foreach(item IN LISTS argv inputs)
    if(item MATCHES "\\.rsp$")
      message(FATAL_ERROR "${id} names a response file its program does not read: ${item}\n  argv: ${argv}\n  inputs: ${inputs}")
    endif()
  endforeach()
  file(GLOB rsp_files "${binary}/CMakeFiles/reprobuild/rsp/${id}*")
  if(rsp_files)
    message(FATAL_ERROR "${id} wrote a response file its program does not read: ${rsp_files}")
  endif()
endfunction()

# Runs action `id` in the build directory. A tool-profile call's arguments
# are given to `program`. Each argument is passed as the provider holds it,
# an empty one too, which an unquoted list expansion would drop: the call is
# evaluated with each argument written as a bracket argument.
function(run_action id)
  cmake_parse_arguments(PARSE_ARGV 1 run "" "PROGRAM;CREATES" "PATH")
  get_property(argv GLOBAL PROPERTY argv_${id})
  get_property(kind GLOBAL PROPERTY kind_${id})
  if(kind STREQUAL "tool")
    set(argv "${run_PROGRAM}" "${argv}")
  endif()
  string(JOIN ":" path ${run_PATH})
  set(path_arg "PATH=${path}")
  set(call "execute_process(COMMAND")
  foreach(arg IN LISTS tool_env path_arg argv)
    # The closing bracket must not occur in the argument, nor start in its
    # end (`x]=`).
    set(eq "=")
    string(FIND "${arg}]" "]${eq}]" close_at)
    while(NOT close_at EQUAL -1)
      string(APPEND eq "=")
      string(FIND "${arg}]" "]${eq}]" close_at)
    endwhile()
    # A bracket argument drops a newline that opens it, so it opens with one.
    string(APPEND call " [${eq}[\n${arg}]${eq}]")
  endforeach()
  cmake_language(EVAL CODE "${call}
    WORKING_DIRECTORY \"\${binary}\"
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)")
  if(NOT result EQUAL 0 OR (run_CREATES AND NOT EXISTS "${binary}/${run_CREATES}"))
    set(rsp_text "")
    if(EXISTS "${binary}/CMakeFiles/reprobuild/rsp/${id}.rsp")
      file(READ "${binary}/CMakeFiles/reprobuild/rsp/${id}.rsp" rsp_text)
    endif()
    message(FATAL_ERROR "${id} failed (${result}):\n${argv}\n${out}\n${err}\nresponse file:\n${rsp_text}")
  endif()
endfunction()

# The project's text: `languages`, then the body.
function(write_project languages body)
  file(WRITE "${source}/CMakeLists.txt" "cmake_minimum_required(VERSION 3.29)
project(LongLines ${languages})
${body}
")
endfunction()

set(include_body "
set(long_dirs ${long_dirs_cmake})
set(probe_dir [[${probe_dir}]])
")

if(TEST_TOOLCHAIN STREQUAL "gnu")
  require(TEST_GCC TEST_GXX TEST_GFORTRAN)
  get_filename_component(gcc_dir "${TEST_GCC}" DIRECTORY)
  get_filename_component(gfortran_dir "${TEST_GFORTRAN}" DIRECTORY)
  set(run_path "${gcc_dir}" "${gfortran_dir}")
  file(WRITE "${source}/unit.c" "${c_source}")
  file(WRITE "${source}/unit.cpp" "${c_source}")
  file(WRITE "${source}/main.c" "int main(void) { return 0; }\n")
  file(WRITE "${source}/unit.f90" "subroutine unit\nend subroutine\n")
  write_project("C CXX Fortran" "${include_body}
add_executable(app main.c unit.c unit.cpp)
target_include_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\")
target_compile_definitions(app PRIVATE [[${probe_definition}]])
target_link_directories(app PRIVATE \${long_dirs})
add_library(funit STATIC unit.f90)
target_include_directories(funit PRIVATE \${long_dirs})
add_subdirectory(forwards)
add_subdirectory(reads_none)
")
  # Two C links whose driver reads no response file of the generator's: one
  # whose flag hands the file to the linker (`-Wl,@`, as Windows-GNU.cmake
  # sets for GCC 3), which would get the driver's options (`-static-libgcc`,
  # which ld refuses), and one whose flag is defined empty. Each keeps its
  # full line.
  foreach(dir IN ITEMS forwards reads_none)
    set(flag "")
    if(dir STREQUAL "forwards")
      set(flag "-Wl,@")
    endif()
    file(MAKE_DIRECTORY "${source}/${dir}")
    file(WRITE "${source}/${dir}/CMakeLists.txt" "
set(CMAKE_C_RESPONSE_FILE_LINK_FLAG \"${flag}\")
add_executable(${dir} \${CMAKE_CURRENT_SOURCE_DIR}/../main.c)
target_link_directories(${dir} PRIVATE \${long_dirs})
target_link_options(${dir} PRIVATE -static-libgcc)
")
  endforeach()
  set(forced)
  set(langs C CXX Fortran)
  set(compilers TEST_GCC TEST_GXX TEST_GFORTRAN)
  foreach(lang compiler IN ZIP_LISTS langs compilers)
    list(APPEND forced "-DCMAKE_${lang}_COMPILER=${${compiler}}"
      -DCMAKE_${lang}_COMPILER_FORCED=TRUE -DCMAKE_${lang}_COMPILER_ID=GNU
      -DCMAKE_${lang}_COMPILER_VERSION=15.0)
  endforeach()
  configure_and_read(${forced})

  actions_matching("^compile-app-.*unit\\.(c|cpp)\\.o$" 2 compiles)
  foreach(id IN LISTS compiles)
    if(id MATCHES "cpp")
      set(compiler "${TEST_GXX}")
    else()
      set(compiler "${TEST_GCC}")
    endif()
    expect_response_file("${id}" "${compiler}" "@")
    run_action("${id}" PATH ${run_path})
  endforeach()
  actions_matching("^compile-app-.*main\\.c\\.o$" 1 main_compile)
  run_action("${main_compile}" PATH ${run_path})
  # Fortran compiles through its tool profile, which runs gfortran with the
  # arguments: `@<rsp>`. The compile reads the source its scan step
  # preprocessed, so the scan's wrapper runs first.
  actions_matching("^compile-funit-.*unit\\.f90\\.o$" 1 fortran)
  expect_response_file("${fortran}" "" "@")
  file(STRINGS "${binary}/CMakeFiles/reprobuild/rsp/${fortran}.rsp" fortran_rsp)
  list(GET fortran_rsp -1 fortran_input)
  if(NOT fortran_input MATCHES "unit\\.f90-pp\\.f90$")
    message(FATAL_ERROR "The Fortran response file does not hold the compile's line: ${fortran_rsp}")
  endif()
  file(GLOB fortran_scan "${binary}/CMakeFiles/reprobuild/bin/*scan_funit_*")
  list(LENGTH fortran_scan fortran_scan_count)
  if(NOT fortran_scan_count EQUAL 1)
    message(FATAL_ERROR "Expected one Fortran scan wrapper: ${fortran_scan}")
  endif()
  string(JOIN ":" path ${run_path})
  execute_process(COMMAND ${tool_env} "PATH=${path}" "${fortran_scan}" WORKING_DIRECTORY "${binary}"
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "The Fortran scan failed (${result}):\n${out}\n${err}")
  endif()
  run_action("${fortran}" PROGRAM "${TEST_GFORTRAN}" PATH ${run_path})
  # The C++ unit makes C++ the link language.
  expect_response_file(link-app "${TEST_GXX}" "@")
  run_action(link-app PATH ${run_path} CREATES app)
  foreach(dir IN ITEMS forwards reads_none)
    actions_matching("^compile-${dir}-" 1 dir_compile)
    run_action("${dir_compile}" PATH ${run_path})
    expect_no_response_file("link-${dir}")
    run_action("link-${dir}" PATH ${run_path} CREATES "${dir}/${dir}")
  endforeach()

elseif(TEST_TOOLCHAIN STREQUAL "clang")
  require(TEST_CLANG TEST_CLANGXX)
  get_filename_component(clang_dir "${TEST_CLANG}" DIRECTORY)
  set(run_path "${clang_dir}")
  file(WRITE "${source}/unit.c" "${c_source}")
  file(WRITE "${source}/unit.cpp" "${c_source}")
  file(WRITE "${source}/main.c" "int main(void) { return 0; }\n")
  write_project("C CXX" "${include_body}
add_executable(app main.c unit.c unit.cpp)
target_include_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\")
target_compile_definitions(app PRIVATE [[${probe_definition}]])
target_link_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\")
")
  set(forced)
  set(langs C CXX)
  set(compilers TEST_CLANG TEST_CLANGXX)
  foreach(lang compiler IN ZIP_LISTS langs compilers)
    list(APPEND forced "-DCMAKE_${lang}_COMPILER=${${compiler}}"
      -DCMAKE_${lang}_COMPILER_FORCED=TRUE -DCMAKE_${lang}_COMPILER_ID=Clang
      -DCMAKE_${lang}_COMPILER_VERSION=18.1
      -DCMAKE_${lang}_COMPILER_FRONTEND_VARIANT=GNU)
  endforeach()
  configure_and_read(${forced})
  actions_matching("^compile-app-.*\\.o$" 3 compiles)
  foreach(id IN LISTS compiles)
    if(id MATCHES "cpp")
      set(compiler "${TEST_CLANGXX}")
    else()
      set(compiler "${TEST_CLANG}")
    endif()
    if(NOT id MATCHES "main")
      expect_response_file("${id}" "${compiler}" "@")
    endif()
    run_action("${id}" PATH ${run_path})
  endforeach()
  # The C++ unit makes C++ the link language.
  expect_response_file(link-app "${TEST_CLANGXX}" "@")
  run_action(link-app PATH ${run_path} CREATES app)

elseif(TEST_TOOLCHAIN STREQUAL "clang-cl")
  # clang-cl cross-compiles for Windows without an SDK: the units include
  # only the probe header.
  require(TEST_CLANG_CL)
  set(tool_path "${TEST_BINARY_ROOT}/tools")
  file(MAKE_DIRECTORY "${tool_path}")
  set(run_path "${tool_path}")
  # clang selects its cl mode from the name it is run as.
  set(clang_cl "${tool_path}/clang-cl")
  file(CREATE_LINK "${TEST_CLANG_CL}" "${clang_cl}" SYMBOLIC)
  foreach(tool IN ITEMS lld-link llvm-lib llvm-rc)
    find_program(tool_${tool} NAMES ${tool} REQUIRED)
    file(CREATE_LINK "${tool_${tool}}" "${tool_path}/${tool}" SYMBOLIC)
  endforeach()
  file(WRITE "${source}/unit.c" "${c_source}")
  write_project(C "${include_body}
add_library(st STATIC unit.c)
target_include_directories(st PRIVATE \${long_dirs} \"\${probe_dir}\")
target_compile_definitions(st PRIVATE [[${probe_definition}]])
")
  configure_and_read(
    -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=AMD64
    "-DCMAKE_AR=${tool_path}/llvm-lib"
    "-DCMAKE_LINKER=${tool_path}/lld-link"
    "-DCMAKE_RC_COMPILER=${tool_path}/llvm-rc"
    "-DCMAKE_C_COMPILER=${clang_cl}"
    -DCMAKE_C_COMPILER_FORCED=TRUE -DCMAKE_C_COMPILER_ID=Clang
    -DCMAKE_C_COMPILER_VERSION=18.1
    -DCMAKE_C_SIMULATE_ID=MSVC -DCMAKE_C_SIMULATE_VERSION=19.40
    -DCMAKE_C_COMPILER_FRONTEND_VARIANT=MSVC
    -DCMAKE_C_COMPILER_ARCHITECTURE_ID=x64 -DMSVC_C_ARCHITECTURE_ID=x64
    -DCMAKE_C_STANDARD_LIBRARIES=)
  actions_matching("^compile-st-" 1 compile)
  expect_response_file("${compile}" "${clang_cl}" "@")
  # Quoted by the Windows rules: an argument with a double quote is written
  # with `\"`, and the backslashes of the definition stay as they are. The
  # file is one line: clang-cl marks each line end of a response file, so
  # `-o` and its value on separate lines would part.
  file(READ "${binary}/CMakeFiles/reprobuild/rsp/${compile}.rsp" rsp_text)
  string(FIND "${rsp_text}" [["-DPROBE_TEXT=\"x\\y\""]] quoted_at)
  if(quoted_at EQUAL -1)
    message(FATAL_ERROR "The clang-cl response file does not quote by the Windows rules:\n${rsp_text}")
  endif()
  run_action("${compile}" PATH ${run_path})

elseif(TEST_TOOLCHAIN STREQUAL "ispc")
  require(TEST_ISPC TEST_C_COMPILER)
  get_filename_component(ispc_dir "${TEST_ISPC}" DIRECTORY)
  get_filename_component(c_dir "${TEST_C_COMPILER}" DIRECTORY)
  set(run_path "${ispc_dir}" "${c_dir}")
  file(WRITE "${source}/unit.ispc" "#include \"probe.h\"\nexport uniform int probe_value() { return PROBE_VALUE; }\n")
  file(WRITE "${source}/main.c" "int probe_value(void);\nint main(void) { return probe_value() == 7 ? 0 : 1; }\n")
  write_project("C ISPC" "${include_body}
add_executable(app main.c unit.ispc)
target_include_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\")
")
  configure_and_read(
    "-DCMAKE_C_COMPILER=${TEST_C_COMPILER}" -DCMAKE_C_COMPILER_FORCED=TRUE
    -DCMAKE_C_COMPILER_ID=GNU -DCMAKE_C_COMPILER_VERSION=15.0
    "-DCMAKE_ISPC_COMPILER=${TEST_ISPC}" -DCMAKE_ISPC_COMPILER_FORCED=TRUE
    -DCMAKE_ISPC_COMPILER_ID=Intel -DCMAKE_ISPC_COMPILER_VERSION=1.30)
  actions_matching("^compile-app-.*unit\\.ispc\\.o$" 1 compile)
  expect_response_file("${compile}" "${TEST_ISPC}" "@")
  # ispc's reader toggles a quoted run at each `"` or `'` and has no escape
  # character, so the apostrophe and the double quote are each written
  # inside the other kind of quote.
  file(READ "${binary}/CMakeFiles/reprobuild/rsp/${compile}.rsp" rsp_text)
  string(FIND "${rsp_text}" [['-I]] quoted_at)
  if(quoted_at EQUAL -1)
    message(FATAL_ERROR "The ispc response file does not quote by ispc's rules:\n${rsp_text}")
  endif()
  run_action("${compile}" PATH ${run_path})
  actions_matching("^compile-app-.*main\\.c\\.o$" 1 main_compile)
  run_action("${main_compile}" PATH ${run_path})
  run_action(link-app PATH ${run_path} CREATES app)

elseif(TEST_TOOLCHAIN STREQUAL "swift")
  require(TEST_SWIFTC)
  get_filename_component(swift_dir "${TEST_SWIFTC}" DIRECTORY)
  # A wrapped swiftc (Nix's) runs `basename`.
  find_program(test_basename NAMES basename REQUIRED)
  get_filename_component(coreutils_dir "${test_basename}" DIRECTORY)
  set(run_path "${swift_dir}" "${coreutils_dir}")
  # The files are checked by running swiftc on them, so swiftc must read its
  # response file itself, as swift-driver does. A wrapper that expands the
  # file first would hide the reader under test: Nix's wrapper of swiftc 5.10
  # expands it by GCC's rules. swift-driver takes `'` as a quote, so it reads
  # `"pro'be.swift"` as probe.swift; GCC's rules read pro'be.swift.
  set(reader_dir "${TEST_BINARY_ROOT}/reader")
  file(MAKE_DIRECTORY "${reader_dir}")
  file(WRITE "${reader_dir}/probe.swift" "")
  file(WRITE "${reader_dir}/reader.rsp" "-parse\n\"pro'be.swift\"\n")
  string(JOIN ":" path ${run_path})
  execute_process(COMMAND ${tool_env} "PATH=${path}" "${TEST_SWIFTC}" @reader.rsp
    WORKING_DIRECTORY "${reader_dir}"
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "${TEST_SWIFTC} does not read its response file by swift-driver's rules, so running it cannot check the files this test writes for it. Give TEST_SWIFTC a swiftc that does (one that is swift-driver, not a wrapper that expands the file first):\n${out}\n${err}")
  endif()
  # The units import Clang modules, each found only in its directory: a
  # response file that loses the directory's name fails the compile ("no
  # such module"). swift-driver reads its file by rules of its own: it reads
  # a line that starts with `//` as a comment, takes `'` as a quote, and
  # takes any Unicode whitespace, such as a no-break space (U+00A0), as a
  # separator. `app` names the probe directory, a directory named with a
  # no-break space, and one passed as an argument of its own that starts
  # with `//`.
  string(ASCII 194 160 nbsp)
  string(ASCII 10 lf)
  string(ASCII 13 cr)
  # U+0600, ARABIC NUMBER SIGN: a Prepend character, which a backslash
  # after it joins as one grapheme cluster.
  string(ASCII 216 128 prepend)
  function(write_module dir name)
    file(MAKE_DIRECTORY "${dir}")
    string(TOUPPER "${name}" upper)
    file(WRITE "${dir}/${name}.h" "#define ${upper}_VALUE 7\n")
    file(WRITE "${dir}/module.modulemap"
      "module ${name} {\n  header \"${name}.h\"\n  export *\n}\n")
  endfunction()
  file(WRITE "${probe_dir}/module.modulemap"
    "module Probe {\n  header \"probe.h\"\n  export *\n}\n")
  write_module("${source}/nb${nbsp}sp" Blank)
  write_module("${source}/slash" Slash)
  write_module("${source}/plain" Plain)
  write_module("${source}/nl${lf}x" Newline)
  write_module("${source}/cr${cr}" Carriage)
  write_module("${source}/pre${prepend} x" Prepend)
  file(WRITE "${source}/main.swift" "import Probe
import Blank
import Slash
print(PROBE_VALUE + BLANK_VALUE + SLASH_VALUE)
")
  file(WRITE "${source}/mod.swift"
    "import Probe\npublic func probeValue() -> Int32 { return PROBE_VALUE }\n")
  foreach(module IN ITEMS Plain Newline Carriage Prepend)
    string(TOUPPER "${module}" upper)
    file(WRITE "${source}/${module}.swift"
      "import ${module}\npublic func value() -> Int32 { return ${upper}_VALUE }\n")
  endforeach()
  # `mod` emits its module by an action of its own, whose line is the
  # compile's with `-emit-module`. Each `keeps_*` compile holds one argument
  # no response file gives swift-driver as its command line does, and keeps
  # its full line: an empty argument (`-Xcc ""`: the reader drops it, and
  # `-Xcc` takes the `-I` after it, whose directory then reads as an input),
  # a directory whose name holds a line feed or ends in a carriage return
  # (which ends a line with the line feed after it), and one whose name has
  # a space after U+0600 (whose cluster takes the backslash before the
  # space). The project builds those names itself, so that its text is
  # ASCII.
  write_project(Swift "${include_body}
string(ASCII 194 160 nbsp)
string(ASCII 10 lf)
string(ASCII 13 cr)
string(ASCII 216 128 prepend)
set(blank_dir \"\${CMAKE_SOURCE_DIR}/nb\${nbsp}sp\")
add_executable(app main.swift)
target_include_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\" \"\${blank_dir}\")
target_compile_options(app PRIVATE \"SHELL:-I \\\"/\${CMAKE_SOURCE_DIR}/slash\\\"\")
target_link_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\" \"\${blank_dir}\")
add_library(mod STATIC mod.swift)
set_target_properties(mod PROPERTIES Swift_SEPARATE_MODULE_EMISSION ON)
target_include_directories(mod PRIVATE \${long_dirs} \"\${probe_dir}\")
add_library(keeps_empty STATIC Plain.swift)
target_include_directories(keeps_empty PRIVATE \${long_dirs})
target_compile_options(keeps_empty PRIVATE \"SHELL:-Xcc \\\"\\\" -I \\\"\${CMAKE_SOURCE_DIR}/plain\\\"\")
add_library(keeps_newline STATIC Newline.swift)
target_include_directories(keeps_newline PRIVATE \${long_dirs} \"\${CMAKE_SOURCE_DIR}/nl\${lf}x\")
add_library(keeps_carriage STATIC Carriage.swift)
target_include_directories(keeps_carriage PRIVATE \${long_dirs} \"\${CMAKE_SOURCE_DIR}/cr\${cr}\")
add_library(keeps_prepend STATIC Prepend.swift)
target_include_directories(keeps_prepend PRIVATE \${long_dirs} \"\${CMAKE_SOURCE_DIR}/pre\${prepend} x\")
")
  configure_and_read(
    "-DCMAKE_Swift_COMPILER=${TEST_SWIFTC}" -DCMAKE_Swift_COMPILER_FORCED=TRUE
    -DCMAKE_Swift_COMPILER_ID=Apple -DCMAKE_Swift_COMPILER_VERSION=5.10)
  # Asserts that the response file of action `id` holds each of the texts
  # given after it.
  function(expect_rsp_text id)
    file(READ "${binary}/CMakeFiles/reprobuild/rsp/${id}.rsp" rsp_text)
    foreach(text IN LISTS ARGN)
      string(FIND "${rsp_text}" "${text}" at)
      if(at EQUAL -1)
        message(FATAL_ERROR "${id}'s response file is not written by swift-driver's rules: it does not hold\n  ${text}\n${rsp_text}")
      endif()
    endforeach()
  endfunction()
  # Each argument is on a line of its own, with a backslash before each
  # character the reader would take as whitespace, a quote or an escape,
  # and before the first `/` of a leading `//`.
  set(probe_text [[in\ c\'l\ \"d\"\ sp]])
  set(blank_text "nb\\${nbsp}sp")
  # `/${source}` starts with `//`.
  set(slash_text "\n-I\n\\/${source}/slash\n")
  # The compiles and the module emission run through the Swift tool
  # profile, which starts swiftc with the arguments: `@<rsp>`. Each runs
  # first, as a file swiftc reads wrongly fails it.
  expect_response_file(compile-app-Swift "" "@")
  run_action(compile-app-Swift PROGRAM "${TEST_SWIFTC}" PATH ${run_path})
  expect_rsp_text(compile-app-Swift "${probe_text}" "${blank_text}" "${slash_text}")
  expect_response_file(link-app "${TEST_SWIFTC}" "@")
  run_action(link-app PATH ${run_path} CREATES app)
  # The link line holds the compile's options too, the `//` argument with
  # them.
  expect_rsp_text(link-app "${probe_text}" "${blank_text}" "${slash_text}")
  expect_response_file(emit-module-mod "" "@")
  run_action(emit-module-mod PROGRAM "${TEST_SWIFTC}" PATH ${run_path}
    CREATES mod.swiftmodule)
  expect_rsp_text(emit-module-mod "${probe_text}")
  expect_response_file(compile-mod-Swift "" "@")
  run_action(compile-mod-Swift PROGRAM "${TEST_SWIFTC}" PATH ${run_path})
  expect_rsp_text(compile-mod-Swift "${probe_text}")
  foreach(keeps IN ITEMS empty newline carriage prepend)
    expect_no_response_file(compile-keeps_${keeps}-Swift)
    run_action(compile-keeps_${keeps}-Swift PROGRAM "${TEST_SWIFTC}" PATH ${run_path})
  endforeach()

elseif(TEST_TOOLCHAIN STREQUAL "cuda")
  require(TEST_NVCC)
  get_filename_component(nvcc_dir "${TEST_NVCC}" DIRECTORY)
  set(run_path "${nvcc_dir}")
  # nvcc hands its arguments to its sub-tools through a shell, so an
  # apostrophe, a double quote or a backslash does not survive even its
  # plain command line (nvcc 12.9: `-I<dir with '>` and `-DX="a'b"` fail,
  # `-I<dir with ">` is "Stray '"' character"). The probe directory's name
  # holds a space, which does survive it: the compile fails unless the
  # response file quotes it.
  set(probe_dir "${source}/in sp")
  file(MAKE_DIRECTORY "${probe_dir}")
  file(WRITE "${probe_dir}/probe.h" "#define PROBE_VALUE 7\n")
  file(WRITE "${source}/unit.cu" "#include \"probe.h\"\nint probe_value(void) { return PROBE_VALUE; }\n")
  file(WRITE "${source}/main.cu" "int probe_value(void);\nint main(void) { return probe_value() == 7 ? 0 : 1; }\n")
  # The definition's value is the C string literal "x y": three characters.
  # On nvcc's command line `-DPROBE_TEXT="x y"` defines it so. nvcc reads a
  # double quote in its options file a second time, by rules that depend on
  # the option, and no spelling there gives `-D` and `-o` what the command
  # line does (GCC's rules give PROBE_TEXT the bare tokens x y, and the
  # compile fails), so this compile keeps its full line.
  file(WRITE "${source}/text.cu" "typedef char probe_text_is_x_space_y[sizeof(PROBE_TEXT) == 4 ? 1 : -1];\nint main(void) { return 0; }\n")
  write_project(CUDA "
set(long_dirs ${long_dirs_cmake})
set(probe_dir [[${probe_dir}]])
add_executable(app main.cu unit.cu)
target_include_directories(app PRIVATE \${long_dirs} \"\${probe_dir}\")
target_link_directories(app PRIVATE \${long_dirs})
add_library(text OBJECT text.cu)
target_include_directories(text PRIVATE \${long_dirs})
target_compile_definitions(text PRIVATE [[PROBE_TEXT=\"x y\"]])
")
  configure_and_read(
    "-DCMAKE_CUDA_COMPILER=${TEST_NVCC}" -DCMAKE_CUDA_COMPILER_FORCED=TRUE
    -DCMAKE_CUDA_ARCHITECTURES=75)
  # nvcc reads `--options-file <rsp>` (NVIDIA.cmake). Its reader splits and
  # unescapes as GCC's does for an argument without a double quote, so the
  # file is quoted by GCC's rules.
  actions_matching("^compile-app-.*unit\\.cu\\.o$" 1 compile)
  expect_response_file("${compile}" "${TEST_NVCC}" "" "--options-file")
  run_action("${compile}" PATH ${run_path})
  actions_matching("^compile-app-.*main\\.cu\\.o$" 1 main_compile)
  run_action("${main_compile}" PATH ${run_path})
  actions_matching("^compile-text-.*text\\.cu\\.o$" 1 text_compile)
  # Run first: a response file quoted by GCC's rules fails the compile
  # itself, which is the defect this protects against.
  run_action("${text_compile}" PATH ${run_path})
  expect_no_response_file("${text_compile}")
  # The CUDA link runs the host link launcher, and CMake's CUDA rules define
  # no response-file flag for it: it keeps its full line.
  expect_no_response_file(link-app)
  run_action(link-app PATH ${run_path} CREATES app)
  execute_process(COMMAND "${binary}/app" RESULT_VARIABLE app_result)
  if(NOT app_result EQUAL 0)
    message(FATAL_ERROR "The CUDA image did not return the probe header's value: ${app_result}")
  endif()

else()
  message(FATAL_ERROR "Unknown TEST_TOOLCHAIN '${TEST_TOOLCHAIN}'")
endif()

# The response files are named after the actions, so the same project gives
# the same paths however many targets come before it. Configure again with a
# copy of the target, long lines included, defined ahead of it, and compare.
get_property(ids_before GLOBAL PROPERTY action_ids)
set(rsp_before)
foreach(id IN LISTS ids_before)
  get_property(inputs GLOBAL PROPERTY inputs_${id})
  list(FILTER inputs INCLUDE REGEX "\\.rsp$")
  list(APPEND rsp_before ${inputs})
endforeach()
if(NOT rsp_before)
  message(FATAL_ERROR "No action declared a response file.")
endif()
file(STRINGS "${source}/CMakeLists.txt" project_lines)
set(copy)
set(original)
foreach(line IN LISTS project_lines)
  if(line MATCHES "^(add_executable|add_library|target_[a-z_]+|set_target_properties)\\((app|st|funit) ")
    string(REGEX REPLACE "^([a-z_]+)\\((app|st|funit) " "\\1(added_\\2 " copied "${line}")
    string(APPEND copy "${copied}\n")
    string(APPEND original "${line}\n")
  elseif(NOT original)
    string(APPEND copy "${line}\n")
  else()
    string(APPEND original "${line}\n")
  endif()
endforeach()
file(WRITE "${source}/CMakeLists.txt" "${copy}${original}")
# Reuses the cache: the forced identities are kept.
configure_and_read()
set(rsp_after)
foreach(id IN LISTS ids_before)
  get_property(inputs GLOBAL PROPERTY inputs_${id})
  list(FILTER inputs INCLUDE REGEX "\\.rsp$")
  list(APPEND rsp_after ${inputs})
endforeach()
if(NOT rsp_before STREQUAL rsp_after)
  message(FATAL_ERROR "Adding a target moved the response files:\n  before: ${rsp_before}\n  after:  ${rsp_after}")
endif()
message(STATUS "${TEST_TOOLCHAIN}: every long line was passed in the response file its program reads.")
