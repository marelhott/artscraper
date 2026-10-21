import SwiftUI

struct ResultsView: View {
    @Bindable var store: AppStore
    @State private var activityExpanded = false
    @State private var expandedItemID: FlexibleID?
    @Namespace private var gridNamespace

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                statusHeader
                Divider()
                if store.results.isEmpty { emptyState } else { resultsContent }
                if activityExpanded { ActivityView(logs: store.logs) }
            }
            if let item = expandedItem {
                ExpandedGridStage(item: item) {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { expandedItemID = nil }
                }
                .matchedGeometryEffect(id: item.id, in: gridNamespace, isSource: true)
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

    private var statusHeader: some View {
        HStack(spacing: 12) {
            Button(action: SidebarCommands.toggle) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Zobrazit nebo skrýt sidebar")
            Divider().frame(height: 16)
            if store.isSearching || store.isDownloading { ProgressView().controlSize(.small) }
            Text(store.statusText).font(.headline)
            if store.isSearching { ProgressView(value: store.progress).frame(maxWidth: 180) }
            Spacer()
            if !store.results.isEmpty {
                Button(action: store.goBackInResearch) { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.plain).help("Vrátit se v průzkumu")
                Button(action: store.applyVisualSteering) { Image(systemName: "wand.and.stars") }
                    .buttonStyle(.plain).help("Přerovnat podle směru a kánonu")
                    .disabled(store.steeringPositiveIDs.isEmpty && store.canonIDs.isEmpty)
                Button(action: store.buildAtlas) { Image(systemName: "map") }
                    .buttonStyle(.plain).help("Vytvořit Coverage Atlas")
            }
            ElegantSlider(
                value: $store.gridItemSize,
                range: 140...360,
                increment: 10,
                accessibilityLabel: "Velikost mřížky"
            )
            .frame(width: 170)
            .disabled(store.displayMode != .grid)
            .opacity(store.displayMode == .grid ? 1 : 0.35)
            HStack(spacing: 13) {
                ForEach(ResultsDisplayMode.allCases) { mode in
                    Button { store.displayMode = mode } label: {
                        Image(systemName: mode.icon)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(store.displayMode == mode ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(mode.title)
                }
            }
            if !store.results.isEmpty {
                Text("\(store.selectedIDs.count) z \(store.results.count)").foregroundStyle(.secondary)
                Button("Vše", action: store.selectAll).buttonStyle(.link)
                Button("Nic", action: store.deselectAll).buttonStyle(.link)
            }
            Divider().frame(height: 16)
            Button(action: store.downloadSelected) {
                Image(systemName: "arrow.down").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
            .help("Stáhnout vybrané")
            .disabled(store.selectedIDs.isEmpty || store.isDownloading)
            .keyboardShortcut("d", modifiers: .command)
            Menu {
                Button("Předat do Eagle", action: store.sendSelectedToEagle)
                Button("Otevřít v PureRef", action: store.sendSelectedToPureRef)
            } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 14, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .help("Předat vybrané reference")
            .disabled(store.selectedIDs.isEmpty || store.isDownloading)
            Button(action: store.revealOutput) {
                Image(systemName: "folder").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
            .help("Zobrazit složku")
            Button { activityExpanded.toggle() } label: {
                Image(systemName: "text.alignleft").font(.system(size: 14, weight: .medium))
            }
            .buttonStyle(.plain)
            .help("Aktivita")
        }.padding(.horizontal, 14).frame(height: 44)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Najděte vizuální reference", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("Zadejte umělce nebo Pinterest URL. Výsledky se objeví v nativní galerii.")
        } actions: {
            Button("Spustit hledání", action: store.startSearch).disabled(!store.canSearch)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        ScrollView {
            JustifiedGridLayout(targetRowHeight: store.gridItemSize * 0.78, spacing: 14) {
                ForEach(store.results) { item in
                    FocusableGridCard(
                        item: item,
                        selected: store.selectedIDs.contains(item.id),
                        isExpanded: expandedItemID == item.id,
                        toggleSelection: { store.toggle(item) },
                        open: {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                expandedItemID = expandedItemID == item.id ? nil : item.id
                            }
                        },
                        discard: { store.discardUnloadable(item.id) }
                    )
                    .tileAspectRatio(item.tileAspectRatio)
                    .matchedGeometryEffect(id: item.id, in: gridNamespace, isSource: expandedItemID != item.id)
                    .opacity(expandedItemID == nil || expandedItemID == item.id ? 1 : 0.24)
                    .scaleEffect(expandedItemID == nil || expandedItemID == item.id ? 1 : 0.96)
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.88), value: store.gridItemSize)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: expandedItemID)
            .padding(22)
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

private extension MediaItem {
    var tileAspectRatio: CGFloat {
        guard let resolution, resolution.count >= 2, resolution[1] > 0 else { return 1 }
        return CGFloat(resolution[0]) / CGFloat(resolution[1])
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
    let isExpanded: Bool
    let toggleSelection: () -> Void
    let open: () -> Void
    let discard: () -> Void
    @State private var hovered = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            FallbackAsyncImage(urls: item.displayURLs, onUnloadable: discard)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary)

            if hovered || selected {
                Button(action: toggleSelection) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                        .shadow(radius: 3)
                }
                .buttonStyle(.plain)
                .padding(9)
            }
        }
        .clipShape(.rect(cornerRadius: isExpanded ? 2 : 10))
        .overlay {
            RoundedRectangle(cornerRadius: isExpanded ? 2 : 10)
                .stroke(selected ? Color.accentColor : ArtScraperTheme.cardBorder.opacity(hovered ? 1 : 0.62), lineWidth: selected ? 2 : 1)
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: open)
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
            // Procenta vizuální shody (visual search re-ranking) — tenký bílý font bez pozadí.
            if let pct = item.matchPercent {
                Text(String(format: "%.0f%%", pct))
                    .font(.system(size: 10))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(6)
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : ArtScraperTheme.cardBorder.opacity(isHovered ? 1 : 0.62), lineWidth: selected ? 2 : 1) }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: preview)
        .contextMenu { researchMenu; Button(selected ? "Vyřadit" : "Vybrat", action: toggle); Button("Náhled", action: preview) }
    }

    @ViewBuilder private var researchMenu: some View {
        Button(store.steeringPositiveIDs.contains(item.id) ? "Odebrat pozitivní směr" : "Více tímto směrem") { store.togglePositiveSteering(item) }
        Button(store.steeringNegativeIDs.contains(item.id) ? "Odebrat negativní směr" : "Méně tímto směrem") { store.toggleNegativeSteering(item) }
        Button(store.canonIDs.contains(item.id) ? "Odebrat z vizuálního kánonu" : "Přidat do vizuálního kánonu") { store.toggleCanon(item) }
        Divider()
        Button("Hledat z tohoto obrazu") { store.pivotVisualSearch(from: item) }
        Button("Zdroj a důvěryhodnost") { store.selectedInspection = item }
        if item.sourceURL != nil { Button("Otevřít původ", action: { store.openSource(item) }) }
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
        .contextMenu { Button("Více tímto směrem") { store.togglePositiveSteering(item) }; Button("Hledat z tohoto obrazu") { store.pivotVisualSearch(from: item) }; Button("Zdroj a důvěryhodnost") { store.selectedInspection = item } }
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
        .contextMenu { Button("Více tímto směrem") { store.togglePositiveSteering(item) }; Button("Méně tímto směrem") { store.toggleNegativeSteering(item) }; Button("Hledat z tohoto obrazu") { store.pivotVisualSearch(from: item) }; Button("Zdroj a důvěryhodnost") { store.selectedInspection = item }; Button(selected ? "Vyřadit" : "Vybrat", action: toggle) }
    }
}

private struct ActivityView: View {
    let logs: [String]
    var body: some View { ScrollViewReader { proxy in ScrollView { LazyVStack(alignment: .leading, spacing: 4) { ForEach(Array(logs.enumerated()), id: \.offset) { index, line in Text(line).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).id(index) } }.frame(maxWidth: .infinity, alignment: .leading).padding(12) }.frame(height: 150).background(ArtScraperTheme.activityBackground).onChange(of: logs.count) { _, count in if count > 0 { proxy.scrollTo(count - 1) } } } }
}
