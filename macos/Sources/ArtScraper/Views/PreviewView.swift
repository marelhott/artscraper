import AppKit
import SwiftUI

struct PreviewView: View {
    let item: MediaItem
    let selected: Bool
    let toggle: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    AsyncImage(url: item.src) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        ProgressView()
                    }
                    .frame(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
                }
                .overlay {
                    ScrollWheelZoomSurface { delta in
                        zoom = min(4, max(0.5, zoom + delta * 0.0015))
                    }
                }
                .gesture(MagnificationGesture().onChanged { value in
                    zoom = min(4, max(0.5, value))
                })
            }
            .frame(minWidth: 620, minHeight: 480)

            HStack {
                Text(item.alt ?? "").lineLimit(2)
                Spacer()
                Button { zoom = max(0.5, zoom - 0.25) } label: { Image(systemName: "minus.magnifyingglass") }
                Text("\(Int(zoom * 100)) %").monospacedDigit().frame(width: 52)
                Button { zoom = min(4, zoom + 0.25) } label: { Image(systemName: "plus.magnifyingglass") }
                Button("1:1") { zoom = 1 }
                Button(selected ? "Vyřadit" : "Vybrat", action: toggle)
                Button("Zavřít") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .bottom])
        }
    }
}

private struct ScrollWheelZoomSurface: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelView {
        let view = ScrollWheelView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelView, context: Context) {
        nsView.onScroll = onScroll
    }
}

private final class ScrollWheelView: NSView {
    var onScroll: ((CGFloat) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event.scrollingDeltaY)
    }
}
