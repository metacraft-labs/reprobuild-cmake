# Protects: in a multi-config tree with cross-config builds, each argument
# of a custom command that names an executable target runs that target's
# artifact for the config the argument's generator expressions were
# evaluated for, as Ninja Multi-Config runs it. A command that names one
# target for both configs in two arguments,
#
#   COMMAND tool $<TARGET_FILE:gen> $<COMMAND_CONFIG:$<TARGET_FILE:gen>>
#
# run for the Debug output config from the Release command config, runs
# `tool <bin>/Debug/gen <bin>/Release/gen` under Ninja Multi-Config: the
# first argument is evaluated for the output config, the second for the
# command config.
#
# CMake resolves an executable target to its location without a config
# directory under this generator, and the generator rewrites each such
# location to the `<config>/` artifact it links. The config each location
# is rewritten for must come from the argument it was evaluated in; a
# record kept per custom command (which configs the command used the target
# for) cannot tell the two arguments apart, because both configs'
# unprefixed paths are the same string.
#
# The reference is Ninja Multi-Config itself: the test generates the same
# project with `-G "Ninja Multi-Config"` and with `-G Reprobuild`
# (CMAKE_CROSS_CONFIGS=all in both), reads the argv of the Debug-from-Release
# command from each (Ninja's build statement, in the command config's
# `CMakeFiles/impl-<config>.ninja`, and the provider's inline-exec action in
# reprobuild.nim), and compares, argument
# by argument, the config directory of each path to `gen`.
#
# Control: `COMMAND gen $<TARGET_FILE:gen>` (the target as argv[0] and in
# an argument) is generated the same way and must match Ninja too, so a red
# result on the first command cannot come from reading the two generators'
# output differently.
#
# Nothing is mocked. Only generation is exercised: the provider's
# inline-exec argv is what the engine launches, and no build is run, so no
# `repro` is needed (REPROBUILD_REPRO is unset, which also keeps the
# configure from priming the provider with one). CMake's compiler checks run
# their try_compile through the native make this test requires on PATH.
cmake_minimum_required(VERSION 3.29)
foreach(required IN ITEMS TEST_CMAKE TEST_BINARY_ROOT TEST_C_COMPILER)
  if(NOT DEFINED ${required})
    message(FATAL_ERROR "${required} is required")
  endif()
endforeach()
file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
set(source "${TEST_BINARY_ROOT}/src")
file(MAKE_DIRECTORY "${source}")

find_program(test_ninja NAMES ninja ninja-build REQUIRED)
find_program(test_make NAMES make gmake REQUIRED)
set(tool_env "${CMAKE_COMMAND}" -E env --unset=REPROBUILD_REPRO)

# `both` names gen in two arguments, once per config; `control` names it
# as argv[0] (command config) and in an argument (output config). Each
# output is per output config, as a cross-config command's must be, and
# each command carries the (command, output) config pair as a literal
# argument so its Debug-from-Release instance can be found in either
# generator's output.
file(WRITE "${source}/CMakeLists.txt" [=[
cmake_minimum_required(VERSION 3.29)
project(PerArgumentConfig C)
add_executable(gen gen.c)
foreach(name IN ITEMS both control)
  foreach(cfg IN ITEMS Debug Release)
    set_source_files_properties("${CMAKE_CURRENT_BINARY_DIR}/${cfg}/${name}.txt"
      PROPERTIES GENERATED 1)
  endforeach()
endforeach()
add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/both.txt"
  COMMAND "${CMAKE_COMMAND}" -E echo
    "pair=$<COMMAND_CONFIG:$<CONFIG>>-$<OUTPUT_CONFIG:$<CONFIG>>"
    "$<TARGET_FILE:gen>" "$<COMMAND_CONFIG:$<TARGET_FILE:gen>>"
  VERBATIM)
add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/control.txt"
  COMMAND gen
    "pair=$<COMMAND_CONFIG:$<CONFIG>>-$<OUTPUT_CONFIG:$<CONFIG>>"
    "$<TARGET_FILE:gen>"
  VERBATIM)
add_library(uses STATIC EXCLUDE_FROM_ALL lib.c
  "$<$<CONFIG:Debug>:${CMAKE_CURRENT_BINARY_DIR}/Debug/both.txt>"
  "$<$<CONFIG:Release>:${CMAKE_CURRENT_BINARY_DIR}/Release/both.txt>"
  "$<$<CONFIG:Debug>:${CMAKE_CURRENT_BINARY_DIR}/Debug/control.txt>"
  "$<$<CONFIG:Release>:${CMAKE_CURRENT_BINARY_DIR}/Release/control.txt>")
]=])
file(WRITE "${source}/gen.c" "int main(void) { return 0; }\n")
file(WRITE "${source}/lib.c" "int lib_value(void) { return 0; }\n")

function(configure generator binary)
  file(REMOVE_RECURSE "${binary}")
  execute_process(COMMAND ${tool_env} "${TEST_CMAKE}" -S "${source}" -B "${binary}"
    -G "${generator}" "-DCMAKE_C_COMPILER=${TEST_C_COMPILER}"
    "-DCMAKE_CONFIGURATION_TYPES=Debug;Release"
    -DCMAKE_DEFAULT_BUILD_TYPE=Release -DCMAKE_CROSS_CONFIGS=all
    ${ARGN}
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "The ${generator} configure failed (${result}):\n${out}\n${err}")
  endif()
