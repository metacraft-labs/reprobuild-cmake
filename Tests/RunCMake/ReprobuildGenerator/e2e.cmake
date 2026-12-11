# The msvc_import_library_metadata case forces MSVC-ABI Clang's identity (and
# names librarian paths that need not exist) solely to inspect the Windows link
# metadata the generator emits, on any host. Nothing is linked in that case;
# msvc_import_library_build links for real with MSVC link.exe on Windows, and
# msvc_import_library_cache links for real with lld-link (told to write no
# import library, as link.exe does for an image without exports) and checks
# that a cache hit restores the import library the link step created.
cmake_minimum_required(VERSION 3.10)

foreach(var IN ITEMS CMAKE_COMMAND TEST_MODE TEST_BINARY_ROOT TEST_C_COMPILER)
  if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
    message(FATAL_ERROR "${var} is required")
  endif()
endforeach()

function(write_c_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/include")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "add_executable(hello main.c)\n"
    "target_compile_definitions(hello PRIVATE MSG=\"hello-m2\")\n"
    "target_include_directories(hello PRIVATE include)\n"
    "target_compile_options(hello PRIVATE -Wall)\n"
    "target_link_options(hello PRIVATE \"$<$<PLATFORM_ID:Darwin>:-Wl,-dead_strip>\" \"$<$<PLATFORM_ID:Linux>:-Wl,--as-needed>\")\n")
  file(WRITE "${source_dir}/include/config.h" "#define HELLO_STATUS 0\n")
  file(WRITE "${source_dir}/main.c"
    "#include <stdio.h>\n"
    "#include \"config.h\"\n"
    "#ifndef MSG\n"
    "#  define MSG \"missing\"\n"
    "#endif\n"
    "int main(void) { puts(MSG); return HELLO_STATUS; }\n")
endfunction()

function(write_cxx_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} CXX)\n"
    "add_executable(hello main.cxx)\n")
  file(WRITE "${source_dir}/main.cxx" "int main() { return 0; }\n")
endfunction()

function(write_hyphen_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/src-dir")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "add_executable(my-tool src-dir/main.tool.c)\n"
    "target_compile_definitions(my-tool PRIVATE MSG=\"hyphen-m2\")\n")
  file(WRITE "${source_dir}/src-dir/main.tool.c"
    "#include <stdio.h>\n"
    "#ifndef MSG\n"
    "#  define MSG \"missing\"\n"
    "#endif\n"
    "int main(void) { puts(MSG); return 0; }\n")
endfunction()

function(write_source_flags_subdir_link_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/libdir")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_subdirectory(libdir)\n"
    "add_executable(app main.c)\n"
    "target_link_libraries(app PRIVATE nested)\n")
  file(WRITE "${source_dir}/libdir/CMakeLists.txt"
    "add_library(nested STATIC nested.c)\n"
    "set_source_files_properties(nested.c PROPERTIES COMPILE_FLAGS \"-DSOURCE_COMPILE_FLAGS=1\" COMPILE_OPTIONS \"-DSOURCE_COMPILE_OPTION=1\")\n")
  file(WRITE "${source_dir}/libdir/nested.c"
    "#ifndef SOURCE_COMPILE_FLAGS\n"
    "#  error SOURCE_COMPILE_FLAGS missing\n"
    "#endif\n"
    "#ifndef SOURCE_COMPILE_OPTION\n"
    "#  error SOURCE_COMPILE_OPTION missing\n"
    "#endif\n"
    "int nested_value(void) { return 42; }\n")
  file(WRITE "${source_dir}/main.c"
    "int nested_value(void);\n"
    "int main(void) { return nested_value() == 42 ? 0 : 1; }\n")
endfunction()

# A project whose configure exercises the try_compile sources the generator
# may move to the store's canonical-source directory: the compiler ABI probe
# (a ${CMAKE_ROOT}/Modules source that includes a header beside it), a
# self-contained check_include_file probe, and two user probes that include a
# file from their own directory -- one written into the try_compile scratch
# dir (try_compile takes only compilable sources there, so the included file
# is a .c that defines nothing), one in the project's source tree. Every probe must compile exactly as
# it would under any other generator.
function(write_trycompile_source_staging_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/probe")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.25)\n"
    "project(${project_name} C)\n")
  file(APPEND "${source_dir}/CMakeLists.txt" [=[
include(CheckIncludeFile)
check_include_file(stddef.h STAGING_HAVE_STDDEF_H)
try_compile(STAGING_SCRATCH_SIBLING_OK
  SOURCE_FROM_CONTENT staging_sibling_value.c "#define STAGING_SIBLING_VALUE 0\n"
  SOURCE_FROM_CONTENT staging_sibling.c "#include \"staging_sibling_value.c\"\nint main(void) { return STAGING_SIBLING_VALUE; }\n"
  OUTPUT_VARIABLE STAGING_SCRATCH_SIBLING_LOG)
try_compile(STAGING_SOURCE_DIR_SIBLING_OK
  SOURCES "${CMAKE_CURRENT_SOURCE_DIR}/probe/staging_outside.c"
  OUTPUT_VARIABLE STAGING_SOURCE_DIR_SIBLING_LOG)
file(WRITE "${CMAKE_BINARY_DIR}/staging-results.txt"
  "C_ABI_COMPILED=${CMAKE_C_ABI_COMPILED}\n"
  "C_SIZEOF_DATA_PTR=${CMAKE_C_SIZEOF_DATA_PTR}\n"
  "SIZEOF_VOID_P=${CMAKE_SIZEOF_VOID_P}\n"
  "HAVE_STDDEF_H=${STAGING_HAVE_STDDEF_H}\n"
  "SCRATCH_SIBLING_OK=${STAGING_SCRATCH_SIBLING_OK}\n"
  "SOURCE_DIR_SIBLING_OK=${STAGING_SOURCE_DIR_SIBLING_OK}\n")
file(WRITE "${CMAKE_BINARY_DIR}/staging-logs.txt"
  "${STAGING_SCRATCH_SIBLING_LOG}\n----\n${STAGING_SOURCE_DIR_SIBLING_LOG}\n")
add_executable(hello main.c)
]=])
  file(WRITE "${source_dir}/probe/staging_outside.h"
    "#define STAGING_OUTSIDE_VALUE 0\n")
  file(WRITE "${source_dir}/probe/staging_outside.c"
    "#include \"staging_outside.h\"\n"
    "int main(void) { return STAGING_OUTSIDE_VALUE; }\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

# A project that records what CMake learned from its try_compiles' build
# output: the C implicit include/link directories and libraries (parsed from
# the ABI probe's compiler `-v` output), and the OUTPUT_VARIABLE of a
# succeeding try_compile whose source makes the compiler print a message.
function(write_trycompile_compiler_output_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.25)\n"
    "project(${project_name} C)\n")
  file(APPEND "${source_dir}/CMakeLists.txt" [=[
try_compile(OUTPUT_PROBE_OK
  SOURCE_FROM_CONTENT output_probe.c
    "#pragma message(\"reprobuild-trycompile-output-marker\")\nint main(void) { return 0; }\n"
  OUTPUT_VARIABLE OUTPUT_PROBE_LOG)
file(WRITE "${CMAKE_BINARY_DIR}/implicit-results.cmake"
  "set(RESULT_C_COMPILER_ID [==[${CMAKE_C_COMPILER_ID}]==])\n"
  "set(RESULT_C_SIMULATE_ID [==[${CMAKE_C_SIMULATE_ID}]==])\n"
  "set(RESULT_IMPLICIT_INCLUDE_DIRECTORIES [==[${CMAKE_C_IMPLICIT_INCLUDE_DIRECTORIES}]==])\n"
  "set(RESULT_IMPLICIT_LINK_DIRECTORIES [==[${CMAKE_C_IMPLICIT_LINK_DIRECTORIES}]==])\n"
  "set(RESULT_IMPLICIT_LINK_LIBRARIES [==[${CMAKE_C_IMPLICIT_LINK_LIBRARIES}]==])\n"
  "set(RESULT_OUTPUT_PROBE_OK [==[${OUTPUT_PROBE_OK}]==])\n"
  "set(RESULT_OUTPUT_PROBE_LOG [==[${OUTPUT_PROBE_LOG}]==])\n")
add_executable(hello main.c)
]=])
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

# Sets the environment's PATH to the current PATH with no native make
# program on it, so a configure builds its try_compile projects with
# `repro build` and not with make.
#
# Off Windows the generator hands a try_compile build to the first `gmake`,
# `make` or `smake` it finds on PATH (`ReprobuildFindNativeMakeOnPath` in
# Source/cmGlobalReprobuildGenerator.cxx); only where it finds none does the
# probe go through `repro`. A Nix dev shell gives gnumake its own bin
# directory, but a distribution's /usr/bin holds make next to the compiler
# driver, the binutils and the shell, so dropping a PATH entry that holds a
# make would take those with it. Such an entry is replaced instead by a
# directory under `scratch_dir` of symbolic links to everything in it except
# the make programs. Windows has no delegation, and PATH is left alone there.
#
# The caller restores PATH from `saved_path_var` when it is done.
function(set_path_without_native_make scratch_dir saved_path_var)
  set(${saved_path_var} "$ENV{PATH}" PARENT_SCOPE)
  if(WIN32)
    return()
  endif()
  set(make_names gmake make smake)
  set(shadow_root "${scratch_dir}/path-without-make")
  file(REMOVE_RECURSE "${shadow_root}")
  string(REPLACE ":" ";" path_entries "$ENV{PATH}")
  set(kept_entries)
  set(index 0)
  foreach(entry IN LISTS path_entries)
    set(holds_make FALSE)
    foreach(name IN LISTS make_names)
      if(EXISTS "${entry}/${name}" AND NOT IS_DIRECTORY "${entry}/${name}")
        set(holds_make TRUE)
      endif()
    endforeach()
    if(NOT holds_make)
      list(APPEND kept_entries "${entry}")
    else()
      math(EXPR index "${index} + 1")
      set(shadow "${shadow_root}/${index}")
      file(MAKE_DIRECTORY "${shadow}")
      file(GLOB entry_files LIST_DIRECTORIES true RELATIVE "${entry}" "${entry}/*")
      foreach(name IN LISTS entry_files)
        if(NOT name IN_LIST make_names)
          file(CREATE_LINK "${entry}/${name}" "${shadow}/${name}" SYMBOLIC)
        endif()
      endforeach()
      list(APPEND kept_entries "${shadow}")
    endif()
  endforeach()
  string(JOIN ":" kept_path ${kept_entries})
  set(ENV{PATH} "${kept_path}")
  # The generator's own search is a plain PATH lookup; so is this one.
  find_program(path_native_make NAMES ${make_names} NO_CACHE
    NO_CMAKE_PATH NO_CMAKE_ENVIRONMENT_PATH NO_CMAKE_SYSTEM_PATH)
  if(path_native_make)
    message(FATAL_ERROR "a native make is still on PATH: ${path_native_make}")
  endif()
endfunction()

# The directories a GNU-style C driver searches for `#include <...>`, as it
# reports them itself under `-v`, normalized the way CMake normalizes its
# implicit include directories.
function(compiler_reported_include_dirs compiler scratch_dir out_var)
  file(WRITE "${scratch_dir}/empty.c" "")
  execute_process(
    COMMAND "${compiler}" -v -E "${scratch_dir}/empty.c"
    WORKING_DIRECTORY "${scratch_dir}"
    OUTPUT_QUIET
    ERROR_VARIABLE verbose
    RESULT_VARIABLE result)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "`${compiler} -v -E` failed (${result}):\n${verbose}")
  endif()
  string(REGEX REPLACE "\r?\n" ";" lines "${verbose}")
  set(dirs "")
  set(in_list FALSE)
  foreach(line IN LISTS lines)
    if(line MATCHES "^#include <\\.\\.\\.> search starts here:")
      set(in_list TRUE)
    elseif(line MATCHES "^End of search list\\.")
      set(in_list FALSE)
    elseif(in_list AND line MATCHES "^ (.*[^ ])")
      set(dir "${CMAKE_MATCH_1}")
      # macOS marks framework directories; they are not include dirs.
      if(NOT dir MATCHES " \\(framework directory\\)$")
        file(TO_CMAKE_PATH "${dir}" dir)
        get_filename_component(dir "${dir}" ABSOLUTE)
        list(APPEND dirs "${dir}")
      endif()
    endif()
  endforeach()
  set(${out_var} "${dirs}" PARENT_SCOPE)
endfunction()

function(run_configure source_dir binary_dir expect_success expected_error)
  file(REMOVE_RECURSE "${binary_dir}")
  # `REPROBUILD_REPRO` PINS THE CLI TO THE WORKSPACE BUILD, and it has to
  # be set here and not only in `run_build` below.
  #
  # A Reprobuild configure primes the provider by invoking the CLI
  # itself, and `ReprobuildFindCliOnPath()` falls back to whatever
  # `repro` is first on `$PATH` when the variable is unset. On a
  # developer machine with an INSTALLED reprobuild that is the installed
  # one, so the generator under test was paired with a CLI from some
  # other release.
  #
  # MEASURED, and the reason this is no longer left implicit: with the
  # `trycompile.rbsz` envelope at v4 and `~/.nix-profile/bin/repro`
  # shipping a v3 reader, `response_file_identity` failed at configure
  # with `repro-cmake-trycompile-provider: unsupported trycompile.rbsz
  # version: 4`. That is the envelope's version gate working exactly as
  # specified — a reader must refuse an envelope it cannot fully see —
  # reported as a test failure of the generator. Every other helper in
  # this file already passed the variable; this one did not.
  set(configure_env)
  if(DEFINED TEST_REPROBUILD_REPRO AND
     NOT "${TEST_REPROBUILD_REPRO}" STREQUAL "")
    set(configure_env
      "${CMAKE_COMMAND}" -E env "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}")
  endif()
  set(command
    ${configure_env}
    "${CMAKE_COMMAND}"
    -S "${source_dir}"
    -B "${binary_dir}"
    -G Reprobuild
    "-DCMAKE_C_COMPILER=${TEST_C_COMPILER}")
  if(DEFINED TEST_CXX_COMPILER AND NOT "${TEST_CXX_COMPILER}" STREQUAL "")
    list(APPEND command "-DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}")
  endif()
  foreach(arg IN LISTS ARGN)
    string(REPLACE ";" "\\;" escaped_arg "${arg}")
    list(APPEND command "${escaped_arg}")
  endforeach()
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)

  if(expect_success)
    if(NOT result EQUAL 0)
      message(FATAL_ERROR
        "Reprobuild configure failed unexpectedly.\n"
        "Command: ${command}\n"
        "stdout:\n${stdout}\n"
        "stderr:\n${stderr}")
    endif()
  else()
    if(result EQUAL 0)
      message(FATAL_ERROR
        "Reprobuild configure succeeded unexpectedly.\n"
        "Command: ${command}\n"
        "stdout:\n${stdout}\n"
        "stderr:\n${stderr}")
    endif()
    string(FIND "${stderr}" "${expected_error}" found_error)
    if(found_error EQUAL -1)
      message(FATAL_ERROR
        "Reprobuild configure error did not contain '${expected_error}'.\n"
        "stdout:\n${stdout}\n"
        "stderr:\n${stderr}")
    endif()
  endif()
endfunction()

function(check_provider_metadata binary_dir source_dir)
  set(provider_dir "${binary_dir}/CMakeFiles/reprobuild")
  set(metadata_file "${provider_dir}/provider.meta")
  set(launcher_state_file "${provider_dir}/launcher-state.txt")
  set(provider_file "${binary_dir}/reprobuild.nim")
  set(compile_commands "${binary_dir}/compile_commands.json")
  foreach(path IN ITEMS "${provider_dir}" "${metadata_file}" "${launcher_state_file}" "${provider_file}" "${compile_commands}")
    if(NOT EXISTS "${path}")
      message(FATAL_ERROR "Missing Reprobuild generated file: ${path}")
    endif()
  endforeach()

  file(READ "${metadata_file}" metadata)
  foreach(expected IN ITEMS
      "generator=Reprobuild"
      "provider_version=3"
      "m2_action_state=generated"
      "m3_action_state=generated"
      "source_dir=${source_dir}"
      "binary_dir=${binary_dir}"
      "cmake_regeneration=enabled"
      "cmake_regeneration_suppressed=false"
      "cmake_regeneration_check_file=CMakeFiles/Makefile.cmake"
      "cmake_regeneration_provider_file=${binary_dir}/reprobuild.nim"
      "cmake_regeneration_provider_state=${provider_dir}/provider.last"
      "default_target=all"
      "targets=all,default,hello")
    string(FIND "${metadata}" "${expected}" found)
    if(found EQUAL -1)
      message(FATAL_ERROR
        "Provider metadata missing '${expected}'.\n"
        "metadata:\n${metadata}")
    endif()
  endforeach()

  file(READ "${provider_file}" provider)
  foreach(expected IN ITEMS
      "buildAction(\"compile-hello"
      "buildAction(\"link-hello"
      "makeDepfilePolicy("
      # Assert the depfile-less branch's policy BY NAME. Every action
      # without a depfile must ask the engine to MONITOR it; the
      # generator must never emit a "trust the declared inputs and mark
      # the action complete" policy. Naming the identifier here means a
      # future removal or rename in reprobuild breaks this test rather
      # than a developer's build: that is exactly how
      # `declaredOnlyDependencyPolicy` -- deleted upstream as an
      # unapproved soundness hole -- survived here undetected.
      "dependencyPolicy = automaticMonitorPolicy()"
      "target(\"hello\""
      "aggregate(\"all\""
      "exportTarget(\"default\", allTarget)"
      "defaultTarget(allTarget)")
    string(FIND "${provider}" "${expected}" found)
    if(found EQUAL -1)
      message(FATAL_ERROR
        "Generated provider missing '${expected}'.\n"
        "provider:\n${provider}")
    endif()
  endforeach()

  # Complete-on-declared-inputs policies are REMOVED from reprobuild and
  # must not reappear in generated output. An action with no monitorable
  # evidence declares a depfile or is marked non-cacheable; it is never
  # completed on its statically declared inputs.
  foreach(forbidden IN ITEMS
      "declaredOnlyDependencyPolicy"
      "trustedDeclaredInputsPolicy")
    string(FIND "${provider}" "${forbidden}" found)
    if(NOT found EQUAL -1)
      message(FATAL_ERROR
        "Generated provider emits removed policy '${forbidden}'.\n"
        "provider:\n${provider}")
    endif()
  endforeach()

  file(READ "${compile_commands}" commands_json)
  foreach(expected IN ITEMS
      "\"file\": \"${source_dir}/main.c\""
      "-DMSG=\\\"hello-m2\\\""
      "-I${source_dir}/include")
    string(FIND "${commands_json}" "${expected}" found)
    if(found EQUAL -1)
      message(FATAL_ERROR
        "compile_commands.json missing '${expected}'.\n"
        "compile_commands:\n${commands_json}")
    endif()
  endforeach()
endfunction()

function(check_hyphen_provider_metadata binary_dir source_dir)
  set(metadata_file "${binary_dir}/CMakeFiles/reprobuild/provider.meta")
  set(provider_file "${binary_dir}/reprobuild.nim")
  foreach(path IN ITEMS "${metadata_file}" "${provider_file}")
    if(NOT EXISTS "${path}")
      message(FATAL_ERROR "Missing Reprobuild generated file: ${path}")
    endif()
  endforeach()

  file(READ "${metadata_file}" metadata)
  assert_contains("${metadata}" "targets=all,default,my-tool" "hyphen metadata")

  file(READ "${provider_file}" provider)
  foreach(expected IN ITEMS
      "buildAction(\"compile-my-tool"
      "buildAction(\"link-my-tool"
      "target(\"my-tool\"")
    assert_contains("${provider}" "${expected}" "hyphen provider")
  endforeach()
  if(provider MATCHES "let [A-Za-z0-9_]*[-.]")
    message(FATAL_ERROR
      "Generated provider contains an invalid Nim let identifier.\n"
      "provider:\n${provider}")
  endif()
endfunction()

function(require_tool path label)
  if(NOT EXISTS "${path}")
    message(FATAL_ERROR "Missing ${label}: ${path}")
  endif()
endfunction()

# The longest Unix socket path every supported host can bind: `sun_path` is
# 108 bytes on Linux and 104 on macOS and the BSDs, and both counts include
# the terminating NUL (unix(7); macOS <sys/un.h>). A longer path fails in
# runquotad's `bindUnix` with `socket path too long`.
set(REPROBUILD_E2E_SOCKET_PATH_MAX 103)

# Creates the private directory a test daemon's socket lives in, and returns
# it with the socket path inside it.
#
# runquotad binds an explicit `--socket` only when the socket's directory is
# owned by the daemon's uid with mode 0700, and refuses a shared directory
# such as a root-owned, mode-1777 `/tmp` (runquota
# docs/book-isonim/content/reference/troubleshooting.md, "refusing a path
# owned by uid"). So the socket never goes straight into a shared directory:
# `mktemp -d` makes a fresh directory with mode 0700 regardless of umask
# (POSIX mktemp; coreutils and BSD mktemp both document it), and the socket
# goes in that. A fresh directory per daemon also means two tests, or two
# daemons in one test, never share or delete each other's socket.
#
# The base directory is the first of $XDG_RUNTIME_DIR, $TMPDIR and the
# fallback (`/tmp` unless TEST_RUNQUOTA_SOCKET_FALLBACK_DIR names another)
# that exists and leaves the socket path short enough to bind. A
# $XDG_RUNTIME_DIR is short and private by construction (XDG Base Directory
# Specification), while a $TMPDIR may be long enough to overflow `sun_path`;
# that is why the length is checked per candidate, before anything is
# created, rather than after the daemon has failed to bind.
function(make_runquota_socket_dir dir_var socket_var)
  set(candidates "")
  foreach(var IN ITEMS XDG_RUNTIME_DIR TMPDIR)
    if(DEFINED ENV{${var}} AND NOT "$ENV{${var}}" STREQUAL "")
      list(APPEND candidates "$ENV{${var}}")
    endif()
  endforeach()
  if(DEFINED TEST_RUNQUOTA_SOCKET_FALLBACK_DIR AND NOT "${TEST_RUNQUOTA_SOCKET_FALLBACK_DIR}" STREQUAL "")
    list(APPEND candidates "${TEST_RUNQUOTA_SOCKET_FALLBACK_DIR}")
  else()
    list(APPEND candidates "/tmp")
  endif()
  # `mktemp` replaces the six X's, so the predicted length is exact.
  set(dir_template "rq.XXXXXX")
  set(socket_name "rq.sock")
  set(rejected "")
  foreach(base IN LISTS candidates)
    string(REGEX REPLACE "(.)/+$" "\\1" base "${base}")
    # runquotad refuses a relative `--socket` for a private daemon, and a
    # relative path would also mean something else in the build's cwd.
    if(NOT IS_ABSOLUTE "${base}")
      string(APPEND rejected "\n  ${base}: not an absolute path")
      continue()
    endif()
    if(NOT IS_DIRECTORY "${base}")
      string(APPEND rejected "\n  ${base}: not a directory")
      continue()
    endif()
    string(LENGTH "${base}/${dir_template}/${socket_name}" socket_length)
    if(socket_length GREATER REPROBUILD_E2E_SOCKET_PATH_MAX)
      string(APPEND rejected
        "\n  ${base}: the socket path would be ${socket_length} bytes, "
        "longer than the ${REPROBUILD_E2E_SOCKET_PATH_MAX} a Unix socket can bind")
      continue()
    endif()
    execute_process(
      COMMAND mktemp -d "${base}/${dir_template}"
      OUTPUT_VARIABLE dir
      ERROR_VARIABLE mktemp_error
      RESULT_VARIABLE mktemp_result
      OUTPUT_STRIP_TRAILING_WHITESPACE
      ERROR_STRIP_TRAILING_WHITESPACE
      ENCODING UTF8)
    if(mktemp_result EQUAL 0 AND IS_DIRECTORY "${dir}")
      set(${dir_var} "${dir}" PARENT_SCOPE)
      set(${socket_var} "${dir}/${socket_name}" PARENT_SCOPE)
      return()
    endif()
    string(APPEND rejected "\n  ${base}: mktemp -d failed (${mktemp_result}): ${mktemp_error}")
  endforeach()
  message(FATAL_ERROR
    "Cannot place the runquotad socket: it needs a fresh mode-0700 directory "
    "under $XDG_RUNTIME_DIR, $TMPDIR or the fallback, with a socket path of at "
    "most ${REPROBUILD_E2E_SOCKET_PATH_MAX} bytes, and every candidate was "
    "rejected:${rejected}\n"
    "Set XDG_RUNTIME_DIR or TMPDIR to a short directory you own.")
endfunction()

# Starts runquotad on a socket in a private directory of its own (see
# make_runquota_socket_dir) and returns the socket and the daemon's pid. The
# daemon's log goes to `<root>/runquotad.log`. stop_runquota stops the daemon
# and removes the directory.
function(start_runquota root socket_var pid_var)
  foreach(var IN ITEMS TEST_RUNQUOTAD)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for M2 build gates")
    endif()
  endforeach()
  require_tool("${TEST_RUNQUOTAD}" "runquotad")
  make_runquota_socket_dir(socket_dir socket)
  set(log "${root}/runquotad.log")
  file(MAKE_DIRECTORY "${root}")
  string(REPLACE ";" " " extra_args "${ARGN}")
  execute_process(
    COMMAND /bin/sh -c "\"${TEST_RUNQUOTAD}\" --socket \"${socket}\" ${extra_args} > \"${log}\" 2>&1 & echo $!"
    OUTPUT_VARIABLE pid
    ERROR_VARIABLE daemon_error
    RESULT_VARIABLE daemon_result
    OUTPUT_STRIP_TRAILING_WHITESPACE
    ENCODING UTF8)
  if(NOT daemon_result EQUAL 0 OR "${pid}" STREQUAL "")
    file(REMOVE_RECURSE "${socket_dir}")
    message(FATAL_ERROR "Could not start runquotad.\n${daemon_error}")
  endif()
  foreach(_i RANGE 1 100)
    if(EXISTS "${socket}")
      # Keyed by pid so stop_runquota, which callers give only the pid, can
      # find the directory to remove.
      set_property(GLOBAL PROPERTY "REPROBUILD_E2E_RUNQUOTA_DIR_${pid}" "${socket_dir}")
      set(${socket_var} "${socket}" PARENT_SCOPE)
      set(${pid_var} "${pid}" PARENT_SCOPE)
      return()
    endif()
    execute_process(COMMAND "${CMAKE_COMMAND}" -E sleep 0.1)
  endforeach()
  execute_process(COMMAND /bin/sh -c "kill ${pid} >/dev/null 2>&1 || true")
  file(REMOVE_RECURSE "${socket_dir}")
  if(EXISTS "${log}")
    file(READ "${log}" daemon_log)
  endif()
  message(FATAL_ERROR "runquotad socket did not appear: ${socket}\n${daemon_log}")
endfunction()

function(stop_runquota pid)
  if(NOT "${pid}" STREQUAL "")
    execute_process(COMMAND /bin/sh -c "kill ${pid} >/dev/null 2>&1 || true")
    get_property(socket_dir GLOBAL PROPERTY "REPROBUILD_E2E_RUNQUOTA_DIR_${pid}")
    if(NOT "${socket_dir}" STREQUAL "")
      file(REMOVE_RECURSE "${socket_dir}")
      set_property(GLOBAL PROPERTY "REPROBUILD_E2E_RUNQUOTA_DIR_${pid}" "")
    endif()
  endif()
endfunction()

# The native build-tool options every `run_build*` helper passes after `--`.
# A successful `repro build` writes its build report, and prints the
# `buildReport: <path>` line `report_path_from_output` reads, only when asked
# with `--write-report` (reprobuild-pm spec/CLI/build.md, "Persist"). The
# generator appends the options after `--` to the `repro build` it runs
# (reprobuild-pm spec/CMake-Reprobuild-Generator.md, "Generator Selection And
# Build Command"), so every build these helpers run leaves the report the
# modes read their scheduling, cache and RunQuota facts from.
set(REPROBUILD_E2E_BUILD_TOOL_OPTIONS -- --write-report)

function(run_build binary_dir target socket out_var)
  foreach(var IN ITEMS TEST_REPROBUILD_REPRO TEST_REPROBUILD_SOURCE_ROOT)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for M2 build gates")
    endif()
  endforeach()
  require_tool("${TEST_REPROBUILD_REPRO}" "repro")
  set(command
    "${CMAKE_COMMAND}" -E env
      "RUNQUOTA_SOCKET=${socket}"
      "REPROBUILD_WORK_ROOT=${binary_dir}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}"
      "${CMAKE_COMMAND}" --build "${binary_dir}")
  if(NOT "${target}" STREQUAL "")
    list(APPEND command --target "${target}")
  endif()
  list(APPEND command ${REPROBUILD_E2E_BUILD_TOOL_OPTIONS})
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  set(output "${stdout}\n${stderr}")
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Reprobuild build failed.\n"
      "Command: ${command}\n"
      "Output:\n${output}")
  endif()
  set(${out_var} "${output}" PARENT_SCOPE)
endfunction()

function(run_direct_repro_build binary_dir target socket out_var)
  foreach(var IN ITEMS TEST_REPROBUILD_REPRO TEST_REPROBUILD_SOURCE_ROOT)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for direct Reprobuild build gates")
    endif()
  endforeach()
  require_tool("${TEST_REPROBUILD_REPRO}" "repro")
  set(command
    "${CMAKE_COMMAND}" -E env
      "RUNQUOTA_SOCKET=${socket}"
      "REPROBUILD_WORK_ROOT=${binary_dir}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}"
      "${TEST_REPROBUILD_REPRO}" build
      "${binary_dir}#${target}"
      --tool-provisioning=path
      "--work-root=${binary_dir}/CMakeFiles/reprobuild"
      ${ARGN})
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  set(output "${stdout}\n${stderr}")
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Direct Reprobuild build failed.\n"
      "Command: ${command}\n"
      "Output:\n${output}")
  endif()
  set(${out_var} "${output}" PARENT_SCOPE)
endfunction()

function(prepare_reprobuild_provider binary_dir target)
  foreach(var IN ITEMS TEST_REPROBUILD_REPRO TEST_REPROBUILD_SOURCE_ROOT)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for provider preparation")
    endif()
  endforeach()
  require_tool("${TEST_REPROBUILD_REPRO}" "repro")
  set(command
    "${CMAKE_COMMAND}" -E env
      "REPROBUILD_WORK_ROOT=${binary_dir}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}"
      "${TEST_REPROBUILD_REPRO}" build
      "${binary_dir}#${target}"
      --tool-provisioning=path
      "--work-root=${binary_dir}/CMakeFiles/reprobuild"
      --prepare-only
      --skip-cmake-regeneration
      --progress=none
      --measure=none
      --no-write-report
      --log=quiet)
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Reprobuild provider preparation failed.\n"
      "Command: ${command}\n"
      "stdout:\n${stdout}\n"
      "stderr:\n${stderr}")
  endif()
endfunction()

function(run_build_config binary_dir config target socket out_var)
  foreach(var IN ITEMS TEST_REPROBUILD_REPRO TEST_REPROBUILD_SOURCE_ROOT)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for M7 build gates")
    endif()
  endforeach()
  require_tool("${TEST_REPROBUILD_REPRO}" "repro")
  set(command
    "${CMAKE_COMMAND}" -E env
      "RUNQUOTA_SOCKET=${socket}"
      "REPROBUILD_WORK_ROOT=${binary_dir}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}"
      "${CMAKE_COMMAND}" --build "${binary_dir}")
  if(NOT "${config}" STREQUAL "")
    list(APPEND command --config "${config}")
  endif()
  if(NOT "${target}" STREQUAL "")
    list(APPEND command --target "${target}")
  endif()
  list(APPEND command ${REPROBUILD_E2E_BUILD_TOOL_OPTIONS})
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  set(output "${stdout}\n${stderr}")
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Reprobuild build failed.\n"
      "Command: ${command}\n"
      "Output:\n${output}")
  endif()
  set(${out_var} "${output}" PARENT_SCOPE)
endfunction()

function(run_build_expect_failure binary_dir target socket out_var)
  foreach(var IN ITEMS TEST_REPROBUILD_REPRO TEST_REPROBUILD_SOURCE_ROOT)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for M6 failure gates")
    endif()
  endforeach()
  require_tool("${TEST_REPROBUILD_REPRO}" "repro")
  set(command
    "${CMAKE_COMMAND}" -E env
      "RUNQUOTA_SOCKET=${socket}"
      "REPROBUILD_WORK_ROOT=${binary_dir}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}"
      "${CMAKE_COMMAND}" --build "${binary_dir}")
  if(NOT "${target}" STREQUAL "")
    list(APPEND command --target "${target}")
  endif()
  list(APPEND command ${REPROBUILD_E2E_BUILD_TOOL_OPTIONS})
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  set(output "${stdout}\n${stderr}")
  if(result EQUAL 0)
    message(FATAL_ERROR
      "Reprobuild build succeeded unexpectedly.\n"
      "Command: ${command}\n"
      "Output:\n${output}")
  endif()
  set(${out_var} "${output}" PARENT_SCOPE)
endfunction()

function(report_path_from_output output out_var)
  string(REGEX MATCH "buildReport: ([^\n\r]+)" match "${output}")
  if(NOT CMAKE_MATCH_1)
    message(FATAL_ERROR "Build output did not include buildReport path.\n${output}")
  endif()
  set(${out_var} "${CMAKE_MATCH_1}" PARENT_SCOPE)
endfunction()

function(assert_contains text expected label)
  string(FIND "${text}" "${expected}" found)
  if(found EQUAL -1)
    set(text_compact "${text}")
    set(expected_compact "${expected}")
    string(REGEX REPLACE "[ \t\r\n]+" "" text_compact "${text_compact}")
    string(REGEX REPLACE "[ \t\r\n]+" "" expected_compact "${expected_compact}")
    string(FIND "${text_compact}" "${expected_compact}" found_compact)
    if(found_compact EQUAL -1)
      message(FATAL_ERROR "${label} missing '${expected}'.\n${text}")
    endif()
  endif()
endfunction()

function(assert_matches text expected_regex label)
  string(REGEX MATCH "${expected_regex}" found "${text}")
  if(NOT found)
    message(FATAL_ERROR "${label} did not match '${expected_regex}'.\n${text}")
  endif()
endfunction()

function(assert_not_contains text unexpected label)
  string(FIND "${text}" "${unexpected}" found)
  if(NOT found EQUAL -1)
    message(FATAL_ERROR "${label} unexpectedly contained '${unexpected}'.\n${text}")
  endif()
endfunction()

function(assert_contains_any text label)
  foreach(expected IN LISTS ARGN)
    string(FIND "${text}" "${expected}" found)
    if(NOT found EQUAL -1)
      return()
    endif()
    set(text_compact "${text}")
    set(expected_compact "${expected}")
    string(REGEX REPLACE "[ \t\r\n]+" "" text_compact "${text_compact}")
    string(REGEX REPLACE "[ \t\r\n]+" "" expected_compact "${expected_compact}")
    string(FIND "${text_compact}" "${expected_compact}" found_compact)
    if(NOT found_compact EQUAL -1)
      return()
    endif()
  endforeach()
  message(FATAL_ERROR "${label} missing any of '${ARGN}'.\n${text}")
endfunction()

# Asserts that a `repro build --write-report` report records a RunQuota
# static-capacity deadlock caused by a machine memory budget of
# `budget_mib` MiB, on whichever action asked for the lease first.
#
# reprobuild-pm spec/CLI/build.md §"A build that ends in a RunQuota
# static-capacity deadlock" says what the stopped action looks like, and
# §"A preparation edge that fails" where it is reported when it is one of the
# edges that run before the build graph exists (provider compile, interface
# extraction, CMake regeneration). spec/CMake-Reprobuild-Generator.md
# §"Pools And RunQuota Resource Admission" says why the test accepts either
# place.
function(assert_runquota_memory_budget_deadlock report budget_mib)
  set(label "RunQuota memory-budget report")
  set(deadlock_reason "runquota static-capacity deadlock")
  string(JSON route ERROR_VARIABLE route_error GET "${report}" providerRoute)
  if(NOT route_error AND route STREQUAL "not-reached")
    # A preparation edge failed: the report names it by stage, holds it in
    # that stage's member, and has no build-graph actions.
    string(JSON stage ERROR_VARIABLE stage_error
      GET "${report}" providerNotReached stage)
    if(stage_error)
      message(FATAL_ERROR
        "${label}: providerRoute is not-reached but providerNotReached.stage "
        "is missing (${stage_error}).\n${report}")
    endif()
    if(stage STREQUAL "cmake-regeneration")
      set(member cmakeRegenerationActions)
    elseif(stage STREQUAL "provider-compile")
      set(member providerCompileActions)
    elseif(stage STREQUAL "interface-extraction")
      set(member interfaceExtractActions)
    else()
      message(FATAL_ERROR
        "${label}: unknown providerNotReached.stage '${stage}'.\n${report}")
    endif()
    string(JSON graph_total ERROR_VARIABLE graph_error
      LENGTH "${report}" actions)
    if(NOT graph_error AND NOT graph_total EQUAL 0)
      message(FATAL_ERROR
        "${label}: the ${stage} edge failed, so no build-graph action can "
        "have run, yet `actions` holds ${graph_total}.\n${report}")
    endif()
  else()
    set(member actions)
  endif()

  string(JSON total ERROR_VARIABLE total_error LENGTH "${report}" ${member})
  if(total_error)
    message(FATAL_ERROR "${label}: no `${member}` array (${total_error}).\n${report}")
  endif()
  set(found_index "")
  if(total GREATER 0)
    math(EXPR last "${total} - 1")
    foreach(index RANGE ${last})
      string(JSON reason ERROR_VARIABLE reason_error
        GET "${report}" ${member} ${index} reason)
      if(NOT reason_error AND reason STREQUAL deadlock_reason)
        set(found_index ${index})
        break()
      endif()
    endforeach()
  endif()
  if(found_index STREQUAL "")
    message(FATAL_ERROR
      "${label}: no action in `${member}` has reason '${deadlock_reason}'.\n"
      "${report}")
  endif()

  string(JSON action GET "${report}" ${member} ${found_index})
  string(JSON id GET "${action}" id)
  set(label "${label}, action '${id}'")
  string(JSON status GET "${action}" status)
  if(NOT status STREQUAL "asFailed")
    message(FATAL_ERROR "${label}: status is '${status}', expected 'asFailed'.\n${action}")
  endif()
  string(JSON backend ERROR_VARIABLE backend_error GET "${action}" runQuotaBackend)
  if(backend_error OR NOT backend MATCHES "^runquota-(client|inline)$")
    message(FATAL_ERROR
      "${label}: runQuotaBackend is '${backend}', expected a RunQuota "
      "backend (${backend_error}).\n${action}")
  endif()
  string(JSON stderr GET "${action}" stderr)
  assert_contains("${stderr}" "static-capacity deadlock" "${label} stderr")
  assert_contains("${stderr}" "memory budget" "${label} stderr")
  assert_contains("${stderr}" "budget ${budget_mib} MiB" "${label} stderr")
  assert_matches("${stderr}" "requested [0-9]+ MiB" "${label} stderr")
