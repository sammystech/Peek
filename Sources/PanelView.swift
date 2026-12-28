import SwiftUI
import AppKit

struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelActions {
    var close: () -> Void = {}
    var pick: () -> Void = {}
    var window: () -> Void = {}
    var show: ([Pointer]) -> Void = { _ in }
    var resized: (CGFloat) -> Void = { _ in }
    var typed: () -> Void = {}
}

/// Grab anywhere on this to move the window.
struct DragArea: NSViewRepresentable {
    final class V: NSView {
        override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

/// The small floating panel.
struct PanelView: View {
    @ObservedObject var s: ChatStore
    @ObservedObject var voice = Voice.shared
    var act: PanelActions
    var picking = false
    static let width: CGFloat = 440

    var body: some View {
        VStack(spacing: 0) {
            header
            if let r = s.run { RunCard(s: s, run: r).padding(.horizontal, 8).padding(.bottom, 8) }
            else if voice.on { VoiceStage(s: s) }
            else {
                if !s.chat.messages.isEmpty { ThreadView(s: s, act: act, tall: 430) }
                Composer(s: s, act: act, picking: picking, small: true).padding(.horizontal, 8).padding(.bottom, 8)
            }
        }
        .frame(width: Self.width)
        .background { ZStack { Theme.bg; DragArea() } }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
        .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
        .onPreferenceChange(HeightKey.self) { h in DispatchQueue.main.async { act.resized(h) } }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: s.draft) { act.typed() }
    }
    private var header: some View {
        HStack(spacing: 2) {
            if !s.chat.messages.isEmpty {
                Mark().fill(Theme.accent).frame(width: 17, height: 17).padding(.trailing, 7).allowsHitTesting(false)
                Text(s.chat.title).font(Theme.sans(13, .medium)).foregroundStyle(Theme.sub).lineLimit(1).allowsHitTesting(false)
            }
            Spacer(minLength: 8)
            if !s.chat.messages.isEmpty { IconButton("square.and.pencil", "New chat (⌘N)") { s.newChat() }.keyboardShortcut("n") }
            IconButton("macwindow", "Open the app and history") { act.window() }
            IconButton("xmark", "Close (Esc)") { act.close() }
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.top, 10).padding(.bottom, 3)
        .overlay(alignment: .top) { Capsule().fill(Theme.line).frame(width: 34, height: 4).padding(.top, 5).allowsHitTesting(false) }
    }
}

/// The conversation. `tall` caps the height in the panel; the app window leaves it nil and fills the space.
struct ThreadView: View {
    @ObservedObject var s: ChatStore
    var act: PanelActions
    var tall: CGFloat?
    @State private var bodyH: CGFloat = 0

    var body: some View {
        ScrollViewReader { p in
            ScrollView {
                VStack(alignment: .leading, spacing: tall == nil ? 22 : 14) {
                    ForEach(s.chat.messages) { m in row(m).id(m.id) }
                    if s.working { live }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16).padding(.top, tall == nil ? 20 : 4)
                .frame(maxWidth: 720).frame(maxWidth: .infinity)
                .background(GeometryReader { g in Color.clear.onChange(of: g.size.height, initial: true) { _, h in bodyH = h } })
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: tall.map { min(max(bodyH, 40), $0) })
            .onChange(of: s.liveText) { p.scrollTo("end", anchor: .bottom) }
            .onChange(of: s.chat.messages.count) { p.scrollTo("end", anchor: .bottom) }
            .onChange(of: s.chat.id) { DispatchQueue.main.async { p.scrollTo("end", anchor: .bottom) } }
            .onAppear { p.scrollTo("end", anchor: .bottom) }
        }
    }
    @ViewBuilder private func row(_ m: Message) -> some View {
        if m.role == .user {
            HStack {
                Spacer(minLength: 50)
                Text(m.text).font(Theme.sans(14.5)).foregroundStyle(Theme.text).textSelection(.enabled)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        } else if m.failed {
            VStack(alignment: .leading, spacing: 10) {
                Text(m.text).font(Theme.sans(14)).foregroundStyle(Theme.text).textSelection(.enabled)
                HStack(spacing: 8) {
                    if m.id == s.chat.messages.last?.id {
                        let gpt = m.note.hasPrefix("GPT")
                        Pill("Try again") { s.retry(gpt ? .astra : s.model.engine == .claude ? s.model : .auto) }
                        Pill(gpt ? "Ask Claude" : "Ask Astra") { s.retry(gpt ? .auto : .astra) }
                    }
                }
            }
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
        } else {
            VStack(alignment: .leading, spacing: 9) {
                MarkdownView(text: m.text).equatable()
                if m.id == s.offered?.id { OfferCard(s: s, m: m) }
                if !m.pointers.isEmpty {
                    Flow(spacing: 6) {
                        ForEach(m.pointers) { p in
                            Button { act.show([p]) } label: {
                                Label(p.label.isEmpty ? "Show" : p.label, systemImage: "viewfinder").font(Theme.sans(12.5, .medium))
                                    .foregroundStyle(Theme.accentDeep).padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Theme.accent.opacity(0.13), in: Capsule())
                            }.buttonStyle(.plain).help("Show it on screen again")
                        }
                    }
                }
                HStack(spacing: 2) {
                    CopyButton(text: m.text)
                    Text(m.note).font(Theme.sans(12)).foregroundStyle(Theme.sub).padding(.leading, 4)
                }.padding(.leading, -6)
            }
        }
    }
    private var live: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !s.liveText.isEmpty { MarkdownView(text: s.liveText).equatable() }
            HStack(spacing: 9) {
                PulsingSpark().frame(width: 20, height: 20)
                if s.searching { Text("Searching the web").font(Theme.sans(13)).foregroundStyle(Theme.sub) }
            }
        }.padding(.bottom, 4)
    }

}

