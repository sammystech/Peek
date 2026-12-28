import SwiftUI
import AppKit

/// Colors and type, from Brand.
enum Theme {
    static func dyn(_ c: (UInt32, UInt32)) -> Color {
        Color(nsColor: NSColor(name: nil) { a in NSColor(hex: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c.1 : c.0) })
    }
    static let accent = Color(nsColor: NSColor(hex: Brand.accent)), accentDeep = dyn(Brand.accentDeep)
    static let bg = dyn(Brand.bg), side = dyn(Brand.side), pressed = dyn(Brand.pressed), card = dyn(Brand.card), bubble = dyn(Brand.bubble)
    static let text = dyn(Brand.text), sub = dyn(Brand.sub), line = dyn(Brand.line), hover = dyn(Brand.hover), code = dyn(Brand.side)

    static func registerFonts() {
        guard !Brand.fonts.isEmpty else { return }
        for f in Brand.fonts { CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: f) as CFURL, .process, nil) }
        let all = NSFontManager.shared.availableFontFamilies
        sansFamily = all.first { $0.hasPrefix(Brand.sans) }; serifFamily = all.first { $0.hasPrefix(Brand.serif) }
    }
    static var sansFamily: String?
    static var serifFamily: String?
    private static var cache: [String: Font] = [:]
    /// Sets weight and optical size by hand. Left alone, the serif picks its tightly spaced headline cut.
    static func face(_ family: String?, _ s: CGFloat, _ w: CGFloat, italic: Bool, body: CGFloat) -> Font? {
        guard let family else { return nil }
        let key = "\(family)\(s)-\(w)\(italic)"
        if let f = cache[key] { return f }
        var d = NSFontDescriptor(fontAttributes: [.family: family])
        if italic { d = d.withSymbolicTraits(.italic) }
        d = d.addingAttributes([.variation: [2003265652: w, 1869640570: body]])
        guard let f = NSFont(descriptor: d, size: s) else { return nil }
        cache[key] = Font(f); return cache[key]
    }
    private static func n(_ w: Font.Weight) -> CGFloat { w == .bold ? 700 : w == .semibold ? 600 : w == .medium ? 500 : 400 }
    static func sans(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font {
        face(sansFamily, s, n(w), italic: false, body: min(max(s, 12), 16)) ?? .system(size: s, weight: w)
    }
    static func serif(_ s: CGFloat, _ w: Font.Weight = .regular, italic: Bool = false) -> Font {
        face(serifFamily, s, n(w), italic: italic, body: s > 20 ? s : 16) ?? (italic ? .system(size: s, weight: w, design: .serif).italic() : .system(size: s, weight: w, design: .serif))
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// The mark inside viewfinder corners: used for the menu bar and the app icon.
struct PeekMark: View {
    var size: CGFloat
    var body: some View {
        ZStack {
            Mark().frame(width: size * 0.62, height: size * 0.62)
            Corners(len: 0.24, radius: 0.2).stroke(style: .init(lineWidth: size * 0.085, lineCap: .round, lineJoin: .round))
                .padding(size * 0.05)
        }.frame(width: size, height: size)
    }
}

struct Corners: Shape {
    var len: CGFloat, radius: CGFloat
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height), l = s * len, q = s * radius
        var p = Path()
        for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.maxX, r.maxY, -1.0, -1.0), (r.minX, r.maxY, 1.0, -1.0)] {
            p.move(to: CGPoint(x: x, y: y + dy * l))
            p.addLine(to: CGPoint(x: x, y: y + dy * q))
            p.addQuadCurve(to: CGPoint(x: x + dx * q, y: y), control: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + dx * l, y: y))
        }
        return p
    }
}

struct AppIconArt: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous).fill(Color(nsColor: NSColor(hex: Brand.accent)))
                .frame(width: 824, height: 824)
            PeekMark(size: 500).foregroundStyle(Color(nsColor: NSColor(hex: 0xFAF9F5)))
        }.frame(width: 1024, height: 1024)
    }
}
