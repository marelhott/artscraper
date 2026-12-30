import Foundation
import Vision

struct ImageSearchRequest: Sendable {
    /// Připravené JPEG dotazy (už oříznuté).
    var queries: [Data]
    var limit = 500
    var combination: VisualCombinationMode = .any
    /// Největší vzdálenost, která se ještě ukáže. Menší = bližší.
    var maxDistance: Float = 1.2
    var filters = ResultFilters()
}

/// Kandidáty dodá Pinterest, pořadí určuje Vision nad stejnými pixely, jaké se hledaly.
enum ImageSearch {
    static func run(_ request: ImageSearchRequest, client: PinterestClient = .shared,
                    report: TextSearch.Report = { _ in }) async throws -> SearchOutcome {
        var warnings: [String] = []
        var candidates: [MediaItem] = []
        var failures: [Error] = []
        let perQuery = max(50, request.limit * 13 / 10 / max(1, request.queries.count))

        for (index, query) in request.queries.enumerated() {
            var bookmark: String?
            var found = Set<URL>()
            for page in 0..<8 where found.count < perQuery {
                try Task.checkCancellation()
                await report(SearchProgress(message: "Obrázek \(index + 1) z \(request.queries.count): stránka \(page + 1)",
                                            fraction: 0.6 * (Double(index) + Double(found.count) / Double(perQuery)) / Double(request.queries.count)))
                do {
                    let result = try await client.visualSearch(jpeg: query, bookmark: bookmark)
                    let before = found.count
                    found.formUnion(result.items.map(\.src))
                    candidates += result.items
                    guard let next = result.bookmark, found.count > before else { break }
                    bookmark = next
                } catch let error as CancellationError {
                    throw error
                } catch {
                    failures.append(error)
                    break
                }
            }
        }
        if candidates.isEmpty, let first = failures.first { throw first }
        if let first = failures.first { warnings.append("Vizuální hledání částečně selhalo: \(first.localizedDescription)") }

        var items = request.filters.apply(ResultFilters.uniqueByURL(candidates), matcher: nil)
        await report(SearchProgress(message: "Porovnávám \(items.count) náhledů…", fraction: 0.65))
        let thumbnails = await Thumbnails.map(items) { $0 }
        try Task.checkCancellation()
        let hashes = thumbnails.compactMapValues { ImageTools.differenceHash($0) }
        items = ResultFilters.visuallyUnique(items, hashes: hashes)

        let ranked = rank(items, thumbnails: thumbnails, request: request)
        if ranked.unscored > 0 { warnings.append("\(ranked.unscored) náhledů nešlo porovnat, jsou na konci.") }
        if ranked.hidden > 0 { warnings.append("\(ranked.hidden) málo podobných skryto (posuvník „Blízkost“).") }
        return SearchOutcome(items: Array(ranked.items.prefix(request.limit)), warnings: warnings)
    }

    /// Vzdálenost k více dotazům. „Průnik“ je vážený tak, aby zůstal na stejné stupnici.
    static func combine(_ distances: [Float], _ mode: VisualCombinationMode) -> Float? {
        guard let best = distances.min(), let worst = distances.max() else { return nil }
        guard mode == .intersection else { return best }
        return (distances.reduce(0, +) / Float(distances.count) + worst * 0.35) / 1.35
    }

    private static func rank(_ items: [MediaItem], thumbnails: [URL: Data],
                             request: ImageSearchRequest) -> (items: [MediaItem], hidden: Int, unscored: Int) {
        let queries = request.queries.compactMap(featurePrint)
        guard !queries.isEmpty else { return (items, 0, items.count) }
        var scored: [MediaItem] = []
        var unscored: [MediaItem] = []
        var hidden = 0
        for item in items {
            guard !Task.isCancelled else { break }
            guard let data = thumbnails[item.thumbnailURL], let print = featurePrint(data) else { unscored.append(item); continue }
            let distances = queries.compactMap { query -> Float? in
                var value: Float = 0
                return (try? query.computeDistance(&value, to: print)) != nil ? value : nil
            }
            guard let distance = combine(distances, request.combination) else { unscored.append(item); continue }
            if distance > request.maxDistance { hidden += 1; continue }
            var copy = item
            copy.matchScore = Double(distance)
            scored.append(copy)
        }
        scored.sort { ($0.matchScore ?? 9) < ($1.matchScore ?? 9) }
        return (scored + unscored, hidden, unscored.count)
    }

    private static func featurePrint(_ data: Data) -> VNFeaturePrintObservation? {
        autoreleasepool {
            guard let image = ImageTools.orientedImage(data, maxSide: 1200) else { return nil }
            let request = VNGenerateImageFeaturePrintRequest()
            guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
            return request.results?.first as? VNFeaturePrintObservation
        }
    }
}
