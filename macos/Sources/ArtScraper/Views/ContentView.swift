import SwiftUI

struct ContentView: View {
    @Bindable var store: AppStore
    /// Pinterest visual-search login (nezávislý na backend session).
    @State private var visualAuth = PinterestAuthStore.shared
    @AppStorage("appearanceMode") private var appearanceMode = "light"

    private var usesDarkAppearance: Bool { appearanceMode == "dark" }

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            ResultsView(store: store)
        }
        .navigationTitle("ArtScraper")
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    appearanceMode = usesDarkAppearance ? "light" : "dark"
                } label: {
                    Image(systemName: usesDarkAppearance ? "sun.max.fill" : "moon.fill")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(usesDarkAppearance ? "Přepnout na světlý režim" : "Přepnout na tmavý režim")
                .help(usesDarkAppearance ? "Přepnout na světlý režim" : "Přepnout na tmavý režim")
            }
        }
        .preferredColorScheme(usesDarkAppearance ? .dark : .light)
        .tint(.blue)
        .onAppear { applyAppearance() }
        .onChange(of: appearanceMode) { _, _ in applyAppearance() }
        .sheet(item: $store.selectedPreview) { item in
            PreviewView(item: item, selected: store.selectedIDs.contains(item.id)) { store.toggle(item) }
        }
        .sheet(item: $store.selectedInspection) { item in
            ProvenanceSheet(item: item, openSource: { store.openSource(item) })
        }
        .onChange(of: visualAuth.isLoginSheetPresented) { _, presented in
            if presented { PinterestLoginWindowController.shared.show() }
            else { PinterestLoginWindowController.shared.close() }
        }
        .alert("ArtScraper", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private func applyAppearance() {
        NSApp.appearance = NSAppearance(named: usesDarkAppearance ? .darkAqua : .aqua)
    }

}

private struct ProvenanceSheet: View {
    let item: MediaItem
    let openSource: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Zdroj a autorství").font(.title3.weight(.semibold))
            AsyncImage(url: item.previewURL) { image in image.resizable().scaledToFit() } placeholder: { ProgressView() }
                .frame(maxHeight: 240).frame(maxWidth: .infinity).background(.quaternary, in: .rect(cornerRadius: 8))
            LabeledContent("Autorství", value: item.isSimilar ? "Nedoloženo (podobný vzhled)" : item.evidence?.title ?? "Neposuzováno")
            if let note = item.note { LabeledContent("Důvod", value: note) }
            LabeledContent("Rozlišení", value: item.dimensions ?? "Neznámé")
            LabeledContent("Doména", value: item.domain ?? item.sourceURL?.host ?? "Neznámá")
            if let source = item.sourceURL { Text(source.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2) }
            HStack { Button("Zavřít") { dismiss() }; Spacer(); Button("Otevřít původ", action: openSource).disabled(item.sourceURL == nil) }
        }
        .padding(22).frame(width: 480)
    }
}
