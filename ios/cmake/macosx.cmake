# Host build: runs the core's tests on the Mac.
set(SLICER_PLATFORM macosx)
include(${CMAKE_CURRENT_LIST_DIR}/common.cmake)

set(CMAKE_OSX_DEPLOYMENT_TARGET 14.0)
