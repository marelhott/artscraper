import Foundation

/// Řádky se společnou výškou a zachovaným poměrem stran. Počítá se z dat,
/// takže `LazyVStack` vytvoří jen to, co je vidět.
enum JustifiedRows {
    struct Row: Identifiable {
        let items: [MediaItem]
        let height: CGFloat
        var id: FlexibleID { items[0].id }
    }

    static func build(_ items: [MediaItem], width: CGFloat, targetHeight: CGFloat, spacing: CGFloat) -> [Row] {
        guard width > 0 else { return [] }
        var rows: [Row] = []
        var current: [MediaItem] = []
        var aspects: CGFloat = 0

        func flush(justified: Bool) {
            guard !current.isEmpty else { return }
            let free = width - spacing * CGFloat(current.count - 1)
            let fitted = free / aspects
            let height = justified ? min(targetHeight * 1.28, fitted) : min(targetHeight, fitted)
            rows.append(Row(items: current, height: height))
            current = []
            aspects = 0
        }

        for item in items {
            let next = aspects + item.tileAspectRatio
            if !current.isEmpty && next * targetHeight + spacing * CGFloat(current.count) > width { flush(justified: true) }
            current.append(item)
            aspects += item.tileAspectRatio
        }
        flush(justified: false)
        return rows
    }
}

extension MediaItem {
    var tileAspectRatio: CGFloat {
        guard let resolution, resolution.count >= 2, resolution[0] > 0, resolution[1] > 0 else { return 1 }
        return max(0.2, min(5, CGFloat(resolution[0]) / CGFloat(resolution[1])))
    }
}