/// Text box, what's being looked at, who answers, and one button that talks or sends.
struct Composer: View {
    @ObservedObject var s: ChatStore
    @ObservedObject var prefs = Prefs.shared
    @ObservedObject var voice = Voice.shared
    @ObservedObject var usage = Usage.shared
    var act: PanelActions
    var picking = false, small = false
    @State private var showUsage = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 8) {
            if small, showUsage { UsageCard() }
            if let p = voice.problem {
                HStack(spacing: 10) {
                    Text(p).font(Theme.sans(12.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Pill("Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!); voice.problem = nil }
                }.padding(.horizontal, 6)
            }
            if small, prefs.quick, s.chat.messages.isEmpty, sees {
                HStack(spacing: 6) {
                    ForEach(quick, id: \.0) { q in
                        Button { s.draft = q.1; s.send() } label: {
                            Text(q.0).font(Theme.sans(12.5, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                                .frame(maxWidth: .infinity).frame(height: 28).background(Theme.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line)).contentShape(Rectangle())
                        }.buttonStyle(Press()).help(q.1)
                    }
                }
            }
            box
                .padding(11)
                .background { ZStack { Theme.card; if small { DragArea() } } }
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Theme.line).allowsHitTesting(false))
        }
        .onChange(of: s.focusTick) { typing = true }
        .onChange(of: voice.on) { _, on in if !on { DispatchQueue.main.async { typing = true } } }
        .onAppear { typing = true }
    }
    private var box: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: $s.draft, prompt: Text(!s.chat.messages.isEmpty ? "Reply" : small ? "Ask about anything on your screen" : "How can I help you today?").foregroundStyle(Theme.sub), axis: .vertical)
                .textFieldStyle(.plain).font(Theme.sans(15)).foregroundStyle(Theme.text).lineLimit(1...7)
                .focused($typing)
                .onKeyPress(keys: [.return]) { k in
                    if k.modifiers.contains(.shift) || k.modifiers.contains(.option) { s.draft += "\n"; return .handled }
                    s.send(); return .handled
                }
                .padding(.horizontal, 4).padding(.top, 3)
            HStack(spacing: 6) {
                if small {
                    Button { showUsage.toggle(); usage.refresh() } label: { UsageRing(used: usage.tight?.0.used).padding(6).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Claude usage: \(usage.line)").accessibilityLabel("Claude usage, \(usage.line)")
                }
                contextChip
                if small { IconButton("viewfinder", "Pick something on screen", on: picking) { act.pick() }.disabled(!prefs.seeScreen) }
                Spacer(minLength: 6)
                modelMenu
                sendButton
            }
        }
    }
    /// What people ask most, for the thing they picked, the text they selected, or the whole screen.
    private var quick: [(String, String)] {
        if s.target == nil, !s.snap.selection.isEmpty { return [("Explain", "Explain the text I selected, simply."), ("Fix writing", "Fix the spelling and grammar in the text I selected. Reply with just the fixed text."), ("Translate", "Translate the text I selected. If it's in English, translate it to Spanish.")] }
        if s.target != nil { return [("What's this?", "What is this?"), ("Explain it", "Explain this simply."), ("How do I use it?", "How do I use this?")] }
        return [("Explain this", "Explain what I'm looking at, simply."), ("Sum it up", "Sum up what's on my screen."), ("What next?", "What should I do next here?")]
    }
    private var sees: Bool { s.useScreen && prefs.seeScreen }
    private var contextChip: some View {
        Button {
            if s.target != nil { s.target = nil } else { s.useScreen.toggle() }
        } label: {
            HStack(spacing: 6) {
                if sees, let i = NSRunningApplication(processIdentifier: s.snap.pid)?.icon { Image(nsImage: i).resizable().frame(width: 16, height: 16) }
                else { Image(systemName: sees ? "display" : small ? "eye.slash" : "display").font(.system(size: 11.5)) }
                Text(!sees ? (small ? "Screen off" : "Add my screen") : s.target.map { $0.kind == .window ? $0.app : $0.label } ?? (s.snap.app.isEmpty ? "Screen" : s.snap.app))
                    .font(Theme.sans(12.5, .medium)).lineLimit(1)
                if s.target != nil { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            }
            .foregroundStyle(s.target != nil && sees ? Theme.accentDeep : Theme.sub)
            .padding(.horizontal, 9).frame(height: 28).frame(maxWidth: 170)
            .background(s.target != nil && sees ? Theme.accent.opacity(0.13) : Theme.bubble.opacity(0.7), in: Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain).disabled(!prefs.seeScreen)
        .help(s.target != nil ? "Stop asking about just this" : sees ? "Your screen goes with the question. Click to leave it out." : "Your screen is left out. Click to include it.")
    }
    private var modelMenu: some View {
        Menu {
            Section("Claude") { ForEach(Model.claude) { m in item(m) } }
            Section("ChatGPT") { ForEach(Model.openai) { m in item(m) } }
        } label: {
            HStack(spacing: 4) {
                Text(s.model.name).font(Theme.sans(13)); Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }.foregroundStyle(Theme.sub).padding(.horizontal, 6).frame(height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Choose who answers")
    }
    private func item(_ m: Model) -> some View {
        Toggle(isOn: Binding(get: { prefs.modelID == m.id }, set: { _ in prefs.modelID = m.id; s.warm() })) { Text(m.name); Text(m.blurb) }
    }
    /// Talks when the box is empty, sends when there's text, stops while answering.
    private var sendButton: some View {
        let empty = s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let name = s.working ? "Stop" : empty ? "Ask by voice" : "Ask"
        return Button { s.working ? s.cancel() : empty ? voice.start(hold: false) : s.send() } label: {
            Image(systemName: s.working ? "stop.fill" : empty ? "waveform" : "arrow.up").font(.system(size: s.working ? 11 : 14, weight: .bold))
                .foregroundStyle(.white).frame(width: 30, height: 30)
                .background(Theme.accentDeep, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(Press()).help(name).accessibilityLabel(name)
    }
}

struct IconButton: View {
    let icon: String, tip: String, on: Bool, action: () -> Void
    init(_ i: String, _ t: String, on: Bool = false, _ a: @escaping () -> Void) { icon = i; tip = t; self.on = on; action = a }
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13.5, weight: .medium)).foregroundStyle(on ? Theme.accentDeep : Theme.sub)
                .frame(width: 28, height: 28)
                .background(on ? Theme.accent.opacity(0.15) : hover ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(Press()).onHover { hover = $0 }.help(tip).accessibilityLabel(tip)
    }
}

struct CopyButton: View {
    let text: String
    @State private var done = false
    var body: some View {
        IconButton(done ? "checkmark" : "square.on.square", "Copy") {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
            done = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { done = false }
        }
    }
}

/// Every button gives a little when pressed.
struct Press: ButtonStyle {
    @Environment(\.isEnabled) private var on
    @Environment(\.accessibilityReduceMotion) private var still
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed && !still ? 0.94 : 1).opacity(!on ? 0.4 : c.isPressed ? 0.8 : 1).animation(.easeOut(duration: 0.1), value: c.isPressed)
    }
}

struct Pill: View {
    let s: String, a: () -> Void
    init(_ s: String, _ a: @escaping () -> Void) { self.s = s; self.a = a }
    var body: some View {
        Button(action: a) {
            Text(s).font(Theme.sans(13, .medium)).foregroundStyle(Theme.text).padding(.horizontal, 12).padding(.vertical, 6)
                .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }.buttonStyle(Press())
    }
}

struct PulsingSpark: View {
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { t in
            let x = t.date.timeIntervalSinceReferenceDate
            Mark().fill(Theme.accent).rotationEffect(.degrees(still ? 0 : x * 40)).scaleEffect(still ? 1 : 0.86 + 0.14 * sin(x * 4))
        }.accessibilityLabel("Thinking")
    }
}

