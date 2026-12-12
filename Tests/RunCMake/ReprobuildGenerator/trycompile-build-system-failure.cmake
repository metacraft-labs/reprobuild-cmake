# Protects: a try_compile() probe is decided only by the probe's own compile
# or link. When `repro build` cannot build the probe project for a reason of
# the build system's own (here: the Reprobuild installation's direct
# try_compile provider cannot be run), the configure fails with an error
# that names the probe. It must not report the check as negative: CMake
# caches a `HAVE_*` result in CMakeCache.txt, so a false "not found" would
# survive every later configure of the tree.
#
# Setup. The Reprobuild installation the configure uses is a copy of the
# real one (TEST_REPROBUILD_REPRO and the programs beside it), in which
# `repro-cmake-trycompile-provider` is present but not executable, as after
# an interrupted install or a copy that lost its mode bits. `repro build`
# finds it beside the engine, decodes the probe's `trycompile.rbsz`, fails to
# run it and exits non-zero with its own `repro build: error: ...`
# diagnostic; nothing in the probe's source is wrong. The copy is made of
# files, not links, because the engine locates its companions from its own
# resolved path. Nothing is mocked: every program is the real one.
#
# The configure has no make program on PATH, so the generator hands each
# probe to `repro build` (with a make on PATH it builds probes with that
# make instead). PATH holds only the C compiler and the assembler and linker
# it runs, linked into one directory. The compiler's identity is forced
# (CMAKE_C_COMPILER_FORCED), so the only try_compile of the configure is the
# check under test, not the compiler-works check that CMake already treats
# as fatal; identification is upstream CMake, not under test.
#
# Cases, each in a fresh build tree:
#   working   the real installation, `check_include_file(stdio.h
#             HAVE_STDIO_H)`: it succeeds and sets HAVE_STDIO_H (so the probe
#             itself is sound).
#   missing   the real installation, a header that does not exist: the
#             check is negative and the configure succeeds (a genuine
#             compile failure stays a negative result).
#   hostile   the broken installation, the stdio.h check. Setup check: the
#             probe's entry in CMakeConfigureLog.yaml shows `repro build`
#             exiting non-zero with its own build-system diagnostic. The
#             check must not be cached as negative, and the configure must
#             fail with an error that names the probe.
#   again     the hostile tree configured again with the real installation:
#             with no result cached, the check runs again and finds stdio.h.
#             It shows what a cached false negative does to later configures.
# The controls run first, so a red hostile case cannot come from setup.
#
# `repro build` may hand the probe to its build daemon; the daemon's failure
# (`daemon-hosted build failed: ...`) is the same build-system failure.
cmake_minimum_required(VERSION 3.29)
foreach(required IN ITEMS TEST_CMAKE TEST_BINARY_ROOT TEST_C_COMPILER TEST_REPROBUILD_REPRO)
  if(NOT DEFINED ${required} OR "${${required}}" STREQUAL "")
    message(FATAL_ERROR "${required} is required")
  endif()
endforeach()
if(NOT EXISTS "${TEST_REPROBUILD_REPRO}")
  message(FATAL_ERROR "Setup: no repro at ${TEST_REPROBUILD_REPRO}")
endif()
get_filename_component(repro_dir "${TEST_REPROBUILD_REPRO}" DIRECTORY)
get_filename_component(repro_name "${TEST_REPROBUILD_REPRO}" NAME)
set(provider_name "repro-cmake-trycompile-provider")
if(NOT EXISTS "${repro_dir}/${provider_name}")
  message(FATAL_ERROR "Setup: the installation at ${repro_dir} has no ${provider_name}")
endif()

file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")

