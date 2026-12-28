import SwiftUI

/// Sits beside System Settings while you allow something: what to press, an arrow on it, and a tile to drag in where the list takes one.
/// Following the window is based on jaywcjlove/PermissionFlow (MIT).
final class Guide: ObservableObject {
    static let shared = Guide()
    enum Stage { case list, dialog, done }
    @Published var stage = Stage.list
    @Published var what = "Accessibility"
    private var card: NSPanel?, arrow: NSPanel?, timer: Timer?, away = 0, doneAt: Date?

    /// The new list on 27.3 only takes apps through its + button.
    var plus: Bool { what == "Accessibility" && Access.byHand }
    private var allowed: Bool { what == "Accessibility" ? Access.trusted() : Setup.shared.canSee || Setup.shared.granted }

    func show(_ w: String) {
        what = w; stage = .list; doneAt = nil; away = 0; Setup.pane(w)
        if card == nil { card = panel(NSHostingView(rootView: GuideCard(g: self, again: { [weak self] in self.map { $0.show($0.what) } }, close: { [weak self] in self?.close() })), shadow: true) }
        if arrow == nil { arrow = panel(NSHostingView(rootView: GuideArrow()), shadow: false); arrow?.ignoresMouseEvents = true; arrow?.setContentSize(GuideArrow.size) }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 15, repeats: true) { [weak self] _ in self?.tick() }
    }
    func close() { timer?.invalidate(); timer = nil; card?.orderOut(nil); arrow?.orderOut(nil) }

    private func tick() {
        if allowed {
            if doneAt == nil { doneAt = Date(); stage = .done; arrow?.orderOut(nil); fit() }
            else if Date().timeIntervalSince(doneAt!) > 2, what == "Accessibility" { close() }
            return
        }
        guard let w = Self.settings() else {   // closed or in another space: step aside, come back with it
            away += 1; if away > 15 { card?.orderOut(nil); arrow?.orderOut(nil) }; if away > 9000 { close() }
            return
        }
        away = 0
        let s: Stage = w.dialog == nil ? .list : .dialog; if s != stage { stage = s }
        fit(); dock(w.main); if card?.isVisible == false { card?.orderFrontRegardless() }
        guard plus, let arrow else { self.arrow?.orderOut(nil); return }
        // Measured on 27.3: + is 281 points in and 12 to 31 up from the window's corner, depending on scrolling; the ring covers both. A warning's buttons are bottom right.
        let t = w.dialog.map { CGPoint(x: $0.maxX - 70, y: $0.minY + 28) } ?? CGPoint(x: w.main.minX + 281, y: w.main.minY + 22)
        arrow.setFrameOrigin(NSPoint(x: t.x - GuideArrow.tip.x, y: t.y - GuideArrow.tip.y)); if !arrow.isVisible { arrow.orderFrontRegardless() }
    }
    private func fit() {
        guard let card, let s = card.contentView?.fittingSize, s != card.frame.size else { return }
        card.setFrame(NSRect(x: card.frame.minX, y: card.frame.maxY - s.height, width: s.width, height: s.height), display: true)
    }
    private func dock(_ w: CGRect) {
        guard let card else { return }
        let s = card.frame.size, v = (NSScreen.screens.first { $0.frame.intersects(w) } ?? NSScreen.main)?.visibleFrame ?? w
        var x = w.maxX + 12; if x + s.width > v.maxX { x = w.minX - 12 - s.width }
        let p = NSPoint(x: min(max(x, v.minX + 8), v.maxX - s.width - 8).rounded(), y: min(max(w.maxY - s.height, v.minY + 8), v.maxY - s.height - 8).rounded())
        if card.frame.origin != p { card.setFrameOrigin(p) }
    }
    /// System Settings' main window and any warning on top of it. Window positions need no permission.
    static func settings() -> (main: CGRect, dialog: CGRect?)? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.processIdentifier,
              let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let top = NSScreen.screens.first?.frame.height ?? 0
        let f: [CGRect] = l.compactMap {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == pid, $0[kCGWindowLayer as String] as? Int == 0, let d = $0[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: d), r.width > 200, r.height > 120 else { return nil }
            return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        }
        guard let m = f.max(by: { $0.width * $0.height < $1.width * $1.height }), m.width > 320, m.height > 240 else { return nil }
        return (m, f.first { $0 != m && m.intersects($0) })
    }
    private func panel(_ v: NSView, shadow: Bool) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: v.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = v; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = shadow; p.level = .floating; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; return p
    }
}

