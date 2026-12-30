import SwiftUI

struct NavSidebar: View {
    @Bindable var store: AppStore
    @Binding var isVisible: Bool
    @AppStorage("appearanceMode") private var appearanceMode = "light"
    @State private var auth = PinterestAuthStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("ArtScraper").font(.system(size: 18, weight: .medium))
                Spacer()
                IconButton(icon: "sidebar.left", title: "Skrýt navigaci") { isVisible = false }
            }
            .padding(.leading, 8)
            .padding(.bottom, 8)

            item("Jméno nebo text", icon: "text.magnifyingglass", selected: store.mode == .text) { store.mode = .text }
            item("Obrázek", icon: "photo", selected: store.mode == .image) { store.mode = .image }

            Rectangle().fill(Studio.outlineFaint).frame(height: 1).padding(.top, 8)
            SettingsPanel(store: store)
            Rectangle().fill(Studio.outlineFaint).frame(height: 1).padding(.bottom, 6)

            HStack(spacing: 2) {
                IconButton(icon: "folder", title: "Stažené soubory", action: store.revealOutput)
                IconButton(icon: "square.grid.2x2", title: "Atlas výsledků", action: store.buildAtlas)
                    .disabled(store.results.isEmpty || store.isSearching)
                IconButton(icon: auth.isLoggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                           title: auth.isLoggedIn ? "Pinterest: přihlášeno" : "Přihlásit k Pinterestu") {
                    guard !auth.isLoggedIn else { return }
                    auth.isLoginSheetPresented = true
                    PinterestLoginWindowController.shared.show()
                }
                SettingsLink {
                    Image(systemName: "gearshape").foregroundStyle(Studio.textSecondary).frame(width: 32, height: 32).contentShape(Circle())
                }
                .buttonStyle(.plain).help("Nastavení").accessibilityLabel("Nastavení")
                Spacer()
                IconButton(icon: appearanceMode == "dark" ? "sun.max" : "moon",
                           title: appearanceMode == "dark" ? "Přepnout na světlý režim" : "Přepnout na tmavý režim") {
                    appearanceMode = appearanceMode == "dark" ? "light" : "dark"
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 36) // místo pro semafor okna
        .padding(.bottom, 10)
        .frame(width: Studio.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Studio.nav)
        .task { await auth.checkLoginStatus() }
    }

    private func item(_ title: String, icon: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { NavRow(title: title, icon: icon, selected: selected) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NavRow: View {
    let title: String
    let icon: String
    let selected: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(selected ? Studio.bodyStrong : Studio.body)
        .foregroundStyle(!enabled ? Studio.textDisabled : selected ? Studio.text : Studio.textSecondary)
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(selected ? Studio.selection : hovered && enabled ? Studio.outlineFaint : .clear,
                    in: .rect(cornerRadius: Studio.radius))
        .contentShape(Rectangle())
        .padding(.bottom, 1)
        .onHover { hovered = $0 }
    }
}