endfunction()

function(assert_regeneration_action_fresh_or_cached output label)
  assert_contains_any("${output}" "${label}"
    "cmakeRegenerationAction: __repro_cmake_regenerate status=asSucceeded launched=true"
    "cmakeRegenerationAction: __repro_cmake_regenerate status=asCacheHit launched=false cache=cdHit")
endfunction()

function(write_hcr_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(hcrapp main.c helper.c)\n"
    "set_property(TARGET hcrapp PROPERTY REPROBUILD_HCR ON)\n"
    "target_compile_options(hcrapp PRIVATE -Wall)\n"
    "add_executable(plain plain.c)\n"
    "set_property(TARGET plain PROPERTY REPROBUILD_HCR OFF)\n"
    "add_executable(globalhcr global.c)\n")
  file(WRITE "${source_dir}/helper.c"
    "int hcr_helper(int value) { return value + 2; }\n")
  file(WRITE "${source_dir}/main.c"
    "int hcr_helper(int value);\n"
    "int main(void) { return hcr_helper(40) == 42 ? 0 : 1; }\n")
  file(WRITE "${source_dir}/plain.c"
    "int main(void) { return 0; }\n")
  file(WRITE "${source_dir}/global.c"
    "int main(void) { return 0; }\n")
endfunction()

function(write_hcr_reject_project source_dir project_name case_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
  file(WRITE "${source_dir}/helper.c" "int hcr_helper(void) { return 1; }\n")

  if(case_name STREQUAL "compile-flto")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C)\n"
      "add_executable(badhcr main.c)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n"
      "target_compile_options(badhcr PRIVATE -flto)\n")
  elseif(case_name STREQUAL "link-lto")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C)\n"
      "add_executable(badhcr main.c)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n"
      "target_link_options(badhcr PRIVATE -fuse-linker-plugin)\n")
  elseif(case_name STREQUAL "no-debug")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C)\n"
      "add_executable(badhcr main.c)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n"
      "target_compile_options(badhcr PRIVATE -g0)\n")
  elseif(case_name STREQUAL "ipo")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C)\n"
      "add_executable(badhcr main.c)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n"
      "set_property(TARGET badhcr PROPERTY INTERPROCEDURAL_OPTIMIZATION ON)\n")
  elseif(case_name STREQUAL "static-library")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C)\n"
      "add_library(badhcr STATIC helper.c)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n")
  elseif(case_name STREQUAL "object-library")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C)\n"
      "add_library(badhcr OBJECT helper.c)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n")
  elseif(case_name STREQUAL "asm-source")
    file(WRITE "${source_dir}/CMakeLists.txt"
      "cmake_minimum_required(VERSION 3.20)\n"
      "project(${project_name} C ASM)\n"
      "add_executable(badhcr main.c hcr_entry.S)\n"
      "set_source_files_properties(hcr_entry.S PROPERTIES LANGUAGE ASM)\n"
      "set_property(TARGET badhcr PROPERTY REPROBUILD_HCR ON)\n")
    if(APPLE)
      file(WRITE "${source_dir}/hcr_entry.S"
        ".globl _hcr_asm_entry\n"
        "_hcr_asm_entry:\n"
        "  ret\n")
    else()
      file(WRITE "${source_dir}/hcr_entry.S"
        ".globl hcr_asm_entry\n"
        "hcr_asm_entry:\n"
        "  ret\n")
    endif()
  else()
    message(FATAL_ERROR "Unknown HCR reject case: ${case_name}")
  endif()
endfunction()

function(assert_rejected_hcr_target_not_reloadable binary_dir case_name)
  set(provider_dir "${binary_dir}/CMakeFiles/reprobuild")
  if(EXISTS "${provider_dir}/hcr.metadata.json")
    message(FATAL_ERROR
      "Rejected HCR case '${case_name}' still produced HCR metadata: "
      "${provider_dir}/hcr.metadata.json")
  endif()
  if(EXISTS "${provider_dir}/provider.meta")
    file(READ "${provider_dir}/provider.meta" rejected_provider_metadata)
    assert_not_contains("${rejected_provider_metadata}" "m10_hcr_targets=generated"
      "rejected HCR provider metadata for ${case_name}")
    assert_not_contains("${rejected_provider_metadata}" "hcr_targets=badhcr"
      "rejected HCR provider metadata for ${case_name}")
  endif()
  if(EXISTS "${binary_dir}/reprobuild.nim")
    file(READ "${binary_dir}/reprobuild.nim" rejected_provider)
    assert_not_contains("${rejected_provider}" "hcr-linkgraph-badhcr"
      "rejected HCR provider for ${case_name}")
    assert_not_contains("${rejected_provider}" "target(\"badhcr\""
      "rejected HCR provider for ${case_name}")
  endif()
endfunction()

function(run_hcr_reject_case case_name expected_error)
  set(reject_source_dir "${TEST_BINARY_ROOT}/${case_name}-src")
  set(reject_binary_dir "${TEST_BINARY_ROOT}/${case_name}-build")
  write_hcr_reject_project("${reject_source_dir}" ReprobuildHcrReject
    "${case_name}")
  run_configure("${reject_source_dir}" "${reject_binary_dir}" FALSE
    "${expected_error}")
  assert_rejected_hcr_target_not_reloadable("${reject_binary_dir}" "${case_name}")
endfunction()

# Sets `out_var` to one `--path:` argument per directory a Nim consumer needs
# to compile against Reprobuild library `lib` from the source tree at
# `source_root`: the library's own source directory and that of every in-repo
# package its package manifest `requires`, followed transitively through
# `libs/<name>/<name>.nimble`. Names with no manifest under `libs/` (`nim`
# itself) are not search-path entries and are skipped.
#
# The manifest is the contract: Reprobuild tests that the `requires` closure
# of `repro_hcr_linkgraph` is enough to compile every module of that library,
# so a consumer that follows it needs no hand-written list that goes stale
# when Reprobuild adds an import.
# Nimble's `requires "name [constraint]", ...` syntax:
# https://github.com/nim-lang/nimble#creating-packages
function(reprobuild_nim_search_path_args source_root lib out_var)
  set(manifest "${source_root}/libs/${lib}/${lib}.nimble")
  if(NOT EXISTS "${manifest}")
    message(FATAL_ERROR
      "Reprobuild library ${lib} has no package manifest at ${manifest}")
  endif()
  set(pending "${lib}")
  set(seen "")
  set(args "")
  list(LENGTH pending pending_count)
  while(pending_count GREATER 0)
    list(GET pending 0 name)
    list(REMOVE_AT pending 0)
    list(LENGTH pending pending_count)
    set(manifest "${source_root}/libs/${name}/${name}.nimble")
    if(name IN_LIST seen OR NOT EXISTS "${manifest}")
      continue()
    endif()
    list(APPEND seen "${name}")
    set(src_dir "")
    file(STRINGS "${manifest}" manifest_lines)
    foreach(line IN LISTS manifest_lines)
      if(line MATCHES "^[ \t]*srcDir[ \t]*=[ \t]*\"([^\"]*)\"")
        set(src_dir "${CMAKE_MATCH_1}")
      elseif(line MATCHES "^[ \t]*requires[ \t]")
        string(REGEX MATCHALL "\"[^\"]*\"" specs "${line}")
        foreach(spec IN LISTS specs)
          # The name runs up to the first blank or constraint operator
          # (`"repro_core >= 0.1.0"`); a URL requirement yields a name with
          # no manifest under `libs/` and is skipped like `nim`.
          if(spec MATCHES "^\"[ \t]*([^ \t<>=~^#\"]+)")
            list(APPEND pending "${CMAKE_MATCH_1}")
            list(LENGTH pending pending_count)
          endif()
        endforeach()
      endif()
    endforeach()
    if(src_dir STREQUAL "")
      list(APPEND args "--path:${source_root}/libs/${name}")
    else()
      list(APPEND args "--path:${source_root}/libs/${name}/${src_dir}")
    endif()
  endwhile()
  set(${out_var} "${args}" PARENT_SCOPE)
endfunction()

function(run_hcr_metadata_reader binary_dir mode source_path out_var)
  foreach(var IN ITEMS TEST_REPROBUILD_SOURCE_ROOT)
    if(NOT DEFINED ${var} OR "${${var}}" STREQUAL "")
      message(FATAL_ERROR "${var} is required for M10 HCR metadata reader gates")
    endif()
  endforeach()
  find_program(NIM_EXECUTABLE nim)
  if(NOT NIM_EXECUTABLE)
    message(FATAL_ERROR "nim is required for M10 HCR metadata reader gates")
  endif()
  set(reader_dir "${binary_dir}/CMakeFiles/reprobuild/hcr-reader")
  file(MAKE_DIRECTORY "${reader_dir}")
  set(reader "${reader_dir}/reader.nim")
  file(WRITE "${reader}"
    "import std/os\n"
    "import repro_hcr_linkgraph/cmake_metadata\n"
    "let buildDir = paramStr(1)\n"
    "let mode = paramStr(2)\n"
    "let metadata = readCMakeHcrMetadataForBuildDir(buildDir)\n"
    "requireHcrTargets(metadata)\n"
    "if mode == \"validate\":\n"
    "  for target in metadata.targets:\n"
    "    echo \"target=\", target.name, \" profile=\", target.profile, \" objects=\", target.objects.len\n"
    "    echo \"linkgraph=\", target.linkGraph, \" action=\", target.linkGraphAction\n"
    "elif mode == \"affected\":\n"
    "  let source = paramStr(3)\n"
    "  let affected = affectedObjectsForSource(metadata, source)\n"
    "  if affected.len == 0:\n"
    "    quit \"no affected objects for \" & source, 2\n"
    "  for relation in affected:\n"
    "    echo \"affected=\", relation.source, \" object=\", relation.objectPath, \" compile=\", relation.compileAction, \" link=\", relation.linkAction, \" linkgraph=\", relation.linkGraph\n"
    "else:\n"
    "  quit \"unknown mode: \" & mode, 3\n")
  reprobuild_nim_search_path_args("${TEST_REPROBUILD_SOURCE_ROOT}"
    repro_hcr_linkgraph reader_search_path)
  execute_process(
    COMMAND "${NIM_EXECUTABLE}" c -r
      --verbosity:0
      --hints:off
      "--nimcache:${reader_dir}/nimcache"
      ${reader_search_path}
      "--out:${reader_dir}/reader"
      "${reader}"
      "${binary_dir}" "${mode}" "${source_path}"
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  set(output "${stdout}\n${stderr}")
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "HCR metadata reader failed.\n"
      "Output:\n${output}")
  endif()
  set(${out_var} "${output}" PARENT_SCOPE)
endfunction()

function(write_depfile_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/include")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "add_executable(depapp main.c a.c b.c)\n"
    "target_include_directories(depapp PRIVATE include)\n")
  file(WRITE "${source_dir}/include/a.h" "#define A_VALUE 10\n")
  file(WRITE "${source_dir}/a.c" "#include \"a.h\"\nint a_value(void) { return A_VALUE; }\n")
  file(WRITE "${source_dir}/b.c" "int b_value(void) { return 20; }\n")
  file(WRITE "${source_dir}/main.c"
    "int a_value(void);\nint b_value(void);\nint main(void) { return a_value() + b_value() == 30 ? 0 : 1; }\n")
endfunction()

function(write_response_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  set(defs "IDENTITY_FLAG=1")
  foreach(i RANGE 1 360)
    list(APPEND defs "LONG_RESPONSE_DEFINE_${i}=value_${i}_${i}_${i}_${i}")
  endforeach()
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "add_executable(rspapp main.c)\n"
    "target_compile_definitions(rspapp PRIVATE ${defs})\n")
  file(WRITE "${source_dir}/main.c"
    "#ifndef IDENTITY_FLAG\n#error missing response identity flag\n#endif\n"
    "int main(void) { return IDENTITY_FLAG; }\n")
endfunction()

function(write_pool_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/launcher.sh"
    "#!/bin/sh\n"
    "log=\"$1\"\n"
    "shift\n"
    "printf 'start %s %s\\n' \"$3\" \"$(date +%s)\" >> \"$log\"\n"
    "sleep 1\n"
    "printf 'end %s %s\\n' \"$3\" \"$(date +%s)\" >> \"$log\"\n"
    "exec \"$@\"\n")
  execute_process(COMMAND /bin/sh -c "chmod +x \"$1\"" sh "${source_dir}/launcher.sh")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "set_property(GLOBAL PROPERTY JOB_POOLS slow_compile=1)\n"
    "set_property(GLOBAL PROPERTY RULE_LAUNCH_COMPILE \"${source_dir}/launcher.sh;${source_dir}/pool.log\")\n"
    "add_executable(poolapp main.c a.c b.c)\n"
    "set_property(TARGET poolapp PROPERTY JOB_POOL_COMPILE slow_compile)\n")
  file(WRITE "${source_dir}/main.c" "int a(void); int b(void); int main(void) { return a() + b() == 3 ? 0 : 1; }\n")
  file(WRITE "${source_dir}/a.c" "int a(void) { return 1; }\n")
  file(WRITE "${source_dir}/b.c" "int b(void) { return 2; }\n")
endfunction()

function(write_pch_pool_project source_dir project_name)
  if(NOT DEFINED TEST_CXX_COMPILER OR "${TEST_CXX_COMPILER}" STREQUAL "")
    message(FATAL_ERROR "TEST_CXX_COMPILER is required for PCH pool build gate")
  endif()

  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.16)\n"
    "project(${project_name} CXX)\n"
    "set_property(GLOBAL PROPERTY JOB_POOLS pch_pool=1 compile_pool=2)\n"
    "add_executable(pchapp main.cxx)\n"
    "target_precompile_headers(pchapp PRIVATE \"${source_dir}/pch.hxx\")\n"
    "set_property(TARGET pchapp PROPERTY JOB_POOL_PRECOMPILE_HEADER pch_pool)\n"
    "set_property(TARGET pchapp PROPERTY JOB_POOL_COMPILE compile_pool)\n")
  file(WRITE "${source_dir}/pch.hxx"
    "#pragma once\n"
    "#define PCH_MAGIC 7\n"
    "#include <string>\n"
    "inline std::string pch_value() { return \"pch-ok\"; }\n")
  file(WRITE "${source_dir}/main.cxx"
    "#ifndef PCH_MAGIC\n"
    "#  error precompiled header was not force-included\n"
    "#endif\n"
    "int main() { std::string value = pch_value(); return value == \"pch-ok\" ? 0 : 1; }\n")
endfunction()

function(write_uses_terminal_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/terminal.sh"
    "#!/bin/sh\n"
    "log=\"$1\"\n"
    "label=\"$2\"\n"
    "printf 'start %s %s\\n' \"$label\" \"$(date +%s)\" >> \"$log\"\n"
    "sleep 1\n"
    "printf 'end %s %s\\n' \"$label\" \"$(date +%s)\" >> \"$log\"\n")
  execute_process(COMMAND /bin/sh -c "chmod +x \"$1\"" sh "${source_dir}/terminal.sh")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "add_executable(anchor main.c)\n"
    "add_custom_target(terminal_a ALL COMMAND \"${source_dir}/terminal.sh\" \"${source_dir}/terminal.log\" a USES_TERMINAL)\n"
    "add_custom_target(terminal_b ALL COMMAND \"${source_dir}/terminal.sh\" \"${source_dir}/terminal.log\" b USES_TERMINAL)\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

function(write_custom_target_working_directory_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/record_wd.cmake"
    "get_filename_component(pwd \".\" ABSOLUTE)\n"
    "file(WRITE wd.txt \"\${pwd}\\n\")\n")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(anchor main.c)\n"
    "set(command_wd \"\${CMAKE_CURRENT_BINARY_DIR}/command-wd\")\n"
    "file(MAKE_DIRECTORY \"\${command_wd}\")\n"
    "add_custom_target(write_wd\n"
    "  COMMAND \"\${CMAKE_COMMAND}\" -P \"${source_dir}/record_wd.cmake\"\n"
    "  BYPRODUCTS \"\${command_wd}/wd.txt\"\n"
    "  WORKING_DIRECTORY \"\${command_wd}\"\n"
    "  VERBATIM)\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

function(write_clean_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.10)\n"
    "project(${project_name} C)\n"
    "add_executable(cleanapp main.c)\n"
    "target_link_options(cleanapp PRIVATE \"$<$<PLATFORM_ID:Darwin>:-Wl,-map,cleanapp.map>\" \"$<$<PLATFORM_ID:Linux>:-Wl,-Map,cleanapp.map>\")\n"
    "set_property(TARGET cleanapp PROPERTY ADDITIONAL_CLEAN_FILES \"cleanapp.map;extra.clean\")\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

function(write_library_matrix_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  set(event_log "${source_dir}/build-events.log")
  file(WRITE "${source_dir}/event.sh"
    "#!/bin/sh\n"
    "printf '%s\\n' \"$2\" >> \"$1\"\n")
  execute_process(COMMAND /bin/sh -c "chmod +x \"$1\"" sh "${source_dir}/event.sh")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.16)\n"
    "project(${project_name} C)\n"
    "set(CMAKE_MACOSX_RPATH ON)\n"
    "add_library(objlib OBJECT obj.c)\n"
    "add_library(stlib STATIC static.c \$<TARGET_OBJECTS:objlib>)\n"
    "add_library(shlib SHARED shared.c)\n"
    "set_target_properties(shlib PROPERTIES VERSION 1.2.3 SOVERSION 1)\n"
    "add_library(modlib MODULE module.c)\n"
    "add_executable(libapp main.c)\n"
    "target_link_libraries(libapp PRIVATE stlib shlib)\n"
    "add_custom_command(TARGET libapp PRE_BUILD COMMAND \"${source_dir}/event.sh\" \"${event_log}\" pre-build)\n"
    "add_custom_command(TARGET libapp PRE_LINK COMMAND \"${source_dir}/event.sh\" \"${event_log}\" pre-link)\n"
    "add_custom_command(TARGET libapp POST_BUILD COMMAND \"${source_dir}/event.sh\" \"${event_log}\" post-build)\n")
  file(WRITE "${source_dir}/obj.c" "int obj_value(void) { return 5; }\n")
  file(WRITE "${source_dir}/static.c" "int obj_value(void);\nint static_value(void) { return obj_value() + 7; }\n")
  file(WRITE "${source_dir}/shared.c" "int shared_value(void) { return 11; }\n")
  file(WRITE "${source_dir}/module.c" "int module_value(void) { return 13; }\n")
  file(WRITE "${source_dir}/main.c"
    "int static_value(void);\nint shared_value(void);\n"
    "int main(void) { return static_value() == 12 && shared_value() == 11 ? 0 : 1; }\n")
endfunction()

function(write_generated_source_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/generate.cmake"
    "file(READ \"\${INPUT}\" value)\n"
    "string(STRIP \"\${value}\" value)\n"
    "file(WRITE \"\${OUT}\" \"int generated_value(void) { return \${value}; }\\n\")\n"
    "file(WRITE \"\${STAMP}\" \"generated \${value}\\n\")\n")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "set_property(GLOBAL PROPERTY JOB_POOLS codegen=1)\n"
    "set(generated \"\${CMAKE_CURRENT_BINARY_DIR}/generated.c\")\n"
    "add_custom_command(OUTPUT \"\${generated}\"\n"
    "  BYPRODUCTS \"\${CMAKE_CURRENT_BINARY_DIR}/generated.stamp\"\n"
    "  COMMAND \"\${CMAKE_COMMAND}\" -DINPUT=${source_dir}/number.txt -DOUT=\${generated} -DSTAMP=\${CMAKE_CURRENT_BINARY_DIR}/generated.stamp -P \"${source_dir}/generate.cmake\"\n"
    "  DEPENDS \"${source_dir}/number.txt\"\n"
    "  WORKING_DIRECTORY \"\${CMAKE_CURRENT_BINARY_DIR}\"\n"
    "  COMMENT \"Generating C source for Reprobuild\"\n"
    "  JOB_POOL codegen\n"
    "  VERBATIM)\n"
    "add_executable(genapp main.c \"\${generated}\")\n")
  file(WRITE "${source_dir}/number.txt" "42\n")
  file(WRITE "${source_dir}/main.c"
    "int generated_value(void);\n"
    "int main(void) { return generated_value() == 42 ? 0 : 1; }\n")
endfunction()

function(write_multi_config_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(app main.c)\n"
    "add_executable(side side.c)\n"
    "target_compile_definitions(app PRIVATE $<$<CONFIG:Debug>:APP_CONFIG=\\\"debug\\\"> $<$<CONFIG:Release>:APP_CONFIG=\\\"release\\\">)\n"
    "target_compile_definitions(side PRIVATE SIDE_CONFIG=\\\"side\\\")\n")
  file(WRITE "${source_dir}/main.c"
    "#include <stdio.h>\n"
    "#ifndef APP_CONFIG\n"
    "#  define APP_CONFIG \"missing\"\n"
    "#endif\n"
    "int main(void) { puts(APP_CONFIG); return 0; }\n")
  file(WRITE "${source_dir}/side.c"
    "#include <stdio.h>\n"
    "int main(void) { puts(SIDE_CONFIG); return 0; }\n")
endfunction()

function(write_multi_config_unprefixed_custom_command_project source_dir project_name)
  # M27 regression fixture. Mirrors zlib's MinGW resource-compile pattern:
  # an ``add_custom_command(OUTPUT <binDir>/<file>)`` with NO ``$<CONFIG>``
  # in the path. Both Debug and Release builds must succeed even though
  # the custom command writes to the same unprefixed binary-dir path for
  # both configurations — exactly how Ninja Multi-Config, Visual Studio
  # and Xcode behave when the user does not opt into per-config outputs.
  # Before M27 the Reprobuild generator unconditionally rewrote OUTPUT to
  # ``<config>/<file>``, but the COMMAND argv still wrote to the literal
  # unprefixed path, so the link step looked for ``Debug/<file>`` and
  # failed with "no such file or directory".
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  # The COMMAND uses ``cmake -P write_gen.cmake`` instead of ``cmake -E
  # echo > file`` because the Reprobuild engine's inline-exec path does
  # NOT interpret shell redirection — ``>`` and the filename would just
  # be appended to echo's positional args. ``cmake -P`` keeps the COMMAND
  # a single self-contained call that produces the file at ``OUT``.
  file(WRITE "${source_dir}/write_gen.cmake"
    "file(WRITE \"\${OUT}\" \"int generated_value(void) { return 42; }\\n\")\n")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "set(gen_c \"\${CMAKE_CURRENT_BINARY_DIR}/generated.c\")\n"
    "add_custom_command(OUTPUT \"\${gen_c}\"\n"
    "  COMMAND \"\${CMAKE_COMMAND}\" -DOUT=\${gen_c} -P \"${source_dir}/write_gen.cmake\"\n"
    "  VERBATIM)\n"
    "set_source_files_properties(\"\${gen_c}\" PROPERTIES GENERATED 1)\n"
    "add_executable(app main.c \"\${gen_c}\")\n"
    "target_compile_definitions(app PRIVATE $<$<CONFIG:Debug>:APP_CONFIG=\\\"debug\\\"> $<$<CONFIG:Release>:APP_CONFIG=\\\"release\\\">)\n")
  file(WRITE "${source_dir}/main.c"
    "#include <stdio.h>\n"
    "#ifndef APP_CONFIG\n"
    "#  define APP_CONFIG \"missing\"\n"
    "#endif\n"
    "int generated_value(void);\n"
    "int main(void) { puts(APP_CONFIG); return generated_value() == 42 ? 0 : 1; }\n")
endfunction()

function(write_cross_config_generated_source_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(gen gen.c)\n"
    "foreach(cfg Debug Release)\n"
    "  set(src_\${cfg} \"\${CMAKE_CURRENT_BINARY_DIR}/\${cfg}/generated.c\")\n"
    "  set_source_files_properties(\"\${src_\${cfg}}\" PROPERTIES GENERATED 1)\n"
    "endforeach()\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/generated.c\"\n"
    "  COMMAND gen \"$<COMMAND_CONFIG:$<CONFIG>>\" \"$<OUTPUT_CONFIG:$<CONFIG>>\" \"\${CMAKE_CURRENT_BINARY_DIR}/$<OUTPUT_CONFIG:$<CONFIG>>/generated.c\"\n"
    "  DEPENDS gen\n"
    "  VERBATIM)\n"
    "add_executable(app main.c \"$<$<CONFIG:Debug>:\${src_Debug}>\" \"$<$<CONFIG:Release>:\${src_Release}>\")\n"
    # `probe` is named twice by each command: as argv[0], which runs the
    # command config's executable, and as `$<TARGET_FILE:probe>` in an
    # argument, which is the output config's. Both are the same unprefixed
    # path to CMake. The library is never built; the provider and the
    # wrapper script are checked. COMMENT keeps the last command off the
    # inline-exec path, so it runs through the wrapper. probe_output.txt
    # names probe as argv[0] for the output config only.
    "add_executable(probe EXCLUDE_FROM_ALL main.c)\n"
    "foreach(cfg Debug Release)\n"
    "  set_source_files_properties(\"\${CMAKE_CURRENT_BINARY_DIR}/\${cfg}/probe_inline.txt\"\n"
    "    \"\${CMAKE_CURRENT_BINARY_DIR}/\${cfg}/probe_output.txt\"\n"
    "    \"\${CMAKE_CURRENT_BINARY_DIR}/\${cfg}/probe_wrapped.txt\" PROPERTIES GENERATED 1)\n"
    "endforeach()\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/probe_inline.txt\"\n"
    "  COMMAND probe \"$<TARGET_FILE:probe>\" \"\${CMAKE_CURRENT_BINARY_DIR}/$<OUTPUT_CONFIG:$<CONFIG>>/probe_inline.txt\"\n"
    "  VERBATIM)\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/probe_output.txt\"\n"
    "  COMMAND \"$<OUTPUT_CONFIG:$<TARGET_FILE:probe>>\" \"\${CMAKE_CURRENT_BINARY_DIR}/$<OUTPUT_CONFIG:$<CONFIG>>/probe_output.txt\"\n"
    "  VERBATIM)\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/$<CONFIG>/probe_wrapped.txt\"\n"
    "  COMMAND probe \"$<TARGET_FILE:probe>\" \"\${CMAKE_CURRENT_BINARY_DIR}/$<OUTPUT_CONFIG:$<CONFIG>>/probe_wrapped.txt\"\n"
    "  COMMENT \"probe through the wrapper\"\n"
    "  VERBATIM)\n"
    "add_library(probe_lib STATIC EXCLUDE_FROM_ALL main.c\n"
    "  \"$<$<CONFIG:Debug>:\${CMAKE_CURRENT_BINARY_DIR}/Debug/probe_inline.txt>\"\n"
    "  \"$<$<CONFIG:Release>:\${CMAKE_CURRENT_BINARY_DIR}/Release/probe_inline.txt>\"\n"
    "  \"$<$<CONFIG:Debug>:\${CMAKE_CURRENT_BINARY_DIR}/Debug/probe_output.txt>\"\n"
    "  \"$<$<CONFIG:Release>:\${CMAKE_CURRENT_BINARY_DIR}/Release/probe_output.txt>\"\n"
    "  \"$<$<CONFIG:Debug>:\${CMAKE_CURRENT_BINARY_DIR}/Debug/probe_wrapped.txt>\"\n"
    "  \"$<$<CONFIG:Release>:\${CMAKE_CURRENT_BINARY_DIR}/Release/probe_wrapped.txt>\")\n")
  file(WRITE "${source_dir}/gen.c"
    "#include <stdio.h>\n"
    "#include <string.h>\n"
    "int main(int argc, char** argv) {\n"
    "  if (argc != 4) return 2;\n"
    "  FILE* f = fopen(argv[3], \"w\");\n"
    "  if (!f) return 3;\n"
    "#ifdef NDEBUG\n"
    "  int release_generator = 1;\n"
    "#else\n"
    "  int release_generator = 0;\n"
    "#endif\n"
    "  int ok = (strcmp(argv[1], argv[2]) == 0) || (release_generator && strcmp(argv[1], \"Release\") == 0 && strcmp(argv[2], \"Debug\") == 0);\n"
    "  fprintf(f, \"int generated_value(void) { return %d; }\\n\", ok ? 42 : 7);\n"
    "  fclose(f);\n"
    "  return ok ? 0 : 4;\n"
    "}\n")
  file(WRITE "${source_dir}/main.c"
    "int generated_value(void);\n"
    "int main(void) { return generated_value() == 42 ? 0 : 1; }\n")
endfunction()

# A single-config project whose custom commands each take the inline-exec
# fast path or must not. Each command writes its output by a relative path,
# so it is written only if the command starts where CMake starts it: the
# current binary directory, as no command names a WORKING_DIRECTORY.
#
#   genex.c     VERBATIM; its arguments are generator expressions
#               (`$<CONFIG>`, `$<TARGET_FILE_NAME:gen>`) that only the
#               evaluated command line resolves.
#   oldstyle.c  the same without VERBATIM; every evaluated argument is
#               plain text, so the shell would pass it unchanged and the
#               command is still launched directly.
#   redirect.c  VERBATIM, but CMake writes the `>` unquoted for every
#               generator, so it is a shell redirection and this command
#               needs the shell: it cannot be launched directly.
#   subdir.c    in a subdirectory, so it starts in `<build>/sub`. The engine
#               resolves an action's declared outputs against its cwd, so
#               the generator keeps the wrapper, which `cd`s there.
#
# `gen` exits non-zero on any argv it was not configured to receive, and
# `app` returns 0 only if every generated source carries the expected value.
function(write_inline_custom_command_argv_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/sub")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(gen gen.c)\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/genex.c\"\n"
    "  COMMAND gen genex \"$<CONFIG>\" \"$<TARGET_FILE_NAME:gen>\" genex.c\n"
    "  DEPENDS gen\n"
    "  VERBATIM)\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/oldstyle.c\"\n"
    "  COMMAND gen oldstyle \"$<CONFIG>\" \"$<TARGET_FILE_NAME:gen>\" oldstyle.c\n"
    "  DEPENDS gen)\n"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/redirect.c\"\n"
    "  COMMAND gen print > \"\${CMAKE_CURRENT_BINARY_DIR}/redirect.c\"\n"
    "  DEPENDS gen\n"
    "  VERBATIM)\n"
    "add_subdirectory(sub)\n"
    "add_executable(app main.c \"\${CMAKE_CURRENT_BINARY_DIR}/genex.c\"\n"
    "  \"\${CMAKE_CURRENT_BINARY_DIR}/oldstyle.c\"\n"
    "  \"\${CMAKE_CURRENT_BINARY_DIR}/redirect.c\")\n"
    "target_link_libraries(app PRIVATE subdir)\n")
  file(WRITE "${source_dir}/sub/CMakeLists.txt"
    "add_custom_command(OUTPUT \"\${CMAKE_CURRENT_BINARY_DIR}/subdir.c\"\n"
    "  COMMAND gen subdir \"$<CONFIG>\" \"$<TARGET_FILE_NAME:gen>\" subdir.c\n"
    "  DEPENDS gen\n"
    "  VERBATIM)\n"
    "add_library(subdir STATIC \"\${CMAKE_CURRENT_BINARY_DIR}/subdir.c\")\n")
  file(WRITE "${source_dir}/gen.c"
    "#include <stdio.h>\n"
    "#include <string.h>\n"
    "int main(int argc, char** argv) {\n"
    "  if (argc == 2 && strcmp(argv[1], \"print\") == 0) {\n"
    "    printf(\"int redirect_value(void) { return 42; }\\n\");\n"
    "    return 0;\n"
    "  }\n"
    "  if (argc != 5) {\n"
    "    fprintf(stderr, \"gen: unexpected argv (argc=%d)\\n\", argc);\n"
    "    return 2;\n"
    "  }\n"
    "  if (strcmp(argv[2], \"Debug\") != 0 || strcmp(argv[3], \"gen\") != 0) {\n"
    "    fprintf(stderr, \"gen: unevaluated argv: %s %s\\n\", argv[2], argv[3]);\n"
    "    return 3;\n"
    "  }\n"
    "  FILE* f = fopen(argv[4], \"w\");\n"
    "  if (!f) return 4;\n"
    "  fprintf(f, \"int %s_value(void) { return 42; }\\n\", argv[1]);\n"
    "  fclose(f);\n"
    "  return 0;\n"
    "}\n")
  file(WRITE "${source_dir}/main.c"
    "int genex_value(void);\n"
    "int oldstyle_value(void);\n"
    "int redirect_value(void);\n"
    "int subdir_value(void);\n"
    "int main(void) {\n"
    "  return genex_value() == 42 && oldstyle_value() == 42 &&\n"
    "    redirect_value() == 42 && subdir_value() == 42 ? 0 : 1;\n"
    "}\n")
endfunction()

# A project whose custom commands hand `gen` arguments holding `$` in every
# form a shell or a make tool gives meaning to: `a$b` (a shell parameter),
# `$(FOO)` (a make variable, and a command substitution in sh), `$$c` (a make
# escape, and the shell's PID), `${d}`, a backquoted command, and quotes.
# Every command is VERBATIM, so each must reach `gen` unchanged, which is
# what the Ninja generators hand it (Ninja turns the `$$` that
# cmOutputConverter writes for a make tool back into `$`). `$(FOO)` has no
# Ninja counterpart (cmOutputConverter writes it bare and Ninja rejects it as
# a bad `$`-escape); with no make tool to expand it, this generator hands
# it over as literal text, the same on both launch paths. `gen` fails
# unless its argv after the output path is exactly that list. The commands
# take each of the generator's two launch paths: `inline.c` is launched
# directly; `comment.c` (a COMMENT), `twice.c`/`twice2.c` (two commands) and
# `sub/subdir.c` (another start directory) run through the wrapper script.
function(write_custom_command_dollar_arguments_project source_dir)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/sub")
  file(WRITE "${source_dir}/CMakeLists.txt" [=[
cmake_minimum_required(VERSION 3.20)
project(ReprobuildDollarArguments C)
add_executable(gen gen.c)
set(dollar_args "a$b" "$(FOO)" "$$c" [[${d}]] [[`echo e`]] [[x'y"z]])
add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/inline.c"
  COMMAND gen inline inline.c ${dollar_args}
  DEPENDS gen
  VERBATIM)
add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/comment.c"
  COMMAND gen comment comment.c ${dollar_args}
  DEPENDS gen
  COMMENT "Generating comment.c"
  VERBATIM)
add_custom_command(
  OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/twice.c" "${CMAKE_CURRENT_BINARY_DIR}/twice2.c"
  COMMAND gen twice twice.c ${dollar_args}
  COMMAND gen twice2 twice2.c ${dollar_args}
  DEPENDS gen
  VERBATIM)
add_subdirectory(sub)
add_executable(app main.c
  "${CMAKE_CURRENT_BINARY_DIR}/inline.c"
  "${CMAKE_CURRENT_BINARY_DIR}/comment.c"
  "${CMAKE_CURRENT_BINARY_DIR}/twice.c"
  "${CMAKE_CURRENT_BINARY_DIR}/twice2.c")
target_link_libraries(app PRIVATE subdir)
]=])
  file(WRITE "${source_dir}/sub/CMakeLists.txt" [=[
add_custom_command(OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/subdir.c"
  COMMAND gen subdir subdir.c ${dollar_args}
  DEPENDS gen
  VERBATIM)
add_library(subdir STATIC "${CMAKE_CURRENT_BINARY_DIR}/subdir.c")
]=])
  file(WRITE "${source_dir}/gen.c" [=[
#include <stdio.h>
#include <string.h>
static char const* const expected[] = {
  "a$b", "$(FOO)", "$$c", "${d}", "`echo e`", "x'y\"z"
};
int main(int argc, char** argv) {
  int const n = (int)(sizeof(expected) / sizeof(expected[0]));
  int ok = argc == n + 3;
  for (int i = 0; ok && i < n; ++i) {
    ok = strcmp(argv[i + 3], expected[i]) == 0;
  }
  if (!ok) {
    fprintf(stderr, "gen %s: argv differs from the VERBATIM arguments:\n",
            argc > 1 ? argv[1] : "?");
    for (int i = 3; i < argc; ++i) {
      fprintf(stderr, "  argv[%d] = [%s]\n", i, argv[i]);
    }
    return 3;
  }
  FILE* f = fopen(argv[2], "w");
  if (!f) return 4;
  fprintf(f, "int %s_value(void) { return 42; }\n", argv[1]);
  fclose(f);
  return 0;
}
]=])
  file(WRITE "${source_dir}/main.c" [=[
int inline_value(void);
int comment_value(void);
int twice_value(void);
int twice2_value(void);
int subdir_value(void);
int main(void) {
  return inline_value() == 42 && comment_value() == 42 &&
    twice_value() == 42 && twice2_value() == 42 && subdir_value() == 42
    ? 0 : 1;
}
]=])
endfunction()

function(write_custom_depfile_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/make_generated.cmake"
    "file(READ \"\${VISIBLE}\" visible)\n"
    "file(READ \"\${HIDDEN}\" hidden)\n"
    "string(STRIP \"\${visible}\" visible)\n"
    "string(STRIP \"\${hidden}\" hidden)\n"
    "file(WRITE \"\${OUT}\" \"int generated_value(void) { return \${visible} + \${hidden}; }\\n\")\n"
    "file(WRITE \"\${DEP}\" \"\${OUT}: \${VISIBLE} \${HIDDEN}\\n\")\n")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "set(generated \"\${CMAKE_CURRENT_BINARY_DIR}/generated.c\")\n"
    "set(depfile \"\${CMAKE_CURRENT_BINARY_DIR}/generated.d\")\n"
    "add_custom_command(OUTPUT \"\${generated}\"\n"
    "  COMMAND \"\${CMAKE_COMMAND}\" -DOUT=\${generated} -DDEP=\${depfile} -DVISIBLE=${source_dir}/visible.txt -DHIDDEN=${source_dir}/hidden.txt -P \"${source_dir}/make_generated.cmake\"\n"
    "  DEPENDS \"${source_dir}/visible.txt\"\n"
    "  DEPFILE \"\${depfile}\"\n"
    "  WORKING_DIRECTORY \"\${CMAKE_CURRENT_BINARY_DIR}\"\n"
    "  COMMENT \"Generating C source with hidden depfile input\"\n"
    "  VERBATIM)\n"
    "add_executable(depgen main.c \"\${generated}\")\n")
  file(WRITE "${source_dir}/visible.txt" "30\n")
  file(WRITE "${source_dir}/hidden.txt" "12\n")
  file(WRITE "${source_dir}/main.c"
    "int generated_value(void);\n"
    "int main(void) { return generated_value() == 42 ? 0 : 1; }\n")
