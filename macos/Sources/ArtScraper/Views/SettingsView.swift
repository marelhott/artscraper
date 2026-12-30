import SwiftUI

struct SettingsView: View {
    @Bindable var store: AppStore
    @Bindable var assistant: AssistantStore
    @State private var routerKey = ""
    @State private var auth = PinterestAuthStore.shared

    var body: some View {
        Form {
            Section("Pinterest") {
                LabeledContent("Účet", value: auth.isLoggedIn ? "Přihlášeno" : "Nepřihlášeno")
                if auth.isLoggedIn {
                    Button("Odhlásit") { Task { await auth.logout() } }
                } else {
                    Button("Přihlásit…") { auth.isLoginSheetPresented = true; PinterestLoginWindowController.shared.show() }
                }
                Text("Hledání funguje i bez přihlášení.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Google obrázky (SerpAPI)") {
                SecureField("Klíč API", text: $store.serpKey).onSubmit(store.saveSerpKey)
                Button("Uložit do Klíčenky", action: store.saveSerpKey)
            }
            Section("Asistent (OpenRouter)") {
                SecureField(assistant.hasKey ? "Uložen; vložením ho nahradíte" : "Klíč API", text: $routerKey)
                Button("Uložit do Klíčenky") { if assistant.saveKey(routerKey) { routerKey = "" } }
                    .disabled(routerKey.isEmpty)
                if assistant.hasKey { Button("Odstranit klíč") { _ = assistant.saveKey("") } }
            }
            Section("Stahování") {
                HStack {
                    Text(store.outputDirectory).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Vybrat…", action: store.chooseOutputDirectory)
                }
            }
        }
        .formStyle(.grouped)
        .task { await auth.checkLoginStatus() }
    }
}
