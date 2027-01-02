# Upstream's own test suites with our engine and libraries, for ios/scripts/core/test-upstream.sh.
#
# Upstream's CMake files for them need the project of the desktop app. So every source file in the folder of a suite is
# compiled here, and new ones of an upgrade take part by themselves. What is left out is listed by name.
set(upstream_dir ${REPO_DIR}/tests)
set(suites libslic3r fff_print libnest2d filament_group)

# Folders that are not built here. CMake stops at one that is in neither list.
set(other_folders
    catch2           # the test framework, used from ios/Core/tests/CMakeLists.txt
    cli              # runs the desktop program, and only on Linux
    compare_analyzer # a tool
    data             # models and files for the suites
    sla_print        # resin printing, which is not part of the app
    slic3rutils      # the desktop's interface, its plugins and its network code
)

# Files of the suite libslic3r that are not built here. CMake stops when one of them is gone.
set(libslic3r_left_out
    # The CAD tab, which is off with SLIC3R_CAD.
    test_caddocument.cpp
    test_sketchconstraints.cpp
    test_sketchedit.cpp
    test_sketchimport.cpp
    test_sketchinference.cpp
    test_sketchprofile.cpp
    test_slvs_constraints.cpp
    # Hollows a resin print, which needs OpenVDB. See ios/compat/OpenVDBUtils.cpp.
    test_hollowing.cpp
    # Upstream does not build it either.
    test_png_io.cpp
    # Not a test. Compiled at the end of this file.
    texture_import_cgal.cpp
)

file(GLOB _folders LIST_DIRECTORIES true RELATIVE ${upstream_dir} CONFIGURE_DEPENDS ${upstream_dir}/*)
list(REMOVE_ITEM _folders ${suites} ${other_folders})
foreach (_name IN LISTS _folders)
    if (IS_DIRECTORY ${upstream_dir}/${_name})
        message(FATAL_ERROR "tests/${_name} is new. Add it to ${CMAKE_CURRENT_LIST_FILE}, as a suite or with the reason to leave it out.")
    endif ()
endforeach ()

include(PrecompiledHeader)
find_package(Draco REQUIRED) # a test writes its own files with it

add_custom_target(upstream-tests)
foreach (_suite IN LISTS suites)
    file(GLOB_RECURSE _sources RELATIVE ${upstream_dir}/${_suite} CONFIGURE_DEPENDS ${upstream_dir}/${_suite}/*.cpp)
    foreach (_file IN LISTS ${_suite}_left_out)
        if (NOT _file IN_LIST _sources)
            message(FATAL_ERROR "tests/${_suite}/${_file} is gone. Remove it from ${CMAKE_CURRENT_LIST_FILE}.")
        endif ()
        list(REMOVE_ITEM _sources ${_file})
    endforeach ()
    list(TRANSFORM _sources PREPEND ${upstream_dir}/${_suite}/)

    set(_target upstream-${_suite})
    add_executable(${_target} EXCLUDE_FROM_ALL ${_sources})
    add_dependencies(upstream-tests ${_target})
    target_include_directories(${_target} PRIVATE ${upstream_dir})
    target_compile_definitions(${_target} PRIVATE CATCH_CONFIG_FAST_COMPILE
        "TEST_DATA_DIR=R\"(${upstream_dir}/data)\"" "PROFILES_DIR=R\"(${REPO_DIR}/resources/profiles)\""
        "FG_TEST_GOLDEN_DIR=R\"(${upstream_dir}/filament_group/golden)\"")
    target_link_libraries(${_target} PRIVATE libslic3r cereal::cereal TBB::tbb boost_libs Catch2::Catch2WithMain)
    if (SLIC3R_PCH AND _suite MATCHES "^(libslic3r|fff_print)$")
        add_precompiled_header(${_target} ${REPO_DIR}/src/libslic3r/pchheader.hpp FORCEINCLUDE)
    endif ()
    catch_discover_tests(${_target} DISCOVERY_MODE PRE_TEST TEST_PREFIX "${_suite}: " ADD_TAGS_AS_LABELS)
endforeach ()

target_sources(upstream-libslic3r PRIVATE ${upstream_dir}/libnest2d/printer_parts.cpp)
target_link_libraries(upstream-libslic3r PRIVATE draco::draco)

# Upstream adds this file to libslic3r_cgal, so that a test can see how CGAL is compiled there. Our library stays as the app
# gets it, and the file is compiled beside it in the same way.
add_library(upstream-cgal OBJECT EXCLUDE_FROM_ALL ${upstream_dir}/libslic3r/texture_import_cgal.cpp)
foreach (_property IN ITEMS COMPILE_DEFINITIONS COMPILE_OPTIONS INCLUDE_DIRECTORIES)
    set_property(TARGET upstream-cgal PROPERTY ${_property} $<TARGET_PROPERTY:libslic3r_cgal,${_property}>)
endforeach ()
target_link_libraries(upstream-libslic3r PRIVATE upstream-cgal)
