import AppKit
import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

enum ResultOrigin: String, CaseIterable, Identifiable {
    case all, found, similar

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "Vše"
        case .found: "Nalezené"
        case .similar: "Podobné"
        }
    }
}

@MainActor @Observable
final class AppStore {
    // Hledání podle jména nebo textu
    var mode: SearchMode = .text { didSet { save(mode.rawValue, "mode") } }
    var query = "" { didSet { save(query, "query") } }
    var isArtist = true { didSet { save(isArtist, "isArtist") } }
    var selectedStyles: Set<String> = [] { didSet { save(Array(selectedStyles), "styles") } }
    var usePinterest = true { didSet { save(usePinterest, "usePinterest") } }
    var useGoogle = false { didSet { save(useGoogle, "useGoogle") } }
    var deduplicate = true { didSet { save(deduplicate, "deduplicate") } }
    var excludeAI = true { didSet { save(excludeAI, "excludeAI") } }
    var includeKeywords = "" { didSet { save(includeKeywords, "includeKeywords") } }
    var excludeKeywords = "" { didSet { save(excludeKeywords, "excludeKeywords") } }
    var resultLimit = 500 { didSet { save(resultLimit, "resultLimit") } }

    // Hledání podle obrázku
    var references: [VisualReference] = []
    var activeReferenceID: URL?
    var suggestedRegions: [CropRect] = []
    var visualCombinationMode: VisualCombinationMode = .any
    /// 0 = jen velmi blízké, 1 = volnější.
    var looseness = 0.6 { didSet { save(looseness, "looseness") } }

    // Výsledky
    private(set) var allResults: [MediaItem] = [] { didSet { refreshResults() } }
    private(set) var results: [MediaItem] = []
    var evidenceFilter: EvidenceFilter = .all { didSet { save(evidenceFilter.rawValue, "evidenceFilter"); refreshResults() } }
    var originFilter: ResultOrigin = .all { didSet { refreshResults() } }
    var quality = QualityFilter() { didSet { if quality != oldValue { saveQuality(); refreshResults() } } }
    /// Skryté asistentem, s důvodem.
    private(set) var hidden: [FlexibleID: String] = [:] { didSet { refreshResults() } }
    /// Stálé číslo obrazu pro rozhovor s asistentem.
    private var numbers: [FlexibleID: Int] = [:]
    /// Co už asistent viděl.
    var seenByAssistant: Set<FlexibleID> = []
    /// Hledání spustil asistent, takže ho jeho Stop smí zrušit.
    var assistantStartedSearch = false
    /// Kolik originálů ještě čeká na zjištění rozměrů.
    private(set) var checkingSizes = 0
    private var probeTask: Task<Void, Never>?
    var selectedIDs: Set<FlexibleID> = []
    var logs: [String] = []
    var warnings: [String] = []
    var isSearching = false
    var isDownloading = false
    var progress: Double = 0
    var statusText = "Připraveno"
    var errorMessage: String?
    var selectedPreview: MediaItem?
    var selectedInspection: MediaItem?
    var outputDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appending(path: "ArtScraper").path {
        didSet { save(outputDirectory, "outputDirectory") }
    }
    var serpKey = ""
    var displayMode: ResultsDisplayMode = .grid { didSet { save(displayMode.rawValue, "resultsDisplayMode") } }
    var gridItemSize: Double = 210 { didSet { save(gridItemSize, "gridItemSize") } }

    var steeringPositiveIDs: Set<FlexibleID> = []
    var steeringNegativeIDs: Set<FlexibleID> = []
    var canonIDs: Set<FlexibleID> = []
    var clusters: [ResearchCluster] = []

    private struct Snapshot {
        let mode: SearchMode
        let query: String
        let references: [VisualReference]
        let results: [MediaItem]
        let selected: Set<FlexibleID>
    }
    private var history: [Snapshot] = []
    private var searchTask: Task<Void, Never>?
    /// Číslo běhu; opožděný výsledek zrušeného hledání se zahodí.
    private(set) var generation = 0

