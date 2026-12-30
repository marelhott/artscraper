import Foundation
import Security

/// Klíč pro SerpAPI patří do Klíčenky, ne do souboru vedle aplikace.
enum Keychain {
    private static let service = "cz.mulenmara.ArtScraper.serpapi"

    static func serpKey() -> String {
        var result: AnyObject?
        var query = base
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func setSerpKey(_ key: String) -> Bool {
        SecItemDelete(base as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var item = base
        item[kSecValueData] = Data(trimmed.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static var base: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "api-key"]
    }
}
