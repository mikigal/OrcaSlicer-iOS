import Foundation
import Security
import SlicerEngine

/// Access codes, keys and passwords of printers. They stay on this device and are not part of backups to another one.
struct Keychain {
    var service = "printer"

    private func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id.uuidString]
    }

    func secret(for id: UUID) -> PrinterSecret {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query(id).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return PrinterSecret("") }
        return PrinterSecret(String(decoding: data, as: UTF8.self))
    }

    /// Returns false when the Keychain refuses; the secret is then not saved anywhere.
    func save(_ secret: PrinterSecret, for id: UUID) -> Bool {
        SecItemDelete(query(id) as CFDictionary)
        guard !secret.value.isEmpty else { return true }
        let item = query(id).merging([kSecValueData: Data(secret.value.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}
