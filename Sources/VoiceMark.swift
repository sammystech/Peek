import SwiftUI

/// A line of light shaped by the sound itself. Low notes swell the middle, high ones ripple the ends,
/// each word sends a wave outward, and the color shows who is talking.
final class Wave {
    private var fast = [Double](repeating: 0, count: Bands.count), mid = [Double](repeating: 0, count: Bands.count), slow = [Double](repeating: 0, count: Bands.count)
    private var rings: [(age: Double, power: Double)] = [], beat = 0, last: Date?
    private(set) var now = 0.0, mine = 0.0, think = 0.0     // mine: 0 you, 1 Peek

    func tick(_ d: Date, bands: [Float], beat b: Int, state: Voice.State) {
        let dt = min(max(last.map { d.timeIntervalSince($0) } ?? 0, 0), 0.05); last = d
        if dt > 0 { step(dt, bands: bands, beat: b, state: state) }
    }
    func step(_ dt: Double, bands: [Float], beat b: Int, state: Voice.State) {
        now += dt
        func ease(_ v: inout Double, _ to: Double, _ up: Double, _ down: Double) { v += (to - v) * (1 - exp(-dt * (to > v ? up : down))) }
        let live = state == .listening || state == .speaking
        for k in fast.indices {
            let v = live ? pow(max(0, Double(bands[k]) - 0.12) / 0.88, 1.25) : 0
            ease(&fast[k], v, 38, 13); ease(&mid[k], v, 17, 6); ease(&slow[k], v, 8, 3)
        }
        ease(&mine, state == .speaking ? 1 : state == .thinking ? 0.8 : 0, 9, 9); ease(&think, state == .thinking ? 1 : 0, 7, 10)
        if b != beat { beat = b; if live { rings.append((0, 0.35 + 0.65 * fast.max()!)); if rings.count > 5 { rings.removeFirst() } } }
        for i in rings.indices { rings[i].age += dt }; rings.removeAll { $0.age > 1.1 }
    }
    private func height(_ x: Double, _ v: [Double], _ lag: Double) -> Double {
        let a = abs(x), at = min(a * 1.08, 0.999) * Double(v.count - 1), k = Int(at), f = at - Double(k), s = f * f * (3 - 2 * f)
        var h = v[k] * (1 - s) + v[min(k + 1, v.count - 1)] * s
        h *= 0.72 + 0.28 * sin(a * 15 - now * 7 + lag + (x < 0 ? 0.9 : 0))
        for r in rings { let far = a - (r.age - lag * 0.05) * 1.25; h += r.power * 0.34 * exp(-far * far * 90) * exp(-r.age * 2.6) }
        for side in [-1.0, 1] { let far = x - side * 0.62 * sin(now * 2.5); h += think * 0.3 * exp(-far * far * 60) }   // thinking: two lights crossing
        return h * pow(max(0, 1 - x * x), 1.4)
    }
    func draw(_ g: inout GraphicsContext, _ s: CGSize, dark: Bool) {
        let c = s.height / 2, w = s.width, tall = s.height * 0.47, n = max(60, Int(w / 4))
        let me = Color(nsColor: NSColor(hex: Brand.accent)), you = dark ? Color(white: 0.96) : Color(white: 0.13), tone = you.mix(with: me, by: mine), glow = you.mix(with: me, by: 0.25 + 0.75 * mine)
        func shape(_ v: [Double], _ size: Double, _ lag: Double) -> Path {
            let y = (0...n).map { height(Double($0) / Double(n) * 2 - 1, v, lag) * tall * size + 0.9 }
            var p = Path(); p.move(to: CGPoint(x: 0, y: c))
            for i in 0...n { p.addLine(to: CGPoint(x: w * Double(i) / Double(n), y: c - y[i])) }
            for i in (0...n).reversed() { p.addLine(to: CGPoint(x: w * Double(i) / Double(n), y: c + y[i] * 0.82)) }
            p.closeSubpath(); return p
        }
        func across(_ col: Color, _ o: Double) -> GraphicsContext.Shading {
            .linearGradient(Gradient(stops: [.init(color: col.opacity(0), location: 0), .init(color: col.opacity(o), location: 0.22), .init(color: col.opacity(o), location: 0.78), .init(color: col.opacity(0), location: 1)]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
        }
        g.fill(shape(slow, 1.12, 1.7), with: across(glow, 0.16))
        g.fill(shape(mid, 0.86, 0.8), with: across(glow, 0.34))
        g.fill(shape(fast, 0.52, 0), with: across(tone, 0.95))
    }
}

struct VoiceWave: View {
    @ObservedObject var v = Voice.shared
    @State private var wave = Wave()
    @Environment(\.accessibilityReduceMotion) var still
    @Environment(\.colorScheme) var scheme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: false)) { t in
            Canvas { g, s in
                wave.tick(t.date, bands: still ? [Float](repeating: Float(v.level) * 0.6, count: Bands.count) : Bands.now, beat: still ? 0 : v.beat, state: v.state)
                wave.draw(&g, s, dark: scheme == .dark)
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

/// The talking view: the sound, the words, and two buttons.
struct VoiceStage: View {
    @ObservedObject var v = Voice.shared
    @ObservedObject var s: ChatStore
    var big = false
    var body: some View {
        VStack(spacing: big ? 30 : 12) {
            Button { tap() } label: { VoiceWave().frame(maxWidth: big ? 720 : .infinity).frame(height: big ? 190 : 112).contentShape(Rectangle()) }
                .buttonStyle(.plain).help(tip).accessibilityLabel(tip)
            LiveWords(size: big ? 25 : 18).padding(.horizontal, 22).frame(maxWidth: 620, minHeight: big ? 70 : 48, alignment: .top)
            if let m = s.offered { OfferCard(s: s, m: m).padding(.horizontal, 12).frame(maxWidth: 460) }
            HStack {
                round("xmark", "End voice (Esc)", Theme.bubble, Theme.text) { v.stop() }
                Spacer()
                if v.state == .speaking { round("mic.fill", Prefs.shared.interrupt ? "Just talk to interrupt, or press this" : "Interrupt and talk", Theme.accentDeep, .white) { v.start(hold: false) } }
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
