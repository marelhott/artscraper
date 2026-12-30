import SwiftUI

/// Náhled předlohy s výřezem taženým myší. Souřadnice jsou vždy uvnitř obrázku.
struct CropEditor: View {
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
