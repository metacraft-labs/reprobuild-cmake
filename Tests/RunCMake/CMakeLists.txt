# Distributed under the OSI-approved BSD 3-Clause License.  See accompanying
# file LICENSE.rst or https://cmake.org/licensing for details.

# See adjacent README.rst for documentation of this test infrastructure.

# Note that the _isMultiConfig variable is set in the parent directory's
# CMakeLists.txt (slightly complex logic to support CMake versions before 3.9)

macro(add_RunCMake_test test)
  set(TEST_ARGS ${ARGN})
  if ("${ARGV1}" STREQUAL "TEST_DIR")
    if ("${ARGV2}" STREQUAL "")
      message(FATAL_ERROR "Invalid args")
    endif()
    set(Test_Dir ${ARGV2})
    list(REMOVE_AT TEST_ARGS 0)
    list(REMOVE_AT TEST_ARGS 0)
  else()
    set(Test_Dir ${test})
  endif()
  if(CMAKE_C_COMPILER_ID STREQUAL "LCC")
    list(APPEND TEST_ARGS -DRunCMake_TEST_LCC=1)
  endif()
  if(DEFINED CMake_TEST_E2K_BROKEN_LIBC)
    list(APPEND TEST_ARGS -DRunCMake_TEST_E2K_BROKEN_LIBC=${CMake_TEST_E2K_BROKEN_LIBC})
  endif()
  add_test(NAME RunCMake.${test} COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_MODULE_PATH=${CMAKE_CURRENT_SOURCE_DIR}
    -DRunCMake_GENERATOR_IS_MULTI_CONFIG=${_isMultiConfig}
    -DRunCMake_GENERATOR=${CMAKE_GENERATOR}
    -DRunCMake_GENERATOR_INSTANCE=${CMAKE_GENERATOR_INSTANCE}
    -DRunCMake_GENERATOR_PLATFORM=${CMAKE_GENERATOR_PLATFORM}
    -DRunCMake_GENERATOR_TOOLSET=${CMAKE_GENERATOR_TOOLSET}
    -DRunCMake_MAKE_PROGRAM=${CMake_TEST_EXPLICIT_MAKE_PROGRAM}
    -DRunCMake_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}/${Test_Dir}
    -DRunCMake_BINARY_DIR=${CMAKE_CURRENT_BINARY_DIR}/${test}
    ${${test}_ARGS}
    ${TEST_ARGS}
    -P "${CMAKE_CURRENT_SOURCE_DIR}/${Test_Dir}/RunCMakeTest.cmake"
    )
endmacro()

function(add_RunCMake_test_group test types)
  # create directory for common content
  set(TEST_CONFIG_DIR "${CMAKE_CURRENT_BINARY_DIR}/${test}/conf")
  file(REMOVE_RECURSE "${TEST_CONFIG_DIR}")
  file(MAKE_DIRECTORY "${TEST_CONFIG_DIR}")

  set(TEST_ARGS "")
  if(CMAKE_C_COMPILER_ID STREQUAL "LCC")
    list(APPEND TEST_ARGS -DRunCMake_TEST_LCC=1)
  endif()

  foreach(type IN LISTS types)
    # generate prerequirements config file in cmake as ctest doesn't have as
    # much system information so it is easier to set programs and environment
    # values here
    unset(${test}_${type}_FOUND_PREREQUIREMENTS)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/${test}/${type}/Prerequirements.cmake")
      include("${CMAKE_CURRENT_SOURCE_DIR}/${test}/${type}/Prerequirements.cmake")
    else()
      string(REGEX MATCH "^[^.]*" main_type "${type}")
      include("${CMAKE_CURRENT_SOURCE_DIR}/${test}/${main_type}/Prerequirements.cmake")
    endif()
    get_test_prerequirements("${test}_${type}_FOUND_PREREQUIREMENTS"
        "${TEST_CONFIG_DIR}/${type}_config.cmake")

    # only add the test if prerequirements are met
    if(${test}_${type}_FOUND_PREREQUIREMENTS)
      add_test(NAME RunCMake.${test}_${type} COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_TYPE=${type}
        -DCMAKE_MODULE_PATH=${CMAKE_CURRENT_SOURCE_DIR}
        -DRunCMake_GENERATOR_IS_MULTI_CONFIG=${_isMultiConfig}
        -DRunCMake_GENERATOR=${CMAKE_GENERATOR}
        -DRunCMake_GENERATOR_INSTANCE=${CMAKE_GENERATOR_INSTANCE}
        -DRunCMake_GENERATOR_PLATFORM=${CMAKE_GENERATOR_PLATFORM}
        -DRunCMake_GENERATOR_TOOLSET=${CMAKE_GENERATOR_TOOLSET}
        -DRunCMake_MAKE_PROGRAM=${CMake_TEST_EXPLICIT_MAKE_PROGRAM}
        -DRunCMake_SOURCE_DIR=${CMAKE_CURRENT_SOURCE_DIR}/${test}
        -DRunCMake_BINARY_DIR=${CMAKE_CURRENT_BINARY_DIR}/${type}/${test}
        ${TEST_ARGS}
        -Dconfig_file=${TEST_CONFIG_DIR}/${type}_config.cmake
        -P "${CMAKE_CURRENT_SOURCE_DIR}/${test}/RunCMakeTest.cmake"
        )
    endif()
  endforeach()
endfunction()

# Some tests use python for extra checks.
find_package(Python QUIET)

# Test MSVC for older host CMake versions, and test
# WIN32/CMAKE_C_COMPILER_ID to fix check on Intel for Windows.
if(MSVC OR (WIN32 AND CMAKE_C_COMPILER_ID MATCHES "MSVC|Intel")
   OR (WIN32 AND CMAKE_C_COMPILER_ID MATCHES "Clang" AND CMAKE_C_SIMULATE_ID MATCHES "MSVC"))
  set(LINKER_SUPPORTS_PDB 1)
else()
  set(LINKER_SUPPORTS_PDB 0)
endif()

add_RunCMake_test(CMP0019)
add_RunCMake_test(CMP0022)
add_RunCMake_test(CMP0026)
add_RunCMake_test(CMP0027)
add_RunCMake_test(CMP0037)
add_RunCMake_test(CMP0038)
add_RunCMake_test(CMP0039)
add_RunCMake_test(CMP0040)
add_RunCMake_test(CMP0041)
if(CMAKE_SYSTEM_NAME MATCHES Darwin AND CMAKE_SHARED_LIBRARY_RUNTIME_C_FLAG)
  add_RunCMake_test(CMP0042)
endif()
add_RunCMake_test(CMP0045)
add_RunCMake_test(CMP0046)
add_RunCMake_test(CMP0049)
add_RunCMake_test(CMP0051)
add_RunCMake_test(CMP0053)
add_RunCMake_test(CMP0054)
add_RunCMake_test(CMP0055)
add_RunCMake_test(CMP0057)
add_RunCMake_test(CMP0059)
add_RunCMake_test(CMP0060)
add_RunCMake_test(CMP0064)
if(CMAKE_SYSTEM_NAME MATCHES Darwin AND CMAKE_SHARED_LIBRARY_RUNTIME_C_FLAG)
  add_RunCMake_test(CMP0068)
endif()
add_RunCMake_test(CMP0069)
add_RunCMake_test(CMP0081)
add_RunCMake_test(CMP0102)
if(CMake_TEST_CUDA)
  add_RunCMake_test(CMP0104)
  set_property(TEST RunCMake.CMP0104 APPEND
    PROPERTY LABELS "CUDA")
endif()
add_RunCMake_test(CMP0106)
add_RunCMake_test(CMP0111)
add_RunCMake_test(CMP0115)
if(CMAKE_GENERATOR MATCHES "Ninja")
  add_RunCMake_test(CMP0116)
endif()
add_RunCMake_test(CMP0118)
add_RunCMake_test(CMP0119 -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                          -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION})
add_RunCMake_test(CMP0121)
if (CMAKE_SYSTEM_NAME MATCHES "(Linux|Darwin)")
  add_RunCMake_test(CMP0125 -DCMAKE_SHARED_LIBRARY_PREFIX=${CMAKE_SHARED_LIBRARY_PREFIX}
                            -DCMAKE_SHARED_LIBRARY_SUFFIX=${CMAKE_SHARED_LIBRARY_SUFFIX})
endif()
add_RunCMake_test(CMP0126)

if("${CMAKE_C_COMPILER_ID}" STREQUAL "LCC" OR
   "${CMAKE_CXX_COMPILER_ID}" STREQUAL "LCC" OR
   "${CMAKE_Fortran_COMPILER_ID}" STREQUAL "LCC")
  if(CMAKE_Fortran_COMPILER)
    list(APPEND CMP0129_ARGS -DCMake_TEST_Fortran=1)
  endif()
  add_RunCMake_test("CMP0129")
  set_property(TEST RunCMake.CMP0129 APPEND PROPERTY LABELS "Fortran")
endif()

add_RunCMake_test(CMP0132)
add_RunCMake_test(CMP0135)
add_RunCMake_test(CMP0139)

if(GIT_EXECUTABLE)
  add_RunCMake_test(CMP0150)
endif()

if(NOT WIN32 OR CYGWIN)
  add_RunCMake_test(CMP0152)
endif()

add_RunCMake_test(CMP0153)
add_RunCMake_test(CMP0156 -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                          -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION})
add_RunCMake_test(CMP0160)
add_RunCMake_test(CMP0163)
add_RunCMake_test(CMP0165)
add_RunCMake_test(CMP0169)
add_RunCMake_test(CMP0170)
add_RunCMake_test(CMP0171)
add_RunCMake_test(CMP0173)
add_RunCMake_test(CMP0187)
if(WIN32)
  add_RunCMake_test(CMP0212)
endif()
add_RunCMake_test(CMP0217)

if(CMAKE_C_COMPILER_ID STREQUAL "MSVC")
  add_RunCMake_test(CMP0194 -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION})
endif()

add_RunCMake_test(CMP0218)

# The test for Policy 65 requires the use of the
# CMAKE_SHARED_LIBRARY_LINK_CXX_FLAGS variable, which both the VS and Xcode
# generators ignore.  The policy will have no effect on those generators.
if(NOT CMAKE_GENERATOR MATCHES "Visual Studio|Xcode")
  add_RunCMake_test(CMP0065 -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME})
endif()
add_executable(detect_jobserver detect_jobserver.c)
if(CMAKE_GENERATOR MATCHES "Make")
  add_RunCMake_test(Make -DMAKE_IS_GNU=${MAKE_IS_GNU} -DDETECT_JOBSERVER=$<TARGET_FILE:detect_jobserver>)
endif()
unset(ninja_test_with_qt_version)
unset(ninja_qt_args)
if(CMake_TEST_Qt6)
  find_package(Qt6Widgets QUIET NO_MODULE)
  if(Qt6Widgets_FOUND)
    set(ninja_test_with_qt_version 6)
    # Work around Qt6 not finding sibling dependencies without CMAKE_PREFIX_PATH
    cmake_path(GET Qt6_DIR  PARENT_PATH base_dir)  # <base>/lib/cmake
    cmake_path(GET base_dir PARENT_PATH base_dir)  # <base>/lib
    cmake_path(GET base_dir PARENT_PATH base_dir)  # <base>
    set(ninja_qt_args -DCMAKE_PREFIX_PATH=${base_dir})
  endif()
elseif(CMake_TEST_Qt5)
  find_package(Qt5Widgets QUIET NO_MODULE)
  if(Qt5Widgets_FOUND)
    set(ninja_test_with_qt_version 5)
  endif()
endif()
if(CMAKE_GENERATOR MATCHES "FASTBuild")
  add_RunCMake_test(FASTBuild)
endif()

