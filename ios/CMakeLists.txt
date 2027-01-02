# Builds the slicing engine and our core for one platform: macosx, iphonesimulator or iphoneos.
#
# Upstream's top-level CMakeLists.txt cannot be used here, because it requires the desktop interface's libraries.
# This file provides what libslic3r expects from its parent project and adds upstream's folders unchanged.
# Run ios/scripts/core/build-deps.sh first, then ios/scripts/core/build.sh.
cmake_minimum_required(VERSION 3.24)
set(CMAKE_POLICY_VERSION_MINIMUM 3.13) # upstream's vendored libraries ask for versions CMake no longer supports
project(slicer-ios C CXX OBJC OBJCXX)

if (NOT SLICER_PLATFORM)
    message(FATAL_ERROR "Configure with -DCMAKE_TOOLCHAIN_FILE=ios/cmake/<platform>.cmake")
endif ()
if (NOT CMAKE_BUILD_TYPE)
    # Debug is not supported: without NDEBUG the engine rejects upstream's own presets.
    set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif ()

get_filename_component(REPO_DIR "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
set(CMAKE_PREFIX_PATH "${SLICER_PREFIX}") # libslic3r appends to this, so it must be a single folder
list(APPEND CMAKE_MODULE_PATH "${REPO_DIR}/cmake/modules")

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

include(${REPO_DIR}/version.inc)
set(SLIC3R_BUILD_ID "ios")
set(SLIC3R_STATIC ON)
set(SLIC3R_CAD OFF)
set(SLIC3R_PCH ON CACHE BOOL "Use a precompiled header for the engine")
option(SLICER_UPSTREAM_TESTS "Add upstream's own test suites to the macOS build, see ios/scripts/core/test-upstream.sh" OFF)

# The same flags as upstream's top-level project. They change behaviour, not only warnings.
add_compile_options(-fsigned-char)
add_compile_definitions(NDEBUG BOOST_NO_CXX98_FUNCTION_BASE _HAS_AUTO_PTR_ETC=0)
# Upstream's code is not ours to clean up.
add_compile_options(-w)

include_directories(BEFORE SYSTEM ${CMAKE_CURRENT_LIST_DIR}/compat/common)
include_directories(BEFORE SYSTEM ${CMAKE_CURRENT_LIST_DIR}/compat/allocator)
if (NOT SLICER_PLATFORM STREQUAL "macosx")
    include_directories(BEFORE SYSTEM ${CMAKE_CURRENT_LIST_DIR}/compat/ios)
endif ()
include_directories(${REPO_DIR}/src)
include_directories(SYSTEM ${REPO_DIR}/deps_src)

# Functions upstream defines elsewhere. Both only matter for its own desktop builds.
function(slic3r_remap_configs)
endfunction()
function(encoding_check)
endfunction()

# --- Libraries -------------------------------------------------------------------------------------------------------

set(CMAKE_POLICY_DEFAULT_CMP0167 NEW)
set(CMAKE_FIND_PACKAGE_TARGETS_GLOBAL ON)
set(Boost_USE_STATIC_LIBS ON)
find_package(Boost 1.83.0 REQUIRED CONFIG COMPONENTS
    system filesystem thread log log_setup locale regex chrono atomic date_time iostreams program_options nowide)
add_library(boost_headeronly INTERFACE)
target_compile_definitions(boost_headeronly INTERFACE BOOST_ASIO_DISABLE_KQUEUE)
target_link_libraries(boost_headeronly INTERFACE Boost::headers)
add_library(boost_libs INTERFACE)
target_link_libraries(boost_libs INTERFACE boost_headeronly ${Boost_LIBRARIES})

set(TBB_STATIC 1)
find_package(Eigen3 5.0.1 REQUIRED)
find_package(TBB REQUIRED)
find_package(EXPAT 2.10.0 REQUIRED)
find_package(PNG REQUIRED)
find_package(ZLIB REQUIRED)
find_package(cereal REQUIRED)
find_package(NLopt 1.4 REQUIRED)
find_package(libnoise REQUIRED)
if (NOT TARGET cereal::cereal)
    add_library(cereal::cereal ALIAS cereal)
endif ()
add_library(OpenSSL::Crypto INTERFACE IMPORTED GLOBAL) # replaced by compat/common/openssl

# --- Engine ----------------------------------------------------------------------------------------------------------

foreach (_lib IN ITEMS admesh clipper2 glu-libtess libigl libnest2d mcut miniz qhull qoi semver)
    add_subdirectory(${REPO_DIR}/deps_src/${_lib} ${CMAKE_BINARY_DIR}/deps_src/${_lib})
endforeach ()
add_subdirectory(${REPO_DIR}/src/libslic3r ${CMAKE_BINARY_DIR}/libslic3r)

target_sources(libslic3r PRIVATE
    ${CMAKE_CURRENT_LIST_DIR}/compat/OpenVDBUtils.cpp
    ${CMAKE_CURRENT_LIST_DIR}/compat/nanosvg.cpp
    ${CMAKE_CURRENT_LIST_DIR}/compat/release_layers.cpp
    ${CMAKE_CURRENT_LIST_DIR}/compat/reserve_moves.cpp
    ${REPO_DIR}/src/slic3r/Utils/ColorSpaceConvert.cpp # used by FlushVolCalc.cpp
)

# Compiles a copy of one of the engine's sources in which "right" stands for "wrong", for each such pair. Stops when
# upstream has changed one of them.
function(correct_engine_source source)
    set(_original ${REPO_DIR}/src/libslic3r/${source})
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${_original})
    file(READ ${_original} _corrected)
    get_target_property(_sources libslic3r SOURCES)
    math(EXPR _last "${ARGC} - 2")
    foreach (_wrong RANGE 1 ${_last} 2)
        math(EXPR _right "${_wrong} + 1")
        set(_text "${_corrected}")
        string(REPLACE "${ARGV${_wrong}}" "${ARGV${_right}}" _corrected "${_text}")
        if (_corrected STREQUAL _text OR NOT source IN_LIST _sources)
            message(FATAL_ERROR "${source} has changed. Look whether it still needs the correction in ios/CMakeLists.txt.")
        endif ()
    endforeach ()
    get_filename_component(_name ${source} NAME)
    get_filename_component(_folder ${_original} DIRECTORY)
    set(_copy ${CMAKE_BINARY_DIR}/fixed/${_name})
    file(WRITE ${_copy}.new "${_corrected}")
    configure_file(${_copy}.new ${_copy} COPYONLY) # only when it is different, or it would be built again each time
    list(REMOVE_ITEM _sources ${source})
    set_property(TARGET libslic3r PROPERTY SOURCES ${_sources} ${_copy})
    set_source_files_properties(${_copy} TARGET_DIRECTORY libslic3r PROPERTIES INCLUDE_DIRECTORIES ${_folder})
