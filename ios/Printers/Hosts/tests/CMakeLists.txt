# Against the mock servers in ios/Printers/mock/hosts, on this computer only. They need python3, and openssl for a certificate.
add_executable(printer-tests support.hpp support.cpp test_contract.cpp test_digest.cpp test_hosts.cpp test_klipper.cpp test_network.cpp test_setup.cpp)
# Looks behind the contract, too: at the digest, the filter for the log and the description of Klipper's state.
target_include_directories(printer-tests BEFORE PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../src" "${REPO_DIR}/ios/compat/hosts")
target_link_libraries(printer-tests PRIVATE printer_hosts Catch2::Catch2WithMain libslic3r boost_libs)
target_compile_definitions(printer-tests PRIVATE MOCK="${REPO_DIR}/ios/Printers/mock/hosts/mock.py")
catch_discover_tests(printer-tests DISCOVERY_MODE PRE_TEST)

# The same library for the Swift tests, which SwiftPM builds.
file(CONFIGURE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/nothing.cpp" CONTENT "")
add_library(printer_hosts_tests SHARED "${CMAKE_CURRENT_BINARY_DIR}/nothing.cpp")
target_link_libraries(printer_hosts_tests PRIVATE "$<LINK_LIBRARY:WHOLE_ARCHIVE,printer_hosts>")
