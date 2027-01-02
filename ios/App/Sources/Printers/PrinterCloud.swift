import Foundation
import os
import SlicerEngine

/// A printer on its way between the devices of one person.
struct SyncedPrinter: Codable, Equatable {
    /// nil when it was removed, so that the other devices remove it too.
    var printer: Printer?
    var secret = ""
    var changed: Date
}

/// What all devices of a person share.
protocol PrinterCloud {
    func all() -> [UUID: SyncedPrinter]
    func save(_ printer: SyncedPrinter, for id: UUID)
}

/// The iCloud Keychain, because access codes belong in no other place. Apple encrypts it from device to device and cannot read it
/// either. It needs no server and no paid account, but takes a moment and does not tell when something arrives.
struct KeychainCloud: PrinterCloud {
    var service = "printer.synced"

    private var query: [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrSynchronizable: true] }

    /// What the Keychain says, for somebody who looks for a fault.
    var status: String {
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query.merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]) { $1 } as CFDictionary, &result)
        return "\(SecCopyErrorMessageString(code, nil) as String? ?? "\(code)"), \((result as? [Any])?.count ?? 0) items"
    }

    func all() -> [UUID: SyncedPrinter] {
        var result: CFTypeRef?
        let wanted = query.merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true, kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(wanted as CFDictionary, &result) == errSecSuccess, let items = result as? [[CFString: Any]] else { return [:] }
        var found: [UUID: SyncedPrinter] = [:]
        for item in items {
            // One of a later version can have a kind of printer that this one does not know.
            guard let id = (item[kSecAttrAccount] as? String).flatMap(UUID.init), let data = item[kSecValueData] as? Data,
                  let printer = try? JSONDecoder().decode(SyncedPrinter.self, from: data) else { continue }
            found[id] = printer
        }
        return found
    }

    func save(_ printer: SyncedPrinter, for id: UUID) {
        guard let data = try? JSONEncoder().encode(printer) else { return }
        let one = query.merging([kSecAttrAccount: id.uuidString]) { $1 }
        if SecItemUpdate(one as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecItemNotFound {
            let code = SecItemAdd(one.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]) { $1 } as CFDictionary, nil)
            if code != errSecSuccess { Logger(subsystem: "slicer", category: "printers").error("A printer cannot be shared: \(code)") }
        }
    }
}
