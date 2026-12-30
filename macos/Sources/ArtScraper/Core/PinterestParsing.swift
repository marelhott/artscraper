import Foundation

/// Čisté dekódování odpovědí Pinterestu (bez sítě), aby šlo testovat na uložených vzorcích.
/// Vadný pin se přeskočí; chybějící obálka je chyba „Pinterest změnil odpověď“.
enum PinterestParsing {
    struct Page {
        var items: [MediaItem]
        /// `nil` = další stránka není.
        var bookmark: String?
    }

    struct Board {
        let id: String
        let pinCount: Int
    }

    // MARK: - Webové resource API (hledání, nástěnky)

    static func searchPage(_ data: Data) throws -> Page {
        let (payload, root) = try envelope(data)
        guard let dict = payload as? [String: Any], let results = dict["results"] as? [Any] else {
            throw PinterestError.schemaChanged("hledání bez pole results")
        }
        return try page(results, root: root)
    }

    static func feedPage(_ data: Data) throws -> Page {
        let (payload, root) = try envelope(data)
        guard let results = payload as? [Any] else {
            throw PinterestError.schemaChanged("nástěnka bez seznamu pinů")
        }
        return try page(results, root: root)
    }

    static func board(_ data: Data) throws -> Board {
        let (payload, _) = try envelope(data)
        guard let dict = payload as? [String: Any], let id = string(dict["id"]) else {
            throw PinterestError.schemaChanged("nástěnka bez id")
        }
        return Board(id: id, pinCount: dict["pin_count"] as? Int ?? 0)
    }

    static func sectionID(_ data: Data, slug: String) throws -> String? {
        let (payload, _) = try envelope(data)
        guard let sections = payload as? [[String: Any]] else { return nil }
        let wanted = slug.lowercased()
        return sections.first { section in
            (section["slug"] as? String)?.lowercased() == wanted
                || (section["title"] as? String)?.lowercased().replacingOccurrences(of: " ", with: "-") == wanted
        }.flatMap { string($0["id"]) }
    }

    // MARK: - Vizuální hledání (v3)

    static func visualPage(_ data: Data) throws -> Page {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["data"] as? [Any] else {
            throw PinterestError.schemaChanged("vizuální hledání bez pole data")
        }
        let items = results.compactMap { ($0 as? [String: Any]).flatMap(visualItem) }
        if items.isEmpty && !results.isEmpty {
            throw PinterestError.schemaChanged("vizuální piny nemají očekávaná pole")
        }
        return Page(items: items, bookmark: nonEmpty(root["bookmark"]))
    }

    private static func visualItem(_ pin: [String: Any]) -> MediaItem? {
        guard let id = string(pin["id"]) else { return nil }
        let large = url(pin["image_large_url"])
        guard let image = large ?? url(pin["image_medium_url"]) else { return nil }
        let size = (large != nil ? pin["image_large_size_pixels"] : pin["image_medium_size_pixels"]) as? [String: Any]
        let resolution: [Int]? = if let w = size?["width"] as? Int, let h = size?["height"] as? Int { [w, h] } else { nil }
        let link = nonEmpty(pin["link"])
        return MediaItem(
            id: FlexibleID(value: id),
            src: image,
            alt: nonEmpty(pin["description"]),
            title: nonEmpty(pin["title"]),
            source: "pinterest-visual",
            resolution: resolution,
            origin: "https://www.pinterest.com/pin/\(id)/",
            domain: domain(link: link, fallback: nonEmpty(pin["domain"])),
            link: link,
            thumbnail: url(pin["image_medium_url"])
        )
    }

    // MARK: - Společné

    private static func envelope(_ data: Data) throws -> (Any, [String: Any]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["resource_response"] as? [String: Any] else {
            throw PinterestError.schemaChanged("chybí resource_response")
        }
        if let error = response["error"] as? [String: Any] {
            throw PinterestError.blocked(error["message"] as? String ?? "neznámá chyba")
        }
        guard let payload = response["data"] else { throw PinterestError.schemaChanged("chybí data") }
        return (payload, root)
    }

    private static func page(_ results: [Any], root: [String: Any]) throws -> Page {
        let pins = results.compactMap { $0 as? [String: Any] }
        let items = pins.compactMap(webItem)
        // Piny přišly, ale ani jeden nejde přečíst → změnil se formát, ne „nic nenalezeno“.
        if items.isEmpty, pins.contains(where: { ($0["type"] as? String) == "pin" }) {
            throw PinterestError.schemaChanged("piny bez obrázku images.orig")
        }
        let options = (root["resource"] as? [String: Any])?["options"] as? [String: Any]
        let bookmark = (options?["bookmarks"] as? [String])?.first
        return Page(items: items, bookmark: bookmark.flatMap { $0.isEmpty || $0 == "-end-" ? nil : $0 })
    }

    private static func webItem(_ pin: [String: Any]) -> MediaItem? {
        guard let id = string(pin["id"]),
              let images = pin["images"] as? [String: Any],
              let original = images["orig"] as? [String: Any],
              let source = url(original["url"]) else { return nil }
        let resolution: [Int]? = if let w = original["width"] as? Int, let h = original["height"] as? Int { [w, h] } else { nil }
        let link = nonEmpty(pin["link"])
        return MediaItem(
            id: FlexibleID(value: id),
            src: source,
            alt: nonEmpty(pin["auto_alt_text"]),
            title: nonEmpty(pin["grid_title"]) ?? nonEmpty(pin["title"]),
            source: "pinterest",
            resolution: resolution,
            origin: "https://www.pinterest.com/pin/\(id)/",
            domain: domain(link: link, fallback: nonEmpty(pin["domain"])),
            link: link,
            thumbnail: url((images["236x"] as? [String: Any])?["url"]),
            details: nonEmpty(pin["closeup_unified_description"]) ?? nonEmpty(pin["description"])
        )
    }

    /// Celý hostitel z odkazu (bez `www.`); pole `domain` z Pinterestu jen jako záloha.
    static func domain(link: String?, fallback: String?) -> String? {
        if let host = link.flatMap(URL.init(string:))?.host?.lowercased() {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        guard let fallback, fallback.contains(".") else { return nil }
        return fallback.lowercased()
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        if let number = value as? Int { return String(number) }
        return nil
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func url(_ value: Any?) -> URL? {
        nonEmpty(value).flatMap(URL.init(string:))
    }
}
