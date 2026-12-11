# Protects: the PATH the generated provider declares for its actions holds
# the directory of the compiler of every language the project enables, and
# the directories that compiler runs programs from when it is a wrapper
# script, whether or not a target compiles or links that language.
#
# A project that enables a language can run its compiler without compiling
# a source of that language in a target: a custom command that compiles or
# preprocesses with it, or a tool that finds it by name. The engine runs
# every action with exactly the PATH the action declares and never falls
# back to the caller's (see `ReprobuildDeclaredActionPath` in
# Source/cmGlobalReprobuildGenerator.cxx), so when the declaration leaves a
# compiler's directory out, such a command cannot find the compiler and
# fails with exit status 127. The Ninja generator, which inherits the
# caller's PATH, builds the same project. Before the fix the declaration
# took the compilers of only the languages that some target compiled or
# linked. In `project(... C CXX)` with C sources alone, it lacked the C++
# compiler's directory and every directory the C++ wrapper runs programs
# from.
#
# Each project below enables C and CXX. Each language's compiler is a
# wrapper script shaped like the one in wrapped-compiler-declared-path.cmake:
# it runs a utility by bare name, names the utility's directory in a `PATH=`
# assignment, and execs the host's real compiler by absolute path. Each
# wrapper and each utility has a name and a directory that no other
# configured tool has, so nothing else in the declaration can stand in for a
# directory it lacks. Each project has two custom targets, `c-probe` and
# `cxx-probe`, which compile a source by running the C or the C++ compiler
# by name. The projects differ in what else they build:
#
#   custom-only  nothing else, so no target compiles or links anything;
#   c-only       one C executable: CXX is enabled, but only C is compiled
#                and linked;
#   control      one C executable and one C++ library, so both languages
#                are compiled. Both compilers were declared before the fix
#                too, which shows that a failure of the other two projects
#                comes from the declaration and not from how this test
#                reads it.
#
# For each project the test reads the declared PATH from reprobuild.nim and
# checks that it holds both wrappers' directories, followed by their
# utilities' directories. Then it runs each probe target's action as the
# engine runs it: its tool by name, with exactly that PATH and no other
# environment. Every failure is reported before the test fails.
#
# One stand-in: the compilers' identities are forced
# (CMAKE_<LANG>_COMPILER_FORCED). CMake identifies and checks a compiler by
# running it with the caller's PATH, and these wrappers cannot run there:
# the caller's PATH leaves their utilities' directories out, so that the
# declaration cannot have taken them from it. The checks would also build
# through the Reprobuild generator, which needs a repro engine or a native
# make (as in wrapped-compiler-declared-path.cmake). Identification is
# upstream CMake, not under test.
cmake_minimum_required(VERSION 3.29)
foreach(required IN ITEMS TEST_CMAKE TEST_BINARY_ROOT TEST_C_COMPILER
                          TEST_CXX_COMPILER)
  if(NOT DEFINED ${required})
    message(FATAL_ERROR "${required} is required")
  endif()
endforeach()
file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
set(ambient_dir "${TEST_BINARY_ROOT}/ambient-only/bin")
file(MAKE_DIRECTORY "${ambient_dir}")
set(executable OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE
  WORLD_READ WORLD_EXECUTE)

# A wrapper for <lang>, named <name>, around the real compiler <real>, in a
# directory of its own, and the utility it runs, in another. Sets
# <lang>_name, <lang>_wrapper, <lang>_wrapper_dir and <lang>_utils_dir.
function(write_wrapper lang name real)
  string(TOLOWER "${lang}" tag)
  set(wrapper_dir "${TEST_BINARY_ROOT}/wrapped-${tag}/bin")
  set(utils_dir "${TEST_BINARY_ROOT}/${tag}-wrapper-utils/bin")
  set(utility "${tag}-wrapper-basename")
  file(MAKE_DIRECTORY "${wrapper_dir}" "${utils_dir}")
  file(WRITE "${utils_dir}/${utility}"
    "#!/bin/sh\n"
    "p=\"$1\"\n"
    "printf '%s\\n' \"\${p##*/}\"\n")
  file(CHMOD "${utils_dir}/${utility}" PERMISSIONS ${executable})
  file(WRITE "${wrapper_dir}/${name}"
    "#!/bin/sh\n"
    "set -eu\n"
    "# Run before this wrapper sets its own PATH, on the action's.\n"
    "progName=\"$(${utility} \"$0\")\"\n"
    "path_backup=\"$PATH\"\n"
    "PATH=\"${utils_dir}\"\n"
    "PATH=\"$path_backup\"\n"
    "exec '${real}' \"$@\"\n")
  file(CHMOD "${wrapper_dir}/${name}" PERMISSIONS ${executable})
  set(${lang}_name "${name}" PARENT_SCOPE)
  set(${lang}_wrapper "${wrapper_dir}/${name}" PARENT_SCOPE)
  set(${lang}_wrapper_dir "${wrapper_dir}" PARENT_SCOPE)
  set(${lang}_utils_dir "${utils_dir}" PARENT_SCOPE)
