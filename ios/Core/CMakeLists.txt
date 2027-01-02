add_library(slicer_core STATIC
    include/slicer_core.h
    src/calibration.cpp src/calibration.hpp src/calibration_prints.cpp
    src/common.cpp src/common.hpp
    src/cut.cpp
    src/drawing.cpp src/drawing.hpp
    src/emboss.cpp src/emboss.hpp
    src/engine.cpp src/engine.hpp
    src/export_3mf.cpp src/export_3mf.hpp
    src/file_objects.cpp src/file_objects.hpp
    src/file_settings.cpp
    src/font_file.cpp src/font_file.hpp
    src/job.cpp
    src/layer_actions.cpp src/layer_actions.hpp
    src/layer_ranges.cpp src/layer_ranges.hpp
    src/measure.cpp
    src/object_settings.cpp src/object_settings.hpp
    src/outline_effort.cpp
    src/painting.cpp src/painting.hpp
    src/parts.cpp src/parts.hpp
    src/picture.cpp src/picture.hpp
    src/plate_settings.cpp src/plate_settings.hpp
    src/plate_tools.cpp
    src/plates.cpp
    src/preset_files.cpp
    src/prime_tower.cpp src/prime_tower.hpp
    src/project.cpp src/project.hpp
    src/result.cpp src/result.hpp
    src/setting_rules.cpp src/setting_rules.hpp
    src/settings.cpp src/settings.hpp
    src/simplify.cpp
    src/sliced_3mf.cpp src/sliced_3mf.hpp
    src/split.cpp
    src/text.cpp src/text.hpp
    src/user_presets.cpp src/user_presets.hpp
)
include(upstream_rules.cmake)
target_include_directories(slicer_core PUBLIC include PRIVATE src)
target_compile_options(slicer_core PRIVATE -Wall -Wextra -Wno-unused-parameter)
# libslic3r keeps these private, but its headers need them.
target_link_libraries(slicer_core PRIVATE libslic3r boost_libs cereal::cereal TBB::tbb)

add_executable(slicer-cli tools/slicer-cli.cpp)
target_link_libraries(slicer-cli PRIVATE slicer_core)

if (SLICER_PLATFORM STREQUAL "macosx")
    enable_testing()
    add_subdirectory(tests)
endif ()