/// Lays children out left to right, wrapping.
struct Flow: Layout {
    var spacing: CGFloat, centered = false
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, proposal.width ?? 400).1 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, b.width).0) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
    private func place(_ s: Subviews, _ w: CGFloat) -> ([CGPoint], CGSize) {
        var o: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, h: CGFloat = 0, wide: [CGFloat: CGFloat] = [:]
        for v in s {
            let z = v.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += h + spacing; h = 0 }
            o.append(CGPoint(x: x, y: y)); x += z.width + spacing; h = max(h, z.height); wide[y] = x - spacing
        }
        if centered { o = o.map { CGPoint(x: $0.x + (w - (wide[$0.y] ?? w)) / 2, y: $0.y) } }
        return (o, CGSize(width: w, height: y + h))
    }
}

/// Enough Markdown for chat answers: headings, lists, quotes, code blocks, tables as text, inline styles.
struct MarkdownView: View, Equatable {
    let text: String
    enum Block: Equatable { case para(String), head(String), item(String, String, Int), code(String), quote(String), rule }
    static func == (a: Self, b: Self) -> Bool { a.text == b.text }
    var blocks: [Block] {
        var out: [Block] = [], para: [String] = [], code: [String]?, table: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] }
            if !table.isEmpty { out.append(.code(table.joined(separator: "\n"))); table = [] }
        }
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(line); continue }
            if t.hasPrefix("|") { if table.isEmpty { flush() }; if !t.allSatisfy({ "|-: ".contains($0) }) { table.append(t) }; continue }
            if t.isEmpty { flush(); continue }
            let depth = line.prefix { $0 == " " }.count / 2
            if t.hasPrefix("#") { flush(); out.append(.head(t.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))) }
            else if t == "---" || t == "***" { flush(); out.append(.rule) }
            else if t.hasPrefix("> ") { flush(); out.append(.quote(String(t.dropFirst(2)))) }
            else if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("• ") { flush(); out.append(.item("•", String(t.dropFirst(2)), depth)) }
            else if let r = t.range(of: #"^\d{1,3}[.)] "#, options: .regularExpression) { flush(); out.append(.item(String(t[r]).trimmingCharacters(in: .whitespaces), String(t[r.upperBound...]), depth)) }
            else { if !table.isEmpty { flush() }; para.append(line) }
        }
        flush(); if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        return out
    }
    static func inline(_ s: String, size: CGFloat = 15.5) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for r in a.runs {
            guard let i = r.inlinePresentationIntent, !i.contains(.code) else { continue }
            let b = i.contains(.stronglyEmphasized), e = i.contains(.emphasized)
            if b || e { a[r.range].inlinePresentationIntent = nil; a[r.range].font = Theme.serif(size, b ? .semibold : .regular, italic: e) }
        }
        for r in a.runs where r.inlinePresentationIntent?.contains(.code) == true {
            a[r.range].font = .system(size: 13.5, design: .monospaced); a[r.range].backgroundColor = Theme.bubble
        }
        for r in a.runs where r.link != nil { a[r.range].foregroundColor = Theme.accentDeep; a[r.range].underlineStyle = .single }
        return a
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in BlockView(b: b).equatable() }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One paragraph, list line or code box. Only the ones that changed are drawn again.
struct BlockView: View, Equatable {
    let b: MarkdownView.Block
    static func == (x: Self, y: Self) -> Bool { x.b == y.b }
    var body: some View {
        switch b {
        case .para(let s): prose(s)
        case .head(let s): Text(MarkdownView.inline(s, size: 17)).font(Theme.serif(17, .semibold)).foregroundStyle(Theme.text).textSelection(.enabled)
        case .item(let n, let s, let d):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n).font(Theme.serif(15.5)).foregroundStyle(Theme.sub).frame(minWidth: 14, alignment: .trailing); prose(s)
            }.padding(.leading, CGFloat(min(d, 4)) * 16)
        case .quote(let s):
            prose(s).padding(.leading, 12).overlay(alignment: .leading) { Capsule().fill(Theme.line).frame(width: 3) }
        case .rule: Rectangle().fill(Theme.line).frame(height: 1)
        case .code(let s):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(s).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled).padding(11)
            }
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .background(Theme.code, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line))
            .overlay(alignment: .topTrailing) { CopyButton(text: s).padding(3) }
        }
    }
    private func prose(_ s: String) -> some View {
        Text(MarkdownView.inline(s)).font(Theme.serif(15.5)).lineSpacing(3.5).foregroundStyle(Theme.text).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
