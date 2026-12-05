import SwiftUI

/// 色（Mac の座の Theme に合わせる）
enum Theme {
    static let bg = Color(hex: 0xfbfaf8)
    static let card = Color.white
    static let line = Color(hex: 0xeeeeee)
    static let text = Color(hex: 0x222222)
    static let gray = Color(hex: 0x888888)
    static let gray2 = Color(hex: 0x999999)
    static let accent = Color(hex: 0xb5651d)
    static let her = Color(hex: 0xf0ede9)
    static let noticeBg = Color(hex: 0xf6efe6)
    static let noticeLine = Color(hex: 0xd9c9b4)
    static let noticeTitle = Color(hex: 0x8a4b0f)
    static let waitText = Color(hex: 0x9b1c1c)
    static let okText = Color(hex: 0x1f6b33)

    static func badge(_ k: BadgeKind) -> (bg: Color, fg: Color) {
        switch k {
        case .idle: return (Color(hex: 0xe4e4e4), Color(hex: 0x666666))
        case .run: return (Color(hex: 0xfdebd3), Color(hex: 0x8a4b0f))
        case .wait: return (Color(hex: 0xfbd5d5), Color(hex: 0x9b1c1c))
        case .done: return (Color(hex: 0xd9f0dd), Color(hex: 0x1f6b33))
        case .stop: return (Color(hex: 0xeadede), Color(hex: 0x7a5555))
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: 1)
    }
}

struct BadgeView: View {
    let badge: PhoneBadge
    var body: some View {
        let c = Theme.badge(badge.kind)
        Text(badge.text)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 2)
            .foregroundStyle(c.fg)
            .background(Capsule().fill(c.bg))
    }
}