struct GuideCard: View {
    @ObservedObject var g: Guide
    var again: () -> Void = {}, close: () -> Void = {}
    private var steps: [String] {
        if g.plus { return ["Click + where the arrow points, then \(Brand.name) in the menu. Not there? Click Choose App… and pick it in Applications.",
                            "Click Override System Protections.", "Click OK on each warning, then allow it."] }
        return ["Find \(Brand.name) in the list and switch it on.", "Not in the list? Drag this into it:"]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Mark().fill(Theme.accent).frame(width: 24, height: 24)
                Text(g.stage == .done ? "\(Brand.name) is allowed" : g.what == "Accessibility" ? "Let \(Brand.name) click and type for you" : "Let \(Brand.name) see your screen").font(Theme.sans(15, .semibold)).foregroundStyle(Theme.text)
            }
            if g.stage == .done {
                if g.what == "Accessibility" || Setup.shared.canSee { Text("All set. You can close System Settings.").font(Theme.sans(13)).foregroundStyle(Theme.sub) }
                else {
                    Text("One quick restart and it starts working.").font(Theme.sans(13)).foregroundStyle(Theme.sub)
                    Button { Setup.relaunch() } label: { Text("Restart \(Brand.name)").font(Theme.sans(13, .semibold)).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 7).background(Theme.accentDeep, in: RoundedRectangle(cornerRadius: 8, style: .continuous)) }.buttonStyle(.plain)
                }
            } else {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    let on = !g.plus || (g.stage == .list) == (i == 0)
                    HStack(alignment: .top, spacing: 9) {
                        Text("\(i + 1)").font(Theme.sans(11, .semibold)).foregroundStyle(on ? .white : Theme.sub).frame(width: 19, height: 19).background(on ? Theme.accentDeep : Theme.bubble, in: Circle())
                        Text(s).font(Theme.sans(13)).foregroundStyle(on ? Theme.text : Theme.sub).fixedSize(horizontal: false, vertical: true).padding(.top, 1)
                    }
                }
                if g.plus { warnings } else { tile }
                HStack { Pill("Open Settings again", again); Spacer(); Button("Not now", action: close).buttonStyle(.plain).font(Theme.sans(12.5)).foregroundStyle(Theme.sub) }
            }
        }
        .padding(16).frame(width: 330, alignment: .leading)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line))
    }
    private var tile: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().frame(width: 34, height: 34)
            Text(Brand.name).font(Theme.sans(14, .medium)).foregroundStyle(Theme.text); Spacer()
            Image(systemName: "hand.draw").foregroundStyle(Theme.sub)
        }
        .padding(10).background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent, style: .init(lineWidth: 1.5, dash: [5, 4])))
        .contentShape(Rectangle()).onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }.accessibilityLabel("Drag \(Brand.name) into the list")
    }
    /// Apple's warning lists what any allowed app could do. Keep these true.
    private var warnings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Apple shows the same strong warning for every app that can click for you. What \(Brand.name) does:").font(Theme.sans(12, .medium)).foregroundStyle(Theme.sub)
            ForEach(["Clicks and types only for something you asked for.", "Takes a screenshot when you ask, and sends it to the AI you connected.", "Watches for its ⌘ shortcut. Never saves what you type in other apps."], id: \.self) {
                Text($0).font(Theme.sans(12)).foregroundStyle(Theme.text)
            }
        }.fixedSize(horizontal: false, vertical: true).padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.bubble, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Points down and right at the thing to click.
struct GuideArrow: View {
    static let size = NSSize(width: 104, height: 104), tip = CGPoint(x: 78, y: 26)   // from the bottom left
    @State private var go = false
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        let y = Self.size.height - Self.tip.y
        ZStack {
            Circle().stroke(Theme.accent, lineWidth: 3).frame(width: 44, height: 44).position(x: Self.tip.x, y: y)
            Image(systemName: "arrow.down.right").font(.system(size: 36, weight: .heavy)).foregroundStyle(Theme.accent).shadow(color: .black.opacity(0.4), radius: 3)
                .position(x: Self.tip.x - 38, y: y - 38).offset(x: go ? -7 : 0, y: go ? -7 : 0)
        }.frame(width: Self.size.width, height: Self.size.height)
        .onAppear { if !still { withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { go = true } } }
    }
}
