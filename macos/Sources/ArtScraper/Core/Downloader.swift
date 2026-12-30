import Foundation

/// Stahování originálů. Řídí se položkou, ne tím, který režim je zrovna otevřený.
enum Downloader {
    /// Adresy od nejlepší: originál z CDN Pinterestu, pak to, co známe.
    static func candidates(for item: MediaItem) -> [URL] {
        let source = item.src
        guard source.host?.hasSuffix("pinimg.com") == true else { return [source] }
        let original = source.absoluteString.replacingOccurrences(of: #"/\d+x/"#, with: "/originals/", options: .regularExpression)
        var urls = [URL(string: original)]
        if original.hasSuffix(".jpg") { urls.append(URL(string: original.dropLast(4) + ".png")) }
        urls.append(source)
        var seen = Set<URL>()
        return urls.compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    static func fetch(_ item: MediaItem, into folder: URL, name: String? = nil) async throws -> URL {
        var lastStatus = 0
        for url in candidates(for: item) {
            try Task.checkCancellation()
            let (temporary, response) = try await URLSession.shared.download(from: url)
            lastStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(lastStatus), response.mimeType?.hasPrefix("text/") != true else {
                try? FileManager.default.removeItem(at: temporary)
                continue
            }
            let ext = fileExtension(mime: response.mimeType, url: url)
            let stem = name ?? "\(item.source == "google" ? "web" : "pinterest")_\(item.id.value.prefix(48))"
            let safe = String(stem.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
            var destination = folder.appending(path: "\(safe).\(ext)")
            var suffix = 2
            while FileManager.default.fileExists(atPath: destination.path) {
                destination = folder.appending(path: "\(safe)_\(suffix).\(ext)")
                suffix += 1
            }
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        }
        throw DownloadError.failed(lastStatus)
    }

    static func fileExtension(mime: String?, url: URL) -> String {
        switch mime {
        case "image/jpeg": "jpg"
        case "image/png": "png"
        case "image/gif": "gif"
        case "image/webp": "webp"
        default: url.pathExtension.isEmpty ? "jpg" : url.pathExtension.lowercased()
        }
    }
}

enum DownloadError: LocalizedError {
    case failed(Int)
    var errorDescription: String? { if case .failed(let status) = self { "Stažení selhalo (HTTP \(status))." } else { nil } }
}
