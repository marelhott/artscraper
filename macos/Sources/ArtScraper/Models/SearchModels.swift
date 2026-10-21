import Foundation

enum SearchMode: String, CaseIterable, Identifiable, Codable {
    case artist
    case scrape
    case visual

    var id: String { rawValue }
    var title: String {
        switch self {
        case .artist: "Umělec"
        case .scrape: "Pinterest URL"
        case .visual: "Vizuálně"
        }
    }
    var icon: String {
        switch self {
        case .artist: "person.crop.rectangle.stack"
        case .scrape: "link"
        case .visual: "photo.badge.magnifyingglass"
        }
    }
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

struct MediaItem: Codable, Identifiable, Hashable {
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

    /// Procentuální vizuální shoda (0–100 %), normalizovaná pro zobrazení.
    /// distance ≤ 0.3 → ~100 %, ≥ 1.2 → ~0 %.
    var matchPercent: Double? {
        guard let matchScore else { return nil }
        let clamped = max(0, min(1.2, matchScore))
        return (1.0 - clamped / 1.2) * 100
    }

    var displayTitle: String {
        let candidate = title ?? alt
        return candidate?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? candidate! : "Bez popisu"
    }

    var sourceURL: URL? {
        [origin, link].compactMap { $0 }.compactMap(URL.init(string:)).first
    }

    private enum CodingKeys: String, CodingKey { case id, src, alt, title, source, resolution, origin, domain, link, matchScore, thumbnail }

    init(id: FlexibleID, src: URL, alt: String? = nil, title: String? = nil, source: String? = nil, resolution: [Int]? = nil, origin: String? = nil, domain: String? = nil, link: String? = nil, matchScore: Double? = nil, thumbnail: URL? = nil) {
        self.id = id; self.src = src; self.alt = alt; self.title = title; self.source = source
        self.resolution = resolution; self.origin = origin; self.domain = domain; self.link = link; self.matchScore = matchScore; self.thumbnail = thumbnail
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

enum ProvenanceGrade: String {
    case primary = "Primární zdroj", repost = "Repost / sociální síť", unknown = "Neověřeno"
}

struct ResearchCluster: Identifiable {
    let id: String
    let title: String
    let items: [MediaItem]
    let confidence: String
}

struct FlexibleID: Codable, Hashable, CustomStringConvertible {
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

struct SearchRequest: Encodable {
    let mode: String
    let name: String?
    let query: String?
    let chips: [String]
    let count: Int
    let minW: Int
    let minH: Int
    let minMp: Double
    let sources: [String]
    let dedup: Bool
    let relevanceStrictness: Int
    let excludeAi: Bool
    let kwInclude: String
    let kwExclude: String

    enum CodingKeys: String, CodingKey {
        case mode, name, query, chips, count, sources, dedup
        case minW = "min_w", minH = "min_h", minMp = "min_mp"
        case relevanceStrictness = "relevance_strictness", excludeAi = "exclude_ai"
        case kwInclude = "kw_include", kwExclude = "kw_exclude"
    }
}

struct JobResponse: Decodable { let jobId: String; enum CodingKeys: String, CodingKey { case jobId = "job_id" } }
struct PreviewResponse: Decodable { let images: [MediaItem]; let count: Int }
struct DownloadRequest: Encodable {
    let previewJobId: String
    let selectedIds: [String]
    let output: String
    enum CodingKeys: String, CodingKey { case previewJobId = "preview_job_id", selectedIds = "selected_ids", output }
}

struct LoginStatus: Decodable {
    let loggedIn: Bool
    let savedEmail: String
    let autoLoginAvailable: Bool
    enum CodingKeys: String, CodingKey {
        case loggedIn = "logged_in", savedEmail = "saved_email", autoLoginAvailable = "auto_login_available"
    }
}

struct StreamEvent: Decodable {
    let type: String
    let text: String?
    let status: String?
    let count: Int?
    let pct: Int?
    let found: Int?
    let images: [MediaItem]?
}
