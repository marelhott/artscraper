import Foundation

extension AppStore: AssistantHost {
    var assistantContext: String {
        var parts = ["režim: \(mode.title)", "dotaz: „\(query)“", "zobrazeno \(results.count) z \(allResults.count) výsledků"]
        if !hidden.isEmpty { parts.append("skryto asistentem: \(hidden.count)") }
        if !selectedIDs.isEmpty { parts.append("uživatel označil čísla: \(selectedIDs.map { String(number(for: $0)) }.sorted().joined(separator: ", "))") }
        if quality.isActive { parts.append("filtr kvality zapnutý") }
        return parts.joined(separator: "; ")
    }

    func perform(_ call: OpenRouter.ToolCall) async -> ToolOutput {
        let arguments = call.dictionary
        let numbers = (arguments["numbers"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        switch call.name {
        case "search":
            guard let text = arguments["query"] as? String, !text.isEmpty else { return ToolOutput(text: "Chybí dotaz.") }
            guard !isSearching else { return ToolOutput(text: "Jiné hledání právě běží.") }
            mode = .text
            query = text
            isArtist = arguments["is_artist"] as? Bool ?? isArtist
            selectedStyles = Set(arguments["styles"] as? [String] ?? [])
            if let web = arguments["use_web"] as? Bool { useGoogle = web }
            let before = generation
            startSearch()
            guard generation != before else {
                return ToolOutput(text: "Hledání se nespustilo. \(errorMessage ?? "Zkontroluj, že je zapnutý aspoň jeden zdroj.")")
            }
            await waitForAssistantSearch()
            let grades = Evidence.allSummary(results)
            return ToolOutput(text: "Hotovo: \(results.count) výsledků\(grades). \(errorMessage ?? warnings.joined(separator: " "))")
        case "set_filters":
            var updated = quality
            if let value = arguments["min_megapixels"] as? NSNumber { updated.minMegapixels = value.doubleValue }
            if let value = arguments["min_short_side"] as? NSNumber { updated.minShortSide = value.intValue }
            if let value = (arguments["orientation"] as? String).flatMap(Orientation.init) { updated.orientation = value }
            if let value = arguments["hide_compressed"] as? Bool { updated.hideCompressed = value }
            if let value = (arguments["sort"] as? String).flatMap(ResultSort.init) { updated.sort = value }
            quality = updated
            if let value = (arguments["evidence"] as? String).flatMap(EvidenceFilter.init) { evidenceFilter = value }
            let pending = checkingSizes > 0 ? " Rozměry \(checkingSizes) obrazů se ještě zjišťují." : ""
            return ToolOutput(text: "Zobrazeno \(results.count) z \(allResults.count).\(pending)")
        case "look_at_results":
            return await look(start: (arguments["start"] as? NSNumber)?.intValue,
                              count: (arguments["count"] as? NSNumber)?.intValue ?? 24)
        case "hide_results":
            let ids = current(numbers)
            hide(ids, reason: arguments["reason"] as? String ?? "")
            return ToolOutput(text: "Skryto \(ids.count)\(missing(numbers, ids)). Zobrazeno \(results.count), neprohlédnutých \(unseenCount).")
        case "select_results":
            let ids = current(numbers)
            selectedIDs = Set(ids)
            return ToolOutput(text: "Označeno \(ids.count)\(missing(numbers, ids)).")
        case "show_hidden":
            showHidden()
            return ToolOutput(text: "Zobrazeno \(results.count).")
        case "find_similar":
            let ids = Set(current(numbers).prefix(8))
            guard !ids.isEmpty, !isSearching else { return ToolOutput(text: "Není z čeho hledat.") }
            selectedIDs = ids
            findSimilarToSelected()
            await waitForAssistantSearch()
            return ToolOutput(text: "Po hledání podobných je zobrazeno \(results.count) obrazů; nové jsou označené jako podobné.")
        default:
            return ToolOutput(text: "Neznámý nástroj.")
        }
    }

    private var unseenCount: Int { results.filter { !seenByAssistant.contains($0.id) }.count }

    /// Jen obrazy, které jsou právě vidět; čísla z dřívějšího hledání neplatí.
    private func current(_ numbers: [Int]) -> [FlexibleID] {
        let shown = Set(results.map(\.id))
        return numbers.compactMap(id(for:)).filter(shown.contains)
    }

    private func missing(_ numbers: [Int], _ ids: [FlexibleID]) -> String {
        numbers.count == ids.count ? "" : " (\(numbers.count - ids.count) čísel mezi zobrazenými není)"
    }

    private func waitForAssistantSearch() async {
        assistantStartedSearch = true
        await waitForSearch()
        assistantStartedSearch = false
    }

    func cancelAssistantWork() {
        guard assistantStartedSearch else { return }
        assistantStartedSearch = false
        stopSearch()
    }

    private func look(start: Int?, count: Int) async -> ToolOutput {
        let size = min(max(count, 1), 24)
        // Bez udané pozice další neprohlédnuté, ať skrývání nic nepřeskočí.
        let page: [MediaItem] = if let start {
            Array(results.dropFirst(max(0, start - 1)).prefix(size))
        } else {
            Array(results.lazy.filter { !self.seenByAssistant.contains($0.id) }.prefix(size))
        }
        guard !page.isEmpty else { return ToolOutput(text: "Žádné další obrazy k prohlédnutí (zobrazeno \(results.count)).") }
        let thumbnails = await Thumbnails.map(page) { ImageTools.queryJPEG($0, crop: .full, maxSide: 384) }
        var images: [(label: String, jpeg: Data)] = []
        for item in page {
            guard let jpeg = thumbnails[item.thumbnailURL] else { continue }
            let facts = [
                String((item.title ?? item.alt ?? "").prefix(120)),
                item.domain ?? "", item.dimensions ?? "",
                item.evidence.map { "doložení: \($0.title)" } ?? (item.isSimilar ? "jen podobný vzhled" : ""),
            ].filter { !$0.isEmpty }.joined(separator: " | ")
            images.append(("#\(number(for: item.id)) \(facts)", jpeg))
        }
        seenByAssistant.formUnion(page.map(\.id))
        return ToolOutput(text: "Posílám \(images.count) náhledů z \(results.count) zobrazených. Neprohlédnutých zbývá \(unseenCount); další dostaneš voláním bez start. Obrazy označuj čísly za #.",
                          images: images)
    }
}

private extension Evidence {
    static func allSummary(_ items: [MediaItem]) -> String {
        let counts = [Evidence.confirmed, .probable, .uncertain].compactMap { grade -> String? in
            let count = items.filter { $0.evidence == grade }.count
            return count > 0 ? "\(grade.title.lowercased()): \(count)" : nil
        }
        return counts.isEmpty ? "" : " (\(counts.joined(separator: ", ")))"
    }
}
