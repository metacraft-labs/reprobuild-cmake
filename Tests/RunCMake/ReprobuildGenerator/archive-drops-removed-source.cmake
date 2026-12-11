# Protects: once a source has left a static library, a build in a build
# directory that still holds an earlier build's archive gives the library
# exactly the members a clean build of the same sources gives it, and so
# does the action cache:
#
# - the build tree's archive holds no member compiled from the removed
#   source, so a consumer that still calls into that source fails to link,
#   as it does in a clean build;
# - the archive the action cache records for the new object list is that
#   archive too, so an archive restored from the cache holds no such member.
#
# The archive of a toolchain without the MSVC frontend is written by
# `ar rcs <archive> <objects...>`. `ar r` updates an existing archive: it
# replaces the members it is given and keeps every other one. Run over the
# archive an earlier build left, it keeps the member of the removed source,
# a consumer links code a clean build does not have, and the action cache
# records that archive under the new object list (its key does not cover
# what the action's own output held before it ran). CMake's own rules delete
# the archive before creating it (cmNinjaNormalTargetGenerator).
#
# The test builds `add_library(foo STATIC a.c b.c)` and an executable that
# calls `bfun()` from b.c. It then drops b.c from the library and deletes it,
# configures the same build directory afresh (`cmake --fresh`) and builds the
# library there. A fresh configure removes CMakeCache.txt and CMakeFiles/,
# and with them the record of what the build directory holds, but not the
# outputs themselves: libfoo.a is still there when the archive action runs
# for the new object list. (When `repro build` regenerates the build system
# itself, it deletes the outputs it has a record of once the generated graph
# changes, so there the old archive is gone before the archive action runs.)
# It reads the archive's member list with CMAKE_AR (`<ar> t`) and compares it
# with the list a clean build of the same sources writes. Building `all`
# must then fail to link the executable, naming `bfun`, as the clean
# build's does. Last, it deletes the archive and builds the library from
# the warm action cache, which must serve the archive action and restore
# the clean list. Every check runs, and the test fails listing each one that
# did not hold.
#
# Each build runs `repro build` with `--tool-provisioning=path` and the
# `repro-cmake-trycompile-provider` installed beside `repro`, so it reads
# `trycompile.rbsz` (the route a configured project takes; its
# `providerRoute`, `tier2a-trycompile-direct`, is checked) and keys every
# action as that route does. `reprobuild.nim` describes the same actions.
# Each build directory has its own action cache, so the incremental build
# cannot be served the clean build's archive. The cache lives outside the
# build directory, so the fresh configure keeps it, as it keeps a user's.
#
# No mocks: the forked CMake, the built `repro` and its direct provider, and
# the host C compiler with the archiver CMake finds for it.
cmake_minimum_required(VERSION 3.29)
foreach(required IN ITEMS TEST_CMAKE TEST_REPROBUILD_REPRO
                          TEST_REPROBUILD_SOURCE_ROOT TEST_C_COMPILER
                          TEST_BINARY_ROOT)
  if(NOT DEFINED ${required} OR "${${required}}" STREQUAL "")
    message(FATAL_ERROR "${required} is required")
  endif()
endforeach()
file(REMOVE_RECURSE "${TEST_BINARY_ROOT}")
set(source "${TEST_BINARY_ROOT}/src")
set(incremental "${TEST_BINARY_ROOT}/incremental")
set(clean "${TEST_BINARY_ROOT}/clean")
file(MAKE_DIRECTORY "${source}")

set(project_head [[
cmake_minimum_required(VERSION 3.20)
project(ArchiveDropsRemovedSource C)
]])
set(project_tail [[
add_executable(app main.c)
target_link_libraries(app PRIVATE foo)
]])
file(WRITE "${source}/CMakeLists.txt"
  "${project_head}add_library(foo STATIC a.c b.c)\n${project_tail}")
file(WRITE "${source}/a.c" "int afun(void) { return 1; }\n")
file(WRITE "${source}/b.c" "int bfun(void) { return 2; }\n")
file(WRITE "${source}/main.c"
  "int afun(void);\nint bfun(void);\n"
  "int main(void) { return afun() + bfun() == 3 ? 0 : 1; }\n")

