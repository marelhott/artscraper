import Foundation

enum SearchMode: String, CaseIterable, Identifiable, Sendable {
    case text
    case image

    var id: String { rawValue }
    var title: String { self == .text ? "Jméno nebo text" : "Obrázek" }
}

enum EvidenceFilter: String, CaseIterable, Identifiable, Sendable {
    case all, noUncertain, confirmedOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "Všechny"
        case .noUncertain: "Bez nejistých"
        case .confirmedOnly: "Jen doložené"
        }
    }
    var minimum: Evidence {
        switch self {
        case .all: .uncertain
        case .noUncertain: .probable
        case .confirmedOnly: .confirmed
        }
    }
}

/// Referenční obrázek pro hledání; každý má vlastní výřez.
struct VisualReference: Identifiable, Hashable, Sendable {
    let url: URL
    var crop: CropRect = .full
    var id: URL { url }
}

enum ResultsDisplayMode: String, CaseIterable, Identifiable {
    case grid
    case largePreviews
    case list
    case atlas

    var id: String { rawValue }
    var title: String {
        switch self {
        case .grid: "Mřížka"
        case .largePreviews: "Velké náhledy"
        case .list: "Seznam"
        case .atlas: "Atlas"
        }
    }
    var icon: String {
        switch self {
        case .grid: "square.grid.3x3"
        case .largePreviews: "rectangle.grid.1x2"
        case .list: "list.bullet"
        case .atlas: "square.grid.2x2"
        }
    }
}

struct MediaItem: Codable, Identifiable, Hashable, Sendable {
    let id: FlexibleID
    let src: URL
    var alt: String?
    var title: String?
    var source: String?
    var resolution: [Int]?
    var origin: String?
    var domain: String?
    var link: String?
    /// Vizuální shoda s dotazem (visual search re-ranking). Nižší = podobnější.
    /// 0.0 = identické, ~0.3 = duplikát, ~0.5–0.8 = příbuzné, >1.0 = nesouvisející.
    var matchScore: Double?
    var thumbnail: URL?
    /// Delší popis pinu (pro filtraci).
    var details: String?
    /// Doložení autorství u hledání podle jména.
    var evidence: Evidence?
    var note: String?
    /// Nalezeno podle vzhledu k vybraným obrazům, autorství nedokládá.
    var isSimilar = false
    /// Velikost originálu v bajtech (ze sondy).
    var fileBytes: Int?
    /// `resolution` platí pro originál, ne pro zmenšenou kopii.
    var sizeVerified = false

    var dimensions: String? {
        guard let resolution, resolution.count >= 2 else { return nil }
        return "\(resolution[0]) × \(resolution[1])"
    }

    /// Malý náhled pro grid/list — Pinterest CDN nabízí pevné velikosti
    /// (236x/736x). Originály v gridu znamenají stovky MB a věčné spinnery;
    /// u ne-Pinterest zdrojů vracíme původní URL.
    var thumbnailURL: URL { thumbnail ?? Self.pinimgVariant(src, size: "236x") }
    /// Střední náhled pro velké karty a detail.
    var previewURL: URL { Self.pinimgVariant(src, size: "736x") }

    private static func pinimgVariant(_ url: URL, size: String) -> URL {
        guard url.host?.contains("pinimg.com") == true else { return url }
        let replaced = url.absoluteString.replacingOccurrences(
            of: #"/(originals|\d+x)/"#,
            with: "/\(size)/",
            options: .regularExpression
        )
        return URL(string: replaced) ?? url
    }

    var displayTitle: String {
        let candidate = title ?? alt
        return candidate?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? candidate! : "Bez popisu"
    }

    var sourceURL: URL? {
        [origin, link].compactMap { $0 }.compactMap(URL.init(string:)).first
    }

    private enum CodingKeys: String, CodingKey { case id, src, alt, title, source, resolution, origin, domain, link, matchScore, thumbnail, details }

    init(id: FlexibleID, src: URL, alt: String? = nil, title: String? = nil, source: String? = nil, resolution: [Int]? = nil, origin: String? = nil, domain: String? = nil, link: String? = nil, matchScore: Double? = nil, thumbnail: URL? = nil, details: String? = nil) {
        self.id = id; self.src = src; self.alt = alt; self.title = title; self.source = source
        self.resolution = resolution; self.origin = origin; self.domain = domain; self.link = link; self.matchScore = matchScore; self.thumbnail = thumbnail; self.details = details
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(FlexibleID.self, forKey: .id)
        src = try c.decode(URL.self, forKey: .src)
        alt = try c.decodeIfPresent(String.self, forKey: .alt)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        origin = try c.decodeIfPresent(String.self, forKey: .origin)
        domain = try c.decodeIfPresent(String.self, forKey: .domain)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        thumbnail = try c.decodeIfPresent(URL.self, forKey: .thumbnail)
        matchScore = try c.decodeIfPresent(Double.self, forKey: .matchScore)
        details = try c.decodeIfPresent(String.self, forKey: .details)
        if let values = try? c.decode([Int].self, forKey: .resolution) {
            resolution = values
        } else if let object = try? c.decode(Resolution.self, forKey: .resolution), let x = object.x, let y = object.y {
            resolution = [x, y]
        } else { resolution = nil }
    }

    private struct Resolution: Decodable { let x: Int?; let y: Int? }
}

enum VisualCombinationMode: String, CaseIterable, Identifiable {
    case any, intersection
    var id: String { rawValue }
    var title: String { self == .any ? "Libovolná shoda" : "Průnik referencí" }
    var help: String { self == .any ? "Výsledek stačí podobný jedné referenci." : "Výsledek musí obstát napříč všemi referencemi." }
}

struct ResearchCluster: Identifiable {
    let id: String
    let title: String
    let items: [MediaItem]
    let confidence: String
}

struct FlexibleID: Codable, Hashable, Sendable, CustomStringConvertible {
    let value: String
    var description: String { value }

    init(value: String) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self) { value = text }
        else if let number = try? container.decode(Int.self) { value = String(number) }
        else { throw DecodingError.typeMismatch(String.self, .init(codingPath: decoder.codingPath, debugDescription: "Expected string or integer ID")) }
    }
}
