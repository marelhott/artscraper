import SwiftUI

struct ResultsView: View {
    @Bindable var store: AppStore
    @Binding var showSidebar: Bool
    @Binding var showPanel: Bool
    @State private var activityExpanded = false
    @State private var expandedItemID: FlexibleID?

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                statusHeader
                if !store.results.isEmpty || !store.allResults.isEmpty { filterBar }
                if !store.warnings.isEmpty { warningBar }
                if store.results.isEmpty { emptyState } else { resultsContent }
                if activityExpanded { ActivityView(logs: store.logs) }
            }
            if let item = expandedItem {
                ExpandedGridStage(item: item) {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { expandedItemID = nil }
                }
                .zIndex(2)
                .transition(.opacity)
            }
        }
        .onChange(of: store.results) { _, items in
            if let expandedItemID, !items.contains(where: { $0.id == expandedItemID }) { self.expandedItemID = nil }
        }
    }

    @ViewBuilder private var resultsContent: some View {
        switch store.displayMode {
        case .grid: grid
        case .largePreviews: largePreviews
        case .list: list
        case .atlas: atlas
        }
    }

    private var title: String {
        store.allResults.isEmpty && !store.isSearching && store.statusText == "Připraveno" ? "Hledání" : store.statusText
    }

    private var statusHeader: some View {
        HStack(spacing: 4) {
            if !showSidebar {
                IconButton(icon: "sidebar.left", title: "Zobrazit navigaci") { showSidebar = true }
                    .padding(.leading, 64) // semafor okna
            }
            if store.isSearching || store.isDownloading { ProgressView().controlSize(.small).padding(.trailing, 4) }
            Text(title).font(Studio.body).lineLimit(1).padding(.leading, 12)
            if store.isSearching {
                ProgressView(value: min(1, max(0, store.progress))).frame(maxWidth: 140).padding(.leading, 8)
            }
            Spacer(minLength: 8)
            if store.displayMode == .grid && !store.results.isEmpty {
                ElegantSlider(value: $store.gridItemSize, range: 140...360, increment: 10, accessibilityLabel: "Velikost mřížky")
                    .frame(width: 130)
                    .padding(.trailing, 8)
            }
            if !store.results.isEmpty {
                ForEach(ResultsDisplayMode.allCases) { mode in
                    IconButton(icon: mode.icon, title: mode.title, isOn: store.displayMode == mode) { store.displayMode = mode }
                }
            }
            IconButton(icon: "arrow.uturn.backward", title: "Zpět na předchozí výsledky", action: store.goBackInResearch)
                .disabled(!store.canGoBack)
            IconButton(icon: "text.alignleft", title: "Aktivita", isOn: activityExpanded) { activityExpanded.toggle() }
            if !showPanel {
                IconButton(icon: "slider.horizontal.3", title: "Zobrazit nastavení hledání") { showPanel = true }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Studio.headerHeight)
    }

    private var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { filterControls; Spacer(minLength: 8); selectionControls }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { filterControls }
                HStack(spacing: 8) { selectionControls }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var filterControls: some View {
        if store.hasEvidence {
            Picker("Doložení autorství", selection: $store.evidenceFilter) {
                ForEach(EvidenceFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        if store.hasSimilar {
            Picker("Původ", selection: $store.originFilter) {
                ForEach(ResultOrigin.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        // Celkový počet je v záhlaví; tady jen výběr nebo zúžení filtrem.
        if !store.selectedIDs.isEmpty || store.results.count != store.allResults.count {
            Text(store.selectedIDs.isEmpty ? store.countText : "Vybráno \(store.selectedIDs.count) z \(store.results.count)")
                .font(Studio.small).foregroundStyle(Studio.textSecondary).lineLimit(1).fixedSize()
        }
    }

    @ViewBuilder private var selectionControls: some View {
        if store.selectedIDs.isEmpty {
            Button("Vybrat vše", action: store.selectAll).buttonStyle(StudioButtonStyle())
        } else {
            Button("Zrušit výběr", action: store.deselectAll).buttonStyle(StudioButtonStyle())
            Button("Najít podobné", action: store.findSimilarToSelected)
                .buttonStyle(StudioButtonStyle())
                .disabled(store.isSearching)
                .help("Vizuální hledání podle vybraných obrazů (nejvýš 8)")
            Button("Stáhnout", action: store.downloadSelected)
                .buttonStyle(StudioButtonStyle(prominent: true))
                .disabled(store.isDownloading)
                .keyboardShortcut("d", modifiers: .command)
        }
        Menu {
            Button("Předat do Eagle", action: store.sendSelectedToEagle).disabled(store.selectedIDs.isEmpty)
            Button("Otevřít v PureRef", action: store.sendSelectedToPureRef).disabled(store.selectedIDs.isEmpty)
            Divider()
            Button("Přerovnat podle vzorů", action: store.applyVisualSteering)
                .disabled(store.steeringPositiveIDs.isEmpty && store.canonIDs.isEmpty)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 32, height: 32)
        .accessibilityLabel("Další akce")
    }

    private var warningBar: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(store.warnings, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            Button { store.warnings = [] } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("Zavřít upozornění")
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }

    private func iconButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private static let examples = ["Luc Tuymans", "Michaël Borremans", "Peter Doig", "Wilhelm Sasnal"]

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(emptyTitle).font(Studio.hero).tracking(-0.6)
            Text(emptyText).font(Studio.body).foregroundStyle(Studio.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if store.allResults.isEmpty && !store.isSearching {
                VStack(alignment: .leading, spacing: 0) {
                    if store.mode == .text {
                        ForEach(Self.examples, id: \.self) { name in
                            SuggestionRow(title: name) {
                                store.query = name
                                store.isArtist = true
                                store.startSearch()
                            }
                        }
                    } else {
                        SuggestionRow(title: "Vybrat obrázek z disku", action: store.addVisualImages)
                    }
                }
                .padding(.top, 8)
                .padding(.leading, -12)
            }
        }
        .frame(width: 390, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if store.isSearching { return "Hledám" }
        if !store.allResults.isEmpty { return "Filtr nic nepustil" }
        return store.mode == .image ? "Hledejte podle obrazu" : "Hledejte podle jména"
    }

    private var emptyText: String {
        if store.isSearching { return "Výsledky se ukážou po seřazení." }
        if !store.allResults.isEmpty { return "Uvolněte filtr doložení nebo rozlišení." }
        return store.mode == .image
            ? "Přidejte obraz, vpravo případně označte výřez a spusťte hledání."
            : "Zadejte umělce, téma nebo adresu nástěnky do pole dole."
    }

    private var grid: some View {
        GeometryReader { geometry in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(JustifiedRows.build(store.results, width: geometry.size.width - 44,
                                                targetHeight: store.gridItemSize * 0.78, spacing: 14)) { row in
                        HStack(spacing: 14) {
                            ForEach(row.items) { item in
                                FocusableGridCard(
                                    item: item,
                                    selected: store.selectedIDs.contains(item.id),
                                    store: store,
                                    open: { withAnimation(.easeOut(duration: 0.18)) { expandedItemID = item.id } }
                                )
                                .frame(width: item.tileAspectRatio * row.height, height: row.height)
                            }
                        }
                    }
                }
                .padding(22)
            }
        }
    }

    private var expandedItem: MediaItem? {
        guard let expandedItemID else { return nil }
        return store.results.first { $0.id == expandedItemID }
    }

    private var largePreviews: some View {
        ScrollView {
            LazyVStack(spacing: 18) {
                ForEach(store.results) { item in
                    LargePreviewCard(
                        item: item,
                        selected: store.selectedIDs.contains(item.id),
                        toggle: { store.toggle(item) },
                        preview: { store.selectedPreview = item },
                        store: store
                    )
                }
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
            .padding(22)
        }
    }

    private var list: some View {
        List(store.results) { item in
            MediaListRow(
                item: item,
                selected: store.selectedIDs.contains(item.id),
                toggle: { store.toggle(item) },
                preview: { store.selectedPreview = item },
                store: store
            )
        }
        .listStyle(.inset)
    }

    private var atlas: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if store.clusters.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "map").font(.largeTitle).foregroundStyle(.secondary)
                        Text("Atlas ještě není vytvořený").font(.headline)
                        Text("Zmapujte výsledky do vizuálních větví a rychle uvidíte převahu i mezery.").foregroundStyle(.secondary)
                        Button("Vytvořit atlas", action: store.buildAtlas)
                    }.frame(maxWidth: .infinity, minHeight: 360)
                } else {
                    ForEach(store.clusters) { cluster in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack { Text(cluster.title).font(.headline); Text(cluster.confidence).foregroundStyle(.secondary); Spacer() }
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 10) {
                                    ForEach(cluster.items) { item in
                                        MediaCard(item: item, selected: store.selectedIDs.contains(item.id), imageHeight: 150, toggle: { store.toggle(item) }, preview: { store.selectedPreview = item }, store: store)
                                            .frame(width: 170)
                                    }
                                }
                            }
                        }
                    }
                }
            }.padding(20)
        }
    }
}

