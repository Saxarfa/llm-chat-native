import Foundation
import Security

/// Токены и ключи хранятся в связке ключей, а не в UserDefaults и файлах. Запись остаётся на этом телефоне: в резервной копии
/// она прочитается только им самим, на другой не перейдёт.
enum Keychain {
    private static let service = "app.llmchat.native"

    private static let access = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    private static func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    static func set(_ value: String?, for key: String) {
        guard let value, let data = value.data(using: .utf8) else {
            SecItemDelete(query(key) as CFDictionary)
            return
        }
        // Запись меняется на месте: закройся приложение между удалением и новой записью, вход пропал бы.
        let fields: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: access]
        if SecItemUpdate(query(key) as CFDictionary, fields as CFDictionary) == errSecSuccess { return }
        SecItemDelete(query(key) as CFDictionary)
        SecItemAdd(query(key).merging(fields) { _, new in new } as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data else { return nil }
        // Записи прежних версий переносились на другой телефон вместе с копией.
        if item[kSecAttrAccessible as String] as? String != access as String {
            SecItemUpdate(query(key) as CFDictionary, [kSecAttrAccessible as String: access] as CFDictionary)
        }
        return String(data: data, encoding: .utf8)
    }
}