endfunction()

function(write_builtin_project source_dir project_name install_prefix)
  file(REMOVE_RECURSE "${source_dir}" "${install_prefix}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "include(CTest)\n"
    "set(CPACK_GENERATOR TGZ)\n"
    "set(CPACK_SOURCE_GENERATOR TGZ)\n"
    "set(CPACK_PACKAGE_FILE_NAME reprobuild-builtins-pkg)\n"
    "set(CPACK_SOURCE_PACKAGE_FILE_NAME reprobuild-builtins-src)\n"
    "set(CPACK_SOURCE_IGNORE_FILES \"/builtin-build/;/.git/\")\n"
    "add_executable(instapp main.c)\n"
    "add_test(NAME instapp_runs COMMAND instapp)\n"
    "install(TARGETS instapp RUNTIME DESTINATION bin)\n"
    "include(CPack)\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

function(write_regeneration_project source_dir project_name value)
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(regenapp main.c)\n"
    "target_compile_definitions(regenapp PRIVATE REGEN_VALUE=${value})\n")
  file(WRITE "${source_dir}/main.c"
    "/* regeneration source value ${value} */\n"
    "#ifndef REGEN_VALUE\n"
    "#  error REGEN_VALUE missing\n"
    "#endif\n"
    "int main(void) { return REGEN_VALUE; }\n")
endfunction()

function(write_glob_regeneration_project source_dir project_name with_extra)
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "file(GLOB glob_sources CONFIGURE_DEPENDS \"\${CMAKE_CURRENT_SOURCE_DIR}/*.c\")\n"
    "add_executable(globapp \${glob_sources})\n")
  if(with_extra)
    file(WRITE "${source_dir}/main.c"
      "int base_value(void); int extra_value(void);\n"
      "int main(void) { return base_value() + extra_value() == 9 ? 0 : 1; }\n")
    file(WRITE "${source_dir}/extra.c" "int extra_value(void) { return 4; }\n")
  else()
    file(REMOVE "${source_dir}/extra.c")
    file(WRITE "${source_dir}/main.c"
      "int base_value(void);\n"
      "int main(void) { return base_value() == 5 ? 0 : 1; }\n")
  endif()
  file(WRITE "${source_dir}/base.c" "int base_value(void) { return 5; }\n")
endfunction()

function(versioned_shared_paths binary_dir base out_var)
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(paths
      "${binary_dir}/lib${base}.1.2.3.dylib"
      "${binary_dir}/lib${base}.1.dylib"
      "${binary_dir}/lib${base}.dylib")
  elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
    set(paths
      "${binary_dir}/lib${base}.so.1.2.3"
      "${binary_dir}/lib${base}.so.1"
      "${binary_dir}/lib${base}.so")
  else()
    set(paths "${binary_dir}/${CMAKE_SHARED_LIBRARY_PREFIX}${base}${CMAKE_SHARED_LIBRARY_SUFFIX}")
  endif()
  set(${out_var} "${paths}" PARENT_SCOPE)
endfunction()

function(assert_file_exists path label)
  if(NOT EXISTS "${path}")
    message(FATAL_ERROR "${label} missing expected file: ${path}")
  endif()
endfunction()

function(assert_file_not_exists path label)
  if(EXISTS "${path}")
    message(FATAL_ERROR "${label} unexpectedly produced file: ${path}")
  endif()
endfunction()

# --- MSVC import libraries ------------------------------------------------
# An MSVC-ABI link's import library is an obligatory output. MSVC link.exe
# writes none for an image that exports nothing, so the generator's link
# step creates the empty one lld-link and GNU ld would have written
# (reprobuild-pm spec/CMake-Reprobuild-Generator.md, "Link And Archive
# Actions" > "Import libraries").

# A project with every shape the rule covers. `noexp` is a DLL that exports
# nothing; `withexp` exports withexp_value, so link.exe writes its import
# library itself; `flip` exports flip_value until the test removes the
# export; `plugin_host` is an executable with ENABLE_EXPORTS that exports
# nothing. `app` links against all of them except `flip`, so it only links
# if the import libraries the link step created are usable.
function(write_msvc_import_library_project source_dir)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.29)\n"
    "project(ReprobuildMsvcImportLibrary C)\n"
    "add_library(noexp SHARED noexp.c)\n"
    "add_library(withexp SHARED withexp.c)\n"
    "add_library(flip SHARED flip.c)\n"
    "add_executable(plugin_host host.c)\n"
    "set_target_properties(plugin_host PROPERTIES ENABLE_EXPORTS ON)\n"
    "add_executable(app main.c)\n"
    "target_link_libraries(app PRIVATE noexp withexp plugin_host)\n")
  file(WRITE "${source_dir}/noexp.c"
    "static int noexp_internal = 1;\n"
    "int noexp_unexported(void) { return noexp_internal; }\n")
  file(WRITE "${source_dir}/withexp.c"
    "__declspec(dllexport) int withexp_value(void) { return 42; }\n")
  file(WRITE "${source_dir}/flip.c"
    "__declspec(dllexport) int flip_value(void) { return 7; }\n")
  file(WRITE "${source_dir}/host.c" "int main(void) { return 0; }\n")
  file(WRITE "${source_dir}/main.c"
    "__declspec(dllimport) int withexp_value(void);\n"
    "int main(void) { return withexp_value() == 42 ? 0 : 1; }\n")
endfunction()

# Builds without a RunQuota socket of its own (the Windows cases), through
# the generator's `cmake --build` front end.
function(run_reprobuild_build_without_runquota binary_dir out_var)
  set(env_args)
  if(DEFINED TEST_REPROBUILD_REPRO AND
     NOT "${TEST_REPROBUILD_REPRO}" STREQUAL "")
    require_tool("${TEST_REPROBUILD_REPRO}" "repro")
    list(APPEND env_args "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}")
  endif()
  set(command "${CMAKE_COMMAND}" -E env ${env_args}
    "${CMAKE_COMMAND}" --build "${binary_dir}")
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  set(output "${stdout}\n${stderr}")
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Reprobuild build failed.\n"
      "Command: ${command}\n"
      "Output:\n${output}")
  endif()
  set(${out_var} "${output}" PARENT_SCOPE)
endfunction()

# Asserts that `path` is a COFF import library for `image_stem` (the
# image's file name without extension): an archive (`!<arch>\n`, the
# ar format the PE/COFF specification uses for libraries) carrying that
# image's import descriptor. Every import library has one, including an
# empty one.
#   https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#archive-library-file-format
function(assert_import_library path image_stem label)
  assert_file_exists("${path}" "${label}")
  file(READ "${path}" magic LIMIT 8 HEX)
  if(NOT magic STREQUAL "213c617263683e0a")
    message(FATAL_ERROR "${label}: ${path} is not an archive (starts ${magic}).")
  endif()
  file(STRINGS "${path}" descriptor REGEX "__IMPORT_DESCRIPTOR_${image_stem}")
  if(descriptor STREQUAL "")
    message(FATAL_ERROR
      "${label}: ${path} carries no __IMPORT_DESCRIPTOR_${image_stem}.")
  endif()
endfunction()

# True (in out_var) when the library at `path` imports `symbol`.
function(import_library_names path symbol out_var)
  file(STRINGS "${path}" found REGEX "${symbol}")
  if(found STREQUAL "")
    set(${out_var} FALSE PARENT_SCOPE)
  else()
    set(${out_var} TRUE PARENT_SCOPE)
  endif()
endfunction()

# The checks every build of write_msvc_import_library_project must pass.
function(check_msvc_import_library_build binary_dir label)
  assert_import_library("${binary_dir}/noexp.lib" noexp
    "${label}: exportless DLL")
  import_library_names("${binary_dir}/noexp.lib" noexp_unexported leaked)
  if(leaked)
    message(FATAL_ERROR "${label}: noexp.lib imports a symbol noexp.dll does not export.")
  endif()
  assert_import_library("${binary_dir}/plugin_host.lib" plugin_host
    "${label}: exportless ENABLE_EXPORTS executable")
  # The MSVC librarian writes an export file beside the library it creates;
  # the link step removes it, since it is undeclared and not reproducible.
  # link.exe writes none for an image without exports.
  foreach(stem IN ITEMS noexp plugin_host)
    assert_file_not_exists("${binary_dir}/${stem}.exp"
      "${label}: export file of the created ${stem}.lib")
  endforeach()
  # link.exe wrote withexp's library itself: it carries the export, and
  # link.exe's export file sits beside it. The link step's empty library
  # would have neither.
  assert_import_library("${binary_dir}/withexp.lib" withexp
    "${label}: exporting DLL")
  import_library_names("${binary_dir}/withexp.lib" withexp_value has_export)
  if(NOT has_export)
    message(FATAL_ERROR "${label}: withexp.lib lacks withexp_value; the linker's import library was replaced.")
  endif()
  assert_file_exists("${binary_dir}/withexp.exp" "${label}: link.exe export file")
  # The consumer linked against every import library, including the empty
  # ones; running it proves the image loads with them.
  execute_process(COMMAND "${binary_dir}/app.exe" RESULT_VARIABLE app_result)
  if(NOT app_result EQUAL 0)
    message(FATAL_ERROR "${label}: app.exe exited ${app_result}.")
  endif()
endfunction()

function(write_cxx_modules_project source_dir project_name)
  if(NOT DEFINED TEST_CXX_COMPILER OR "${TEST_CXX_COMPILER}" STREQUAL "")
    message(FATAL_ERROR "TEST_CXX_COMPILER is required for C++20 module gates")
  endif()

  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 4.1)\n"
    "project(${project_name} CXX)\n"
    "set(CMAKE_CXX_STANDARD 20)\n"
    "set(CMAKE_CXX_SCAN_FOR_MODULES ON)\n"
    "add_executable(app main.cpp)\n"
    "target_sources(app PRIVATE FILE_SET CXX_MODULES FILES m.cppm)\n")
  file(WRITE "${source_dir}/m.cppm"
    "export module m;\n"
    "export int answer() { return 42; }\n")
  file(WRITE "${source_dir}/main.cpp"
    "import m;\n"
    "int main() { return answer() == 42 ? 0 : 1; }\n")
endfunction()

# The usual layout of a C++20 module library: the module is provided by a
# library in another directory, and the executable that imports it is a
# different target, so the BMI the importer reads is not built by any of the
# importer's own compiles. The library's module itself imports a module of a
# third target, so that BMI is in turn compiled against another target's.
# `app` links the module library; `app2` reaches it through `wrap`, a library
# with no module of its own, so CMake synthesizes no BMI-only target for
# `app2`, which imports the BMIs the module libraries' own compiles write.
function(write_cxx_modules_linked_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/lib")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 4.1)\n"
    "project(${project_name} CXX)\n"
    "set(CMAKE_CXX_STANDARD 20)\n"
    "set(CMAKE_CXX_SCAN_FOR_MODULES ON)\n"
    "add_subdirectory(lib)\n"
    "add_executable(app main.cpp)\n"
    "target_link_libraries(app PRIVATE mod)\n"
    "add_executable(app2 main.cpp)\n"
    "target_link_libraries(app2 PRIVATE wrap)\n")
  file(WRITE "${source_dir}/lib/CMakeLists.txt"
    "add_library(base STATIC)\n"
    "target_sources(base PUBLIC FILE_SET CXX_MODULES FILES n.cppm)\n"
    "add_library(mod STATIC)\n"
    "target_sources(mod PUBLIC FILE_SET CXX_MODULES FILES m.cppm)\n"
    "target_link_libraries(mod PUBLIC base)\n"
    "add_library(wrap STATIC wrap.cpp)\n"
    "target_link_libraries(wrap PUBLIC mod)\n")
  file(WRITE "${source_dir}/lib/n.cppm"
    "export module n;\n"
    "export int base_value() { return 40; }\n")
  file(WRITE "${source_dir}/lib/m.cppm"
    "export module m;\n"
    "import n;\n"
    "export int answer() { return base_value() + 2; }\n")
  file(WRITE "${source_dir}/lib/wrap.cpp"
    "int wrap_value() { return 0; }\n")
  file(WRITE "${source_dir}/main.cpp"
    "import m;\n"
    "int main() { return answer() == 42 ? 0 : 1; }\n")
endfunction()

# A C++20 module library installed with its module interface and exported,
# as a package ships one, and a project that finds it and imports its module.
# The importing project builds the imported module's BMI itself, from the
# installed interface unit the exported CXX_MODULES file set names.
function(write_cxx_modules_import_projects producer_dir consumer_dir project_name)
  file(REMOVE_RECURSE "${producer_dir}" "${consumer_dir}")
  file(MAKE_DIRECTORY "${producer_dir}" "${consumer_dir}")
  file(WRITE "${producer_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 4.1)\n"
    "project(${project_name}Producer CXX)\n"
    "add_library(mod STATIC)\n"
    "target_sources(mod PUBLIC FILE_SET CXX_MODULES FILES m.cppm)\n"
    "target_compile_features(mod PUBLIC cxx_std_20)\n"
    "install(TARGETS mod EXPORT modTargets\n"
    "  ARCHIVE DESTINATION lib\n"
    "  FILE_SET CXX_MODULES DESTINATION modules)\n"
    "install(EXPORT modTargets NAMESPACE imp::\n"
    "  DESTINATION lib/cmake/modlib FILE modlib-config.cmake\n"
    "  CXX_MODULES_DIRECTORY cxx-modules)\n")
  file(WRITE "${producer_dir}/m.cppm"
    "export module m;\n"
    "export int answer() { return 42; }\n")
  file(WRITE "${consumer_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 4.1)\n"
    "project(${project_name} CXX)\n"
    "set(CMAKE_CXX_STANDARD 20)\n"
    "set(CMAKE_CXX_SCAN_FOR_MODULES ON)\n"
    "find_package(modlib CONFIG REQUIRED)\n"
    "add_executable(app main.cpp)\n"
    "target_link_libraries(app PRIVATE imp::mod)\n")
  file(WRITE "${consumer_dir}/main.cpp"
    "import m;\n"
    "int main() { return answer() == 42 ? 0 : 1; }\n")
endfunction()

# clang++ and clang-scan-deps, the toolchain every C++20 module gate builds
# with, or a skipped support profile for `test_name` when either is missing.
function(resolve_cxx_modules_toolchain test_name compiler_var scanner_var)
  find_program(TEST_CXX_MODULES_COMPILER NAMES clang++)
  find_program(TEST_CXX_MODULES_SCAN_DEPS NAMES clang-scan-deps)
  if(NOT TEST_CXX_MODULES_COMPILER OR NOT TEST_CXX_MODULES_SCAN_DEPS)
    file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
    file(WRITE "${TEST_BINARY_ROOT}/support-profile.txt"
      "${test_name}=skipped\n"
      "reason=clang++ and clang-scan-deps are required for C++20 module scanning\n")
    set(${compiler_var} "" PARENT_SCOPE)
    set(${scanner_var} "" PARENT_SCOPE)
    return()
  endif()
  set(${compiler_var} "${TEST_CXX_MODULES_COMPILER}" PARENT_SCOPE)
  set(${scanner_var} "${TEST_CXX_MODULES_SCAN_DEPS}" PARENT_SCOPE)
endfunction()

# Configures and builds `source_dir` with the Ninja generator and the given
# C++ module toolchain, failing the test when either step fails. `ARGN` is
# passed to the configure.
function(run_cxx_modules_ninja_build source_dir binary_dir ninja compiler scanner)
  file(REMOVE_RECURSE "${binary_dir}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -S "${source_dir}" -B "${binary_dir}" -G Ninja
      "-DCMAKE_MAKE_PROGRAM=${ninja}"
      "-DCMAKE_CXX_COMPILER=${compiler}"
      "-DCMAKE_CXX_COMPILER_CLANG_SCAN_DEPS=${scanner}"
      ${ARGN}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "Ninja configure of ${source_dir} failed.\n${stdout}\n${stderr}")
  endif()
  execute_process(
    COMMAND "${CMAKE_COMMAND}" --build "${binary_dir}"
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "Ninja build of ${source_dir} failed.\n${stdout}\n${stderr}")
  endif()
endfunction()

# What a build that imports module `module` into `importer_source` of target
# `target` must leave behind when the module comes from another target: the
# importer's module map names a BMI of the module, the dynamic graph makes the
# importer's compile depend on an action of another target, and that action
# succeeded before the importer's compile was launched.
function(assert_cxx_module_imported_from_other_target binary_dir target importer_source module build_output label)
  set(importer_object "CMakeFiles/${target}.dir/${importer_source}.o")
  set(modmap "${binary_dir}/${importer_object}.modmap")
  assert_file_exists("${modmap}" "${label} importer module map")
  file(READ "${modmap}" modmap_content)
  # Clang's module map quotes each argument: -fmodule-file="<name>=<bmi>".
  assert_matches("${modmap_content}" "-fmodule-file=\"?${module}=[^\r\n]+"
    "${label} importer module map")
  string(REPLACE "/" "_" importer_action "compile-${target}-${importer_object}")
  file(GLOB fragments "${binary_dir}/CMakeFiles/reprobuild/dyndep/*_${target}-CXX.rbdyn")
  list(LENGTH fragments fragment_count)
  if(NOT fragment_count EQUAL 1)
    message(FATAL_ERROR "${label}: expected one dynamic graph for ${target}, found ${fragment_count}: ${fragments}")
  endif()
  file(READ "${fragments}" fragment)
  string(REPLACE "." "\\." importer_action_regex "${importer_action}")
  string(REGEX MATCH "dep\t${importer_action_regex}\t([^\t\r\n]+)" dep_line "${fragment}")
  set(provider_action "${CMAKE_MATCH_1}")
  if("${provider_action}" STREQUAL "")
    message(FATAL_ERROR "${label}: the dynamic graph gives ${importer_action} no module provider.\n${fragment}")
  endif()
  if("${provider_action}" MATCHES "^[a-z]+-${target}-")
    message(FATAL_ERROR "${label}: ${importer_action} depends on ${provider_action}, an action of ${target} itself.\n${fragment}")
  endif()
  report_path_from_output("${build_output}" report_path)
  file(READ "${report_path}" report)
  assert_report_order("${report}"
    "\"actionId\": \"${provider_action}\",\n      \"event\": \"asSucceeded\""
    "\"actionId\": \"${importer_action}\",\n      \"event\": \"launched\""
    "${label} provider/importer scheduler report")
endfunction()

function(write_fortran_modules_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} Fortran)\n"
    "add_executable(fapp main.f90 mathmod.f90)\n")
  file(WRITE "${source_dir}/mathmod.f90"
    "module mathmod\n"
    "contains\n"
    "  integer function answer()\n"
    "    answer = 42\n"
    "  end function answer\n"
    "end module mathmod\n")
  file(WRITE "${source_dir}/main.f90"
    "program main\n"
    "  use mathmod\n"
    "  if (answer() /= 42) stop 1\n"
    "end program main\n")
endfunction()

function(resolve_fortran_compiler out_var)
  if(DEFINED TEST_FORTRAN_COMPILER AND
      NOT "${TEST_FORTRAN_COMPILER}" STREQUAL "" AND
      NOT "${TEST_FORTRAN_COMPILER}" MATCHES "NOTFOUND$")
    set(${out_var} "${TEST_FORTRAN_COMPILER}" PARENT_SCOPE)
    return()
  endif()
  find_program(found_fortran NAMES gfortran flang ifx ifort)
  if(found_fortran)
    set(${out_var} "${found_fortran}" PARENT_SCOPE)
  else()
    set(${out_var} "" PARENT_SCOPE)
  endif()
endfunction()

function(resolve_swift_compiler out_var)
  if(DEFINED TEST_SWIFT_COMPILER AND
      NOT "${TEST_SWIFT_COMPILER}" STREQUAL "" AND
      NOT "${TEST_SWIFT_COMPILER}" MATCHES "NOTFOUND$")
    set(${out_var} "${TEST_SWIFT_COMPILER}" PARENT_SCOPE)
    return()
  endif()
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(xcode_swift "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc")
    if(EXISTS "${xcode_swift}")
      set(${out_var} "${xcode_swift}" PARENT_SCOPE)
      return()
    endif()
    execute_process(COMMAND xcrun --find swiftc
      OUTPUT_VARIABLE xcrun_swift
      RESULT_VARIABLE xcrun_swift_result
      OUTPUT_STRIP_TRAILING_WHITESPACE
      ERROR_QUIET)
    if(xcrun_swift_result EQUAL 0 AND EXISTS "${xcrun_swift}")
      set(${out_var} "${xcrun_swift}" PARENT_SCOPE)
      return()
    endif()
  endif()
  find_program(found_swift NAMES swiftc)
  if(found_swift)
    set(${out_var} "${found_swift}" PARENT_SCOPE)
  else()
    set(${out_var} "" PARENT_SCOPE)
  endif()
endfunction()

function(swift_config_args out_var swift_compiler)
  set(args "-DCMAKE_Swift_COMPILER=${swift_compiler}" "-DCMAKE_Swift_COMPILER_WORKS=1")
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(xcode_sdk "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk")
    if(EXISTS "${xcode_sdk}")
      list(APPEND args "-DCMAKE_OSX_SYSROOT=${xcode_sdk}")
    else()
      execute_process(COMMAND xcrun --show-sdk-path
        OUTPUT_VARIABLE xcrun_sdk
        RESULT_VARIABLE xcrun_sdk_result
        OUTPUT_STRIP_TRAILING_WHITESPACE
        ERROR_QUIET)
      if(xcrun_sdk_result EQUAL 0 AND EXISTS "${xcrun_sdk}")
        list(APPEND args "-DCMAKE_OSX_SYSROOT=${xcrun_sdk}")
      endif()
    endif()
  endif()
  set(${out_var} "${args}" PARENT_SCOPE)
endfunction()

function(resolve_ispc_compiler out_var)
  if(DEFINED TEST_ISPC_COMPILER AND
      NOT "${TEST_ISPC_COMPILER}" STREQUAL "" AND
      NOT "${TEST_ISPC_COMPILER}" MATCHES "NOTFOUND$")
    set(${out_var} "${TEST_ISPC_COMPILER}" PARENT_SCOPE)
    return()
  endif()
  find_program(found_ispc NAMES ispc)
  if(found_ispc)
    set(${out_var} "${found_ispc}" PARENT_SCOPE)
  else()
    set(${out_var} "" PARENT_SCOPE)
  endif()
endfunction()

function(resolve_cuda_compiler out_var)
  if(DEFINED TEST_CUDA_COMPILER AND
      NOT "${TEST_CUDA_COMPILER}" STREQUAL "" AND
      NOT "${TEST_CUDA_COMPILER}" MATCHES "NOTFOUND$" AND
      (NOT DEFINED TEST_CUDA_COMPILER_ID OR
        "${TEST_CUDA_COMPILER_ID}" STREQUAL "" OR
        "${TEST_CUDA_COMPILER_ID}" STREQUAL "NVIDIA"))
    set(${out_var} "${TEST_CUDA_COMPILER}" PARENT_SCOPE)
    return()
  endif()
  find_program(found_cuda NAMES nvcc)
  if(found_cuda)
    set(${out_var} "${found_cuda}" PARENT_SCOPE)
  else()
    set(${out_var} "" PARENT_SCOPE)
  endif()
endfunction()

function(resolve_clang_cuda_compiler out_var)
  if(DEFINED TEST_CUDA_COMPILER AND
      NOT "${TEST_CUDA_COMPILER}" STREQUAL "" AND
      NOT "${TEST_CUDA_COMPILER}" MATCHES "NOTFOUND$" AND
      (("${TEST_CUDA_COMPILER_ID}" STREQUAL "Clang") OR
       ("${TEST_CUDA_COMPILER_ID}" STREQUAL "AppleClang")))
    set(${out_var} "${TEST_CUDA_COMPILER}" PARENT_SCOPE)
  else()
    set(${out_var} "" PARENT_SCOPE)
  endif()
endfunction()

function(write_swift_profile_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 4.1)\n"
    "cmake_policy(SET CMP0157 NEW)\n"
    "cmake_policy(SET CMP0215 NEW)\n"
    "project(${project_name} Swift)\n"
    "set(CMAKE_Swift_COMPILATION_MODE incremental)\n"
    "set(CMAKE_Swift_NUM_THREADS 2)\n"
    "add_executable(swiftapp main.swift helper.swift)\n"
    "set_source_files_properties(helper.swift PROPERTIES Swift_DEPENDENCIES_FILE \"\${CMAKE_CURRENT_BINARY_DIR}/helper.custom.swiftdeps\" Swift_DIAGNOSTICS_FILE \"\${CMAKE_CURRENT_BINARY_DIR}/helper.custom.dia\")\n")
  file(WRITE "${source_dir}/helper.swift"
    "func answer() -> Int32 { return 42 }\n")
  file(WRITE "${source_dir}/main.swift"
    "#if os(macOS)\n"
    "import Darwin\n"
    "#else\n"
    "import Glibc\n"
    "#endif\n"
    "exit(answer() == 42 ? 0 : 1)\n")
endfunction()

function(write_swift_split_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 4.1)\n"
    "cmake_policy(SET CMP0157 NEW)\n"
    "cmake_policy(SET CMP0215 NEW)\n"
    "project(${project_name} Swift)\n"
    "add_executable(splitapp main.swift helper.swift)\n"
    "set_target_properties(splitapp PROPERTIES Swift_SEPARATE_MODULE_EMISSION ON Swift_MODULE_NAME SplitApp)\n")
  file(WRITE "${source_dir}/helper.swift" "func value() -> Int32 { return 7 }\n")
  file(WRITE "${source_dir}/main.swift"
    "#if os(macOS)\n"
    "import Darwin\n"
    "#else\n"
    "import Glibc\n"
    "#endif\n"
    "exit(value() == 7 ? 0 : 1)\n")
endfunction()

function(write_apple_bundle_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}/Assets" "${source_dir}/FrameworkAssets" "${source_dir}/PluginAssets")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} C)\n"
    "add_executable(bundleapp MACOSX_BUNDLE main.c Assets/data.txt)\n"
    "set_source_files_properties(Assets/data.txt PROPERTIES MACOSX_PACKAGE_LOCATION Resources)\n"
    "set_target_properties(bundleapp PROPERTIES MACOSX_BUNDLE_INFO_PLIST \"${source_dir}/Info.plist.in\" MACOSX_BUNDLE_BUNDLE_NAME ReproBundle MACOSX_BUNDLE_GUI_IDENTIFIER org.reprobuild.bundle)\n"
    "add_library(ReproKit SHARED framework.c framework.h FrameworkAssets/fwdata.txt)\n"
    "set_source_files_properties(FrameworkAssets/fwdata.txt PROPERTIES MACOSX_PACKAGE_LOCATION Resources)\n"
    "set_target_properties(ReproKit PROPERTIES FRAMEWORK TRUE FRAMEWORK_VERSION A PUBLIC_HEADER framework.h MACOSX_FRAMEWORK_INFO_PLIST \"${source_dir}/FrameworkInfo.plist.in\")\n"
    "add_library(reproplug MODULE plug.c PluginAssets/plugdata.txt)\n"
    "set_source_files_properties(PluginAssets/plugdata.txt PROPERTIES MACOSX_PACKAGE_LOCATION Resources)\n"
    "set_target_properties(reproplug PROPERTIES BUNDLE TRUE BUNDLE_EXTENSION bundle MACOSX_BUNDLE_INFO_PLIST \"${source_dir}/PluginInfo.plist.in\")\n")
  file(WRITE "${source_dir}/Info.plist.in"
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>${MACOSX_BUNDLE_EXECUTABLE_NAME}</string><key>CFBundleIdentifier</key><string>${MACOSX_BUNDLE_GUI_IDENTIFIER}</string><key>CFBundleName</key><string>${MACOSX_BUNDLE_BUNDLE_NAME}</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>\n")
  file(WRITE "${source_dir}/FrameworkInfo.plist.in"
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>${MACOSX_FRAMEWORK_NAME}</string><key>CFBundleIdentifier</key><string>org.reprobuild.framework</string><key>CFBundleName</key><string>${MACOSX_FRAMEWORK_NAME}</string><key>CFBundlePackageType</key><string>FMWK</string></dict></plist>\n")
  file(WRITE "${source_dir}/PluginInfo.plist.in"
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
    "<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>${MACOSX_BUNDLE_EXECUTABLE_NAME}</string><key>CFBundleIdentifier</key><string>org.reprobuild.plugin</string><key>CFBundleName</key><string>reproplug</string><key>CFBundlePackageType</key><string>BNDL</string></dict></plist>\n")
  file(WRITE "${source_dir}/Assets/data.txt" "bundle-resource\n")
  file(WRITE "${source_dir}/FrameworkAssets/fwdata.txt" "framework-resource\n")
  file(WRITE "${source_dir}/PluginAssets/plugdata.txt" "plugin-resource\n")
  file(WRITE "${source_dir}/framework.h" "int reprokit_value(void);\n")
  file(WRITE "${source_dir}/framework.c" "int reprokit_value(void) { return 42; }\n")
  file(WRITE "${source_dir}/plug.c" "int reproplug_value(void) { return 7; }\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
endfunction()

function(write_cuda_unavailable_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} CUDA)\n"
    "add_executable(cudaapp main.cu)\n"
    "set_target_properties(cudaapp PROPERTIES CUDA_SEPARABLE_COMPILATION ON CUDA_RESOLVE_DEVICE_SYMBOLS ON)\n")
  file(WRITE "${source_dir}/main.cu" "__global__ void k() {}\nint main() { k<<<1,1>>>(); return 0; }\n")
endfunction()

function(write_cuda_available_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} CUDA)\n"
    "add_library(cudalib STATIC kernels.cu)\n"
    "set_target_properties(cudalib PROPERTIES CUDA_SEPARABLE_COMPILATION ON CUDA_RESOLVE_DEVICE_SYMBOLS ON POSITION_INDEPENDENT_CODE ON)\n"
    "add_executable(cudaapp main.cu)\n"
    "target_link_libraries(cudaapp PRIVATE cudalib)\n"
    "set_target_properties(cudaapp PROPERTIES CUDA_SEPARABLE_COMPILATION ON CUDA_RESOLVE_DEVICE_SYMBOLS ON)\n")
  file(WRITE "${source_dir}/kernels.cu" "__device__ int device_value() { return 42; }\n")
  file(WRITE "${source_dir}/main.cu" "int main() { return 0; }\n")
endfunction()

# An nvcc project whose executable needs its device link step: its kernel
# calls a __device__ function defined in a separately compiled static
# library, so nvlink fails unless the step is given the library. The library
# asks for no device link of its own, which CMake then does not give it. The
# executable launches nothing (no GPU is needed) and prints the kernel's
# presence.
function(write_cuda_device_call_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} CUDA)\n"
    "add_library(cudalib STATIC kernels.cu)\n"
    "set_target_properties(cudalib PROPERTIES CUDA_SEPARABLE_COMPILATION ON POSITION_INDEPENDENT_CODE ON)\n"
    "add_executable(cudaapp main.cu)\n"
    "target_link_libraries(cudaapp PRIVATE cudalib)\n"
    "set_target_properties(cudaapp PROPERTIES CUDA_SEPARABLE_COMPILATION ON)\n")
  file(WRITE "${source_dir}/kernels.cu" "__device__ int device_value() { return 42; }\n")
  file(WRITE "${source_dir}/main.cu"
    "#include <cstdio>\n"
    "extern __device__ int device_value();\n"
    "__global__ void kernel(int* out) { *out = device_value(); }\n"
    "int main() {\n"
    "  void (*launch)(int*) = kernel;\n"
    "  std::printf(\"cuda-device-link %d\\n\", launch != nullptr);\n"
    "  return 0;\n"
    "}\n")
endfunction()

function(write_clang_cuda_available_project source_dir project_name)
  write_cuda_available_project("${source_dir}" "${project_name}")
  file(APPEND "${source_dir}/CMakeLists.txt"
    "set_property(TARGET cudalib cudaapp PROPERTY CUDA_ARCHITECTURES 52)\n")
endfunction()

function(write_ispc_unavailable_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} CXX ISPC)\n"
    "add_executable(ispcapp main.cxx kernel.ispc)\n"
    "set_property(TARGET ispcapp PROPERTY ISPC_INSTRUCTION_SETS sse2-i32x4;sse4-i32x4)\n")
  file(WRITE "${source_dir}/kernel.ispc" "export void fill(uniform int n, uniform int v[], uniform int x) { foreach (i = 0 ... n) v[i] = x; }\n")
  file(WRITE "${source_dir}/main.cxx" "int main() { return 0; }\n")
endfunction()

function(write_ispc_available_project source_dir project_name)
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(${project_name} ISPC)\n"
    "set(CMAKE_ISPC_FLAGS \"--arch=x86\")\n"
    "add_library(ispc_objects OBJECT kernel.ispc)\n"
    "set_property(TARGET ispc_objects PROPERTY ISPC_INSTRUCTION_SETS sse2-i32x4;sse4-i32x4)\n"
    "add_library(ispc_single OBJECT single.ispc)\n"
    "set_property(TARGET ispc_single PROPERTY ISPC_INSTRUCTION_SETS sse2-i32x4)\n")
  file(WRITE "${source_dir}/kernel.ispc" "export void fill(uniform int n, uniform int v[], uniform int x) { foreach (i = 0 ... n) v[i] = x; }\n")
  file(WRITE "${source_dir}/single.ispc" "export void fill_one(uniform int n, uniform int v[], uniform int x) { foreach (i = 0 ... n) v[i] = x; }\n")
endfunction()