endfunction()

# The config directory of each path to gen in `text`, in order, as a list
# (`<binary>/Debug/gen` gives `Debug`). A path is whole only when nothing
# that continues a path follows it.
function(gen_configs text binary out_var)
  string(REGEX REPLACE "([][+.*()^$?|\\\\])" "\\\\\\1" binary_re "${binary}")
  string(REGEX MATCHALL "${binary_re}/(Debug|Release)/gen([^A-Za-z0-9_./+~-]|$)" uses "${text}")
  set(configs)
  foreach(use IN LISTS uses)
    string(REGEX MATCH "/(Debug|Release)/gen" _ "${use}")
    list(APPEND configs "${CMAKE_MATCH_1}")
  endforeach()
  set(${out_var} "${configs}" PARENT_SCOPE)
endfunction()

set(ninja_binary "${TEST_BINARY_ROOT}/ninja")
configure("Ninja Multi-Config" "${ninja_binary}" "-DCMAKE_MAKE_PROGRAM=${test_ninja}")
set(repro_binary "${TEST_BINARY_ROOT}/reprobuild")
configure("Reprobuild" "${repro_binary}" "-DCMAKE_MAKE_PROGRAM=${test_make}")

file(GLOB ninja_files "${ninja_binary}/build-*.ninja" "${ninja_binary}/CMakeFiles/impl-*.ninja")
set(ninja_text)
foreach(ninja_file IN LISTS ninja_files)
  file(READ "${ninja_file}" content)
  string(APPEND ninja_text "${content}\n")
endforeach()
file(READ "${repro_binary}/reprobuild.nim" provider)

# The argv of the Debug-from-Release instance of `name`: Ninja's COMMAND
# line, and the provider's inline-exec argv.
function(debug_from_release name ninja_out repro_out)
  string(REGEX MATCHALL "\n  COMMAND = [^\n]*pair=Release-Debug[^\n]*" ninja_commands "${ninja_text}")
  set(ninja_command)
  foreach(command IN LISTS ninja_commands)
    # Only `both` runs `cmake -E echo`; `control` runs gen.
    set(is_echo FALSE)
    if(command MATCHES " -E echo ")
      set(is_echo TRUE)
    endif()
    if((is_echo AND name STREQUAL "both") OR
       (NOT is_echo AND name STREQUAL "control"))
      list(APPEND ninja_command "${command}")
    endif()
  endforeach()
  string(REGEX MATCHALL "buildAction\\(\"[^\"]*Debug_${name}\\.txt-Debug-from-Release\", inlineExecCall\\(@\\[[^]]*\\]" repro_actions "${provider}")
  list(LENGTH ninja_command n_ninja)
  list(LENGTH repro_actions n_repro)
  if(NOT n_ninja EQUAL 1 OR NOT n_repro EQUAL 1)
    message(FATAL_ERROR "Setup: expected one Debug-from-Release command for ${name} from each generator; Ninja gave ${n_ninja}, Reprobuild ${n_repro}.\nNinja: ${ninja_command}\nReprobuild: ${repro_actions}")
  endif()
  set(${ninja_out} "${ninja_command}" PARENT_SCOPE)
  set(${repro_out} "${repro_actions}" PARENT_SCOPE)
endfunction()

# Both commands are checked before any verdict: the control first, so a
# mismatch in it reports a reading problem, not the property.
foreach(name IN ITEMS control both)
  debug_from_release(${name} ninja_command repro_action)
  gen_configs("${ninja_command}" "${ninja_binary}" ninja_configs_${name})
  gen_configs("${repro_action}" "${repro_binary}" repro_configs_${name})
  list(LENGTH ninja_configs_${name} n)
  if(NOT n EQUAL 2)
    message(FATAL_ERROR "Setup: Ninja Multi-Config's ${name} command names gen ${n} times, not 2:\n${ninja_command}")
  endif()
  set(ninja_command_${name} "${ninja_command}")
  set(repro_action_${name} "${repro_action}")
endforeach()

if(NOT repro_configs_control STREQUAL ninja_configs_control)
  message(FATAL_ERROR "Control: the Debug-from-Release `gen $<TARGET_FILE:gen>` command names gen for configs [${repro_configs_control}] under Reprobuild, [${ninja_configs_control}] under Ninja Multi-Config.\n  Ninja:${ninja_command_control}\n  Reprobuild: ${repro_action_control}")
endif()
message(STATUS "Control: `gen $<TARGET_FILE:gen>` runs gen for configs [${repro_configs_control}] under Reprobuild, as under Ninja Multi-Config.")

if(NOT repro_configs_both STREQUAL ninja_configs_both)
  message(FATAL_ERROR "The Debug-from-Release command naming gen in two arguments, `$<TARGET_FILE:gen>` and `$<COMMAND_CONFIG:$<TARGET_FILE:gen>>`, runs gen for configs [${repro_configs_both}] under Reprobuild; Ninja Multi-Config runs [${ninja_configs_both}].\n  Ninja:${ninja_command_both}\n  Reprobuild: ${repro_action_both}")
endif()
message(STATUS "Each argument naming gen runs the config it was evaluated for: [${repro_configs_both}], control [${repro_configs_control}].")