# PATH for the configure: the compiler, and the assembler and linker it
# runs, and no make.
set(toolchain_dir "${TEST_BINARY_ROOT}/toolchain")
file(MAKE_DIRECTORY "${toolchain_dir}")
get_filename_component(cc_name "${TEST_C_COMPILER}" NAME)
file(CREATE_LINK "${TEST_C_COMPILER}" "${toolchain_dir}/${cc_name}" SYMBOLIC)
foreach(tool IN ITEMS as ld)
  find_program(tool_${tool} NAMES ${tool} REQUIRED)
  file(CREATE_LINK "${tool_${tool}}" "${toolchain_dir}/${tool}" SYMBOLIC)
endforeach()
set(test_compiler "${toolchain_dir}/${cc_name}")

# The broken installation: every program of the real one, copied, with the
# direct provider's execute bits cleared.
set(broken_dir "${TEST_BINARY_ROOT}/broken-install/bin")
file(MAKE_DIRECTORY "${broken_dir}")
file(GLOB installed LIST_DIRECTORIES false "${repro_dir}/*")
foreach(program IN LISTS installed)
  get_filename_component(name "${program}" NAME)
  file(COPY_FILE "${program}" "${broken_dir}/${name}")
endforeach()
file(CHMOD "${broken_dir}/${provider_name}"
  PERMISSIONS OWNER_READ OWNER_WRITE GROUP_READ WORLD_READ)
set(broken_repro "${broken_dir}/${repro_name}")

