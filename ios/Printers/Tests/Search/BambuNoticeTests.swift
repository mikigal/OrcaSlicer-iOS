import Foundation
@testable import PrinterFinder
import SlicerEngine
import Testing

/// The announcements of Bambu Lab's printers, without a network.
struct BambuNoticeTests {
    /// As community notes show it. The address is one for examples (RFC 5737).
    static func notice(serial: String = "01P00A123456789", address: String = "192.0.2.7", model: String = "C12", name: String = "Workshop", more: String = "", end: String = "\r\n") -> String {
        ["NOTIFY * HTTP/1.1", "HOST: 239.255.255.250:1900", "Server: UPnP/1.0", "Location: \(address)", "NT: urn:bambulab-com:device:3dprinter:1", "USN: \(serial)",
         "Cache-Control: max-age=1800", "DevModel.bambu.com: \(model)", "DevName.bambu.com: \(name)", "DevSignal.bambu.com: -44", "DevConnect.bambu.com: lan",
         "DevBind.bambu.com: free", "Devseclink.bambu.com: secure", "DevVersion.bambu.com: 01.07.00.00"].joined(separator: end) + end + more + end
    }

    /// Made by printer_errors.py, which test-printers.sh runs first.
    static let models = BambuModelNames(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../build/Generated/Printers/bambu-models.json").standardized)

    private func read(_ text: String) -> BambuNotice? { BambuNotice(Data(text.utf8), Self.models) }
    private func printer(_ text: String) -> FoundPrinter? {
        guard case .here(let printer) = read(text) else { return nil }
        return printer
    }

    @Test func anAnnouncement() {
        let expected = FoundPrinter(id: "01P00A123456789", name: "Workshop", link: .bambuLAN, address: "192.0.2.7", serialNumber: "01P00A123456789", model: "Bambu Lab P1S")
        #expect(printer(Self.notice()) == expected)
        #expect(printer(Self.notice(end: "\n")) == expected)
        #expect(printer(Self.notice().replacing("USN:", with: "usn :").replacing("Location: ", with: "LOCATION:")) == nil)
        #expect(printer(Self.notice().replacing("USN:", with: "usn:").replacing("Location: ", with: "LOCATION:")) == expected)
        // The first one counts.
        #expect(printer(Self.notice(more: "USN: 09400A000000000\r\nLocation: 192.0.2.99\r\n")) == expected)
        #expect(printer(Self.notice(serial: "01p00a123456789")) == expected)
    }

    @Test func modelsAndNames() {
        for (code, model) in ["3DPrinter-X1-Carbon": "Bambu Lab X1 Carbon", "BL-P001": "Bambu Lab X1 Carbon", "N1": "Bambu Lab A1 mini", "N2S": "Bambu Lab A1", "O1D": "Bambu Lab H2D", "N7": "Bambu Lab P2S"] {
            #expect(printer(Self.notice(model: code))?.model == model)
        }
        #expect(printer(Self.notice(model: "Z9"))?.model == nil)
        #expect(printer(Self.notice(model: "Z9"))?.name == "Workshop")
        // Without a name, the model or the number has to do.
        #expect(printer(Self.notice(name: ""))?.name == "Bambu Lab P1S")
        #expect(printer(Self.notice(model: "", name: " "))?.name == "01P00A123456789")
        #expect(printer(Self.notice(name: "Büro: links"))?.name == "Büro: links")
        #expect(printer(Self.notice(name: "a\u{202E}b\u{7}c" + String(repeating: "x", count: 100)))?.name == "ab c" + String(repeating: "x", count: 56))
        #expect(BambuNotice(Data(Self.notice().utf8), BambuModelNames()) == .here(FoundPrinter(id: "01P00A123456789", name: "Workshop", link: .bambuLAN, address: "192.0.2.7", serialNumber: "01P00A123456789")))
    }

    @Test func otherMessagesAreLeftOut() {
        #expect(read("") == nil)
        #expect(read("\r\n\r\n") == nil)
        #expect(read("NOTIFY * HTTP/1.1\r\n\r\n") == nil)
        #expect(read(Self.notice().replacing("NOTIFY", with: "M-SEARCH")) == nil)
        #expect(read(Self.notice().replacing("urn:bambulab-com:device:3dprinter:1", with: "upnp:rootdevice")) == nil)
        #expect(read(Self.notice().replacing("NT:", with: "ST:")) == nil)
        #expect(BambuNotice(Data((0..<2000).map { _ in .random(in: 0...255) }), Self.models) == nil)
        let long = Self.notice(more: "X: " + String(repeating: "x", count: 4096 - Self.notice().utf8.count - 5) + "\r\n")
        #expect(long.utf8.count == 4096)
        #expect(read(long) != nil)
        #expect(read(long + "x") == nil)
    }

    @Test(arguments: ["", "0", "1", "127.1", "192.0.2", "192.0.2.256", "192.0.2.7:8883", "http://192.0.2.7/", "printer.local", "0.0.0.0", "255.255.255.255", "239.255.255.250", "0xC0.0.2.7",
                      "192.0.2.7%en0", "192.0.2.07", "192.0.+2.7", "192.0..7", "::1", "fe80::1"])
    func strangeAddresses(address: String) { #expect(read(Self.notice(address: address)) == nil) }

    @Test(arguments: ["", "1234567", String(repeating: "A", count: 33), "01P00A12345/../x", "01P00A 123456789", "01P00Ä123456789", "#01P00A12345678", "uuid:01P00A123456789"])
    func strangeSerialNumbers(serial: String) { #expect(read(Self.notice(serial: serial)) == nil) }

    @Test func whoIsSilentIsForgotten() {
        let start = ContinuousClock.now
        var notices = BambuNotices(limit: 10)
        func hear(_ serial: String, _ address: String = "192.0.2.7", at seconds: Int) throws { notices.hear(try #require(read(Self.notice(serial: serial, address: address))), at: start + .seconds(seconds)) }
        func addresses() -> [String: String] { Dictionary(uniqueKeysWithValues: notices.announcements.map { ($0.printer.id, $0.printer.address) }) }
        #expect(throws: Never.self) {
            try hear("AAAAAAAA", at: 0)
            try hear("BBBBBBBB", at: 0)
            // The router has given it another address.
            try hear("AAAAAAAA", "192.0.2.8", at: 10)
        }
        notices.forget(before: start)
        #expect(addresses() == ["AAAAAAAA": "192.0.2.8", "BBBBBBBB": "192.0.2.7"])
        notices.forget(before: start + .seconds(1))
        #expect(addresses() == ["AAAAAAAA": "192.0.2.8"])
        notices.forget(before: start + .seconds(11))
        #expect(addresses().isEmpty)
    }

    @Test func goodbye() throws {
        var notices = BambuNotices(limit: 10)
        notices.hear(try #require(read(Self.notice())), at: .now)
        #expect(notices.announcements.count == 1)
        let goodbye = try #require(read(Self.notice(more: "NTS: ssdp:byebye\r\n")))
        #expect(goodbye == .gone("01P00A123456789"))
        notices.hear(goodbye, at: .now)
        #expect(notices.announcements.isEmpty)
        // A goodbye has no address in other programs.
        #expect(read(Self.notice(address: "", more: "NTS: ssdp:byebye\r\n")) == goodbye)
        #expect(read(Self.notice(more: "NTS: ssdp:alive\r\n")) == read(Self.notice()))
    }

    @Test func tooManyPrinters() throws {
        var notices = BambuNotices(limit: 200)
        for number in 0..<300 { notices.hear(try #require(read(Self.notice(serial: "SERIAL\(1000 + number)"))), at: .now) }
        #expect(notices.announcements.count == 200)
        // Those that are known still change.
        notices.hear(try #require(read(Self.notice(serial: "SERIAL1000", name: "New"))), at: .now)
        #expect(notices.announcements.contains { $0.printer.name == "New" })
        #expect(notices.announcements.count == 200)
    }
}