    let styles = ["paintings", "drawings", "illustrations", "portraits", "sketches", "sculptures", "prints"]
    private let eagleBridge = EagleBridge()
    private let logger = Logger(subsystem: "cz.mulenmara.ArtScraper", category: "AppStore")
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
        serpKey = defaults === UserDefaults.standard ? Keychain.read(.serp) : ""
    }

    // MARK: - Odvozené

    var canSearch: Bool {
        guard !isSearching else { return false }
        switch mode {
        case .text: return !query.trimmingCharacters(in: .whitespaces).isEmpty && (usePinterest || useGoogle)
        case .image: return !references.isEmpty
        }
    }
    var canStopSearch: Bool { searchTask != nil && isSearching }
    var canGoBack: Bool { !history.isEmpty }
    var hasEvidence: Bool { allResults.contains { $0.evidence != nil } }
    var hasSimilar: Bool { allResults.contains(where: \.isSimilar) }
    var activeReference: VisualReference? {
        references.first { $0.id == activeReferenceID } ?? references.first
    }
    private var maxDistance: Float { Float(0.95 + looseness * 0.45) }

    private var filters: ResultFilters {
        ResultFilters(
            include: ResultFilters.terms(includeKeywords), exclude: ResultFilters.terms(excludeKeywords),
            excludeAI: excludeAI)
    }

    // MARK: - Hledání

    func startSearch() {
        guard canSearch else { return }
        switch mode {
        case .text: searchByText()
        case .image: searchByImage()
        }
    }

    func stopSearch() {
        searchTask?.cancel()
        searchTask = nil
        stopProbing()
        generation += 1
        isSearching = false
        statusText = "Hledání zastaveno"
        logs.append(statusText)
    }

    private func searchByText() {
        let request = TextSearchRequest(
            text: query, isArtist: isArtist, styles: selectedStyles.sorted(), limit: resultLimit,
            usePinterest: usePinterest, useWeb: useGoogle, webKey: serpKey,
            deduplicate: deduplicate, filters: filters)
        run(keepResults: false) { report in
            try await TextSearch.run(request, report: report)
        }
    }

    private func searchByImage() {
        let queries = references.compactMap { reference in
            (try? Data(contentsOf: reference.url)).flatMap { ImageTools.queryJPEG($0, crop: reference.crop) }
        }
        guard queries.count == references.count else {
            errorMessage = "Některý z obrázků nejde načíst. Odeberte ho a přidejte znovu."
            return
        }
        let request = ImageSearchRequest(
            queries: queries, limit: resultLimit, combination: visualCombinationMode,
            maxDistance: maxDistance, filters: filters)
        run(keepResults: false) { report in
            try await ImageSearch.run(request, report: report)
        }
    }

    /// Vybrané obrazy použije jako předlohy a nálezy přidá; autorství tím nedokládá.
    func findSimilarToSelected() {
        let seeds = Array(allResults.filter { selectedIDs.contains($0.id) }.prefix(8))
        guard !seeds.isEmpty, !isSearching else { return }
        let limit = resultLimit, combination = visualCombinationMode, distance = maxDistance, filters = filters
        run(keepResults: true) { report in
            let thumbnails = await Thumbnails.map(seeds) { data in
                ImageTools.queryJPEG(data, crop: .full)
            }
            // Náhled 236 px na dotaz stačí málo; vezmeme větší variantu, pokud je.
            var queries: [Data] = []
            for seed in seeds {
                if let large = await Thumbnails.data(for: seed.previewURL), let jpeg = ImageTools.queryJPEG(large, crop: .full) {
                    queries.append(jpeg)
                } else if let small = thumbnails[seed.thumbnailURL] {
                    queries.append(small)
                }
            }
            guard !queries.isEmpty else { throw PinterestError.network("vybrané obrázky nejde stáhnout") }
            return try await ImageSearch.run(
                ImageSearchRequest(queries: queries, limit: limit, combination: combination, maxDistance: distance, filters: filters),
                report: report)
        }
    }

    private func run(keepResults: Bool, _ operation: @escaping @Sendable (TextSearch.Report) async throws -> SearchOutcome) {
        remember()
        stopProbing()
        generation += 1
        let current = generation
        isSearching = true
        progress = 0
        warnings = []
        logs = []
        statusText = "Hledám…"
        if !keepResults {
            allResults = []
            selectedIDs = []
            hidden = [:]
            resetResearch()
            originFilter = .all
            // Atlas pro nové výsledky ještě neexistuje; ukázat je rovnou.
            if displayMode == .atlas { displayMode = .grid }
        }

        searchTask = Task {
            do {
                await PinterestClient.shared.useAccount(cookieHeader: PinterestAuthStore.shared.cookieHeader())
                let outcome = try await operation { [weak self] update in
                    await self?.apply(update, run: current)
                }
                try Task.checkCancellation()
                guard current == generation else { return }
                if keepResults { addSimilar(outcome.items) } else { allResults = outcome.items }
                warnings = outcome.warnings
                logs += outcome.warnings
                progress = 1
                if !keepResults { statusText = countText }
                probeSizes()
            } catch is CancellationError {
                return
            } catch {
                guard current == generation else { return }
                present(error)
            }
            isSearching = false
            searchTask = nil
        }
    }

    private func apply(_ update: SearchProgress, run: Int) {
        guard run == generation else { return }
        progress = update.fraction
        statusText = update.message
        logs.append(update.message)
    }

    private func addSimilar(_ items: [MediaItem]) {
        var known = Set(allResults.map(\.src))
        let knownIDs = Set(allResults.map(\.id))
        let added = items.filter { !knownIDs.contains($0.id) && known.insert($0.src).inserted }.map { item in
            var copy = item
            copy.isSimilar = true
            return copy
        }
        allResults += added
        selectedIDs = []
        originFilter = added.isEmpty ? .all : .similar
        statusText = added.isEmpty ? "Nic nového podobného" : "Přidáno \(added.count) podobných"
    }

    // MARK: - Skutečné rozměry

    private func stopProbing() {
        probeTask?.cancel()
        probeTask = nil
        checkingSizes = 0
    }

    private func probeSizes() {
        stopProbing()
        let pending = allResults.filter { $0.fileBytes == nil }
        guard !pending.isEmpty else { return }
        checkingSizes = pending.count
        probeTask = Task {
            var found: [FlexibleID: ImageProbe.Info] = [:]
            var done = 0
            await withTaskGroup(of: (FlexibleID, ImageProbe.Info?).self) { group in
                var iterator = pending.makeIterator()
                func enqueue() {
                    guard !Task.isCancelled, let item = iterator.next() else { return }
                    group.addTask { (item.id, await ImageProbe.probe(item)) }
                }
                for _ in 0..<8 { enqueue() }
                while let (id, info) = await group.next() {
                    if Task.isCancelled { break }
                    done += 1
                    found[id] = info
                    enqueue()
                    // Po dávkách, ať se mřížka nepřekresluje po každém obrázku.
                    if done % 40 == 0 || done == pending.count {
                        checkingSizes = pending.count - done
                        applySizes(found)
                        found = [:]
                    }
                }
                group.cancelAll()
            }
        }
    }

    private func applySizes(_ found: [FlexibleID: ImageProbe.Info]) {
        var updated = allResults
        for index in updated.indices {
            guard let info = found[updated[index].id] else { continue }
            updated[index].resolution = [info.width, info.height]
            updated[index].fileBytes = info.bytes
            updated[index].sizeVerified = true
        }
        allResults = updated
    }

    // MARK: - Asistent

    /// Jen pro testy: naplní výsledky bez hledání.
    func loadForTesting(_ items: [MediaItem]) { allResults = items }

    func waitForSearch() async { await searchTask?.value }

    func number(for id: FlexibleID) -> Int {
        if let known = numbers[id] { return known }
        numbers[id] = numbers.count + 1
        return numbers.count
    }

    func id(for number: Int) -> FlexibleID? { numbers.first { $0.value == number }?.key }

    func hide(_ ids: [FlexibleID], reason: String) {
        var updated = hidden
        for id in ids { updated[id] = reason }
        hidden = updated
    }

    func showHidden() { hidden = [:] }

    // MARK: - Zobrazení výsledků

    private func refreshResults() {
        var items = allResults
        switch originFilter {
        case .all: break
        case .found: items = items.filter { !$0.isSimilar }
        case .similar: items = items.filter(\.isSimilar)
        }
        if evidenceFilter != .all {
            // Podobné nemají doložení, filtr doložení se jich netýká.
            items = items.filter { $0.isSimilar || ($0.evidence ?? .confirmed) >= evidenceFilter.minimum }
        }
        if !hidden.isEmpty { items = items.filter { hidden[$0.id] == nil } }
        items = quality.apply(items, checking: checkingSizes > 0)
        results = items
        selectedIDs.formIntersection(Set(items.map(\.id)))
    }

    var countText: String {
        results.count == allResults.count ? "\(results.count) výsledků" : "\(results.count) z \(allResults.count) výsledků"
    }

    // MARK: - Historie

    private func remember() {
        guard !allResults.isEmpty else { return }
        history.append(Snapshot(mode: mode, query: query, references: references, results: allResults, selected: selectedIDs))
        if history.count > 8 { history.removeFirst() }
    }

    func goBackInResearch() {
        guard let snapshot = history.popLast() else { return }
        if isSearching { stopSearch() }
        mode = snapshot.mode
        query = snapshot.query
        references = snapshot.references
        originFilter = .all
        hidden = [:]
        allResults = snapshot.results
        selectedIDs = snapshot.selected.intersection(Set(results.map(\.id)))
        warnings = []
        resetResearch()
        statusText = countText
        probeSizes()
    }

    private func resetResearch() {
        steeringPositiveIDs = []
        steeringNegativeIDs = []
        canonIDs = []
        clusters = []
    }

    // MARK: - Výběr

    func toggle(_ item: MediaItem) {
        if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
    }
    func selectAll() { selectedIDs = Set(results.map(\.id)) }
    func deselectAll() { selectedIDs.removeAll() }

    /// Obrázek, který se nepodařilo načíst, odstraní natrvalo (nevrátí se přepnutím filtru).
    func discardUnloadable(_ id: FlexibleID) {
        Task { @MainActor in
            allResults.removeAll { $0.id == id }
        }
    }

    // MARK: - Stahování a export

    private var selectedItems: [MediaItem] { results.filter { selectedIDs.contains($0.id) } }

    func downloadSelected() {
        let items = selectedItems
        guard !items.isEmpty, !isDownloading else { return }
        let folder = URL(fileURLWithPath: outputDirectory)
        isDownloading = true
        Task {
            defer { isDownloading = false }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                present(error)
                return
            }
            var downloaded = 0
            var failed = 0
            for item in items {
                statusText = "Stahuji \(downloaded + failed + 1) z \(items.count)…"
                do {
                    let file = try await Downloader.fetch(item, into: folder)
                    downloaded += 1
                    logs.append("✓ \(file.lastPathComponent)")
                } catch {
                    failed += 1
                    logs.append("✗ \(item.displayTitle): \(error.localizedDescription)")
                }
            }
            statusText = failed == 0 ? "Staženo \(downloaded) do \(folder.lastPathComponent)" : "Staženo \(downloaded), selhalo \(failed)"
        }
    }

    func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { outputDirectory = url.path }
    }

    func revealOutput() { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: outputDirectory) }

    func sendSelectedToEagle() {
        let items = selectedItems
        let artist = mode == .text && isArtist ? query : ""
        Task {
            isDownloading = true
            statusText = "Předávám do Eagle…"
            do { statusText = "Předáno do Eagle: \(try await eagleBridge.send(items, artist: artist))" }
            catch { present(error) }
            isDownloading = false
        }
    }

    func sendSelectedToPureRef() {
        let items = selectedItems
        Task {
            isDownloading = true
            statusText = "Připravuji PureRef plochu…"
            do {
                let folder = URL(fileURLWithPath: outputDirectory).appending(path: "PureRef-\(Int(Date().timeIntervalSince1970))")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var files: [URL] = []
                for (index, item) in items.enumerated() {
                    files.append(try await Downloader.fetch(item, into: folder, name: "reference-\(index + 1)"))
                }
                try PureRefBridge().open(files)
                statusText = "Otevřeno v PureRef: \(files.count)"
            } catch { present(error) }
            isDownloading = false
        }
    }

    func openSource(_ item: MediaItem) { if let url = item.sourceURL { NSWorkspace.shared.open(url) } }

    // MARK: - Referenční obrázky

    func addVisualImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK { addVisualImageURLs(panel.urls) }
    }

    func addVisualImageURLs(_ urls: [URL]) {
        for url in urls {
            guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
                  !references.contains(where: { $0.url == url }) else { continue }
            references.append(VisualReference(url: url))
            activeReferenceID = url
            suggestedRegions = []
        }
    }

    func selectReference(_ id: URL) {
        activeReferenceID = id
        suggestedRegions = []
    }

    func setCrop(_ crop: CropRect, for id: URL) {
        guard let index = references.firstIndex(where: { $0.id == id }) else { return }
        references[index].crop = crop.clamped
    }

    func removeReference(_ id: URL) {
        references.removeAll { $0.id == id }
        suggestedRegions = []
    }

    func clearReferences() {
        references = []
        suggestedRegions = []
    }

    func suggestRegions() {
        guard let reference = activeReference else { return }
        Task {
            let regions = await ResearchVisionService.shared.suggestedRegions(for: reference.url)
            guard activeReference?.id == reference.id else { return }
            suggestedRegions = regions
            if let first = regions.first { setCrop(first, for: reference.id) }
            else { statusText = "V obrázku jsem nenašel výraznou oblast" }
        }
    }

    func pivotVisualSearch(from item: MediaItem) {
        guard !isSearching else { return }
        Task {
            statusText = "Připravuji předlohu…"
            do {
                let folder = FileManager.default.temporaryDirectory.appending(path: "ArtScraper-pivot-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = try await Downloader.fetch(item, into: folder, name: "predloha")
                remember()
                mode = .image
                references = [VisualReference(url: file)]
                activeReferenceID = file
                suggestedRegions = []
                // Předchozí výsledky jsou už v historii.
                allResults = []
                searchByImage()
            } catch { present(error) }
        }
    }

    // MARK: - Práce s výsledky

    func togglePositiveSteering(_ item: MediaItem) {
        if steeringPositiveIDs.contains(item.id) { steeringPositiveIDs.remove(item.id) }
        else { steeringPositiveIDs.insert(item.id); steeringNegativeIDs.remove(item.id) }
    }

    func toggleNegativeSteering(_ item: MediaItem) {
        if steeringNegativeIDs.contains(item.id) { steeringNegativeIDs.remove(item.id) }
        else { steeringNegativeIDs.insert(item.id); steeringPositiveIDs.remove(item.id) }
    }

    func toggleCanon(_ item: MediaItem) {
        if canonIDs.contains(item.id) { canonIDs.remove(item.id) } else { canonIDs.insert(item.id) }
    }

    func applyVisualSteering() {
        let positives = allResults.filter { steeringPositiveIDs.contains($0.id) || canonIDs.contains($0.id) }
        let negatives = allResults.filter { steeringNegativeIDs.contains($0.id) }
        guard !positives.isEmpty, !isSearching else { return }
        let current = generation
        Task {
            isSearching = true
            statusText = "Přerovnávám podle vašeho směru…"
            let ranked = await ResearchVisionService.shared.rerank(
                allResults, positive: positives, negative: negatives,
                strictIntersection: visualCombinationMode == .intersection)
            guard current == generation else { return }
            allResults = ranked
            statusText = "Přerovnáno podle \(positives.count) vzorů"
            isSearching = false
        }
    }

    func buildAtlas() {
        guard !isSearching, !results.isEmpty else { return }
        let current = generation
        Task {
            isSearching = true
            statusText = "Mapuji vizuální větve…"
            let built = await ResearchVisionService.shared.clusters(for: results) { done, total in
                await MainActor.run { self.progress = Double(done) / Double(max(1, total)) }
            }
            guard current == generation else { return }
            clusters = built
            displayMode = .atlas
            statusText = "Atlas: \(built.count) vizuálních větví"
            isSearching = false
        }
    }

    func saveSerpKey() {
        if !Keychain.write(serpKey, to: .serp) { errorMessage = "Klíč se nepodařilo uložit do Klíčenky." }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        statusText = "Hledání se nepovedlo"
        logger.error("\(error.localizedDescription, privacy: .public)")
    }

    // MARK: - Nastavení

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }

    private func saveQuality() {
        save(quality.minMegapixels, "quality.megapixels")
        save(quality.minShortSide, "quality.shortSide")
        save(quality.orientation.rawValue, "quality.orientation")
        save(quality.hideCompressed, "quality.hideCompressed")
        save(quality.sort.rawValue, "quality.sort")
    }

    private func restore() {
        func value<T>(_ key: String) -> T? { defaults.object(forKey: key) as? T }
        var saved = QualityFilter()
        saved.minMegapixels = value("quality.megapixels") ?? 0
        saved.minShortSide = value("quality.shortSide") ?? 0
        saved.orientation = Orientation(rawValue: value("quality.orientation") ?? "") ?? .any
        saved.hideCompressed = value("quality.hideCompressed") ?? false
        saved.sort = ResultSort(rawValue: value("quality.sort") ?? "") ?? .relevance
        quality = saved
        if let raw: String = value("mode"), let saved = SearchMode(rawValue: raw) { mode = saved }
        if let saved: String = value("query") { query = saved }
        if let saved: Bool = value("isArtist") { isArtist = saved }
        if let saved: [String] = value("styles") { selectedStyles = Set(saved) }
        if let saved: Bool = value("usePinterest") { usePinterest = saved }
        if let saved: Bool = value("useGoogle") { useGoogle = saved }
        if let saved: Bool = value("deduplicate") { deduplicate = saved }
        if let saved: Bool = value("excludeAI") { excludeAI = saved }
        if let saved: String = value("includeKeywords") { includeKeywords = saved }
        if let saved: String = value("excludeKeywords") { excludeKeywords = saved }
        if let saved: Int = value("resultLimit") { resultLimit = saved }
        if let saved: Double = value("looseness") { looseness = saved }
        if let saved: String = value("outputDirectory") { outputDirectory = saved }
        if let raw: String = value("evidenceFilter"), let saved = EvidenceFilter(rawValue: raw) { evidenceFilter = saved }
        if let raw: String = value("resultsDisplayMode"), let saved = ResultsDisplayMode(rawValue: raw) { displayMode = saved }
        if let saved: Double = value("gridItemSize"), saved >= 140 { gridItemSize = saved }
    }
}

extension MediaItem {
    var pixelCount: Int { (resolution?.first ?? 0) * (resolution?.dropFirst().first ?? 0) }
}
