import SwiftUI

/// Pravý panel: rozhovor s kurátorem, který ovládá hledání.
struct AssistantPanel: View {
    @Bindable var assistant: AssistantStore
    @Binding var isVisible: Bool
    @State private var keyDraft = ""
    @State private var keyFailed = false

    private let suggestions = [
        "Prohlédni první výsledky a skryj fotky z výstav",
        "Které z nalezených obrazů se hodí jako studie světla?",
        "Najdi portréty od Luca Tuymanse ve velkém rozlišení",
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            if assistant.hasKey {
                conversation
                composer
            } else {
                setup
            }
        }
        .font(Studio.body)
        .frame(width: Studio.assistantWidth)
        .background(Studio.surface)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("Model", selection: $assistant.model) {
                    ForEach(OpenRouter.models, id: \.id) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(OpenRouter.models.first { $0.id == assistant.model }?.title ?? assistant.model).font(Studio.small)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            IconButton(icon: "square.and.pencil", title: "Nový rozhovor", action: assistant.clear)
                .disabled(assistant.messages.isEmpty)
            IconButton(icon: "xmark", title: "Zavřít asistenta") { isVisible = false }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: Studio.headerHeight)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Zapnout asistenta").font(Studio.bodyStrong)
            hint("Vložte klíč z openrouter.ai. Uloží se do Klíčenky.")
            SecureField("Klíč OpenRouter", text: $keyDraft).studioField().onSubmit(save)
            Button("Uložit klíč", action: save)
                .buttonStyle(StudioButtonStyle(prominent: true))
                .disabled(keyDraft.isEmpty)
            if keyFailed { hint("Klíč se do Klíčenky uložit nepodařilo.") }
            hint("Vaše zprávy a náhledy prohlížených obrazů půjdou přes OpenRouter do Googlu. Za použití se platí z vašeho kreditu.")
            Spacer()
        }
        .padding(16)
    }

    private func save() {
        keyFailed = !assistant.saveKey(keyDraft)
        if !keyFailed { keyDraft = "" }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if assistant.messages.isEmpty {
                        hint("Zeptejte se na nalezené obrazy, nebo řekněte, co hledat a co vyřadit.")
                        ForEach(suggestions, id: \.self) { text in
                            Button { assistant.send(text) } label: {
                                Text(text)
                                    .multilineTextAlignment(.leading)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(Studio.container, in: .rect(cornerRadius: Studio.radius))
                                    .contentShape(.rect(cornerRadius: Studio.radius))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ForEach(assistant.messages) { bubble($0).id($0.id) }
                    if assistant.isBusy { ProgressView().controlSize(.small).id("busy") }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: assistant.messages) { _, messages in
                if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    @ViewBuilder private func bubble(_ message: ChatMessage) -> some View {
        switch message.role {
        case .user:
            Text(message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Studio.containerHighest, in: .rect(cornerRadius: Studio.radius))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            Text((try? AttributedString(markdown: message.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(message.text))
                .textSelection(.enabled)
                .lineSpacing(3)
        case .action:
            Label(message.text, systemImage: "checkmark").font(Studio.small).foregroundStyle(Studio.textSecondary)
        case .error:
            Label(message.text, systemImage: "exclamationmark.triangle").font(Studio.small).foregroundStyle(.red)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Zeptejte se nebo zadejte úkol", text: $assistant.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .padding(.vertical, 7)
                    .onSubmit { assistant.send() }
                if assistant.isBusy {
                    IconButton(icon: "stop.fill", title: "Zastavit odpověď", action: assistant.stop)
                } else {
                    IconButton(icon: "arrow.up.circle.fill", title: "Odeslat") { assistant.send() }
                        .disabled(assistant.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Studio.container, in: .rect(cornerRadius: Studio.radius))
            .overlay { RoundedRectangle(cornerRadius: Studio.radius).strokeBorder(Studio.outlineFaint) }
            .shadow(color: .black.opacity(0.067), radius: 13, y: 10)
            if assistant.cost > 0 {
                hint("Tento rozhovor: \(assistant.cost.formatted(.number.precision(.fractionLength(3)))) USD")
            }
        }
        .padding(12)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Studio.small).foregroundStyle(Studio.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
