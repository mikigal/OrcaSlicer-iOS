import Foundation
@testable import PrinterFinder
import SlicerEngine
import Testing

/// Sends the announcements of Bambu Lab's printers, on this Mac only.
struct PretendedBambu {
    /// One that nobody uses.
    let port: UInt16
    private let descriptor = socket(AF_INET, SOCK_DGRAM, 0)

    init() {
        let other = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(other) }
        var address = Self.address("127.0.0.1", 0), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutableBytes(of: &address) {
            let pointer = $0.baseAddress!.assumingMemoryBound(to: sockaddr.self)
            precondition(bind(other, pointer, length) == 0 && getsockname(other, pointer, &length) == 0)
        }
        port = UInt16(bigEndian: address.sin_port)
        // What goes to a group leaves through the loopback interface, so it stays on this Mac.
        var loopback = in_addr(s_addr: inet_addr("127.0.0.1"))
        precondition(setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_IF, &loopback, socklen_t(MemoryLayout<in_addr>.size)) == 0)
    }

    static func address(_ host: String, _ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr(host)
        return address
    }

    func send(_ text: String, to host: String = "127.0.0.1") {
        var address = Self.address(host, port)
        let sent = withUnsafeBytes(of: &address) { address in
            Data(text.utf8).withUnsafeBytes { sendto(descriptor, $0.baseAddress, $0.count, 0, address.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(address.count)) }
        }
        precondition(sent == text.utf8.count)
    }

    var options: SearchOptions {
        var options = SearchOptions(models: BambuNoticeTests.models, hearsBambuLab: true, types: [])
        options.isOnlyThisDevice = true
        options.bambuPorts = [port]
        options.pause = .milliseconds(200)
        return options
    }

    /// Sends again and again, as the printers do, while `work` runs.
    func announcing(_ texts: String..., to host: String = "127.0.0.1", during work: () async -> Void) async {
        let sending = Task {
            while !Task.isCancelled {
                for text in texts { send(text, to: host) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        await work()
        sending.cancel()
        await sending.value
    }

    func finish() { close(descriptor) }
}

struct BambuListenerTests {
    private let one = BambuNoticeTests.notice(serial: "01P00A000000001", address: "192.0.2.1", name: "One")
    private let two = BambuNoticeTests.notice(serial: "00M00A000000002", address: "192.0.2.2", model: "BL-P001", name: "Two")

    @Test func findsPrinters() async {
        let bambu = PretendedBambu(), results = await PrinterSearch(bambu.options).results()
        defer { bambu.finish() }
        await bambu.announcing("M-SEARCH * HTTP/1.1\r\n\r\n", one, two, one) {
            await wait(results) {
                $0 == PrinterSearchResults(printers: [
                    FoundPrinter(id: "01P00A000000001", name: "One", link: .bambuLAN, address: "192.0.2.1", serialNumber: "01P00A000000001", model: "Bambu Lab P1S"),
                    FoundPrinter(id: "00M00A000000002", name: "Two", link: .bambuLAN, address: "192.0.2.2", serialNumber: "00M00A000000002", model: "Bambu Lab X1 Carbon")])
            }
        }
        bambu.send(BambuNoticeTests.notice(serial: "01P00A000000001", more: "NTS: ssdp:byebye\r\n"))
        await wait(results) { $0.printers.map(\.name) == ["Two"] }
    }

    @Test func forgetsPrintersThatAreSilent() async {
        let bambu = PretendedBambu()
        defer { bambu.finish() }
        var options = bambu.options
        options.forgetsAfter = .seconds(1)
        let results = await PrinterSearch(options).results()
        await bambu.announcing(one, two) { await wait(results) { $0.printers.count == 2 } }
        await bambu.announcing(two) { await wait(results) { $0.printers.map(\.name) == ["Two"] } }
        await wait(results) { $0.printers.isEmpty }
    }

    /// The desktop app on the same Mac, or a second search, listens at the same port.
    @Test func sharesThePort() async {
        let bambu = PretendedBambu()
        defer { bambu.finish() }
        let first = await PrinterSearch(bambu.options).results(), second = await PrinterSearch(bambu.options).results()
        // What goes to the group arrives everywhere, as broadcasts do.
        await bambu.announcing(one, to: "239.255.255.250") {
            await wait(first) { $0.printers.map(\.name) == ["One"] && $0.problems.isEmpty }
            await wait(second) { $0.printers.map(\.name) == ["One"] && $0.problems.isEmpty }
        }
    }

    @Test func saysWhenThePortIsTaken() async throws {
        let bambu = PretendedBambu(), other = socket(AF_INET, SOCK_DGRAM, 0)
        defer { bambu.finish() }
        var address = PretendedBambu.address("0.0.0.0", bambu.port)
        // It does not share.
        let isTaken = withUnsafeBytes(of: &address) { bind(other, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) } == 0
        try #require(isTaken)
        let results = await PrinterSearch(bambu.options).results()
        await wait(results) { $0.problems == [.bambuFailed] }
        close(other)
        await wait(results) { $0.problems.isEmpty }
        await bambu.announcing(one) { await wait(results) { $0.printers.map(\.name) == ["One"] } }
    }

    @Test func endsWithTheLastListener() async {
        let bambu = PretendedBambu()
        defer { bambu.finish() }
        var results = Optional(await PrinterSearch(bambu.options).results())
        await bambu.announcing(one) { await wait(results!) { $0.printers.count == 1 } }
        results = nil
        // A socket that does not share the port opens only when nobody else has it.
        await wait {
            let other = socket(AF_INET, SOCK_DGRAM, 0)
            defer { close(other) }
            var address = PretendedBambu.address("0.0.0.0", bambu.port)
            return withUnsafeBytes(of: &address) { bind(other, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) } == 0
        }
    }
}
