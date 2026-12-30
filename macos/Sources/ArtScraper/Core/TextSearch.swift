import Foundation

struct SearchProgress: Sendable {
    var message: String
    var fraction: Double
}

struct SearchOutcome: Sendable {
    var items: [MediaItem]
    /// Dílčí selhání, která má uživatel vidět.
    var warnings: [String] = []
}

struct TextSearchRequest: Sendable {
    var text: String
    /// Hledá se autor: víc dotazů a hodnocení doložení.
    var isArtist = true
    var styles: [String] = []
    var limit = 500
    var usePinterest = true
    var useWeb = false
    var webKey = ""
    var deduplicate = true
    var filters = ResultFilters()
}

enum TextSearch {
    typealias Report = @Sendable (SearchProgress) async -> Void

    static func queries(for name: String, styles: [String], isArtist: Bool) -> [String] {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let styled = styles.isEmpty ? nil : "\(base) \(styles.joined(separator: " "))"
        var queries = [styled, base].compactMap { $0 }
        if isArtist {
            queries += ["paintings", "artwork", "art", "drawings", "prints", "portraits", "oil painting", "exhibition", "painter"]
                .map { "\(base) \($0)" }
        }
        var seen = Set<String>()
        return queries.filter { seen.insert($0.lowercased()).inserted }
    }

    static func run(_ request: TextSearchRequest, client: PinterestClient = .shared, report: Report = { _ in }) async throws -> SearchOutcome {
        let input = try SearchInput.parse(request.text)
        var warnings: [String] = []
        var pinterest: [MediaItem] = []
        var hits: [URL: Int] = [:]
        var matcher: NameMatcher?

        switch input {
        case .board(let user, let slug, let section):
            await report(SearchProgress(message: "Načítám nástěnku…", fraction: 0.05))
            pinterest = try await boardItems(user: user, slug: slug, section: section, limit: request.limit, client: client, report: report)
        case .query(let text):
            if request.isArtist { matcher = NameMatcher(name: text) }
            if request.usePinterest {
                do {
                    (pinterest, hits) = try await pinterestItems(
                        queries: queries(for: text, styles: request.styles, isArtist: request.isArtist),
                        limit: request.limit, client: client, warnings: &warnings, report: report)
                } catch let error as CancellationError {
                    throw error
                } catch where request.useWeb {
                    warnings.append("Pinterest: \(error.localizedDescription)")
                }
            }
        }

        var web: [MediaItem] = []
        if request.useWeb, case .query(let text) = input {
            if request.webKey.isEmpty {
                warnings.append("Google / web vynechán: v Nastavení chybí klíč SerpAPI.")
            } else {
                await report(SearchProgress(message: "Hledám na webu…", fraction: 0.8))
                do {
                    web = try await WebImageSearch.search(([text] + request.styles).joined(separator: " "), limit: request.limit, key: request.webKey)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if pinterest.isEmpty && !request.usePinterest { throw error }
                    warnings.append("Web: \(error.localizedDescription)")
                }
            }
        }

        var items = rank(pinterest: pinterest, web: web, hits: hits, matcher: matcher)
        items = request.filters.apply(items, matcher: matcher)
        if request.deduplicate {
            await report(SearchProgress(message: "Slučuji duplicity (\(items.count) náhledů)…", fraction: 0.9))
            // Jen to, co se může vejít do limitu, s rezervou na sloučené kopie.
            items = Array(items.prefix(request.limit * 3 / 2))
            let hashes = await Thumbnails.map(items) { ImageTools.differenceHash($0) }
            try Task.checkCancellation()
            items = ResultFilters.visuallyUnique(items, hashes: hashes)
        }
        return SearchOutcome(items: Array(items.prefix(request.limit)), warnings: warnings)
    }

