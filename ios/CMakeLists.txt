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

# The same flags as upstream's top-level project. They change behaviour, not only warnings.
add_compile_options(-fsigned-char)
add_compile_definitions(NDEBUG BOOST_NO_CXX98_FUNCTION_BASE _HAS_AUTO_PTR_ETC=0)
# Upstream's code is not ours to clean up.
add_compile_options(-w)

include_directories(BEFORE SYSTEM ${CMAKE_CURRENT_LIST_DIR}/compat/common)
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
    ${REPO_DIR}/src/slic3r/Utils/ColorSpaceConvert.cpp # used by FlushVolCalc.cpp
)

# --- Our core --------------------------------------------------------------------------------------------------------

add_subdirectory(Core)
