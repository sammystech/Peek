import SwiftUI
import AppKit

/// Everything drawn on top of other apps: suggestions, the picked target, pointers and the pull-down tether.
final class OverlayModel: ObservableObject {
    @Published var candidates: [Target] = []
    @Published var hover: Target?
    @Published var picked: Target?
    @Published var pointers: [Pointer] = []
    @Published var cursor: CGPoint?      // Peek's own cursor while it works
    @Published var pressing = false
    @Published var pull: (from: CGPoint, to: CGPoint)?
}

struct OverlayView: View {
    @ObservedObject var m: OverlayModel
    let origin: CGPoint, size: CGSize
    @Environment(\.accessibilityReduceMotion) var still

    private func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y).intersection(CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(m.candidates.enumerated()), id: \.offset) { _, t in
                if t != m.picked { box(t.rect, strong: t == m.hover, fill: t == m.hover ? 0.10 : 0.0, label: t == m.hover ? "Ask about this" : nil) }
            }
            if let h = m.hover, !m.candidates.contains(h) { box(h.rect, strong: true, fill: 0.08, label: h.kind == .window ? h.label : nil) }
            if let p = m.picked, m.pull == nil { box(p.rect, strong: true, fill: 0.05, label: nil) }
            ForEach(m.pointers) { p in PointerBox(rect: local(p.rect.insetBy(dx: -5, dy: -5)), label: p.label, bounds: size) }
            if let c = m.cursor { PeekCursor(pressing: m.pressing).position(x: c.x - origin.x + 11, y: c.y - origin.y + 13).animation(still ? nil : .spring(duration: 0.34, bounce: 0.12), value: c) }
            if let p = m.pull { tether(p.from, p.to) }
        }
        .frame(width: size.width, height: size.height)
        .animation(still ? nil : .easeOut(duration: 0.14), value: m.hover?.rect)
        .animation(still ? nil : .easeOut(duration: 0.2), value: m.candidates)
        .animation(still ? nil : .easeOut(duration: 0.2), value: m.picked)
        .ignoresSafeArea()
    }

    @ViewBuilder private func box(_ g: CGRect, strong: Bool, fill: Double, label: String?) -> some View {
        let r = local(g.insetBy(dx: -3, dy: -3))
        if r.width > 4, r.height > 4 {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.accent.opacity(fill))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.accent.opacity(strong ? 1 : 0.8), lineWidth: strong ? 2.5 : 2))
                .overlay(alignment: .topLeading) { if let label { Tag(label).padding(8) } }
                .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                .transition(.opacity)
        }
    }
    @ViewBuilder private func tether(_ a: CGPoint, _ b: CGPoint) -> some View {
        let f = CGPoint(x: a.x - origin.x, y: a.y - origin.y), t = CGPoint(x: b.x - origin.x, y: b.y - origin.y)
        let far = hypot(t.x - f.x, t.y - f.y), w = max(1.2, 7 - far / 110)
        Path { p in p.move(to: f); p.addQuadCurve(to: t, control: CGPoint(x: f.x + (t.x - f.x) * 0.15, y: f.y + (t.y - f.y) * 0.75)) }
            .stroke(Theme.accent.opacity(max(0.25, 0.9 - far / 1400)), style: .init(lineWidth: w, lineCap: .round))
        Circle().fill(Theme.accent).overlay(Mark().fill(Color.white).padding(9))
            .frame(width: 42, height: 42).shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .position(t)
    }
}

struct PeekCursor: View {
    let pressing: Bool
    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle().stroke(Theme.accent, lineWidth: 3).frame(width: 40, height: 40).offset(x: -20, y: -20).scaleEffect(pressing ? 1 : 0.2, anchor: .topLeading).opacity(pressing ? 0.9 : 0)
            Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 0, y: 22)); p.addLine(to: CGPoint(x: 6, y: 16.5)); p.addLine(to: CGPoint(x: 16, y: 16)); p.closeSubpath() }
                .fill(Theme.accent).overlay(Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 0, y: 22)); p.addLine(to: CGPoint(x: 6, y: 16.5)); p.addLine(to: CGPoint(x: 16, y: 16)); p.closeSubpath() }.stroke(.white, style: .init(lineWidth: 2, lineJoin: .round)))
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        }.frame(width: 22, height: 26, alignment: .topLeading).animation(.easeOut(duration: 0.16), value: pressing)
    }
}

struct Tag: View {
    let s: String
    init(_ s: String) { self.s = s }
    var body: some View {
        Text(s).font(Theme.sans(12, .semibold)).foregroundStyle(Color(nsColor: NSColor(hex: 0x141413))).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Theme.accent, in: Capsule())
            .fixedSize()
    }
}

struct PointerBox: View {
    let rect: CGRect, label: String, bounds: CGSize
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.accent, lineWidth: 3)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.opacity(0.10)))
                .frame(width: max(rect.width, 10), height: max(rect.height, 10))
                .scaleEffect(on || still ? 1 : 1.35).offset(x: rect.minX, y: rect.minY)
            if !label.isEmpty {
                Tag(label).offset(x: min(max(rect.minX, 6), bounds.width - 150), y: rect.minY > 34 ? rect.minY - 29 : rect.maxY + 6)
            }
        }
        .opacity(on ? 1 : 0)
        .onAppear { withAnimation(.spring(duration: 0.42, bounce: 0.25)) { on = true } }
    }
}

final class OverlayWindow: NSPanel {
    var click: ((CGPoint) -> Void)?
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown { click?(ChatStore.mouse) } else { super.sendEvent(e) }
    }
}

final class Overlay {
    let model = OverlayModel()
    private var windows: [OverlayWindow] = []
    var onPick: ((Target) -> Void)?
    private var fade: Timer?

    func show() {
        guard windows.isEmpty else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for s in NSScreen.screens {
            let w = OverlayWindow(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true; w.hidesOnDeactivate = false
            w.level = .popUpMenu; w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.contentView = NSHostingView(rootView: OverlayView(m: model, origin: CGPoint(x: s.frame.minX, y: top - s.frame.maxY), size: s.frame.size))
            w.click = { [weak self] _ in if let t = self?.model.hover { self?.onPick?(t) } }
            w.setFrame(s.frame, display: true); w.orderFrontRegardless(); windows.append(w)
        }
    }
    func hideIfEmpty() {
        guard model.candidates.isEmpty, model.hover == nil, model.picked == nil, model.pointers.isEmpty, model.pull == nil, model.cursor == nil else { return }
        windows.forEach { $0.orderOut(nil) }; windows = []
    }
    func clear() {
        fade?.invalidate(); model.candidates = []; model.hover = nil; model.picked = nil; model.pointers = []; model.pull = nil; model.cursor = nil; hideIfEmpty()
    }
    /// Only catch clicks while the mouse is on something that can be picked.
    func catching(_ on: Bool) { windows.forEach { $0.ignoresMouseEvents = !on } }

    func point(_ p: [Pointer]) {
        fade?.invalidate(); model.pointers = []
        guard !p.isEmpty else { return hideIfEmpty() }
        model.picked = nil; model.candidates = []; model.hover = nil
        show()
        DispatchQueue.main.async { self.model.pointers = p }
        fade = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in self?.model.pointers = []; self?.hideIfEmpty() }
    }
}
