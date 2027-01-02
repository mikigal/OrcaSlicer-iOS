// swift-tools-version: 6.0
// Only for tests on the Mac; ios/scripts/core/test-hosts.sh runs them. The app compiles the folder Swift into its own engine module.
import Foundation
import PackageDescription

/// With libprinter_hosts_tests.dylib, which the script builds first.
let libraries = ProcessInfo.processInfo.environment["PRINTER_HOSTS_LIBRARIES"] ?? "."

let package = Package(
    name: "PrinterHosts",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CPrinterHosts", path: "CPrinterHosts"),
        .target(name: "SlicerEngine", dependencies: ["CPrinterHosts"], path: ".",
                exclude: ["CMakeLists.txt", "CPrinterHosts", "SwiftTests/HostConnectionTests.swift", "include", "src", "tests"],
                sources: ["Swift", "SwiftTests/Model"], // the model is a link to the app's Printer.swift
                linkerSettings: [.unsafeFlags(["-L", libraries, "-lprinter_hosts_tests", "-Xlinker", "-rpath", "-Xlinker", libraries])]),
        .testTarget(name: "HostConnectionTests", dependencies: ["SlicerEngine"], path: "SwiftTests", exclude: ["Model"]),
    ]
)
