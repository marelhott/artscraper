import SwiftUI

/// Rows share a target height while every tile keeps the source image's aspect
/// ratio. This is the important distinction from an adaptive square grid:
/// changing the zoom recomputes complete rows instead of stretching cards.
private struct TileAspectRatioKey: LayoutValueKey {
    static let defaultValue: CGFloat = 1
}

extension View {
    func tileAspectRatio(_ value: CGFloat) -> some View {
        layoutValue(key: TileAspectRatioKey.self, value: max(0.2, value))
    }
}

struct JustifiedGridLayout: Layout {
    var targetRowHeight: CGFloat
    var spacing: CGFloat = 14

    struct Cache {
        var width: CGFloat = 0
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews, proposal: ProposedViewSize) {
        buildCache(&cache, subviews: subviews, width: proposal.width ?? 900)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 900
        buildCache(&cache, subviews: subviews, width: width)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        buildCache(&cache, subviews: subviews, width: bounds.width)
        for (index, subview) in subviews.enumerated() where index < cache.frames.count {
            let frame = cache.frames[index].offsetBy(dx: bounds.minX, dy: bounds.minY)
            subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    private func buildCache(_ cache: inout Cache, subviews: Subviews, width: CGFloat) {
        guard cache.width != width || cache.frames.count != subviews.count else { return }
        cache.width = width
        cache.frames = Array(repeating: .zero, count: subviews.count)

        var y: CGFloat = 0
        var row: [(index: Int, aspect: CGFloat)] = []
        var aspectTotal: CGFloat = 0

        func placeRow(_ entries: [(index: Int, aspect: CGFloat)], justified: Bool) {
            guard !entries.isEmpty else { return }
            let gaps = spacing * CGFloat(max(0, entries.count - 1))
            let naturalHeight = targetRowHeight
            let calculated = (width - gaps) / entries.reduce(0) { $0 + $1.aspect }
            let height = justified ? min(targetRowHeight * 1.28, max(targetRowHeight * 0.62, calculated)) : naturalHeight
            var x: CGFloat = 0
            for entry in entries {
                let tileWidth = entry.aspect * height
                cache.frames[entry.index] = CGRect(x: x, y: y, width: tileWidth, height: height)
                x += tileWidth + spacing
            }
            y += height + spacing
        }

        for index in subviews.indices {
            let aspect = subviews[index][TileAspectRatioKey.self]
            let nextTotal = aspectTotal + aspect
            let nextWidth = nextTotal * targetRowHeight + spacing * CGFloat(row.count)
            if !row.isEmpty && nextWidth > width {
                placeRow(row, justified: true)
                row = []
                aspectTotal = 0
            }
            row.append((index, aspect))
            aspectTotal += aspect
        }
        placeRow(row, justified: false)
        cache.height = max(0, y - spacing)
    }
}
