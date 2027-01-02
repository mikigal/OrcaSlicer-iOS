# The print hosts: upstream's classes from src/slic3r/Utils, unchanged, behind the contract in include/printer_hosts.h.
#
# - What they use from the desktop interface comes from ios/compat/desktop. Http.hpp is upstream's, src/Http.mm is ours.
# - The sources are compiled in the build folder. In their own folder they would find upstream's WebSocketClient.hpp and
#   TCPConsole.hpp before ours in ios/compat/hosts.
# - PrintHost.cpp needs all of the desktop interface for its queue, so only the functions for errors are taken from it.
# - Left out: PrusaConnect, SimplyPrint, 3DPrinterOS and Obico need a login in a browser. OctoPrint.cpp has the class for
#   PrusaConnect, but nothing here uses it.
set(utils_dir "${REPO_DIR}/src/slic3r/Utils")
set(upstream_dir "${CMAKE_CURRENT_BINARY_DIR}/upstream")

set(upstream_sources "")
foreach (name IN ITEMS AstroBox CrealityPrint Duet ElegooLink ESP3D FlashAir Flashforge MKS Moonraker OctoPrint Repetier UltiMaker)
    configure_file("${utils_dir}/${name}.cpp" "${upstream_dir}/${name}.cpp" COPYONLY)
    list(APPEND upstream_sources "${upstream_dir}/${name}.cpp")
endforeach ()
list(APPEND upstream_sources "${utils_dir}/TCPConsole.cpp")

set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${utils_dir}/PrintHost.cpp")
file(READ "${utils_dir}/PrintHost.cpp" print_host)
set(functions "")
foreach (head IN ITEMS
        "std::string moonraker_error_reason(const std::string &body)"
        "int PrintHost::get_err_code_from_body(const std::string &body)"
        "wxString PrintHost::format_error(const std::string &body, const std::string &error, unsigned status) const"
        "wxString PrintHost::timed_out_message()")
    string(FIND "${print_host}" "\n${head}\n{\n" start)
    if (start EQUAL -1)
        message(FATAL_ERROR "PrintHost.cpp has no function \"${head}\" any more. Update ios/Printers/Hosts/CMakeLists.txt.")
    endif ()
    string(SUBSTRING "${print_host}" ${start} -1 text)
    string(FIND "${text}" "\n}\n" end)
    math(EXPR end "${end} + 3")
    string(SUBSTRING "${text}" 0 ${end} text)
    string(APPEND functions "${text}")
endforeach ()
file(WRITE "${upstream_dir}/PrintHost.inc.new" "${functions}")
configure_file("${upstream_dir}/PrintHost.inc.new" "${upstream_dir}/PrintHost.inc" COPYONLY)

add_library(printer_hosts STATIC
    include/printer_hosts.h
    src/contract.cpp
    src/digest.cpp src/digest.hpp
    src/host.cpp src/host.hpp
    src/Http.mm
    src/klipper.cpp src/klipper.hpp
    src/operation.cpp src/operation.hpp
    src/print_host.cpp
    ${upstream_sources}
)
target_include_directories(printer_hosts PUBLIC include)
# Before upstream's folder, where the same names are the real interface.
target_include_directories(printer_hosts BEFORE PRIVATE
    src "${REPO_DIR}/ios/compat/hosts" "${REPO_DIR}/ios/compat/desktop" "${upstream_dir}" "${utils_dir}")
target_compile_definitions(printer_hosts PRIVATE SLIC3R_CURRENTLY_COMPILING_GUI_MODULE)
set_source_files_properties(src/contract.cpp src/digest.cpp src/host.cpp src/Http.mm src/klipper.cpp src/operation.cpp src/print_host.cpp
    PROPERTIES COMPILE_OPTIONS "-Wall;-Wextra;-Wno-unused-parameter")
set_property(SOURCE src/Http.mm APPEND PROPERTY COMPILE_OPTIONS "-fobjc-arc")
# slicer_core has the stand-ins for the desktop interface.
target_link_libraries(printer_hosts PUBLIC "-framework Foundation" "-framework Security" PRIVATE slicer_core libslic3r boost_libs cereal::cereal TBB::tbb)

if (SLICER_PLATFORM STREQUAL "macosx")
    add_subdirectory(tests)
endif ()