# Configures the nvcc project of write_cuda_device_call_project for real
# (CMake identifies nvcc and runs its try_compile checks, including the ABI
# probe, through this generator and repro), builds it with repro and runs it.
#
# PATH holds neither a make program nor nvcc's directory while it does so.
# With make on PATH the generator builds a try_compile project with it
# rather than with repro, so the probes would not run through this generator;
# and the compiler is named only by CMAKE_CUDA_COMPILER, as a project naming
# a toolkit outside PATH does. The filter drops whole PATH entries, which
# suits a Nix shell, where each package has its own bin directory; on a host
# whose /usr/bin holds make it would drop the system tools with it, and the
# configure fails rather than passing untested.
function(run_cuda_available_fixture label cuda_compiler extra_args)
  set(cuda_source_dir "${TEST_BINARY_ROOT}/${label}-src")
  set(cuda_binary_dir "${TEST_BINARY_ROOT}/${label}-build")
  write_cuda_device_call_project("${cuda_source_dir}" ReprobuildCudaAvailable)
  set(saved_path "$ENV{PATH}")
  get_filename_component(cuda_compiler_dir "${cuda_compiler}" DIRECTORY)
  string(REPLACE ":" ";" path_entries "$ENV{PATH}")
  set(kept_entries)
  foreach(entry IN LISTS path_entries)
    if(NOT EXISTS "${entry}/make" AND NOT EXISTS "${entry}/gmake" AND
       NOT EXISTS "${entry}/nvcc" AND NOT entry STREQUAL cuda_compiler_dir)
      list(APPEND kept_entries "${entry}")
    endif()
  endforeach()
  string(JOIN ":" kept_path ${kept_entries})
  set(ENV{PATH} "${kept_path}")
  find_program(cuda_fixture_make NAMES make gmake NO_CACHE NO_CMAKE_PATH NO_CMAKE_ENVIRONMENT_PATH NO_CMAKE_SYSTEM_PATH)
  if(cuda_fixture_make)
    message(FATAL_ERROR "make is still found on the fixture's PATH: ${cuda_fixture_make}")
  endif()
  run_configure("${cuda_source_dir}" "${cuda_binary_dir}" TRUE ""
    "-DCMAKE_CUDA_COMPILER=${cuda_compiler}"
    "-DCMAKE_CUDA_ARCHITECTURES=75"
    ${extra_args})
  # The ABI probe was built by repro, through this generator.
  file(READ "${cuda_binary_dir}/CMakeFiles/CMakeConfigureLog.yaml" cuda_configure_log)
  string(REGEX MATCH "Detecting CUDA compiler ABI info[^\n]*\n(.*)" probe_and_after "${cuda_configure_log}")
  string(REGEX MATCH "Run Build Command\\(s\\): [^\n]*" probe_build_command "${CMAKE_MATCH_1}")
  assert_contains("${probe_build_command}" "${TEST_REPROBUILD_REPRO} build" "CUDA ABI probe build command")
  # CMakeDetermineCompilerABI.cmake records the pointer size only when its
  # probe compiled and linked; a failed probe is otherwise silent.
  file(GLOB cuda_compiler_record "${cuda_binary_dir}/CMakeFiles/*/CMakeCUDACompiler.cmake")
  file(READ "${cuda_compiler_record}" cuda_compiler_text)
  assert_contains("${cuda_compiler_text}" "set(CMAKE_CUDA_SIZEOF_DATA_PTR \"8\")" "CUDA ABI probe")
  file(READ "${cuda_binary_dir}/CMakeFiles/reprobuild/provider.meta" cuda_metadata)
  assert_contains("${cuda_metadata}" "m8_cuda_device_link=generated" "CUDA metadata")
  file(READ "${cuda_binary_dir}/reprobuild.nim" cuda_provider)
  assert_contains("${cuda_provider}" "device-link-cudaapp" "CUDA provider")
  assert_not_contains("${cuda_provider}" "device-link-cudalib" "CUDA provider")
  assert_contains("${cuda_provider}" "cmake_device_link" "CUDA provider")
  file(STRINGS "${cuda_binary_dir}/reprobuild.nim" device_link_line
    REGEX "buildAction\\(\"device-link-cudaapp\"")
  # The device link resolves against the library, after the library's link.
  assert_contains("${device_link_line}" "\"-dlink\"" "CUDA device link")
  assert_contains("${device_link_line}" "\"libcudalib.a\"" "CUDA device link")
  assert_contains("${device_link_line}" "deps = @[\"compile-cudaapp-CMakeFiles_cudaapp.dir_main.cu.o\", \"link-cudalib\"]" "CUDA device link")
  # The image is linked by the host link launcher, not by nvcc.
  file(STRINGS "${cuda_compiler_record}" launcher_line REGEX "^set\\(CMAKE_CUDA_HOST_LINK_LAUNCHER ")
  string(REGEX REPLACE "^set\\(CMAKE_CUDA_HOST_LINK_LAUNCHER \"([^\"]*)\"\\)$" "\\1" launcher "${launcher_line}")
  if("${launcher}" STREQUAL "")
    message(FATAL_ERROR "CMake recorded no CUDA host link launcher: ${launcher_line}")
  endif()
  file(STRINGS "${cuda_binary_dir}/reprobuild.nim" link_line
    REGEX "buildAction\\(\"link-cudaapp\"")
  assert_contains("${link_line}" "inlineExecCall(@[\"${launcher}\"" "CUDA link")
  file(READ "${cuda_binary_dir}/CMakeFiles/reprobuild/clean.manifest" cuda_clean)
  assert_contains("${cuda_clean}" "cmake_device_link" "CUDA clean manifest")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${cuda_binary_dir}" "cudaapp" "${runquota_socket}" cuda_output)
  stop_runquota("${runquota_pid}")
  # The scheduler ran the device link edge.
  report_path_from_output("${cuda_output}" cuda_report_path)
  file(READ "${cuda_report_path}" cuda_report)
  assert_contains("${cuda_report}" "device-link-cudaapp" "CUDA scheduler report")
  # It resolved the kernel's call against the library: the device-link
  # object defines the library's __device__ function. Without the library
  # nvlink only warns and still writes an object, which does not.
  set(device_link_object "${cuda_binary_dir}/CMakeFiles/cudaapp.dir/cmake_device_link.o")
  assert_file_exists("${device_link_object}" "CUDA device link object")
  file(STRINGS "${device_link_object}" device_value_symbol REGEX "_Z12device_valuev")
  if(NOT device_value_symbol)
    message(FATAL_ERROR "The device link did not resolve device_value() from libcudalib.a: ${device_link_object}")
  endif()
  execute_process(
    COMMAND "${cuda_binary_dir}/cudaapp"
    OUTPUT_VARIABLE run_stdout
    ERROR_VARIABLE run_stderr
    RESULT_VARIABLE run_result
    ENCODING UTF8)
  if(NOT run_result EQUAL 0 OR NOT run_stdout STREQUAL "cuda-device-link 1\n")
    message(FATAL_ERROR
      "The CUDA executable did not run correctly.\n"
      "stdout:\n${run_stdout}\n"
      "stderr:\n${run_stderr}")
  endif()
  set(ENV{PATH} "${saved_path}")
endfunction()

function(run_clang_cuda_available_fixture label clang_cuda_compiler)
  set(cuda_source_dir "${TEST_BINARY_ROOT}/${label}-src")
  set(cuda_binary_dir "${TEST_BINARY_ROOT}/${label}-build")
  write_clang_cuda_available_project("${cuda_source_dir}" ReprobuildClangCudaAvailable)
  run_configure("${cuda_source_dir}" "${cuda_binary_dir}" TRUE ""
    "-DCMAKE_CUDA_COMPILER=${clang_cuda_compiler}"
    "-DCMAKE_CUDA_ARCHITECTURES=52"
    "-DCMAKE_REPROBUILD_CUDA_PROFILE=ClangFatbinary")
  file(READ "${cuda_binary_dir}/CMakeFiles/reprobuild/provider.meta" cuda_metadata)
  assert_contains("${cuda_metadata}" "m8_cuda_clang_fatbinary=generated" "Clang CUDA metadata")
  file(READ "${cuda_binary_dir}/reprobuild.nim" cuda_provider)
  foreach(expected IN ITEMS
      "cuda-device-link-cudalib-sm-52"
      "cuda-fatbinary-cudalib"
      "cuda-registration-stub-cudalib"
      "cmake_cuda_fatbin.h"
      "cmake_cuda_register.h")
    assert_contains("${cuda_provider}" "${expected}" "Clang CUDA provider")
  endforeach()
  file(READ "${cuda_binary_dir}/CMakeFiles/reprobuild/clean.manifest" cuda_clean)
  assert_contains("${cuda_clean}" "cmake_cuda_fatbin.h" "Clang CUDA clean manifest")
  assert_contains("${cuda_clean}" "cmake_cuda_register.h" "Clang CUDA clean manifest")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${cuda_binary_dir}" "cudaapp" "${runquota_socket}" cuda_output)
  stop_runquota("${runquota_pid}")
  report_path_from_output("${cuda_output}" cuda_report_path)
  file(READ "${cuda_report_path}" cuda_report)
  assert_contains("${cuda_report}" "cuda-registration-stub-cudalib" "Clang CUDA scheduler report")
endfunction()

function(run_ispc_available_fixture label ispc_compiler)
  set(ispc_source_dir "${TEST_BINARY_ROOT}/${label}-src")
  set(ispc_binary_dir "${TEST_BINARY_ROOT}/${label}-build")
  write_ispc_available_project("${ispc_source_dir}" ReprobuildIspcAvailable)
  run_configure("${ispc_source_dir}" "${ispc_binary_dir}" TRUE ""
    "-DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}"
    "-DCMAKE_ISPC_COMPILER=${ispc_compiler}")
  file(READ "${ispc_binary_dir}/CMakeFiles/reprobuild/provider.meta" ispc_metadata)
  assert_contains("${ispc_metadata}" "m8_ispc_multiple_outputs=generated" "ISPC metadata")
  # With several ISPC_INSTRUCTION_SETS, ispc writes one object per target
  # beside the `-o` object, naming each by inserting `_<isa>` before the
  # extension of the `-o` name: `-o kernel.ispc.o` yields
  # `kernel.ispc_sse2.o` and `kernel.ispc_sse4.o` (CMake computes the same
  # names in `ComputeISPCExtraObjects`). The ISA is the part of each
  # instruction set before its `-i32x4` width. Each name is matched as a
  # prefix ending in `.o`, so it also matches a Windows `.obj`.
  set(ispc_object_dir "CMakeFiles/ispc_objects.dir")
  set(ispc_extra_objects
    "${ispc_object_dir}/kernel.ispc_sse2.o"
    "${ispc_object_dir}/kernel.ispc_sse4.o")
  # ispc also writes one header per target beside the `-h` header, naming
  # each the same way: `-h kernel_ispc.h` yields `kernel_ispc_sse2.h` and
  # `kernel_ispc_sse4.h`. They are generated headers, so they are declared
  # outputs of the compile and clean-manifest entries like the objects.
  set(ispc_headers
    "${ispc_object_dir}/kernel_ispc.h"
    "${ispc_object_dir}/kernel_ispc_sse2.h"
    "${ispc_object_dir}/kernel_ispc_sse4.h")
  file(READ "${ispc_binary_dir}/reprobuild.nim" ispc_provider)
  file(READ "${ispc_binary_dir}/CMakeFiles/reprobuild/clean.manifest" ispc_clean)
  foreach(ispc_declared IN LISTS ispc_headers ispc_extra_objects)
    assert_contains("${ispc_provider}" "${ispc_declared}" "ISPC provider")
    assert_contains("${ispc_clean}" "${ispc_declared}" "ISPC clean manifest")
  endforeach()
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${ispc_binary_dir}" "ispc_objects" "${runquota_socket}" ispc_output)
  stop_runquota("${runquota_pid}")
  # The declared names are the files ispc wrote: a declared output no file
  # has would otherwise pass every text assertion above.
  foreach(ispc_extra_object IN LISTS ispc_extra_objects)
    file(GLOB ispc_written "${ispc_binary_dir}/${ispc_extra_object}"
      "${ispc_binary_dir}/${ispc_extra_object}bj")
    if(ispc_written STREQUAL "")
      message(FATAL_ERROR
        "ISPC build did not write the declared object "
        "${ispc_binary_dir}/${ispc_extra_object}[bj].\n${ispc_output}")
    endif()
  endforeach()
  foreach(ispc_header IN LISTS ispc_headers)
    if(NOT EXISTS "${ispc_binary_dir}/${ispc_header}")
      message(FATAL_ERROR
        "ISPC build did not write the declared header "
        "${ispc_binary_dir}/${ispc_header}.\n${ispc_output}")
    endif()
  endforeach()
  report_path_from_output("${ispc_output}" ispc_report_path)
  file(READ "${ispc_report_path}" ispc_report)
  assert_contains("${ispc_report}" "compile-ispc_objects" "ISPC scheduler report")
  # For a single instruction set ispc writes only the `-o` object and the
  # `-h` header, with no per-target object or header, so none is declared
  # or cleaned, and the target links no object that does not exist.
  set(ispc_single_dir "CMakeFiles/ispc_single.dir")
  foreach(ispc_absent IN ITEMS
      "${ispc_single_dir}/single.ispc_sse2.o"
      "${ispc_single_dir}/single_ispc_sse2.h")
    assert_not_contains("${ispc_provider}" "${ispc_absent}" "ISPC provider")
    assert_not_contains("${ispc_clean}" "${ispc_absent}" "ISPC clean manifest")
  endforeach()
  foreach(ispc_declared IN ITEMS
      "${ispc_single_dir}/single.ispc.o"
      "${ispc_single_dir}/single_ispc.h")
    assert_contains("${ispc_provider}" "${ispc_declared}" "ISPC provider")
  endforeach()
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${ispc_binary_dir}" "ispc_single" "${runquota_socket}" ispc_single_output)
  stop_runquota("${runquota_pid}")
  file(GLOB ispc_single_written
    "${ispc_binary_dir}/${ispc_single_dir}/single.ispc_*"
    "${ispc_binary_dir}/${ispc_single_dir}/single_ispc_*")
  if(NOT ispc_single_written STREQUAL "")
    message(FATAL_ERROR
      "ISPC wrote per-target files for one instruction set: "
      "${ispc_single_written}")
  endif()
  if(NOT EXISTS "${ispc_binary_dir}/${ispc_single_dir}/single_ispc.h")
    message(FATAL_ERROR
      "ISPC build did not write ${ispc_single_dir}/single_ispc.h.\n"
      "${ispc_single_output}")
  endif()
endfunction()

function(find_module_scan_wrapper binary_dir needle out_var)
  file(GLOB wrappers "${binary_dir}/CMakeFiles/reprobuild/bin/*scan*")
  foreach(wrapper IN LISTS wrappers)
    file(READ "${wrapper}" content)
    string(FIND "${content}" "${needle}" found)
    if(NOT found EQUAL -1)
      set(${out_var} "${wrapper}" PARENT_SCOPE)
      return()
    endif()
  endforeach()
  message(FATAL_ERROR "Could not find scan wrapper containing '${needle}' in ${binary_dir}")
endfunction()

function(assert_report_order report first second label)
  string(FIND "${report}" "${first}" first_pos)
  string(FIND "${report}" "${second}" second_pos)
  if(first_pos EQUAL -1 OR second_pos EQUAL -1)
    set(report_compact "${report}")
    set(first_compact "${first}")
    set(second_compact "${second}")
    string(REGEX REPLACE "[ \t\r\n]+" "" report_compact "${report_compact}")
    string(REGEX REPLACE "[ \t\r\n]+" "" first_compact "${first_compact}")
    string(REGEX REPLACE "[ \t\r\n]+" "" second_compact "${second_compact}")
    string(FIND "${report_compact}" "${first_compact}" first_pos)
    string(FIND "${report_compact}" "${second_compact}" second_pos)
  endif()
  if(first_pos EQUAL -1 OR second_pos EQUAL -1 OR NOT first_pos LESS second_pos)
    message(FATAL_ERROR
      "${label} did not contain expected ordering.\n"
      "first: ${first}\n"
      "second: ${second}\n"
      "report:\n${report}")
  endif()
endfunction()

function(m11_support_line text)
  file(APPEND "${TEST_BINARY_ROOT}/support-profile.txt" "${text}\n")
endfunction()

function(m11_project_field key field out_var)
  include("${CMAKE_CURRENT_LIST_DIR}/real-project-locks.cmake")
  set(var_name "M11_PROJECT_${key}_${field}")
  if(DEFINED ${var_name})
    set(${out_var} "${${var_name}}" PARENT_SCOPE)
  else()
    set(${out_var} "" PARENT_SCOPE)
  endif()
endfunction()

function(run_m11_submode mode)
  set(sub_root "${TEST_BINARY_ROOT}/${mode}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}"
      -DCMAKE_COMMAND=${CMAKE_COMMAND}
      -DTEST_MODE=${mode}
      -DTEST_BINARY_ROOT=${sub_root}
      -DTEST_C_COMPILER=${TEST_C_COMPILER}
      -DTEST_CXX_COMPILER=${TEST_CXX_COMPILER}
      -DTEST_FORTRAN_COMPILER=${TEST_FORTRAN_COMPILER}
      -DTEST_REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}
      -DTEST_REPROBUILD_REPO=${TEST_REPROBUILD_REPO}
      -DTEST_REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}
      -DTEST_RUNQUOTAD=${TEST_RUNQUOTAD}
      -P "${CMAKE_CURRENT_LIST_FILE}"
    OUTPUT_VARIABLE sub_stdout
    ERROR_VARIABLE sub_stderr
    RESULT_VARIABLE sub_result
    ENCODING UTF8)
  file(WRITE "${sub_root}.log" "${sub_stdout}\n${sub_stderr}")
  if(NOT sub_result EQUAL 0)
    message(FATAL_ERROR
      "M11 submode ${mode} failed; see ${sub_root}.log\n"
      "${sub_stdout}\n${sub_stderr}")
  endif()
endfunction()

function(configure_imported_runcmake_fixture suite case bin_var)
  set(src "${CMAKE_CURRENT_LIST_DIR}/../${suite}")
  set(bin "${TEST_BINARY_ROOT}/upstream-${suite}-${case}")
  file(REMOVE_RECURSE "${bin}")
  file(MAKE_DIRECTORY "${bin}")
  string(RANDOM LENGTH 16 ALPHABET "0123456789abcdef" compat_nonce)
  set(configure_args ${ARGN})
  execute_process(
    COMMAND "${CMAKE_COMMAND}"
      -S "${src}"
      -B "${bin}"
      -G Reprobuild
      -DRunCMake_TEST=${case}
      -DCMAKE_BUILD_TYPE=Debug
      -DCMAKE_C_COMPILER=${TEST_C_COMPILER}
      -DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}
      "-DCMAKE_C_FLAGS=-DREPROBUILD_COMPAT_NONCE=${compat_nonce}"
      "-DCMAKE_CXX_FLAGS=-DREPROBUILD_COMPAT_NONCE=${compat_nonce}"
      -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
      ${configure_args}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Imported RunCMake fixture failed to configure: ${suite}/${case}\n"
      "stdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
  file(READ "${bin}/CMakeFiles/reprobuild/provider.meta" metadata)
  assert_contains("${metadata}" "generator=Reprobuild" "${suite}/${case} metadata")
  set(${bin_var} "${bin}" PARENT_SCOPE)
endfunction()

function(run_imported_runcmake_configure suite case)
  configure_imported_runcmake_fixture("${suite}" "${case}" bin ${ARGN})
  m11_support_line("upstream:${suite}/${case}=ran-configure generator=Reprobuild")
endfunction()

function(run_imported_runcmake_fixture suite case target)
  set(options NO_DEPFILE NONCACHEABLE)
  set(oneValueArgs CONFIG)
  set(multiValueArgs CONFIGURE_ARGS)
  cmake_parse_arguments(RIRF "${options}" "${oneValueArgs}" "${multiValueArgs}" ${ARGN})

  configure_imported_runcmake_fixture("${suite}" "${case}" bin ${RIRF_CONFIGURE_ARGS})
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool console=1")
  if("${RIRF_CONFIG}" STREQUAL "")
    run_build("${bin}" "${target}" "${runquota_socket}" first_output)
    report_path_from_output("${first_output}" first_report_path)
    file(READ "${first_report_path}" first_report)
    if(NOT RIRF_NONCACHEABLE)
      run_build("${bin}" "${target}" "${runquota_socket}" second_output)
    endif()
  else()
    run_build_config("${bin}" "${RIRF_CONFIG}" "${target}" "${runquota_socket}" first_output)
    report_path_from_output("${first_output}" first_report_path)
    file(READ "${first_report_path}" first_report)
    if(NOT RIRF_NONCACHEABLE)
      run_build_config("${bin}" "${RIRF_CONFIG}" "${target}" "${runquota_socket}" second_output)
    endif()
  endif()
  stop_runquota("${runquota_pid}")
  assert_contains("${first_report}" "\"runQuotaSocket\": \"${runquota_socket}\"" "${suite}/${case} first report")
  assert_contains("${first_report}" "\"evidence\"" "${suite}/${case} report")
  if(NOT RIRF_NONCACHEABLE)
    report_path_from_output("${second_output}" report_path)
    file(READ "${report_path}" report)
    assert_contains("${second_output}" "status=asCacheHit" "${suite}/${case} second build cache evidence")
    assert_contains("${report}" "\"cacheDecision\": \"cdHit\"" "${suite}/${case} cache report")
  endif()
  if(NOT RIRF_NO_DEPFILE)
    assert_contains("${first_output}" "evidence=depfile:" "${suite}/${case} first build dependency evidence")
    if(RIRF_NONCACHEABLE)
      assert_contains("${first_report}" "\"depfileInputs\"" "${suite}/${case} dependency report")
    else()
      assert_contains("${report}" "\"depfileInputs\"" "${suite}/${case} dependency report")
    endif()
  endif()
  if("${RIRF_CONFIG}" STREQUAL "")
    m11_support_line("upstream:${suite}/${case}=ran-build target=${target} generator=Reprobuild")
  else()
    m11_support_line("upstream:${suite}/${case}=ran-build config=${RIRF_CONFIG} target=${target} generator=Reprobuild")
  endif()
endfunction()

function(run_imported_runcmake_rerun_ninja)
  set(src "${CMAKE_CURRENT_LIST_DIR}/../Configure")
  set(bin "${TEST_BINARY_ROOT}/upstream-Configure-RerunCMakeNinja")
  file(REMOVE_RECURSE "${bin}")
  file(MAKE_DIRECTORY "${bin}")
  string(RANDOM LENGTH 16 ALPHABET "0123456789abcdef" compat_nonce)
  file(WRITE "${bin}/input.txt" "before\n")
  execute_process(
    COMMAND "${CMAKE_COMMAND}"
      -S "${src}"
      -B "${bin}"
      -G Reprobuild
      -DRunCMake_TEST=RerunCMakeNinja
      -DCMAKE_BUILD_TYPE=Debug
      -DCMAKE_C_COMPILER=${TEST_C_COMPILER}
      -DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}
      "-DCMAKE_C_FLAGS=-DREPROBUILD_COMPAT_NONCE=${compat_nonce}"
      "-DCMAKE_CXX_FLAGS=-DREPROBUILD_COMPAT_NONCE=${compat_nonce}"
      -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Imported RunCMake fixture failed to configure: Configure/RerunCMakeNinja\n"
      "stdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
  file(READ "${bin}/CMakeFiles/reprobuild/provider.meta" metadata)
  assert_contains("${metadata}" "generator=Reprobuild" "Configure/RerunCMakeNinja metadata")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${bin}" "" "${runquota_socket}" first_output)
  execute_process(COMMAND "${CMAKE_COMMAND}" -E sleep 1.1)
  file(REMOVE "${bin}/cmake_install.cmake")
  file(WRITE "${bin}/input.txt" "after\n")
  run_build("${bin}" "" "${runquota_socket}" second_output)
  stop_runquota("${runquota_pid}")
  file(READ "${bin}/stamp.txt" stamp_content)
  assert_contains("${stamp_content}" "after" "Configure/RerunCMakeNinja regenerated stamp")
  report_path_from_output("${second_output}" report_path)
  file(READ "${report_path}" report)
  assert_contains("${report}" "\"runQuotaSocket\": \"${runquota_socket}\"" "Configure/RerunCMakeNinja report")
  m11_support_line("upstream:Configure/RerunCMakeNinja=ran-rerun-build generator=Reprobuild")
endfunction()

function(run_imported_runcmake_rerun_ninja_configure)
  set(src "${CMAKE_CURRENT_LIST_DIR}/../Configure")
  set(bin "${TEST_BINARY_ROOT}/upstream-Configure-RerunCMakeNinja")
  file(REMOVE_RECURSE "${bin}")
  file(MAKE_DIRECTORY "${bin}")
  file(WRITE "${bin}/input.txt" "configure-only\n")
  execute_process(
    COMMAND "${CMAKE_COMMAND}"
      -S "${src}"
      -B "${bin}"
      -G Reprobuild
      -DRunCMake_TEST=RerunCMakeNinja
      -DCMAKE_BUILD_TYPE=Debug
      -DCMAKE_C_COMPILER=${TEST_C_COMPILER}
      -DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}
      -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "Imported RunCMake fixture failed to configure: Configure/RerunCMakeNinja\n"
      "stdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
  file(READ "${bin}/CMakeFiles/reprobuild/provider.meta" metadata)
  assert_contains("${metadata}" "generator=Reprobuild" "Configure/RerunCMakeNinja metadata")
  m11_support_line("upstream:Configure/RerunCMakeNinja=ran-configure generator=Reprobuild")
endfunction()

function(require_m11_locked_project key)
  include("${CMAKE_CURRENT_LIST_DIR}/real-project-locks.cmake")
  foreach(field IN ITEMS NAME VERSION PROFILE URL SHA256 SOURCE_SUBDIR BUILD_TARGET INSTALL_TARGET)
    m11_project_field("${key}" "${field}" value)
    if("${value}" STREQUAL "")
      message(FATAL_ERROR
        "M11 real-project lock for '${key}' is missing ${field}. "
        "Runnable locked projects must have complete immutable source metadata.")
    endif()
  endforeach()
endfunction()

function(download_m11_project key out_source out_archive)
  require_m11_locked_project("${key}")
  m11_project_field("${key}" URL url)
  m11_project_field("${key}" SHA256 sha)
  m11_project_field("${key}" SOURCE_SUBDIR subdir)
  set(archive "${TEST_BINARY_ROOT}/source-cache/${key}.tar.gz")
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}/source-cache")
  if(NOT EXISTS "${archive}")
    find_program(M11_CURL curl)
    if(NOT M11_CURL)
      message(FATAL_ERROR "curl is required to fetch pinned ${key} source archive")
    endif()
    execute_process(
      COMMAND "${M11_CURL}" -L --fail --silent --show-error -o "${archive}" "${url}"
      RESULT_VARIABLE download_code
      OUTPUT_VARIABLE download_stdout
      ERROR_VARIABLE download_stderr
      ENCODING UTF8)
    if(NOT download_code EQUAL 0)
      message(FATAL_ERROR
        "Could not fetch pinned ${key} source archive.\n"
        "url=${url}\nstdout=${download_stdout}\nstderr=${download_stderr}")
    endif()
  endif()
  file(SHA256 "${archive}" actual_sha)
  if(NOT "${actual_sha}" STREQUAL "${sha}")
    message(FATAL_ERROR
      "Pinned ${key} archive hash mismatch.\n"
      "expected=${sha}\nactual=${actual_sha}\narchive=${archive}")
  endif()
  set(unpack_root "${TEST_BINARY_ROOT}/sources/${key}")
  file(REMOVE_RECURSE "${unpack_root}")
  file(MAKE_DIRECTORY "${unpack_root}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E tar xzf "${archive}"
    WORKING_DIRECTORY "${unpack_root}"
    RESULT_VARIABLE extract_result
    OUTPUT_VARIABLE extract_stdout
    ERROR_VARIABLE extract_stderr
    ENCODING UTF8)
  if(NOT extract_result EQUAL 0)
    message(FATAL_ERROR
      "Could not extract pinned ${key} archive.\n"
      "${extract_stdout}\n${extract_stderr}")
  endif()
  set(${out_source} "${unpack_root}/${subdir}" PARENT_SCOPE)
  set(${out_archive} "${archive}" PARENT_SCOPE)
endfunction()

function(run_cmake_project_build generator binary_dir target label)
  set(command "${CMAKE_COMMAND}" --build "${binary_dir}")
  if(NOT "${target}" STREQUAL "")
    list(APPEND command --target "${target}")
  endif()
  execute_process(
    COMMAND ${command}
    RESULT_VARIABLE result
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "${generator} ${label} failed for ${binary_dir}.\n"
      "command=${command}\nstdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
endfunction()

function(run_cmake_project_build_expect_failure generator binary_dir target label failure_needle)
  set(command "${CMAKE_COMMAND}" --build "${binary_dir}")
  if(NOT "${target}" STREQUAL "")
    list(APPEND command --target "${target}")
  endif()
  execute_process(
    COMMAND ${command}
    RESULT_VARIABLE result
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    ENCODING UTF8)
  if(result EQUAL 0)
    message(FATAL_ERROR
      "${generator} ${label} unexpectedly succeeded for ${binary_dir}.\n"
      "command=${command}\nstdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
  set(combined "${stdout}\n${stderr}")
  assert_contains("${combined}" "${failure_needle}" "${generator} expected ${label} failure")
endfunction()

function(configure_with_generator generator source_dir binary_dir)
  file(REMOVE_RECURSE "${binary_dir}")
  set(command
    "${CMAKE_COMMAND}"
    -S "${source_dir}"
    -B "${binary_dir}"
    -G "${generator}"
    -DCMAKE_BUILD_TYPE=Debug
    -DCMAKE_C_COMPILER=${TEST_C_COMPILER}
    -DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}
    -DCMAKE_INSTALL_PREFIX=${binary_dir}-install
    -DCMAKE_EXPORT_COMPILE_COMMANDS=ON)
  if("${generator}" STREQUAL "Ninja")
    find_program(M11_NINJA ninja)
    if(NOT M11_NINJA)
      file(GLOB M11_NIX_NINJA "/nix/store/*ninja*/bin/ninja")
      list(SORT M11_NIX_NINJA)
      if(M11_NIX_NINJA)
        list(GET M11_NIX_NINJA 0 M11_NINJA)
      endif()
    endif()
    if(NOT M11_NINJA)
      message(FATAL_ERROR "Ninja build tool is required for M11 real-project comparison")
    endif()
    list(APPEND command -DCMAKE_MAKE_PROGRAM=${M11_NINJA})
  endif()
  foreach(arg IN LISTS ARGN)
    list(APPEND command "${arg}")
  endforeach()
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR
      "${generator} configure failed for ${source_dir}\n"
      "command=${command}\nstdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
endfunction()

function(configure_with_generator_expect_failure generator source_dir binary_dir failure_needle)
  file(REMOVE_RECURSE "${binary_dir}")
  set(command
    "${CMAKE_COMMAND}"
    -S "${source_dir}"
    -B "${binary_dir}"
    -G "${generator}"
    -DCMAKE_BUILD_TYPE=Debug
    -DCMAKE_C_COMPILER=${TEST_C_COMPILER}
    -DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}
    -DCMAKE_INSTALL_PREFIX=${binary_dir}-install
    -DCMAKE_EXPORT_COMPILE_COMMANDS=ON)
  foreach(arg IN LISTS ARGN)
    list(APPEND command "${arg}")
  endforeach()
  execute_process(
    COMMAND ${command}
    OUTPUT_VARIABLE stdout
    ERROR_VARIABLE stderr
    RESULT_VARIABLE result
    ENCODING UTF8)
  if(result EQUAL 0)
    message(FATAL_ERROR
      "${generator} configure unexpectedly succeeded for ${source_dir}\n"
      "command=${command}\nstdout:\n${stdout}\nstderr:\n${stderr}")
  endif()
  set(combined "${stdout}\n${stderr}")
  assert_contains("${combined}" "${failure_needle}" "${generator} expected configure failure")
endfunction()

function(assert_m11_project_outputs key ninja_bin rb_bin)
  m11_project_field("${key}" BUILD_OUTPUTS build_outputs)
  m11_project_field("${key}" INSTALL_OUTPUTS install_outputs)
  foreach(output IN LISTS build_outputs)
    assert_file_exists("${rb_bin}/${output}" "${key} Reprobuild build output")
    assert_file_exists("${ninja_bin}/${output}" "${key} Ninja build output")
  endforeach()
  foreach(output IN LISTS install_outputs)
    set(rb_output "${rb_bin}-install/${output}")
    set(ninja_output "${ninja_bin}-install/${output}")
    if(output MATCHES "^lib/" AND NOT EXISTS "${rb_output}")
      string(REGEX REPLACE "^lib/" "lib64/" output64 "${output}")
      set(rb_output "${rb_bin}-install/${output64}")
    endif()
    if(output MATCHES "^lib/" AND NOT EXISTS "${ninja_output}")
      string(REGEX REPLACE "^lib/" "lib64/" output64 "${output}")
      set(ninja_output "${ninja_bin}-install/${output64}")
    endif()
    assert_file_exists("${rb_output}" "${key} Reprobuild install")
    assert_file_exists("${ninja_output}" "${key} Ninja install")
  endforeach()
endfunction()

function(assert_m11_compile_commands key ninja_bin rb_bin)
  m11_project_field("${key}" COMPILE_COMMAND_NEEDLE needle)
  if("${needle}" STREQUAL "")
    return()
  endif()
  file(READ "${rb_bin}/compile_commands.json" rb_compile_commands)
  file(READ "${ninja_bin}/compile_commands.json" ninja_compile_commands)
  assert_contains("${rb_compile_commands}" "${needle}" "${key} Reprobuild compile commands")
  assert_contains("${ninja_compile_commands}" "${needle}" "${key} Ninja compile commands")
endfunction()

function(assert_m11_reprobuild_evidence key rb_first rb_second runquota_socket rb_first_report_snapshot)
  m11_project_field("${key}" EXPECT_COMPILE_ACTIONS expect_compile_actions)
  if(expect_compile_actions)
    report_path_from_output("${rb_second}" rb_report_path)
    file(READ "${rb_first_report_snapshot}" rb_first_report)
    file(READ "${rb_report_path}" rb_report)
    assert_contains("${rb_first_report}" "\"runQuotaSocket\": \"${runquota_socket}\"" "${key} RunQuota report")
    assert_contains("${rb_second}" "status=asCacheHit" "${key} second build cache evidence")
    assert_contains("${rb_first}" "evidence=depfile:" "${key} first build dependency evidence")
    assert_contains("${rb_report}" "\"cacheDecision\": \"cdHit\"" "${key} cache report")
    assert_contains("${rb_report}" "\"depfileInputs\"" "${key} dependency evidence report")
  else()
    assert_contains("${rb_second}" "runQuotaSocket:" "${key} RunQuota output")
    assert_contains("${rb_second}" "scheduler: actions=0" "${key} header-only scheduler output")
  endif()
endfunction()

function(run_m11_real_project key)
  require_m11_locked_project("${key}")
  download_m11_project("${key}" project_src project_archive)
  m11_project_field("${key}" CONFIGURE_ARGS project_args)
  m11_project_field("${key}" BUILD_TARGET build_target)
  m11_project_field("${key}" INSTALL_TARGET install_target)
  m11_project_field("${key}" PROFILE profile)
  m11_project_field("${key}" SHA256 project_sha)

  set(ninja_bin "${TEST_BINARY_ROOT}/${key}-ninja-build")
  configure_with_generator("Ninja" "${project_src}" "${ninja_bin}" ${project_args})
  m11_project_field("${key}" EXPECT_NINJA_BUILD_FAILURE expect_ninja_build_failure)
  if(expect_ninja_build_failure)
    m11_project_field("${key}" EXPECT_NINJA_BUILD_FAILURE_NEEDLE failure_needle)
    if("${failure_needle}" STREQUAL "")
      message(FATAL_ERROR "${key} expected Ninja build failure is missing failure needle")
    endif()
    run_cmake_project_build_expect_failure("Ninja" "${ninja_bin}" "${build_target}" "build" "${failure_needle}")
    set(rb_bin "${TEST_BINARY_ROOT}/${key}-reprobuild-build")
    configure_with_generator("Reprobuild" "${project_src}" "${rb_bin}" ${project_args})
    file(READ "${rb_bin}/CMakeFiles/reprobuild/provider.meta" metadata)
    assert_contains("${metadata}" "generator=Reprobuild" "${key} provider metadata")
    m11_support_line("real-project:${key}=host-toolchain-unavailable profile=${profile} archive=${project_archive} sha256=${project_sha} ninja-build-failure=${failure_needle} reprobuild-configure=ran")
    return()
  endif()
  run_cmake_project_build("Ninja" "${ninja_bin}" "${build_target}" "build")
  run_cmake_project_build("Ninja" "${ninja_bin}" "${install_target}" "install")

  m11_project_field("${key}" EXPECT_REPROBUILD_CONFIGURE_FAILURE expect_reprobuild_configure_failure)
  if(expect_reprobuild_configure_failure)
    m11_project_field("${key}" EXPECT_REPROBUILD_CONFIGURE_FAILURE_NEEDLE failure_needle)
    if("${failure_needle}" STREQUAL "")
      message(FATAL_ERROR "${key} expected Reprobuild configure failure is missing failure needle")
    endif()
    set(rb_bin "${TEST_BINARY_ROOT}/${key}-reprobuild-build")
    configure_with_generator_expect_failure("Reprobuild" "${project_src}" "${rb_bin}" "${failure_needle}" ${project_args})
    m11_support_line("real-project:${key}=ran-ninja-and-reprobuild-configure-diagnostic profile=${profile} archive=${project_archive} sha256=${project_sha} reprobuild-configure-gap=${failure_needle}")
    return()
  endif()

  set(rb_bin "${TEST_BINARY_ROOT}/${key}-reprobuild-build")
  configure_with_generator("Reprobuild" "${project_src}" "${rb_bin}" ${project_args})
  file(READ "${rb_bin}/CMakeFiles/reprobuild/provider.meta" metadata)
  assert_contains("${metadata}" "generator=Reprobuild" "${key} provider metadata")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool console=1")
  run_build("${rb_bin}" "${build_target}" "${runquota_socket}" rb_first)
  m11_project_field("${key}" EXPECT_COMPILE_ACTIONS expect_compile_actions)
  if(expect_compile_actions)
    report_path_from_output("${rb_first}" rb_first_report_path)
    set(rb_first_report_snapshot "${TEST_BINARY_ROOT}/${key}-first-build-report.json")
    file(READ "${rb_first_report_path}" rb_first_report)
    file(WRITE "${rb_first_report_snapshot}" "${rb_first_report}")
  else()
    set(rb_first_report_snapshot "")
  endif()
  run_build("${rb_bin}" "${build_target}" "${runquota_socket}" rb_second)
  m11_project_field("${key}" EXPECT_REPROBUILD_INSTALL_FAILURE expect_reprobuild_install_failure)
  if(expect_reprobuild_install_failure)
    m11_project_field("${key}" EXPECT_REPROBUILD_INSTALL_FAILURE_NEEDLE install_failure_needle)
    if("${install_failure_needle}" STREQUAL "")
      message(FATAL_ERROR "${key} expected Reprobuild install failure is missing failure needle")
    endif()
    run_build_expect_failure("${rb_bin}" "${install_target}" "${runquota_socket}" rb_install)
    assert_contains("${rb_install}" "${install_failure_needle}" "${key} expected Reprobuild install failure")
    stop_runquota("${runquota_pid}")
    assert_m11_compile_commands("${key}" "${ninja_bin}" "${rb_bin}")
    assert_m11_reprobuild_evidence("${key}" "${rb_first}" "${rb_second}" "${runquota_socket}" "${rb_first_report_snapshot}")
    m11_support_line("real-project:${key}=ran-build-cache-diagnostic profile=${profile} archive=${project_archive} sha256=${project_sha} reprobuild-install-gap=${install_failure_needle}")
    return()
  endif()
  run_build("${rb_bin}" "${install_target}" "${runquota_socket}" rb_install)
  stop_runquota("${runquota_pid}")

  assert_m11_project_outputs("${key}" "${ninja_bin}" "${rb_bin}")
  assert_m11_compile_commands("${key}" "${ninja_bin}" "${rb_bin}")
  assert_m11_reprobuild_evidence("${key}" "${rb_first}" "${rb_second}" "${runquota_socket}" "${rb_first_report_snapshot}")
  m11_support_line("real-project:${key}=ran profile=${profile} archive=${project_archive} sha256=${project_sha}")
