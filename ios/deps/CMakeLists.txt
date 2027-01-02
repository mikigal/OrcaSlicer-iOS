# Builds the libraries the slicing engine needs, for one platform.
#
# Versions, hashes, patches and options come from upstream's recipes in /deps, which are included unchanged.
# Only the driver function and the two autotools libraries (GMP, MPFR) are ours: upstream's cannot target iOS.
# Use ios/scripts/core/build-deps.sh instead of calling this directly.
cmake_minimum_required(VERSION 3.24)
project(slicer-deps C CXX)

include(ExternalProject)

if (NOT SLICER_PLATFORM)
    message(FATAL_ERROR "Configure with -DCMAKE_TOOLCHAIN_FILE=ios/cmake/<platform>.cmake")
endif ()

get_filename_component(REPO_DIR "${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
set(DEP_DOWNLOAD_DIR "${REPO_DIR}/ios/build/downloads" CACHE PATH "Shared by all platforms")
set(SLICER_JOBS 4 CACHE STRING "Parallel jobs inside each library")
set_property(DIRECTORY PROPERTY EP_STEP_TARGETS download)

# Names upstream's recipes expect.
set(DESTDIR "${SLICER_PREFIX}/")
set(NPROC ${SLICER_JOBS})
set(SLIC3R_CAD OFF)
set(DEP_OSX_TARGET ${CMAKE_OSX_DEPLOYMENT_TARGET})
find_package(Git REQUIRED)
set(PATCH_CMD ${GIT_EXECUTABLE} apply --verbose --ignore-space-change --whitespace=fix)
# "git apply" ignores files outside the current folder of a repository, so recipes need the path from its root.
set(IN_GIT_REPO TRUE)
file(RELATIVE_PATH BINARY_DIR_REL "${REPO_DIR}" "${CMAKE_BINARY_DIR}")

# Same signature as the function in /deps/CMakeLists.txt.
function(orcaslicer_add_cmake_project name)
    cmake_parse_arguments(P "FORWARD_CONFIG" "INSTALL_DIR;BUILD_COMMAND;INSTALL_COMMAND;SOURCE_DIR" "CMAKE_ARGS" ${ARGN})
    ExternalProject_Add(dep_${name}
        EXCLUDE_FROM_ALL ON
        INSTALL_DIR  ${DESTDIR}
        DOWNLOAD_DIR ${DEP_DOWNLOAD_DIR}/${name}
        DOWNLOAD_EXTRACT_TIMESTAMP FALSE
        CMAKE_ARGS
            -DCMAKE_TOOLCHAIN_FILE:STRING=${CMAKE_TOOLCHAIN_FILE}
            -DCMAKE_POLICY_VERSION_MINIMUM=3.10
            -DCMAKE_INSTALL_PREFIX:STRING=${DESTDIR}
            -DCMAKE_PREFIX_PATH:STRING=${DESTDIR}
            -DCMAKE_MODULE_PATH:STRING=${REPO_DIR}/cmake/modules
            -DCMAKE_BUILD_TYPE:STRING=Release
            -DCMAKE_POSITION_INDEPENDENT_CODE=ON
            -DBUILD_SHARED_LIBS:BOOL=OFF
            ${P_CMAKE_ARGS}
        ${P_UNPARSED_ARGUMENTS}
        BUILD_COMMAND   ${CMAKE_COMMAND} --build . -- -j${NPROC}
        INSTALL_COMMAND ${CMAKE_COMMAND} --install .
    )
endfunction()

# Reads URL and hash from an upstream recipe, so a version bump there is picked up here.
function(upstream_pin recipe out_url out_hash)
    file(READ "${REPO_DIR}/deps/${recipe}/${recipe}.cmake" _text)
    string(REGEX MATCH "URL (https?://[^ \n]+)" _ "${_text}")
    set(_url "${CMAKE_MATCH_1}")
    string(REGEX MATCH "URL_HASH (SHA256=[0-9a-f]+)" _ "${_text}")
    set(_hash "${CMAKE_MATCH_1}")
    if (NOT _url OR NOT _hash)
        message(FATAL_ERROR "No URL or hash found in upstream's ${recipe} recipe")
    endif ()
    set(${out_url} "${_url}" PARENT_SCOPE)
    set(${out_hash} "${_hash}" PARENT_SCOPE)
endfunction()

execute_process(COMMAND xcrun --sdk ${SLICER_PLATFORM} --show-sdk-path
    OUTPUT_VARIABLE _sdk OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
if (SLICER_PLATFORM STREQUAL "macosx")
    set(_triple arm64-apple-macosx${CMAKE_OSX_DEPLOYMENT_TARGET})
    set(_host --build=aarch64-apple-darwin)
else ()
    set(_triple arm64-apple-ios${CMAKE_OSX_DEPLOYMENT_TARGET})
    if (SLICER_PLATFORM STREQUAL "iphonesimulator")
        string(APPEND _triple -simulator)
    endif ()
    # The Mac has the same CPU as the phone. Naming another build machine makes configure
    # treat this as a cross build and not run iOS programs.
    set(_host --build=x86_64-apple-darwin --host=aarch64-apple-darwin)
endif ()
set(_autotools_env "CC=cc -target ${_triple} -isysroot ${_sdk}" "CXX=c++ -target ${_triple} -isysroot ${_sdk}"
    "CFLAGS=-O2 -DNDEBUG -fPIC" "CXXFLAGS=-O2 -DNDEBUG -fPIC" "CC_FOR_BUILD=cc")

upstream_pin(GMP _url _hash)
ExternalProject_Add(dep_GMP
    EXCLUDE_FROM_ALL ON
    URL ${_url}
    URL_HASH ${_hash}
    DOWNLOAD_DIR ${DEP_DOWNLOAD_DIR}/GMP
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE # newer timestamps would make "make" regenerate configure
    BUILD_IN_SOURCE ON
    PATCH_COMMAND patch -p1 -N -i ${REPO_DIR}/deps/GMP/0001-GMP_GCC15.patch
    CONFIGURE_COMMAND env ${_autotools_env} ./configure ${_host}
        --prefix=${SLICER_PREFIX} --enable-static --disable-shared --enable-cxx
    BUILD_COMMAND make -j${NPROC}
    INSTALL_COMMAND make install
)

upstream_pin(MPFR _url _hash)
ExternalProject_Add(dep_MPFR
    EXCLUDE_FROM_ALL ON
    URL ${_url}
    URL_HASH ${_hash}
    DOWNLOAD_DIR ${DEP_DOWNLOAD_DIR}/MPFR
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE
    BUILD_IN_SOURCE ON
    CONFIGURE_COMMAND env ${_autotools_env} ./configure ${_host}
        --prefix=${SLICER_PREFIX} --enable-static --disable-shared --with-gmp=${SLICER_PREFIX}
    BUILD_COMMAND make -j${NPROC}
    INSTALL_COMMAND make install
    DEPENDS dep_GMP
)

# zlib is part of the SDKs. Not built: OpenVDB (SLA hollowing), SLVS (CAD tab),
# OpenSSL (the engine only needs MD5, see ios/compat), and everything for the desktop interface.
set(ZLIB_PKG "")
set(PNG_PKG dep_PNG)
set(JPEG_PKG dep_JPEG)
set(_recipes PNG JPEG EXPAT Boost Cereal Qhull TBB Eigen CGAL NLopt libnoise Draco Assimp OCCT OpenCV)
foreach (_recipe IN LISTS _recipes)
    include(${REPO_DIR}/deps/${_recipe}/${_recipe}.cmake)
endforeach ()
if (NOT TARGET dep_ZLIB)
    add_custom_target(dep_ZLIB) # Boost's recipe names it as a dependency
endif ()

# Keeps private system calls out of Boost. Boost is built and installed again when the file changes.
ExternalProject_Add_Step(dep_Boost user-config
    COMMAND ${CMAKE_COMMAND} -E copy ${CMAKE_CURRENT_LIST_DIR}/boost_user.hpp
        <SOURCE_DIR>/libs/config/include/boost/config/user.hpp
    DEPENDS ${CMAKE_CURRENT_LIST_DIR}/boost_user.hpp
    DEPENDEES patch
    DEPENDERS configure
)

set(_all ${_recipes} GMP MPFR)
list(TRANSFORM _all PREPEND dep_ OUTPUT_VARIABLE _targets)
add_custom_target(deps DEPENDS ${_targets})
list(TRANSFORM _targets APPEND -download OUTPUT_VARIABLE _downloads)
add_custom_target(downloads DEPENDS ${_downloads})
