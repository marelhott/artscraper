import SwiftUI

struct SidebarView: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false
    @State private var filtersExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Hledat podle", selection: $store.mode) {
                ForEach(SearchMode.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(14)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch store.mode {
                    case .text: textSearch
                    case .image: imageSearch
                    }
                    amount
                    DisclosureGroup("Filtry", isExpanded: $filtersExpanded) { filters.padding(.top, 10) }
                        .fontWeight(.semibold)
                    folder
                }
                .padding([.horizontal, .bottom], 14)
            }

            Divider()
            actions.padding(14)
        }
        .font(.system(size: 12))
        .background(ArtScraperTheme.sidebarBackground)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: drop)
    }

    // MARK: - Podle jména nebo textu

    @ViewBuilder private var textSearch: some View {
        section("Co hledat") {
            field("Umělec, téma nebo adresa nástěnky", text: $store.query)
                .onSubmit(store.startSearch)
            toggle("Je to jméno autora", isOn: $store.isArtist)
            hint(store.isArtist
                 ? "Hledá víc variant dotazu a u každého obrazu ukáže, jak je autorství doložené."
                 : "Hledá přesně zadaný text bez posuzování autorství.")
            FlowLayout(spacing: 5) {
                ForEach(store.styles, id: \.self) { style in
                    let isOn = store.selectedStyles.contains(style)
                    Button(style.capitalized) {
                        if isOn { store.selectedStyles.remove(style) } else { store.selectedStyles.insert(style) }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isOn ? Color.accentColor.opacity(0.18) : ArtScraperTheme.raisedBackground, in: .capsule)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        section("Zdroje") {
            toggle("Pinterest", isOn: $store.usePinterest)
            toggle("Google obrázky", isOn: $store.useGoogle)
            if store.useGoogle && store.serpKey.isEmpty {
                SettingsLink { Text("Doplnit klíč SerpAPI v Nastavení") }
                    .buttonStyle(.link)
            }
        }
    }

    // MARK: - Podle obrázku

    @ViewBuilder private var imageSearch: some View {
        section("Předlohy") {
            Button(action: store.addVisualImages) {
                Label(store.references.isEmpty ? "Vybrat obrázky" : "Přidat další", systemImage: "photo.badge.plus")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, store.references.isEmpty ? 26 : 8)
                    .background(isDropTargeted ? Color.accentColor.opacity(0.14) : ArtScraperTheme.fieldBackground, in: .rect(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(isDropTargeted ? Color.accentColor : ArtScraperTheme.separator, style: .init(lineWidth: 1, dash: [3, 3]))
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if store.references.isEmpty {
                hint("Nebo sem obrázky přetáhněte. U každého si pak můžete označit výřez.")
            } else {
                referenceStrip
            }
        }

        if let reference = store.activeReference {
            section("Výřez") {
                CropEditor(reference: reference) { store.setCrop($0, for: reference.id) }
                    .id(reference.id)
                HStack {
                    Button("Navrhnout", action: store.suggestRegions)
                    Spacer()
                    Button("Celý obrázek") { store.setCrop(.full, for: reference.id) }
                        .disabled(reference.crop == .full)
                }
                .controlSize(.small)
                if store.suggestedRegions.count > 1 {
                    FlowLayout(spacing: 5) {
                        ForEach(Array(store.suggestedRegions.enumerated()), id: \.offset) { index, region in
                            Button("Oblast \(index + 1)") { store.setCrop(region, for: reference.id) }
                                .controlSize(.mini)
                        }
                    }
                }
                hint("Tažením myší označíte, co se má hledat.")
            }
        }

        section("Blízkost") {
            Slider(value: $store.looseness, in: 0...1) { Text("Blízkost") }
                minimumValueLabel: { Text("Těsná").font(.caption2) }
                maximumValueLabel: { Text("Volná").font(.caption2) }
                .labelsHidden()
            if store.references.count > 1 {
                Picker("Více předloh", selection: $store.visualCombinationMode) {
                    ForEach(VisualCombinationMode.allCases) { Text($0.title).tag($0) }
                }
                hint(store.visualCombinationMode.help)
            }
        }
    }

    private var referenceStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                ForEach(store.references) { reference in
                    let isActive = store.activeReference?.id == reference.id
                    Button { store.selectReference(reference.id) } label: {
                        AsyncImage(url: reference.url) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.2) }
                            .frame(width: 52, height: 52)
                            .clipShape(.rect(cornerRadius: 5))
                            .overlay { RoundedRectangle(cornerRadius: 5).stroke(isActive ? Color.accentColor : ArtScraperTheme.separator, lineWidth: isActive ? 2 : 1) }
                            .overlay(alignment: .bottomTrailing) {
                                if reference.crop != .full {
                                    Image(systemName: "crop").font(.system(size: 9)).padding(2).background(.regularMaterial, in: .circle)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(reference.url.lastPathComponent)
                    .accessibilityLabel("Předloha \(reference.url.lastPathComponent)")
                    .contextMenu { Button("Odebrat") { store.removeReference(reference.id) } }
                }
            }
            HStack {
                if let active = store.activeReference {
                    Button("Odebrat vybranou") { store.removeReference(active.id) }
                }
                Spacer()
                Button("Odebrat vše", action: store.clearReferences)
            }
            .controlSize(.small)
        }
    }

    // MARK: - Společné

    private var amount: some View {
        section("Počet výsledků") {
            HStack(spacing: 10) {
                ElegantSlider(
                    value: Binding(get: { Double(store.resultLimit) }, set: { store.resultLimit = Int($0) }),
                    range: 50...2000, increment: 50, accessibilityLabel: "Počet výsledků")
                Text(store.resultLimit.formatted()).monospacedDigit().foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            toggle("Vyloučit AI a kopie", isOn: $store.excludeAI)
            if store.mode == .text {
                toggle("Sloučit stejné obrázky", isOn: $store.deduplicate)
            }
            toggle("Jen nejvyšší rozlišení (30 %)", isOn: $store.highResolutionOnly)
            field("Musí obsahovat (čárkami)", text: $store.includeKeywords)
            field("Nesmí obsahovat", text: $store.excludeKeywords)
            number("Min. šířka (px)", value: $store.minimumWidth)
            number("Min. výška (px)", value: $store.minimumHeight)
            HStack {
                Text("Min. megapixely")
                Spacer()
                TextField("0", value: $store.minimumMegapixels, format: .number).frame(width: 74)
            }
            hint("0 znamená bez omezení. Rozměry, slova a AI se použijí při dalším hledání.")
        }
        .fontWeight(.regular)
    }

    private var folder: some View {
        section("Ukládat do") {
            Button(action: store.chooseOutputDirectory) {
                Label(store.outputDirectory, systemImage: "folder").lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    private var actions: some View {
        Group {
            if store.canStopSearch {
                Button(action: store.stopSearch) { Text("Zastavit hledání").frame(maxWidth: .infinity) }
                    .keyboardShortcut(".", modifiers: .command)
            } else {
                Button(action: store.startSearch) { Text("Spustit hledání").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.canSearch)
            }
        }
        .controlSize(.large)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).fontWeight(.semibold)
            content()
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.roundedBorder)
    }

    private func number(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", value: value, format: .number).frame(width: 74)
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                guard let url = object as? URL else { return }
                Task { @MainActor in
                    store.addVisualImageURLs([url])
                    if !store.references.isEmpty { store.mode = .image }
                }
            }
        }
        return true
    }
}

/// Náhled předlohy s výřezem taženým myší. Souřadnice jsou vždy uvnitř obrázku.
private struct CropEditor: View {
    let reference: VisualReference
    let onChange: (CropRect) -> Void
    @State private var image: NSImage?
    @State private var draft: CropRect?

    var body: some View {
        Group {
            if let image, image.size.width > 0 {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
                    .overlay { GeometryReader(content: overlay) }
                    .frame(maxWidth: .infinity, maxHeight: 220)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task {
            // Stejná orientace, jaká se pošle do hledání.
            guard let data = try? Data(contentsOf: reference.url),
                  let cg = ImageTools.orientedImage(data, maxSide: 700) else { return }
            image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }

    private func overlay(_ geometry: GeometryProxy) -> some View {
        let size = geometry.size
        let crop = draft ?? reference.crop
        let rect = CGRect(x: crop.x * size.width, y: crop.y * size.height, width: crop.w * size.width, height: crop.h * size.height)
        return ZStack {
            if crop != .full {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(rect)
                }
                .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                Rectangle().stroke(.white, lineWidth: 1.5).frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    func unit(_ v: CGFloat, _ length: CGFloat) -> Double { Double(min(max(v / max(1, length), 0), 1)) }
                    let x0 = unit(value.startLocation.x, size.width), y0 = unit(value.startLocation.y, size.height)
                    let x1 = unit(value.location.x, size.width), y1 = unit(value.location.y, size.height)
                    draft = CropRect(x: min(x0, x1), y: min(y0, y1), w: abs(x1 - x0), h: abs(y1 - y0))
                }
                .onEnded { _ in
                    if let draft { onChange(draft.clamped) }
                    draft = nil
                }
        )
        .accessibilityLabel("Výřez předlohy, tažením vyberte oblast")
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 260, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, point) in arrange(width: bounds.width, subviews: subviews).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        var points: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width, height: y + rowHeight), points)
    }
}