endfunction()

function(m11_projects_for_profile profile out_var)
  include("${CMAKE_CURRENT_LIST_DIR}/real-project-locks.cmake")
  if("${profile}" STREQUAL "" OR "${profile}" STREQUAL "default")
    set(projects ${M11_REAL_PROJECT_DEFAULT_PROJECTS})
  elseif("${profile}" STREQUAL "medium")
    set(projects ${M11_REAL_PROJECT_MEDIUM_PROJECTS})
  elseif("${profile}" STREQUAL "nightly")
    set(projects ${M11_REAL_PROJECT_NIGHTLY_PROJECTS})
  else()
    message(FATAL_ERROR
      "Unknown TEST_REAL_PROJECT_PROFILE='${profile}'. "
      "Use default, medium, or nightly.")
  endif()
  set(${out_var} "${projects}" PARENT_SCOPE)
endfunction()

function(write_m11_real_project_availability active_projects)
  include("${CMAKE_CURRENT_LIST_DIR}/real-project-locks.cmake")
  foreach(key IN LISTS M11_REAL_PROJECT_ALL_PROJECTS)
    require_m11_locked_project("${key}")
  endforeach()
  foreach(key IN LISTS M11_REAL_PROJECT_ALL_PROJECTS)
    if(NOT key IN_LIST active_projects)
      m11_project_field("${key}" PROFILE profile)
      m11_project_field("${key}" URL url)
      m11_project_field("${key}" SHA256 sha)
      m11_support_line("real-project:${key}=available-not-run profile=${profile} url=${url} sha256=${sha}")
    endif()
  endforeach()
  m11_support_line("real-project-control:default=ctest --output-on-failure -R '^e2e_cmake_reprobuild_real_project_matrix$'")
  m11_support_line("real-project-control:medium=configure with -DCMake_TEST_REPROBUILD_REAL_PROJECT_MEDIUM=ON then run ctest -R '^e2e_cmake_reprobuild_real_project_matrix_medium$'")
  m11_support_line("real-project-control:nightly=configure with -DCMake_TEST_REPROBUILD_REAL_PROJECT_NIGHTLY=ON then run ctest -R '^e2e_cmake_reprobuild_real_project_matrix_nightly$'")
endfunction()

function(write_m11_platform_support_profile)
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    m11_support_line("platform:macos=ran host=${CMAKE_HOST_SYSTEM_NAME}")
    m11_support_line("platform:linux=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-this-host")
    m11_support_line("platform:windows=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-this-host")
  elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
    m11_support_line("platform:linux=ran host=${CMAKE_HOST_SYSTEM_NAME}")
    m11_support_line("platform:macos=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-this-host")
    m11_support_line("platform:windows=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-this-host")
  elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Windows")
    m11_support_line("platform:windows=ran host=${CMAKE_HOST_SYSTEM_NAME}")
    m11_support_line("platform:linux=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-this-host")
    m11_support_line("platform:macos=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-this-host")
  else()
    m11_support_line("platform:unknown=unavailable host=${CMAKE_HOST_SYSTEM_NAME}")
  endif()
endfunction()

if(TEST_MODE STREQUAL "compatibility_suite")
  file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
  write_m11_platform_support_profile()
  run_imported_runcmake_fixture(Ninja Executable hello)
  run_imported_runcmake_fixture(Ninja StaticLib hello)
  run_imported_runcmake_fixture(Ninja SharedLib hello)
  run_imported_runcmake_fixture(Ninja NoWorkToDo hello)
  run_imported_runcmake_fixture(Ninja VerboseBuild hello)
  run_imported_runcmake_configure(Ninja CustomCommandDepfile)
  run_imported_runcmake_configure(Ninja CustomCommandDepfileAsOutput)
  run_imported_runcmake_configure(Ninja CustomCommandDepfileAsByproduct)
  run_imported_runcmake_configure(Ninja CustomCommandJobPool)
  m11_support_line("upstream:Ninja/CustomCommandJobPool runtime=covered-by-generated-pool-limit custom-command-output=known-gap evidence=provider-declared-input-output-inversion")
  run_imported_runcmake_configure(Ninja RspFileC)
  run_imported_runcmake_configure(Ninja RspFileCXX)
  run_imported_runcmake_fixture(NinjaMultiConfig CompileCommands exe
    CONFIG Debug
    CONFIGURE_ARGS
      "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
      "-DCMAKE_DEFAULT_BUILD_TYPE=Debug"
      "-DCMAKE_DEFAULT_CONFIGS=Debug")
  run_imported_runcmake_configure(NinjaMultiConfig CustomCommandDepfile
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Debug"
    "-DCMAKE_DEFAULT_CONFIGS=Debug")
  run_imported_runcmake_fixture(ObjectLibrary LinkObjRHSStatic exe)
  run_imported_runcmake_fixture(Byproducts CleanByproducts foo NO_DEPFILE)
  run_imported_runcmake_fixture(BuiltinTargets TestDependsAll-Yes test NO_DEPFILE NONCACHEABLE)
  run_imported_runcmake_configure(LinkFlags LINK_FLAGS)
  run_imported_runcmake_configure(InstallParallel install
    "-DINSTALL_PARALLEL=ON")
  m11_support_line("upstream:InstallParallel runtime=covered-by-real-project-install-targets parallel-install-upstream-target=known-gap")
  run_imported_runcmake_configure(try_compile LinkOptions)
  run_imported_runcmake_configure(file GLOB-CONFIGURE_DEPENDS-RerunCMake)
  run_imported_runcmake_rerun_ninja_configure()
  m11_support_line("upstream:Configure/RerunCMakeNinja runtime=known-gap evidence=missing-cmake_install-triggered-regeneration")
  m11_support_line("upstream:CXXModules=delegated-to-e2e_cmake_reprobuild_cxx20_modules_dyndep with real C++20 module build or support-profile")
  m11_support_line("upstream:CXXModulesCompile=delegated-to-e2e_cmake_reprobuild_cxx20_modules_dyndep with real C++20 module build or support-profile")
  m11_support_line("upstream:CommandLine=covered-by-Reprobuild configure/build command invocations and generated built-in target matrix")
  m11_support_line("upstream:ctest_build=covered-by-generated builtin test target; full upstream ctest_build scripts remain registered as follow-up")
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    m11_support_line("upstream:Framework=covered-by-e2e_cmake_reprobuild_language_profile_matrix Apple framework build on macOS")
  else()
    m11_support_line("upstream:Framework=unavailable host=${CMAKE_HOST_SYSTEM_NAME} evidence=not-apple-platform")
  endif()
  m11_support_line("upstream:CUDA_architectures=covered-by-profile_unavailable_diagnostics or CUDA available fixture with explicit toolchain evidence")
  return()
elseif(TEST_MODE STREQUAL "generated_feature_matrix")
  file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
  write_m11_platform_support_profile()
  foreach(mode IN ITEMS
      response_file_identity
      generated_source_custom_command
      custom_depfile_hidden_input
      pool_limit
      runquota_memory_budget_rejection
      uses_terminal_pool
      regeneration_refresh
      cross_config_generated_source
      link_byproducts
      builtin_install_and_test_targets
      hcr_rejects_incompatible_target)
    run_m11_submode("${mode}")
    m11_support_line("generated-feature:${mode}=ran")
  endforeach()
  m11_support_line("generated-feature:fortran-modules=delegated-to-e2e_cmake_reprobuild_fortran_dyndep_modules with explicit compiler support-profile")
  m11_support_line("generated-feature:cxx20-modules=delegated-to-e2e_cmake_reprobuild_cxx20_modules_dyndep")
  return()
elseif(TEST_MODE STREQUAL "real_project_matrix")
  file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
  write_m11_platform_support_profile()
  if(NOT DEFINED TEST_REAL_PROJECT_PROFILE)
    set(TEST_REAL_PROJECT_PROFILE default)
  endif()
  if(DEFINED TEST_REAL_PROJECT_KEYS AND NOT "${TEST_REAL_PROJECT_KEYS}" STREQUAL "")
    set(real_projects ${TEST_REAL_PROJECT_KEYS})
  else()
    m11_projects_for_profile("${TEST_REAL_PROJECT_PROFILE}" real_projects)
  endif()
  foreach(project_key IN LISTS real_projects)
    run_m11_real_project("${project_key}")
  endforeach()
  m11_support_line("real-project-summary:profile=${TEST_REAL_PROJECT_PROFILE} ran=${real_projects}")
  write_m11_real_project_availability("${real_projects}")
  return()
endif()

# A CUDA project configures and builds under this generator (reprobuild-pm
# issues/2026-11-21-reprobuild-cmake-cannot-enable-cuda.md). Registered only
# where nvcc is installed.
if(TEST_MODE STREQUAL "cuda_build")
  file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
  resolve_cuda_compiler(cuda_compiler)
  if("${cuda_compiler}" STREQUAL "")
    message(FATAL_ERROR "TEST_MODE=cuda_build needs nvcc (TEST_CUDA_COMPILER or PATH)")
  endif()
  run_cuda_available_fixture("cuda-build" "${cuda_compiler}" "")
  return()
endif()

# start_runquota must find runquotad a socket directory it accepts whatever
# the caller's environment, because ctest passes the caller's environment
# through and nothing in Tests/RunCMake/CMakeLists.txt sets it. Each case
# starts a real daemon: the socket appearing is runquotad's own verdict that
# the directory is owned by the caller with mode 0700, so no mode is
# re-implemented here.
function(check_runquota_socket_case label)
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}/${label}")
  start_runquota("${TEST_BINARY_ROOT}/${label}" socket pid)
  get_filename_component(socket_dir "${socket}" DIRECTORY)
  string(LENGTH "${socket}" socket_length)
  if(socket_length GREATER REPROBUILD_E2E_SOCKET_PATH_MAX)
    stop_runquota("${pid}")
    message(FATAL_ERROR "${label}: socket path is ${socket_length} bytes: ${socket}")
  endif()
  foreach(expected_base IN LISTS ARGN)
    string(FIND "${socket}" "${expected_base}/" base_at)
    if(NOT base_at EQUAL 0)
      stop_runquota("${pid}")
      message(FATAL_ERROR "${label}: socket ${socket} is not under ${expected_base}")
    endif()
  endforeach()
  stop_runquota("${pid}")
  if(EXISTS "${socket_dir}")
    message(FATAL_ERROR "${label}: stop_runquota left ${socket_dir} behind")
  endif()
  message(STATUS "${label}: runquotad bound ${socket}")
endfunction()

if(TEST_MODE STREQUAL "runquota_socket_directory")
  file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
  file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
  set(saved_xdg_runtime_dir "$ENV{XDG_RUNTIME_DIR}")
  set(saved_tmpdir "$ENV{TMPDIR}")

  # Neither variable set: the case the issue records, where the socket went
  # straight into the shared /tmp and runquotad refused it.
  unset(ENV{XDG_RUNTIME_DIR})
  unset(ENV{TMPDIR})
  check_runquota_socket_case(no-runtime-dir-no-tmpdir /tmp)

  # A $TMPDIR too long for a socket path, as a Claude Code scratchpad is:
  # it must be passed over, not bound and failed.
  set(long_tmpdir "${TEST_BINARY_ROOT}/a-temporary-directory-whose-path-is-too-long-to-hold-a-unix-socket")
  file(MAKE_DIRECTORY "${long_tmpdir}")
  string(LENGTH "${long_tmpdir}/x.sock" long_length)
  if(NOT long_length GREATER REPROBUILD_E2E_SOCKET_PATH_MAX)
    message(FATAL_ERROR "The long TMPDIR case is not long enough (${long_length} bytes): ${long_tmpdir}")
  endif()
  set(ENV{TMPDIR} "${long_tmpdir}")
  check_runquota_socket_case(long-tmpdir /tmp)

  # A short $XDG_RUNTIME_DIR is preferred over $TMPDIR. A caller's real one
  # need not exist, so a short private stand-in is made the same way.
  execute_process(COMMAND mktemp -d /tmp/rq-xdg.XXXXXX
    OUTPUT_VARIABLE fake_runtime_dir RESULT_VARIABLE mktemp_result
    OUTPUT_STRIP_TRAILING_WHITESPACE)
  if(NOT mktemp_result EQUAL 0)
    message(FATAL_ERROR "Could not create a stand-in XDG_RUNTIME_DIR")
  endif()
  set(ENV{XDG_RUNTIME_DIR} "${fake_runtime_dir}")
  set(ENV{TMPDIR} "/tmp")
  check_runquota_socket_case(runtime-dir "${fake_runtime_dir}")
  file(REMOVE_RECURSE "${fake_runtime_dir}")

  # No candidate fits: the script stops with a message that names each one
  # and why, instead of a daemon that never binds.
  unset(ENV{XDG_RUNTIME_DIR})
  set(ENV{TMPDIR} "${long_tmpdir}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}"
      "-DCMAKE_COMMAND=${CMAKE_COMMAND}"
      -DTEST_MODE=runquota_socket_directory_unplaceable
      "-DTEST_BINARY_ROOT=${TEST_BINARY_ROOT}/unplaceable"
      "-DTEST_C_COMPILER=${TEST_C_COMPILER}"
      "-DTEST_RUNQUOTAD=${TEST_RUNQUOTAD}"
      "-DTEST_RUNQUOTA_SOCKET_FALLBACK_DIR=${long_tmpdir}"
      -P "${CMAKE_CURRENT_LIST_FILE}"
    OUTPUT_VARIABLE unplaceable_output
    ERROR_VARIABLE unplaceable_output
    RESULT_VARIABLE unplaceable_result
    ENCODING UTF8)
  if(unplaceable_result EQUAL 0)
    message(FATAL_ERROR "start_runquota succeeded with no usable socket directory:\n${unplaceable_output}")
  endif()
  assert_contains("${unplaceable_output}" "Cannot place the runquotad socket" "unplaceable socket message")
  assert_contains("${unplaceable_output}" "longer than the ${REPROBUILD_E2E_SOCKET_PATH_MAX} a Unix socket can bind" "unplaceable socket message")
  file(GLOB leftover_dirs "${long_tmpdir}/rq.*")
  if(leftover_dirs)
    message(FATAL_ERROR "The refused start left directories behind: ${leftover_dirs}")
  endif()

  set(ENV{XDG_RUNTIME_DIR} "${saved_xdg_runtime_dir}")
  set(ENV{TMPDIR} "${saved_tmpdir}")
  return()
elseif(TEST_MODE STREQUAL "runquota_socket_directory_unplaceable")
  start_runquota("${TEST_BINARY_ROOT}" socket pid)
  stop_runquota("${pid}")
  return()
endif()

file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")

set(source_dir "${TEST_BINARY_ROOT}/src")
set(binary_dir "${TEST_BINARY_ROOT}/build")
write_c_project("${source_dir}" ReprobuildSmoke)
run_configure("${source_dir}" "${binary_dir}" TRUE "")
check_provider_metadata("${binary_dir}" "${source_dir}")

if(TEST_MODE STREQUAL "configure")
  if(DEFINED TEST_CXX_COMPILER AND NOT "${TEST_CXX_COMPILER}" STREQUAL "")
    set(cxx_source_dir "${TEST_BINARY_ROOT}/cxx-src")
    set(cxx_binary_dir "${TEST_BINARY_ROOT}/cxx-build")
    write_cxx_project("${cxx_source_dir}" ReprobuildCxx)
    run_configure("${cxx_source_dir}" "${cxx_binary_dir}" TRUE "")
  endif()

  set(multi_binary_dir "${TEST_BINARY_ROOT}/multi-config-build")
  run_configure("${source_dir}" "${multi_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Debug"
    "-DCMAKE_DEFAULT_CONFIGS=Debug")
  file(READ "${multi_binary_dir}/CMakeFiles/reprobuild/provider.meta" multi_metadata)
  foreach(expected IN ITEMS
      "configurations=Debug,Release"
      "default_build_type=Debug"
      "default_configs=Debug"
      "targets=all,default,hello:Debug,hello:Release")
    assert_contains("${multi_metadata}" "${expected}" "multi-config configure metadata")
  endforeach()
elseif(TEST_MODE STREQUAL "trycompile_source_staging")
  # The generator compiles a self-contained try_compile source from a
  # content-addressed copy under the store, so its path does not depend on
  # the configure's scratch dir. A copy only sees the files beside it, so a
  # source that includes a neighbor must be compiled where it is: the
  # compiler ABI probe (CMakeCCompilerABI.c includes CMakeCompilerABI.h) used
  # to fail on every configure, leaving CMAKE_SIZEOF_VOID_P unset.
  set(store_root "${TEST_BINARY_ROOT}/store")
  set(staging_source_dir "${TEST_BINARY_ROOT}/staging-src")
  set(staging_binary_dir "${TEST_BINARY_ROOT}/staging-build")
  write_trycompile_source_staging_project("${staging_source_dir}" ReprobuildTryCompileStaging)
  set(ENV{REPROBUILD_STORE_ROOT} "${store_root}")
  run_configure("${staging_source_dir}" "${staging_binary_dir}" TRUE "")
  unset(ENV{REPROBUILD_STORE_ROOT})

  file(READ "${staging_binary_dir}/staging-results.txt" staging_results)
  file(READ "${staging_binary_dir}/staging-logs.txt" staging_logs)
  set(staging_label "try_compile results under the Reprobuild generator")
  foreach(expected IN ITEMS
      "C_ABI_COMPILED=TRUE"
      "HAVE_STDDEF_H=1"
      "SCRATCH_SIBLING_OK=TRUE"
      "SOURCE_DIR_SIBLING_OK=TRUE")
    assert_contains("${staging_results}" "${expected}"
      "${staging_label} (try_compile output:\n${staging_logs})")
  endforeach()
  assert_matches("${staging_results}" "C_SIZEOF_DATA_PTR=[48]\n" "${staging_label}")
  assert_matches("${staging_results}" "SIZEOF_VOID_P=[48]\n" "${staging_label}")

  # Staging must still happen for a probe that needs nothing beside it, and
  # must not happen for one that does.
  file(GLOB staged_sources RELATIVE "${store_root}/cmake-trycompile-sources"
    "${store_root}/cmake-trycompile-sources/*/*")
  set(staged_label "staged try_compile sources (${staged_sources})")
  assert_matches("${staged_sources}" "(^|;)[0-9a-f]+/CheckIncludeFile\\.c(;|$)" "${staged_label}")
  foreach(unexpected IN ITEMS
      "/CMakeCCompilerABI.c"
      "/staging_sibling.c"
      "/staging_outside.c")
    assert_not_contains("${staged_sources}" "${unexpected}" "${staged_label}")
  endforeach()
elseif(TEST_MODE STREQUAL "trycompile_compiler_output")
  # CMake learns the compiler's implicit include and link directories and
  # libraries by parsing the compiler's own `-v` output out of the ABI
  # probe's build output, and `check_*` modules match a probe's warnings
  # against FAIL_REGEX the same way. Under this generator that output held
  # only the `repro build` command line, so all three came out empty where
  # Ninja fills them. The generator now asks `repro build` for every
  # action's output (`--action-output=all`).
  #
  # The configure runs with no make on PATH. With one there, the generator
  # builds every try_compile with that make (see
  # set_path_without_native_make), which prints the compiler's output
  # itself, and the mode would test nothing about `repro build`. The
  # reprobuild-cmake dev shell puts gnumake on PATH.
  set(output_source_dir "${TEST_BINARY_ROOT}/output-src")
  set(output_binary_dir "${TEST_BINARY_ROOT}/output-build")
  write_trycompile_compiler_output_project("${output_source_dir}" ReprobuildTryCompileOutput)
  set(ENV{REPROBUILD_STORE_ROOT} "${TEST_BINARY_ROOT}/store")
  set_path_without_native_make("${TEST_BINARY_ROOT}" output_saved_path)
  run_configure("${output_source_dir}" "${output_binary_dir}" TRUE "")
  set(ENV{PATH} "${output_saved_path}")
  unset(ENV{REPROBUILD_STORE_ROOT})
  include("${output_binary_dir}/implicit-results.cmake")
  set(output_label "C implicit information under the Reprobuild generator")
  file(READ "${output_binary_dir}/CMakeFiles/CMakeConfigureLog.yaml" configure_log)

  # A succeeding try_compile's OUTPUT_VARIABLE carries what the compiler
  # printed. `#pragma message` prints on GCC, Clang and MSVC alike.
  if(NOT RESULT_OUTPUT_PROBE_OK)
    message(FATAL_ERROR "The output probe did not compile:\n${RESULT_OUTPUT_PROBE_LOG}")
  endif()
  assert_contains("${RESULT_OUTPUT_PROBE_LOG}" "reprobuild-trycompile-output-marker"
    "OUTPUT_VARIABLE of a succeeding try_compile")
  assert_contains("${RESULT_OUTPUT_PROBE_LOG}" "--action-output=all"
    "the try_compile build command")
  # The implicit directories below come from the ABI probe; it too was built
  # by repro, through this generator.
  string(REGEX MATCH "Detecting C compiler ABI info[^\n]*\n(.*)" abi_probe_and_after "${configure_log}")
  string(REGEX MATCH "Run Build Command\\(s\\): [^\n]*" abi_probe_build_command "${CMAKE_MATCH_1}")
  # The log quotes a program path that holds a space, and on Windows the
  # generator may have resolved `repro.exe`; compare without the quotes and
  # accept either spelling.
  string(REPLACE "\"" "" abi_probe_build_command_unquoted "${abi_probe_build_command}")
  assert_contains_any("${abi_probe_build_command_unquoted}" "C ABI probe build command"
    "${TEST_REPROBUILD_REPRO} build" "${TEST_REPROBUILD_REPRO}.exe build")
  assert_contains("${abi_probe_build_command}" "--action-output=all"
    "C ABI probe build command")

  if(RESULT_C_COMPILER_ID MATCHES "^(GNU|Clang|AppleClang)$" AND
     NOT RESULT_C_SIMULATE_ID STREQUAL "MSVC")
    foreach(var IN ITEMS
        RESULT_IMPLICIT_INCLUDE_DIRECTORIES
        RESULT_IMPLICIT_LINK_DIRECTORIES
        RESULT_IMPLICIT_LINK_LIBRARIES)
      if("${${var}}" STREQUAL "")
        message(FATAL_ERROR "${output_label}: ${var} is empty.\n"
          "CMakeConfigureLog.yaml:\n${configure_log}")
      endif()
    endforeach()

    # Every directory the compiler itself reports searching is one CMake
    # recorded as implicit.
    compiler_reported_include_dirs("${TEST_C_COMPILER}" "${TEST_BINARY_ROOT}" reported_dirs)
    if(NOT reported_dirs)
      message(FATAL_ERROR "`${TEST_C_COMPILER} -v` reported no include directories")
    endif()
    foreach(dir IN LISTS reported_dirs)
      if(NOT dir IN_LIST RESULT_IMPLICIT_INCLUDE_DIRECTORIES)
        message(FATAL_ERROR "${output_label}: the compiler searches '${dir}' "
          "but CMAKE_C_IMPLICIT_INCLUDE_DIRECTORIES is "
          "'${RESULT_IMPLICIT_INCLUDE_DIRECTORIES}' "
          "(compiler reports '${reported_dirs}')")
      endif()
    endforeach()

    # The compiler's own runtime library directory is an implicit link
    # directory, and each recorded one exists.
    if(RESULT_C_COMPILER_ID STREQUAL "GNU")
      execute_process(
        COMMAND "${TEST_C_COMPILER}" -print-libgcc-file-name
        OUTPUT_VARIABLE libgcc
        OUTPUT_STRIP_TRAILING_WHITESPACE
        RESULT_VARIABLE libgcc_result)
      if(libgcc_result EQUAL 0 AND EXISTS "${libgcc}")
        get_filename_component(libgcc_dir "${libgcc}" DIRECTORY)
        file(TO_CMAKE_PATH "${libgcc_dir}" libgcc_dir)
        get_filename_component(libgcc_dir "${libgcc_dir}" ABSOLUTE)
        if(NOT libgcc_dir IN_LIST RESULT_IMPLICIT_LINK_DIRECTORIES)
          message(FATAL_ERROR "${output_label}: libgcc's directory '${libgcc_dir}' "
            "is not in CMAKE_C_IMPLICIT_LINK_DIRECTORIES "
            "'${RESULT_IMPLICIT_LINK_DIRECTORIES}'")
        endif()
      endif()
      if(NOT "gcc" IN_LIST RESULT_IMPLICIT_LINK_LIBRARIES)
        message(FATAL_ERROR "${output_label}: CMAKE_C_IMPLICIT_LINK_LIBRARIES "
          "'${RESULT_IMPLICIT_LINK_LIBRARIES}' does not name gcc")
      endif()
    endif()
    foreach(dir IN LISTS RESULT_IMPLICIT_LINK_DIRECTORIES)
      if(NOT IS_DIRECTORY "${dir}")
        message(FATAL_ERROR "${output_label}: implicit link directory '${dir}' "
          "does not exist (all: '${RESULT_IMPLICIT_LINK_DIRECTORIES}')")
      endif()
    endforeach()
  endif()
elseif(TEST_MODE STREQUAL "hello_c_build")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${binary_dir}" "" "${runquota_socket}" default_output)
  execute_process(
    COMMAND "${binary_dir}/hello"
    OUTPUT_VARIABLE run_stdout
    ERROR_VARIABLE run_stderr
    RESULT_VARIABLE run_result
    ENCODING UTF8)
  if(NOT run_result EQUAL 0 OR NOT run_stdout MATCHES "hello-m2")
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR
      "Built executable did not run correctly.\n"
      "stdout:\n${run_stdout}\n"
      "stderr:\n${run_stderr}")
  endif()
  assert_contains("${default_output}" "defaultTarget: all" "default build output")
  assert_contains("${default_output}" "selectedTarget: all" "default build output")
  run_build("${binary_dir}" "all" "${runquota_socket}" all_output)
  run_build("${binary_dir}" "default" "${runquota_socket}" explicit_default_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${all_output}" "selectedTarget: all" "all target build output")
  assert_contains("${explicit_default_output}" "selectedTarget: default" "explicit default target build output")
elseif(TEST_MODE STREQUAL "post_build_self_reference")
  file(APPEND "${source_dir}/CMakeLists.txt"
    "add_custom_command(TARGET hello POST_BUILD\n"
    "  COMMAND \"$<TARGET_FILE:hello>\" \"${binary_dir}/post-build-ran.txt\" VERBATIM)\n")
  file(WRITE "${source_dir}/main.c"
    "#include <stdio.h>\n"
    "int main(int argc, char **argv) {\n"
    "  if (argc != 2) return 1;\n"
    "  FILE *out = fopen(argv[1], \"w\");\n"
    "  if (!out) return 2;\n"
    "  fputs(\"post-build executed\\n\", out);\n"
    "  return fclose(out) == 0 ? 0 : 3;\n}\n")
  run_configure("${source_dir}" "${binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${binary_dir}" "hello" "${runquota_socket}" build_output)
  stop_runquota("${runquota_pid}")
  file(READ "${binary_dir}/post-build-ran.txt" post_build_output)
  if(NOT post_build_output STREQUAL "post-build executed\n")
    message(FATAL_ERROR "The target's POST_BUILD executable did not run")
  endif()
elseif(TEST_MODE STREQUAL "hyphen_target_build")
  set(hyphen_source_dir "${TEST_BINARY_ROOT}/hyphen-src")
  set(hyphen_binary_dir "${TEST_BINARY_ROOT}/hyphen-build")
  write_hyphen_project("${hyphen_source_dir}" ReprobuildHyphenTarget)
  run_configure("${hyphen_source_dir}" "${hyphen_binary_dir}" TRUE "")
  check_hyphen_provider_metadata("${hyphen_binary_dir}" "${hyphen_source_dir}")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool console=1")
  run_build("${hyphen_binary_dir}" "my-tool" "${runquota_socket}" hyphen_output)
  execute_process(
    COMMAND "${hyphen_binary_dir}/my-tool"
    OUTPUT_VARIABLE run_stdout
    ERROR_VARIABLE run_stderr
    RESULT_VARIABLE run_result
    ENCODING UTF8)
  stop_runquota("${runquota_pid}")
  if(NOT run_result EQUAL 0 OR NOT run_stdout MATCHES "hyphen-m2")
    message(FATAL_ERROR
      "Hyphenated executable did not run correctly.\n"
      "stdout:\n${run_stdout}\n"
      "stderr:\n${run_stderr}")
  endif()
  assert_contains("${hyphen_output}" "selectedTarget: my-tool" "hyphen build output")
elseif(TEST_MODE STREQUAL "source_flags_subdir_link")
  set(source_flags_source_dir "${TEST_BINARY_ROOT}/source-flags-src")
  set(source_flags_binary_dir "${TEST_BINARY_ROOT}/source-flags-build")
  write_source_flags_subdir_link_project("${source_flags_source_dir}" ReprobuildSourceFlagsSubdirLink)
  run_configure("${source_flags_source_dir}" "${source_flags_binary_dir}" TRUE ""
    "-DCMAKE_BUILD_TYPE=Debug")
  file(READ "${source_flags_binary_dir}/reprobuild.nim" source_flags_provider)
  foreach(expected IN ITEMS
      "\"-g\""
      "\"-DSOURCE_COMPILE_FLAGS=1\""
      "\"-DSOURCE_COMPILE_OPTION=1\""
      "\"libdir/libnested.a\"")
    assert_contains("${source_flags_provider}" "${expected}" "source flags/subdir link provider")
  endforeach()

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${source_flags_binary_dir}" "app" "${runquota_socket}" source_flags_output)
  stop_runquota("${runquota_pid}")
  execute_process(
    COMMAND "${source_flags_binary_dir}/app"
    RESULT_VARIABLE source_flags_result
    OUTPUT_VARIABLE source_flags_stdout
    ERROR_VARIABLE source_flags_stderr
    ENCODING UTF8)
  if(NOT source_flags_result EQUAL 0)
    message(FATAL_ERROR
      "Source-flags/subdir-link executable did not run correctly.\n"
      "stdout:\n${source_flags_stdout}\n"
      "stderr:\n${source_flags_stderr}\n"
      "build output:\n${source_flags_output}")
  endif()
elseif(TEST_MODE STREQUAL "build_tool_options_reach_repro")
  # `cmake --build <dir> -- <options>` hands the options after `--` to the
  # native build tool (https://cmake.org/cmake/help/latest/manual/cmake.1.html#build-a-project).
  # For this generator that tool is `repro build`, and the options are how a
  # caller asks for what `repro build` does only on request: a successful
  # build writes its report only under `--write-report`. The generator used
  # to drop them, so no `cmake --build` could ask for the report, and every
  # mode that reads one failed with "Build output did not include
  # buildReport path" (reprobuild-pm issues/2026-11-21-reprobuild-cmake-e2e-
  # modes-expect-a-build-report-line-the-engine-no-longer-prints.md).
  # Spec: reprobuild-pm spec/CMake-Reprobuild-Generator.md, "Generator
  # Selection And Build Command".
  set(explicit_report "${TEST_BINARY_ROOT}/explicit-build-report.json")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  set(build_env
    "${CMAKE_COMMAND}" -E env
      "RUNQUOTA_SOCKET=${runquota_socket}"
      "REPROBUILD_WORK_ROOT=${binary_dir}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}")
  # Control: without options the build succeeds and writes no report, so
  # the `buildReport:` line below can only come from the forwarded option.
  execute_process(
    COMMAND ${build_env} "${CMAKE_COMMAND}" --build "${binary_dir}" --target hello
    OUTPUT_VARIABLE plain_stdout
    ERROR_VARIABLE plain_stderr
    RESULT_VARIABLE plain_result
    ENCODING UTF8)
  set(plain_output "${plain_stdout}\n${plain_stderr}")
  if(NOT plain_result EQUAL 0)
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR "Build without build-tool options failed.\n${plain_output}")
  endif()
  assert_not_contains("${plain_output}" "buildReport:" "build without build-tool options")
  # The option reaches `repro build`: the report is written where it says.
  execute_process(
    COMMAND ${build_env} "${CMAKE_COMMAND}" --build "${binary_dir}" --target hello
      -- "--write-report=${explicit_report}"
    OUTPUT_VARIABLE opt_stdout
    ERROR_VARIABLE opt_stderr
    RESULT_VARIABLE opt_result
    ENCODING UTF8)
  set(opt_output "${opt_stdout}\n${opt_stderr}")
  if(NOT opt_result EQUAL 0)
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR "Build with --write-report failed.\n${opt_output}")
  endif()
  report_path_from_output("${opt_output}" opt_report_path)
  if(NOT opt_report_path STREQUAL explicit_report)
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR
      "buildReport names '${opt_report_path}', not the requested "
      "'${explicit_report}'.\n${opt_output}")
  endif()
  assert_file_exists("${explicit_report}" "requested build report")
  file(READ "${explicit_report}" explicit_report_text)
  assert_contains("${explicit_report_text}" "\"schemaId\": \"reprobuild.build.report.v1\"" "requested build report")
  assert_contains("${explicit_report_text}" "\"id\": \"link-hello\"" "requested build report")
  # The options are not filtered: one `repro build` rejects fails the build.
  execute_process(
    COMMAND ${build_env} "${CMAKE_COMMAND}" --build "${binary_dir}" --target hello
      -- --reprobuild-e2e-no-such-option
    OUTPUT_VARIABLE bad_stdout
    ERROR_VARIABLE bad_stderr
    RESULT_VARIABLE bad_result
    ENCODING UTF8)
  stop_runquota("${runquota_pid}")
  set(bad_output "${bad_stdout}\n${bad_stderr}")
  if(bad_result EQUAL 0)
    message(FATAL_ERROR
      "A build-tool option `repro build` does not know was dropped: the build "
      "succeeded.\n${bad_output}")
  endif()
  assert_contains("${bad_output}" "--reprobuild-e2e-no-such-option" "rejected build-tool option")
elseif(TEST_MODE STREQUAL "actions_use_runquota")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${binary_dir}" "hello" "${runquota_socket}" build_output)
  stop_runquota("${runquota_pid}")
  report_path_from_output("${build_output}" report_path)
  file(READ "${report_path}" report)
  foreach(expected IN ITEMS
      "\"id\": \"compile-hello"
      # The target's link action is named `link-<target>`.
      "\"id\": \"link-hello\""
      "\"status\": \"asSucceeded\""
      "\"launched\": true"
      "\"runQuotaBackend\": \"posix-fork-exec-poll\""
      "\"runQuotaSocket\": \"${runquota_socket}\"")
    assert_contains("${report}" "${expected}" "RunQuota build report")
  endforeach()
elseif(TEST_MODE STREQUAL "runquota_memory_budget_rejection")
  # A 64 MiB machine budget is smaller than any lease the build requests, so
  # RunQuota can never admit one. The engine re-offers the denied lease until
  # the denial deadline expires and then ends the build in a static-capacity
  # deadlock (reprobuild-pm spec/CLI/build.md §"A build that ends in a
  # RunQuota static-capacity deadlock"). Which action asks first is not this
  # test's business: today it is the CMake regeneration edge, which runs
  # before the build graph exists and is reported as a preparation edge
  # (§"A preparation edge that fails"); a smaller regeneration estimate
  # would move the deadlock to `hello`'s compile. The mode accepts either and
  # asserts the deadlock on the action the report names
  # (spec/CMake-Reprobuild-Generator.md §"Pools And RunQuota Resource
  # Admission").
  prepare_reprobuild_provider("${binary_dir}" "hello")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--memory-bytes 67108864")
  run_build_expect_failure("${binary_dir}" "hello" "${runquota_socket}" memory_output)
  stop_runquota("${runquota_pid}")
  report_path_from_output("${memory_output}" memory_report_path)
  file(READ "${memory_report_path}" memory_report)
  assert_runquota_memory_budget_deadlock("${memory_report}" 64)