    /// Seřadí podle doložení; v rámci stupně střídá zdroje, aby limit neuřízl celý web.
    static func rank(pinterest: [MediaItem], web: [MediaItem], hits: [URL: Int], matcher: NameMatcher?) -> [MediaItem] {
        var ranked: [(item: MediaItem, position: Int, source: Int)] = []
        for (source, list) in [pinterest, web].enumerated() {
            for (position, original) in ResultFilters.uniqueByURL(list).enumerated() {
                var item = original
                if let matcher {
                    let result = matcher.evidence(for: item, queryHits: hits[item.src] ?? 1)
                    item.evidence = result.grade
                    item.note = result.reason
                }
                ranked.append((item, position, source))
            }
        }
        ranked.sort {
            let left = $0.item.evidence ?? .uncertain, right = $1.item.evidence ?? .uncertain
            if left != right { return left > right }
            return ($0.position, $0.source) < ($1.position, $1.source)
        }
        return ResultFilters.uniqueByURL(ranked.map(\.item))
    }

    private static func pinterestItems(queries: [String], limit: Int, client: PinterestClient,
                                       warnings: inout [String], report: Report) async throws -> ([MediaItem], [URL: Int]) {
        var perQuery = [[MediaItem]](repeating: [], count: queries.count)
        var pending: [(index: Int, bookmark: String?)] = queries.indices.map { ($0, nil) }
        var unique = Set<URL>()
        var failures: [Error] = []
        var done = 0

        // Kola stránkování: další stránky jen dokud chybí kandidáti (rezerva na filtry).
        for round in 0..<6 where !pending.isEmpty && unique.count < limit * 13 / 10 {
            var next: [(Int, String?)] = []
            try await withThrowingTaskGroup(of: (Int, Result<PinterestParsing.Page, Error>).self) { group in
                for job in pending {
                    group.addTask {
                        do { return (job.index, .success(try await client.search(queries[job.index], bookmark: job.bookmark))) }
                        catch let error as CancellationError { throw error }
                        catch { return (job.index, .failure(error)) }
                    }
                }
                for try await (index, result) in group {
                    done += 1
                    switch result {
                    case .success(let page):
                        perQuery[index] += page.items
                        unique.formUnion(page.items.map(\.src))
                        if let bookmark = page.bookmark, !page.items.isEmpty { next.append((index, bookmark)) }
                    case .failure(let error):
                        failures.append(error)
                    }
                    await report(SearchProgress(
                        message: "Pinterest: \(unique.count) kandidátů (kolo \(round + 1))",
                        fraction: min(0.75, Double(unique.count) / Double(max(1, limit * 13 / 10)))))
                }
            }
            pending = next.sorted { $0.0 < $1.0 }
        }

        if unique.isEmpty, let first = failures.first { throw first }
        if let first = failures.first {
            warnings.append("Pinterest: \(failures.count)× selhal požadavek. \(first.localizedDescription)")
        }

        var hits: [URL: Int] = [:]
        for items in perQuery {
            for url in Set(items.map(\.src)) { hits[url, default: 0] += 1 }
        }
        // Proložit dotazy, ať je první dotaz i ostatní zastoupený na začátku.
        var merged: [MediaItem] = []
        for position in 0..<(perQuery.map(\.count).max() ?? 0) {
            for items in perQuery where position < items.count { merged.append(items[position]) }
        }
        return (ResultFilters.uniqueByURL(merged), hits)
    }

    private static func boardItems(user: String, slug: String, section: String?, limit: Int,
                                   client: PinterestClient, report: Report) async throws -> [MediaItem] {
        let board = try await client.board(user: user, slug: slug)
        var sectionID: String?
        if let section {
            sectionID = try await client.sectionID(boardID: board.id, slug: section)
            if sectionID == nil { throw PinterestError.notFound("sekce „\(section)“") }
        }
        var items: [MediaItem] = []
        var bookmark: String?
        for _ in 0..<80 {
            let page = if let sectionID {
                try await client.sectionPins(id: sectionID, bookmark: bookmark)
            } else {
                try await client.boardPins(id: board.id, user: user, slug: slug, bookmark: bookmark)
            }
            items = ResultFilters.uniqueByURL(items + page.items)
            await report(SearchProgress(message: "Nástěnka: \(items.count) pinů",
                                        fraction: min(0.8, Double(items.count) / Double(max(1, min(limit, board.pinCount))))))
            guard let following = page.bookmark, items.count < limit else { break }
            bookmark = following
        }
        return items
    }
}
