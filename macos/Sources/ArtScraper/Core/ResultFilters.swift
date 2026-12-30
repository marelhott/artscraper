import Foundation

struct ResultFilters: Sendable {
    var minWidth = 0
    var minHeight = 0
    var minMegapixels = 0.0
    var include: [String] = []
    var exclude: [String] = []
    var excludeAI = true

    static func terms(_ text: String) -> [String] {
        text.split { $0 == "," || $0 == ";" }
            .map { NameMatcher.words(String($0)).joined(separator: " ") }
            .filter { !$0.isEmpty }
    }

    func apply(_ items: [MediaItem], matcher: NameMatcher?) -> [MediaItem] {
        items.filter { item in
            let width = item.resolution?.first ?? 0, height = item.resolution?.dropFirst().first ?? 0
            if minWidth > 0 && width < minWidth { return false }
            if minHeight > 0 && height < minHeight { return false }
            if minMegapixels > 0 && Double(width * height) < minMegapixels * 1_000_000 { return false }
            if !include.isEmpty || !exclude.isEmpty {
                let text = " " + NameMatcher.words([item.title, item.alt, item.details, item.link].compactMap { $0 }.joined(separator: " ")).joined(separator: " ") + " "
                if !include.isEmpty && !include.contains(where: { text.contains($0) }) { return false }
                if exclude.contains(where: { text.contains($0) }) { return false }
            }
            guard excludeAI else { return true }
            // Jasné AI piny pryč; nejasné slovní shody jen mimo ověřené zdroje.
            switch NameMatcher.suspicion(for: item) {
            case .none: return true
            case .clear: return matcher?.isTrusted(domain: item.domain) == true
            case .possible: return item.evidence == .confirmed || matcher?.isTrusted(domain: item.domain) == true
            }
        }
    }

    private static func pixels(_ item: MediaItem) -> Int {
        (item.resolution?.first ?? 0) * (item.resolution?.dropFirst().first ?? 0)
    }

    /// Jeden záznam na stejnou adresu; z kopií vyhrává větší rozlišení, pořadí zůstává.
    static func uniqueByURL(_ items: [MediaItem]) -> [MediaItem] {
        var positions: [URL: Int] = [:]
        var output: [MediaItem] = []
        for item in items {
            if let index = positions[item.src] {
                if pixels(item) > pixels(output[index]) { output[index] = item }
            } else {
                positions[item.src] = output.count
                output.append(item)
            }
        }
        return output
    }

    /// Sloučí vizuálně skoro totožné obrázky podle otisků náhledů.
    static func visuallyUnique(_ items: [MediaItem], hashes: [URL: UInt64], threshold: Int = 4) -> [MediaItem] {
        var output: [MediaItem] = []
        var kept: [(hash: UInt64, index: Int)] = []
        for item in items {
            guard let hash = hashes[item.thumbnailURL] else { output.append(item); continue }
            if let match = kept.first(where: { ($0.hash ^ hash).nonzeroBitCount <= threshold }) {
                if pixels(item) > pixels(output[match.index]) {
                    var better = item
                    better.evidence = max(item.evidence ?? .uncertain, output[match.index].evidence ?? .uncertain)
                    if item.evidence == nil && output[match.index].evidence == nil { better.evidence = nil }
                    else if better.evidence != item.evidence { better.note = output[match.index].note }
                    output[match.index] = better
                }
            } else {
                kept.append((hash, output.count))
                output.append(item)
            }
        }
        return output
    }
}
