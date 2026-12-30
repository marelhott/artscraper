import Foundation
import ImageIO

/// Skutečné rozměry a velikost originálu z jeho hlavičky, bez stahování celého souboru.
enum ImageProbe {
    struct Info: Sendable, Equatable {
        var width: Int
        var height: Int
        var bytes: Int?
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    static func probe(_ item: MediaItem) async -> Info? {
        for url in Downloader.candidates(for: item) {
            var request = URLRequest(url: url)
            request.setValue("bytes=0-131071", forHTTPHeaderField: "Range")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else { continue }
            guard let size = dimensions(data) else { continue }
            let bytes = totalBytes(contentRange: http.value(forHTTPHeaderField: "Content-Range"))
                ?? (http.statusCode == 200 ? data.count : nil)
            return Info(width: size.width, height: size.height, bytes: bytes)
        }
        return nil
    }

    /// Stačí začátek souboru; otočení podle EXIF prohodí strany.
    static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, data as CFData, false)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (height, width) : (width, height)
    }

    static func totalBytes(contentRange: String?) -> Int? {
        contentRange?.split(separator: "/").last.flatMap { Int($0) }
    }
}
