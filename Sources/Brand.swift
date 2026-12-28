import SwiftUI

#if !PRIVATE_BRAND
/// Name, colors and mark. Change these to make Peek your own.
enum Brand {
    static let name = "Peek", folder = ".peek", id = "Peek"
    static var person: String { NSFullUserName().components(separatedBy: " ").first ?? "" }
    static let accent: UInt32 = 0x12876B, accentDeep: (UInt32, UInt32) = (0x0C7259, 0x1B9A7B)
    static let bg: (UInt32, UInt32) = (0xFAFBFA, 0x202322), side: (UInt32, UInt32) = (0xF1F4F2, 0x191B1A), pressed: (UInt32, UInt32) = (0xDEE4E1, 0x101211)
    static let card: (UInt32, UInt32) = (0xFFFFFF, 0x2A2E2C), bubble: (UInt32, UInt32) = (0xE9EEEB, 0x121413), text: (UInt32, UInt32) = (0x131615, 0xF4F7F5)
    static let sub: (UInt32, UInt32) = (0x55605B, 0xA6B0AB), line: (UInt32, UInt32) = (0xD9E0DC, 0x3B413E), hover: (UInt32, UInt32) = (0xE8EDEA, 0x343937)
    static let loops = false   // false: the voice mark is a ring of moving bars
    static let plan = false    // false: Connect uses Anthropic's Console sign-in. Apps for other people may not offer Claude plan sign-in.
    static let fonts: [String] = [], sans = "", serif = ""   // empty: the system's own fonts
}

/// Peek's mark: an eye glancing up and to the side.
struct Mark: Shape {
    func path(in r: CGRect) -> Path {
        let R = min(r.width, r.height) / 2, c = CGPoint(x: r.midX, y: r.midY)
        let ring = Path(ellipseIn: CGRect(x: c.x - R * 0.88, y: c.y - R * 0.88, width: R * 1.76, height: R * 1.76)).strokedPath(.init(lineWidth: R * 0.24))
        var p = ring; p.addEllipse(in: CGRect(x: c.x - R * 0.1, y: c.y - R * 0.56, width: R * 0.66, height: R * 0.66)); return p
    }
}
#endif
