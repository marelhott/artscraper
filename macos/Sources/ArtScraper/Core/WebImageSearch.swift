import CryptoKit
import Foundation

/// Google obrázky přes SerpAPI.
enum WebImageSearch {
    static func search(_ query: String, limit: Int, key: String, pages: Int = 2,
                       session: URLSession = .shared) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        var seen = Set<URL>()
        for page in 0..<pages where items.count < limit {
            var components = URLComponents(string: "https://serpapi.com/search.json")!
            components.queryItems = [
                URLQueryItem(name: "engine", value: "google_images"),
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "ijn", value: String(page)),
                URLQueryItem(name: "api_key", value: key),
            ]
            let (data, response) = try await session.data(from: components.url!)
            guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
                if items.isEmpty { throw WebSearchError.rejected((response as? HTTPURLResponse)?.statusCode ?? 0) }
                break
            }
            let found = try parse(data)
            if found.isEmpty { break }
            items += found.filter { seen.insert($0.src).inserted }
        }
        return Array(items.prefix(limit))
    }

    static func parse(_ data: Data) throws -> [MediaItem] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw WebSearchError.unreadable }
        let results = root["images_results"] as? [[String: Any]] ?? []
        return results.compactMap { result in
            guard let original = (result["original"] as? String).flatMap(URL.init(string:)),
                  original.scheme?.hasPrefix("http") == true else { return nil }
            let link = result["link"] as? String
            let resolution: [Int]? = if let w = result["original_width"] as? Int, let h = result["original_height"] as? Int { [w, h] } else { nil }
            let digest = SHA256.hash(data: Data(original.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            return MediaItem(
                id: FlexibleID(value: "web-\(digest)"),
                src: original,
                title: result["title"] as? String,
                source: "google",
                resolution: resolution,
                origin: link,
                domain: PinterestParsing.domain(link: link, fallback: nil),
                link: link,
                thumbnail: (result["thumbnail"] as? String).flatMap(URL.init(string:))
            )
        }
    }
}

enum WebSearchError: LocalizedError {
    case rejected(Int), unreadable
    var errorDescription: String? {
        switch self {
        case .rejected(let status): "SerpAPI odmítlo požadavek (HTTP \(status)). Zkontrolujte klíč a limit."
        case .unreadable: "SerpAPI vrátilo nečitelnou odpověď."
        }
    }
}
