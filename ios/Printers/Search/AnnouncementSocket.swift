import Foundation

/// Receives what is sent to a port of this device, to everybody in the network, and to the group of SSDP. Sends nothing.
///
/// Network.framework has groups, but takes no broadcasts.
struct AnnouncementSocket: Sendable {
    enum Received: Equatable {
        case data(Data)
        /// At the moment.
        case nothing
        case broken
    }

    static let group = in_addr(s_addr: inet_addr("239.255.255.250"))

    let descriptor: Int32
    private let isOnlyThisDevice: Bool

    /// nil when the system refuses, for example because another program does not share the port.
    init?(port: UInt16, isOnlyThisDevice: Bool) {
        descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        self.isOnlyThisDevice = isOnlyThisDevice
        guard descriptor >= 0 else { return nil }
        // The desktop app on the same Mac may be listening too. All of them then get what is sent to everybody.
        var isOpen = set(SOL_SOCKET, SO_REUSEADDR, Int32(1)) && set(SOL_SOCKET, SO_REUSEPORT, Int32(1)) && fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
        if isOnlyThisDevice { isOpen = isOpen && set(IPPROTO_IP, IP_BOUND_IF, if_nametoindex("lo0")) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY.bigEndian
        isOpen = isOpen && withUnsafeBytes(of: &address) { bind(descriptor, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t($0.count)) } == 0
        guard isOpen else {
            close()
            return nil
        }
    }

    func close() { _ = Darwin.close(descriptor) }

    /// On every network of this device. Joining again changes nothing.
    func joinGroup() {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return }
        defer { freeifaddrs(first) }
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let interface = entry?.pointee, let address = interface.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let flags = Int32(bitPattern: interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_MULTICAST != 0, !isOnlyThisDevice || flags & IFF_LOOPBACK != 0 else { continue }
            // By its address, because the system takes a number of the network and then ignores it.
            let network = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            _ = set(IPPROTO_IP, IP_ADD_MEMBERSHIP, ip_mreq(imr_multiaddr: Self.group, imr_interface: network))
        }
    }

    /// The next message. What is longer than the limit has one byte more than that.
    func receive(atMost limit: Int) -> Received {
        var data = Data(count: limit + 1)
        let count = data.withUnsafeMutableBytes { recv(descriptor, $0.baseAddress, $0.count, 0) }
        if count >= 0 { return .data(data.prefix(count)) }
        return errno == EAGAIN || errno == EINTR ? .nothing : .broken
    }

    private func set<Value>(_ level: Int32, _ option: Int32, _ value: Value) -> Bool {
        withUnsafeBytes(of: value) { setsockopt(descriptor, level, option, $0.baseAddress, socklen_t($0.count)) } == 0
    }
}
