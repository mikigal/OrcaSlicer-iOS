add_subdirectory(${REPO_DIR}/tests/catch2 ${CMAKE_BINARY_DIR}/catch2 EXCLUDE_FROM_ALL)
include(${REPO_DIR}/tests/catch2/extras/Catch.cmake)

add_executable(core-tests emboss.hpp extrusion.hpp font_builder.hpp image.hpp mesh.hpp parts.hpp support.cpp support.hpp user_presets.hpp test_calibration.cpp test_cut.cpp test_emboss_desktop.cpp test_engine.cpp test_engine_faults.cpp test_export_3mf.cpp test_file_objects.cpp test_file_settings.cpp test_font_file.cpp test_layer_actions.cpp test_layer_ranges.cpp test_measure.cpp test_memory.cpp test_modifiers.cpp test_object_settings.cpp test_painting.cpp test_pictures.cpp test_plate_tools.cpp test_plates.cpp test_preset_files.cpp test_project.cpp test_setting_rules.cpp test_settings.cpp test_simplify.cpp test_sliced_3mf.cpp test_slicing.cpp test_split.cpp test_svg.cpp test_text.cpp test_user_presets.cpp)
# The engine itself is for reading files back and for looking behind the contract.
target_link_libraries(core-tests PRIVATE slicer_core libslic3r cereal::cereal TBB::tbb Catch2::Catch2WithMain boost_libs "-framework CoreGraphics" "-framework ImageIO")
target_compile_definitions(core-tests PRIVATE
    RESOURCES_DIR="${REPO_DIR}/resources" MODELS_DIR="${REPO_DIR}/tests/data" FIXTURES_DIR="${REPO_DIR}/ios/Engine/Fixtures")
# Look behind the contract, for objects that no simple file has.
set_source_files_properties(test_calibration.cpp test_cut.cpp test_font_file.cpp test_modifiers.cpp test_split.cpp test_svg.cpp test_text.cpp PROPERTIES INCLUDE_DIRECTORIES "${REPO_DIR}/ios/Core/src")
# Looks behind the contract, at the rules and the stand-ins they are compiled with.
set_source_files_properties(test_setting_rules.cpp PROPERTIES
    INCLUDE_DIRECTORIES "${REPO_DIR}/ios/compat/desktop;${REPO_DIR}/ios/Core/src"
    COMPILE_DEFINITIONS "SLIC3R_CURRENTLY_COMPILING_GUI_MODULE;GUI_DIR=\"${REPO_DIR}/src/slic3r/GUI\"")
include(upstream_emboss.cmake)
catch_discover_tests(core-tests DISCOVERY_MODE PRE_TEST)

if (SLICER_UPSTREAM_TESTS)
    add_subdirectory(upstream)
endif ()
