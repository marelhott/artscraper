import Foundation

enum PinterestError: LocalizedError, Equatable {
    case blocked(String)
    case schemaChanged(String)
    case network(String)
    case notFound(String)
    case unsupportedURL(String)

    var errorDescription: String? {
        switch self {
        case .blocked(let detail): "Pinterest požadavek odmítl (\(detail)). Zkuste to za chvíli znovu."
        case .schemaChanged(let detail): "Pinterest změnil odpověď, aplikaci je potřeba upravit (\(detail))."
        case .network(let detail): "Síťová chyba: \(detail)"
        case .notFound(let what): "Nenalezeno: \(what)"
        case .unsupportedURL(let detail): detail
        }
    }
}

/// Sdílené omezení tempa: nejvýš `maxConcurrent` požadavků a rozestup mezi starty.
actor RequestLimiter {
    private let maxConcurrent: Int
    private let spacing: Duration
    private var running = 0
    private var nextStart = ContinuousClock.now

    init(maxConcurrent: Int = 3, spacing: Duration = .milliseconds(250)) {
        self.maxConcurrent = maxConcurrent
        self.spacing = spacing
    }

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        while running >= maxConcurrent { try await Task.sleep(for: .milliseconds(50)) }
        running += 1
        defer { running -= 1 }
        let start = max(ContinuousClock.now, nextStart)
        nextStart = start + spacing
        try await Task.sleep(until: start)
        return try await work()
    }
}