endfunction()
write_wrapper(C test-cc "${TEST_C_COMPILER}")
write_wrapper(CXX test-c++ "${TEST_CXX_COMPILER}")

get_filename_component(c_compiler_dir "${TEST_C_COMPILER}" DIRECTORY)
get_filename_component(cxx_compiler_dir "${TEST_CXX_COMPILER}" DIRECTORY)
find_program(test_make NAMES make REQUIRED)

# `env -i` semantics through cmake: every variable unset but PATH.
execute_process(COMMAND "${CMAKE_COMMAND}" -E environment
  OUTPUT_VARIABLE ambient)
string(REGEX MATCHALL "(^|\n)[^=\n]+=" names "${ambient}")
set(unsets)
foreach(name IN LISTS names)
  string(REGEX REPLACE "^\n|=$" "" name "${name}")
  if(NOT name STREQUAL "" AND NOT name STREQUAL "PATH")
    list(APPEND unsets "--unset=${name}")
  endif()
endforeach()

# Report a failed check (its arguments, concatenated) and count it; the test
# fails at the end, after every check has run.
set_property(GLOBAL PROPERTY test_failure_count 0)
function(fail)
  set(text "")
  math(EXPR last "${ARGC} - 1")
  foreach(i RANGE 0 ${last})
    string(APPEND text "${ARGV${i}}")
  endforeach()
  message(SEND_ERROR "${text}")
  get_property(count GLOBAL PROPERTY test_failure_count)
  math(EXPR count "${count} + 1")
  set_property(GLOBAL PROPERTY test_failure_count ${count})
endfunction()

# Configure project <name>, which enables C and CXX and has the two probe
# targets plus <targets>, with the Reprobuild generator. The caller's PATH
# holds a directory nothing names and the real compilers' directories, and
# none of the wrappers' or utilities' directories: the declaration must take
# those from the configured compilers.
function(configure_project name targets)
  set(source "${TEST_BINARY_ROOT}/${name}/src")
  set(binary "${TEST_BINARY_ROOT}/${name}/build")
  file(MAKE_DIRECTORY "${source}")
  file(WRITE "${source}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(ReprobuildEnabledLanguagesPath C CXX)\n"
    "add_custom_target(c-probe ALL COMMAND ${C_name}\n"
    "  -c \"\${CMAKE_CURRENT_SOURCE_DIR}/probe.c\" -o c-probe.o)\n"
    "add_custom_target(cxx-probe ALL COMMAND ${CXX_name}\n"
    "  -c \"\${CMAKE_CURRENT_SOURCE_DIR}/probe.cpp\" -o cxx-probe.o)\n"
    "${targets}")
  file(WRITE "${source}/main.c" "int main(void) { return 0; }\n")
  file(WRITE "${source}/probe.c" "int c_probe(void) { return 0; }\n")
  file(WRITE "${source}/probe.cpp"
    "namespace probe {\nint cxx() { return 0; }\n}\n")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env --unset=REPROBUILD_REPRO
      "PATH=${ambient_dir}:${c_compiler_dir}:${cxx_compiler_dir}"
      "${TEST_CMAKE}" -S "${source}" -B "${binary}" -G Reprobuild
      "-DCMAKE_MAKE_PROGRAM=${test_make}"
      "-DCMAKE_C_COMPILER=${C_wrapper}"
      -DCMAKE_C_COMPILER_FORCED=TRUE -DCMAKE_C_COMPILER_ID=GNU
      "-DCMAKE_CXX_COMPILER=${CXX_wrapper}"
      -DCMAKE_CXX_COMPILER_FORCED=TRUE -DCMAKE_CXX_COMPILER_ID=GNU
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "${name}: configure failed: ${out}\n${err}")
  endif()