# Configures `binary` from `source`; extra arguments (`--fresh`) go to CMake.
function(configure binary)
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env
      "REPROBUILD_REPRO=${TEST_REPROBUILD_REPRO}"
      "${TEST_CMAKE}" ${ARGN} -S "${source}" -B "${binary}" -G Reprobuild
      "-DCMAKE_C_COMPILER=${TEST_C_COMPILER}"
      "-DCMAKE_MAKE_PROGRAM=${TEST_REPROBUILD_REPRO}"
      -DCMAKE_BUILD_TYPE=Release
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "configuring ${binary} failed:\n${out}\n${err}")
  endif()
endfunction()

# Builds `target` in `binary` with that directory's own action cache.
# Sets `<prefix>_result` and `<prefix>_output`, and stops the test when the
# build report names another route than the envelope's.
function(build binary target prefix)
  string(MAKE_C_IDENTIFIER "${prefix}" slug)
  set(report_path "${TEST_BINARY_ROOT}/${slug}-report.json")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" -E env
      "REPROBUILD_WORK_ROOT=${binary}/CMakeFiles/reprobuild/work-root"
      "REPROBUILD_SOURCE_ROOT=${TEST_REPROBUILD_SOURCE_ROOT}"
      "${TEST_REPROBUILD_REPRO}" build "${binary}#${target}"
      --tool-provisioning=path
      "--work-root=${binary}/CMakeFiles/reprobuild"
      --restore-cached-outputs
      "--action-cache-root=${binary}-action-cache"
      --log=actions
      --progress=none
      "--write-report=${report_path}"
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT EXISTS "${report_path}")
    message(FATAL_ERROR
      "the ${prefix} build (${target} in ${binary}) wrote no build report "
      "(exit ${result}):\n${out}\n${err}")
  endif()
  file(READ "${report_path}" report)
  string(JSON route GET "${report}" providerRoute)
  if(NOT route STREQUAL "tier2a-trycompile-direct")
    message(FATAL_ERROR
      "the ${prefix} build did not read trycompile.rbsz: providerRoute is "
      "'${route}', not 'tier2a-trycompile-direct'")
  endif()
  set(${prefix}_result "${result}" PARENT_SCOPE)
  set(${prefix}_output "${out}\n${err}" PARENT_SCOPE)
endfunction()

function(require_success prefix)
  if(NOT ${prefix}_result EQUAL 0)
    message(FATAL_ERROR
      "the ${prefix} build failed (exit ${${prefix}_result}):\n"
      "${${prefix}_output}")
  endif()
endfunction()