/// Načte první funkční URL ze seznamu; když selžou všechny, ohlásí to a
/// nadřazený view kartu odstraní (žádné šedé placeholder dlaždice).
private struct FallbackAsyncImage: View {
    let urls: [URL]
    var fill = true
    let onUnloadable: () -> Void
    @State private var index = 0

    var body: some View {
        if index < urls.count {
            AsyncImage(url: urls[index]) { phase in
                switch phase {
                case .success(let image):
                    if fill { image.resizable().scaledToFill() } else { image.resizable().scaledToFit() }
                case .failure:
                    Color.clear.onAppear {
                        if index + 1 < urls.count { index += 1 } else { onUnloadable() }
                    }
                default: ProgressView()
                }
            }
            .id(urls[index])
        } else {
            Color.clear
        }
    }
}

private extension MediaItem {
    /// Kandidátní URL pro zobrazení: CDN náhled, pak originál.
    var displayURLs: [URL] { previewURL == src ? [src] : [previewURL, src] }
    var listURLs: [URL] { thumbnailURL == src ? [src] : [thumbnailURL, src] }
}

private struct FocusableGridCard: View {
    let item: MediaItem
    let selected: Bool
    @Bindable var store: AppStore
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            FallbackAsyncImage(urls: item.displayURLs, onUnloadable: { store.discardUnloadable(item.id) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary)

            Button { store.toggle(item) } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selected ? Studio.surface : .white, selected ? Studio.text : .clear)
                    .shadow(radius: 3)
                    .padding(9)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovered || selected ? 1 : 0)
            .accessibilityLabel(selected ? "Zrušit výběr" : "Vybrat")
        }
        .overlay(alignment: .bottomLeading) { EvidenceTag(item: item, hovered: hovered).padding(6) }
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(selected ? Studio.text : Studio.outline.opacity(hovered ? 1 : 0.62), lineWidth: selected ? 3 : 1)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: open)
        .contextMenu { ItemMenu(item: item, store: store) }
        .focusable()
        .onKeyPress(.return) { open(); return .handled }
        .onKeyPress(.space) { store.toggle(item); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityAction { open() }
        .accessibilityLabel([item.displayTitle, item.evidence?.title].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Jak je obraz doložený. V klidu jen to, co si zaslouží pozornost; po najetí i důvod.
private struct EvidenceTag: View {
    let item: MediaItem
    let hovered: Bool

    var body: some View {
        if item.isSimilar {
            tag("Podobné", icon: "square.on.square")
        } else if let evidence = item.evidence {
            if hovered {
                tag("\(evidence.title): \(item.note ?? "")", icon: icon(evidence))
            } else if evidence != .probable {
                tag(evidence == .confirmed ? nil : evidence.title, icon: icon(evidence))
            }
        }
    }

    private func icon(_ evidence: Evidence) -> String {
        switch evidence {
        case .confirmed: "checkmark.seal.fill"
        case .probable: "seal"
        case .uncertain: "questionmark"
        }
    }

    private func tag(_ text: String?, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            if let text { Text(text).lineLimit(2) }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(.black.opacity(0.68), in: .rect(cornerRadius: 5))
    }
}

private struct ItemMenu: View {
    let item: MediaItem
    @Bindable var store: AppStore

    var body: some View {
        Button(store.selectedIDs.contains(item.id) ? "Zrušit výběr" : "Vybrat") { store.toggle(item) }
        Button("Náhled") { store.selectedPreview = item }
        Button("Hledat z tohoto obrazu") { store.pivotVisualSearch(from: item) }
        Divider()
        Button(store.steeringPositiveIDs.contains(item.id) ? "Odebrat pozitivní směr" : "Více tímto směrem") { store.togglePositiveSteering(item) }
        Button(store.steeringNegativeIDs.contains(item.id) ? "Odebrat negativní směr" : "Méně tímto směrem") { store.toggleNegativeSteering(item) }
        Button(store.canonIDs.contains(item.id) ? "Odebrat z vizuálního kánonu" : "Přidat do vizuálního kánonu") { store.toggleCanon(item) }
        Divider()
        Button("Zdroj a důvěryhodnost") { store.selectedInspection = item }
        if item.sourceURL != nil { Button("Otevřít původ") { store.openSource(item) } }
    }
}

private struct ExpandedGridStage: View {
    let item: MediaItem
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.24)
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
            AsyncImage(url: item.src) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .failure: Image(systemName: "photo.badge.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                default: ProgressView()
                }
            }
            .frame(maxWidth: 1120, maxHeight: 760)
            .padding(48)
            .background(.background, in: .rect(cornerRadius: 2))
            .shadow(color: .black.opacity(0.34), radius: 28, y: 12)
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
        }
        .padding(18)
    }
}

