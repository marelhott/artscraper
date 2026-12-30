import SwiftUI

/// Vstupní pole dole uprostřed: text, nebo předlohy, a spuštění.
struct PromptBar: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false

    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.mode == .text {
                TextField("Umělec, téma nebo adresa nástěnky", text: $store.query)
                    .accessibilityLabel("Hledaný výraz")
                    .focused($queryFocused)
                    .task { try? await Task.sleep(for: .milliseconds(300)); queryFocused = true }
                    .textFieldStyle(.plain)
                    .font(Studio.body)
                    .onSubmit(store.startSearch)
                    .padding(.horizontal, 2)
            } else if store.references.isEmpty {
                Text("Přidejte obrázek nebo ho sem přetáhněte")
                    .font(Studio.body)
                    .foregroundStyle(Studio.textSecondary)
                    .padding(.horizontal, 2)
            } else {
                references
            }

            HStack(spacing: 6) {
                Button {
                    store.addVisualImages()
                    if !store.references.isEmpty { store.mode = .image }
                } label: { Image(systemName: "plus") }
                    .buttonStyle(StudioButtonStyle())
                    .help("Přidat obrázek jako předlohu")
                    .accessibilityLabel("Přidat obrázek")
                if store.mode == .text { styleChips }
                Spacer(minLength: 0)
                if store.canStopSearch {
                    Button(action: store.stopSearch) { Label("Zastavit", systemImage: "stop.fill") }
                        .buttonStyle(StudioButtonStyle())
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button(action: store.startSearch) { Text("Hledat  ⌘↩") }
                        .buttonStyle(StudioButtonStyle(prominent: true))
                        .disabled(!store.canSearch)
                }
            }
        }
        .padding(12)
        .background(Studio.container, in: .rect(cornerRadius: Studio.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Studio.radius)
                .strokeBorder(isDropTargeted ? Studio.text : Studio.outlineFaint, lineWidth: isDropTargeted ? 1.5 : 1)
        }
        .shadow(color: .black.opacity(0.067), radius: 13, y: 10)
        .frame(maxWidth: 900)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: drop)
    }

    private var styleChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.styles, id: \.self) { style in
                    let isOn = store.selectedStyles.contains(style)
                    Button {
                        if isOn { store.selectedStyles.remove(style) } else { store.selectedStyles.insert(style) }
                    } label: {
                        Label(style.capitalized, systemImage: isOn ? "checkmark" : "plus")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(StudioButtonStyle(prominent: isOn))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
    }

    private var references: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.references) { reference in
                    let isActive = store.activeReference?.id == reference.id
                    Button { store.selectReference(reference.id) } label: {
                        AsyncImage(url: reference.url) { $0.resizable().scaledToFill() } placeholder: { Studio.containerHigh }
                            .frame(width: 56, height: 56)
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(isActive ? Studio.text : Studio.outline, lineWidth: isActive ? 2 : 1) }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Předloha \(reference.url.lastPathComponent)")
                    .contextMenu { Button("Odebrat") { store.removeReference(reference.id) } }
                    .overlay(alignment: .topTrailing) {
                        Button { store.removeReference(reference.id) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(.black.opacity(0.72), in: .circle)
                                .overlay { Circle().strokeBorder(.white.opacity(0.85)) }
                                .padding(3)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Odebrat obrázek")
                        .accessibilityLabel("Odebrat předlohu \(reference.url.lastPathComponent)")
                    }
                }
            }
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
