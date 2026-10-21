import Foundation
import OSLog

actor BackendService {
    private let baseURL = URL(string: "http://127.0.0.1:5050")!
    private let logger = Logger(subsystem: "cz.mulenmara.ArtScraper", category: "Backend")

    private func authorizedRequest(_ path: String) throws -> URLRequest {
        let root = ProcessInfo.processInfo.environment["PINTEREST_DL_APP_ROOT"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".pinterest-dl-app")
        let token = try String(contentsOf: root.appending(path: "backend-token"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: baseURL.appending(path: path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    func stop(jobID: String) async throws {
        let _: EmptyResponse = try await post("api/stop/\(jobID)", body: EmptyRequest())
    }

    func waitUntilReady() async throws {
        for _ in 0..<50 {
            do {
                let (_, response) = try await URLSession.shared.data(for: authorizedRequest("api/login/status"))
                if (response as? HTTPURLResponse)?.statusCode == 200 { return }
            } catch { }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw BackendError.message("Lokální backend se nepodařilo spustit.")
    }

    func isReady() async -> Bool {
        do {
            var request = try authorizedRequest("api/login/status")
            request.timeoutInterval = 1
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func loginStatus() async throws -> LoginStatus { try await get("api/login/status") }

    func startPreview(_ payload: SearchRequest) async throws -> String {
        let response: JobResponse = try await post("api/preview", body: payload)
        return response.jobId
    }

    func previewResult(jobID: String) async throws -> PreviewResponse {
        try await get("api/preview/result/\(jobID)")
    }

    func waitForPreviewResult(jobID: String, timeout: Duration = .seconds(120)) async throws -> PreviewResponse {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            do {
                return try await previewResult(jobID: jobID)
            } catch BackendError.message(let message) where message == "not found" {
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw BackendError.message("Hledání překročilo časový limit. Zkuste menší počet výsledků nebo jeden zdroj.")
    }

    func startDownload(_ payload: DownloadRequest) async throws -> String {
        let response: JobResponse = try await post("api/download", body: payload)
        return response.jobId
    }

    func logout() async throws { let _: EmptyResponse = try await post("api/logout", body: EmptyRequest()) }

    func events(path: String) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: authorizedRequest(path))
                    try Self.validate(response)
                    for try await line in bytes.lines where line.hasPrefix("data: ") {
                        let data = Data(line.dropFirst(6).utf8)
                        if let event = try? JSONDecoder().decode(StreamEvent.self, from: data) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func previewEvents(jobID: String, timeout: Duration = .seconds(300)) async throws -> AsyncThrowingStream<StreamEvent, Error> {
        let stream = events(path: "api/preview/stream/\(jobID)")
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for try await event in stream {
                                continuation.yield(event)
                            }
                        }
                        group.addTask {
                            try await Task.sleep(for: timeout)
                            throw BackendError.message("Hledání překročilo časový limit. Zkuste menší počet výsledků nebo jeden zdroj.")
                        }
                        _ = try await group.next()
                        group.cancelAll()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: authorizedRequest(path))
        try Self.validate(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<B: Encodable, T: Decodable>(_ path: String, body: B) async throws -> T {
        var request = try authorizedRequest(path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.validate(response, data: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func validate(_ response: URLResponse, data: Data = Data()) throws {
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw BackendError.message(message ?? "Backend vrátil neočekávanou odpověď.")
        }
    }
}

private struct EmptyRequest: Encodable {}
private struct EmptyResponse: Decodable { let ok: Bool }
enum BackendError: LocalizedError { case message(String); var errorDescription: String? { if case .message(let value) = self { value } else { nil } } }
