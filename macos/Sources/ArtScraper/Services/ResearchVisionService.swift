import Foundation
import Vision

/// Lokální vizuální analýza aktuální relace. Nic neukládá: všechny závěry
/// vznikají pouze z právě zobrazených výsledků a uživatelem zvolených referencí.
actor ResearchVisionService {
    static let shared = ResearchVisionService()

    private var cachedPrints: [URL: VNFeaturePrintObservation] = [:]

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    func rerank(_ items: [MediaItem], positive: [MediaItem], negative: [MediaItem], strictIntersection: Bool, onProgress: @Sendable (Int, Int) async -> Void = { _, _ in }) async -> [MediaItem] {
        guard !items.isEmpty, !positive.isEmpty else { return items }
        let positivePrints = await featurePrints(for: positive)
        let negativePrints = await featurePrints(for: negative)
        guard !positivePrints.isEmpty else { return items }

        await preparePrints(for: items, onProgress: onProgress)
        var scored: [(MediaItem, Float)] = []
        for item in items {
            guard let print = cachedPrints[item.thumbnailURL] else { continue }
            let distances = positivePrints.compactMap { distance($0, print) }
            guard !distances.isEmpty else { continue }
            let positiveScore: Float
            if strictIntersection {
                positiveScore = distances.reduce(0, +) / Float(distances.count) + (distances.max() ?? 0) * 0.35
            } else {
                positiveScore = distances.min() ?? 9
            }
            let negativePenalty = negativePrints.compactMap { distance($0, print) }.min().map { max(0, 0.85 - $0) * 0.7 } ?? 0
            scored.append((item, positiveScore + negativePenalty))
        }
        let known = Set(scored.map { $0.0.id })
        let sorted = scored.sorted { $0.1 < $1.1 }.map { item, score in
            var copy = item; copy.matchScore = Double(score); return copy
        }
        return sorted + items.filter { !known.contains($0.id) }
    }

    func clusters(for items: [MediaItem], onProgress: @Sendable (Int, Int) async -> Void = { _, _ in }) async -> [ResearchCluster] {
        guard !items.isEmpty else { return [] }
        // Malý, srozumitelný atlas: rozdělí relaci podle dominantních vizuálních os.
        // Featureprint zde chrání před falešným shlukováním jen podle domény nebo názvu.
        let samples = Array(items.prefix(80))
        var groups: [[MediaItem]] = []
        var anchors: [VNFeaturePrintObservation] = []
        await preparePrints(for: samples, onProgress: onProgress)
        for item in samples {
            guard let print = cachedPrints[item.thumbnailURL] else { continue }
            var closestIndex: Int?
            var closestDistance: Float = .infinity
            for index in anchors.indices {
                if let value = distance(anchors[index], print), value < closestDistance {
                    closestDistance = value; closestIndex = index
                }
            }
            if let index = closestIndex, closestDistance < 0.62 {
                groups[index].append(item)
            } else if groups.count < 6 {
                anchors.append(print); groups.append([item])
            } else if let index = groups.indices.min(by: { groups[$0].count < groups[$1].count }) {
                groups[index].append(item)
            }
        }
        let assigned = Set(groups.flatMap { $0.map(\.id) })
        if groups.isEmpty { return [ResearchCluster(id: "unclassified", title: "Bez vizuální analýzy", items: items, confidence: "Náhledy nejsou dostupné")] }
        if !items.filter({ !assigned.contains($0.id) }).isEmpty {
            groups[0].append(contentsOf: items.filter { !assigned.contains($0.id) })
        }
        return groups.enumerated().sorted { $0.element.count > $1.element.count }.map { index, group in
            ResearchCluster(id: "cluster-\(index)", title: index == 0 ? "Dominantní směr" : "Vizuální větev \(index + 1)", items: group, confidence: "\(group.count) referencí")
        }
    }

    func suggestedRegions(for fileURL: URL) -> [CropRect] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(data: data, orientation: .up)
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first as? VNSaliencyImageObservation else { return [] }
        let regions = observation.salientObjects?.prefix(4).map { rect in
            CropRect(x: Double(rect.boundingBox.minX), y: Double(1 - rect.boundingBox.maxY), w: Double(rect.boundingBox.width), h: Double(rect.boundingBox.height))
        } ?? []
        return regions.filter { $0.w > 0.12 && $0.h > 0.12 }
    }

    private func featurePrints(for items: [MediaItem]) async -> [VNFeaturePrintObservation] {
        let references = Array(items.prefix(12))
        await preparePrints(for: references)
        return references.compactMap { cachedPrints[$0.thumbnailURL] }
    }

    /// Keep Vision observations actor-local; only downloaded Data crosses tasks.
    /// A rolling window bounds network requests and memory, and preserves item order.
    private func preparePrints(for items: [MediaItem], onProgress: @Sendable (Int, Int) async -> Void = { _, _ in }) async {
        if cachedPrints.count > 2000 { cachedPrints.removeAll() }
        let urls = Array(Set(items.map(\.thumbnailURL))).filter { cachedPrints[$0] == nil }
        var completed = items.count - urls.count
        await onProgress(completed, items.count)
        await withTaskGroup(of: (URL, Data?).self) { group in
            var pending = urls.makeIterator()
            func enqueue(_ url: URL) {
                group.addTask { [session] in
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 12
                    guard let (data, response) = try? await session.data(for: request),
                          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return (url, nil) }
                    return (url, data)
                }
            }
            for _ in 0..<6 { if let url = pending.next() { enqueue(url) } }
            while let (url, data) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                if let data, let print = featurePrint(data: data) { cachedPrints[url] = print }
                completed += 1
                await onProgress(completed, items.count)
                if let next = pending.next() { enqueue(next) }
            }
        }
    }

    private func featurePrint(data: Data) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(data: data, orientation: .up)
        guard (try? handler.perform([request])) != nil else { return nil }
        return request.results?.first as? VNFeaturePrintObservation
    }

    private func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var value: Float = 0
        return (try? a.computeDistance(&value, to: b)) != nil ? value : nil
    }

}
