import SwiftUI

/// The voice line. Loudness and words are added at the right edge and drift left, so it shows what was just said.
final class Ink {
    struct Dot { var t: Double, phase: Double, amp: Double }
    static let span = 2.0
    private(set) var dots: [Dot] = []
    private(set) var now = 0.0, swell = 0.0
    private var phase = 0.0, amp = 0.0, kick = 0.0, beat = 0, last: Date?

    init() {   // opens looking like the mark: two loops on a line
        for i in 0...260 {
            let u = Double(i) / 260, turns = min(max((u - 0.22) / 0.56, 0), 1) * 2
            phase = turns * 2 * .pi
            dots.append(Dot(t: u * Self.span, phase: phase, amp: turns <= 0 || turns >= 2 ? 0 : turns < 1 ? 0.8 : 1))
        }
        now = Self.span
    }
    func tick(_ d: Date, level: Double, beat b: Int, state: Voice.State) {
        let dt = min(max(last.map { d.timeIntervalSince($0) } ?? 0, 0), 0.05); last = d
        guard dt > 0 else { return }
        step(dt, level: level, beat: b, state: state)
    }
    func step(_ dt: Double, level: Double, beat b: Int, state: Voice.State) {
        if b != beat { beat = b; kick = 1 }
        kick *= exp(-dt * 5.5)
        let want: Double = switch state {
        case .thinking: 0.42 + 0.06 * sin(now * 3)
        case .speaking: min(1, 0.25 + 0.55 * level + 0.35 * kick)
        case .listening: min(1, max(0, level - 0.08) * 0.95 + kick * 0.45)
        case .off: 0
        }
        amp += (want - amp) * (1 - exp(-dt * (want > amp ? 13 : 4.5)))
        swell += (min(1, max(level, kick * 0.8)) - swell) * (1 - exp(-dt * 9))
        phase += dt * (9.5 + 2.5 * min(amp, 1)); now += dt
        dots.append(Dot(t: now, phase: phase, amp: amp))
        while let f = dots.first, f.t < now - Self.span - 0.2 { dots.removeFirst() }
    }
    func draw(_ g: inout GraphicsContext, _ s: CGSize, line: Color) {
        let R = min(s.width, s.height) / 2 * 0.86, c = CGPoint(x: s.width / 2, y: s.height / 2)
        if !Brand.loops { return bars(&g, c, R, line) }
        var blob = Path()
        for i in 0..<72 {
            let a = Double(i) / 72 * 2 * .pi
            let w = 1 + 0.03 * sin(2 * a + now * 0.7 + 0.6) + 0.025 * sin(3 * a - now * 0.9) + swell * (0.022 * sin(4 * a + now * 3.1) + 0.07)
            let p = CGPoint(x: c.x + cos(a) * R * w, y: c.y + sin(a) * R * w)
            i == 0 ? blob.move(to: p) : blob.addLine(to: p)
        }
        blob.closeSubpath()
        g.fill(blob, with: .color(Theme.accent))
        g.clip(to: blob)
        var l = Path(), first = true
        let speed = 2.5 * R / Self.span
        for d in dots {
            let up = R * 0.36 * d.amp * (1 - cos(d.phase)), y = c.y + R * (0.26 + 0.035 * sin(d.t * 2.6) * (1 - min(d.amp * 2, 1))) - up
            let x = c.x + R * 1.25 - (now - d.t) * speed + (Brand.loops ? R * 0.42 * pow(d.amp, 0.8) * sin(d.phase) + up * 0.3 : 0)
            first ? l.move(to: CGPoint(x: x, y: y)) : l.addLine(to: CGPoint(x: x, y: y)); first = false
        }
        g.stroke(l, with: .color(line), style: .init(lineWidth: R * 0.115, lineCap: .round, lineJoin: .round))
    }
    private func bars(_ g: inout GraphicsContext, _ c: CGPoint, _ R: Double, _ line: Color) {
        let r = R * (0.92 + 0.06 * swell)
        g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Theme.accent), lineWidth: R * 0.13)
        let n = 9
        for i in 0..<n {
            let u = Double(i) / Double(n - 1), t = now - Self.span * 0.6 * (1 - u)
            let d = dots.last { $0.t <= t } ?? dots[0], x = (u - 0.5) * 2, room = sqrt(1 - x * x * 0.62)
            let h = R * (0.1 + 0.95 * d.amp * (0.6 + 0.4 * sin(d.phase))) * room
            g.fill(Path(roundedRect: CGRect(x: c.x + x * R * 0.56 - R * 0.045, y: c.y - h / 2, width: R * 0.09, height: h), cornerRadius: R * 0.045), with: .color(Theme.accent))
        }
    }
}

struct VoiceMark: View {
    @ObservedObject var v = Voice.shared
    @State private var ink = Ink()
    @Environment(\.accessibilityReduceMotion) var still
    @Environment(\.colorScheme) var scheme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { t in
            Canvas { g, s in
                if !still { ink.tick(t.date, level: v.level, beat: v.beat, state: v.state) }
                ink.draw(&g, s, line: scheme == .dark ? .white : Color(nsColor: NSColor(hex: 0x141413)))
            }
        }
    }
}

