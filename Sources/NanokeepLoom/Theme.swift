import AppKit
import LoomUI

private func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

private func ink(_ alpha: CGFloat) -> CGColor { color(0x000000, alpha) }
private func paper(_ alpha: CGFloat) -> CGColor { color(0xffffff, alpha) }

private func palette(base: LoomTheme, _ tokens: [String: CGColor]) -> LoomTheme {
    var colors = base.colors
    colors.merge(tokens) { _, new in new }
    return LoomTheme(colors: colors, isDark: base.isDark)
}

let nanokeepLight = palette(base: .light, [
    "background": color(0xf6f5f8), "card": color(0xffffff), "surface": color(0xf6f5f8),
    "text": ink(0.86), "muted": ink(0.52), "secondary": ink(0.52), "faint": ink(0.28),
    "separator": ink(0.09), "fill": ink(0.05), "fill2": ink(0.08), "alt": ink(0.022), "hover": color(0xe2e1e4),
    "accent": color(0x9536d6), "accentHover": color(0x8530c0), "accentSoft": color(0x9536d6, 0.12), "accentText": color(0xffffff),
    "sand": color(0xc9853a), "lime": color(0x5e9a2c), "red": color(0xff3b30), "yellow": color(0xf5a623),
    "glassTint": color(0x9536d6, 0.04), "track": ink(0.08), "overlay": ink(0.28),
])

let nanokeepDark = palette(base: .dark, [
    "background": color(0x252229), "card": color(0x1e1c21), "surface": color(0x252229),
    "text": paper(0.88), "muted": paper(0.55), "secondary": paper(0.55), "faint": paper(0.26),
    "separator": paper(0.09), "fill": paper(0.06), "fill2": paper(0.1), "alt": paper(0.025), "hover": color(0x3b383e),
    "accent": color(0xb66bf0), "accentHover": color(0xc384f3), "accentSoft": color(0xb66bf0, 0.18), "accentText": color(0x1a0b26),
    "sand": color(0xeabd86), "lime": color(0xabd86f), "red": color(0xff453a), "yellow": color(0xffd60a),
    "glassTint": color(0xb66bf0, 0.06), "track": paper(0.1), "overlay": ink(0.5),
])

func nanokeepTheme(for appearance: NSAppearance) -> LoomTheme {
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? nanokeepDark : nanokeepLight
}