endfunction()

# Upstream never sets the pointer to the layer that this class knows the walls of. When the address of an earlier layer
# is left in that memory, the first layer with the same address counts as known, without any walls, and gets retractions
# it does not need: the same slice gives different G-code now and then. No walls means that the layer is not known yet.
correct_engine_source(GCode/RetractWhenCrossingPerimeters.cpp
    "if (m_layer != &layer) {" "if (m_layer != &layer || m_internal_islands.empty()) {")

# Keeps a pointer into this list, which moves when it grows. Upstream's guess of its length leaves out the brim that belt
# printers print ahead of an object, so with a long one the engine reads freed memory, and can crash. test-upstream.sh
# finds it: "Belt brim layers give layer change G-code every layer change placeholder".
# The second one is for compat/release_layers.cpp. There the engine goes through the layers of all objects at once, before
# each layer. The one before is left alone too, in case something still looks at it.
correct_engine_source(GCode.cpp
    "layers_to_print.reserve(object.layers().size() + object.support_layers().size())"
    "layers_to_print.reserve(object.layers().size() + object.support_layers().size() + object.belt_brim_prologue().size())"
    "            const LayerTools& layer_tools = tool_ordering.tools_for_layer(layer.first);
"
    "            const LayerTools& layer_tools = tool_ordering.tools_for_layer(layer.first);
            void release_layers(const Print &print, const std::vector<LayerToPrint> &layers, SeamPlacer &seams);
            if (precomputed.index > 1)
                release_layers(print, layers_to_print[precomputed.index - 2].second, m_seam_placer);
")

# A prime tower needs its walls and a little room between them. The engine divides by this room without asking whether there
# is any. A tower with ribs gets its width from what it purges, and can be only three lines wide: on printers of FELIX for
# food, with lines of 3.75 mm, the slice never ended. The same happened with a small "prime_tower_width" and a thick
# nozzle. In WipeTower2.cpp the walls take three lines.
correct_engine_source(GCode/WipeTower2.cpp
    "    float width = m_wipe_tower_width - 3*m_perimeter_width;
"
    "    m_wipe_tower_width = std::max(m_wipe_tower_width, 4.f * m_perimeter_width);
    float width = m_wipe_tower_width - 3*m_perimeter_width;
")

# The tower for printers of Bambu Lab, where they take two lines, leaves out all changes of filament when there is no room,
# and the engine crashes when it looks for them.
correct_engine_source(GCode/WipeTower.cpp
    "    float depth = 0.f;
    float width = m_wipe_tower_width - 2 * m_perimeter_width;
"
    "    float depth = 0.f;
    m_wipe_tower_width = std::max(m_wipe_tower_width, 3.f * m_perimeter_width);
    float width = m_wipe_tower_width - 2 * m_perimeter_width;
")

# See compat/reserve_moves.cpp. This is the last thing the engine prepares before it writes the first G-code.
correct_engine_source(GCode/GCodeProcessor.cpp
    "void GCodeProcessor::configure_exclusion_volume_path_check(const PrintConfig &config)
{
"
    "void reserve_moves(std::vector<GCodeProcessorResult::MoveVertex> &moves, const Print *print);

void GCodeProcessor::configure_exclusion_volume_path_check(const PrintConfig &config)
{
    reserve_moves(m_result.moves, m_print);
")

# --- Our core --------------------------------------------------------------------------------------------------------

add_subdirectory(Core)
add_subdirectory(Printers/Hosts)
