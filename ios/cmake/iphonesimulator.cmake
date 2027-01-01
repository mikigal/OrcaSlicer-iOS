set(SLICER_PLATFORM iphonesimulator)
include(${CMAKE_CURRENT_LIST_DIR}/common.cmake)

set(CMAKE_SYSTEM_NAME iOS)
set(CMAKE_SYSTEM_PROCESSOR arm64)
set(CMAKE_OSX_DEPLOYMENT_TARGET 26.0)

# CMake limits every search to the SDK on iOS, so let it see our libraries too.
set(CMAKE_FIND_ROOT_PATH ${SLICER_PREFIX})
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE BOTH)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY BOTH)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE BOTH)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)

# Tools built by dependencies stay plain executables, so "install" works.
set(CMAKE_MACOSX_BUNDLE OFF)
