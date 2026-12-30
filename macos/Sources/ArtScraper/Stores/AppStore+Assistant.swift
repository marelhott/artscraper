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
            startSearch()
            await waitForSearch()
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
            return await look(start: (arguments["start"] as? NSNumber)?.intValue ?? 1,
                              count: (arguments["count"] as? NSNumber)?.intValue ?? 24)
        case "hide_results":
            let ids = numbers.compactMap(id(for:))
            hide(ids, reason: arguments["reason"] as? String ?? "")
            return ToolOutput(text: "Skryto \(ids.count). Zobrazeno \(results.count).")
        case "select_results":
            let ids = Set(numbers.compactMap(id(for:))).intersection(Set(results.map(\.id)))
            selectedIDs = ids
            return ToolOutput(text: "Označeno \(ids.count).")
        case "show_hidden":
            showHidden()
            return ToolOutput(text: "Zobrazeno \(results.count).")
        case "find_similar":
            let ids = Set(numbers.compactMap(id(for:)).prefix(8))
            guard !ids.isEmpty, !isSearching else { return ToolOutput(text: "Není z čeho hledat.") }
            selectedIDs = ids
            findSimilarToSelected()
            await waitForSearch()
            return ToolOutput(text: "Po hledání podobných je zobrazeno \(results.count) obrazů; nové jsou označené jako podobné.")
        default:
            return ToolOutput(text: "Neznámý nástroj.")
        }
    }

    private func look(start: Int, count: Int) async -> ToolOutput {
        let first = max(0, start - 1)
        guard first < results.count else { return ToolOutput(text: "Zobrazených výsledků je jen \(results.count).") }
        let page = Array(results[first..<min(results.count, first + min(max(count, 1), 24))])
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
        return ToolOutput(text: "Posílám \(images.count) náhledů (zobrazené pozice \(first + 1)–\(first + page.count) z \(results.count)). Obrazy označuj čísly za #.",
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
