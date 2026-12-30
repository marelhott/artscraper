import Foundation
import Security

/// Klíče k placeným službám patří do Klíčenky, ne do souboru vedle aplikace.
enum Keychain {
    enum Secret: String {
        case serp = "cz.mulenmara.ArtScraper.serpapi"
        case openRouter = "cz.mulenmara.ArtScraper.openrouter"
    }

    static func read(_ secret: Secret) -> String {
        var result: AnyObject?
        var query = base(secret)
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func write(_ value: String, to secret: Secret) -> Bool {
        SecItemDelete(base(secret) as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var item = base(secret)
        item[kSecValueData] = Data(trimmed.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func base(_ secret: Secret) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: secret.rawValue, kSecAttrAccount: "api-key"]
    }
}
