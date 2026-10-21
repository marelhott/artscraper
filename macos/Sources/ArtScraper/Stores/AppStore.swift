import AppKit
import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

@MainActor @Observable
final class AppStore {
    var mode: SearchMode = .artist
    var artistName = ""
    var pinterestURL = ""
    var selectedStyles: Set<String> = []
    var resultLimit = 500
    var minimumWidth = 0
    var minimumHeight = 0
    var minimumMegapixels = 0.0
    var includeKeywords = ""
    var excludeKeywords = ""
    var usePinterest = true
    var useGoogle = false
    var deduplicate = true
    var relevanceStrictness = 65 {
        didSet { UserDefaults.standard.set(relevanceStrictness, forKey: "relevanceStrictness") }
    }
    var excludeAI = true
    var highResolutionOnly = false {
        didSet { applyResolutionFilter() }
    }
    var outputDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appending(path: "ArtScraper").path
    var results: [MediaItem] = []
    var selectedIDs: Set<FlexibleID> = Set<FlexibleID>()
    var logs: [String] = []
    var isSearching = false
    var isDownloading = false
    var progress: Double = 0
    var statusText = "Připraveno"
    var errorMessage: String?
    var isLoggedIn = false
    var selectedPreview: MediaItem?
    var displayMode: ResultsDisplayMode = .grid {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "resultsDisplayMode") }
    }
    var gridItemSize: Double = 210 {
        didSet { UserDefaults.standard.set(gridItemSize, forKey: "gridItemSize") }
    }
    var visualCombinationMode: VisualCombinationMode = .any
    var steeringPositiveIDs: Set<FlexibleID> = []
    var steeringNegativeIDs: Set<FlexibleID> = []
    var canonIDs: Set<FlexibleID> = []
    var clusters: [ResearchCluster] = []
    var suggestedRegions: [CropRect] = []
    var selectedInspection: MediaItem?
    private var visualHistory: [(mode: SearchMode, artist: String, url: String, images: [URL], results: [MediaItem])] = []
    private var allResults: [MediaItem] = []

    // Visual search (.visual mode) — port principu z eagle clonu (PixelFinder):
    // multipart PUT na Pinterest v3 visual_search/extension/image/.
    var visualImages: [URL] = []
    var useVisualCrop = false
    var visualCrop: CropRect = .full
    /// Pin cache pro visual mód — download podle id potřebuje původní PinterestPin,
    /// MediaItem ho neobsahuje. Mapa id → pin.
    private var visualPinCache: [String: PinterestPin] = [:]

    let styles = ["paintings", "drawings", "illustrations", "portraits", "sketches", "sculptures", "prints"]
    private let backend = BackendService()
    private let process = BackendProcess()
    private let logger = Logger(subsystem: "cz.mulenmara.ArtScraper", category: "AppStore")
    private var previewJobID: String?
    private var searchTask: Task<Void, Never>?
    private var isBackendSearching = false
    var canStopSearch: Bool { isBackendSearching && previewJobID != nil }
    /// Pinterest visual-search auth store (nezávislý na backend session — vlastní WKWebView login).
    private let visualAuth = PinterestAuthStore.shared
    private let visualClient = PinterestVisualClient.shared
    private let eagleBridge = EagleBridge()

    var canSearch: Bool {
        guard !isSearching else { return false }
        switch mode {
        case .artist:
            return !artistName.trimmingCharacters(in: .whitespaces).isEmpty && (usePinterest || useGoogle)
        case .scrape:
            return !pinterestURL.trimmingCharacters(in: .whitespaces).isEmpty && (usePinterest || useGoogle)
        case .visual:
            return !visualImages.isEmpty
        }
    }

    init() {
        if let rawMode = UserDefaults.standard.string(forKey: "resultsDisplayMode"),
           let savedMode = ResultsDisplayMode(rawValue: rawMode) {
            displayMode = savedMode
        }
        let savedSize = UserDefaults.standard.double(forKey: "gridItemSize")
        if savedSize >= 140 { gridItemSize = savedSize }
        if UserDefaults.standard.object(forKey: "relevanceStrictness") != nil {
            relevanceStrictness = UserDefaults.standard.integer(forKey: "relevanceStrictness")
        }
        Task { await bootstrap() }
    }

    func bootstrap() async {
        do {
            if !(await backend.isReady()) {
                try process.start()
                try await backend.waitUntilReady()
            }
            isLoggedIn = try await backend.loginStatus().loggedIn
            statusText = "Připraveno"
        } catch { present(error) }
    }

    func startSearch() {
        guard canSearch else { return }
        if mode == .visual {
            Task { await runVisualSearch() }
        } else {
            searchTask = Task { await search() }
        }
    }

    /// Visual search — port principu z eagle clonu (PixelFinder).
    /// Více obrázků → souběžný visual search pro každý přes TaskGroup, sloučení + dedup.
    @MainActor
    func runVisualSearch(recordHistory: Bool = true) async {
        if recordHistory { rememberCurrentResearch() }
        isSearching = true
        results = []; allResults = []; selectedIDs = []; logs = []; progress = 0
        visualPinCache = [:]
        statusText = "Přihlašuji se do Pinterestu…"

        // 1) Zajistit login (otevře login sheet pokud třeba, čeká na dokončení).
        await visualAuth.ensureLoggedIn()
        guard visualAuth.isLoggedIn else {
            statusText = "Pinterest login zrušen"
            isSearching = false
            return
        }

        let crop = useVisualCrop ? visualCrop : .full
        let total = visualImages.count
        var done = 0
        statusText = "Hledám vizuálně (0/\(total))…"

        // 2) Souběžný visual search pro každý obrázek.
        let merged = await withTaskGroup(of: [PinterestPin].self, returning: [PinterestPin].self) { [visualClient] group in
            for url in visualImages {
                group.addTask {
                    do {
                        let (pins, _) = try await visualClient.visualSearch(imageURL: url, crop: crop)
                        return pins
                    } catch PinterestError.unauthorized {
                        // Signál — handler výše otevře login.
                        return []
                    } catch {
                        return []
                    }
                }
            }
            var all: [PinterestPin] = []
            for await batch in group {
                done += 1
                progress = Double(done) / Double(total)
                statusText = "Hledám vizuálně (\(done)/\(total))…"
                all.append(contentsOf: batch)
            }
            return all
        }

        // 3) Dedup podle Pinterest pin id a src URL.
        var seen = Set<String>()
        var unique: [PinterestPin] = []
        for pin in merged {
            let key = pin.id + "|" + pin.imageMediumURL.absoluteString
            if seen.insert(key).inserted { unique.append(pin) }
        }

        // 4) Vizuální re-ranking — seřadit piny podle skutečné vizuální podobnosti
        //    k dotazovacím obrázkům (Vision featureprint) a zahodit nepodobné.
        //    Řeší „doporučovací šum": Pinterest míchá relevantní piny s nerelevantními.
        statusText = "Hodnotím vizuální podobnost (\(unique.count) pinů)…"
        let queryData = visualImages.compactMap { try? Data(contentsOf: $0) }
        let ranked = await VisualReRanker.shared.rerank(pins: unique, queries: queryData, strategy: visualCombinationMode)
        let rankedPins = ranked.map { $0.pin }

        // 5) Normalizace PinterestPin → MediaItem (napojení na stávající grid/select/download).
        //    matchScore = vizuální distance z re-rankeru (nižší = podobnější).
        for pin in rankedPins { visualPinCache[pin.id] = pin }
        let items = ranked.enumerated().map { (i, entry) in
            MediaItem(
                id: FlexibleID(value: entry.pin.id),
                src: entry.pin.imageMediumURL,
                alt: "Pinterest visual search",
                title: nil,
                source: "pinterest-visual",
                resolution: [entry.pin.width, entry.pin.height],
                matchScore: Double(entry.distance)
            )
        }
        setSearchResults(items)
        steeringPositiveIDs = []; steeringNegativeIDs = []; canonIDs = []; clusters = []
        progress = 1
        statusText = resultStatusText

        // Pokud nedošlo k žádným výsledkům a session je neplatná → otevřít login.
        if results.isEmpty && !visualAuth.isLoggedIn {
            visualAuth.isLoginSheetPresented = true
        }
        isSearching = false
    }

    func stopSearch() {
        guard let jobID = previewJobID, isBackendSearching else { return }
        searchTask?.cancel()
        Task {
            do { try await backend.stop(jobID: jobID) }
            catch { logs.append("Zastavení backendu selhalo: \(error.localizedDescription)") }
        }
    }

    func search() async {
        isBackendSearching = true
        defer { isBackendSearching = false }
        rememberCurrentResearch()
        isSearching = true
        results = []; allResults = []; selectedIDs = []; logs = []; progress = 0
        previewJobID = nil
        statusText = "Hledám…"
        let request = SearchRequest(
            mode: mode.rawValue,
            name: mode == .artist ? artistName : nil,
            query: mode == .scrape ? pinterestURL : nil,
            chips: Array(selectedStyles).sorted(), count: resultLimit,
            minW: minimumWidth, minH: minimumHeight, minMp: minimumMegapixels,
            sources: [usePinterest ? "pinterest" : nil, useGoogle ? "google" : nil].compactMap { $0 },
            dedup: deduplicate, relevanceStrictness: relevanceStrictness, excludeAi: excludeAI,
            kwInclude: includeKeywords, kwExclude: excludeKeywords
        )
        do {
            let jobID = try await backend.startPreview(request)
            previewJobID = jobID
            if Task.isCancelled {
                try? await backend.stop(jobID: jobID)
                throw CancellationError()
            }
            let eventTask = Task {
                do {
                    for try await event in await backend.events(path: "api/preview/stream/\(jobID)") {
                        try Task.checkCancellation()
                        if let text = event.text { logs.append(text); statusText = text }
                        if let pct = event.pct { progress = min(0.95, Double(pct) / 100) }
                        if let found = event.found { statusText = "Nalezeno \(found) kandidátů · ověřuji relevanci…" }
                    }
                } catch is CancellationError { }
                catch { logs.append("Průběžné spojení přerušeno; čekám na konečný výsledek.") }
            }
            defer { eventTask.cancel() }
            let final = try await backend.waitForPreviewResult(jobID: jobID, timeout: .seconds(300))
            try Task.checkCancellation()
            setSearchResults(final.images)
            steeringPositiveIDs = []; steeringNegativeIDs = []; canonIDs = []; clusters = []
            progress = 1
            statusText = resultStatusText
        } catch is CancellationError {
            statusText = "Hledání zastaveno"
            logs.append(statusText)
        } catch { present(error) }
        isSearching = false
    }

    func downloadSelected() {
        guard !selectedIDs.isEmpty else { return }
        if mode == .visual {
            Task { await downloadVisualSelected() }
            return
        }
        guard let previewJobID else { return }
        Task {
            isDownloading = true; statusText = "Stahuji…"
            do {
                let request = DownloadRequest(previewJobId: previewJobID, selectedIds: selectedIDs.map(\.description), output: outputDirectory)
                let jobID = try await backend.startDownload(request)
                for try await event in await backend.events(path: "api/download/stream/\(jobID)") {
                    if let text = event.text { logs.append(text); statusText = text }
                    if event.type == "done" {
                        statusText = event.status == "done" ? "Staženo do \(outputDirectory)" : "Stahování selhalo"
                    }
                }
            } catch { present(error) }
            isDownloading = false
        }
    }

    /// Stahování vybraných visual-search výsledků — přes PinterestVisualClient
    /// přímo do outputDirectory (resolve originálu přes /originals/).
    @MainActor
    func downloadVisualSelected() async {
        isDownloading = true; statusText = "Stahuji…"
        let folder = URL(fileURLWithPath: outputDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            present(error); isDownloading = false; return
        }
        let selected = selectedIDs.map(\.description)
        var downloaded = 0
        for id in selected {
            guard let pin = visualPinCache[id] else { continue }
            do {
                let dest = try await visualClient.downloadToFolder(pin, folder: folder)
                downloaded += 1
                statusText = "Staženo \(downloaded)/\(selected.count)…"
                logs.append("✓ \(dest.lastPathComponent)")
            } catch {
                logs.append("✗ pin \(id): \(error.localizedDescription)")
            }
        }
        statusText = downloaded > 0 ? "Staženo \(downloaded) do \(outputDirectory)" : "Stahování selhalo"
        isDownloading = false
    }

    func chooseOutputDirectory() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { outputDirectory = url.path }
    }

    // MARK: - Visual search: správa vstupních obrázků

    /// Otevře file picker pro výběr jednoho i více obrázků.
    func addVisualImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            for url in panel.urls where !visualImages.contains(url) {
                visualImages.append(url)
            }
        }
    }

    /// Přidá obrázky z drag&drop (URL).
    func addVisualImageURLs(_ urls: [URL]) {
        let imgExt = Set(["jpg", "jpeg", "png", "gif", "webp", "heic", "bmp", "tiff"])
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard imgExt.contains(ext) else { continue }
            if !visualImages.contains(url) { visualImages.append(url) }
        }
    }

    func removeVisualImage(_ url: URL) { visualImages.removeAll { $0 == url } }
    func clearVisualImages() { visualImages.removeAll() }

    func toggle(_ item: MediaItem) { if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) } }

    /// Odstraní pin, jehož obrázek se nepodařilo načíst (mrtvé URL) — šedé
    /// placeholder karty v gridu nemají pro výběr žádnou hodnotu.
    func discardUnloadable(_ id: FlexibleID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            results.removeAll { $0.id == id }
            selectedIDs.remove(id)
        }
    }
    func selectAll() { selectedIDs = Set(results.map(\.id)) }
    func deselectAll() { selectedIDs.removeAll() }
    func revealOutput() { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: outputDirectory) }

    // MARK: - Research controls (session only)

    func togglePositiveSteering(_ item: MediaItem) {
        if steeringPositiveIDs.contains(item.id) { steeringPositiveIDs.remove(item.id) }
        else { steeringPositiveIDs.insert(item.id); steeringNegativeIDs.remove(item.id) }
    }

    func toggleNegativeSteering(_ item: MediaItem) {
        if steeringNegativeIDs.contains(item.id) { steeringNegativeIDs.remove(item.id) }
        else { steeringNegativeIDs.insert(item.id); steeringPositiveIDs.remove(item.id) }
    }

    func toggleCanon(_ item: MediaItem) {
        if canonIDs.contains(item.id) { canonIDs.remove(item.id) }
        else { canonIDs.insert(item.id) }
    }

    func applyVisualSteering() {
        let positives = results.filter { steeringPositiveIDs.contains($0.id) || canonIDs.contains($0.id) }
        let negatives = results.filter { steeringNegativeIDs.contains($0.id) }
        guard !positives.isEmpty else { statusText = "Vyberte alespoň jednu pozitivní referenci"; return }
        Task {
            isSearching = true; statusText = "Přerovnávám podle vašeho směru…"
            results = await ResearchVisionService.shared.rerank(results, positive: positives, negative: negatives, strictIntersection: visualCombinationMode == .intersection) { done, total in
                await MainActor.run {
                    self.progress = Double(done) / Double(max(1, total))
                    self.statusText = "Přerovnávám: \(done)/\(total)"
                }
            }
            statusText = "Směr aplikován · +\(positives.count) / −\(negatives.count)"
            isSearching = false
        }
    }

    func buildAtlas() {
        Task {
            isSearching = true; statusText = "Mapuji vizuální větve…"
            clusters = await ResearchVisionService.shared.clusters(for: results) { done, total in
                await MainActor.run {
                    self.progress = Double(done) / Double(max(1, total))
                    self.statusText = "Atlas: \(done)/\(total) náhledů"
                }
            }
            displayMode = .atlas
            statusText = "Atlas: \(clusters.count) vizuálních větví"
            isSearching = false
        }
    }

    func suggestRegionsForVisualSearch() {
        guard let first = visualImages.first else { return }
        Task {
            statusText = "Hledám významné oblasti…"
            suggestedRegions = await ResearchVisionService.shared.suggestedRegions(for: first)
            if let firstSuggestion = suggestedRegions.first { visualCrop = firstSuggestion; useVisualCrop = true }
            statusText = suggestedRegions.isEmpty ? "Nenašel jsem výraznou oblast" : "Navrženy \(suggestedRegions.count) oblasti"
        }
    }

    func pivotVisualSearch(from item: MediaItem) {
        Task {
            statusText = "Připravuji vizuální stopu…"
            do {
                let (temporary, response) = try await URLSession.shared.download(from: item.src)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                let target = FileManager.default.temporaryDirectory.appending(path: "ArtScraper-pivot-\(UUID().uuidString).jpg")
                try FileManager.default.moveItem(at: temporary, to: target)
                rememberCurrentResearch()
                mode = .visual; visualImages = [target]; useVisualCrop = false; suggestedRegions = []
                statusText = "Vizuální stopa připravena"
                await runVisualSearch(recordHistory: false)
            } catch { present(error) }
        }
    }

    func goBackInResearch() {
        guard let snapshot = visualHistory.popLast() else { return }
        mode = snapshot.mode; artistName = snapshot.artist; pinterestURL = snapshot.url; visualImages = snapshot.images
        setSearchResults(snapshot.results)
        statusText = "Vráceno v rámci relace"
    }

    func provenance(for item: MediaItem) -> ProvenanceGrade {
        let value = (item.domain ?? item.sourceURL?.host ?? "").lowercased()
        let primary = ["museum", "moma.org", "tate.org.uk", "metmuseum.org", "nga.gov", "artic.edu", "wikimedia.org", "google.com"]
        let repost = ["pinterest", "instagram", "tumblr", "facebook", "twitter", "x.com"]
        if primary.contains(where: { value.contains($0) }) { return .primary }
        if repost.contains(where: { value.contains($0) }) { return .repost }
        return .unknown
    }

    func sendSelectedToEagle() {
        let items = results.filter { selectedIDs.contains($0.id) }
        Task {
            isDownloading = true; statusText = "Předávám do Eagle…"
            do { let count = try await eagleBridge.send(items, artist: artistName); statusText = "Předáno do Eagle: \(count)" }
            catch { present(error) }
            isDownloading = false
        }
    }

    func sendSelectedToPureRef() {
        let items = results.filter { selectedIDs.contains($0.id) }
        Task {
            isDownloading = true; statusText = "Připravuji PureRef plochu…"
            do {
                let folder = URL(fileURLWithPath: outputDirectory).appending(path: "PureRef-\(Int(Date().timeIntervalSince1970))")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var files: [URL] = []
                for (index, item) in items.enumerated() {
                    let (temp, _) = try await URLSession.shared.download(from: item.src)
                    let ext = item.src.pathExtension.isEmpty ? "jpg" : item.src.pathExtension
                    let output = folder.appending(path: "reference-\(index + 1).\(ext)")
                    try FileManager.default.moveItem(at: temp, to: output); files.append(output)
                }
                try PureRefBridge().open(files)
                statusText = "Otevřeno v PureRef: \(files.count)"
            } catch { present(error) }
            isDownloading = false
        }
    }

    func openSource(_ item: MediaItem) { if let url = item.sourceURL { NSWorkspace.shared.open(url) } }

    private func rememberCurrentResearch() {
        guard !results.isEmpty else { return }
        visualHistory.append((mode, artistName, pinterestURL, visualImages, results))
        if visualHistory.count > 8 { visualHistory.removeFirst() }
    }

    private var resultStatusText: String {
        highResolutionOnly ? "Vysoké rozlišení: \(results.count) z \(allResults.count)" : "\(allResults.count) výsledků"
    }

    private func setSearchResults(_ items: [MediaItem]) {
        allResults = items
        selectedIDs = []
        applyResolutionFilter()
    }

    private func applyResolutionFilter() {
        guard highResolutionOnly else {
            results = allResults
            return
        }
        let ranked = allResults
            .filter { ($0.resolution?.count ?? 0) >= 2 }
            .sorted {
                (($0.resolution?[0] ?? 0) * ($0.resolution?[1] ?? 0)) > (($1.resolution?[0] ?? 0) * ($1.resolution?[1] ?? 0))
            }
        guard !ranked.isEmpty else {
            results = []
            return
        }
        let preferredCount = min(ranked.count, max(12, Int((Double(ranked.count) * 0.30).rounded(.up))))
        results = Array(ranked.prefix(preferredCount))
        selectedIDs.formIntersection(Set(results.map(\.id)))
        if !isSearching { statusText = resultStatusText }
    }

    private func merge(_ newItems: [MediaItem]) {
        let known = Set(allResults.map(\.src))
        allResults.append(contentsOf: newItems.filter { !known.contains($0.src) })
        applyResolutionFilter()
    }
    private func present(_ error: Error) { errorMessage = error.localizedDescription; statusText = "Chyba"; logger.error("\(error.localizedDescription, privacy: .public)") }
}
