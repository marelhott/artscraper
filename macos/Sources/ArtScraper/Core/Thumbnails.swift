import Foundation

/// Souběžné stažení náhledů s omezením; neúspěšné chybí ve výsledku.
enum Thumbnails {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    static func data(for url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    static func map<T: Sendable>(_ items: [MediaItem], concurrency: Int = 8,
                                 transform: @escaping @Sendable (Data) -> T?) async -> [URL: T] {
        var output: [URL: T] = [:]
        await withTaskGroup(of: (URL, T?).self) { group in
            var pending = Set(items.map(\.thumbnailURL)).makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let url = pending.next() else { return }
                group.addTask { (url, await data(for: url).flatMap(transform)) }
            }
            for _ in 0..<concurrency { enqueue() }
            while let (url, value) = await group.next() {
                if let value { output[url] = value }
                enqueue()
            }
        }
        return output
    }
}