function(write_project dir header var)
  file(MAKE_DIRECTORY "${dir}")
  file(WRITE "${dir}/CMakeLists.txt" "cmake_minimum_required(VERSION 3.29)
project(TryCompileBuildSystemFailure C)
include(CheckIncludeFile)
check_include_file(${header} ${var})
message(STATUS \"probe-result ${var}=[\${${var}}]\")
")
endfunction()

# Configures case `case` (its source and build tree under
# TEST_BINARY_ROOT/<case>, the build tree kept between calls) with `repro`,
# and leaves in <prefix>_result, _stdout, _stderr and _value the configure's
# exit status, its output streams, and the value CMakeCache.txt holds for
# `var` ("[...]", or "<not in the cache>"). <prefix>_probe is the probe's
# entry in the configure log: the build command's output and exit code.
function(configure prefix case repro header var)
  set(src "${TEST_BINARY_ROOT}/${case}/src")
  set(bin "${TEST_BINARY_ROOT}/${case}/build")
  write_project("${src}" "${header}" "${var}")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E env
      --unset=REPRO_FULL_CLI --unset=REPRO_PUBLIC_CLI_PATH
      "REPROBUILD_REPRO=${repro}" "PATH=${toolchain_dir}"
      "${TEST_CMAKE}" -S "${src}" -B "${bin}" -G Reprobuild
      "-DCMAKE_C_COMPILER=${test_compiler}" -DCMAKE_C_COMPILER_FORCED=TRUE
      -DCMAKE_C_COMPILER_ID=GNU -DCMAKE_C_COMPILER_VERSION=13.0
      -DCMAKE_C_STANDARD_COMPUTED_DEFAULT=17
      -DCMAKE_C_EXTENSIONS_COMPUTED_DEFAULT=ON
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  set(value "<not in the cache>")
  if(EXISTS "${bin}/CMakeCache.txt")
    file(STRINGS "${bin}/CMakeCache.txt" line REGEX "^${var}:")
    if(line MATCHES "^${var}:[A-Z]+=(.*)$")
      set(value "[${CMAKE_MATCH_1}]")
    endif()
  endif()
  set(probe "")
  if(EXISTS "${bin}/CMakeFiles/CMakeConfigureLog.yaml")
    file(READ "${bin}/CMakeFiles/CMakeConfigureLog.yaml" log)
    string(FIND "${log}" "variable: \"${var}\"" at REVERSE)
    if(at GREATER -1)
      string(SUBSTRING "${log}" ${at} -1 probe)
      string(FIND "${probe}" "\n..." end)
      if(end GREATER -1)
        string(SUBSTRING "${probe}" 0 ${end} probe)
      endif()
    endif()
  endif()
  set(${prefix}_result "${result}" PARENT_SCOPE)
  set(${prefix}_stdout "${out}" PARENT_SCOPE)
  set(${prefix}_stderr "${err}" PARENT_SCOPE)
  set(${prefix}_value "${value}" PARENT_SCOPE)
  set(${prefix}_probe "${probe}" PARENT_SCOPE)
endfunction()

# Controls, with the real installation.
configure(working working "${TEST_REPROBUILD_REPRO}" stdio.h HAVE_STDIO_H)
if(NOT working_result EQUAL 0 OR NOT working_value STREQUAL "[1]")
  message(FATAL_ERROR "Control: with the working installation, check_include_file(stdio.h) did not succeed (configure ${working_result}, HAVE_STDIO_H ${working_value}).\n${working_stdout}\n${working_stderr}\nProbe:\n${working_probe}")
endif()
configure(missing missing "${TEST_REPROBUILD_REPRO}" reprobuild_no_such_header.h HAVE_NO_SUCH_HEADER)
if(NOT missing_result EQUAL 0 OR NOT missing_value STREQUAL "[]")
  message(FATAL_ERROR "Control: a header that does not exist did not give a negative check without an error (configure ${missing_result}, HAVE_NO_SUCH_HEADER ${missing_value}).\n${missing_stdout}\n${missing_stderr}")
endif()
message(STATUS "Controls: a working repro gives HAVE_STDIO_H=${working_value}; a missing header gives HAVE_NO_SUCH_HEADER=${missing_value} and the configure succeeds.")

# The hostile configure. Setup check: the probe's build failed for the
# build system's own reason, which `repro build` reports as such (the
# configure log holds the build command's output), and not because the
# probe's source did not compile.
configure(hostile hostile "${broken_repro}" stdio.h HAVE_STDIO_H)
if(NOT hostile_probe MATCHES "exitCode: [1-9]" OR
   NOT hostile_probe MATCHES "(repro build: error|daemon-hosted build failed): [^\n]*")
  message(FATAL_ERROR "Setup: the probe build with the broken installation did not fail with a build-system diagnostic of `repro build` (configure ${hostile_result}, HAVE_STDIO_H ${hostile_value}); the test did not provoke a build-system failure.\n${hostile_stdout}\n${hostile_stderr}\nProbe:\n${hostile_probe}")
endif()
set(repro_error "${CMAKE_MATCH_0}")
message(STATUS "Setup: the probe's `repro build` failed with: ${repro_error}")

# What a cached result does next: the same tree configured again with the
# working installation. A check that was not cached runs again and finds
# stdio.h; a cached negative is reused.
configure(again hostile "${TEST_REPROBUILD_REPRO}" stdio.h HAVE_STDIO_H)

if(hostile_value STREQUAL "[]" OR hostile_value MATCHES "^\\[(0|FALSE|OFF|NO|N)?\\]$" OR
   hostile_stdout MATCHES "Looking for stdio\\.h - not found")
  message(FATAL_ERROR "A probe that `repro` could not build for a build-system reason was cached as a negative check: CMakeCache.txt holds HAVE_STDIO_H=${hostile_value} (a working repro gives ${working_value}); configured again with a working repro it still holds HAVE_STDIO_H=${again_value}. The probe build failed with:\n  ${repro_error}\nConfigure exit status ${hostile_result}; stdout:\n${hostile_stdout}\nstderr:\n${hostile_stderr}")
endif()
if(hostile_result EQUAL 0 OR NOT hostile_stderr MATCHES "HAVE_STDIO_H|stdio\\.h")
  message(FATAL_ERROR "The configure did not fail with an error naming the probe (HAVE_STDIO_H / stdio.h): exit status ${hostile_result}; stderr:\n${hostile_stderr}")
endif()
if(NOT again_value STREQUAL "[1]")
  message(FATAL_ERROR "Configured again with a working repro, the check gives HAVE_STDIO_H=${again_value}, not [1].\n${again_stdout}\n${again_stderr}")
endif()
message(STATUS "A build-system failure of the probe failed the configure, named the probe, and cached no result.")