elseif(TEST_MODE STREQUAL "rebuild_cache_hit")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${binary_dir}" "hello" "${runquota_socket}" first_output)
  run_build("${binary_dir}" "hello" "${runquota_socket}" second_output)
  stop_runquota("${runquota_pid}")
  foreach(expected IN ITEMS
      "action: compile-hello"
      "status=asCacheHit"
      "launched=false"
      "action: link-hello status=asCacheHit launched=false")
    assert_contains("${second_output}" "${expected}" "second build output")
  endforeach()
  report_path_from_output("${second_output}" report_path)
  file(READ "${report_path}" report)
  assert_contains("${report}" "\"status\": \"asCacheHit\"" "second build report")
  assert_contains("${report}" "\"launched\": false" "second build report")
  execute_process(
    COMMAND /bin/sh -c "test -x \"$1\"" sh "${binary_dir}/hello"
    RESULT_VARIABLE executable_result
    ERROR_VARIABLE executable_stderr
    ENCODING UTF8)
  if(NOT executable_result EQUAL 0)
    message(FATAL_ERROR
      "Cache-hit restored executable is not executable: ${binary_dir}/hello\n"
      "stderr:\n${executable_stderr}")
  endif()
  execute_process(
    COMMAND "${binary_dir}/hello"
    OUTPUT_VARIABLE run_stdout
    ERROR_VARIABLE run_stderr
    RESULT_VARIABLE run_result
    ENCODING UTF8)
  if(NOT run_result EQUAL 0 OR NOT run_stdout MATCHES "hello-m2")
    message(FATAL_ERROR
      "Cache-hit restored executable did not run correctly.\n"
      "stdout:\n${run_stdout}\n"
      "stderr:\n${run_stderr}")
  endif()
elseif(TEST_MODE STREQUAL "depfile_header_rebuild")
  set(dep_source_dir "${TEST_BINARY_ROOT}/dep-src")
  set(dep_binary_dir "${TEST_BINARY_ROOT}/dep-build")
  write_depfile_project("${dep_source_dir}" ReprobuildDepfile)
  run_configure("${dep_source_dir}" "${dep_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${dep_binary_dir}" "depapp" "${runquota_socket}" first_output)
  report_path_from_output("${first_output}" first_report_path)
  file(READ "${first_report_path}" first_report)
  assert_contains("${first_report}" "${dep_source_dir}/include/a.h" "depfile evidence report")
  file(WRITE "${dep_source_dir}/include/a.h" "#define A_VALUE 11\n")
  run_build("${dep_binary_dir}" "depapp" "${runquota_socket}" second_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${second_output}" "a.c.o status=asSucceeded launched=true" "header rebuild output")
  assert_not_contains("${second_output}" "b.c.o status=asSucceeded launched=true" "header rebuild output")
  # b.c.o's object is still on disk, so the skip is `asUpToDate`;
  # `asCacheHit` is reserved for outputs materialized from the CAS
  # (reprobuild-pm spec/Build-Engine-And-Scheduler.md, the two skip statuses).
  assert_contains("${second_output}" "b.c.o status=asUpToDate launched=false" "header rebuild output")
elseif(TEST_MODE STREQUAL "response_file_identity")
  set(rsp_source_dir "${TEST_BINARY_ROOT}/rsp-src")
  set(rsp_binary_dir "${TEST_BINARY_ROOT}/rsp-build")
  write_response_project("${rsp_source_dir}" ReprobuildResponse)
  run_configure("${rsp_source_dir}" "${rsp_binary_dir}" TRUE "")
  file(GLOB rsp_files "${rsp_binary_dir}/CMakeFiles/reprobuild/rsp/*.rsp")
  list(LENGTH rsp_files rsp_count)
  if(rsp_count LESS 1)
    message(FATAL_ERROR "Expected generated response file in ${rsp_binary_dir}/CMakeFiles/reprobuild/rsp")
  endif()
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${rsp_binary_dir}" "rspapp" "${runquota_socket}" first_output)
  list(GET rsp_files 0 rsp_file)
  run_build("${rsp_binary_dir}" "clean" "${runquota_socket}" rsp_clean_output)
  assert_file_exists("${rsp_file}" "response file after clean")
  run_build("${rsp_binary_dir}" "rspapp" "${runquota_socket}" post_clean_output)
  file(READ "${rsp_file}" rsp_content)
  string(REPLACE "IDENTITY_FLAG=1" "IDENTITY_FLAG=2" rsp_content2 "${rsp_content}")
  if("${rsp_content2}" STREQUAL "${rsp_content}")
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR "Response file did not contain IDENTITY_FLAG=1:\n${rsp_content}")
  endif()
  file(WRITE "${rsp_file}" "${rsp_content2}")
  run_build("${rsp_binary_dir}" "rspapp" "${runquota_socket}" second_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${second_output}" "main.c.o status=asSucceeded launched=true" "response rebuild output")
  execute_process(COMMAND "${rsp_binary_dir}/rspapp" RESULT_VARIABLE rsp_result)
  if(NOT rsp_result EQUAL 2)
    message(FATAL_ERROR "Response-file identity edit did not affect executable exit code: ${rsp_result}")
  endif()
elseif(TEST_MODE STREQUAL "custom_target_working_directory")
  set(wd_source_dir "${TEST_BINARY_ROOT}/working-directory-src")
  set(wd_binary_dir "${TEST_BINARY_ROOT}/working-directory-build")
  write_custom_target_working_directory_project("${wd_source_dir}" ReprobuildWorkingDirectory)
  run_configure("${wd_source_dir}" "${wd_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${wd_binary_dir}" "write_wd" "${runquota_socket}" wd_output)
  stop_runquota("${runquota_pid}")
  set(expected_wd "${wd_binary_dir}/command-wd")
  set(actual_file "${expected_wd}/wd.txt")
  assert_file_exists("${actual_file}" "custom target working directory")
  file(READ "${actual_file}" actual_wd)
  string(STRIP "${actual_wd}" actual_wd)
  if(NOT "${actual_wd}" STREQUAL "${expected_wd}")
    message(FATAL_ERROR
      "Custom target WORKING_DIRECTORY was not honored.\n"
      "expected: ${expected_wd}\n"
      "actual: ${actual_wd}\n"
      "output:\n${wd_output}")
  endif()
elseif(TEST_MODE STREQUAL "pool_limit")
  set(pool_source_dir "${TEST_BINARY_ROOT}/pool-src")
  set(pool_binary_dir "${TEST_BINARY_ROOT}/pool-build")
  write_pool_project("${pool_source_dir}" ReprobuildPool)
  run_configure("${pool_source_dir}" "${pool_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool slow_compile=1")
  run_build("${pool_binary_dir}" "poolapp" "${runquota_socket}" pool_output)
  stop_runquota("${runquota_pid}")
  file(READ "${pool_source_dir}/pool.log" pool_log)
  string(REGEX MATCH "start[^\n]*\nstart" overlapping_starts "${pool_log}")
  if(overlapping_starts)
    message(FATAL_ERROR "Pool-limited compiles overlapped before an end event.\n${pool_log}")
  endif()
  report_path_from_output("${pool_output}" pool_report_path)
  file(READ "${pool_report_path}" pool_report)
  assert_contains("${pool_report}" "pool=slow_compile" "pool scheduler trace")
elseif(TEST_MODE STREQUAL "pch_pool_build")
  set(pch_source_dir "${TEST_BINARY_ROOT}/pch-src")
  set(pch_binary_dir "${TEST_BINARY_ROOT}/pch-build")
  write_pch_pool_project("${pch_source_dir}" ReprobuildPchPool)
  run_configure("${pch_source_dir}" "${pch_binary_dir}" TRUE "")
  file(READ "${pch_binary_dir}/reprobuild.nim" pch_provider)
  assert_contains("${pch_provider}" "buildPool(\"pch_pool\", 1'u32)" "PCH provider")
  assert_contains("${pch_provider}" "pool = \"pch_pool\"" "PCH provider")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool pch_pool=1 --pool compile_pool=2")
  run_build("${pch_binary_dir}" "pchapp" "${runquota_socket}" pch_output)
  stop_runquota("${runquota_pid}")
  execute_process(
    COMMAND "${pch_binary_dir}/pchapp"
    OUTPUT_VARIABLE run_stdout
    ERROR_VARIABLE run_stderr
    RESULT_VARIABLE run_result
    ENCODING UTF8)
  if(NOT run_result EQUAL 0)
    message(FATAL_ERROR
      "PCH executable did not run correctly.\n"
      "stdout:\n${run_stdout}\n"
      "stderr:\n${run_stderr}")
  endif()
  report_path_from_output("${pch_output}" pch_report_path)
  file(READ "${pch_report_path}" pch_report)
  assert_contains("${pch_report}" "cmake_pch" "PCH build report")
  assert_contains("${pch_report}" "pool=pch_pool" "PCH scheduler trace")
elseif(TEST_MODE STREQUAL "uses_terminal_pool")
  set(term_source_dir "${TEST_BINARY_ROOT}/terminal-src")
  set(term_binary_dir "${TEST_BINARY_ROOT}/terminal-build")
  write_uses_terminal_project("${term_source_dir}" ReprobuildUsesTerminal)
  run_configure("${term_source_dir}" "${term_binary_dir}" TRUE "")
  file(READ "${term_binary_dir}/reprobuild.nim" term_provider)
  assert_contains("${term_provider}" "buildPool(\"console\", 1'u32)" "USES_TERMINAL provider")
  assert_contains("${term_provider}" "pool = \"console\"" "USES_TERMINAL provider")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool console=1")
  run_build("${term_binary_dir}" "" "${runquota_socket}" term_output)
  stop_runquota("${runquota_pid}")
  file(READ "${term_source_dir}/terminal.log" term_log)
  string(REGEX MATCH "start[^\n]*\nstart" overlapping_starts "${term_log}")
  if(overlapping_starts)
    message(FATAL_ERROR "USES_TERMINAL custom targets overlapped before an end event.\n${term_log}")
  endif()
  report_path_from_output("${term_output}" term_report_path)
  file(READ "${term_report_path}" term_report)
  assert_contains("${term_report}" "\"id\": \"terminal_a\"" "USES_TERMINAL build report")
  assert_contains("${term_report}" "\"id\": \"terminal_b\"" "USES_TERMINAL build report")
  assert_contains("${term_report}" "pool=console" "USES_TERMINAL scheduler trace")
elseif(TEST_MODE STREQUAL "clean_outputs")
  set(clean_source_dir "${TEST_BINARY_ROOT}/clean-src")
  set(clean_binary_dir "${TEST_BINARY_ROOT}/clean-build")
  write_clean_project("${clean_source_dir}" ReprobuildClean)
  run_configure("${clean_source_dir}" "${clean_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${clean_binary_dir}" "cleanapp" "${runquota_socket}" clean_output)
  stop_runquota("${runquota_pid}")
  file(WRITE "${clean_binary_dir}/extra.clean" "extra\n")
  foreach(path IN ITEMS "${clean_binary_dir}/cleanapp" "${clean_binary_dir}/cleanapp.map" "${clean_binary_dir}/extra.clean")
    if(NOT EXISTS "${path}")
      message(FATAL_ERROR "Expected build/clean fixture output missing before clean: ${path}")
    endif()
  endforeach()
  set(store_dir "${clean_binary_dir}/CMakeFiles/reprobuild/worktrees")
  if(NOT EXISTS "${store_dir}")
    message(FATAL_ERROR "Expected Reprobuild work root missing before clean: ${store_dir}")
  endif()
  execute_process(
    COMMAND "${CMAKE_COMMAND}" --build "${clean_binary_dir}" --target clean
    OUTPUT_VARIABLE clean_stdout
    ERROR_VARIABLE clean_stderr
    RESULT_VARIABLE clean_result
    ENCODING UTF8)
  if(NOT clean_result EQUAL 0)
    message(FATAL_ERROR "Clean failed.\nstdout:\n${clean_stdout}\nstderr:\n${clean_stderr}")
  endif()
  foreach(path IN ITEMS "${clean_binary_dir}/cleanapp" "${clean_binary_dir}/cleanapp.map" "${clean_binary_dir}/extra.clean")
    if(EXISTS "${path}")
      message(FATAL_ERROR "Clean did not remove ${path}")
    endif()
  endforeach()
  if(NOT EXISTS "${store_dir}")
    message(FATAL_ERROR "Clean removed Reprobuild store/work root: ${store_dir}")
  endif()
elseif(TEST_MODE STREQUAL "library_target_matrix")
  set(lib_source_dir "${TEST_BINARY_ROOT}/lib-src")
  set(lib_binary_dir "${TEST_BINARY_ROOT}/lib-build")
  write_library_matrix_project("${lib_source_dir}" ReprobuildLibraries)
  run_configure("${lib_source_dir}" "${lib_binary_dir}" TRUE "")
  file(READ "${lib_binary_dir}/reprobuild.nim" provider)
  foreach(expected IN ITEMS
      "target(\"objlib\""
      "target(\"stlib\""
      "target(\"shlib\""
      "target(\"modlib\""
      "target(\"libapp\""
      "buildAction(\"link-stlib\""
      "buildAction(\"link-shlib\""
      "buildAction(\"link-modlib\""
      "buildAction(\"pre-build-libapp"
      "buildAction(\"pre-link-libapp"
      "buildAction(\"post-build-libapp")
    assert_contains("${provider}" "${expected}" "library matrix provider")
  endforeach()
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${lib_binary_dir}" "" "${runquota_socket}" matrix_output)
  stop_runquota("${runquota_pid}")
  assert_file_exists("${lib_binary_dir}/libstlib.a" "library matrix")
  versioned_shared_paths("${lib_binary_dir}" "shlib" shlib_paths)
  foreach(path IN LISTS shlib_paths)
    assert_file_exists("${path}" "library matrix")
  endforeach()
  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    assert_file_exists("${lib_binary_dir}/libmodlib.so" "library matrix")
  elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
    assert_file_exists("${lib_binary_dir}/libmodlib.so" "library matrix")
  endif()
  execute_process(COMMAND "${lib_binary_dir}/libapp" RESULT_VARIABLE app_result)
  if(NOT app_result EQUAL 0)
    message(FATAL_ERROR "Library matrix executable failed with ${app_result}")
  endif()
  file(READ "${lib_source_dir}/build-events.log" event_log)
  string(REGEX MATCH "pre-build\npre-link\npost-build\n" ordered_events "${event_log}")
  if(NOT ordered_events)
    message(FATAL_ERROR "Target build events did not run in order.\n${event_log}")
  endif()
elseif(TEST_MODE STREQUAL "link_byproducts")
  set(by_source_dir "${TEST_BINARY_ROOT}/by-src")
  set(by_binary_dir "${TEST_BINARY_ROOT}/by-build")
  write_library_matrix_project("${by_source_dir}" ReprobuildByproducts)
  run_configure("${by_source_dir}" "${by_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${by_binary_dir}" "shlib" "${runquota_socket}" by_output)
  stop_runquota("${runquota_pid}")
  file(READ "${by_binary_dir}/CMakeFiles/reprobuild/provider.meta" metadata)
  assert_contains("${metadata}" "m4_action_state=generated" "M4 metadata")
  assert_contains("${metadata}" "m4_symlink_outputs=generated" "M4 metadata")
  assert_contains("${metadata}" "m4_import_library_outputs=not_applicable_on_host" "M4 metadata")
  assert_contains("${metadata}" "m4_debug_symbol_outputs=not_applicable_on_host" "M4 metadata")
  file(READ "${by_binary_dir}/reprobuild.nim" provider)
  versioned_shared_paths("${by_binary_dir}" "shlib" shlib_paths)
  foreach(path IN LISTS shlib_paths)
    assert_file_exists("${path}" "link byproducts")
    file(RELATIVE_PATH rel "${by_binary_dir}" "${path}")
    assert_contains("${provider}" "${rel}" "link byproducts provider")
  endforeach()
  report_path_from_output("${by_output}" by_report_path)
  file(READ "${by_report_path}" by_report)
  assert_contains("${by_report}" "\"id\": \"link-shlib\"" "link byproducts report")
  assert_contains("${by_report}" "\"id\": \"symlink-shlib\"" "link byproducts report")
elseif(TEST_MODE STREQUAL "library_incremental_relink")
  set(inc_source_dir "${TEST_BINARY_ROOT}/inc-src")
  set(inc_binary_dir "${TEST_BINARY_ROOT}/inc-build")
  write_library_matrix_project("${inc_source_dir}" ReprobuildIncremental)
  run_configure("${inc_source_dir}" "${inc_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${inc_binary_dir}" "libapp" "${runquota_socket}" first_output)
  file(WRITE "${inc_source_dir}/shared.c" "int shared_value(void) { return 12; }\n")
  run_build("${inc_binary_dir}" "libapp" "${runquota_socket}" second_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${second_output}" "shared.c.o status=asSucceeded launched=true" "incremental relink output")
  assert_contains("${second_output}" "action: link-shlib status=asSucceeded launched=true" "incremental relink output")
  assert_contains("${second_output}" "action: link-libapp status=asSucceeded launched=true" "incremental relink output")
  assert_not_contains("${second_output}" "static.c.o status=asSucceeded launched=true" "incremental relink output")
  report_path_from_output("${second_output}" inc_report_path)
  file(READ "${inc_report_path}" inc_report)
  assert_contains("${inc_report}" "\"id\": \"link-libapp\"" "incremental relink report")
elseif(TEST_MODE STREQUAL "generated_source_custom_command")
  set(gen_source_dir "${TEST_BINARY_ROOT}/generated-src")
  set(gen_binary_dir "${TEST_BINARY_ROOT}/generated-build")
  write_generated_source_project("${gen_source_dir}" ReprobuildGeneratedSource)
  run_configure("${gen_source_dir}" "${gen_binary_dir}" TRUE "")
  file(READ "${gen_binary_dir}/reprobuild.nim" gen_provider)
  foreach(expected IN ITEMS
      "custom-command-genapp"
      "generated.c"
      "generated.stamp"
      "pool = \"codegen\"")
    assert_contains("${gen_provider}" "${expected}" "generated source provider")
  endforeach()
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool codegen=1")
  run_build("${gen_binary_dir}" "genapp" "${runquota_socket}" gen_output)
  stop_runquota("${runquota_pid}")
  foreach(path IN ITEMS "${gen_binary_dir}/generated.c" "${gen_binary_dir}/generated.stamp" "${gen_binary_dir}/genapp")
    assert_file_exists("${path}" "generated source custom command")
  endforeach()
  execute_process(COMMAND "${gen_binary_dir}/genapp" RESULT_VARIABLE gen_result)
  if(NOT gen_result EQUAL 0)
    message(FATAL_ERROR "Generated-source executable failed with ${gen_result}")
  endif()
  report_path_from_output("${gen_output}" gen_report_path)
  file(READ "${gen_report_path}" gen_report)
  assert_contains("${gen_report}" "\"id\": \"custom-command-genapp" "generated source report")
  assert_contains("${gen_report}" "\"id\": \"compile-genapp" "generated source report")
elseif(TEST_MODE STREQUAL "inline_custom_command_argv")
  set(inline_source_dir "${TEST_BINARY_ROOT}/inline-src")
  set(inline_binary_dir "${TEST_BINARY_ROOT}/inline-build")
  write_inline_custom_command_argv_project("${inline_source_dir}" ReprobuildInlineArgv)
  run_configure("${inline_source_dir}" "${inline_binary_dir}" TRUE ""
    "-DCMAKE_BUILD_TYPE=Debug")
  file(READ "${inline_binary_dir}/reprobuild.nim" inline_provider)
  string(REGEX MATCH "buildAction\\(\"custom-command-app-genex\\.c\"[^\n]*" genex_action "${inline_provider}")
  assert_contains("${genex_action}"
    "inlineExecCall(@[\"${inline_binary_dir}/gen\", \"genex\", \"Debug\", \"gen\", \"genex.c\"], cwd = \"${inline_binary_dir}\")"
    "VERBATIM custom command with generator expressions")
  string(REGEX MATCH "buildAction\\(\"custom-command-app-oldstyle\\.c\"[^\n]*" oldstyle_action "${inline_provider}")
  assert_contains("${oldstyle_action}"
    "inlineExecCall(@[\"${inline_binary_dir}/gen\", \"oldstyle\", \"Debug\", \"gen\", \"oldstyle.c\"], cwd = \"${inline_binary_dir}\")"
    "non-VERBATIM custom command with only literal arguments")
  string(REGEX MATCH "buildAction\\(\"custom-command-app-redirect\\.c\"[^\n]*" redirect_action "${inline_provider}")
  assert_contains("${redirect_action}" "publicCliCall(" "custom command with a shell operator")
  assert_not_contains("${redirect_action}" "inlineExecCall(" "custom command with a shell operator")
  string(REGEX MATCH "buildAction\\(\"custom-command-subdir-sub_subdir\\.c\"[^\n]*" subdir_action "${inline_provider}")
  assert_contains("${subdir_action}" "publicCliCall(" "custom command that starts in a subdirectory")
  assert_not_contains("${inline_provider}" "$<" "inline custom command provider")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${inline_binary_dir}" "app" "${runquota_socket}" inline_output)
  stop_runquota("${runquota_pid}")
  foreach(generated IN ITEMS genex.c oldstyle.c redirect.c sub/subdir.c)
    assert_file_exists("${inline_binary_dir}/${generated}" "custom command output")
  endforeach()
  execute_process(COMMAND "${inline_binary_dir}/app" RESULT_VARIABLE inline_result)
  if(NOT inline_result EQUAL 0)
    message(FATAL_ERROR "Inline custom command executable failed with ${inline_result}")
  endif()
elseif(TEST_MODE STREQUAL "custom_command_dollar_arguments")
  set(dollar_source_dir "${TEST_BINARY_ROOT}/dollar-src")
  set(dollar_binary_dir "${TEST_BINARY_ROOT}/dollar-build")
  write_custom_command_dollar_arguments_project("${dollar_source_dir}")
  run_configure("${dollar_source_dir}" "${dollar_binary_dir}" TRUE ""
    "-DCMAKE_BUILD_TYPE=Debug")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${dollar_binary_dir}" "app" "${runquota_socket}" dollar_output)
  stop_runquota("${runquota_pid}")
  foreach(generated IN ITEMS inline.c comment.c twice.c twice2.c sub/subdir.c)
    assert_file_exists("${dollar_binary_dir}/${generated}" "custom command output")
  endforeach()
  execute_process(COMMAND "${dollar_binary_dir}/app" RESULT_VARIABLE dollar_result)
  if(NOT dollar_result EQUAL 0)
    message(FATAL_ERROR "Dollar-argument executable failed with ${dollar_result}")
  endif()
  # Both launch paths are exercised: the command with no comment that
  # starts in the build root is inlined (a `$(FOO)` argument is a literal
  # argument, not a reason to keep the wrapper), and the others are not.
  file(READ "${dollar_binary_dir}/reprobuild.nim" dollar_provider)
  foreach(name IN ITEMS inline comment twice)
    string(REGEX MATCH "buildAction\\(\"custom-command-app-${name}\\.c\"[^\n]*"
      dollar_action_${name} "${dollar_provider}")
  endforeach()
  string(REGEX MATCH "buildAction\\(\"custom-command-subdir-sub_subdir\\.c\"[^\n]*"
    dollar_action_subdir "${dollar_provider}")
  assert_contains("${dollar_action_inline}" "inlineExecCall(" "single-command custom command with $ arguments")
  foreach(name IN ITEMS comment twice subdir)
    assert_contains("${dollar_action_${name}}" "publicCliCall(" "wrapped custom command ${name}")
    assert_not_contains("${dollar_action_${name}}" "inlineExecCall(" "wrapped custom command ${name}")
  endforeach()
elseif(TEST_MODE STREQUAL "custom_depfile_hidden_input")
  set(depcc_source_dir "${TEST_BINARY_ROOT}/custom-dep-src")
  set(depcc_binary_dir "${TEST_BINARY_ROOT}/custom-dep-build")
  write_custom_depfile_project("${depcc_source_dir}" ReprobuildCustomDepfile)
  run_configure("${depcc_source_dir}" "${depcc_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${depcc_binary_dir}" "depgen" "${runquota_socket}" first_output)
  report_path_from_output("${first_output}" first_report_path)
  file(READ "${first_report_path}" first_report)
  assert_contains("${first_report}" "${depcc_source_dir}/hidden.txt" "custom depfile evidence")
  file(WRITE "${depcc_source_dir}/hidden.txt" "13\n")
  run_build("${depcc_binary_dir}" "depgen" "${runquota_socket}" second_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${second_output}" "custom-command-depgen" "custom depfile rebuild output")
  assert_contains("${second_output}" "generated.c.o status=asSucceeded launched=true" "custom depfile rebuild output")
  # main.c.o's object is still on disk: `asUpToDate`, not `asCacheHit`
  # (reprobuild-pm spec/Build-Engine-And-Scheduler.md, the two skip statuses).
  assert_contains("${second_output}" "main.c.o status=asUpToDate launched=false" "custom depfile rebuild output")
  report_path_from_output("${second_output}" second_report_path)
  file(READ "${second_report_path}" second_report)
  assert_contains("${second_report}" "\"id\": \"custom-command-depgen" "custom depfile report")
elseif(TEST_MODE STREQUAL "multi_config_debug_release")
  set(multi_source_dir "${TEST_BINARY_ROOT}/multi-src")
  set(multi_binary_dir "${TEST_BINARY_ROOT}/multi-build")
  write_multi_config_project("${multi_source_dir}" ReprobuildMultiConfig)
  run_configure("${multi_source_dir}" "${multi_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Debug"
    "-DCMAKE_DEFAULT_CONFIGS=Debug")
  file(READ "${multi_binary_dir}/reprobuild.nim" multi_provider)
  foreach(expected IN ITEMS
      "target(\"app:Debug\""
      "target(\"app:Release\""
      "aggregate(\"app:all\""
      "aggregate(\"app\"")
    assert_contains("${multi_provider}" "${expected}" "multi-config provider")
  endforeach()

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${multi_binary_dir}" "Debug" "app" "${runquota_socket}" debug_output)
  run_build_config("${multi_binary_dir}" "Release" "app" "${runquota_socket}" release_output)
  stop_runquota("${runquota_pid}")
  foreach(expected IN ITEMS
      "selectedTarget: app:Debug"
      "action: link-app-Debug status=asSucceeded launched=true")
    assert_contains("${debug_output}" "${expected}" "Debug multi-config build output")
  endforeach()
  foreach(expected IN ITEMS
      "selectedTarget: app:Release"
      "action: link-app-Release status=asSucceeded launched=true")
    assert_contains("${release_output}" "${expected}" "Release multi-config build output")
  endforeach()
  execute_process(COMMAND "${multi_binary_dir}/Debug/app"
    OUTPUT_VARIABLE debug_run OUTPUT_STRIP_TRAILING_WHITESPACE RESULT_VARIABLE debug_result)
  execute_process(COMMAND "${multi_binary_dir}/Release/app"
    OUTPUT_VARIABLE release_run OUTPUT_STRIP_TRAILING_WHITESPACE RESULT_VARIABLE release_result)
  if(NOT debug_result EQUAL 0 OR NOT "${debug_run}" STREQUAL "debug")
    message(FATAL_ERROR "Debug app output mismatch: result=${debug_result} output=${debug_run}")
  endif()
  if(NOT release_result EQUAL 0 OR NOT "${release_run}" STREQUAL "release")
    message(FATAL_ERROR "Release app output mismatch: result=${release_result} output=${release_run}")
  endif()

  execute_process(
    COMMAND "${CMAKE_COMMAND}" --build "${multi_binary_dir}" --config Debug --target clean
    OUTPUT_VARIABLE clean_stdout ERROR_VARIABLE clean_stderr RESULT_VARIABLE clean_result ENCODING UTF8)
  if(NOT clean_result EQUAL 0)
    message(FATAL_ERROR "Per-config clean failed.\nstdout:\n${clean_stdout}\nstderr:\n${clean_stderr}")
  endif()
  assert_file_not_exists("${multi_binary_dir}/Debug/app" "Debug per-config clean")
  assert_file_exists("${multi_binary_dir}/Release/app" "Release output after Debug clean")
elseif(TEST_MODE STREQUAL "multi_config_target_selection")
  set(sel_source_dir "${TEST_BINARY_ROOT}/selection-src")
  set(sel_binary_dir "${TEST_BINARY_ROOT}/selection-build")
  write_multi_config_project("${sel_source_dir}" ReprobuildMultiSelection)
  run_configure("${sel_source_dir}" "${sel_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Debug"
    "-DCMAKE_DEFAULT_CONFIGS=Debug")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${sel_binary_dir}" "Debug" "app" "${runquota_socket}" selection_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${selection_output}" "selectedTarget: app:Debug" "multi-config selection output")
  assert_contains("${selection_output}" "action: link-app-Debug status=asSucceeded launched=true" "multi-config selection output")
  assert_not_contains("${selection_output}" "link-side-Debug status=asSucceeded launched=true" "multi-config selection output")
  assert_not_contains("${selection_output}" "link-app-Release status=asSucceeded launched=true" "multi-config selection output")
  assert_file_exists("${sel_binary_dir}/Debug/app" "selected Debug app")
  assert_file_not_exists("${sel_binary_dir}/Debug/side" "unselected Debug side")
  assert_file_not_exists("${sel_binary_dir}/Release/app" "unselected Release app")

  set(order_source_dir "${TEST_BINARY_ROOT}/default-order-src")
  set(order_binary_dir "${TEST_BINARY_ROOT}/default-order-build")
  write_multi_config_project("${order_source_dir}" ReprobuildDefaultOrder)
  run_configure("${order_source_dir}" "${order_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Release\\;Debug")
  file(READ "${order_binary_dir}/CMakeFiles/reprobuild/provider.meta" order_metadata)
  assert_contains("${order_metadata}" "configurations=Release,Debug" "default-order metadata")
  assert_contains("${order_metadata}" "default_build_type=Release" "default-order metadata")
  assert_contains("${order_metadata}" "default_configs=Release" "default-order metadata")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${order_binary_dir}" "" "app" "${runquota_socket}" order_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${order_output}" "selectedTarget: app" "default-order build output")
  assert_contains("${order_output}" "action: link-app-Release status=asSucceeded launched=true" "default-order build output")
  assert_not_contains("${order_output}" "link-app-Debug status=asSucceeded launched=true" "default-order build output")
  assert_file_exists("${order_binary_dir}/Release/app" "implicit Release app")
  assert_file_not_exists("${order_binary_dir}/Debug/app" "implicit default should not build Debug app")
elseif(TEST_MODE STREQUAL "multi_config_unprefixed_custom_command")
  # M27 regression gate. ``add_custom_command(OUTPUT <binDir>/generated.c)``
  # without ``$<CONFIG>`` must build under both Debug and Release. The
  # provider must declare the custom-command OUTPUT and the link-line
  # external-object input at the literal (unprefixed) path the COMMAND
  # writes to. Before M27 the OUTPUT and link-line both got an erroneous
  # ``Debug/``/``Release/`` prefix while the COMMAND argv wrote to the
  # unprefixed path, so the link step looked for a file that did not
  # exist and the build failed.
  set(unprefixed_source_dir "${TEST_BINARY_ROOT}/unprefixed-src")
  set(unprefixed_binary_dir "${TEST_BINARY_ROOT}/unprefixed-build")
  write_multi_config_unprefixed_custom_command_project(
    "${unprefixed_source_dir}" ReprobuildUnprefixedCustomCommand)
  run_configure("${unprefixed_source_dir}" "${unprefixed_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Debug"
    "-DCMAKE_DEFAULT_CONFIGS=Debug")

  # Generated reprobuild.nim must reference the custom-command output at
  # the literal unprefixed path. The graph emits a ``custom-command-app-…``
  # action whose Outputs entry should be ``generated.c`` (no ``Debug/``
  # or ``Release/`` prefix). This is the load-bearing assertion: a
  # passing build alone could hide a regression if the engine masked the
  # path mismatch by falling back to the unprefixed file silently.
  file(READ "${unprefixed_binary_dir}/reprobuild.nim" unprefixed_provider)
  assert_contains("${unprefixed_provider}"
    "custom-command-app-generated.c"
    "M27 unprefixed custom-command action id")
  if(unprefixed_provider MATCHES "custom-command-app-Debug_generated.c")
    message(FATAL_ERROR
      "M27 regression: provider still config-prefixes the unprefixed "
      "custom-command output. Expected the OUTPUT to land at "
      "``generated.c`` (matching where the COMMAND argv writes), not "
      "``Debug/generated.c``.")
  endif()
  if(unprefixed_provider MATCHES "custom-command-app-Release_generated.c")
    message(FATAL_ERROR
      "M27 regression: provider still config-prefixes the unprefixed "
      "custom-command output for the Release variant.")
  endif()

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${unprefixed_binary_dir}" "Debug" "app"
    "${runquota_socket}" unprefixed_debug_output)
  run_build_config("${unprefixed_binary_dir}" "Release" "app"
    "${runquota_socket}" unprefixed_release_output)
  stop_runquota("${runquota_pid}")
  foreach(expected IN ITEMS
      "selectedTarget: app:Debug"
      "action: link-app-Debug status=asSucceeded launched=true")
    assert_contains("${unprefixed_debug_output}" "${expected}"
      "M27 Debug build output")
  endforeach()
  foreach(expected IN ITEMS
      "selectedTarget: app:Release"
      "action: link-app-Release status=asSucceeded launched=true")
    assert_contains("${unprefixed_release_output}" "${expected}"
      "M27 Release build output")
  endforeach()
  assert_file_exists("${unprefixed_binary_dir}/generated.c"
    "M27 unprefixed custom command writes to literal binary-dir path")
  assert_file_exists("${unprefixed_binary_dir}/Debug/app"
    "M27 Debug app link succeeded against unprefixed custom-command output")
  assert_file_exists("${unprefixed_binary_dir}/Release/app"
    "M27 Release app link succeeded against unprefixed custom-command output")
