import Darwin
import Foundation

/// Where an address leads, as far as it can be seen without asking anybody.
enum LocalAddress {
    /// Without encryption everybody on the way can read the key and the file, so that is only for the network at home and for a VPN.
    /// Names are left to iOS, which allows those of the local network only, and those of Tailscale (see Info.plist).
    static func needsEncryption(_ address: String) -> Bool {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard !text.lowercased().hasPrefix("https://") else { return false }
        // A bare IPv6 address has several colons and no brackets.
        var bare = text.replacing(/^[a-zA-Z]+:\/\//, with: "").split(separator: "/").first.map(String.init) ?? ""
        if bare.hasPrefix("[") { bare = String(bare.dropFirst().prefix { $0 != "]" }) } else if bare.count(where: { $0 == ":" }) == 1 { bare = String(bare.prefix { $0 != ":" }) }
        return isPublic(bare) == true
    }

    /// nil for a name.
    private static func isPublic(_ address: String) -> Bool? {
        var four = in_addr()
        if inet_pton(AF_INET, address, &four) == 1 {
            let n = UInt32(bigEndian: four.s_addr)
            func isIn(_ network: UInt32, _ bits: UInt32) -> Bool { n >> (32 - bits) == network >> (32 - bits) }
            // Private, this device, link-local, and 100.64.0.0/10, which VPNs such as Tailscale use.
            return !(isIn(0x0A00_0000, 8) || isIn(0xAC10_0000, 12) || isIn(0xC0A8_0000, 16) || isIn(0x7F00_0000, 8) || isIn(0xA9FE_0000, 16) || isIn(0x6440_0000, 10))
        }
        var six = in6_addr()
        // A scope such as "%en0" only makes sense in the local network.
        if inet_pton(AF_INET6, String(address.prefix { $0 != "%" }), &six) == 1 {
            let bytes = withUnsafeBytes(of: &six) { Array($0) }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes[15] == 1
            return !(isLoopback || bytes[0] & 0xFE == 0xFC || bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
        }
        return nil
    }
}
