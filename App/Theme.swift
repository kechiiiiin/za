import SwiftUI
import AppKit
import ZaCore

/// 文字の大きさの倍率（⌘+／⌘-／⌘0・UserDefaults に覚える）。既定は少し大きめ
final class ZaFont: ObservableObject {
    static let shared = ZaFont()
    private static let key = "zaFontScale"
    static let steps: [CGFloat] = [1.0, 1.15, 1.3, 1.45, 1.6, 1.75]
    static let defaultIndex = 1 // 1.15（既定）

    @Published private(set) var scale: CGFloat

    private init() {
        let saved = UserDefaults.standard.double(forKey: Self.key)
        scale = Self.steps.first { abs($0 - saved) < 0.001 } ?? Self.steps[Self.defaultIndex]
    }

    func bigger() { move(1) }
    func smaller() { move(-1) }
    func reset() { apply(Self.steps[Self.defaultIndex]) }

    private func move(_ d: Int) {
        let i = Self.steps.firstIndex(of: scale) ?? Self.defaultIndex
        apply(Self.steps[min(Self.steps.count - 1, max(0, i + d))])
    }

    private func apply(_ v: CGFloat) {
        scale = v
        UserDefaults.standard.set(Double(v), forKey: Self.key)
    }
}

/// 色と文字（触れるモック「座の試作」に合わせる）
enum Theme {
    static let bg = Color(hex: 0xfbfaf8)
    static let side = Color(hex: 0xf1eee9)
    static let sel = Color(hex: 0xe3d0b9)
    static let hover = Color(hex: 0xe9e2d8)
    static let line = Color(hex: 0xdddddd)
    static let faint = Color(hex: 0xeeeeee)
    static let text = Color(hex: 0x222222)
    static let gray = Color(hex: 0x888888)
    static let gray2 = Color(hex: 0x999999)
    static let accent = Color(hex: 0xb5651d)
    static let her = Color(hex: 0xf0ede9)
    static let worker = Color(hex: 0xf4efe8)
    static let chip = Color(hex: 0xf1e4d4)
    static let link = Color(hex: 0x2563eb)
    static let hestiaBorder = Color(hex: 0xe3d3c0)
    static let waitText = Color(hex: 0x9b1c1c)
    static let okText = Color(hex: 0x1f6b33)
    static let hit = Color(hex: 0xffe58a)

    static func badgeColors(_ k: Badge.Kind) -> (bg: Color, fg: Color) {
        switch k {
        case .idle: return (Color(hex: 0xe4e4e4), Color(hex: 0x666666))
        case .run: return (Color(hex: 0xfdebd3), Color(hex: 0x8a4b0f))
        case .wait: return (Color(hex: 0xfbd5d5), Color(hex: 0x9b1c1c))
        case .done: return (Color(hex: 0xd9f0dd), Color(hex: 0x1f6b33))
        case .stop: return (Color(hex: 0xeadede), Color(hex: 0x7a5555))
        }
    }

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * ZaFont.shared.scale, weight: weight)
    }

    static func mono(_ size: CGFloat) -> Font {
        .system(size: size * ZaFont.shared.scale, design: .monospaced)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: 1)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

struct BadgeView: View {
    let badge: Badge
    var body: some View {
        let c = Theme.badgeColors(badge.kind)
        Text(badge.text)
            .font(Theme.font(10, .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 1)
            .foregroundStyle(c.fg)
            .background(Capsule().fill(c.bg))
    }
}

/// マウスを載せたときだけ色を変える行
struct HoverBackground: ViewModifier {
    let selected: Bool
    var radius: CGFloat = 7
    var base: Color = .clear
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius)
                .fill(selected ? Theme.sel : (hovering ? Theme.hover : base)))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverRow(selected: Bool, radius: CGFloat = 7, base: Color = .clear) -> some View {
        modifier(HoverBackground(selected: selected, radius: radius, base: base))
    }
}

/// 枠つきの小さなボタン（「☰ ページ」「しまう ▸」など）
struct SmallButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.font(11)).foregroundStyle(Color(hex: 0x555555))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line, lineWidth: 1))
        }.buttonStyle(.plain)
    }
}

/// 文字だけのリンク風ボタン
struct TextLink: View {
    let title: String
    var color: Color = Theme.accent
    var size: CGFloat = 11
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.font(size)).foregroundStyle(color).lineLimit(1).fixedSize()
        }.buttonStyle(.plain)
    }
}
