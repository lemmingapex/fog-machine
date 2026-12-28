import FogMachine
import Foundation
import Security

/// Keeps the group code in the keychain, because anyone who has it can join the group.
enum GroupCodeStorage {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "Fog Machine group code",
        kSecAttrAccount: "group",
    ]

    static func load() -> GroupCode? {
        var result: CFTypeRef?
        let request = query.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return GroupCode(String(decoding: data, as: UTF8.self))
    }

    static func save(_ code: GroupCode?) {
        SecItemDelete(query as CFDictionary)
        guard let code else { return }
        let attributes: [CFString: Any] = [
            kSecValueData: Data(code.text.utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
    }
}