elseif(TEST_MODE STREQUAL "cross_config_generated_source")
  set(cross_source_dir "${TEST_BINARY_ROOT}/cross-src")
  set(cross_binary_dir "${TEST_BINARY_ROOT}/cross-build")
  write_cross_config_generated_source_project("${cross_source_dir}" ReprobuildCrossGenerated)
  run_configure("${cross_source_dir}" "${cross_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Release"
    "-DCMAKE_DEFAULT_CONFIGS=Release"
    "-DCMAKE_CROSS_CONFIGS=all")
  file(READ "${cross_binary_dir}/reprobuild.nim" cross_provider)
  foreach(expected IN ITEMS
      "target(\"app:Debug\""
      "target(\"app:Release\""
      "target(\"app:Debug:Release\""
      "aggregate(\"app:all:Release\""
      "$<COMMAND_CONFIG:"
      "Debug/generated.c"
      "commandStatsId = \"compile-app-CMakeFiles_app.dir_Debug_generated")
    if("${expected}" STREQUAL "$<COMMAND_CONFIG:")
      assert_contains("${cross_provider}" "custom-command-app-Debug_generated.c-Debug-from-Release" "cross-config provider")
    else()
      assert_contains("${cross_provider}" "${expected}" "cross-config provider")
    endif()
  endforeach()

  # Every custom command here takes the inline-exec fast path, so its argv
  # must be the evaluated one: argv[0] the command config's `gen`, which
  # this generator links into `<config>/`, and no generator expression
  # left. The input must name that executable, not the bare target name.
  string(REGEX MATCH "buildAction\\(\"custom-command-app-Debug_generated\\.c-Debug-from-Release\"[^\n]*" cross_debug_from_release "${cross_provider}")
  assert_contains("${cross_debug_from_release}"
    "inlineExecCall(@[\"${cross_binary_dir}/Release/gen\", \"Release\", \"Debug\", \"${cross_binary_dir}/Debug/generated.c\"]"
    "cross-config inlined custom command argv")
  assert_contains("${cross_debug_from_release}" "inputs = @[\"Release/gen\"]" "cross-config inlined custom command inputs")
  assert_contains("${cross_debug_from_release}" "\"link-gen-Release\"" "cross-config inlined custom command deps")
  string(REGEX MATCH "buildAction\\(\"custom-command-app-Debug_generated\\.c-Debug\"[^\n]*" cross_debug "${cross_provider}")
  assert_contains("${cross_debug}"
    "inlineExecCall(@[\"${cross_binary_dir}/Debug/gen\", \"Debug\", \"Debug\", \"${cross_binary_dir}/Debug/generated.c\"]"
    "native-config inlined custom command argv")
  assert_contains("${cross_debug}" "inputs = @[\"Debug/gen\"]" "native-config inlined custom command inputs")
  assert_not_contains("${cross_provider}" "$<" "cross-config provider")
  # A command naming `probe` as argv[0] and as `$<TARGET_FILE:probe>` runs
  # the command config's probe on the output config's, as Ninja Multi-Config
  # runs it, both inlined and through the wrapper script.
  string(REGEX MATCH "buildAction\\(\"custom-command-probe_lib-Debug_probe_inline\\.txt-Debug-from-Release\"[^\n]*" probe_inline "${cross_provider}")
  assert_contains("${probe_inline}"
    "inlineExecCall(@[\"${cross_binary_dir}/Release/probe\", \"${cross_binary_dir}/Debug/probe\", \"${cross_binary_dir}/Debug/probe_inline.txt\"]"
    "cross-config inlined argv naming one executable for both configs")
  string(REGEX MATCH "buildAction\\(\"custom-command-probe_lib-Debug_probe_output\\.txt-Debug-from-Release\"[^\n]*" probe_output "${cross_provider}")
  assert_contains("${probe_output}"
    "inlineExecCall(@[\"${cross_binary_dir}/Debug/probe\", \"${cross_binary_dir}/Debug/probe_output.txt\"]"
    "cross-config inlined argv[0] for the output config")
  string(REGEX MATCH "buildAction\\(\"custom-command-probe_lib-Debug_probe_wrapped\\.txt-Debug-from-Release\", publicCliCall\\(\"([^\"]+)\"" probe_wrapped "${cross_provider}")
  if(NOT CMAKE_MATCH_1)
    message(FATAL_ERROR "cross-config wrapped probe action not found in the provider:\n${cross_provider}")
  endif()
  file(READ "${cross_binary_dir}/CMakeFiles/reprobuild/bin/${CMAKE_MATCH_1}" probe_wrapper)
  assert_contains("${probe_wrapper}"
    "'${cross_binary_dir}/Release/probe' '${cross_binary_dir}/Debug/probe' '${cross_binary_dir}/Debug/probe_wrapped.txt'"
    "cross-config wrapper naming one executable for both configs")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${cross_binary_dir}" "Release" "app:Debug" "${runquota_socket}" cross_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${cross_output}" "selectedTarget: app:Debug:Release" "cross-config build output")
  assert_contains("${cross_output}" "custom-command-app-Debug_generated.c-Debug-from-Release status=asSucceeded launched=true" "cross-config build output")
  assert_contains("${cross_output}" "compile-app-CMakeFiles_app.dir_Debug_generated.c.o-Debug-from-Release status=asSucceeded launched=true" "cross-config build output")
  assert_contains("${cross_output}" "action: link-gen-Release status=asSucceeded launched=true" "cross-config build output")
  assert_file_exists("${cross_binary_dir}/Debug/generated.c" "cross-config generated source")
  assert_file_exists("${cross_binary_dir}/Debug/app" "cross-config app")
  execute_process(COMMAND "${cross_binary_dir}/Debug/app" RESULT_VARIABLE cross_result)
  if(NOT cross_result EQUAL 0)
    message(FATAL_ERROR "Cross-config generated-source executable failed with ${cross_result}")
  endif()
  file(READ "${cross_binary_dir}/Debug/generated.c" generated_content)
  assert_contains("${generated_content}" "return 42" "cross-config generated source")

  set(native_cross_binary_dir "${TEST_BINARY_ROOT}/cross-native-build")
  run_configure("${cross_source_dir}" "${native_cross_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Release"
    "-DCMAKE_DEFAULT_CONFIGS=Release"
    "-DCMAKE_CROSS_CONFIGS=all")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${native_cross_binary_dir}" "Debug" "app" "${runquota_socket}" native_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${native_output}" "selectedTarget: app:Debug" "native-with-cross-config build output")
  assert_contains("${native_output}" "custom-command-app-Debug_generated.c-Debug status=asSucceeded launched=true" "native-with-cross-config build output")
  assert_contains("${native_output}" "compile-app-CMakeFiles_app.dir_Debug_generated.c.o-Debug status=asSucceeded launched=true" "native-with-cross-config build output")
  assert_not_contains("${native_output}" "unknown build target/action id: app:Debug" "native-with-cross-config build output")
  assert_file_exists("${native_cross_binary_dir}/Debug/app" "native Debug app with cross configs enabled")
  execute_process(COMMAND "${native_cross_binary_dir}/Debug/app" RESULT_VARIABLE native_result)
  if(NOT native_result EQUAL 0)
    message(FATAL_ERROR "Native Debug executable failed with ${native_result}")
  endif()

  set(default_all_binary_dir "${TEST_BINARY_ROOT}/cross-default-all-build")
  run_configure("${cross_source_dir}" "${default_all_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Release"
    "-DCMAKE_DEFAULT_CONFIGS=all"
    "-DCMAKE_CROSS_CONFIGS=Debug")
  file(READ "${default_all_binary_dir}/CMakeFiles/reprobuild/provider.meta" default_all_metadata)
  assert_contains("${default_all_metadata}" "default_build_type=Release" "default-all metadata")
  assert_contains("${default_all_metadata}" "default_configs=Debug" "default-all metadata")
  assert_contains("${default_all_metadata}" "cross_configs=Debug" "default-all metadata")
  assert_not_contains("${default_all_metadata}" "default_configs=Debug,Release" "default-all metadata")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${default_all_binary_dir}" "" "app" "${runquota_socket}" default_all_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${default_all_output}" "selectedTarget: app" "default-all build output")
  assert_contains("${default_all_output}" "custom-command-app-Debug_generated.c-Debug-from-Release status=asSucceeded launched=true" "default-all build output")
  assert_contains("${default_all_output}" "compile-app-CMakeFiles_app.dir_Debug_generated.c.o-Debug-from-Release status=asSucceeded launched=true" "default-all build output")
  assert_contains("${default_all_output}" "action: link-gen-Release status=asSucceeded launched=true" "default-all build output")
  assert_not_contains("${default_all_output}" "action: link-app-Release status=asSucceeded launched=true" "default-all build output")
  assert_file_exists("${default_all_binary_dir}/Debug/app" "default-all Debug app")
  assert_file_not_exists("${default_all_binary_dir}/Release/app" "default-all must not build Release app")
  execute_process(COMMAND "${default_all_binary_dir}/Debug/app" RESULT_VARIABLE default_all_result)
  if(NOT default_all_result EQUAL 0)
    message(FATAL_ERROR "Default-all Debug executable failed with ${default_all_result}")
  endif()

  set(target_all_binary_dir "${TEST_BINARY_ROOT}/cross-target-all-build")
  run_configure("${cross_source_dir}" "${target_all_binary_dir}" TRUE ""
    "-DCMAKE_CONFIGURATION_TYPES=Debug\\;Release"
    "-DCMAKE_DEFAULT_BUILD_TYPE=Release"
    "-DCMAKE_DEFAULT_CONFIGS=Release"
    "-DCMAKE_CROSS_CONFIGS=Debug")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_config("${target_all_binary_dir}" "Release" "app:all" "${runquota_socket}" target_all_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${target_all_output}" "selectedTarget: app:all:Release" "target-all build output")
  assert_contains("${target_all_output}" "custom-command-app-Debug_generated.c-Debug-from-Release status=asSucceeded launched=true" "target-all build output")
  assert_contains("${target_all_output}" "compile-app-CMakeFiles_app.dir_Debug_generated.c.o-Debug-from-Release status=asSucceeded launched=true" "target-all build output")
  assert_contains("${target_all_output}" "action: link-gen-Release status=asSucceeded launched=true" "target-all build output")
  assert_not_contains("${target_all_output}" "action: link-app-Release status=asSucceeded launched=true" "target-all build output")
  assert_file_exists("${target_all_binary_dir}/Debug/app" "target-all Debug app")
  assert_file_not_exists("${target_all_binary_dir}/Release/app" "target-all must not build Release app")
  execute_process(COMMAND "${target_all_binary_dir}/Debug/app" RESULT_VARIABLE target_all_result)
  if(NOT target_all_result EQUAL 0)
    message(FATAL_ERROR "Target-all Debug executable failed with ${target_all_result}")
  endif()
elseif(TEST_MODE STREQUAL "builtin_install_and_test_targets")
  set(builtin_source_dir "${TEST_BINARY_ROOT}/builtin-src")
  set(builtin_binary_dir "${TEST_BINARY_ROOT}/builtin-build")
  set(builtin_install_dir "${TEST_BINARY_ROOT}/install-root")
  write_builtin_project("${builtin_source_dir}" ReprobuildBuiltins "${builtin_install_dir}")
  run_configure("${builtin_source_dir}" "${builtin_binary_dir}" TRUE ""
    "-DCMAKE_INSTALL_PREFIX=${builtin_install_dir}")
  file(READ "${builtin_binary_dir}/CMakeFiles/reprobuild/provider.meta" builtin_metadata)
  foreach(expected IN ITEMS "install" "install/local" "install/strip" "preinstall" "test" "package" "package_source" "rebuild_cache" "help")
    assert_contains("${builtin_metadata}" "${expected}" "builtin metadata")
  endforeach()
  # `help` is an inline-exec action, `cmake -E echo <listing>`, with no
  # wrapper script (the generator writes none for a builtin), so its listing
  # is checked in the provider's argv and then in what building it prints.
  # It names the project's own targets (`instapp`, and the CTest dashboard
  # targets `include(CTest)` adds) as well as every builtin.
  set(help_targets
    "instapp" "Experimental" "install" "install/local" "install/strip"
    "preinstall" "test" "package" "package_source" "help" "rebuild_cache")
  file(STRINGS "${builtin_binary_dir}/reprobuild.nim" help_action_lines
    REGEX "buildAction\\(\"builtin-help\",")
  list(LENGTH help_action_lines help_action_count)
  if(NOT help_action_count EQUAL 1)
    message(FATAL_ERROR "Expected one builtin-help action in reprobuild.nim, found ${help_action_count}: ${help_action_lines}")
  endif()
  assert_contains("${help_action_lines}" "inlineExecCall(@[" "help action")
  if(NOT help_action_lines MATCHES "\"The Reprobuild generator provides: ([^\"]*)\"")
    message(FATAL_ERROR "The builtin-help action does not echo a target listing:\n${help_action_lines}")
  endif()
  string(REPLACE " " ";" help_listed "${CMAKE_MATCH_1}")
  foreach(expected IN LISTS help_targets)
    if(NOT expected IN_LIST help_listed)
      message(FATAL_ERROR "help listing in reprobuild.nim does not name '${expected}': ${CMAKE_MATCH_1}")
    endif()
  endforeach()
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid "--pool console=1")
  run_build("${builtin_binary_dir}" "help" "${runquota_socket}" help_output)
  assert_contains("${help_output}" "selectedTarget: help" "help target output")
  # The engine records a successful action's stdout in the build report
  # rather than echoing it, so the listing `help` printed is read from the
  # report's `help` action.
  report_path_from_output("${help_output}" help_report_path)
  file(READ "${help_report_path}" help_report)
  string(JSON help_action_total LENGTH "${help_report}" actions)
  set(help_stdout "")
  if(help_action_total GREATER 0)
    math(EXPR help_action_last "${help_action_total} - 1")
    foreach(index RANGE ${help_action_last})
      string(JSON help_report_id GET "${help_report}" actions ${index} id)
      if(help_report_id STREQUAL "help")
        string(JSON help_stdout GET "${help_report}" actions ${index} stdout)
      endif()
    endforeach()
  endif()
  if(NOT help_stdout MATCHES "The Reprobuild generator provides: ([^\r\n]*)")
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR "Building help printed no target listing (report ${help_report_path}):\n${help_stdout}")
  endif()
  string(REPLACE " " ";" help_printed "${CMAKE_MATCH_1}")
  foreach(expected IN LISTS help_targets)
    if(NOT expected IN_LIST help_printed)
      stop_runquota("${runquota_pid}")
      message(FATAL_ERROR "Building help did not list '${expected}': ${CMAKE_MATCH_1}")
    endif()
  endforeach()
  run_build("${builtin_binary_dir}" "preinstall" "${runquota_socket}" preinstall_output)
  assert_file_exists("${builtin_binary_dir}/instapp" "preinstall target")
  run_build("${builtin_binary_dir}" "rebuild_cache" "${runquota_socket}" rebuild_cache_output)
  run_build("${builtin_binary_dir}" "install" "${runquota_socket}" install_output)
  assert_file_exists("${builtin_install_dir}/bin/instapp" "install target")
  file(REMOVE "${builtin_install_dir}/bin/instapp")
  run_build("${builtin_binary_dir}" "install/local" "${runquota_socket}" install_local_output)
  assert_file_exists("${builtin_install_dir}/bin/instapp" "install/local target")
  file(REMOVE "${builtin_install_dir}/bin/instapp")
  run_build("${builtin_binary_dir}" "install/strip" "${runquota_socket}" install_strip_output)
  assert_file_exists("${builtin_install_dir}/bin/instapp" "install/strip target")
  run_build("${builtin_binary_dir}" "test" "${runquota_socket}" test_output)
  run_build("${builtin_binary_dir}" "package" "${runquota_socket}" package_output)
  run_build("${builtin_binary_dir}" "package_source" "${runquota_socket}" package_source_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${preinstall_output}" "selectedTarget: preinstall" "preinstall target output")
  assert_contains("${rebuild_cache_output}" "selectedTarget: rebuild_cache" "rebuild_cache target output")
  assert_contains("${install_output}" "selectedTarget: install" "install target output")
  assert_contains("${install_local_output}" "selectedTarget: install/local" "install/local target output")
  assert_contains("${install_strip_output}" "selectedTarget: install/strip" "install/strip target output")
  assert_contains("${test_output}" "selectedTarget: test" "test target output")
  assert_contains("${package_output}" "selectedTarget: package" "package target output")
  assert_contains("${package_source_output}" "selectedTarget: package_source" "package_source target output")
  assert_file_exists("${builtin_binary_dir}/reprobuild-builtins-pkg.tar.gz" "package target")
  assert_file_exists("${builtin_binary_dir}/reprobuild-builtins-src.tar.gz" "package_source target")
elseif(TEST_MODE STREQUAL "regeneration_refresh")
  set(regen_source_dir "${TEST_BINARY_ROOT}/regen-src")
  set(regen_binary_dir "${TEST_BINARY_ROOT}/regen-build")
  file(REMOVE_RECURSE "${regen_source_dir}")
  write_regeneration_project("${regen_source_dir}" ReprobuildRegen 1)
  run_configure("${regen_source_dir}" "${regen_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${regen_binary_dir}" "regenapp" "${runquota_socket}" regen_first)
  assert_regeneration_action_fresh_or_cached("${regen_first}" "initial regeneration edge")
  execute_process(COMMAND "${regen_binary_dir}/regenapp" RESULT_VARIABLE regen_first_result)
  if(NOT regen_first_result EQUAL 1)
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR "Expected first regenapp exit 1, got ${regen_first_result}")
  endif()
  run_build("${regen_binary_dir}" "regenapp" "${runquota_socket}" regen_noop)
  assert_contains("${regen_noop}" "cmakeRegenerationAction: __repro_cmake_regenerate status=asCacheHit launched=false cache=cdHit" "no-op regeneration edge")
  report_path_from_output("${regen_noop}" regen_noop_report_path)
  file(READ "${regen_noop_report_path}" regen_noop_report)
  assert_contains("${regen_noop_report}" "\"cmakeRegenerationActions\"" "no-op regeneration report")
  assert_matches("${regen_noop_report}" "\"id\"[ \t\r\n]*:[ \t\r\n]*\"__repro_cmake_regenerate\"" "no-op regeneration report")
  assert_matches("${regen_noop_report}" "\"cacheDecision\"[ \t\r\n]*:[ \t\r\n]*\"cdHit\"" "no-op regeneration report")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E sleep 1.1)
  write_regeneration_project("${regen_source_dir}" ReprobuildRegen 2)
  run_build("${regen_binary_dir}" "regenapp" "${runquota_socket}" regen_second)
  assert_regeneration_action_fresh_or_cached("${regen_second}" "dirty regeneration edge")
  assert_contains("${regen_second}" "cmakeRegeneration: complete providerChanged=true" "dirty regeneration helper")
  execute_process(COMMAND "${regen_binary_dir}/regenapp" RESULT_VARIABLE regen_second_result)
  if(NOT regen_second_result EQUAL 2)
    stop_runquota("${runquota_pid}")
    message(FATAL_ERROR "Expected regenerated regenapp exit 2, got ${regen_second_result}")
  endif()

  set(glob_source_dir "${TEST_BINARY_ROOT}/glob-src")
  set(glob_binary_dir "${TEST_BINARY_ROOT}/glob-build")
  file(REMOVE_RECURSE "${glob_source_dir}")
  write_glob_regeneration_project("${glob_source_dir}" ReprobuildGlob FALSE)
  run_configure("${glob_source_dir}" "${glob_binary_dir}" TRUE "")
  run_build("${glob_binary_dir}" "globapp" "${runquota_socket}" glob_first)
  execute_process(COMMAND "${CMAKE_COMMAND}" -E sleep 1.1)
  write_glob_regeneration_project("${glob_source_dir}" ReprobuildGlob TRUE)
  run_build("${glob_binary_dir}" "globapp" "${runquota_socket}" glob_second)
  stop_runquota("${runquota_pid}")
  execute_process(COMMAND "${glob_binary_dir}/globapp" RESULT_VARIABLE glob_result)
  if(NOT glob_result EQUAL 0)
    message(FATAL_ERROR "Glob-regenerated executable failed with ${glob_result}")
  endif()
  file(READ "${glob_binary_dir}/reprobuild.nim" glob_provider)
  assert_contains("${glob_provider}" "extra.c" "glob regeneration provider")
  assert_contains("${regen_second}" "main.c.o status=asSucceeded launched=true" "regeneration build output")
  assert_contains("${glob_second}" "extra.c.o status=asSucceeded launched=true" "glob regeneration build output")
elseif(TEST_MODE STREQUAL "regeneration_direct_mode")
  set(direct_source_dir "${TEST_BINARY_ROOT}/direct-regen-src")
  set(direct_binary_dir "${TEST_BINARY_ROOT}/direct-regen-build")
  file(REMOVE_RECURSE "${direct_source_dir}")
  write_regeneration_project("${direct_source_dir}" ReprobuildDirectRegen 3)
  run_configure("${direct_source_dir}" "${direct_binary_dir}" TRUE "")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  # `repro build` prints its action status lines, the
  # `cmakeRegenerationAction:` line among them, only under --log=actions;
  # its default is quiet (reprobuild-pm spec/CLI/build.md, the --log flag).
  # The `cmake --build` driver passes --log=actions to every build it
  # launches, so the direct builds ask for the same lines to compare the
  # same regeneration behaviour.
  set(direct_log --log=actions)
  run_direct_repro_build("${direct_binary_dir}" "regenapp" "${runquota_socket}" direct_first ${direct_log})
  assert_regeneration_action_fresh_or_cached("${direct_first}" "direct initial regeneration edge")
  run_direct_repro_build("${direct_binary_dir}" "regenapp" "${runquota_socket}" direct_noop ${direct_log})
  assert_contains("${direct_noop}" "cmakeRegenerationAction: __repro_cmake_regenerate status=asCacheHit launched=false cache=cdHit" "direct no-op regeneration edge")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E sleep 1.1)
  write_regeneration_project("${direct_source_dir}" ReprobuildDirectRegen 4)
  run_direct_repro_build("${direct_binary_dir}" "regenapp" "${runquota_socket}" direct_dirty ${direct_log})
  stop_runquota("${runquota_pid}")
  assert_regeneration_action_fresh_or_cached("${direct_dirty}" "direct dirty regeneration edge")
  execute_process(COMMAND "${direct_binary_dir}/regenapp" RESULT_VARIABLE direct_result)
  if(NOT direct_result EQUAL 4)
    message(FATAL_ERROR "Expected direct-regenerated regenapp exit 4, got ${direct_result}")
  endif()
elseif(TEST_MODE STREQUAL "fortran_dyndep_modules")
  resolve_fortran_compiler(fortran_compiler)
  if("${fortran_compiler}" STREQUAL "")
    file(WRITE "${TEST_BINARY_ROOT}/support-profile.txt"
      "e2e_cmake_reprobuild_fortran_dyndep_modules=skipped\n"
      "reason=no Fortran compiler found on host PATH or TEST_FORTRAN_COMPILER\n")
    message(STATUS "support-profile: Fortran compiler unavailable; M6 Fortran dyndep gate skipped truthfully")
    return()
  endif()

  set(ftn_source_dir "${TEST_BINARY_ROOT}/fortran-src")
  set(ftn_binary_dir "${TEST_BINARY_ROOT}/fortran-build")
  write_fortran_modules_project("${ftn_source_dir}" ReprobuildFortranModules)
  run_configure("${ftn_source_dir}" "${ftn_binary_dir}" TRUE ""
    "-DCMAKE_Fortran_COMPILER=${fortran_compiler}")
  file(READ "${ftn_binary_dir}/reprobuild.nim" ftn_provider)
  foreach(expected IN ITEMS
      "scan-fapp"
      "dyndep-fapp-Fortran"
      "dynamicDepsFile")
    assert_contains("${ftn_provider}" "${expected}" "Fortran dyndep provider")
  endforeach()
  # The scanner and the collator are CMake's own command modes, run from the
  # scan's and the dyndep step's wrapper scripts.
  find_module_scan_wrapper("${ftn_binary_dir}" "mathmod.f90" ftn_scan_wrapper)
  file(READ "${ftn_scan_wrapper}" ftn_scan_wrapper_content)
  assert_contains("${ftn_scan_wrapper_content}" "cmake_ninja_depends" "Fortran scan wrapper")
  file(GLOB ftn_dyndep_wrappers "${ftn_binary_dir}/CMakeFiles/reprobuild/bin/*dyndep_fapp_Fortran*")
  list(LENGTH ftn_dyndep_wrappers ftn_dyndep_wrapper_count)
  if(NOT ftn_dyndep_wrapper_count EQUAL 1)
    message(FATAL_ERROR "Expected one Fortran dyndep wrapper, found ${ftn_dyndep_wrapper_count}: ${ftn_dyndep_wrappers}")
  endif()
  file(READ "${ftn_dyndep_wrappers}" ftn_dyndep_wrapper_content)
  assert_contains("${ftn_dyndep_wrapper_content}" "cmake_ninja_dyndep" "Fortran dyndep wrapper")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${ftn_binary_dir}" "fapp" "${runquota_socket}" ftn_output)
  stop_runquota("${runquota_pid}")
  execute_process(COMMAND "${ftn_binary_dir}/fapp" RESULT_VARIABLE ftn_result)
  if(NOT ftn_result EQUAL 0)
    message(FATAL_ERROR "Fortran module executable failed with ${ftn_result}")
  endif()

  file(GLOB ftn_fragments "${ftn_binary_dir}/CMakeFiles/reprobuild/dyndep/*-Fortran.rbdyn")
  list(LENGTH ftn_fragments ftn_fragment_count)
  if(NOT ftn_fragment_count EQUAL 1)
    message(FATAL_ERROR "Expected one Fortran dynamic graph fragment, found ${ftn_fragment_count}: ${ftn_fragments}")
  endif()
  list(GET ftn_fragments 0 ftn_fragment)
  file(READ "${ftn_fragment}" ftn_fragment_content)
  assert_contains("${ftn_fragment_content}" "repro-dynamic-graph-v1" "Fortran dynamic graph fragment")
  assert_contains("${ftn_fragment_content}" "dep\t" "Fortran dynamic graph fragment")
  report_path_from_output("${ftn_output}" ftn_report_path)
  file(READ "${ftn_report_path}" ftn_report)
  assert_contains("${ftn_report}" "dynamic-deps" "Fortran scheduler report")
  assert_contains("${ftn_report}" "waiting=1" "Fortran scheduler report")
elseif(TEST_MODE STREQUAL "cxx20_modules_dyndep")
  set(cxxmod_source_dir "${TEST_BINARY_ROOT}/cxx20-mod-src")
  set(cxxmod_binary_dir "${TEST_BINARY_ROOT}/cxx20-mod-build")
  find_program(TEST_CXX_MODULES_COMPILER NAMES clang++)
  find_program(TEST_CXX_MODULES_SCAN_DEPS NAMES clang-scan-deps)
  if(NOT TEST_CXX_MODULES_COMPILER OR NOT TEST_CXX_MODULES_SCAN_DEPS)
    file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
    file(WRITE "${TEST_BINARY_ROOT}/support-profile.txt"
      "e2e_cmake_reprobuild_cxx20_modules_dyndep=skipped\n"
      "reason=clang++ and clang-scan-deps are required for C++20 module scanning\n")
    return()
  endif()
  write_cxx_modules_project("${cxxmod_source_dir}" ReprobuildCxx20Modules)
  run_configure("${cxxmod_source_dir}" "${cxxmod_binary_dir}" TRUE ""
    "-DCMAKE_CXX_COMPILER=${TEST_CXX_MODULES_COMPILER}"
    "-DCMAKE_CXX_COMPILER_CLANG_SCAN_DEPS=${TEST_CXX_MODULES_SCAN_DEPS}")
  file(READ "${cxxmod_binary_dir}/reprobuild.nim" cxxmod_provider)
  foreach(expected IN ITEMS
      "scan-app"
      "dyndep-app-CXX"
      "dynamicDepsFile")
    assert_contains("${cxxmod_provider}" "${expected}" "C++20 module provider")
  endforeach()
  find_module_scan_wrapper("${cxxmod_binary_dir}" "m.cppm" cxxmod_scan_wrapper)
  file(READ "${cxxmod_scan_wrapper}" cxxmod_scan_wrapper_content)
  assert_contains("${cxxmod_scan_wrapper_content}" "clang-scan-deps" "C++20 module scan wrapper")
  file(GLOB cxxmod_dyndep_wrappers "${cxxmod_binary_dir}/CMakeFiles/reprobuild/bin/*dyndep*")
  list(LENGTH cxxmod_dyndep_wrappers cxxmod_dyndep_wrapper_count)
  if(NOT cxxmod_dyndep_wrapper_count EQUAL 1)
    message(FATAL_ERROR "Expected one C++20 dyndep wrapper, found ${cxxmod_dyndep_wrapper_count}: ${cxxmod_dyndep_wrappers}")
  endif()
  list(GET cxxmod_dyndep_wrappers 0 cxxmod_dyndep_wrapper)
  file(READ "${cxxmod_dyndep_wrapper}" cxxmod_dyndep_wrapper_content)
  assert_contains("${cxxmod_dyndep_wrapper_content}" "cmake_ninja_dyndep" "C++20 dyndep wrapper")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${cxxmod_binary_dir}" "app" "${runquota_socket}" cxxmod_output)
  stop_runquota("${runquota_pid}")
  execute_process(COMMAND "${cxxmod_binary_dir}/app" RESULT_VARIABLE cxxmod_result)
  if(NOT cxxmod_result EQUAL 0)
    message(FATAL_ERROR "C++20 module executable failed with ${cxxmod_result}")
  endif()

  assert_file_exists("${cxxmod_binary_dir}/CMakeFiles/app.dir/m.pcm" "C++20 BMI")
  assert_file_exists("${cxxmod_binary_dir}/CMakeFiles/app.dir/m.cppm.o" "C++20 module object")
  assert_file_exists("${cxxmod_binary_dir}/CMakeFiles/app.dir/main.cpp.o" "C++20 importer object")
  assert_file_exists("${cxxmod_binary_dir}/CMakeFiles/reprobuild/dyndep/target0_app-CXX.rbdyn" "C++20 dynamic graph")
  file(READ "${cxxmod_binary_dir}/CMakeFiles/reprobuild/dyndep/target0_app-CXX.rbdyn" cxxmod_fragment)
  assert_contains("${cxxmod_fragment}"
    "dep\tcompile-app-CMakeFiles_app.dir_main.cpp.o\tcompile-app-CMakeFiles_app.dir_m.cppm.o"
    "C++20 dynamic graph")

  report_path_from_output("${cxxmod_output}" cxxmod_report_path)
  file(READ "${cxxmod_report_path}" cxxmod_report)
  assert_contains("${cxxmod_report}" "dynamic-deps" "C++20 scheduler report")
  assert_contains("${cxxmod_report}" "waiting=1" "C++20 scheduler report")
  assert_report_order("${cxxmod_report}"
    "\"actionId\": \"compile-app-CMakeFiles_app.dir_m.cppm.o\",\n      \"event\": \"asSucceeded\""
    "\"actionId\": \"compile-app-CMakeFiles_app.dir_main.cpp.o\",\n      \"event\": \"launched\""
    "C++20 provider/importer scheduler report")
elseif(TEST_MODE STREQUAL "cxx20_modules_linked_target")
  # `app` imports `m`, which `mod` provides, and `m` imports `n`, which `base`
  # provides. CMake builds the BMIs an importer reads from another target in
  # a target of its own that it synthesizes for that importer, so `app`'s
  # build needs those targets' actions and the module information they
  # collate. `app2` links `mod` through `wrap`, so it imports the BMIs that
  # `mod` and `base` themselves write instead.
  resolve_cxx_modules_toolchain(e2e_cmake_reprobuild_cxx20_modules_linked_target
    linked_compiler linked_scanner)
  if("${linked_compiler}" STREQUAL "")
    return()
  endif()
  set(linked_source_dir "${TEST_BINARY_ROOT}/cxx20-linked-src")
  set(linked_binary_dir "${TEST_BINARY_ROOT}/cxx20-linked-build")
  write_cxx_modules_linked_project("${linked_source_dir}" ReprobuildCxx20LinkedModules)
  # Control: the Ninja generator builds the same project with the same
  # toolchain, so a failure below is the Reprobuild generator's.
  find_program(TEST_NINJA NAMES ninja)
  if(TEST_NINJA)
    run_cxx_modules_ninja_build("${linked_source_dir}" "${TEST_BINARY_ROOT}/cxx20-linked-ninja"
      "${TEST_NINJA}" "${linked_compiler}" "${linked_scanner}")
  else()
    message(STATUS "support-profile: ninja unavailable; the Ninja control build is skipped")
  endif()
  run_configure("${linked_source_dir}" "${linked_binary_dir}" TRUE ""
    "-DCMAKE_CXX_COMPILER=${linked_compiler}"
    "-DCMAKE_CXX_COMPILER_CLANG_SCAN_DEPS=${linked_scanner}")
  # Each build writes the same scheduler report, and each one's module
  # provider is an action no earlier build ran: `app2` imports from `mod`'s own
  # compile, `app` from the BMI-only target synthesized for it.
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${linked_binary_dir}" "app2" "${runquota_socket}" linked_wrapped_output)
  assert_cxx_module_imported_from_other_target("${linked_binary_dir}" app2 main.cpp m
    "${linked_wrapped_output}" "C++20 module of a target linked through another")
  run_build("${linked_binary_dir}" "app" "${runquota_socket}" linked_output)
  stop_runquota("${runquota_pid}")
  assert_cxx_module_imported_from_other_target("${linked_binary_dir}" app main.cpp m
    "${linked_output}" "C++20 module of a linked target")
  foreach(linked_app IN ITEMS app app2)
    execute_process(COMMAND "${linked_binary_dir}/${linked_app}" RESULT_VARIABLE linked_result)
    if(NOT linked_result EQUAL 0)
      message(FATAL_ERROR "C++20 linked-module executable ${linked_app} failed with ${linked_result}")
    endif()
  endforeach()
elseif(TEST_MODE STREQUAL "cxx20_modules_imported_target")
  # `app` imports `m` from an IMPORTED module library, found as an installed
  # package. Its BMI is built in the importing project, by the target CMake
  # synthesizes from the imported target's CXX_MODULES file set.
  resolve_cxx_modules_toolchain(e2e_cmake_reprobuild_cxx20_modules_imported_target
    imported_compiler imported_scanner)
  if("${imported_compiler}" STREQUAL "")
    return()
  endif()
  # The package is built and installed with the Ninja generator: an imported
  # module library is a package someone else built, and Ninja is the
  # generator whose C++ module exports CMake's own tests cover.
  find_program(TEST_NINJA NAMES ninja)
  if(NOT TEST_NINJA)
    file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
    file(WRITE "${TEST_BINARY_ROOT}/support-profile.txt"
      "e2e_cmake_reprobuild_cxx20_modules_imported_target=skipped\n"
      "reason=ninja is required to build the imported module library\n")
    return()
  endif()
  set(producer_source_dir "${TEST_BINARY_ROOT}/cxx20-import-producer-src")
  set(producer_binary_dir "${TEST_BINARY_ROOT}/cxx20-import-producer-build")
  set(producer_prefix "${TEST_BINARY_ROOT}/cxx20-import-prefix")
  set(imported_source_dir "${TEST_BINARY_ROOT}/cxx20-import-src")
  set(imported_binary_dir "${TEST_BINARY_ROOT}/cxx20-import-build")
  write_cxx_modules_import_projects("${producer_source_dir}" "${imported_source_dir}"
    ReprobuildCxx20ImportedModules)
  run_cxx_modules_ninja_build("${producer_source_dir}" "${producer_binary_dir}"
    "${TEST_NINJA}" "${imported_compiler}" "${imported_scanner}")
  file(REMOVE_RECURSE "${producer_prefix}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" --install "${producer_binary_dir}" --prefix "${producer_prefix}"
    OUTPUT_VARIABLE install_stdout
    ERROR_VARIABLE install_stderr
    RESULT_VARIABLE install_result
    ENCODING UTF8)
  if(NOT install_result EQUAL 0)
    message(FATAL_ERROR "Installing the imported module library failed.\n${install_stdout}\n${install_stderr}")
  endif()
  set(modlib_dir "${producer_prefix}/lib/cmake/modlib")
  # Control: the Ninja generator builds the importing project.
  run_cxx_modules_ninja_build("${imported_source_dir}" "${TEST_BINARY_ROOT}/cxx20-import-ninja"
    "${TEST_NINJA}" "${imported_compiler}" "${imported_scanner}"
    "-Dmodlib_DIR=${modlib_dir}")
  run_configure("${imported_source_dir}" "${imported_binary_dir}" TRUE ""
    "-DCMAKE_CXX_COMPILER=${imported_compiler}"
    "-DCMAKE_CXX_COMPILER_CLANG_SCAN_DEPS=${imported_scanner}"
    "-Dmodlib_DIR=${modlib_dir}")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${imported_binary_dir}" "app" "${runquota_socket}" imported_output)
  stop_runquota("${runquota_pid}")
  execute_process(COMMAND "${imported_binary_dir}/app" RESULT_VARIABLE imported_result)
  if(NOT imported_result EQUAL 0)
    message(FATAL_ERROR "C++20 imported-module executable failed with ${imported_result}")
  endif()
  assert_cxx_module_imported_from_other_target("${imported_binary_dir}" app main.cpp m
    "${imported_output}" "C++20 module of an imported target")