set(_ReprobuildGeneratorTestDir "${CMAKE_CURRENT_SOURCE_DIR}/ReprobuildGenerator")
set(_ReprobuildGeneratorTestBin "${CMAKE_CURRENT_BINARY_DIR}/ReprobuildGenerator")
get_filename_component(_ReprobuildGeneratorWorkspace "${CMAKE_SOURCE_DIR}/.." ABSOLUTE)
set(_ReprobuildSourceRoot "${_ReprobuildGeneratorWorkspace}/reprobuild")
set(_RunQuotaSourceRoot "${_ReprobuildGeneratorWorkspace}/runquota")
set(_ReprobuildBin "${_ReprobuildSourceRoot}/build/bin/repro")
set(_RunQuotaDaemonBin "${_RunQuotaSourceRoot}/build/bin/runquotad")
add_test(NAME e2e_cmake_reprobuild_generator_configure_smoke
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=configure
    -DTEST_SOURCE_ROOT=${_ReprobuildGeneratorTestDir}
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/configure
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    # `run_configure` primes the provider by invoking the CLI, and falls
    # back to whatever `repro` is first on `$PATH` when this is unset --
    # on a developer machine, an INSTALLED release whose `trycompile.rbsz`
    # reader predates the envelope version this generator writes. The
    # envelope's version gate then refuses it and the failure surfaces as
    # a generator failure. Every other Reprobuild e2e test below already
    # pins the CLI; this one did not, which made the whole `configure`
    # mode -- and so every provider-text assertion in
    # `check_provider_metadata` -- unrunnable here.
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# A build gives every action the same id whether it reads reprobuild.nim or
# the trycompile.rbsz envelope.
add_test(NAME e2e_cmake_reprobuild_graph_descriptions_agree
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/graph-descriptions-agree
    -P ${_ReprobuildGeneratorTestDir}/graph-descriptions-agree.cmake)
add_test(NAME e2e_cmake_reprobuild_msvc_import_library_metadata
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=msvc_import_library_metadata
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/msvc-import-library-metadata
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}${CMAKE_EXECUTABLE_SUFFIX}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# The real MSVC import-library links need a clang that can target the MSVC
# ABI: link.exe itself on Windows, and lld-link + llvm-dlltool elsewhere
# (whose monitored link edges, unlike Windows', are published to the cache).
find_program(_ReprobuildMsvcClang NAMES clang)
if(_ReprobuildMsvcClang AND CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
  find_program(_ReprobuildTargetLld NAMES ld.lld)
  if(_ReprobuildTargetLld)
    add_test(NAME e2e_cmake_reprobuild_compiler_target
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_CLANG=${_ReprobuildMsvcClang}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/compiler-target
        -P ${_ReprobuildGeneratorTestDir}/compiler-target.cmake)
  endif()
  # clang in its cl mode (clang-cl), linking Windows images with lld-link.
  find_program(_ReprobuildDriverLldLink NAMES lld-link)
  find_program(_ReprobuildDriverDlltool NAMES llvm-dlltool)
  find_program(_ReprobuildDriverLlvmLib NAMES llvm-lib)
  find_program(_ReprobuildDriverLlvmNm NAMES llvm-nm)
  find_program(_ReprobuildDriverLlvmRc NAMES llvm-rc)
  find_program(_ReprobuildDriverMake NAMES make)
  if(_ReprobuildDriverLldLink AND _ReprobuildDriverDlltool AND
     _ReprobuildDriverLlvmLib AND _ReprobuildDriverLlvmNm AND
     _ReprobuildDriverLlvmRc AND _ReprobuildDriverMake)
    add_test(NAME e2e_cmake_reprobuild_msvc_frontend_driver
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_CLANG_CL=${_ReprobuildMsvcClang}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/msvc-frontend-driver
        -P ${_ReprobuildGeneratorTestDir}/msvc-frontend-driver.cmake)
    add_test(NAME e2e_cmake_reprobuild_long_lines_response_file_clang_cl
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=clang-cl
        -DTEST_CLANG_CL=${_ReprobuildMsvcClang}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/long-lines-response-file-clang-cl
        -P ${_ReprobuildGeneratorTestDir}/long-lines-response-file.cmake)
  endif()
endif()
# A compile or link line too long for the command line is passed in the
# response file its program reads: one test per compiler family, each
# registered where that compiler is installed.
if(CMAKE_HOST_UNIX)
  find_program(_ReprobuildLongGcc NAMES gcc)
  find_program(_ReprobuildLongGxx NAMES g++)
  find_program(_ReprobuildLongGfortran NAMES gfortran)
  if(_ReprobuildLongGcc AND _ReprobuildLongGxx AND _ReprobuildLongGfortran)
    add_test(NAME e2e_cmake_reprobuild_long_lines_response_file_gnu
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=gnu
        -DTEST_GCC=${_ReprobuildLongGcc}
        -DTEST_GXX=${_ReprobuildLongGxx}
        -DTEST_GFORTRAN=${_ReprobuildLongGfortran}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/long-lines-response-file-gnu
        -P ${_ReprobuildGeneratorTestDir}/long-lines-response-file.cmake)
  endif()
  # A Fortran compile reads its scan's preprocessed source as Fortran.
  if(_ReprobuildLongGfortran)
    add_test(NAME e2e_cmake_reprobuild_fortran_preprocessed_compile
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_GFORTRAN=${_ReprobuildLongGfortran}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/fortran-preprocessed-compile
        -P ${_ReprobuildGeneratorTestDir}/fortran-preprocessed-compile.cmake)
  endif()
  find_program(_ReprobuildLongClang NAMES clang)
  find_program(_ReprobuildLongClangxx NAMES clang++)
  if(_ReprobuildLongClang AND _ReprobuildLongClangxx)
    add_test(NAME e2e_cmake_reprobuild_long_lines_response_file_clang
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=clang
        -DTEST_CLANG=${_ReprobuildLongClang}
        -DTEST_CLANGXX=${_ReprobuildLongClangxx}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/long-lines-response-file-clang
        -P ${_ReprobuildGeneratorTestDir}/long-lines-response-file.cmake)
  endif()
  find_program(_ReprobuildLongIspc NAMES ispc)
  if(_ReprobuildLongIspc AND _ReprobuildLongGcc)
    add_test(NAME e2e_cmake_reprobuild_long_lines_response_file_ispc
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=ispc
        -DTEST_ISPC=${_ReprobuildLongIspc}
        -DTEST_C_COMPILER=${_ReprobuildLongGcc}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/long-lines-response-file-ispc
        -P ${_ReprobuildGeneratorTestDir}/long-lines-response-file.cmake)
    # An ISPC target configures with CMake's own ISPC module settings and
    # reads ispc's depfile.
    add_test(NAME e2e_cmake_reprobuild_ispc_module_defaults
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_ISPC=${_ReprobuildLongIspc}
        -DTEST_C_COMPILER=${_ReprobuildLongGcc}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/ispc-module-defaults
        -P ${_ReprobuildGeneratorTestDir}/ispc-module-defaults.cmake)
  endif()
  # nvcc: CMAKE_CUDA_COMPILER when this build enabled CUDA, else PATH.
  if(CMAKE_CUDA_COMPILER AND CMAKE_CUDA_COMPILER_ID STREQUAL "NVIDIA")
    set(_ReprobuildNvcc "${CMAKE_CUDA_COMPILER}")
  else()
    find_program(_ReprobuildNvcc NAMES nvcc)
  endif()
  if(_ReprobuildNvcc)
    add_test(NAME e2e_cmake_reprobuild_long_lines_response_file_cuda
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=cuda
        -DTEST_NVCC=${_ReprobuildNvcc}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/long-lines-response-file-cuda
        -P ${_ReprobuildGeneratorTestDir}/long-lines-response-file.cmake)
  endif()
  find_program(_ReprobuildLongSwiftc NAMES swiftc)
  if(_ReprobuildLongSwiftc)
    add_test(NAME e2e_cmake_reprobuild_long_lines_response_file_swift
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=swift
        -DTEST_SWIFTC=${_ReprobuildLongSwiftc}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/long-lines-response-file-swift
        -P ${_ReprobuildGeneratorTestDir}/long-lines-response-file.cmake)
  endif()
endif()
# A Fortran or C++ module scan runs each of the compile's arguments as one
# argument, whatever characters it holds: one test per scanner, each
# registered where its tools are installed.
if(CMAKE_HOST_UNIX)
  find_program(_ReprobuildScanGfortran NAMES gfortran)
  if(_ReprobuildScanGfortran)
    add_test(NAME e2e_cmake_reprobuild_scan_wrapper_quoting_fortran
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=fortran
        -DTEST_GFORTRAN=${_ReprobuildScanGfortran}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/scan-wrapper-quoting-fortran
        -P ${_ReprobuildGeneratorTestDir}/scan-wrapper-quoting.cmake)
    # A dyndep step runs the fragment converter installed beside the
    # configured `repro`, and fails closed without one.
    add_test(NAME e2e_cmake_reprobuild_dyndep_fragment_converter
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_GFORTRAN=${_ReprobuildScanGfortran}
        -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/dyndep-fragment-converter
        -P ${_ReprobuildGeneratorTestDir}/dyndep-fragment-converter.cmake)
  endif()
  find_program(_ReprobuildScanClangxx NAMES clang++)
  find_program(_ReprobuildScanDeps NAMES clang-scan-deps)
  if(_ReprobuildScanClangxx AND _ReprobuildScanDeps)
    add_test(NAME e2e_cmake_reprobuild_scan_wrapper_quoting_cxx_modules
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=cxx-modules
        -DTEST_CLANGXX=${_ReprobuildScanClangxx}
        -DTEST_CLANG_SCAN_DEPS=${_ReprobuildScanDeps}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/scan-wrapper-quoting-cxx-modules
        -P ${_ReprobuildGeneratorTestDir}/scan-wrapper-quoting.cmake)
  endif()
endif()
# Each compile_commands.json `command` is its compile's argv as one
# shell-escaped string, whatever characters an argument holds: one test per
# toolchain, each registered where its compilers are installed.
if(CMAKE_HOST_UNIX)
  find_program(_ReprobuildDbGcc NAMES gcc)
  find_program(_ReprobuildDbGxx NAMES g++)
  find_program(_ReprobuildDbGfortran NAMES gfortran)
  if(_ReprobuildDbGcc AND _ReprobuildDbGxx AND _ReprobuildDbGfortran)
    add_test(NAME e2e_cmake_reprobuild_compile_commands_quoting_gnu
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=gnu
        -DTEST_GCC=${_ReprobuildDbGcc}
        -DTEST_GXX=${_ReprobuildDbGxx}
        -DTEST_GFORTRAN=${_ReprobuildDbGfortran}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/compile-commands-quoting-gnu
        -P ${_ReprobuildGeneratorTestDir}/compile-commands-quoting.cmake)
  endif()
  find_program(_ReprobuildDbSwiftc NAMES swiftc)
  if(_ReprobuildDbSwiftc)
    add_test(NAME e2e_cmake_reprobuild_compile_commands_quoting_swift
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_TOOLCHAIN=swift
        -DTEST_SWIFTC=${_ReprobuildDbSwiftc}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/compile-commands-quoting-swift
        -P ${_ReprobuildGeneratorTestDir}/compile-commands-quoting.cmake)
  endif()
endif()
# A compile whose configured compiler is a wrapper script (nixpkgs' swiftc,
# cc-wrapper) runs with nothing but the declared PATH, which holds what the
# wrapper itself runs. POSIX hosts: the wrapper is a `#!/bin/sh` script.
if(CMAKE_HOST_UNIX)
  add_test(NAME e2e_cmake_reprobuild_wrapped_compiler_declared_path
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/wrapped-compiler-declared-path
      -P ${_ReprobuildGeneratorTestDir}/wrapped-compiler-declared-path.cmake)
endif()
# The declared PATH holds the compiler of every enabled language, and what
# that compiler runs when it is a wrapper, whether or not a target compiles
# or links the language. POSIX hosts: the wrappers are `#!/bin/sh` scripts.
if(CMAKE_HOST_UNIX)
  add_test(NAME e2e_cmake_reprobuild_enabled_languages_declared_path
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/enabled-languages-declared-path
      -P ${_ReprobuildGeneratorTestDir}/enabled-languages-declared-path.cmake)
endif()
# In a cross-config build, each custom-command argument that names an
# executable target runs the artifact of the config that argument was
# evaluated for, as Ninja Multi-Config (the reference) runs it.
find_program(_ReprobuildPerArgumentNinja NAMES ninja ninja-build)
find_program(_ReprobuildPerArgumentMake NAMES make gmake)
if(CMAKE_HOST_UNIX AND _ReprobuildPerArgumentNinja AND
   _ReprobuildPerArgumentMake)
  add_test(NAME e2e_cmake_reprobuild_custom_command_per_argument_config
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/custom-command-per-argument-config
      -P ${_ReprobuildGeneratorTestDir}/custom-command-per-argument-config.cmake)
endif()
# A try_compile() probe that `repro build` cannot build for a reason of the
# build system's own fails the configure, naming the probe, instead of
# being cached as a negative check.
if(CMAKE_HOST_UNIX)
  add_test(NAME e2e_cmake_reprobuild_trycompile_build_system_failure
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}${CMAKE_EXECUTABLE_SUFFIX}
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/trycompile-build-system-failure
      -P ${_ReprobuildGeneratorTestDir}/trycompile-build-system-failure.cmake)
endif()
# The HCR linkgraph action the generator writes runs with nothing but the
# PATH it declares (ELF hosts: the evidence is read with nm and readelf).
if(CMAKE_HOST_UNIX AND NOT CMAKE_HOST_APPLE)
  find_program(_ReprobuildHcrCc NAMES gcc cc)
  find_program(_ReprobuildHcrNm NAMES nm)
  find_program(_ReprobuildHcrReadelf NAMES readelf)
  if(_ReprobuildHcrCc AND _ReprobuildHcrNm AND _ReprobuildHcrReadelf)
    add_test(NAME e2e_cmake_reprobuild_hcr_linkgraph_declared_path
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
        -DTEST_C_COMPILER=${_ReprobuildHcrCc}
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hcr-linkgraph-declared-path
        -P ${_ReprobuildGeneratorTestDir}/hcr-linkgraph-declared-path.cmake)
    # The same, with coreutils on the declared PATH: the wrapper must still
    # run with only nm and readelf on its PATH.
    find_program(_ReprobuildHcrMkdir NAMES mkdir)
    if(_ReprobuildHcrMkdir)
      get_filename_component(_ReprobuildHcrCoreutils "${_ReprobuildHcrMkdir}" DIRECTORY)
      add_test(NAME e2e_cmake_reprobuild_hcr_linkgraph_coreutils_on_path
        COMMAND ${CMAKE_CMAKE_COMMAND}
          -DTEST_CMAKE=${CMAKE_CMAKE_COMMAND}
          -DTEST_C_COMPILER=${_ReprobuildHcrCc}
          -DTEST_ACTION_PATH_EXTRA=${_ReprobuildHcrCoreutils}
          -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hcr-linkgraph-coreutils-on-path
          -P ${_ReprobuildGeneratorTestDir}/hcr-linkgraph-declared-path.cmake)
    endif()
  endif()
endif()
if(_ReprobuildMsvcClang AND CMAKE_HOST_WIN32)
  add_test(NAME e2e_cmake_reprobuild_msvc_import_library_build
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
      -DTEST_MODE=msvc_import_library_build
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/msvc-import-library-build
      -DTEST_C_COMPILER=${_ReprobuildMsvcClang}
      -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}${CMAKE_EXECUTABLE_SUFFIX}
      -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
elseif(_ReprobuildMsvcClang)
  find_program(_ReprobuildLldLink NAMES lld-link)
  find_program(_ReprobuildLlvmDlltool NAMES llvm-dlltool)
  if(_ReprobuildLldLink AND _ReprobuildLlvmDlltool)
    add_test(NAME e2e_cmake_reprobuild_msvc_import_library_cache
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
        -DTEST_MODE=msvc_import_library_cache
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/msvc-import-library-cache
        -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
        -DTEST_MSVC_C_COMPILER=${_ReprobuildMsvcClang}
        -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
        -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
        -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
        -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
  endif()
endif()
# A CUDA project configures (identification, ABI probe and compiler check
# run through this generator), builds with repro and runs: an executable
# whose kernel calls a __device__ function of a static library, so the
# device link step must resolve against it.
if(CMAKE_HOST_UNIX)
  if(CMAKE_CUDA_COMPILER AND CMAKE_CUDA_COMPILER_ID STREQUAL "NVIDIA")
    set(_ReprobuildCudaBuildNvcc "${CMAKE_CUDA_COMPILER}")
  else()
    find_program(_ReprobuildCudaBuildNvcc NAMES nvcc)
  endif()
  if(_ReprobuildCudaBuildNvcc)
    add_test(NAME e2e_cmake_reprobuild_cuda_build
      COMMAND ${CMAKE_CMAKE_COMMAND}
        -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
        -DTEST_MODE=cuda_build
        -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/cuda-build
        -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
        -DTEST_CUDA_COMPILER=${_ReprobuildCudaBuildNvcc}
        -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
        -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
        -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
        -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
        -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
  endif()
endif()
add_test(NAME e2e_cmake_reprobuild_trycompile_source_staging
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=trycompile_source_staging
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/trycompile-source-staging
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_trycompile_compiler_output
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=trycompile_compiler_output
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/trycompile-compiler-output
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# Every e2e test that builds starts runquotad through `start_runquota`. This
# one checks that it finds the daemon a socket directory runquotad accepts
# with no TMPDIR or XDG_RUNTIME_DIR set, and with a TMPDIR too long to hold a
# socket, so no test needs its caller to prepare one.
if(CMAKE_HOST_UNIX)
  add_test(NAME e2e_cmake_reprobuild_runquota_socket_directory
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
      -DTEST_MODE=runquota_socket_directory
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/runquota-socket-directory
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
      -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
endif()
add_test(NAME e2e_cmake_reprobuild_hello_c_build
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=hello_c_build
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hello-c-build
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_post_build_self_reference
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=post_build_self_reference
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/post-build-self-reference
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_hyphen_target_build
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=hyphen_target_build
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hyphen-target-build
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_source_flags_subdir_link
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=source_flags_subdir_link
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/source-flags-subdir-link
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_build_tool_options_reach_repro
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=build_tool_options_reach_repro
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/build-tool-options-reach-repro
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_actions_use_runquota
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=actions_use_runquota
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/actions-use-runquota
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# A machine memory budget no lease fits ends the build in a RunQuota
# static-capacity deadlock. The generated feature matrix runs the same mode,
# but stops at its first failing submode; this entry runs it on its own.
add_test(NAME e2e_cmake_reprobuild_runquota_memory_budget_rejection
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=runquota_memory_budget_rejection
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/runquota-memory-budget-rejection
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_rebuild_cache_hit
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=rebuild_cache_hit
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/rebuild-cache-hit
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_depfile_header_rebuild
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=depfile_header_rebuild
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/depfile-header-rebuild
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_response_file_identity
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=response_file_identity
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/response-file-identity
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_custom_target_working_directory
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=custom_target_working_directory
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/custom-target-working-directory
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_pool_limit
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=pool_limit
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/pool-limit
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_pch_pool_build
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=pch_pool_build
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/pch-pool-build
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_uses_terminal_pool
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=uses_terminal_pool
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/uses-terminal-pool
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_clean_outputs
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=clean_outputs
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/clean-outputs
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_library_target_matrix
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=library_target_matrix
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/library-target-matrix
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_link_byproducts
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=link_byproducts
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/link-byproducts
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_library_incremental_relink
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=library_incremental_relink
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/library-incremental-relink
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_generated_source_custom_command
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=generated_source_custom_command
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/generated-source-custom-command
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# A single-command custom command launched without a shell runs the
# evaluated argv, in the directory the shell would have started in, and
# one whose arguments need the shell keeps the wrapper.
add_test(NAME e2e_cmake_reprobuild_inline_custom_command_argv
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=inline_custom_command_argv
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/inline-custom-command-argv
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# A VERBATIM argument holding `$` reaches the command unchanged whichever
# way the command is launched: directly, or through the wrapper script.
add_test(NAME e2e_cmake_reprobuild_custom_command_dollar_arguments
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=custom_command_dollar_arguments
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/custom-command-dollar-arguments
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_custom_depfile_hidden_input
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=custom_depfile_hidden_input
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/custom-depfile-hidden-input
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_builtin_install_and_test_targets
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=builtin_install_and_test_targets
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/builtin-install-and-test-targets
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_regeneration_refresh
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=regeneration_refresh
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/regeneration-refresh
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_regeneration_direct_mode
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=regeneration_direct_mode
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/regeneration-direct-mode
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_fortran_dyndep_modules
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=fortran_dyndep_modules
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/fortran-dyndep-modules
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_FORTRAN_COMPILER=${CMAKE_Fortran_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_cxx20_modules_dyndep
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=cxx20_modules_dyndep
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/cxx20-modules-dyndep
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_dyndep_corruption_fails_closed
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=dyndep_corruption_fails_closed
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/dyndep-corruption-fails-closed
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_multi_config_debug_release
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=multi_config_debug_release
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/multi-config-debug-release
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_multi_config_target_selection
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=multi_config_target_selection
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/multi-config-target-selection
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_cross_config_generated_source
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=cross_config_generated_source
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/cross-config-generated-source
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
# M27: ``add_custom_command(OUTPUT <binDir>/<file>)`` without ``$<CONFIG>``
# must build cleanly under multi-config. The OUTPUT declaration and the
# link-line external-object input both have to agree with the literal
# unprefixed path the user-controlled COMMAND argv writes to.
add_test(NAME e2e_cmake_reprobuild_multi_config_unprefixed_custom_command
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=multi_config_unprefixed_custom_command
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/multi-config-unprefixed-custom-command
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_language_profile_matrix
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=language_profile_matrix
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/language-profile-matrix
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_SWIFT_COMPILER=${CMAKE_Swift_COMPILER}
    -DTEST_CUDA_COMPILER=${CMAKE_CUDA_COMPILER}
    -DTEST_CUDA_COMPILER_ID=${CMAKE_CUDA_COMPILER_ID}
    -DTEST_ISPC_COMPILER=${CMAKE_ISPC_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_profile_unavailable_diagnostics
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=profile_unavailable_diagnostics
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/profile-unavailable-diagnostics
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_CUDA_COMPILER=${CMAKE_CUDA_COMPILER}
    -DTEST_CUDA_COMPILER_ID=${CMAKE_CUDA_COMPILER_ID}
    -DTEST_ISPC_COMPILER=${CMAKE_ISPC_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_language_byproduct_metadata
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=language_byproduct_metadata
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/language-byproduct-metadata
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_SWIFT_COMPILER=${CMAKE_Swift_COMPILER}
    -DTEST_CUDA_COMPILER=${CMAKE_CUDA_COMPILER}
    -DTEST_CUDA_COMPILER_ID=${CMAKE_CUDA_COMPILER_ID}
    -DTEST_ISPC_COMPILER=${CMAKE_ISPC_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_hcr_c_fixture
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=hcr_c_fixture
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hcr-c-fixture
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_hcr_affected_object_lookup
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=hcr_affected_object_lookup
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hcr-affected-object-lookup
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
add_test(NAME e2e_cmake_reprobuild_hcr_rejects_incompatible_target
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=hcr_rejects_incompatible_target
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/hcr-rejects-incompatible-target
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)

add_test(NAME e2e_cmake_reprobuild_compatibility_suite
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=compatibility_suite
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/m11-compatibility-suite
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)

add_test(NAME e2e_cmake_reprobuild_generated_feature_matrix
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=generated_feature_matrix
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/m11-generated-feature-matrix
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_FORTRAN_COMPILER=${CMAKE_Fortran_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)

add_test(NAME e2e_cmake_reprobuild_real_project_matrix
  COMMAND ${CMAKE_CMAKE_COMMAND}
    -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
    -DTEST_MODE=real_project_matrix
    -DTEST_REAL_PROJECT_PROFILE=default
    -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/m11-real-project-matrix
    -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
    -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
    -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
    -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
    -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
    -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)

if(CMake_TEST_REPROBUILD_REAL_PROJECT_MEDIUM)
  add_test(NAME e2e_cmake_reprobuild_real_project_matrix_medium
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
      -DTEST_MODE=real_project_matrix
      -DTEST_REAL_PROJECT_PROFILE=medium
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/m11-real-project-matrix-medium
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
      -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
      -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
      -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
      -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
      -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
  set_tests_properties(e2e_cmake_reprobuild_real_project_matrix_medium
    PROPERTIES LABELS "ReprobuildMedium")
endif()

if(CMake_TEST_REPROBUILD_REAL_PROJECT_NIGHTLY)
  add_test(NAME e2e_cmake_reprobuild_real_project_matrix_nightly
    COMMAND ${CMAKE_CMAKE_COMMAND}
      -DCMAKE_COMMAND=${CMAKE_CMAKE_COMMAND}
      -DTEST_MODE=real_project_matrix
      -DTEST_REAL_PROJECT_PROFILE=nightly
      -DTEST_BINARY_ROOT=${_ReprobuildGeneratorTestBin}/m11-real-project-matrix-nightly
      -DTEST_C_COMPILER=${CMAKE_C_COMPILER}
      -DTEST_CXX_COMPILER=${CMAKE_CXX_COMPILER}
      -DTEST_REPROBUILD_SOURCE_ROOT=${_ReprobuildSourceRoot}
      -DTEST_REPROBUILD_REPO=${_ReprobuildSourceRoot}
      -DTEST_REPROBUILD_REPRO=${_ReprobuildBin}
      -DTEST_RUNQUOTAD=${_RunQuotaDaemonBin}
      -P ${_ReprobuildGeneratorTestDir}/e2e.cmake)
  set_tests_properties(e2e_cmake_reprobuild_real_project_matrix_nightly
    PROPERTIES LABELS "ReprobuildNightly" RUN_SERIAL TRUE TIMEOUT 7200)
endif()

if(CMAKE_GENERATOR MATCHES "Ninja")
  set(Ninja_ARGS
    -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
    -DCMAKE_C_OUTPUT_EXTENSION=${CMAKE_C_OUTPUT_EXTENSION}
    -DCMAKE_SHARED_LIBRARY_PREFIX=${CMAKE_SHARED_LIBRARY_PREFIX}
    -DCMAKE_SHARED_LIBRARY_SUFFIX=${CMAKE_SHARED_LIBRARY_SUFFIX})
  if(CMAKE_Fortran_COMPILER)
    list(APPEND Ninja_ARGS
      -DCMake_TEST_Fortran=1
      -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
      )
  endif()
  if(ninja_test_with_qt_version)
    list(APPEND Ninja_ARGS
      -DCMake_TEST_Qt_version=${ninja_test_with_qt_version}
      -DQt${ninja_test_with_qt_version}_DIR=${Qt${ninja_test_with_qt_version}_DIR}
      -DQt${ninja_test_with_qt_version}Core_DIR=${Qt${ninja_test_with_qt_version}Core_DIR}
      -DCMake_TEST_Qt${ninja_test_with_qt_version}Core_Version=${Qt${ninja_test_with_qt_version}Core_VERSION}
      -DQt${ninja_test_with_qt_version}Widgets_DIR=${Qt${ninja_test_with_qt_version}Widgets_DIR}
      ${ninja_qt_args}
    )
  endif()
  if(WIN32)
    add_executable(showIncludes showIncludes.c)
    list(APPEND Ninja_ARGS -DshowIncludes=$<TARGET_FILE:showIncludes>)
    if(CMake_TEST_NO_CODEPAGE_9xx)
      list(APPEND Ninja_ARGS -DCMake_TEST_NO_CODEPAGE_9xx=1)
    endif()
  endif()
  add_RunCMake_test(Ninja)
  set_property(TEST RunCMake.Ninja APPEND PROPERTY LABELS "Fortran")
  set(NinjaMultiConfig_ARGS
    -DCYGWIN=${CYGWIN} -DMSYS=${MSYS}
    -DCMAKE_EXECUTABLE_SUFFIX=${CMAKE_EXECUTABLE_SUFFIX}
    )
  if(ninja_test_with_qt_version)
    list(APPEND NinjaMultiConfig_ARGS
      -DCMake_TEST_Qt_version=${ninja_test_with_qt_version}
      -DQt${ninja_test_with_qt_version}Core_DIR=${Qt${ninja_test_with_qt_version}Core_DIR}
      -DCMake_TEST_Qt${ninja_test_with_qt_version}Core_Version=${Qt${ninja_test_with_qt_version}Core_VERSION}
      ${ninja_qt_args}
    )
  endif()
  if(DEFINED CMake_TEST_CUDA)
    list(APPEND NinjaMultiConfig_ARGS -DCMake_TEST_CUDA=${CMake_TEST_CUDA})
  endif()
  add_RunCMake_test(NinjaMultiConfig)
  set_property(TEST RunCMake.NinjaMultiConfig APPEND
    PROPERTY LABELS "CUDA")
  add_RunCMake_test(NinjaPrivateDeps
    -DCMAKE_C_OUTPUT_EXTENSION=${CMAKE_C_OUTPUT_EXTENSION}
    -DRunCMake_GENERATOR_IS_MULTI_CONFIG=${_isMultiConfig})
endif()
add_RunCMake_test(InstallParallel)
add_RunCMake_test(CTest)

if(NOT CMake_TEST_EXTERNAL_CMAKE)
  add_RunCMake_test(ctest_memcheck
    -DPSEUDO_BC=$<TARGET_FILE:pseudo_BC>
    -DPSEUDO_PURIFY=$<TARGET_FILE:pseudo_purify>
    -DPSEUDO_VALGRIND=$<TARGET_FILE:pseudo_valgrind>
    -DPSEUDO_CUDA_SANITIZER=$<TARGET_FILE:pseudo_cuda-memcheck>
    -DPSEUDO_BC_NOLOG=$<TARGET_FILE:pseudonl_BC>
    -DPSEUDO_PURIFY_NOLOG=$<TARGET_FILE:pseudonl_purify>
    -DPSEUDO_VALGRIND_NOLOG=$<TARGET_FILE:pseudonl_valgrind>
    -DMEMCHECK_FAIL=$<TARGET_FILE:memcheck_fail>
    )
endif()

add_RunCMake_test(ABI -DCMake_TEST_CUDA=${CMake_TEST_CUDA})
set_property(TEST RunCMake.ABI APPEND
  PROPERTY LABELS "CUDA")

add_RunCMake_test(AndroidTestUtilities)
if(CMake_TEST_APPLE_SILICON)
  add_RunCMake_test(AppleSilicon)
endif()
set(want_NoQt_test TRUE)
set(autogen_test_number 1 2 3 4 5 6 7)
if(CMake_TEST_Qt6 AND Qt6Widgets_FOUND)
  # Work around Qt6 not finding sibling dependencies without CMAKE_PREFIX_PATH
  cmake_path(GET Qt6_DIR  PARENT_PATH base_dir)  # <base>/lib/cmake
  cmake_path(GET base_dir PARENT_PATH base_dir)  # <base>/lib
  cmake_path(GET base_dir PARENT_PATH base_dir)  # <base>
  # Note: Since RunCMake.Autogen tests cause time out on some CI,
  # we split the tests.
  foreach(val IN ITEMS ${autogen_test_number})
    add_RunCMake_test("Autogen_Qt6_${val}" TEST_DIR "Autogen_${val}"
      -Dwith_qt_version=6
      -DQtCore_VERSION=${Qt6Core_VERSION}
      "-DQt6_DIR:PATH=${Qt6_DIR}"
      "-DCMAKE_PREFIX_PATH:STRING=${base_dir}"
      -DPSEUDO_TIDY=$<TARGET_FILE:pseudo_tidy>
      -DPSEUDO_IWYU=$<TARGET_FILE:pseudo_iwyu>
      -DPSEUDO_PVS=$<TARGET_FILE:pseudo_pvs>
      -DPSEUDO_CPPLINT=$<TARGET_FILE:pseudo_cpplint>
      -DPSEUDO_CPPCHECK=$<TARGET_FILE:pseudo_cppcheck>
    )
  endforeach()
  set(want_NoQt_test FALSE)
endif ()
if(CMake_TEST_Qt5 AND Qt5Widgets_FOUND)
  foreach(val IN ITEMS ${autogen_test_number})
    add_RunCMake_test("Autogen_Qt5_${val}" TEST_DIR "Autogen_${val}"
      -Dwith_qt_version=5
      -DQtCore_VERSION=${Qt5Core_VERSION}
      "-DQt5_DIR:PATH=${Qt5_DIR}"
    )
  endforeach()
  set(want_NoQt_test FALSE)
endif ()
if(want_NoQt_test)
  add_RunCMake_test(AutogenNoQt TEST_DIR Autogen_1)
endif()

if(NOT DEFINED CMake_TEST_BuildDepends_GNU_AS
    AND (CMAKE_C_COMPILER_ID STREQUAL "GNU" OR CMAKE_C_COMPILER_ID STREQUAL "LCC")
    AND CMAKE_GENERATOR MATCHES "^Ninja"
    )
  execute_process(COMMAND "${CMAKE_C_COMPILER}" -print-prog-name=as
    RESULT_VARIABLE _gnu_res
    OUTPUT_VARIABLE _gnu_as OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_QUIET)
  if(_gnu_res EQUAL 0 AND _gnu_as)
    set(CMake_TEST_BuildDepends_GNU_AS "${_gnu_as}")
  endif()
endif()

if(CMAKE_Fortran_COMPILER)
  list(APPEND BuildDepends_ARGS
    -DCMake_TEST_Fortran=1
    -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
    )
endif()

add_RunCMake_test(BuildDepends
  -DMAKE_SUPPORTS_SPACES=${MAKE_SUPPORTS_SPACES}
  -DMSVC_VERSION=${MSVC_VERSION}
  -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
  -DCMAKE_C_LINK_DEPENDS_USE_COMPILER=${CMAKE_C_LINK_DEPENDS_USE_COMPILER}
  -DCMake_TEST_BuildDepends_GNU_AS=${CMake_TEST_BuildDepends_GNU_AS}
  )
set_property(TEST RunCMake.BuildDepends APPEND PROPERTY LABELS "Fortran")
add_RunCMake_test(BuiltinTargets)
if(UNIX AND "${CMAKE_GENERATOR}" MATCHES "Unix Makefiles|Ninja|FASTBuild")
  add_RunCMake_test(Byproducts)
endif()
add_RunCMake_test(CMakeDependentOption)
if(APPLE # Remove these conditions when the test has non-Apple cases
    AND CMAKE_C_COMPILER_ID STREQUAL "AppleClang")
  add_RunCMake_test(CMakePackage
    -DCMake_TEST_XCODE_VERSION=${CMake_TEST_XCODE_VERSION}
    -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
    )
endif()
add_RunCMake_test(CMakeRoleGlobalProperty)
add_RunCMake_test(CMakeRelease -DCMake_TEST_JQ=${CMake_TEST_JQ})
if(CMAKE_GENERATOR MATCHES "Make|Ninja")
  add_RunCMake_test(Color)
endif()
if(UNIX AND "${CMAKE_GENERATOR}" MATCHES "Unix Makefiles|Ninja|FASTBuild")
  add_RunCMake_test(CompilerChange)
endif()
add_RunCMake_test(CompilerNotFound)
if(DEFINED CMake_TEST_OBJC)
  list(APPEND CMake_TEST_LANG_VARS -DCMake_TEST_OBJC=${CMake_TEST_OBJC})
endif()
if(CMAKE_Fortran_COMPILER)
  # lfortran < 1.24 cannot handle long file names.  Fortran is not
  # enabled here, so check the C compiler version instead.
  if(CMAKE_C_COMPILER_ID STREQUAL "LCC" AND CMAKE_C_COMPILER_VERSION VERSION_LESS "1.24")
    string(LENGTH "${CMAKE_CURRENT_BINARY_DIR}" _CCBD_LEN)
    if(_CCBD_LEN LESS 35)
      list(APPEND CMake_TEST_LANG_VARS -DCMake_TEST_Fortran=1)
    endif()
    unset(_CCBD_LEN)
  else()
    list(APPEND CMake_TEST_LANG_VARS -DCMake_TEST_Fortran=1)
  endif()
endif()
foreach(lang IN ITEMS CUDA HIP ISPC)
  if(CMake_TEST_${lang})
    list(APPEND CMake_TEST_LANG_VARS -DCMake_TEST_${lang}=1)
  endif()
endforeach()
add_RunCMake_test(CompilerId ${CMake_TEST_LANG_VARS})
set_property(TEST RunCMake.CompilerId APPEND PROPERTY LABELS "CUDA" "HIP" "ISPC" "Fortran")
add_RunCMake_test(CompilerTest ${CMake_TEST_LANG_VARS})
set_property(TEST RunCMake.CompilerTest APPEND PROPERTY LABELS "CUDA" "HIP" "ISPC" "Fortran")
add_RunCMake_test(Configure -DMSVC_IDE=${MSVC_IDE})
add_RunCMake_test(CpsExportImportBuild)
add_RunCMake_test(CpsExportImportInstall)
add_RunCMake_test(CpsMapConfig)
add_RunCMake_test(create_test_sourcelist)
add_RunCMake_test(DisallowedCommands)
add_RunCMake_test(discover_tests)
if("${CMAKE_GENERATOR}" MATCHES "Unix Makefiles|Ninja|FASTBuild")
  add_RunCMake_test(ExportCompileCommands)
endif()
add_RunCMake_test(ExcludeFromAll)
add_RunCMake_test(ExportImport)
add_RunCMake_test(ExternalData)
if(CMAKE_GENERATOR MATCHES "^(Unix Makefiles|Ninja)$"
    AND NOT "${CMAKE_CURRENT_BINARY_DIR}" STREQUAL "${CMAKE_CURRENT_SOURCE_DIR}")
  add_RunCMake_test(ExtraGenerators)
endif()
add_RunCMake_test(FeatureSummary)
add_RunCMake_test(FPHSA)
if(CMAKE_USE_SYSTEM_JSONCPP)
  list(APPEND FileAPI_ARGS -DJsonCpp_VERSION=${JsonCpp_VERSION})
endif()
add_RunCMake_test(FileAPI -DPython_EXECUTABLE=${Python_EXECUTABLE}
                          -DCMAKE_CXX_COMPILER_ID=${CMAKE_CXX_COMPILER_ID}
                          -DCMAKE_CXX_SIMULATE_ID=${CMAKE_CXX_SIMULATE_ID}
                          -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA})
if(CMAKE_GENERATOR MATCHES "Make|Ninja|FASTBuild")
  add_RunCMake_test(Instrumentation -DPython_EXECUTABLE=${Python_EXECUTABLE}
                                    -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA})
endif()
add_RunCMake_test(ConfigDir)
if(CMake_TEST_FindPython2)
  add_RunCMake_test(FindPython2.CPython TEST_DIR FindPython
                                        -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                        "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                        -DCMake_TEST_FindPython2_CPython=TRUE
                                        -DCMake_TEST_FindPython2=TRUE)
  set_property(TEST RunCMake.FindPython2.CPython PROPERTY LABELS Python2)
endif()
if(CMake_TEST_FindPython3)
  add_RunCMake_test(FindPython3.CPython TEST_DIR FindPython
                                        -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                        "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                        -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                        -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION}
                                        -DCMake_TEST_FindPython3_CPython=TRUE
                                        -DCMake_TEST_FindPython3=TRUE)
  set_property(TEST RunCMake.FindPython3.CPython PROPERTY LABELS Python3)
endif()
if(CMake_TEST_FindPython2_IronPython)
  add_RunCMake_test(FindPython2.IronPython TEST_DIR FindPython
                                           -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                           "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                           -DCMake_TEST_FindPython2=${CMake_TEST_FindPython2}
                                           -DCMake_TEST_FindPython2_IronPython=${CMake_TEST_FindPython2_IronPython})
  set_property(TEST RunCMake.FindPython2.IronPython PROPERTY LABELS Python2)
endif()
if(CMake_TEST_FindPython3_IronPython)
  add_RunCMake_test(FindPython3.IronPython TEST_DIR FindPython
                                           -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                           "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                           -DCMake_TEST_FindPython3=${CMake_TEST_FindPython3}
                                           -DCMake_TEST_FindPython3_IronPython=${CMake_TEST_FindPython3_IronPython})
  set_property(TEST RunCMake.FindPython3.IronPython PROPERTY LABELS Python3)
endif()
if(CMake_TEST_FindPython2_PyPy)
  add_RunCMake_test(FindPython2.PyPy TEST_DIR FindPython
                                     -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                     "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                     -DCMake_TEST_FindPython2_PyPy=${CMake_TEST_FindPython2_PyPy})
  set_property(TEST RunCMake.FindPython2.PyPy PROPERTY LABELS Python2)
endif()
if(CMake_TEST_FindPython3_PyPy)
  add_RunCMake_test(FindPython3.PyPy TEST_DIR FindPython
                                     -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                     "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                     -DCMake_TEST_FindPython3_PyPy=${CMake_TEST_FindPython3_PyPy})
  set_property(TEST RunCMake.FindPython3.PyPy PROPERTY LABELS Python3)
endif()
if(CMake_TEST_FindPython2 OR CMake_TEST_FindPython2_SABIModule OR CMake_TEST_FindPython2_NumPy
    OR CMake_TEST_FindPython3 OR CMake_TEST_FindPython3_SABIModule OR CMake_TEST_FindPython3_NumPy
    OR CMake_TEST_FindPython3_Conda)
  add_RunCMake_test(FindPython.Various TEST_DIR FindPython
                                       -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                       "-DRunCMake_BUILD_TYPE=${CMAKE_BUILD_TYPE}"
                                       -DCMake_TEST_FindPython_Various=TRUE
                                       -DCMake_TEST_FindPython2=${CMake_TEST_FindPython2}
                                       -DCMake_TEST_FindPython2_SABIModule=${CMake_TEST_FindPython2_SABIModule}
                                       -DCMake_TEST_FindPython2_NumPy=${CMake_TEST_FindPython2_NumPy}
                                       -DCMake_TEST_FindPython3=${CMake_TEST_FindPython3}

                                       -DCMake_TEST_FindPython3_SABIModule=${CMake_TEST_FindPython3_SABIModule}
                                       -DCMake_TEST_FindPython3_NumPy=${CMake_TEST_FindPython3_NumPy}
                                       -DCMake_TEST_FindPython3_Conda=${CMake_TEST_FindPython3_Conda})
  set_property(TEST RunCMake.FindPython.Various PROPERTY LABELS Python2 Python3)
endif()
add_RunCMake_test(FindBoost)
add_RunCMake_test(FindLua)
if(CMake_TEST_FindRuby)
  add_RunCMake_test(FindRuby
    -DCMake_TEST_FindRuby_RBENV=${CMake_TEST_FindRuby_RBENV}
    -DCMake_TEST_FindRuby_RVM=${CMake_TEST_FindRuby_RVM}
    )
endif()
add_RunCMake_test(FindOpenGL)
add_RunCMake_test(InitialFlags)
if(CMake_TEST_FindOpenSSL)
  add_RunCMake_test(FindOpenSSL)
endif()
if(CMake_TEST_UseSWIG)
  add_RunCMake_test(FindSWIG)
  add_RunCMake_test(UseSWIG -DCMake_TEST_FindPython2=${CMake_TEST_FindPython2}
                            -DCMake_TEST_FindPython3=${CMake_TEST_FindPython3})
endif()
if(NOT CMAKE_C_COMPILER_ID MATCHES "Watcom")
  add_RunCMake_test(GenerateExportHeader)
endif()
add_RunCMake_test(GenEx-COMPILE_LANGUAGE)
add_RunCMake_test(GenEx-COMPILE_LANG_AND_ID)
add_RunCMake_test(GenEx-LINK_LANGUAGE)
add_RunCMake_test(GenEx-LINK_LANG_AND_ID)
add_RunCMake_test(GenEx-HOST_LINK)
add_RunCMake_test(GenEx-DEVICE_LINK)
add_RunCMake_test(GenEx-LINK_LIBRARY)
add_RunCMake_test(GenEx-LINK_GROUP)
add_RunCMake_test(GenEx-TARGET_FILE -DLINKER_SUPPORTS_PDB=${LINKER_SUPPORTS_PDB})
add_RunCMake_test(GenEx-TARGET_IMPORT_FILE)
add_RunCMake_test(GenEx-GENEX_EVAL)
add_RunCMake_test(GenEx-SOURCE_EXISTS)
add_RunCMake_test(GenEx-SOURCE_PROPERTY)
add_RunCMake_test(GenEx-FILE_SET_EXISTS)
add_RunCMake_test(GenEx-FILE_SET_PROPERTY)
add_RunCMake_test(GenEx-TARGET_PROPERTY)
add_RunCMake_test(GenEx-TARGET_RUNTIME_DLLS)
list(LENGTH CMAKE_OSX_ARCHITECTURES _num_archs)
if(NOT (XCODE AND _num_archs GREATER 1))
  add_RunCMake_test(GenEx-TARGET_OBJECTS -DCMake_TEST_CUDA=${CMake_TEST_CUDA})
  set_property(TEST RunCMake.GenEx-TARGET_OBJECTS APPEND PROPERTY LABELS "CUDA")
endif()
add_RunCMake_test(GenEx-STRING)
add_RunCMake_test(GenEx-PATH)
add_RunCMake_test(GenEx-PATH_EQUAL)
add_RunCMake_test(GenEx-LIST)
add_RunCMake_test(GeneratorExpression
  -DCMake_TEST_OBJC=${CMake_TEST_OBJC}
  -DCMake_TEST_Fortran=${CMake_TEST_Fortran}
  -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
  -DCMake_TEST_HIP=${CMake_TEST_HIP}
  -DCMAKE_C_OUTPUT_EXTENSION=${CMAKE_C_OUTPUT_EXTENSION}
)
add_RunCMake_test(GeneratorExpressionShortCircuit)
add_RunCMake_test(GeneratorInstance)
add_RunCMake_test(GeneratorPlatform)
if(XCODE_VERSION)
  set(GeneratorToolset_ARGS -DXCODE_VERSION=${XCODE_VERSION})
endif()
add_RunCMake_test(GeneratorToolset)
add_RunCMake_test(GetPrerequisites -DSAMPLE_EXE=$<TARGET_FILE:exit_code>)
add_RunCMake_test(GNUInstallDirs -DSYSTEM_NAME=${CMAKE_SYSTEM_NAME})
add_RunCMake_test(GoogleTest # Note: does not actually depend on Google Test
  -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
  -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION}
  -DCMAKE_VS_PLATFORM_NAME=${CMAKE_VS_PLATFORM_NAME}
  )
add_RunCMake_test(Graphviz)
add_RunCMake_test(Languages)

add_RunCMake_test(LanguageStandards
  -DCMake_NO_C_STANDARD=${CMake_NO_C_STANDARD}
  -DCMake_NO_CXX_STANDARD=${CMake_NO_CXX_STANDARD}
  -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
  -DCMake_TEST_HIP=${CMake_TEST_HIP}
  -DCMake_TEST_OBJC=${CMake_TEST_OBJC}
)
set_property(TEST RunCMake.LanguageStandards APPEND PROPERTY LABELS "CUDA" "HIP")

add_RunCMake_test(LinkItemValidation)
add_RunCMake_test(LinkStatic)
add_RunCMake_test(ARCHIVER-prefix -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID})
if(CMAKE_CXX_COMPILER_ID MATCHES "^(Cray|PGI|NVHPC|XL|XLClang|IBMClang|Fujitsu|FujitsuClang)$")
  add_RunCMake_test(MetaCompileFeatures)
endif()
if(MSVC)
  add_RunCMake_test(MSVCDefaultFlags)
  add_RunCMake_test(MSVCRuntimeChecks)
  add_RunCMake_test(MSVCRuntimeLibrary)
  add_RunCMake_test(MSVCRuntimeTypeInfo)
  add_RunCMake_test(MSVCDebugInformationFormat)
endif()
if(XCODE_VERSION)
  set(ObjectLibrary_ARGS -DXCODE_VERSION=${XCODE_VERSION})
endif()
add_RunCMake_test(ObjectLibrary)
add_RunCMake_test(INSTALL_OBJECT_NAME)
add_RunCMake_test(OBJECT_NAME)
add_RunCMake_test(ParseImplicitIncludeInfo)
add_RunCMake_test(ParseImplicitLinkInfo)
if(UNIX AND CMAKE_SHARED_LIBRARY_RUNTIME_C_FLAG)
  add_RunCMake_test(RuntimePath
    -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
    -DCMAKE_EXECUTABLE_FORMAT=${CMAKE_EXECUTABLE_FORMAT}
    )
endif()
if(CMake_TEST_Rust)
  add_RunCMake_test(Rust)
endif()
add_RunCMake_test(ScriptMode)
add_RunCMake_test(StandardLinkDirectories)
add_RunCMake_test(Swift -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                        -DCMake_TEST_Swift=${CMake_TEST_Swift}
                        -DXCODE_VERSION=${XCODE_VERSION})
add_RunCMake_test(TargetArtifacts -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME})
add_RunCMake_test(TargetObjects)
add_RunCMake_test(TargetProperties)
add_RunCMake_test(FileSetProperties)
add_RunCMake_test(FileSet-SOURCES -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                  -DCMAKE_C_OUTPUT_EXTENSION=${CMAKE_C_OUTPUT_EXTENSION}
                                  -DMSVC_VERSION=${MSVC_VERSION})
add_RunCMake_test(ToolchainFile)

if(NOT CMake_TEST_EXTERNAL_CMAKE)
  set(Tutorial_ARGS TEST_DIR Tutorial -DTutorial_SOURCE_DIR=${CMake_SOURCE_DIR}/Help/guide/tutorial)
  add_RunCMake_test(Tutorial ${Tutorial_ARGS})
endif()

add_RunCMake_test(find_dependency)
add_RunCMake_test(CompileDefinitions)
add_RunCMake_test(CompileWarningAsError
  -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
  -DCMake_TEST_Swift=${CMake_TEST_Swift}
  -DCMAKE_Swift_COMPILER_VERSION=${CMAKE_Swift_COMPILER_VERSION}
  )
set_property(TEST RunCMake.CompileWarningAsError APPEND PROPERTY LABELS
  "CUDA" "Swift")
if((CMAKE_C_COMPILER_ID MATCHES "AppleClang|MSVC"
    OR (CMAKE_SYSTEM_NAME MATCHES "Linux|Windows" AND CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
    OR (CMAKE_SYSTEM_NAME STREQUAL "SunOS" AND CMAKE_C_COMPILER_ID STREQUAL "SunPro")
    OR (CMAKE_SYSTEM_NAME STREQUAL "AIX" AND CMAKE_C_COMPILER_ID STREQUAL "XL"))
  AND CMAKE_C_COMPILER_LINKER_ID)
  add_RunCMake_test(LinkWarningAsError)
endif()
add_RunCMake_test(CompileFeatures -DCMake_NO_C_STANDARD=${CMake_NO_C_STANDARD} -DCMake_NO_CXX_STANDARD=${CMake_NO_CXX_STANDARD})
add_RunCMake_test(Policy)
add_RunCMake_test(PolicyScope)
add_RunCMake_test(Diagnostics)
add_RunCMake_test(DiagnosticScope)
add_RunCMake_test(WriteBasicConfigVersionFile)
add_RunCMake_test(WriteCompilerDetectionHeader)
add_RunCMake_test(SourceProperties)
if(NOT WIN32)
  add_RunCMake_test(PositionIndependentCode -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                            -DCMAKE_CXX_COMPILER_ID=${CMAKE_CXX_COMPILER_ID})
endif()
if(NOT CMAKE_GENERATOR MATCHES "Visual Studio")
  add_RunCMake_test(VisibilityPreset)
endif()
if (Qt4_FOUND)
  set(CompatibleInterface_ARGS -DQT_QMAKE_EXECUTABLE:FILEPATH=${QT_QMAKE_EXECUTABLE})
endif()
add_RunCMake_test(CompatibleInterface)
add_RunCMake_test(Syntax)
add_RunCMake_test(WorkingDirectory)
add_RunCMake_test(MaxRecursionDepth)

add_RunCMake_test(add_custom_command)
add_RunCMake_test(add_custom_target)
add_RunCMake_test(add_dependencies)
add_RunCMake_test(add_executable)
add_RunCMake_test(add_library)
add_RunCMake_test(add_subdirectory -DCMAKE_Fortran_COMPILER=${CMAKE_Fortran_COMPILER})
set_property(TEST RunCMake.add_subdirectory APPEND PROPERTY LABELS "Fortran")
add_RunCMake_test(add_test -DPSEUDO_EMULATOR=$<TARGET_FILE:pseudo_emulator>)
add_RunCMake_test(build_command)
add_executable(exit_code exit_code.c)
if(NOT CMAKE_C_COMPILER_ID MATCHES "OrangeC|Watcom"
    AND NOT CMAKE_C_FLAGS MATCHES "-fsanitize=")
  add_executable(exit_crash exit_crash.c)
  set(EXIT_CRASH_EXE $<TARGET_FILE:exit_crash>)
endif()
set(execute_process_ARGS
  -DEXIT_CODE_EXE=$<TARGET_FILE:exit_code>
  -DEXIT_CRASH_EXE=${EXIT_CRASH_EXE}
  -DPRINT_STDIN_EXE=$<TARGET_FILE:print_stdin>
  -DCYGWIN=${CYGWIN}
  )
if(NOT CMake_TEST_EXTERNAL_CMAKE)
  list(APPEND execute_process_ARGS -DTEST_ENCODING_EXE=$<TARGET_FILE:testEncoding>)
endif()
if(WIN32)
  add_executable(testStartupInfo testStartupInfo.c)
  list(APPEND execute_process_ARGS -DTEST_STARTUPINFO_EXE=$<TARGET_FILE:testStartupInfo>)
endif()
add_RunCMake_test(execute_process)
add_RunCMake_test(export)
if(DEFINED CMake_TEST_LOCALE_CHARSET)
  list(APPEND cmake_host_system_information_ARGS -DCMake_TEST_LOCALE_CHARSET=${CMake_TEST_LOCALE_CHARSET})
endif()
if(DEFINED CMake_TEST_LOCALE_C_UTF8)
  list(APPEND cmake_host_system_information_ARGS -DCMake_TEST_LOCALE_C_UTF8=${CMake_TEST_LOCALE_C_UTF8})
endif()
if(CMake_TEST_MSYSTEM_PREFIX)
  list(APPEND cmake_host_system_information_ARGS -DCMake_TEST_MSYSTEM_PREFIX=${CMake_TEST_MSYSTEM_PREFIX})
endif()
add_RunCMake_test(cmake_host_system_information)
add_RunCMake_test(cmake_language)
add_RunCMake_test(cmake_minimum_required)
add_RunCMake_test(cmake_parse_arguments)
add_RunCMake_test(cmake_path -DMSYS=${MSYS})
add_RunCMake_test(cmake_pkg_config)
add_RunCMake_test(continue)
add_executable(color_warning color_warning.c)
add_executable(fake_build_command fake_build_command.c)
add_RunCMake_test(ctest_build
  -DCOLOR_WARNING=$<TARGET_FILE:color_warning>
  -DFAKE_BUILD_COMMAND_EXE=$<TARGET_FILE:fake_build_command>
)
add_RunCMake_test(ctest_cmake_error)
add_RunCMake_test(ctest_configure)
if(COVERAGE_COMMAND)
  add_RunCMake_test(ctest_coverage -DCOVERAGE_COMMAND=${COVERAGE_COMMAND})
endif()
add_RunCMake_test(ctest_start)
add_RunCMake_test(ctest_submit)
add_RunCMake_test(ctest_test
  -DIMAGE_DIR=${CMAKE_SOURCE_DIR}/Utilities/Sphinx/static
)
add_RunCMake_test(ctest_disabled_test)
add_RunCMake_test(ctest_skipped_test)
add_RunCMake_test(ctest_update)
add_RunCMake_test(ctest_upload)
add_RunCMake_test(ctest_environment)
add_RunCMake_test(ctest_empty_binary_directory)
add_RunCMake_test(ctest_exit)
add_RunCMake_test(ctest_fixtures)
if(CMAKE_GENERATOR MATCHES "Make|Ninja")
  add_RunCMake_test(ctest_instrumentation)
endif()
add_RunCMake_test(define_property)
add_RunCMake_test(file -DCYGWIN=${CYGWIN} -DMSYS=${MSYS})
add_RunCMake_test(file-CHMOD -DMSYS=${MSYS})
foreach(var
    CMake_TEST_NO_NETWORK
    CMake_TEST_TLS_VERIFY_URL
    CMake_TEST_TLS_VERIFY_URL_BAD
    CMake_TEST_TLS_VERSION
    CMake_TEST_TLS_VERSION_URL_BAD
    )
  if(DEFINED ${var})
    list(APPEND file-DOWNLOAD_ARGS -D${var}=${${var}})
  endif()
endforeach()
add_RunCMake_test(file-CREATE_LINK)
add_RunCMake_test(file-DOWNLOAD)
add_RunCMake_test(file-MAKE_DIRECTORY)
add_RunCMake_test(file-RPATH
  -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
  -DCMake_TEST_ELF_LARGE=${CMake_TEST_ELF_LARGE}
)
add_RunCMake_test(file-STRINGS)
add_RunCMake_test(find_file -DMINGW=${MINGW})
add_RunCMake_test(find_library -DMINGW=${MINGW} -DCYGWIN=${CYGWIN} -DMSYS=${MSYS} -DMSVC=${MSVC})
add_RunCMake_test(find_package -DMINGW=${MINGW} -DMSYS=${MSYS})
add_RunCMake_test(find_package-CPS)
add_RunCMake_test(find_path -DMINGW=${MINGW})
add_RunCMake_test(find_program -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME})
add_RunCMake_test(foreach)
add_RunCMake_test(function)
add_RunCMake_test(block)
add_RunCMake_test(get_filename_component)
add_RunCMake_test(get_property)
if(DEFINED CMake_TEST_NO_WRITE_ONLY_DIR)
  list(APPEND if_ARGS -DCMake_TEST_NO_WRITE_ONLY_DIR=${CMake_TEST_NO_WRITE_ONLY_DIR})
endif()
add_RunCMake_test(INSTALL_OBJECT_NAME_STRATEGY)
add_RunCMake_test(INSTALL_OBJECT_ONLY_USE_DESTINATION)
add_RunCMake_test(if -DMSYS=${MSYS})
add_RunCMake_test(include)
add_RunCMake_test(include_directories)
add_RunCMake_test(include_guard)
add_RunCMake_test(list)
add_RunCMake_test(load_cache)
if(DEFINED CMake_TEST_MATH_OVERFLOW)
  list(APPEND math_ARGS -DCMake_TEST_MATH_OVERFLOW=${CMake_TEST_MATH_OVERFLOW})
endif()
add_RunCMake_test(math)
add_RunCMake_test(message)
add_RunCMake_test(option)
add_RunCMake_test(PrintHelpers)
add_RunCMake_test(project -DCMake_TEST_RESOURCES=${CMake_TEST_RESOURCES})
add_RunCMake_test(project_injected)
add_RunCMake_test(property_init)
add_RunCMake_test(DependencyProviders)
add_RunCMake_test(return)
add_RunCMake_test(SarifOutput)
add_RunCMake_test(separate_arguments)
add_RunCMake_test(set_property)
add_RunCMake_test(string
  -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
  -DCMAKE_SYSTEM_PROCESSOR=${CMAKE_SYSTEM_PROCESSOR}
  -DCMake_TEST_NO_64BIT_TIME=${CMake_TEST_NO_64BIT_TIME}
  )
add_RunCMake_test(test_include_dirs)
add_RunCMake_test(BundleUtilities)
if(APPLE)
  add_RunCMake_test(INSTALL_NAME_DIR)
  add_RunCMake_test(MacOSVersions)
  add_RunCMake_test(AppleSDK)
  add_RunCMake_test(AppleTextStubs)
endif()

function(add_RunCMake_test_try_compile)
  foreach(
    var
    IN ITEMS
      CMAKE_C_COMPILER_ID
      CMAKE_SYSTEM_NAME
      CMake_TEST_CUDA
      CMake_TEST_ISPC
      CMake_TEST_HIP
      CMake_TEST_OBJC
      CMake_TEST_FILESYSTEM_1S
    )
    if(DEFINED ${var})
      list(APPEND try_compile_ARGS -D${var}=${${var}})
    endif()
  endforeach()
  add_RunCMake_test(try_compile)
  set_property(TEST RunCMake.try_compile APPEND
    PROPERTY LABELS "CUDA;ISPC")
endfunction()
add_RunCMake_test_try_compile()

if(CMAKE_Fortran_COMPILER)
  list(APPEND try_run_ARGS -DCMake_TEST_Fortran=1)
endif()
add_RunCMake_test(try_run)
set_property(TEST RunCMake.try_run APPEND PROPERTY LABELS "Fortran")

add_RunCMake_test(set)
add_RunCMake_test(variable_watch)
add_RunCMake_test(while)
add_RunCMake_test(CMP0004)
add_RunCMake_test(TargetPolicies)
add_RunCMake_test(alias_targets)
add_RunCMake_test(InterfaceLibrary)
add_RunCMake_test(IntermediateDirStrategy)
add_RunCMake_test(no_install_prefix)
add_RunCMake_test(configure_file)
if(CTestTestTimeout_TIME)
  set(CTestTimeout_ARGS -DTIMEOUT=${CTestTestTimeout_TIME})
endif()
add_RunCMake_test(CTestTimeout)
add_RunCMake_test(CTestTimeoutAfterMatch)
if(CMake_TEST_CUDA)
  add_RunCMake_test(CUDA_architectures)
  set_property(TEST RunCMake.CUDA_architectures APPEND PROPERTY LABELS "CUDA")
endif()

if(CMAKE_Fortran_COMPILER)
  list(APPEND DependencyGraph_ARGS
    -DCMake_TEST_Fortran=1
    -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
    )
  endif()
add_RunCMake_test(DependencyGraph)
set_property(TEST RunCMake.DependencyGraph APPEND PROPERTY LABELS "Fortran")

# Add C++ Module tests.
add_RunCMake_test(CXXModules
  -DCMake_TEST_CXX_STDLIB_MODULES_JSON=${CMake_TEST_CXX_STDLIB_MODULES_JSON}
)
add_RunCMake_test(CXXModulesCompile
  -DCMake_TEST_MODULE_COMPILATION=${CMake_TEST_MODULE_COMPILATION}
  -DCMake_TEST_MODULE_COMPILATION_RULES=${CMake_TEST_MODULE_COMPILATION_RULES}
  -DCMake_TEST_CXX_STDLIB_MODULES_JSON=${CMake_TEST_CXX_STDLIB_MODULES_JSON}
)
set_property(TEST RunCMake.CXXModules RunCMake.CXXModulesCompile APPEND
  PROPERTY LABELS "CXXModules")

# ctresalloc links against CMakeLib and CTestLib, which means it can't be built
# if CMake_TEST_EXTERNAL_CMAKE is activated (the compiler might be different.)
# So, it has to be provided in the original build tree.
if(CMake_TEST_EXTERNAL_CMAKE)
  set(no_package_root_path)
  if(NOT CMAKE_VERSION VERSION_LESS 3.12)
    set(no_package_root_path NO_PACKAGE_ROOT_PATH)
  endif()
  find_program(ctresalloc ctresalloc PATHS ${CMake_TEST_EXTERNAL_CMAKE}
    NO_DEFAULT_PATH
    ${no_package_root_path}
    NO_CMAKE_PATH
    NO_CMAKE_ENVIRONMENT_PATH
    NO_SYSTEM_ENVIRONMENT_PATH
    NO_CMAKE_SYSTEM_PATH
    NO_CMAKE_FIND_ROOT_PATH
    )
  if(ctresalloc)
    add_executable(ctresalloc IMPORTED)
    set_property(TARGET ctresalloc PROPERTY IMPORTED_LOCATION ${ctresalloc})
  endif()
else()
  add_executable(ctresalloc CTestResourceAllocation/ctresalloc.cxx)
  target_link_libraries(ctresalloc CTestLib)
  target_include_directories(ctresalloc PRIVATE
    ${CMake_BINARY_DIR}/Source
    ${CMake_SOURCE_DIR}/Source
    ${CMake_SOURCE_DIR}/Source/CTest
    )
  set_property(TARGET ctresalloc PROPERTY RUNTIME_OUTPUT_DIRECTORY ${CMake_BIN_DIR})
endif()

if(TARGET ctresalloc)
  add_RunCMake_test(CTestResourceAllocation -DCTRESALLOC_COMMAND=$<TARGET_FILE:ctresalloc>)
else()
  message(STATUS "Could not find ctresalloc")
endif()

get_filename_component(real_binary_dir "${CMake_BINARY_DIR}" REALPATH)
if(NOT WIN32
    AND NOT MSYS # FIXME: This works on CYGWIN but not on MSYS
    AND real_binary_dir STREQUAL CMake_BINARY_DIR
    )
  add_RunCMake_test(SymlinkTrees)
endif ()

if(CMake_TEST_Qt4)
  find_package(Qt4 QUIET)
endif()
if(CMake_TEST_Qt5)
  find_package(Qt5Core QUIET)
endif()
if (CMake_TEST_Qt4 AND CMake_TEST_Qt5 AND Qt4_FOUND AND Qt5Core_FOUND AND NOT Qt5Core_VERSION VERSION_LESS 5.1.0)
  add_RunCMake_test(IncompatibleQt)
endif()
if (CMake_TEST_Qt4 AND Qt4_FOUND)
  add_RunCMake_test(ObsoleteQtMacros -DQT_QMAKE_EXECUTABLE:FILEPATH=${QT_QMAKE_EXECUTABLE})
endif()

find_package(PkgConfig QUIET)
if(PkgConfig_FOUND)
  add_RunCMake_test(FindPkgConfig)
endif()

if(CMake_TEST_FindGTK2)
  add_RunCMake_test(FindGTK2)
endif()

if("${CMAKE_GENERATOR}" MATCHES "Visual Studio")
  add_RunCMake_test(CMAKE_MSVCIDE_RUN_PATH)
  add_RunCMake_test(include_external_msproject -DVS_PLATFORM_NAME=${CMAKE_VS_PLATFORM_NAME})
  add_RunCMake_test(VSSolution)
  add_RunCMake_test(VS10Project
    -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
    -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION}
    )
  add_RunCMake_test(VS10ProjectUseDebugLibraries)
endif()

if(CMAKE_GENERATOR MATCHES "^Visual Studio (1[6-9]|[2-9][0-9])"
    AND NOT CMAKE_GENERATOR_TOOLSET MATCHES "^(v80|v90|v100|v110|v120)$")
  add_RunCMake_test(VsDotnetSdk)
  add_RunCMake_test(VsNugetPackageRestore)
endif()

if(XCODE_VERSION)
  add_RunCMake_test(XcodeProject -DXCODE_VERSION=${XCODE_VERSION}
                                 -DCMAKE_HOST_SYSTEM_PROCESSOR=${CMAKE_HOST_SYSTEM_PROCESSOR}
                                 -DCMake_TEST_Swift=${CMake_TEST_Swift})
  add_RunCMake_test(XcodeProject-Device -DXCODE_VERSION=${XCODE_VERSION})
  add_RunCMake_test(XcodeProject-Embed -DXCODE_VERSION=${XCODE_VERSION})

  # This test can take a very long time due to lots of combinations.
  # Use a long default timeout and provide an option to customize it.
  if(NOT DEFINED CMake_TEST_XcodeProject_TIMEOUT)
    set(CMake_TEST_XcodeProject_TIMEOUT 2000)
  endif()
  set_property(TEST RunCMake.XcodeProject PROPERTY TIMEOUT ${CMake_TEST_XcodeProject_TIMEOUT})
endif()

if((CMAKE_C_COMPILER_ID STREQUAL "AppleClang"
    AND NOT CMAKE_C_COMPILER_VERSION VERSION_LESS 6.0)
  OR (APPLE AND CMAKE_C_COMPILER_ID STREQUAL "GNU" AND NOT CMAKE_C_COMPILER_VERSION VERSION_LESS 5.0))
  add_RunCMake_test(Framework -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID})
  if(CMAKE_C_COMPILER_ID STREQUAL "AppleClang" AND NOT DEFINED CMake_TEST_XcFramework)
    set(CMake_TEST_XcFramework ON)
  endif()
  if(CMake_TEST_XcFramework AND NOT CMAKE_C_COMPILER_VERSION VERSION_LESS 11.0)
    set(XcFramework_ARGS -DCMake_TEST_XCODE_VERSION=${CMake_TEST_XCODE_VERSION})
    add_RunCMake_test(XcFramework)

    # This test can take a very long time due to lots of combinations.
    # Use a long default timeout and provide an option to customize it.
    if(NOT DEFINED CMake_TEST_XcFramework_TIMEOUT)
      set(CMake_TEST_XcFramework_TIMEOUT 3000)
    endif()
    set_tests_properties(RunCMake.XcFramework PROPERTIES
      TIMEOUT "${CMake_TEST_XcFramework_TIMEOUT}"
      RUN_SERIAL TRUE
      )
  endif()
endif()

if (CMAKE_SYSTEM_NAME MATCHES "(Linux|Darwin|Windows|OpenBSD|FreeBSD|NetBSD|MirBSD)"
    AND CMAKE_C_COMPILER_ID MATCHES "^(AppleClang|Clang|GNU|MSVC|NVIDIA)$"
    AND NOT CMAKE_GENERATOR STREQUAL "Green Hills MULTI")
  add_RunCMake_test(LinkerSelection -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
                                    -DCMake_TEST_Swift=${CMake_TEST_Swift}
                                    -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                    -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION})
endif()

add_RunCMake_test(LinkLibrariesProcessing)
add_RunCMake_test(LinkLibrariesStrategy)
add_RunCMake_test(LinkFlags -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID})
if(DEFINED CMake_TEST_LOCALE_CHARSET)
  list(APPEND File_Archive_ARGS -DCMake_TEST_LOCALE_CHARSET=${CMake_TEST_LOCALE_CHARSET})
endif()
list(APPEND File_Archive_ARGS -DPython_EXECUTABLE=${Python_EXECUTABLE})
add_RunCMake_test(File_Archive)
add_RunCMake_test(File_Configure)
add_RunCMake_test(File_Generate)
add_RunCMake_test(ExportWithoutLanguage)
add_RunCMake_test(target_link_directories)
add_RunCMake_test(target_link_libraries)
add_RunCMake_test(target_link_libraries-ALIAS)
add_RunCMake_test(target_link_libraries-LINK_LANGUAGE)
add_RunCMake_test(target_link_libraries-LINK_LANG_AND_ID)
add_RunCMake_test(target_link_libraries-LINK_LIBRARY -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                                     -DMINGW=${MINGW}
                                                     -DMSYS=${MSYS}
                                                     -DCYGWIN=${CYGWIN}
                                                     -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                                     -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION}
                                                     -DMSVC_VERSION=${MSVC_VERSION}
                                                     -DXCODE=${XCODE}
                                                     -DXCODE_VERSION=${XCODE_VERSION}
                                                     -DCMAKE_SHARED_LIBRARY_PREFIX=${CMAKE_SHARED_LIBRARY_PREFIX}
                                                     -DCMAKE_SHARED_LIBRARY_SUFFIX=${CMAKE_SHARED_LIBRARY_SUFFIX}
                                                     -DCMAKE_IMPORT_LIBRARY_PREFIX=${CMAKE_IMPORT_LIBRARY_PREFIX}
                                                     -DCMAKE_IMPORT_LIBRARY_SUFFIX=${CMAKE_IMPORT_LIBRARY_SUFFIX}
                                                     -DCMAKE_LINK_LIBRARY_FLAG=${CMAKE_LINK_LIBRARY_FLAG})
add_RunCMake_test(target_link_libraries-LINK_GROUP -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                                   -DMINGW=${MINGW}
                                                   -DMSYS=${MSYS}
                                                   -DCYGWIN=${CYGWIN}
                                                   -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                                   -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION}
                                                   -DMSVC_VERSION=${MSVC_VERSION}
                                                   -DCMAKE_SHARED_LIBRARY_PREFIX=${CMAKE_SHARED_LIBRARY_PREFIX}
                                                   -DCMAKE_SHARED_LIBRARY_SUFFIX=${CMAKE_SHARED_LIBRARY_SUFFIX}
                                                   -DCMAKE_IMPORT_LIBRARY_PREFIX=${CMAKE_IMPORT_LIBRARY_PREFIX}
                                                   -DCMAKE_IMPORT_LIBRARY_SUFFIX=${CMAKE_IMPORT_LIBRARY_SUFFIX}
                                                   -DCMAKE_LINK_LIBRARY_FLAG=${CMAKE_LINK_LIBRARY_FLAG})
add_RunCMake_test(target_link_libraries-LINKER-prefix -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                                      -DCMAKE_EXECUTABLE_FORMAT=${CMAKE_EXECUTABLE_FORMAT}
                                                      -DCMAKE_SHARED_LIBRARY_RPATH_ORIGIN_TOKEN=${CMAKE_SHARED_LIBRARY_RPATH_ORIGIN_TOKEN}
                                                      -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                                      -DCMAKE_C_COMPILER_FRONTEND_VARIANT=${CMAKE_C_COMPILER_FRONTEND_VARIANT})
add_RunCMake_test(add_link_options -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID})
add_RunCMake_test(target_link_options -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                                      -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                      -DCMake_TEST_CUDA=${CMake_TEST_CUDA})
set_property(TEST RunCMake.target_link_options APPEND
  PROPERTY LABELS "CUDA")

add_RunCMake_test(add_compile_definitions)
add_RunCMake_test(target_compile_definitions)
add_RunCMake_test(target_compile_features)
add_RunCMake_test(target_compile_options
  -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
  -DCMAKE_C_SIMULATE_ID=${CMAKE_C_SIMULATE_ID}
  )
add_RunCMake_test(target_include_directories)
add_RunCMake_test(target_sources)
add_RunCMake_test(CheckCompilerFlag   -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
                                      -DCMake_TEST_ISPC=${CMake_TEST_ISPC}
                                      -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
                                      -DCMake_TEST_HIP=${CMake_TEST_HIP}
                                      -DCMake_TEST_Swift=${CMake_TEST_Swift})
add_RunCMake_test(CheckSourceCompiles -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
                                      -DCMake_TEST_ISPC=${CMake_TEST_ISPC}
                                      -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
                                      -DCMake_TEST_HIP=${CMake_TEST_HIP}
                                      -DCMake_TEST_Swift=${CMake_TEST_Swift})
add_RunCMake_test(CheckSourceRuns     -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
                                      -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
                                      -DCMake_TEST_HIP=${CMake_TEST_HIP})
set_property(TEST RunCMake.CheckCompilerFlag
                  RunCMake.CheckSourceCompiles
                  RunCMake.CheckSourceRuns
    APPEND PROPERTY LABELS "CUDA" "HIP" "Fortran")
set_property(TEST RunCMake.CheckSourceCompiles
                  RunCMake.CheckCompilerFlag
    APPEND PROPERTY LABELS "ISPC")
add_RunCMake_test(CheckModules)
add_RunCMake_test(CheckIPOSupported)
if (CMAKE_SYSTEM_NAME MATCHES "(Linux|Darwin)"
    AND (CMAKE_C_COMPILER_ID MATCHES "Clang|GNU|LCC" OR CMAKE_Fortran_COMPILER_ID MATCHES "GNU|LCC"))
  add_RunCMake_test(CheckLinkerFlag -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
                                    -DCMAKE_Fortran_COMPILER_ID=${CMAKE_Fortran_COMPILER_ID}
                                    -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
                                    -DCMake_TEST_HIP=${CMake_TEST_HIP})
  set_property(TEST RunCMake.CheckLinkerFlag APPEND PROPERTY LABELS "CUDA" "HIP" "Fortran")
endif()


add_executable(pseudo_llvm-rc pseudo_llvm-rc.c)
add_RunCMake_test(CommandLine -DLLVM_RC=$<TARGET_FILE:pseudo_llvm-rc> -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
                  -DCYGWIN=${CYGWIN} -DMSYS=${MSYS} -DPython_EXECUTABLE=${Python_EXECUTABLE}
                  -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
                  -DEXIT_CODE_EXE=$<TARGET_FILE:exit_code>
                  -DPRINT_STDIN_EXE=$<TARGET_FILE:print_stdin>)
if(CMake_TEST_LibArchive_VERSION)
  list(APPEND CommandLineTar_ARGS -DCMake_TEST_LibArchive_VERSION=${CMake_TEST_LibArchive_VERSION})
endif()
if(DEFINED CMake_TEST_LOCALE_CHARSET)
  list(APPEND CommandLineTar_ARGS -DCMake_TEST_LOCALE_CHARSET=${CMake_TEST_LOCALE_CHARSET})
endif()
list(APPEND CommandLineTar_ARGS -DPython_EXECUTABLE=${Python_EXECUTABLE})
add_RunCMake_test(CommandLineTar)

if(CMAKE_PLATFORM_NO_VERSIONED_SONAME OR (NOT CMAKE_SHARED_LIBRARY_SONAME_FLAG AND NOT CMAKE_SHARED_LIBRARY_SONAME_C_FLAG))
  set(NO_NAMELINK 1)
else()
  set(NO_NAMELINK 0)
endif()

add_RunCMake_test(install -DNO_NAMELINK=${NO_NAMELINK} -DCYGWIN=${CYGWIN} -DMSYS=${MSYS}
  -DCMAKE_SHARED_LIBRARY_RPATH_ORIGIN_TOKEN=${CMAKE_SHARED_LIBRARY_RPATH_ORIGIN_TOKEN}
  -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
  -DCMAKE_SYSTEM_PROCESSOR=${CMAKE_SYSTEM_PROCESSOR}
  -DCMAKE_SHARED_LIBRARY_RUNTIME_C_FLAG=${CMAKE_SHARED_LIBRARY_RUNTIME_C_FLAG}
  -DCMAKE_EXECUTABLE_FORMAT=${CMAKE_EXECUTABLE_FORMAT}
  -DCMake_TEST_ISPC=${CMake_TEST_ISPC}
  )
set_property(TEST RunCMake.install APPEND
  PROPERTY LABELS "ISPC")

if(DEFINED CMake_COMPILER_FORCES_NEW_DTAGS)
  list(APPEND file-GET_RUNTIME_DEPENDENCIES_ARGS
    -DCMake_COMPILER_FORCES_NEW_DTAGS=${CMake_COMPILER_FORCES_NEW_DTAGS})
endif()
add_RunCMake_test(file-GET_RUNTIME_DEPENDENCIES
  -DCMake_INSTALL_NAME_TOOL_BUG=${CMake_INSTALL_NAME_TOOL_BUG}
  -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
  )

add_RunCMake_test(CPackCommandLine)
add_RunCMake_test(CPackConfig)
add_RunCMake_test(CPackInstallProperties)
if(XCODE_VERSION)
  set(ExternalProject_ARGS -DXCODE_VERSION=${XCODE_VERSION})
endif()
if(CMake_TEST_RunCMake_ExternalProject_DOWNLOAD_SERVER_TIMEOUT)
  list(APPEND ExternalProject_ARGS -DDOWNLOAD_SERVER_TIMEOUT=${CMake_TEST_RunCMake_ExternalProject_DOWNLOAD_SERVER_TIMEOUT})
endif()
add_RunCMake_test(ExternalProject -DDETECT_JOBSERVER=$<TARGET_FILE:detect_jobserver>)
if(CMake_TEST_RunCMake_ExternalProject_RUN_SERIAL)
  set_property(TEST RunCMake.ExternalProject PROPERTY RUN_SERIAL TRUE)
endif()
add_RunCMake_test(FetchContent)
add_RunCMake_test(FetchContent_find_package)
if(CMake_TEST_CLANG_COVERAGE)
  add_RunCMake_test(CTestCoverage -DCMake_TEST_CLANG_COVERAGE=${CMake_TEST_CLANG_COVERAGE})
endif()
set(CTestCommandLine_ARGS
  -DPython_EXECUTABLE=${Python_EXECUTABLE}
  -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
)
if(NOT CMake_TEST_EXTERNAL_CMAKE)
  list(APPEND CTestCommandLine_ARGS -DTEST_AFFINITY=$<TARGET_FILE:testAffinity>)
endif()
add_executable(print_stdin print_stdin.c)
add_RunCMake_test(CTestCommandLine -DTEST_PRINT_STDIN=$<TARGET_FILE:print_stdin>)
add_RunCMake_test(CacheNewline)
# Only run this test on unix platforms that support
# symbolic links
if(UNIX)
  add_RunCMake_test(CPackSymlinks)
endif()

set(IfacePaths_INCDIRS_ARGS -DTEST_PROP=INCLUDE_DIRECTORIES)
add_RunCMake_test(IfacePaths_INCDIRS TEST_DIR IfacePaths)

set(IfacePaths_SOURCES_ARGS -DTEST_PROP=SOURCES)
add_RunCMake_test(IfacePaths_SOURCES TEST_DIR IfacePaths)

# Matlab module related tests
if(CMake_TEST_FindMatlab OR CMake_TEST_FindMatlab_MCR OR (NOT "${CMake_TEST_FindMatlab_MCR_ROOT_DIR}" STREQUAL ""))
    set(FindMatlab_additional_test_options )
    if(CMake_TEST_FindMatlab_MCR OR NOT "${CMake_TEST_FindMatlab_MCR_ROOT_DIR}" STREQUAL "")
      set(FindMatlab_additional_test_options -DIS_MCR=TRUE)
    endif()
    if(NOT "${CMake_TEST_FindMatlab_MCR_ROOT_DIR}" STREQUAL "")
      set(FindMatlab_additional_test_options ${FindMatlab_additional_test_options} "-DMCR_ROOT:FILEPATH=${CMake_TEST_FindMatlab_MCR_ROOT_DIR}")
    endif()

  add_RunCMake_test(FindMatlab ${FindMatlab_additional_test_options})
  set_property(TEST RunCMake.FindMatlab APPEND PROPERTY LABELS "Matlab")
endif()

add_executable(pseudo_emulator pseudo_emulator.c)
add_executable(pseudo_emulator_custom_command pseudo_emulator_custom_command.c)
add_executable(pseudo_emulator_custom_command_arg pseudo_emulator_custom_command_arg.c)
add_RunCMake_test(CrosscompilingEmulator
 -DPSEUDO_EMULATOR=$<TARGET_FILE:pseudo_emulator>
 -DPSEUDO_EMULATOR_CUSTOM_COMMAND=$<TARGET_FILE:pseudo_emulator_custom_command>
 -DPSEUDO_EMULATOR_CUSTOM_COMMAND_ARG=$<TARGET_FILE:pseudo_emulator_custom_command_arg>)

add_executable(pseudo_tidy pseudo_tidy.c)
add_executable(pseudo_iwyu pseudo_iwyu.c)
add_executable(pseudo_cpplint pseudo_cpplint.c)
add_executable(pseudo_cppcheck pseudo_cppcheck.c)
add_executable(pseudo_pvs pseudo_pvs.c)
add_executable(pseudo_plog_converter pseudo_plog_converter.c)
if (WIN32)
  set_target_properties(pseudo_plog_converter PROPERTIES OUTPUT_NAME HtmlGenerator)
else()
  set_target_properties(pseudo_plog_converter PROPERTIES OUTPUT_NAME plog-converter)
endif()

if("${CMAKE_GENERATOR}" MATCHES "Make|Ninja|FASTBuild")
  if(UNIX AND NOT CYGWIN)
    execute_process(COMMAND ldd --help
      OUTPUT_VARIABLE LDD_HELP
      ERROR_VARIABLE LDD_ERR
      RESULT_VARIABLE LDD_RESULT)
    if(LDD_RESULT EQUAL 0 AND "${LDD_HELP}" MATCHES
        "(-r, --function-relocs.*process data and function relocations.*-u, --unused.*print unused direct dependencies)")
      add_RunCMake_test(LinkWhatYouUse)
    endif()
  endif()
  add_RunCMake_test(ClangTidy -DPSEUDO_TIDY=$<TARGET_FILE:pseudo_tidy>)
  add_RunCMake_test(IncludeWhatYouUse -DPSEUDO_IWYU=$<TARGET_FILE:pseudo_iwyu>)
  add_RunCMake_test(PVSStudio -DPSEUDO_PVS=$<TARGET_FILE:pseudo_pvs>)
  add_RunCMake_test(Cpplint -DPSEUDO_CPPLINT=$<TARGET_FILE:pseudo_cpplint>)
  add_RunCMake_test(Cppcheck -DPSEUDO_CPPCHECK=$<TARGET_FILE:pseudo_cppcheck>)
  add_RunCMake_test(MultiLint
    -DPSEUDO_TIDY=$<TARGET_FILE:pseudo_tidy>
    -DPSEUDO_IWYU=$<TARGET_FILE:pseudo_iwyu>
    -DPSEUDO_PVS=$<TARGET_FILE:pseudo_pvs>
    -DPSEUDO_CPPLINT=$<TARGET_FILE:pseudo_cpplint>
    -DPSEUDO_CPPCHECK=$<TARGET_FILE:pseudo_cppcheck>
    )

  if(DEFINED CMake_TEST_CUDA)
    list(APPEND CompilerLauncher_ARGS -DCMake_TEST_CUDA=${CMake_TEST_CUDA})
  endif()
  if(DEFINED CMake_TEST_HIP)
    list(APPEND CompilerLauncher_ARGS -DCMake_TEST_HIP=${CMake_TEST_HIP})
  endif()
  if(DEFINED CMake_TEST_ISPC)
    list(APPEND CompilerLauncher_ARGS -DCMake_TEST_ISPC=${CMake_TEST_ISPC})
  endif()
  if(DEFINED CMake_TEST_OBJC)
    list(APPEND CompilerLauncher_ARGS -DCMake_TEST_OBJC=${CMake_TEST_OBJC})
    list(APPEND LinkerLauncher_ARGS   -DCMake_TEST_OBJC=${CMake_TEST_OBJC})
  endif()
  if(CMAKE_Fortran_COMPILER)
    list(APPEND CompilerLauncher_ARGS -DCMake_TEST_Fortran=1)
  endif()
  add_RunCMake_test(CompilerLauncher)
  set_property(TEST RunCMake.CompilerLauncher APPEND
    PROPERTY LABELS "CUDA" "HIP" "ISPC" "Fortran")

  add_RunCMake_test(ctest_labels_for_subprojects)
  add_RunCMake_test(CompilerArgs)
  add_RunCMake_test(LinkerLauncher)
endif()

set(cpack_tests
  DEB.AUTO_SUFFIXES
  DEB.CUSTOM_NAMES
  DEB.DEBUGINFO
  DEB.DEFAULT_PERMISSIONS
  DEB.DEPENDENCIES
  DEB.EMPTY_DIR
  DEB.VERSION
  DEB.EXTRA
  DEB.GENERATE_SHLIBS
  DEB.GENERATE_SHLIBS_LDCONFIG
  DEB.LONG_FILENAMES
  DEB.MINIMAL
  DEB.PER_COMPONENT_FIELDS
  DEB.TIMESTAMPS
  DEB.MD5SUMS
  DEB.DEB_PACKAGE_VERSION_BACK_COMPATIBILITY
  DEB.DEB_DESCRIPTION
  DEB.PROJECT_META
  DEB.COMPONENT_WITH_SPECIAL_CHARS
  DEB.MULTIARCH

  RPM.AUTO_SUFFIXES
  RPM.CUSTOM_BINARY_SPEC_FILE
  RPM.CUSTOM_NAMES
  RPM.DEBUGINFO
  RPM.DEFAULT_PERMISSIONS
  RPM.DEPENDENCIES
  RPM.DIST
  RPM.EMPTY_DIR
  RPM.VERSION
  RPM.INSTALL_SCRIPTS
  RPM.MAIN_COMPONENT
  RPM.MINIMAL
  RPM.PARTIALLY_RELOCATABLE_WARNING
  RPM.PER_COMPONENT_FIELDS
  RPM.SINGLE_DEBUGINFO
  RPM.EXTRA_SLASH_IN_PATH
  RPM.SOURCE_PACKAGE
  RPM.SUGGESTS
  RPM.ENHANCES
  RPM.RECOMMENDS
  RPM.SUPPLEMENTS
  RPM.SYMLINKS
  RPM.USER_FILELIST
  RPM.PROJECT_META
  RPM.COMPONENT_WITH_SPECIAL_CHARS

  7Z
  7Z_STORE
  7Z_DEFLATE
  7Z_BZ2
  7Z_LZMA
  7Z_LZMA2
  7Z_ZSTD
  7Z_PPMD
  TAR
  TBZ2
  TGZ
  TXZ
  TZ
  TZST
  ZIP
  ZIP_STORE
  ZIP_DEFLATE
  ZIP_BZ2
  ZIP_LZMA
  ZIP_LZMA2
  ZIP_ZSTD
  STGZ
  External
  )
if(APPLE)
  list(APPEND cpack_tests DragNDrop)
endif()

if(CMAKE_SYSTEM_PROCESSOR STREQUAL "e2k" AND NOT DEFINED CMake_TEST_E2K_BROKEN_LIBC)
  # Exclude tests that fail due to a broken libc version on Elbrus.
  find_program(DPKG_QUERY "dpkg-query" )
  execute_process(COMMAND "${DPKG_QUERY}" "-f" "\${Version}" "-W" "glibc"
    OUTPUT_VARIABLE LIBC_VERSION
    RESULT_VARIABLE _result_libc)
  if(LIBC_VERSION MATCHES "2.29-25.*")
    list(REMOVE_ITEM cpack_tests
      DEB.DEFAULT_PERMISSIONS
      DEB.DEBUGINFO
      DEB.MINIMAL
      DEB.PER_COMPONENT_FIELDS
      DEB.AUTO_SUFFIXES
      DEB.CUSTOM_NAMES
      DEB.DEB_PACKAGE_VERSION_BACK_COMPATIBILITY
      DEB.PROJECT_META DEB.DEPENDENCIES
      DEB.EXTRA
      DEB.GENERATE_SHLIBS_LDCONFIG
      DEB.LONG_FILENAMES
      DEB.MD5SUMS
      DEB.EMPTY_DIR
      DEB.DEFAULT_PERMISSIONS
      DEB.VERSION
      DEB.TIMESTAMPS
      RPM.PARTIALLY_RELOCATABLE_WARNING
      RPM.PER_COMPONENT_FIELDS
      RPM.USER_FILELIST
      RPM.DIST
      RPM.AUTO_SUFFIXES
      7Z
      7Z_STORE
      7Z_DEFLATE
      7Z_BZ2
      7Z_LZMA
      7Z_LZMA2
      7Z_ZSTD
      7Z_PPMD
      TXZ
      TZST
      TBZ2
      TGZ
      ZIP
      ZIP_STORE
      ZIP_DEFLATE
      ZIP_BZ2
      ZIP_LZMA
      ZIP_LZMA2
      ZIP_ZSTD
      STGZ
      External
      )
    set(CMake_TEST_E2K_BROKEN_LIBC 1)
  endif()
endif()

if(CMake_TEST_LibArchive_VERSION AND CMake_TEST_LibArchive_VERSION VERSION_LESS 3.8.0)
  # Exclude tests, that require libarchive >= 3.8.0
  # if the version of libarchive is less than required
  list(REMOVE_ITEM cpack_tests
    7Z_ZSTD
    ZIP_BZ2
    ZIP_LZMA
    ZIP_LZMA2
    ZIP_ZSTD
  )
endif()

add_RunCMake_test_group(CPack "${cpack_tests}")

if(CMake_TEST_CPACK_APPIMAGE)
  add_RunCMake_test(CPack_AppImage
    -DCMake_TEST_CPACK_APPIMAGE_RUNTIME_FILE=${CMake_TEST_CPACK_APPIMAGE_RUNTIME_FILE}
  )
endif()

if(CMake_TEST_CPACK_DEB)
  add_RunCMake_test(CPack_DEB)
endif()

if(CMake_TEST_CPACK_RPM)
  add_RunCMake_test(CPack_RPM)
endif()

if(CMake_TEST_CPACK_WIX3 OR CMake_TEST_CPACK_WIX4)
  add_RunCMake_test(CPack_WIX
    -DCMake_TEST_CPACK_WIX3=${CMake_TEST_CPACK_WIX3}
    -DCMake_TEST_CPACK_WIX4=${CMake_TEST_CPACK_WIX4}
    )
endif()

if(CMake_TEST_CPACK_NUGET)
  add_RunCMake_test(CPack_NuGet)
endif()

# add a test to make sure symbols are exported from a shared library
# for MSVC compilers CMAKE_WINDOWS_EXPORT_ALL_SYMBOLS property is used
add_RunCMake_test(AutoExportDll
  -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
  -DCMAKE_CXX_COMPILER_ID=${CMAKE_CXX_COMPILER_ID}
  )

add_RunCMake_test(AndroidMK)
add_RunCMake_test(ExportPackageInfo)
add_RunCMake_test(ExportSbom)
add_RunCMake_test(EnvSbom)
add_RunCMake_test(InstallPackageInfo)
add_RunCMake_test(InstallExportsAsPackageInfo)
add_RunCMake_test(InstallSbom)

if(CMake_TEST_ANDROID_NDK OR CMake_TEST_ANDROID_STANDALONE_TOOLCHAIN)
  if(NOT "${CMAKE_GENERATOR}" MATCHES "Make|Ninja|Visual Studio 1[456]")
    message(FATAL_ERROR "Android tests supported only by Makefile, Ninja, and Visual Studio >= 14 generators")
  endif()
  foreach(v IN ITEMS TEST_ANDROID_NDK TEST_ANDROID_STANDALONE_TOOLCHAIN)
    if(CMake_${v})
      string(REPLACE ";" "|" ${v} "${CMake_${v}}")
      list(APPEND Android_ARGS "-D${v}=${${v}}")
    endif()
  endforeach()

  add_RunCMake_test(Android)

  # This test can take a very long time due to lots of combinations.
  # Use a long default timeout and provide an option to customize it.
  if(NOT DEFINED CMake_TEST_ANDROID_TIMEOUT)
    set(CMake_TEST_ANDROID_TIMEOUT 3000)
  endif()
  set_property(TEST RunCMake.Android PROPERTY TIMEOUT ${CMake_TEST_ANDROID_TIMEOUT})
endif()

if(${CMAKE_GENERATOR} MATCHES "Visual Studio")
  add_RunCMake_test(CSharpCustomCommand)
  if(NOT CMAKE_VS_PLATFORM_NAME STREQUAL "ARM64")
    add_RunCMake_test(CSharpReferenceImport)
  endif()
endif()

add_RunCMake_test("CTestCommandExpandLists")

add_RunCMake_test(PrecompileHeaders -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID}
  -DCMAKE_C_SIMULATE_ID=${CMAKE_C_SIMULATE_ID}
  -DCMAKE_C_COMPILER_VERSION=${CMAKE_C_COMPILER_VERSION})
add_RunCMake_test(PrecompileHeaders-Reuse -DCMAKE_C_COMPILER_ID=${CMAKE_C_COMPILER_ID})

# This test can take a long time due to the number of test cases.
# Provide an option to customize it.
if(DEFINED CMake_TEST_PrecompileHeaders_TIMEOUT)
  set_property(TEST RunCMake.PrecompileHeaders PROPERTY TIMEOUT ${CMake_TEST_PrecompileHeaders_TIMEOUT})
endif()

add_RunCMake_test(UnityBuild -DCMake_TEST_OBJC=${CMake_TEST_OBJC} -DCMake_TEST_CUDA=${CMake_TEST_CUDA})
set_property(TEST RunCMake.UnityBuild APPEND
  PROPERTY LABELS "CUDA")

add_RunCMake_test(CMakePresets
  -DPython_EXECUTABLE=${Python_EXECUTABLE}
  -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
  )
if(NOT CMake_TEST_E2K_BROKEN_LIBC)
  add_RunCMake_test(CMakePresetsBuild
    -DPython_EXECUTABLE=${Python_EXECUTABLE}
    -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
    -DCMAKE_SYSTEM_NAME=${CMAKE_SYSTEM_NAME}
    )
  add_RunCMake_test(CMakePresetsTest
    -DPython_EXECUTABLE=${Python_EXECUTABLE}
    -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
    )
  add_RunCMake_test(CMakePresetsPackage
    -DPython_EXECUTABLE=${Python_EXECUTABLE}
    -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
    )
endif()
add_RunCMake_test(CMakePresetsWorkflow
  -DPython_EXECUTABLE=${Python_EXECUTABLE}
  -DCMake_TEST_JSON_SCHEMA=${CMake_TEST_JSON_SCHEMA}
  )

add_RunCMake_test(VerifyHeaderSets -DCMake_TEST_OBJC=${CMake_TEST_OBJC})
add_RunCMake_test(set_tests_properties)

add_RunCMake_test(CMakeListFileName)

if(CMAKE_GENERATOR MATCHES "Make|Ninja")
  add_RunCMake_test(Codegen)
  add_RunCMake_test(TransformDepfile)
endif()

if(WIN32)
  add_RunCMake_test(Win32GenEx)
endif()

if(CMake_TEST_IAR_TOOLCHAINS)
  add_executable(pseudo_icstat pseudo_icstat.c)
  add_RunCMake_test(IAR
    -DCMake_TEST_IAR_TOOLCHAINS=${CMake_TEST_IAR_TOOLCHAINS}
    -DPSEUDO_ICSTAT=$<TARGET_FILE:pseudo_icstat>
  )
  set_property(TEST RunCMake.IAR APPEND PROPERTY LABELS "IAR")
endif()
if(CMake_TEST_TICLANG_TOOLCHAINS)
  # This is necessary to preserve the LIST variable contents given by user.
  string(REPLACE ";" "$<SEMICOLON>" TOOLCHAINS "${CMake_TEST_TICLANG_TOOLCHAINS}")
  add_RunCMake_test(TIClang "-DCMake_TEST_TICLANG_TOOLCHAINS=${TOOLCHAINS}")
  set_property(TEST RunCMake.TIClang APPEND PROPERTY LABELS "TIClang")
endif()
if(CMake_TEST_Diab_TOOLCHAINS)
  add_RunCMake_test(Diab -DCMake_TEST_Diab_TOOLCHAINS=${CMake_TEST_Diab_TOOLCHAINS})
  set_property(TEST RunCMake.Diab APPEND PROPERTY LABELS "Diab")
endif()
if (CMake_TEST_Renesas_TOOLCHAINS)
  add_RunCMake_test(Renesas -DCMake_TEST_Renesas_TOOLCHAINS=${CMake_TEST_Renesas_TOOLCHAINS})
  set_property(TEST RunCMake.Renesas APPEND PROPERTY LABELS "Renesas")
endif()
if(CMake_TEST_Emscripten_TOOLCHAINS)
  add_RunCMake_test(Emscripten -DCMake_TEST_Emscripten_TOOLCHAINS=${CMake_TEST_Emscripten_TOOLCHAINS}
                               -DCMake_TEST_Emscripten_NODE=${CMake_TEST_Emscripten_NODE})
  set_property(TEST RunCMake.Emscripten APPEND PROPERTY LABELS "Emscripten")
endif()

add_RunCMake_test(SharedLibraryDefines
  -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
)
set_property(TEST RunCMake.SharedLibraryDefines APPEND PROPERTY LABELS "CUDA")

add_RunCMake_test(MsvcCharsetDefines
  -DCMake_TEST_CUDA=${CMake_TEST_CUDA}
)
set_property(TEST RunCMake.MsvcCharsetDefines APPEND PROPERTY LABELS "CUDA")

add_RunCMake_test(cmake-E-bin2c -DCMake_TEST_BIN2C_LARGE_FILE=${CMake_TEST_BIN2C_LARGE_FILE})
if(CMake_TEST_BIN2C_LARGE_FILE)
  set_property(TEST RunCMake.cmake-E-bin2c PROPERTY TIMEOUT ${CMAKE_LONG_TEST_TIMEOUT})
endif()
