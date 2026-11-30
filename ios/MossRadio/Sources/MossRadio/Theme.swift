import SwiftUI
import UIKit

// The look: Obsidian's default greys, like the PC reader (moss/index.html),
// with moss green where Obsidian uses purple. Dark and light follow the
// phone's setting.

extension UIColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255,
                  alpha: alpha)
    }

    /// One colour for dark mode, another for light.
    static func moss(_ dark: UInt32, _ light: UInt32, alpha: CGFloat = 1) -> UIColor {
        return UIColor { traits in
            traits.userInterfaceStyle == .light ? UIColor(rgb: light, alpha: alpha) : UIColor(rgb: dark, alpha: alpha)
        }
    }
}

enum Theme {
    // UIKit versions (for the article text, which is drawn by UIKit).
    static let uiBg = UIColor.moss(0x1C1C1C, 0xFFFFFF)
    static let uiBgAlt = UIColor.moss(0x232323, 0xFAFAFA)
    static let uiBg2 = UIColor.moss(0x282828, 0xF6F6F6)
    static let uiField = UIColor.moss(0x2E2E2E, 0xEFEFEF)
    static let uiBorder = UIColor.moss(0x333333, 0xE4E4E4)
    static let uiBorder2 = UIColor.moss(0x3F3F3F, 0xDADADA)
    static let uiText = UIColor.moss(0xDADADA, 0x222222)
    static let uiMuted = UIColor.moss(0xB3B3B3, 0x5C5C5C)
    static let uiFaint = UIColor.moss(0x8C8C8C, 0x707070)
    static let uiAccent = UIColor.moss(0x72C083, 0x2A7F41)
    static let uiAccentDim = UIColor.moss(0x72C083, 0x2A7F41, alpha: 0.72)
    static let uiOrange = UIColor.moss(0xE9973F, 0xD96A00)
    static let uiMark = UIColor.moss(0xE0DE71, 0xE0AC00, alpha: 0.28)       // find-in-page matches
    static let uiOnAccent = UIColor.moss(0x0F2614, 0xFFFFFF)

    static let bg = Color(uiBg)
    static let bgAlt = Color(uiBgAlt)
    static let bg2 = Color(uiBg2)
    static let field = Color(uiField)
    static let border = Color(uiBorder)
    static let border2 = Color(uiBorder2)
    static let text = Color(uiText)
    static let muted = Color(uiMuted)
    static let faint = Color(uiFaint)
    static let accent = Color(uiAccent)
    static let accentDim = Color(uiAccentDim)
    static let orange = Color(uiOrange)
    static let mark = Color(uiMark)
    static let onAccent = Color(uiOnAccent)
    static let tint = Color(UIColor.moss(0x72C083, 0x2A7F41, alpha: 0.12))
    static let receiving = Color(UIColor.moss(0x1F2A21, 0xEEF7F0))
    static let receivingEdge = Color(UIColor.moss(0x72C083, 0x2A7F41, alpha: 0.24))
    static let green = Color(UIColor.moss(0x44CF6E, 0x08B94E))
    static let red = Color(UIColor.moss(0xFB464C, 0xE93147))
}

/// The old name, still used by the range-test map.
let mossGreen = Theme.accent

extension View {
    /// A grouped list on MOSS's background instead of the system grey.
    func mossList() -> some View {
        self.scrollContentBackground(.hidden)
            .background(Theme.bg)
    }

    /// Rows of a grouped list, as cards one shade lighter than the background.
    func mossRows() -> some View {
        self.listRowBackground(Theme.bgAlt)
    }
}

/// "WIKIPEDIA", "FROM THE SEED VAULT ... 12 s over radio": a small heading over a group.
struct GroupTitle: View {
    let text: String
    var icon: String? = nil
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 7) {
            if let i = icon {
                Image(systemName: i)
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(text.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .kerning(0.6)
            Spacer(minLength: 8)
            if let t = trailing {
                Text(t)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.faint)
            }
        }
        .foregroundStyle(Theme.muted)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }
}

/// "saved", "read later": a little outlined pill.
struct Badge: View {
    let text: String
    var color: Color = Theme.accent

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .overlay(Capsule().stroke(Theme.border2, lineWidth: 1))
    }
}

/// A button that fills the width: the main action (green) or a quiet one.
struct WideButton: View {
    let title: String
    var detail: String? = nil
    let icon: String
    var primary = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16.5, weight: .semibold))
                    if let d = detail {
                        Text(d)
                            .font(.system(size: 13))
                            .opacity(primary ? 0.8 : 1)
                            .foregroundStyle(primary ? Theme.onAccent : Theme.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(primary ? Theme.onAccent : Theme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(primary ? Theme.accent : Theme.field, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(primary ? Theme.accent : Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// A rounded card one shade lighter than the background.
struct CardBackground: ViewModifier {
    var radius: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .background(Theme.bgAlt, in: RoundedRectangle(cornerRadius: radius))
    }
}

extension View {
    func card(_ radius: CGFloat = 10) -> some View {
        modifier(CardBackground(radius: radius))
    }
}
