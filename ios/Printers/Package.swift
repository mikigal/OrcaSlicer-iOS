// swift-tools-version: 6.2
import PackageDescription

// For tests on the Mac without the simulator: ios/scripts/core/test-printers.sh. The app compiles the same folders
// through its Xcode project and does not use this package.
let package = Package(
    name: "Printers",
    platforms: [.macOS(.v26), .iOS(.v26)],
    targets: [
        // Called like the app's framework, so that the sources import the same module in both places. Here it has only the
        // protocols for printers: the file in Interface is a link to the one of the app lane.
        .target(name: "SlicerEngine", path: "Interface"),
        .target(name: "BambuPrinters", dependencies: ["SlicerEngine"], path: "Bambu", exclude: ["README.md"]),
        // In the app it is one module with BambuPrinters, so the two must not have the same names for different things.
        .target(name: "PrinterFinder", dependencies: ["SlicerEngine"], path: "Search"),
        .testTarget(name: "BambuPrintersTests", dependencies: ["BambuPrinters", "SlicerEngine"], path: "Tests/Bambu"),
        .testTarget(name: "PrinterFinderTests", dependencies: ["PrinterFinder", "SlicerEngine"], path: "Tests/Search"),
    ]
)