/// Words land one by one as they're heard, and light up one by one as they're spoken.
struct LiveWords: View {
    @ObservedObject var v = Voice.shared
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) var still
    private struct Word: Identifiable { let id: Int, s: String, lit: Bool }
    var body: some View {
        Group {
            if words.isEmpty { Text(v.state == .thinking ? "Thinking" : "I'm listening").font(Theme.serif(size)).foregroundStyle(Theme.sub) }
            else {
                Flow(spacing: size * 0.27, centered: true) {
                    ForEach(words) { w in
                        Text(w.s).font(Theme.serif(size)).foregroundStyle(w.lit ? Theme.text : Theme.sub.opacity(0.55))
                            .transition(still ? .identity : .opacity.combined(with: .offset(y: 7)))
                    }
                }.animation(still ? nil : .spring(duration: 0.28, bounce: 0.2), value: words.map(\.id))
            }
        }.frame(maxWidth: .infinity)
    }
    private var words: [Word] {
        if v.state == .speaking {
            var out: [Word] = [], at = 0
            for (i, w) in v.saying.components(separatedBy: " ").enumerated() { out.append(Word(id: v.sentence * 1000 + i, s: w, lit: at <= v.spokenAt)); at += (w as NSString).length + 1 }
            let cur = out.lastIndex { $0.lit } ?? 0, page = cur / 18 * 18
            return Array(out[page..<min(page + 18, out.count)])
        }
        let all = v.heard.split(whereSeparator: \.isWhitespace).map(String.init), from = max(0, (all.count - 1) / 18 * 18)
        return all.indices.dropFirst(from).map { Word(id: $0, s: all[$0], lit: v.state == .listening) }
    }
}

/// The talking view: the mark, the words, and two buttons.
struct VoiceStage: View {
    @ObservedObject var v = Voice.shared
    @ObservedObject var s: ChatStore
    var big = false
    var body: some View {
        VStack(spacing: big ? 30 : 12) {
            Button { tap() } label: { VoiceMark().frame(width: big ? 210 : 132, height: big ? 210 : 132).contentShape(Circle()) }
                .buttonStyle(.plain).help(tip).accessibilityLabel(tip)
            LiveWords(size: big ? 25 : 18).padding(.horizontal, 22).frame(maxWidth: 620, minHeight: big ? 70 : 48, alignment: .top)
            if let m = s.offered { OfferCard(s: s, m: m).padding(.horizontal, 12).frame(maxWidth: 460) }
            HStack {
                round("xmark", "End voice (Esc)", Theme.bubble, Theme.text) { v.stop() }
                Spacer()
                if v.state == .speaking { round("mic.fill", "Interrupt and talk", Theme.accentDeep, .white) { v.start(hold: false) } }
                else { round("arrow.up", "Ask now", Theme.accentDeep, .white) { v.finish() }.disabled(!canAsk) }
            }.frame(maxWidth: big ? 260 : .infinity).padding(.horizontal, 12)
        }.padding(.bottom, 12)
    }
    private var canAsk: Bool { v.state == .listening && !v.heard.isEmpty }
    private var tip: String { v.state == .speaking ? "Interrupt and talk" : v.state == .listening ? "Ask now" : "Thinking" }
    private func tap() { if v.state == .speaking { v.start(hold: false) } else if canAsk { v.finish() } }
    private func round(_ i: String, _ t: String, _ bg: Color, _ fg: Color, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Image(systemName: i).font(.system(size: 13, weight: .bold)).foregroundStyle(fg).frame(width: 36, height: 36).background(bg, in: Circle()) }
            .buttonStyle(Press()).help(t).accessibilityLabel(t)
    }
}

/// "Want me to go there?" Nothing on screen is touched until Yes.
struct OfferCard: View {
    @ObservedObject var s: ChatStore
    let m: Message
    var body: some View {
        AskCard(title: m.offer ?? "", detail: "Peek will do this on your screen. Esc stops it.", yes: { s.accept(m) }, no: { s.decline(m) })
    }
}
struct AskCard: View {
    let title: String, detail: String, yes: () -> Void, no: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.sans(14.5, .semibold)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(Theme.sans(12.5)).foregroundStyle(Theme.sub)
            }
            HStack(spacing: 8) {
                Button(action: yes) {
                    Text("Yes").font(Theme.sans(13.5, .semibold)).foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 7)
                        .background(Theme.accentDeep, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }.buttonStyle(Press())
                Pill("Not now", no)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
    }
}

/// What the panel shrinks to while Peek is working on screen.
struct RunCard: View {
    @ObservedObject var s: ChatStore
    let run: Run
    var body: some View {
        if let q = run.confirm { AskCard(title: q, detail: "Peek stopped to check with you first.", yes: { s.answerConfirm(true) }, no: { s.answerConfirm(false) }) }
        else {
            HStack(spacing: 12) {
                PulsingSpark().frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.note.isEmpty ? "Looking at your screen" : run.note).font(Theme.sans(14, .medium)).foregroundStyle(Theme.text).lineLimit(2)
                    Text(run.goal).font(Theme.sans(12)).foregroundStyle(Theme.sub).lineLimit(1)
                }.allowsHitTesting(false)
                Spacer(minLength: 6)
                Pill("Stop") { s.cancel() }
            }.padding(12)
        }
    }
}