private struct MediaCard: View {
    let item: MediaItem; let selected: Bool; let imageHeight: Double; let toggle: () -> Void; let preview: () -> Void; @Bindable var store: AppStore
    @State private var isHovered = false
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            FallbackAsyncImage(urls: item.displayURLs, onUnloadable: { store.discardUnloadable(item.id) })
            .frame(height: imageHeight)
            .frame(maxWidth: .infinity)
            .background(.quaternary)
            if isHovered {
                LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom)
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.alt?.isEmpty == false ? item.alt! : "Bez popisu").lineLimit(1).font(.caption.weight(.medium))
                        Text([item.source, item.dimensions].compactMap { $0 }.joined(separator: " · ")).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: toggle) { Image(systemName: selected ? "checkmark.circle.fill" : "circle") }
                        .buttonStyle(.plain)
                }
                .padding(9)
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? Studio.text : Studio.outline.opacity(isHovered ? 1 : 0.62), lineWidth: selected ? 2 : 1) }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: preview)
        .contextMenu { ItemMenu(item: item, store: store) }
    }
}

private struct LargePreviewCard: View {
    let item: MediaItem; let selected: Bool; let toggle: () -> Void; let preview: () -> Void; @Bindable var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FallbackAsyncImage(urls: item.displayURLs, fill: false, onUnloadable: { store.discardUnloadable(item.id) })
            .frame(maxWidth: .infinity, minHeight: 260, maxHeight: 560)
            .background(.quaternary)
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture(perform: preview)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.alt?.isEmpty == false ? item.alt! : "Bez popisu").font(.headline).lineLimit(2)
                    Text([item.source, item.dimensions].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Vybrat", isOn: Binding(get: { selected }, set: { _ in toggle() }))
            }
        }
        .padding(14)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .contextMenu { ItemMenu(item: item, store: store) }
    }
}

