import Foundation
import Security

public enum Keychain {
    private static func query(_ service: String, _ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Sudora " + service, kSecAttrAccount: account]
    }

    private static func failure(_ status: OSStatus) -> MailError {
        .missing("The Keychain couldn’t be used. " + (SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"))
    }

    public static func save(_ password: String, service: String, account: String) throws {
        delete(service: service, account: account)
        var item = query(service, account)
        item[kSecValueData] = Data(password.utf8)
        item[kSecAttrLabel] = "Sudora \(service)"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    public static func password(service: String, account: String) throws -> String {
        var item = query(service, account)
        item[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return String(decoding: data, as: UTF8.self)
    }

    public static func delete(service: String, account: String) {
        SecItemDelete(query(service, account) as CFDictionary)
    }
}
