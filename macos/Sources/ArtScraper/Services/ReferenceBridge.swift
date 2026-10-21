import AppKit
import Foundation

enum ReferenceBridgeError: LocalizedError {
    case eagleUnavailable
    case noItems
    var errorDescription: String? {
        switch self { case .eagleUnavailable: "Eagle neběží. Otevřete Eagle a zkuste export znovu."; case .noItems: "Není co předat." }
    }
}

/// Přímé předání do Eagle Local API v2. Eagle synchronizační klient v tomto
/// workspace potvrzuje `/api/v2/item/add` a lokální `path`; proto nejdřív
/// stáhneme originály a do Eagle neposíláme křehký nebo neověřený URL endpoint.
struct EagleBridge {
    func send(_ items: [MediaItem], artist: String) async throws -> Int {
        guard !items.isEmpty else { throw ReferenceBridgeError.noItems }
        let endpoint = URL(string: "http://localhost:41595/api/v2/item/add")!
        let folder = FileManager.default.temporaryDirectory.appending(path: "ArtScraper-Eagle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var added = 0
        for (index, item) in items.enumerated() {
            let (temporary, response) = try await URLSession.shared.download(from: item.src)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { continue }
            let ext = item.src.pathExtension.isEmpty ? "jpg" : item.src.pathExtension
            let localFile = folder.appending(path: "reference-\(index + 1).\(ext)")
            try FileManager.default.moveItem(at: temporary, to: localFile)
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let tags = ["ArtScraper", artist.isEmpty ? nil : artist, item.domain, item.source].compactMap { $0 }
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "path": localFile.path,
                "name": item.displayTitle,
                "folders": [],
                "tags": tags,
                "annotation": "ArtScraper · \(item.sourceURL?.absoluteString ?? item.src.absoluteString)"
            ])
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw ReferenceBridgeError.eagleUnavailable }
            added += 1
        }
        return added
    }
}

/// PureRef nemá stabilní veřejné API pro vložení do existující plochy. Vytvoříme
/// přenosný balíček skutečných souborů a předáme je aplikaci přes NSWorkspace,
/// což PureRef otevře jako novou referenční plochu bez falešného proprietárního .pur souboru.
struct PureRefBridge {
    func open(_ files: [URL]) throws {
        guard !files.isEmpty else { throw ReferenceBridgeError.noItems }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.pureref.pureref")
                ?? NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: "/Applications/PureRef.app")) else {
            throw NSError(domain: "ArtScraper", code: 1, userInfo: [NSLocalizedDescriptionKey: "PureRef není nainstalovaný."])
        }
        NSWorkspace.shared.open(files, withApplicationAt: app, configuration: .init()) { _, _ in }
    }
}
