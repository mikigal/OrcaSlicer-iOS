import Foundation
import Testing
@testable import SlicerEngine

/// That the print hosts are in a build with the core. What they do is tested in ios/Printers/Hosts.
struct PrintHostTests {
    @Test func aBuildWithTheCoreReachesPrintHosts() async throws {
        let hosts = try #require(Engines.printHosts())
        func failure(_ link: PrinterLink, _ address: String) async -> PrinterError.Kind? {
            let printer = Printer(name: "Test", link: link, address: address, serialNumber: "1", user: "a")
            do throws(PrinterError) { _ = try await hosts.connection(to: printer, secret: PrinterSecret("key")).identify() } catch { return error.kind }
            return nil
        }
        // Nobody listens at port 1.
        #expect(await failure(.octoprint, "127.0.0.1:1") == .unreachable)
        #expect(await failure(.moonraker, "127.0.0.1:1") == .unreachable)
        #expect(await failure(.prusalink, "not an address") == .rejected)
    }
}
