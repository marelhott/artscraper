import Foundation
import Observation

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant, action, error }
    let id = UUID()
    let role: Role
    var text: String
}

struct ToolOutput: Sendable {
    var text: String
    var images: [(label: String, jpeg: Data)] = []
}

@MainActor protocol AssistantHost: AnyObject {
    var assistantContext: String { get }
    func perform(_ call: OpenRouter.ToolCall) async -> ToolOutput
    func cancelAssistantWork()
}

@MainActor @Observable
final class AssistantStore {
    private(set) var messages: [ChatMessage] = []
    private(set) var isBusy = false
    private(set) var cost = 0.0
    var draft = ""
    var key = ""
    var model = OpenRouter.models[0].id { didSet { defaults.set(model, forKey: "assistant.model") } }

    private var history: [Data] = []
    private var task: Task<Void, Never>?
    private weak var host: AssistantHost?
    private let transport: OpenRouter.Transport
    private let defaults: UserDefaults

    init(host: AssistantHost, defaults: UserDefaults = .standard, transport: @escaping OpenRouter.Transport = OpenRouter.network) {
        self.host = host
        self.transport = transport
        self.defaults = defaults
        key = defaults === UserDefaults.standard ? Keychain.read(.openRouter) : ""
        if let saved = defaults.string(forKey: "assistant.model"), OpenRouter.models.contains(where: { $0.id == saved }) { model = saved }
    }

    var hasKey: Bool { !key.isEmpty }

    func saveKey(_ value: String) -> Bool {
        guard Keychain.write(value, to: .openRouter) else { return false }
        key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }

    func send(_ text: String? = nil) {
        let prompt = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isBusy, let host else { return }
        draft = ""
        messages.append(ChatMessage(role: .user, text: prompt))
        isBusy = true
        let start = history.count
        if history.isEmpty { history.append(Self.encode(["role": "system", "content": AssistantTools.system])) }
        history.append(Self.encode(["role": "user", "content": "[Stav aplikace: \(host.assistantContext)]\n\n\(prompt)"]))
        task = Task {
            do {
                try await converse(host)
            } catch is CancellationError {
                history.removeSubrange(min(start, history.count)...)
            } catch {
                // Nedokončená výměna by příští dotaz rozbila.
                history.removeSubrange(min(start, history.count)...)
                if !Task.isCancelled { messages.append(ChatMessage(role: .error, text: error.localizedDescription)) }
            }
            isBusy = false
        }
    }

    func stop() {
        guard isBusy, task?.isCancelled == false else { return }
        task?.cancel()
        host?.cancelAssistantWork()
        messages.append(ChatMessage(role: .action, text: "Zastaveno"))
    }

    func clear() {
        task?.cancel()
        host?.cancelAssistantWork()
        messages = []
        history = []
        cost = 0
    }

    func waitUntilIdle() async { await task?.value }

    private func converse(_ host: AssistantHost) async throws {
        for _ in 0..<8 {
            let reply = try await OpenRouter.complete(model: model, messages: history, key: key, transport: transport)
            try Task.checkCancellation()
            cost += reply.cost
            history.append(reply.message)
            if !reply.text.isEmpty { messages.append(ChatMessage(role: .assistant, text: reply.text)) }
            if reply.calls.isEmpty { return }
            var images: [(label: String, jpeg: Data)] = []
            for call in reply.calls {
                messages.append(ChatMessage(role: .action, text: Self.title(call.name)))
                let output = await host.perform(call)
                try Task.checkCancellation()
                history.append(Self.encode(["role": "tool", "tool_call_id": call.id, "content": output.text]))
                images += output.images
            }
            if !images.isEmpty {
                dropOldImages()
                var content: [[String: Any]] = []
                for image in images {
                    content.append(["type": "text", "text": image.label])
                    content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(image.jpeg.base64EncodedString())"]])
                }
                history.append(Self.encode(["role": "user", "content": content]))
            }
        }
        messages.append(ChatMessage(role: .error, text: "Zastavil jsem po osmi krocích. Napište, jak pokračovat."))
    }

    /// Dřívější náhledy by se platily znovu při každém dotazu.
    private func dropOldImages() {
        history = history.map { data in
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let parts = message["content"] as? [[String: Any]], parts.contains(where: { $0["type"] as? String == "image_url" }) else { return data }
            // Popisky s čísly zůstávají, ať model ví, co které číslo je.
            return Self.encode(["role": "user", "content": parts.filter { $0["type"] as? String == "text" }])
        }
    }

    private static func encode(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    private static func title(_ tool: String) -> String {
        switch tool {
        case "search": "Hledám"
        case "set_filters": "Upravuji filtry"
        case "look_at_results": "Prohlížím obrazy"
        case "hide_results": "Skrývám"
        case "select_results": "Označuji"
        case "show_hidden": "Vracím skryté"
        case "find_similar": "Hledám podobné"
        default: tool
        }
    }
}
