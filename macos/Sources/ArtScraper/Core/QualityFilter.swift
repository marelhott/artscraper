import Foundation

enum Orientation: String, CaseIterable, Identifiable, Sendable {
    case any, portrait, landscape, square
    var id: String { rawValue }
    var title: String {
        switch self {
        case .any: "Všechny"
        case .portrait: "Na výšku"
        case .landscape: "Na šířku"
        case .square: "Čtverec"
        }
    }
}

enum ResultSort: String, CaseIterable, Identifiable, Sendable {
    case relevance, resolution, fileSize
    var id: String { rawValue }
    var title: String {
        switch self {
        case .relevance: "Podle shody"
        case .resolution: "Podle rozlišení"
        case .fileSize: "Podle velikosti souboru"
        }
    }
}

/// Filtr nad už nalezenými výsledky; mění se okamžitě, bez nového hledání.
struct QualityFilter: Sendable, Equatable {
    var minMegapixels = 0.0
    var minShortSide = 0
    var orientation: Orientation = .any
    var hideCompressed = false
    var sort: ResultSort = .relevance

    /// Pod tolik bajtů na pixel bývá JPEG viditelně rozpadlý (orientační mez).
    static let compressedBytesPerPixel = 0.08

    var isActive: Bool { minMegapixels > 0 || minShortSide > 0 || orientation != .any || hideCompressed }

    /// Neověřený rozměr (zmenšená kopie) se neposuzuje, dokud ho sonda nezjistí.
    func allows(_ item: MediaItem, checking: Bool) -> Bool {
        guard isActive else { return true }
        if checking && !item.sizeVerified { return true }
        guard let width = item.resolution?.first, let height = item.resolution?.dropFirst().first, width > 0, height > 0 else {
            return false
        }
        if minMegapixels > 0 && Double(width * height) < minMegapixels * 1_000_000 { return false }
        if minShortSide > 0 && min(width, height) < minShortSide { return false }
        let ratio = Double(width) / Double(height)
        switch orientation {
        case .any: break
        case .portrait: if ratio >= 0.95 { return false }
        case .landscape: if ratio <= 1.05 { return false }
        case .square: if ratio < 0.95 || ratio > 1.05 { return false }
        }
        if hideCompressed, let bytes = item.fileBytes, Double(bytes) / Double(width * height) < Self.compressedBytesPerPixel {
            return false
        }
        return true
    }

    func apply(_ items: [MediaItem], checking: Bool) -> [MediaItem] {
        let kept = items.filter { allows($0, checking: checking) }
        switch sort {
        case .relevance: return kept
        case .resolution: return kept.sorted { $0.pixelCount > $1.pixelCount }
        case .fileSize: return kept.sorted { ($0.fileBytes ?? 0) > ($1.fileBytes ?? 0) }
        }
    }
}