/// Jediné místo v aplikaci, které mluví s Pinterestem.
actor PinterestClient {
    static let shared = PinterestClient()

    static let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36"
    static let mobileAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.1 Mobile/15E148 Safari/604.1"

    private let session: URLSession
    private let limiter = RequestLimiter()
    private var anonymousCookies: String?
    /// Cookies z přihlašovacího okna; `nil` = nepřihlášeně.
    private var accountCookies: String?
    /// Přihlášená relace vracela prázdno, zatímco nepřihlášená ne.
    private(set) var accountSoftBlocked = false

    init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func useAccount(cookieHeader: String?) {
        if cookieHeader != accountCookies { accountSoftBlocked = false }
        accountCookies = cookieHeader
    }

    // MARK: - Textové hledání

    func search(_ query: String, bookmark: String? = nil) async throws -> PinterestParsing.Page {
        let source = "/search/pins/?q=\(Self.encode(query))&rs=typed"
        var options: [String: Any] = [
            "appliedProductFilters": "---", "auto_correction_disabled": false,
            "page_size": 50, "query": query, "redux_normalize_feed": true,
            "rs": "typed", "scope": "pins", "source_url": source,
        ]
        options["bookmarks"] = bookmark.map { [$0] } ?? []
        let account = accountSoftBlocked ? nil : accountCookies
        let page = try PinterestParsing.searchPage(
            try await resource("BaseSearchResource", options: options, source: source, handler: "www/search/[scope].js", cookies: account))
        // Tiché omezení účtu: úspěch s prázdným seznamem. Ověříme nepřihlášeně.
        guard page.items.isEmpty, account != nil, bookmark == nil else { return page }
        let anonymous = try PinterestParsing.searchPage(
            try await resource("BaseSearchResource", options: options, source: source, handler: "www/search/[scope].js", cookies: nil))
        if !anonymous.items.isEmpty { accountSoftBlocked = true }
        return anonymous
    }

    // MARK: - Nástěnky

    func board(user: String, slug: String) async throws -> PinterestParsing.Board {
        try PinterestParsing.board(try await resource(
            "BoardResource",
            options: ["username": user, "slug": slug, "field_set_key": "detailed"],
            source: "/\(user)/\(slug)/", cookies: accountCookies))
    }

    func boardPins(id: String, user: String, slug: String, bookmark: String?) async throws -> PinterestParsing.Page {
        let path = "/\(user)/\(slug)/"
        return try PinterestParsing.feedPage(try await resource(
            "BoardFeedResource",
            options: [
                "board_id": id, "board_url": path, "page_size": 50,
                "bookmarks": bookmark.map { [$0] } ?? [], "currentFilter": -1,
                "field_set_key": "react_grid_pin", "filter_section_pins": true,
                "sort": "default", "layout": "default", "redux_normalize_feed": true,
            ],
            source: path, cookies: accountCookies))
    }

    func sectionID(boardID: String, slug: String) async throws -> String? {
        try PinterestParsing.sectionID(try await resource(
            "BoardSectionsResource", options: ["board_id": boardID], source: "/", cookies: accountCookies), slug: slug)
    }

    func sectionPins(id: String, bookmark: String?) async throws -> PinterestParsing.Page {
        try PinterestParsing.feedPage(try await resource(
            "BoardSectionPinsResource",
            options: [
                "section_id": id, "page_size": 50, "bookmarks": bookmark.map { [$0] } ?? [],
                "field_set_key": "react_grid_pin", "redux_normalize_feed": true,
            ],
            source: "/board/section/\(id)/", cookies: accountCookies))
    }

    // MARK: - Vizuální hledání

    /// `jpeg` už je oříznutý na hledanou oblast, takže se hledá i řadí podle stejných pixelů.
    func visualSearch(jpeg: Data, bookmark: String? = nil) async throws -> PinterestParsing.Page {
        var components = URLComponents(string: "https://api.pinterest.com/v3/visual_search/extension/image/")!
        if let bookmark { components.queryItems = [URLQueryItem(name: "bookmark", value: bookmark)] }

        let boundary = "ArtScraper-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in [("x", "0"), ("y", "0"), ("w", "1"), ("h", "1"), ("page_size", "200")] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"query.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: components.url!)
        request.httpMethod = "PUT"
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.mobileAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.pinterest.com", forHTTPHeaderField: "Referer")
        let cookies: String = if let accountCookies { accountCookies } else { try await anonymous() }
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        return try PinterestParsing.visualPage(try await send(request))
    }

    // MARK: - HTTP

    private func resource(_ name: String, options: [String: Any], source: String,
                          handler: String = "www/pin/[id].js", cookies: String?) async throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: ["options": options, "context": [String: String]()], options: [.sortedKeys])
        let query = [
            ("source_url", source),
            ("data", String(decoding: payload, as: UTF8.self)),
            ("_", String(Int(Date().timeIntervalSince1970 * 1000))),
        ].map { "\($0.0)=\(Self.encode($0.1))" }.joined(separator: "&")

        var request = URLRequest(url: URL(string: "https://www.pinterest.com/resource/\(name)/get/?\(query)")!)
        request.setValue(Self.desktopAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(handler, forHTTPHeaderField: "x-pinterest-pws-handler")
        let header: String = if let cookies { cookies } else { try await anonymous() }
        request.setValue(header, forHTTPHeaderField: "Cookie")
        return try await send(request)
    }

    private func anonymous() async throws -> String {
        if let anonymousCookies { return anonymousCookies }
        var request = URLRequest(url: URL(string: "https://www.pinterest.com/")!)
        request.setValue(Self.desktopAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await transport(request)
        let fields = response.allHeaderFields as? [String: String] ?? [:]
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: request.url!)
        let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        anonymousCookies = header
        return header
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        switch response.statusCode {
        case 200..<300: return data
        case 404: throw PinterestError.notFound(request.url?.path ?? "adresa")
        default:
            anonymousCookies = nil
            throw PinterestError.blocked("HTTP \(response.statusCode)")
        }
    }

    private func transport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = session
        do {
            return try await limiter.run {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw PinterestError.network("neplatná odpověď") }
                return (data, http)
            }
        } catch let error as PinterestError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PinterestError.network(error.localizedDescription)
        }
    }

    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

/// Co uživatel vložil do textového pole.
enum SearchInput: Equatable {
    case query(String)
    case board(user: String, slug: String, section: String?)

    static func parse(_ raw: String) throws -> SearchInput {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = text.lowercased()
        if lowered.contains("pin.it/") {
            throw PinterestError.unsupportedURL("Zkrácený odkaz pin.it nejde rozbalit. Vložte celou adresu nástěnky.")
        }
        guard lowered.contains("pinterest.") && lowered.contains("/") else { return .query(text) }
        let address = lowered.hasPrefix("http") ? text : "https://\(text)"
        guard let components = URLComponents(string: address), components.host?.contains("pinterest.") == true else { return .query(text) }
        let parts = components.path.split(separator: "/").map(String.init)
        if parts.first == "search", let query = components.queryItems?.first(where: { $0.name == "q" })?.value {
            return .query(query)
        }
        if parts.first == "pin" {
            throw PinterestError.unsupportedURL("Odkaz na jeden pin neumím. Uložte si obrázek a hledejte v režimu „Podle obrázku“.")
        }
        guard parts.count == 2 || parts.count == 3 else {
            throw PinterestError.unsupportedURL("Tahle adresa Pinterestu není nástěnka ani hledání.")
        }
        return .board(user: parts[0], slug: parts[1], section: parts.count == 3 ? parts[2] : nil)
    }
}