# The sorted member list of `archive`, read with the archiver CMake found
# for the project in `binary`.
function(archive_members binary archive out_var)
  file(STRINGS "${binary}/CMakeCache.txt" ar_entry REGEX "^CMAKE_AR:")
  string(REGEX REPLACE "^CMAKE_AR:[^=]*=" "" ar "${ar_entry}")
  if(ar STREQUAL "" OR NOT EXISTS "${ar}")
    message(FATAL_ERROR "no archiver in ${binary}/CMakeCache.txt: '${ar_entry}'")
  endif()
  if(NOT EXISTS "${archive}")
    message(FATAL_ERROR "${archive} does not exist")
  endif()
  execute_process(COMMAND "${ar}" t "${archive}"
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
  if(NOT result EQUAL 0)
    message(FATAL_ERROR "'${ar} t ${archive}' failed:\n${out}\n${err}")
  endif()
  string(REGEX REPLACE "\n+$" "" out "${out}")
  string(REPLACE "\n" ";" members "${out}")
  # A BSD `ar t` lists the symbol table as a member; it is not an object.
  list(FILTER members EXCLUDE REGEX "^__\\.SYMDEF")
  list(SORT members)
  set(${out_var} "${members}" PARENT_SCOPE)
endfunction()

# 1. Both sources in the library; `app` links against `bfun`.
configure("${incremental}")
build("${incremental}" all first)
require_success(first)
archive_members("${incremental}" "${incremental}/libfoo.a" first_members)
list(LENGTH first_members first_count)
if(NOT first_count EQUAL 2 OR NOT first_members MATCHES "(^|;)b\\.c\\.o")
  list(JOIN first_members ", " first_text)
  message(FATAL_ERROR
    "the first build's libfoo.a should hold the members of a.c and b.c; "
    "it holds [${first_text}]")
endif()

# 2. b.c leaves the library and the source tree.
file(WRITE "${source}/CMakeLists.txt"
  "${project_head}add_library(foo STATIC a.c)\n${project_tail}")
file(REMOVE "${source}/b.c")

# The clean build of the same sources: its archive and its link of `app`.
configure("${clean}")
build("${clean}" foo clean_foo)
require_success(clean_foo)
archive_members("${clean}" "${clean}/libfoo.a" clean_members)
if(clean_members MATCHES "(^|;)b\\.c\\.o")
  message(FATAL_ERROR "a clean build's libfoo.a holds b.c's member: ${clean_members}")
endif()
build("${clean}" all clean_all)
if(clean_all_result EQUAL 0 OR NOT clean_all_output MATCHES "bfun")
  message(FATAL_ERROR
    "a clean build of `all` should fail to link app, naming bfun "
    "(exit ${clean_all_result}):\n${clean_all_output}")
endif()

# 3. The same sources in the first build directory, configured afresh: the
# libfoo.a its first build wrote is still there.
set(failures "")
set(failure_count 0)
# Records a check that did not hold; the test fails at the end, listing all.
function(fail)
  string(CONCAT failure ${ARGN})
  set(failures "${failures}\n- ${failure}" PARENT_SCOPE)
  math(EXPR count "${failure_count} + 1")
  set(failure_count "${count}" PARENT_SCOPE)
endfunction()
list(JOIN clean_members ", " clean_text)
configure("${incremental}" --fresh)
if(NOT EXISTS "${incremental}/libfoo.a")
  message(FATAL_ERROR
    "the fresh configure removed ${incremental}/libfoo.a, so the archive "
    "action has no earlier archive to run over")
endif()
build("${incremental}" foo incremental_foo)
if(incremental_foo_output MATCHES "action: [^ ]*b\\.c\\.o status=")
  message(FATAL_ERROR
    "the incremental build still compiles the removed b.c, so it did not "
    "build the graph of the new configuration:\n${incremental_foo_output}")
endif()
require_success(incremental_foo)
archive_members("${incremental}" "${incremental}/libfoo.a" incremental_members)
if(NOT incremental_members STREQUAL clean_members)
  list(JOIN incremental_members ", " incremental_text)
  fail("the incremental build's libfoo.a holds [${incremental_text}], "
    "where a clean build's holds [${clean_text}]: a member of the removed "
    "source survived")
endif()
build("${incremental}" all incremental_all)
if(incremental_all_result EQUAL 0)
  fail("the incremental build of `all` linked app, which calls bfun from "
    "the removed b.c, where a clean build fails to link it")
elseif(NOT incremental_all_output MATCHES "bfun")
  fail("the incremental build of `all` failed without naming bfun:\n"
    "${incremental_all_output}")
endif()

# 4. The archive the action cache recorded for the new object list.
file(REMOVE "${incremental}/libfoo.a")
build("${incremental}" foo restored_foo)
require_success(restored_foo)
if(NOT restored_foo_output MATCHES "action: link-foo status=asCacheHit")
  fail("the archive action was not served from the action cache after its "
    "output was deleted, so the cached archive could not be checked:\n"
    "${restored_foo_output}")
else()
  archive_members("${incremental}" "${incremental}/libfoo.a" restored_members)
  if(NOT restored_members STREQUAL clean_members)
    list(JOIN restored_members ", " restored_text)
    fail("the libfoo.a restored from the action cache holds "
      "[${restored_text}], where a clean build's holds [${clean_text}]: the "
      "cache recorded an archive holding a member of the removed source")
  endif()
endif()

if(failure_count GREATER 0)
  message(FATAL_ERROR "${failure_count} check(s) failed:${failures}")
endif()
message(STATUS "libfoo.a holds [${clean_text}] incrementally, clean and "
  "from the cache; app fails to link on bfun, as in a clean build")