elseif(TEST_MODE STREQUAL "dyndep_corruption_fails_closed")
  set(corrupt_source_dir "${TEST_BINARY_ROOT}/dyndep-corrupt-src")
  set(corrupt_binary_dir "${TEST_BINARY_ROOT}/dyndep-corrupt-build")
  find_program(TEST_CXX_MODULES_COMPILER NAMES clang++)
  find_program(TEST_CXX_MODULES_SCAN_DEPS NAMES clang-scan-deps)
  if(NOT TEST_CXX_MODULES_COMPILER OR NOT TEST_CXX_MODULES_SCAN_DEPS)
    file(MAKE_DIRECTORY "${TEST_BINARY_ROOT}")
    file(WRITE "${TEST_BINARY_ROOT}/support-profile.txt"
      "e2e_cmake_reprobuild_dyndep_corruption_fails_closed=skipped\n"
      "reason=clang++ and clang-scan-deps are required for C++20 module scanning\n")
    return()
  endif()
  write_cxx_modules_project("${corrupt_source_dir}" ReprobuildDyndepCorrupt)
  # The scanner whose output is corrupt: it runs the real clang-scan-deps and
  # prints malformed P1689 in place of its output, which the scan wrapper
  # writes to the .ddi. Stand-in justification: corrupt scanner output is
  # the condition under test, and no real scanner produces it on demand. It
  # is the scanner, not the generated scan wrapper, that is replaced: the
  # build's own regeneration step rewrites every wrapper before any action
  # runs, so a line appended to a wrapper after configure is never executed.
  set(corrupt_scanner "${TEST_BINARY_ROOT}/corrupt-scanner/clang-scan-deps")
  file(REMOVE_RECURSE "${TEST_BINARY_ROOT}/corrupt-scanner")
  file(WRITE "${corrupt_scanner}"
    "#!/bin/sh\n'${TEST_CXX_MODULES_SCAN_DEPS}' \"$@\" > /dev/null || exit $?\n"
    "printf '%s\\n' '{bad-json'\n")
  file(CHMOD "${corrupt_scanner}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
  run_configure("${corrupt_source_dir}" "${corrupt_binary_dir}" TRUE ""
    "-DCMAKE_CXX_COMPILER=${TEST_CXX_MODULES_COMPILER}"
    "-DCMAKE_CXX_COMPILER_CLANG_SCAN_DEPS=${corrupt_scanner}")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build_expect_failure("${corrupt_binary_dir}" "app" "${runquota_socket}" corrupt_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${corrupt_output}" "action: dyndep-app-CXX status=asFailed" "corrupt dyndep output")
  # ... and it failed for the corruption: the collator rejected the .ddi.
  # A dyndep step that could not find its fragment converter failed with the
  # same status before the corrupted file was ever read (reprobuild-pm
  # issues/2026-11-23-reprobuild-cmake-dyndep-wrapper-finds-its-fragment-converter-at-a-developers-home-path.md).
  assert_contains("${corrupt_output}" "cmake_ninja_dyndep failed to parse" "corrupt dyndep output")
  assert_not_contains("${corrupt_output}" "repro-cmake-dyndep-fragment" "corrupt dyndep output")
  assert_contains("${corrupt_output}" "compile-app-CMakeFiles_app.dir_main.cpp.o status=asBlocked" "corrupt dyndep output")
  assert_contains("${corrupt_output}" "compile-app-CMakeFiles_app.dir_m.cppm.o status=asBlocked" "corrupt dyndep output")
  assert_file_not_exists("${corrupt_binary_dir}/app" "corrupt dyndep fail-closed")
  assert_file_not_exists("${corrupt_binary_dir}/CMakeFiles/app.dir/main.cpp.o" "corrupt dyndep fail-closed")
  assert_file_not_exists("${corrupt_binary_dir}/CMakeFiles/app.dir/m.cppm.o" "corrupt dyndep fail-closed")
elseif(TEST_MODE STREQUAL "language_profile_matrix")
  resolve_swift_compiler(swift_compiler)
  if(NOT "${swift_compiler}" STREQUAL "")
    set(swift_source_dir "${TEST_BINARY_ROOT}/swift-src")
    set(swift_binary_dir "${TEST_BINARY_ROOT}/swift-build")
    write_swift_profile_project("${swift_source_dir}" ReprobuildSwiftProfile)
    swift_config_args(swift_args "${swift_compiler}")
    run_configure("${swift_source_dir}" "${swift_binary_dir}" TRUE ""
      ${swift_args})
    file(READ "${swift_binary_dir}/reprobuild.nim" swift_provider)
    foreach(expected IN ITEMS
        "compile-swiftapp-Swift"
        "output-file-map.json"
        "helper.custom.swiftdeps"
        "helper.custom.dia")
      assert_contains("${swift_provider}" "${expected}" "Swift profile provider")
    endforeach()
    start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
    run_build("${swift_binary_dir}" "swiftapp" "${runquota_socket}" swift_output)
    stop_runquota("${runquota_pid}")
    execute_process(COMMAND "${swift_binary_dir}/swiftapp" RESULT_VARIABLE swift_result)
    if(NOT swift_result EQUAL 0)
      message(FATAL_ERROR "Swift profile executable failed with ${swift_result}")
    endif()
    assert_file_exists("${swift_binary_dir}/CMakeFiles/swiftapp.dir/output-file-map.json" "Swift output map")
    assert_file_exists("${swift_binary_dir}/helper.custom.swiftdeps" "Swift custom swiftdeps")
    assert_file_exists("${swift_binary_dir}/helper.custom.dia" "Swift custom diagnostics")
  endif()

  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(bundle_source_dir "${TEST_BINARY_ROOT}/bundle-src")
    set(bundle_binary_dir "${TEST_BINARY_ROOT}/bundle-build")
    write_apple_bundle_project("${bundle_source_dir}" ReprobuildAppleBundle)
    run_configure("${bundle_source_dir}" "${bundle_binary_dir}" TRUE "")
    file(READ "${bundle_binary_dir}/reprobuild.nim" bundle_provider)
    assert_contains("${bundle_provider}" "bundle-content-bundleapp" "Apple bundle provider")
    assert_contains("${bundle_provider}" "bundle-content-ReproKit" "Apple framework provider")
    assert_contains("${bundle_provider}" "bundle-content-reproplug" "Apple CFBundle provider")
    start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
    run_build("${bundle_binary_dir}" "" "${runquota_socket}" bundle_output)
    stop_runquota("${runquota_pid}")
    assert_file_exists("${bundle_binary_dir}/bundleapp.app/Contents/MacOS/bundleapp" "Apple bundle executable")
    assert_file_exists("${bundle_binary_dir}/bundleapp.app/Contents/Info.plist" "Apple bundle Info.plist")
    assert_file_exists("${bundle_binary_dir}/bundleapp.app/Contents/Resources/data.txt" "Apple bundle resource")
    assert_file_exists("${bundle_binary_dir}/ReproKit.framework/Versions/A/ReproKit" "Apple framework library")
    assert_file_exists("${bundle_binary_dir}/ReproKit.framework/Versions/A/Resources/Info.plist" "Apple framework Info.plist")
    assert_file_exists("${bundle_binary_dir}/ReproKit.framework/Versions/A/Resources/fwdata.txt" "Apple framework resource")
    assert_file_exists("${bundle_binary_dir}/reproplug.bundle/Contents/MacOS/reproplug" "Apple CFBundle library")
    assert_file_exists("${bundle_binary_dir}/reproplug.bundle/Contents/Info.plist" "Apple CFBundle Info.plist")
    assert_file_exists("${bundle_binary_dir}/reproplug.bundle/Contents/Resources/plugdata.txt" "Apple CFBundle resource")
  endif()

  resolve_cuda_compiler(cuda_compiler)
  if(NOT "${cuda_compiler}" STREQUAL "")
    run_cuda_available_fixture("cuda-available" "${cuda_compiler}" "")
  else()
    set(cuda_source_dir "${TEST_BINARY_ROOT}/cuda-unavailable-src")
    set(cuda_binary_dir "${TEST_BINARY_ROOT}/cuda-unavailable-build")
    write_cuda_unavailable_project("${cuda_source_dir}" ReprobuildCudaUnavailable)
    run_configure("${cuda_source_dir}" "${cuda_binary_dir}" FALSE
      "Reprobuild profile unavailable: CUDA compiler")
  endif()

  resolve_clang_cuda_compiler(clang_cuda_compiler)
  if(NOT "${clang_cuda_compiler}" STREQUAL "")
    run_clang_cuda_available_fixture("clang-cuda-available" "${clang_cuda_compiler}")
  else()
    set(clang_cuda_source_dir "${TEST_BINARY_ROOT}/clang-cuda-unavailable-src")
    set(clang_cuda_binary_dir "${TEST_BINARY_ROOT}/clang-cuda-unavailable-build")
    write_cuda_unavailable_project("${clang_cuda_source_dir}" ReprobuildClangCudaUnavailable)
    run_configure("${clang_cuda_source_dir}" "${clang_cuda_binary_dir}" FALSE
      "Reprobuild profile unavailable: Clang CUDA fatbinary"
      "-DCMAKE_REPROBUILD_CUDA_PROFILE=ClangFatbinary")
  endif()

  resolve_ispc_compiler(ispc_compiler)
  if(NOT "${ispc_compiler}" STREQUAL "")
    run_ispc_available_fixture("ispc-available" "${ispc_compiler}")
  else()
    set(ispc_source_dir "${TEST_BINARY_ROOT}/ispc-unavailable-src")
    set(ispc_binary_dir "${TEST_BINARY_ROOT}/ispc-unavailable-build")
    write_ispc_unavailable_project("${ispc_source_dir}" ReprobuildIspcUnavailable)
    run_configure("${ispc_source_dir}" "${ispc_binary_dir}" FALSE
      "Reprobuild profile unavailable: ISPC compiler"
      "-DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}")
  endif()
elseif(TEST_MODE STREQUAL "profile_unavailable_diagnostics")
  resolve_cuda_compiler(cuda_compiler)
  if("${cuda_compiler}" STREQUAL "")
    set(cuda_source_dir "${TEST_BINARY_ROOT}/cuda-unavailable-src")
    set(cuda_binary_dir "${TEST_BINARY_ROOT}/cuda-unavailable-build")
    write_cuda_unavailable_project("${cuda_source_dir}" ReprobuildCudaUnavailable)
    run_configure("${cuda_source_dir}" "${cuda_binary_dir}" FALSE
      "Reprobuild profile unavailable: CUDA compiler")
  else()
    run_cuda_available_fixture("cuda-available" "${cuda_compiler}" "")
  endif()

  resolve_clang_cuda_compiler(clang_cuda_compiler)
  if("${clang_cuda_compiler}" STREQUAL "")
    set(clang_cuda_source_dir "${TEST_BINARY_ROOT}/clang-cuda-unavailable-src")
    set(clang_cuda_binary_dir "${TEST_BINARY_ROOT}/clang-cuda-unavailable-build")
    write_cuda_unavailable_project("${clang_cuda_source_dir}" ReprobuildClangCudaUnavailable)
    run_configure("${clang_cuda_source_dir}" "${clang_cuda_binary_dir}" FALSE
      "Reprobuild profile unavailable: Clang CUDA fatbinary"
      "-DCMAKE_REPROBUILD_CUDA_PROFILE=ClangFatbinary")
  else()
    run_clang_cuda_available_fixture("clang-cuda-available" "${clang_cuda_compiler}")
  endif()

  resolve_ispc_compiler(ispc_compiler)
  if("${ispc_compiler}" STREQUAL "")
    set(ispc_source_dir "${TEST_BINARY_ROOT}/ispc-unavailable-src")
    set(ispc_binary_dir "${TEST_BINARY_ROOT}/ispc-unavailable-build")
    write_ispc_unavailable_project("${ispc_source_dir}" ReprobuildIspcUnavailable)
    run_configure("${ispc_source_dir}" "${ispc_binary_dir}" FALSE
      "Reprobuild profile unavailable: ISPC compiler"
      "-DCMAKE_CXX_COMPILER=${TEST_CXX_COMPILER}")
  else()
    run_ispc_available_fixture("ispc-available" "${ispc_compiler}")
  endif()

  if(NOT CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(bundle_source_dir "${TEST_BINARY_ROOT}/apple-unavailable-src")
    set(bundle_binary_dir "${TEST_BINARY_ROOT}/apple-unavailable-build")
    write_apple_bundle_project("${bundle_source_dir}" ReprobuildAppleUnavailable)
    run_configure("${bundle_source_dir}" "${bundle_binary_dir}" FALSE
      "Reprobuild profile unavailable: Apple bundle")
  else()
    set(bundle_source_dir "${TEST_BINARY_ROOT}/apple-available-src")
    set(bundle_binary_dir "${TEST_BINARY_ROOT}/apple-available-build")
    write_apple_bundle_project("${bundle_source_dir}" ReprobuildAppleAvailable)
    run_configure("${bundle_source_dir}" "${bundle_binary_dir}" TRUE "")
    start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
    run_build("${bundle_binary_dir}" "" "${runquota_socket}" bundle_output)
    stop_runquota("${runquota_pid}")
    assert_file_exists("${bundle_binary_dir}/ReproKit.framework/Versions/A/Resources/Info.plist" "Apple framework Info.plist")
    assert_file_exists("${bundle_binary_dir}/reproplug.bundle/Contents/Info.plist" "Apple CFBundle Info.plist")
  endif()
elseif(TEST_MODE STREQUAL "language_byproduct_metadata")
  resolve_swift_compiler(swift_compiler)
  if(NOT "${swift_compiler}" STREQUAL "")
    set(split_source_dir "${TEST_BINARY_ROOT}/swift-split-src")
    set(split_binary_dir "${TEST_BINARY_ROOT}/swift-split-build")
    write_swift_split_project("${split_source_dir}" ReprobuildSwiftSplit)
    swift_config_args(swift_args "${swift_compiler}")
    run_configure("${split_source_dir}" "${split_binary_dir}" TRUE ""
      ${swift_args})
    file(READ "${split_binary_dir}/CMakeFiles/reprobuild/provider.meta" split_metadata)
    assert_contains("${split_metadata}" "m8_swift_output_maps=generated" "Swift split metadata")
    assert_contains("${split_metadata}" "m8_swift_split=generated" "Swift split metadata")
    file(READ "${split_binary_dir}/reprobuild.nim" split_provider)
    assert_contains("${split_provider}" "emit-module-splitapp" "Swift split provider")
    assert_contains("${split_provider}" ".swiftdeps" "Swift split provider")
    assert_contains("${split_provider}" ".dia" "Swift split provider")
    start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
    run_build("${split_binary_dir}" "splitapp" "${runquota_socket}" split_output)
    stop_runquota("${runquota_pid}")
    execute_process(COMMAND "${split_binary_dir}/splitapp" RESULT_VARIABLE split_result)
    if(NOT split_result EQUAL 0)
      message(FATAL_ERROR "Swift split executable failed with ${split_result}")
    endif()
    file(READ "${split_binary_dir}/CMakeFiles/reprobuild/clean.manifest" split_clean)
    assert_contains("${split_clean}" "output-file-map.json" "Swift clean manifest")
    assert_contains("${split_clean}" ".swiftdeps" "Swift clean manifest")
    report_path_from_output("${split_output}" split_report_path)
    file(READ "${split_report_path}" split_report)
    assert_contains("${split_report}" "emit-module-splitapp" "Swift split scheduler report")
  endif()

  if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
    set(bundle_source_dir "${TEST_BINARY_ROOT}/bundle-meta-src")
    set(bundle_binary_dir "${TEST_BINARY_ROOT}/bundle-meta-build")
    write_apple_bundle_project("${bundle_source_dir}" ReprobuildAppleBundleMeta)
    run_configure("${bundle_source_dir}" "${bundle_binary_dir}" TRUE "")
    file(READ "${bundle_binary_dir}/CMakeFiles/reprobuild/provider.meta" bundle_metadata)
    assert_contains("${bundle_metadata}" "m8_apple_bundles=generated" "Apple bundle metadata")
    file(READ "${bundle_binary_dir}/CMakeFiles/reprobuild/clean.manifest" bundle_clean)
    assert_contains("${bundle_clean}" "Info.plist" "Apple bundle clean manifest")
    assert_contains("${bundle_clean}" "Resources/data.txt" "Apple bundle clean manifest")
    assert_contains("${bundle_clean}" "ReproKit.framework" "Apple framework clean manifest")
    assert_contains("${bundle_clean}" "reproplug.bundle" "Apple CFBundle clean manifest")
    start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
    run_build("${bundle_binary_dir}" "" "${runquota_socket}" bundle_output)
    stop_runquota("${runquota_pid}")
    report_path_from_output("${bundle_output}" bundle_report_path)
    file(READ "${bundle_report_path}" bundle_report)
    assert_contains("${bundle_report}" "bundle-content-bundleapp" "Apple bundle scheduler report")
    assert_contains("${bundle_report}" "bundle-content-ReproKit" "Apple framework scheduler report")
    assert_contains("${bundle_report}" "bundle-content-reproplug" "Apple CFBundle scheduler report")
    assert_file_exists("${bundle_binary_dir}/ReproKit.framework/Versions/A/Resources/Info.plist" "Apple framework Info.plist")
    assert_file_exists("${bundle_binary_dir}/reproplug.bundle/Contents/Info.plist" "Apple CFBundle Info.plist")
  endif()

  resolve_cuda_compiler(cuda_compiler)
  if(NOT "${cuda_compiler}" STREQUAL "")
    run_cuda_available_fixture("cuda-byproducts" "${cuda_compiler}" "")
  endif()

  resolve_clang_cuda_compiler(clang_cuda_compiler)
  if(NOT "${clang_cuda_compiler}" STREQUAL "")
    run_clang_cuda_available_fixture("clang-cuda-byproducts" "${clang_cuda_compiler}")
  endif()

  resolve_ispc_compiler(ispc_compiler)
  if(NOT "${ispc_compiler}" STREQUAL "")
    run_ispc_available_fixture("ispc-byproducts" "${ispc_compiler}")
  endif()
elseif(TEST_MODE STREQUAL "hcr_c_fixture")
  set(hcr_source_dir "${TEST_BINARY_ROOT}/hcr-src")
  set(hcr_binary_dir "${TEST_BINARY_ROOT}/hcr-build")
  write_hcr_project("${hcr_source_dir}" ReprobuildHcrFixture)
  run_configure("${hcr_source_dir}" "${hcr_binary_dir}" TRUE ""
    "-DCMAKE_REPROBUILD_HCR=OFF")

  file(READ "${hcr_binary_dir}/CMakeFiles/reprobuild/provider.meta" hcr_metadata)
  assert_contains("${hcr_metadata}" "m10_hcr_targets=generated" "HCR provider metadata")
  assert_contains("${hcr_metadata}" "hcr_targets=hcrapp" "HCR provider metadata")
  assert_not_contains("${hcr_metadata}" "hcr_targets=plain" "HCR provider metadata")
  assert_not_contains("${hcr_metadata}" "hcr_targets=globalhcr" "HCR provider metadata")
  file(READ "${hcr_binary_dir}/compile_commands.json" hcr_compile_commands)
  foreach(expected IN ITEMS
      "-g"
      "-fpatchable-function-entry=2,0"
      "-fno-inline"
      "-fno-optimize-sibling-calls"
      "${hcr_source_dir}/main.c"
      "${hcr_source_dir}/helper.c")
    assert_contains("${hcr_compile_commands}" "${expected}" "HCR compile commands")
  endforeach()
  file(READ "${hcr_binary_dir}/reprobuild.nim" hcr_provider)
  assert_contains("${hcr_provider}" "hcr-linkgraph-hcrapp" "HCR generated provider")
  assert_contains("${hcr_provider}" "CMakeFiles/reprobuild/hcr/" "HCR generated provider")

  run_hcr_metadata_reader("${hcr_binary_dir}" "validate" "" reader_output)
  assert_contains("${reader_output}" "target=hcrapp" "HCR metadata reader")
  assert_contains("${reader_output}" "profile=clang-gcc-debug-patchable-no-lto-v1" "HCR metadata reader")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${hcr_binary_dir}" "hcrapp" "${runquota_socket}" hcr_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${hcr_output}" "hcr-linkgraph-hcrapp status=asSucceeded launched=true" "HCR build output")
  execute_process(COMMAND "${hcr_binary_dir}/hcrapp" RESULT_VARIABLE hcr_result)
  if(NOT hcr_result EQUAL 0)
    message(FATAL_ERROR "HCR executable failed with ${hcr_result}")
  endif()
  file(GLOB hcr_linkgraphs "${hcr_binary_dir}/CMakeFiles/reprobuild/hcr/*.linkgraph")
  list(LENGTH hcr_linkgraphs hcr_linkgraph_count)
  if(NOT hcr_linkgraph_count EQUAL 1)
    message(FATAL_ERROR "Expected one HCR linkgraph evidence file, found ${hcr_linkgraph_count}: ${hcr_linkgraphs}")
  endif()
  list(GET hcr_linkgraphs 0 hcr_linkgraph)
  file(READ "${hcr_linkgraph}" hcr_linkgraph_text)
  assert_contains("${hcr_linkgraph_text}" "schema_id=reprobuild.hcr.linkgraph-evidence.v1" "HCR linkgraph evidence")
  assert_contains("${hcr_linkgraph_text}" "symbols_begin" "HCR linkgraph evidence")

  set(global_hcr_binary_dir "${TEST_BINARY_ROOT}/hcr-global-build")
  run_configure("${hcr_source_dir}" "${global_hcr_binary_dir}" TRUE ""
    "-DCMAKE_REPROBUILD_HCR=ON")
  file(READ "${global_hcr_binary_dir}/CMakeFiles/reprobuild/provider.meta" global_hcr_metadata)
  assert_contains("${global_hcr_metadata}" "m10_hcr_targets=generated" "global HCR provider metadata")
  assert_contains("${global_hcr_metadata}" "hcrapp" "global HCR provider metadata")
  assert_contains("${global_hcr_metadata}" "globalhcr" "global HCR provider metadata")
  assert_not_contains("${global_hcr_metadata}" "hcr_targets=plain" "global HCR provider metadata")
elseif(TEST_MODE STREQUAL "hcr_affected_object_lookup")
  set(hcr_source_dir "${TEST_BINARY_ROOT}/hcr-affected-src")
  set(hcr_binary_dir "${TEST_BINARY_ROOT}/hcr-affected-build")
  write_hcr_project("${hcr_source_dir}" ReprobuildHcrAffected)
  run_configure("${hcr_source_dir}" "${hcr_binary_dir}" TRUE "")
  run_hcr_metadata_reader("${hcr_binary_dir}" "affected" "${hcr_source_dir}/helper.c" affected_before)
  assert_contains("${affected_before}" "affected=${hcr_source_dir}/helper.c" "HCR affected lookup")
  assert_contains("${affected_before}" "helper.c.o" "HCR affected lookup")
  assert_contains("${affected_before}" "link=link-hcrapp" "HCR affected lookup")
  assert_contains("${affected_before}" "linkgraph=CMakeFiles/reprobuild/hcr/" "HCR affected lookup")

  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_build("${hcr_binary_dir}" "hcrapp" "${runquota_socket}" hcr_first_output)
  file(WRITE "${hcr_source_dir}/helper.c"
    "int hcr_helper(int value) { return value + 2; }\n"
    "int hcr_m10_changed_symbol(void) { return 10; }\n")
  run_build("${hcr_binary_dir}" "hcrapp" "${runquota_socket}" hcr_second_output)
  stop_runquota("${runquota_pid}")
  assert_contains("${hcr_second_output}" "helper.c.o status=asSucceeded launched=true" "HCR incremental output")
  assert_contains("${hcr_second_output}" "action: link-hcrapp status=asSucceeded launched=true" "HCR incremental output")
  assert_contains("${hcr_second_output}" "hcr-linkgraph-hcrapp status=asSucceeded launched=true" "HCR incremental output")
  assert_not_contains("${hcr_second_output}" "main.c.o status=asSucceeded launched=true" "HCR incremental output")
  run_hcr_metadata_reader("${hcr_binary_dir}" "affected" "${hcr_source_dir}/helper.c" affected_after)
  assert_contains("${affected_after}" "compile=compile-hcrapp" "HCR affected lookup after edit")
  file(GLOB hcr_linkgraphs "${hcr_binary_dir}/CMakeFiles/reprobuild/hcr/*.linkgraph")
  list(GET hcr_linkgraphs 0 hcr_linkgraph)
  file(READ "${hcr_linkgraph}" hcr_linkgraph_text)
  if(APPLE)
    set(hcr_changed_symbol "_hcr_m10_changed_symbol")
  else()
    set(hcr_changed_symbol "hcr_m10_changed_symbol")
  endif()
  assert_contains("${hcr_linkgraph_text}" "${hcr_changed_symbol}" "HCR linkgraph after edit")
elseif(TEST_MODE STREQUAL "hcr_rejects_incompatible_target")
  run_hcr_reject_case("compile-flto"
    "affected object lookup")
  run_hcr_reject_case("link-lto"
    "LTO/linker-plugin behavior")
  run_hcr_reject_case("no-debug"
    "disabled by compile flags")
  run_hcr_reject_case("ipo"
    "object-to-link metadata")
  run_hcr_reject_case("static-library"
    "STATIC_LIBRARY")
  run_hcr_reject_case("object-library"
    "OBJECT_LIBRARY")
  run_hcr_reject_case("asm-source"
    "uses language 'ASM'")
elseif(TEST_MODE STREQUAL "msvc_import_library_metadata")
  # Generator metadata on any host. Forcing an MSVC-ABI Clang identity lets a
  # non-Windows host see the Windows link graph; the librarian paths are
  # recorded, never run. The real links are msvc_import_library_build and
  # msvc_import_library_cache.
  set(source_dir "${TEST_BINARY_ROOT}/src")
  set(binary_dir "${TEST_BINARY_ROOT}/build")
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.20)\n"
    "project(MsvcImportLibraryMetadata C)\n"
    "add_library(no_exports SHARED no_exports.c)\n"
    "set_target_properties(no_exports PROPERTIES ARCHIVE_OUTPUT_DIRECTORY custom-import)\n")
  file(WRITE "${source_dir}/no_exports.c" "static int internal_value = 1;\n")
  set(forced_msvc_clang
    "-DCMAKE_SYSTEM_NAME=Windows"
    "-DCMAKE_C_COMPILER_ID=Clang"
    "-DCMAKE_C_SIMULATE_ID=MSVC"
    "-DCMAKE_C_COMPILER_FRONTEND_VARIANT=MSVC"
    "-DCMAKE_C_COMPILER_VERSION=19.1"
    "-DCMAKE_C_COMPILER_FORCED=TRUE"
    "-DCMAKE_C_COMPILER_WORKS=TRUE"
    "-DCMAKE_RC_COMPILER=${TEST_C_COMPILER}")

  # An LLVM toolchain: the empty library comes from llvm-dlltool.
  set(dlltool "${TEST_BINARY_ROOT}/llvm/bin/llvm-dlltool")
  run_configure("${source_dir}" "${binary_dir}" TRUE "" ${forced_msvc_clang}
    "-DCMAKE_C_COMPILER_ARCHITECTURE_ID=x64"
    "-DCMAKE_DLLTOOL=${dlltool}")
  file(READ "${binary_dir}/reprobuild.nim" provider)
  assert_contains("${provider}"
    "outputs = @[\"no_exports.dll\", \"custom-import/no_exports.lib\"]"
    "MSVC import library is obligatory")
  assert_not_contains("${provider}" "optionalOutputs" "MSVC import library")
  assert_contains("${provider}" "/IMPLIB:custom-import/no_exports.lib"
    "MSVC import library location")
  string(REGEX MATCH
    "\"-E\", \"__reprobuild_link_with_import_library\", \"custom-import/no_exports\\.lib\", \"[^\"]*/llvm-dlltool\", \"-m\", \"i386:x86-64\", \"-d\", \"(CMakeFiles/reprobuild/empty-import/[^\"]+\\.def)\", \"-l\", \"custom-import/no_exports\\.lib\", \"--\", "
    link_step "${provider}")
  if(NOT link_step)
    message(FATAL_ERROR "The link step does not create the empty import library with llvm-dlltool.\n${provider}")
  endif()
  set(def_file "${binary_dir}/${CMAKE_MATCH_1}")
  assert_contains("${provider}" "\"${CMAKE_MATCH_1}\"]"
    "the definition file is a declared input")
  file(READ "${def_file}" def_text)
  assert_contains("${def_text}" "LIBRARY \"no_exports.dll\"\nEXPORTS\n"
    "empty import library definition")

  # An MSVC toolchain without llvm-dlltool: the MSVC librarian writes it, and
  # /Brepro keeps its bytes reproducible. A dlltool that is not
  # llvm-dlltool (binutils) is not used for an MSVC-ABI image.
  set(librarian "${TEST_BINARY_ROOT}/msvc/bin/lib.exe")
  run_configure("${source_dir}" "${binary_dir}" TRUE "" ${forced_msvc_clang}
    "-DCMAKE_C_COMPILER_ARCHITECTURE_ID=ARM64"
    "-DCMAKE_AR=${librarian}"
    "-DCMAKE_DLLTOOL=${TEST_BINARY_ROOT}/binutils/bin/dlltool")
  file(READ "${binary_dir}/reprobuild.nim" provider)
  assert_matches("${provider}"
    "\"__reprobuild_link_with_import_library\", \"custom-import/no_exports\\.lib\", \"[^\"]*/msvc/bin/lib\\.exe\", \"/NOLOGO\", \"/Brepro\", \"/DEF:CMakeFiles/reprobuild/empty-import/[^\"]+\\.def\", \"/OUT:custom-import/no_exports\\.lib\", \"/MACHINE:ARM64\", \"--\", "
    "MSVC librarian creates the empty import library")

  # A target machine the generator cannot name fails the configure rather
  # than emitting a link step that cannot keep its promise.
  run_configure("${source_dir}" "${binary_dir}" FALSE
    "the target machine is unknown" ${forced_msvc_clang}
    "-DCMAKE_C_COMPILER_ARCHITECTURE_ID=IA64"
    "-DCMAKE_DLLTOOL=${dlltool}")
elseif(TEST_MODE STREQUAL "msvc_import_library_build")
  # Real links with MSVC link.exe, driven by a clang that targets the MSVC
  # ABI (TEST_C_COMPILER), through `cmake --build` and Reprobuild.
  if(NOT CMAKE_HOST_WIN32)
    message(FATAL_ERROR "msvc_import_library_build links with MSVC link.exe and needs a Windows host.")
  endif()
  set(source_dir "${TEST_BINARY_ROOT}/src")
  write_msvc_import_library_project("${source_dir}")

  # Two independent builds of the same sources with llvm-dlltool (the
  # clang toolchain's own) creating the empty libraries.
  foreach(build IN ITEMS dlltool-1 dlltool-2)
    set(binary_dir "${TEST_BINARY_ROOT}/${build}")
    run_configure("${source_dir}" "${binary_dir}" TRUE "" "-DCMAKE_LINKER_TYPE=MSVC")
    file(GLOB compiler_info_files "${binary_dir}/CMakeFiles/*/CMakeCCompiler.cmake")
    list(GET compiler_info_files 0 compiler_info_file)
    file(READ "${compiler_info_file}" compiler_info)
    assert_contains("${compiler_info}" "set(CMAKE_C_SIMULATE_ID \"MSVC\")"
      "TEST_C_COMPILER must target the MSVC ABI")
    assert_contains("${compiler_info}" "set(CMAKE_C_COMPILER_LINKER_ID \"MSVC\")"
      "the link must use MSVC link.exe")
    run_reprobuild_build_without_runquota("${binary_dir}" build_output)
    check_msvc_import_library_build("${binary_dir}" "${build}")
    file(READ "${binary_dir}/reprobuild.nim" provider)
    assert_matches("${provider}"
      "\"__reprobuild_link_with_import_library\", \"noexp\\.lib\", \"[^\"]*llvm-dlltool(\\.exe)?\", "
      "${build}: llvm-dlltool creates the empty import library")
    assert_contains("${provider}" "\"-fuse-ld=link\"" "${build}: link.exe link")
  endforeach()
  foreach(lib IN ITEMS noexp plugin_host)
    file(SHA256 "${TEST_BINARY_ROOT}/dlltool-1/${lib}.lib" first)
    file(SHA256 "${TEST_BINARY_ROOT}/dlltool-2/${lib}.lib" second)
    if(NOT first STREQUAL second)
      message(FATAL_ERROR "${lib}.lib differs between two builds: ${first} vs ${second}")
    endif()
    set(dlltool_${lib}_sha "${first}")
  endforeach()

  # The MSVC librarian, when the toolchain offers no llvm-dlltool. A
  # binutils-named dlltool is not one, so naming a path that does not exist
  # leaves the librarian (MSVC link.exe in /LIB mode) as the only choice.
  set(binary_dir "${TEST_BINARY_ROOT}/librarian")
  run_configure("${source_dir}" "${binary_dir}" TRUE "" "-DCMAKE_LINKER_TYPE=MSVC"
    "-DCMAKE_DLLTOOL=${TEST_BINARY_ROOT}/no-llvm/dlltool.exe")
  file(READ "${binary_dir}/reprobuild.nim" provider)
  assert_matches("${provider}"
    "\"__reprobuild_link_with_import_library\", \"noexp\\.lib\", \"[^\"]*[Ll][Ii][Nn][Kk]\\.exe\", \"/LIB\", \"/NOLOGO\", \"/Brepro\", "
    "librarian: MSVC link.exe /LIB creates the empty import library")
  run_reprobuild_build_without_runquota("${binary_dir}" build_output)
  check_msvc_import_library_build("${binary_dir}" "librarian")
  file(SHA256 "${binary_dir}/noexp.lib" librarian_first)
  # A missing import library is produced again by the next build, with the
  # same bytes (the link edge re-runs: on this host a monitored link edge is
  # not published to the cache, see msvc_import_library_cache).
  file(REMOVE "${binary_dir}/noexp.lib")
  run_reprobuild_build_without_runquota("${binary_dir}" build_output)
  check_msvc_import_library_build("${binary_dir}" "librarian rebuild")
  file(SHA256 "${binary_dir}/noexp.lib" librarian_second)
  if(NOT librarian_first STREQUAL librarian_second)
    message(FATAL_ERROR "The librarian's noexp.lib is not reproducible: ${librarian_first} vs ${librarian_second}")
  endif()

  # An earlier link's import library never survives a link that exports
  # nothing: link.exe would leave the old file in place.
  set(binary_dir "${TEST_BINARY_ROOT}/dlltool-1")
  assert_import_library("${binary_dir}/flip.lib" flip "flip with its export")
  import_library_names("${binary_dir}/flip.lib" flip_value has_export)
  if(NOT has_export)
    message(FATAL_ERROR "flip.lib lacks flip_value before the export is removed.")
  endif()
  file(WRITE "${source_dir}/flip.c" "int flip_value(void) { return 7; }\n")
  run_reprobuild_build_without_runquota("${binary_dir}" build_output)
  assert_import_library("${binary_dir}/flip.lib" flip "flip without its export")
  import_library_names("${binary_dir}/flip.lib" flip_value has_export)
  if(has_export)
    message(FATAL_ERROR "flip.lib still imports flip_value after flip.dll stopped exporting it.")
  endif()
elseif(TEST_MODE STREQUAL "msvc_import_library_cache")
  # A cache hit restores the import library the link step created. lld-link
  # is told to write no import library (/noimplib), which is what link.exe
  # does for an image that exports nothing, so the link step must create it.
  # Cross-links a Windows DLL and executable without any SDK or C runtime
  # (-nostdlib, /nodefaultlib, explicit entry points), so it runs on a host
  # with only clang, lld-link and llvm-dlltool. Not registered on Windows,
  # whose monitored link edges are not published to the cache.
  # TEST_C_COMPILER stays the host compiler (the shared smoke configure above
  # links a host executable); TEST_MSVC_C_COMPILER is the clang that targets
  # the MSVC ABI.
  if(NOT DEFINED TEST_MSVC_C_COMPILER OR "${TEST_MSVC_C_COMPILER}" STREQUAL "")
    message(FATAL_ERROR "TEST_MSVC_C_COMPILER is required")
  endif()
  set(TEST_C_COMPILER "${TEST_MSVC_C_COMPILER}")
  set(source_dir "${TEST_BINARY_ROOT}/src")
  set(binary_dir "${TEST_BINARY_ROOT}/build")
  file(REMOVE_RECURSE "${source_dir}")
  file(MAKE_DIRECTORY "${source_dir}")
  file(WRITE "${source_dir}/CMakeLists.txt"
    "cmake_minimum_required(VERSION 3.29)\n"
    "project(MsvcImportLibraryCache C)\n"
    "set(CMAKE_C_USING_LINKER_DEFAULT -fuse-ld=lld)\n"
    "add_library(noexp SHARED noexp.c)\n"
    "add_executable(app main.c)\n"
    "target_link_libraries(app PRIVATE noexp)\n")
  file(WRITE "${source_dir}/noexp.c" "static int noexp_internal = 1;\n")
  file(WRITE "${source_dir}/main.c" "int main(void) { return 0; }\n")
  # The project selects lld as `-fuse-ld=lld`, clang's spelling for lld
  # (lld-link for an MSVC target) on every host; Windows-Clang.cmake spells
  # the default `-fuse-ld=lld-link`, which only clang on Windows accepts.
  # /Brepro: without it lld-link stamps the image with the current time,
  # which the engine reports as unblessed entropy and refuses to cache.
  set(no_runtime
    "-nostdlib -Xlinker /nodefaultlib -Xlinker /Brepro")
  run_configure("${source_dir}" "${binary_dir}" TRUE ""
    "-DCMAKE_SYSTEM_NAME=Windows"
    "-DCMAKE_C_COMPILER_TARGET=x86_64-pc-windows-msvc"
    "-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY"
    "-DCMAKE_C_STANDARD_LIBRARIES="
    "-DCMAKE_SHARED_LINKER_FLAGS=${no_runtime} -Xlinker /noentry -Xlinker /noimplib"
    "-DCMAKE_EXE_LINKER_FLAGS=${no_runtime} -Xlinker /entry:main -Xlinker /subsystem:console")
  # A deleted output is restored from the cache only under
  # --restore-cached-outputs (reprobuild S7); without it a missing output
  # re-runs its edge. The flag also makes the build store output payloads.
  # A private action cache keeps an earlier run's records out of the result.
  set(restore --restore-cached-outputs --log=actions --progress=none
    "--action-cache-root=${TEST_BINARY_ROOT}/action-cache")
  start_runquota("${TEST_BINARY_ROOT}" runquota_socket runquota_pid)
  run_direct_repro_build("${binary_dir}" all "${runquota_socket}" first_output ${restore})
  assert_import_library("${binary_dir}/noexp.lib" noexp "created import library")
  assert_file_exists("${binary_dir}/app.exe" "consumer linked against it")
  file(SHA256 "${binary_dir}/noexp.lib" created_sha)
  file(READ "${binary_dir}/reprobuild.nim" provider)
  assert_matches("${provider}"
    "\"__reprobuild_link_with_import_library\", \"noexp\\.lib\", \"[^\"]*llvm-dlltool[^\"]*\", "
    "llvm-dlltool creates the empty import library")
  assert_contains("${provider}" "/noimplib" "lld-link writes no import library")
  # The process trees of lld-link and llvm-dlltool read entropy
  # (arc4random), so the engine publishes the link edge only once its
  # determinism probe has seen a second run with identical inputs write
  # identical outputs. Run it once more for that.
  file(REMOVE "${binary_dir}/noexp.lib" "${binary_dir}/noexp.dll")
  run_direct_repro_build("${binary_dir}" all "${runquota_socket}" second_output ${restore})
  file(SHA256 "${binary_dir}/noexp.lib" recreated_sha)
  if(NOT created_sha STREQUAL recreated_sha)
    message(FATAL_ERROR "A second link wrote a different noexp.lib: ${created_sha} vs ${recreated_sha}")
  endif()
  file(REMOVE "${binary_dir}/noexp.lib" "${binary_dir}/noexp.dll")
  run_direct_repro_build("${binary_dir}" all "${runquota_socket}" third_output ${restore})
  stop_runquota("${runquota_pid}")
  # The earlier builds' output says whether the link edge was published.
  assert_contains("${third_output}" "action: link-noexp status=asCacheHit launched=false"
    "the link edge is served from the cache (first build:\n${first_output}\nsecond build:\n${second_output}\n)")
  assert_import_library("${binary_dir}/noexp.lib" noexp "restored import library")
  file(SHA256 "${binary_dir}/noexp.lib" restored_sha)
  if(NOT created_sha STREQUAL restored_sha)
    message(FATAL_ERROR "The restored noexp.lib differs: ${created_sha} vs ${restored_sha}")
  endif()
else()
  message(FATAL_ERROR "Unknown TEST_MODE: ${TEST_MODE}")
endif()
