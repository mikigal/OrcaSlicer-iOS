# Shared by the platform toolchain files. Expects SLICER_PLATFORM to be set.
get_filename_component(SLICER_PREFIX "${CMAKE_CURRENT_LIST_DIR}/../build/${SLICER_PLATFORM}/prefix" ABSOLUTE)

set(CMAKE_OSX_ARCHITECTURES arm64)
set(CMAKE_OSX_SYSROOT ${SLICER_PLATFORM})

# Use our own builds only. A library found in Homebrew is a macOS library of another version.
set(CMAKE_IGNORE_PREFIX_PATH /opt/homebrew /usr/local /opt/local)
set(CMAKE_FIND_FRAMEWORK LAST)
set(CMAKE_FIND_APPBUNDLE LAST)