private struct MediaListRow: View {
    let item: MediaItem; let selected: Bool; let toggle: () -> Void; let preview: () -> Void; @Bindable var store: AppStore

    var body: some View {
        HStack(spacing: 12) {
            FallbackAsyncImage(urls: item.listURLs, onUnloadable: { store.discardUnloadable(item.id) })
                .frame(width: 76, height: 58)
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.alt?.isEmpty == false ? item.alt! : "Bez popisu").lineLimit(1).font(.body.weight(.medium))
                Text([item.source, item.dimensions].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Vybrat", isOn: Binding(get: { selected }, set: { _ in toggle() })).labelsHidden()
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: preview)
        .contextMenu { ItemMenu(item: item, store: store) }
    }
}

private struct ActivityView: View {
    let logs: [String]
    var body: some View { ScrollViewReader { proxy in ScrollView { LazyVStack(alignment: .leading, spacing: 4) { ForEach(Array(logs.enumerated()), id: \.offset) { index, line in Text(line).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).id(index) } }.frame(maxWidth: .infinity, alignment: .leading).padding(12) }.frame(height: 150).background(Studio.nav).onChange(of: logs.count) { _, count in if count > 0 { proxy.scrollTo(count - 1) } } } }
}

private struct SuggestionRow: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Studio.body)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(hovered ? Studio.outlineFaint : .clear, in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
