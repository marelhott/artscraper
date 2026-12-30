import AppKit
import SwiftUI

/// Hodnoty převzaté ze stylů Google AI Studia (`--color-v3-*`, světlý | tmavý).
enum Studio {
    static let surface = dynamic(0xFCFCFC, 0x191919)
    static let container = dynamic(0xFFFFFF, 0x1F1F1F)
    static let containerHigh = dynamic(0xF7F7F7, 0x252525)
    static let containerHighest = dynamic(0xF3F3F3, 0x2A2A2A)
    static let nav = dynamic(0xF5F5F5, 0x1F1F1F)
    static let text = dynamic(0x1C1C1C, 0xD4D4D4)
    static let textSecondary = dynamic(0x1C1C1C, 0x8C8C8C, lightAlpha: 0.68)
    static let textDisabled = dynamic(0x1C1C1C, 0x575757, lightAlpha: 0.56)
    static let outline = dynamic(0x1C1C1C, 0x333333, lightAlpha: 0.17)
    static let outlineFaint = dynamic(0x1C1C1C, 0x262626, lightAlpha: 0.06)
    static let selection = dynamic(0x1C1C1C, 0xD4D4D4, lightAlpha: 0.08, darkAlpha: 0.10)

    static let sidebarWidth: CGFloat = 264
    static let assistantWidth: CGFloat = 320
    static let headerHeight: CGFloat = 64
    static let radius: CGFloat = 12

    static let body = Font.system(size: 14)
    static let bodyStrong = Font.system(size: 14, weight: .medium)
    static let small = Font.system(size: 12)
    static let hero = Font.system(size: 28, weight: .medium)

    private static func dynamic(_ light: Int, _ dark: Int, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? dark : light
            return NSColor(srgbRed: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                           blue: Double(value & 0xFF) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

/// Kulaté 32bodové tlačítko s ikonou.
struct IconButton: View {
    let icon: String
    let title: String
    var isOn = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(!enabled ? Studio.textDisabled : isOn ? Studio.text : Studio.textSecondary)
                .frame(width: 32, height: 32)
                .background(isOn ? Studio.selection : hovered && enabled ? Studio.outlineFaint : .clear, in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Obrysové tlačítko 32 bodů; `prominent` je plné tmavé.
struct StudioButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, prominent: prominent)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(Studio.bodyStrong)
                .lineLimit(1)
                .foregroundStyle(!enabled ? Studio.textDisabled : prominent ? Studio.surface : Studio.text)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(prominent && enabled ? Studio.text : hovered && enabled ? Studio.containerHigh : Studio.container,
                            in: .rect(cornerRadius: Studio.radius))
                .overlay { RoundedRectangle(cornerRadius: Studio.radius).strokeBorder(prominent && enabled ? .clear : Studio.outline) }
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}

/// Přepínač 34×20 s 15bodovým kolečkem.
struct StudioToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.12)) { configuration.isOn.toggle() }
        } label: {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 8)
                Capsule()
                    .fill(configuration.isOn ? Studio.text : Studio.containerHighest)
                    .overlay { Capsule().strokeBorder(configuration.isOn ? .clear : Studio.outline) }
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Studio.surface : Studio.textSecondary)
                            .frame(width: 15, height: 15)
                            .padding(.horizontal, 2.5)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

extension View {
    func studioField() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Studio.container, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Studio.outline) }
    }
}