endfunction()

# Check the PATH that project <name> declares for its actions, then run its
# probe targets' actions under it.
function(check_project name)
  set(binary "${TEST_BINARY_ROOT}/${name}/build")
  file(READ "${binary}/reprobuild.nim" provider)
  string(REGEX MATCHALL "env = @\\[\\(\"PATH\", \"[^\"]*\"\\)\\]"
    declarations "${provider}")
  list(REMOVE_DUPLICATES declarations)
  list(LENGTH declarations n)
  if(NOT n EQUAL 1)
    message(FATAL_ERROR
      "${name}: expected one PATH declared for every action; saw ${n}: "
      "${declarations}")
  endif()
  string(REGEX REPLACE "^env = @\\[\\(\"PATH\", \"([^\"]*)\"\\)\\]$" "\\1"
    declared_path "${declarations}")
  string(REPLACE ":" ";" declared_dirs "${declared_path}")
  message(STATUS "${name}: declared PATH ${declared_path}")

  # The directory of every enabled language's compiler, and the directory
  # each one runs a program from, after every configured tool's own.
  set(all_found TRUE)
  foreach(lang IN ITEMS C CXX)
    list(FIND declared_dirs "${${lang}_wrapper_dir}" ${lang}_wrapper_at)
    if(${lang}_wrapper_at EQUAL -1)
      set(all_found FALSE)
      fail("${name}: the declared PATH lacks ${${lang}_wrapper_dir}, the "
        "directory of CMAKE_${lang}_COMPILER of the enabled language "
        "${lang}: ${declared_path}")
    endif()
    list(FIND declared_dirs "${${lang}_utils_dir}" ${lang}_utils_at)
    if(${lang}_utils_at EQUAL -1)
      set(all_found FALSE)
      fail("${name}: the declared PATH lacks ${${lang}_utils_dir}, which "
        "the wrapper CMAKE_${lang}_COMPILER runs a program from: "
        "${declared_path}")
    endif()
  endforeach()
  if(all_found AND NOT (C_wrapper_at LESS C_utils_at AND
                        C_wrapper_at LESS CXX_utils_at AND
                        CXX_wrapper_at LESS C_utils_at AND
                        CXX_wrapper_at LESS CXX_utils_at))
    fail("${name}: a directory a wrapper runs a program from comes before "
      "a configured compiler's own directory: ${declared_path}")
  endif()
  if("${ambient_dir}" IN_LIST declared_dirs)
    fail("${name}: the declared PATH took ${ambient_dir} from the caller's "
      "PATH: ${declared_path}")
  endif()

  # Each probe target's action, run as the engine runs it.
  foreach(probe IN ITEMS c-probe cxx-probe)
    if(NOT provider MATCHES
        "buildAction\\(\"custom-${probe}\", publicCliCall\\(\"([^\"]+)\"")
      message(FATAL_ERROR "${name}: no custom-${probe} action in "
        "${binary}/reprobuild.nim")
    endif()
    set(tool "${CMAKE_MATCH_1}")
    file(REMOVE "${binary}/${probe}.o")
    execute_process(
      COMMAND "${CMAKE_COMMAND}" -E env ${unsets} "PATH=${declared_path}"
        "${tool}"
      WORKING_DIRECTORY "${binary}"
      RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT result EQUAL 0 OR NOT EXISTS "${binary}/${probe}.o")
      fail("${name}: the ${probe} action failed (${result}) under the "
        "declared PATH ${declared_path}:\n${out}\n${err}")
    endif()
  endforeach()
endfunction()

configure_project(control
  "add_executable(hello main.c)\nadd_library(probe STATIC probe.cpp)\n")
configure_project(c-only "add_executable(hello main.c)\n")
configure_project(custom-only "")
foreach(name IN ITEMS control c-only custom-only)
  check_project(${name})
endforeach()

get_property(count GLOBAL PROPERTY test_failure_count)
if(count GREATER 0)
  message(FATAL_ERROR "${count} check(s) failed; see the errors above.")
endif()
