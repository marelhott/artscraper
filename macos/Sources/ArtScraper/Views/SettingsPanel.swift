import SwiftUI

/// Pravý panel „Nastavení hledání“.
struct SettingsPanel: View {
    @Bindable var store: AppStore
    @Binding var isVisible: Bool
    @State private var filtersExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Nastavení hledání").font(Studio.small)
                Spacer()
                IconButton(icon: "xmark", title: "Zavřít nastavení") { isVisible = false }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch store.mode {
                    case .text: sources
                    case .image: imageSettings
                    }
                    divider
                    qualitySettings
                    divider
                    amount
                    divider
                    filters
                    divider
                    folder
                }
                .padding(16)
            }
        }
        .font(Studio.body)
        .foregroundStyle(Studio.text)
        .toggleStyle(StudioToggleStyle())
        .frame(width: Studio.panelWidth)
        .background(Studio.surface)
    }

    private var divider: some View { Rectangle().fill(Studio.outlineFaint).frame(height: 1) }

    @ViewBuilder private var sources: some View {
        Toggle(isOn: $store.isArtist) {
            card("Je to jméno autora", store.isArtist
                 ? "Hledá víc variant dotazu a ukazuje, jak je autorství doložené."
                 : "Hledá přesně zadaný text.")
        }
        divider
        Toggle("Pinterest", isOn: $store.usePinterest)
        Toggle("Google obrázky", isOn: $store.useGoogle)
        if store.useGoogle && store.serpKey.isEmpty {
            SettingsLink { Text("Doplnit klíč SerpAPI") }.buttonStyle(StudioButtonStyle())
        }
    }

    @ViewBuilder private var imageSettings: some View {
        if let reference = store.activeReference {
            VStack(alignment: .leading, spacing: 8) {
                Text("Výřez")
                CropEditor(reference: reference) { store.setCrop($0, for: reference.id) }
                    .id(reference.id)
                HStack(spacing: 6) {
                    Button("Navrhnout", action: store.suggestRegions)
                    Button("Celý obrázek") { store.setCrop(.full, for: reference.id) }
                        .disabled(reference.crop == .full)
                }
                .buttonStyle(StudioButtonStyle())
                if store.suggestedRegions.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(Array(store.suggestedRegions.enumerated()), id: \.offset) { index, region in
                            Button("\(index + 1)") { store.setCrop(region, for: reference.id) }
                                .accessibilityLabel("Navržená oblast \(index + 1)")
                        }
                    }
                    .buttonStyle(StudioButtonStyle())
                }
                hint("Tažením myší označíte, co se má hledat.")
                HStack(spacing: 6) {
                    Button("Odebrat") { store.removeReference(reference.id) }
                    Button("Odebrat vše", action: store.clearReferences)
                }
                .buttonStyle(StudioButtonStyle())
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button("Vybrat obrázky", action: store.addVisualImages).buttonStyle(StudioButtonStyle())
                hint("U každé předlohy si pak můžete označit výřez.")
            }
        }
        divider
        VStack(alignment: .leading, spacing: 6) {
            Text("Blízkost")
            Slider(value: $store.looseness, in: 0...1) { Text("Blízkost") }
                minimumValueLabel: { Text("Těsná").font(Studio.small) }
                maximumValueLabel: { Text("Volná").font(Studio.small) }
                .labelsHidden()
                .tint(Studio.text)
        }
        if store.references.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Více předloh", selection: $store.visualCombinationMode) {
                    ForEach(VisualCombinationMode.allCases) { Text($0.title).tag($0) }
                }
                hint(store.visualCombinationMode.help)
            }
        }
    }

    private var qualitySettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Kvalita obrázků").font(Studio.bodyStrong)
            choice("Rozlišení", selection: $store.quality.minMegapixels) {
                Text("Jakékoli").tag(0.0)
                ForEach([0.5, 1, 2, 4, 8, 12], id: \.self) { Text("aspoň \($0.formatted()) MP").tag($0) }
            }
            choice("Kratší strana", selection: $store.quality.minShortSide) {
                Text("Jakákoli").tag(0)
                ForEach([800, 1200, 1600, 2400, 3200], id: \.self) { Text("aspoň \(String($0)) px").tag($0) }
            }
            choice("Tvar", selection: $store.quality.orientation) {
                ForEach(Orientation.allCases) { Text($0.title).tag($0) }
            }
            choice("Řadit", selection: $store.quality.sort) {
                ForEach(ResultSort.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Skrýt silně komprimované", isOn: $store.quality.hideCompressed)
            if store.checkingSizes > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    hint("Zjišťuji skutečné rozměry, zbývá \(store.checkingSizes).")
                }
            } else if store.quality.isActive && !store.allResults.isEmpty {
                hint("Vyhovuje \(store.results.count) z \(store.allResults.count).")
            }
            if store.quality.isActive {
                Button("Zrušit filtr kvality") {
                    store.quality = QualityFilter(sort: store.quality.sort)
                }
                .buttonStyle(StudioButtonStyle())
            }
        }
    }

    private func choice<Value: Hashable>(_ title: String, selection: Binding<Value>, @ViewBuilder options: () -> some View) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: selection, content: options).labelsHidden().fixedSize()
        }
    }

    private var amount: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Počet výsledků")
                Spacer()
                Text(store.resultLimit.formatted()).monospacedDigit().foregroundStyle(Studio.textSecondary)
            }
            ElegantSlider(
                value: Binding(get: { Double(store.resultLimit) }, set: { store.resultLimit = Int($0) }),
                range: 50...2000, increment: 50, accessibilityLabel: "Počet výsledků")
                .tint(Studio.text)
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { filtersExpanded.toggle() }
            } label: {
                HStack {
                    Text("Filtry")
                    Spacer()
                    Image(systemName: filtersExpanded ? "chevron.up" : "chevron.down").foregroundStyle(Studio.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(filtersExpanded ? "rozbaleno" : "sbaleno")
            if filtersExpanded {
                Toggle("Vyloučit AI a kopie", isOn: $store.excludeAI)
                if store.mode == .text { Toggle("Sloučit stejné obrázky", isOn: $store.deduplicate) }
                TextField("Musí obsahovat (čárkami)", text: $store.includeKeywords).studioField()
                TextField("Nesmí obsahovat", text: $store.excludeKeywords).studioField()
                hint("Slova a AI se použijí při dalším hledání.")
            }
        }
    }

    private var folder: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ukládat do")
            Button(action: store.chooseOutputDirectory) {
                Text((store.outputDirectory as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(StudioButtonStyle())
        }
    }

    private func card(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            hint(detail)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Studio.small).foregroundStyle(Studio.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
