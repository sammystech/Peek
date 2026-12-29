import SwiftUI
import AppKit

struct Pointer: Codable, Equatable, Identifiable {
    var id = UUID()
    var label: String
    var rect: CGRect        // global points
}

struct Message: Codable, Identifiable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    var note = ""           // user: what was attached. assistant: which model.
    var pointers: [Pointer] = []
    var failed = false
    var limit = false
    var offer: String?      // something Peek could go and do, waiting for a yes
    var answered: Bool?
}

struct Chat: Codable, Identifiable {
    var id = UUID()
    var title = ""
    var messages: [Message] = []
    var claude: String?
    var claudeSeen = 0
    var openai: String?
    var openaiSeen = 0
    var updated = Date()
    // The live sessions end with the app, so only the conversation itself is saved.
    enum CodingKeys: String, CodingKey { case id, title, messages, updated }
}

final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    @Published var chat = Chat()
    @Published var recent: [Chat] = []
    @Published var draft = ""
    @Published var target: Target?
    @Published var snap = ScreenSnapshot()
    @Published var useScreen = true
    @Published var working = false
    @Published var searching = false
    @Published var liveText = ""
    @Published var focusTick = 0
    @Published var run: Run?
    let claude = ClaudeEngine(), openai = OpenAIEngine()
    private var raw = "", shot: Shot?, idle: Timer?, turn = 0
    var onPointers: (([Pointer]) -> Void)?
    var onSetup: (() -> Void)?
    var onRun: ((Bool) -> Void)?, onStep: ((CGPoint?) async -> Void)?

    init() {
        if let d = FileManager.default.contents(atPath: Paths.store), let c = try? JSONDecoder().decode([Chat].self, from: d) { recent = c }
    }
    private func save() {
        guard !chat.messages.isEmpty else { return }
        chat.updated = Date()
        recent.removeAll { $0.id == chat.id }; recent.insert(chat, at: 0); recent = Array(recent.prefix(500))
        write()
    }
    private func write() {
        if Self.testing { return }
        let all = recent
        Self.disk.async {   // written beside the old file, then swapped in, so a crash can't leave half a file
            guard let d = try? JSONEncoder().encode(all) else { return }
            let new = Paths.store + ".new"
            if FileManager.default.createFile(atPath: new, contents: d, attributes: [.posixPermissions: 0o600]) { Darwin.rename(new, Paths.store) }
        }
    }
    static var testing = false   // test runs never touch your history
    private static let disk = DispatchQueue(label: "peek.save", qos: .utility)
    func saved() { Self.disk.sync {} }   // wait for the last save before quitting

    var model: Model { Model.find(Prefs.shared.modelID) }

    func warm() {
        idle?.invalidate()
        if model.engine == .openai { openai.warm(web: Prefs.shared.web) }
        else { claude.warm(session: claude.holds(chat.claude) ? chat.claude : nil, slug: model.id == "auto" ? "sonnet" : model.slug, web: Prefs.shared.web) }
    }
    func rest() {   // let the helpers go when unused for a while
        Usage.shared.soon(2)
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
            guard let self, !working else { return }
            claude.stop(); openai.stop()
        }
        quiet?.invalidate()   // the voice holds the most memory, so it goes first
        quiet = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { _ in if !Voice.shared.on { Speaker.shared.rest() } }
    }
    private var quiet: Timer?, due = false, shownAt = Date.distantPast
    /// Draw new words at most 30 times a second, however fast they arrive.
    private func show(_ mine: Int) {
        guard !due else { return }
        let gap = 1 / 30 - Date().timeIntervalSince(shownAt)
        if gap <= 0 { return draw() }
        due = true
        DispatchQueue.main.asyncAfter(deadline: .now() + gap) { [weak self] in guard let self else { return }; due = false; if mine == turn, working { draw() } }
    }
    private func draw() {
        shownAt = Date(); let t = Self.parse(raw, shot).0
        if t != liveText { liveText = t; if spoken { Voice.shared.answer(t, done: false) } }
    }
    func newChat() {
        cancel(); chat = Chat(); target = nil; draft = ""; liveText = ""; onPointers?([]); warm(); focusTick += 1
    }
    func open(_ c: Chat) { cancel(); chat = c; target = nil; draft = ""; onPointers?([]); warm(); focusTick += 1 }
    func delete(_ c: Chat) {
        if chat.id == c.id { newChat() }
        recent.removeAll { $0.id == c.id }; write()
    }
    func rename(_ c: Chat, _ t: String) {
        let t = t.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        if chat.id == c.id { chat.title = t }
        if let i = recent.firstIndex(where: { $0.id == c.id }) { recent[i].title = t }; write()
    }
    func cancel() {
        guard working else { return }
        if run == nil, !raw.isEmpty { draw() }
        turn += 1; claude.cancel(); openai.cancel()
        defer { if claude.holds(chat.claude) { chat.claudeSeen = chat.messages.count }; if openai.holds(chat.openai) { chat.openaiSeen = chat.messages.count } }
        if run != nil {
            run = nil; let c = confirming, w = stepping; confirming = nil; stepping = nil; c?(false); w?(nil)
            chat.messages.append(Message(role: .assistant, text: "Stopped.", note: ""))
            if chat.claude != nil { chat.claude = nil }; if Voice.shared.on { Voice.shared.stop() }
            working = false; liveText = ""; save(); onRun?(false); return
        }
        if !liveText.isEmpty { chat.messages.append(Message(role: .assistant, text: liveText, note: "Stopped")) }
        working = false; searching = false; liveText = ""; save()
    }

    // MARK: a spoken conversation
    private var cutOff: String?
    /// They kept talking after a pause: forget the half question. False if an answer already came.
    func takeBack() -> Bool {
        guard working, run == nil, let i = chat.messages.lastIndex(where: { $0.role == .user }) else { return false }
        cancel(); chat.messages.removeSubrange(i...); chat.claudeSeen = min(chat.claudeSeen, i); chat.openaiSeen = min(chat.openaiSeen, i)
        save(); return true
    }
    func interrupted(after told: String) { if run == nil { cancel(); cutOff = told } }
    func heardAll() { cutOff = nil }
    private var ahead: (at: Date, task: Task<Looked, Never>)?
    /// Look at the screen during the pause, so it's ready when the question is.
    func lookAhead() {
        guard !working, useScreen, Prefs.shared.seeScreen, ahead.map({ $0.at.timeIntervalSinceNow < -2 }) ?? true else { return }
        let t = target, old = snap; ahead = (Date(), Task { @MainActor in await Self.look(t, old) })
    }
    struct Looked { var context = "", images: [Data] = [], shot: Shot? }

    private var spoken = false
    func send(using forced: Model? = nil, voice: Bool = false) {
        spoken = voice; if !Self.testing, Prefs.shared.talks != voice { Prefs.shared.talks = voice }
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty, run?.confirm != nil, let y = Tags.isYes(q) { draft = ""; return answerConfirm(y) }
        guard !q.isEmpty, !working else { return }
        draft = ""
        if let m = offered, let y = Tags.isYes(q) { return y ? accept(m) : decline(m) }
        ask(q, forced)
    }
    /// Ask the last question again, with another model.
    func retry(_ m: Model) {
        guard !working, let i = chat.messages.lastIndex(where: { $0.role == .user }) else { return }
        let q = chat.messages[i].text
        chat.messages.removeSubrange(i...)
        chat.claudeSeen = min(chat.claudeSeen, i); chat.openaiSeen = min(chat.openaiSeen, i)
        ask(q, m)
    }

    private func ask(_ q: String, _ forced: Model?) {
        let pick = forced ?? model
        let m = pick.id == "auto" ? Model.route(q, codeApp: ScreenReader.codeApps.contains(snap.bundle)) : pick
        let see = useScreen && Prefs.shared.seeScreen
        if chat.title.isEmpty { chat.title = String(q.replacingOccurrences(of: "\n", with: " ").prefix(60)) }
        chat.messages.append(Message(role: .user, text: q, note: see ? (target.map { $0.kind == .window ? $0.app : "\($0.label) in \($0.app.isEmpty ? snap.app : $0.app)" } ?? snap.app) : ""))
        save()
        working = true; searching = false; liveText = ""; raw = ""; onPointers?([]); Usage.shared.hold()
        turn += 1
        let mine = turn, t = target, old = snap
        Task { @MainActor in
            shot = nil
            let early = ahead.flatMap { $0.at.timeIntervalSinceNow > -2.5 ? $0.task : nil }; ahead = nil
            let l = !see ? Looked() : spoken && early != nil ? await early!.value : await Self.look(t, old)
            guard mine == turn else { return }
            if spoken { Voice.shared.trace("looked at the screen") }
            shot = l.shot; deliver(q, m, l.context, l.images, mine)
        }
    }
    @MainActor private static func look(_ t: Target?, _ old: ScreenSnapshot) async -> Looked {
        let front = Activity.shared.front
        async let s = Task.detached { () -> ScreenSnapshot in
            var s = ScreenReader.snapshot(front)
            if s.pid != 0, !ScreenReader.hiddenApps.contains(s.bundle) {
                let r = ScreenReader.readWindow(s.pid, budget: 0.35); s.text = r.text; if !r.url.isEmpty { s.url = r.url }
            }
            return s
        }.value
        let at = t.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) } ?? old.windowRect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? Self.mouse
        async let c = ScreenReader.capture(at: at, closeup: t?.rect ?? old.selectionRect)
        var now = await s; let pic = await c
        if now.selection.isEmpty { now.selection = old.selection }   // opening the panel can drop a selection
        return Looked(context: Self.describe(now, t, pic), images: pic.map { [$0.full] + ($0.closeup.map { [$0] } ?? []) } ?? [], shot: pic)
    }
    static var mouse: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    static func describe(_ s: ScreenSnapshot, _ t: Target?, _ shot: Shot?) -> String {
        var l = ["App: \(s.app)"]
        if !s.window.isEmpty { l.append("Window: \(s.window)") }
        if !s.url.isEmpty { l.append("Address: \(s.url)") }
        if let shot {
            l.append("Full screenshot: \(Int(shot.size.width))x\(Int(shot.size.height)) pixels (first image)" + (shot.closeup != nil ? "; close-up of the target is the second image" : ""))
            if let t {
                let k = shot.size.width / shot.display.width
                l.append("Picked target: \(t.label)\(t.app.isEmpty ? "" : " in \(t.app)") at \(Int((t.rect.minX - shot.display.minX) * k)),\(Int((t.rect.minY - shot.display.minY) * k)),\(Int(t.rect.width * k)),\(Int(t.rect.height * k))")
            }
        } else { l.append("No screenshot is available (Screen Recording permission may be off).") }
        if let t, !t.text.isEmpty { l.append("Target text: \(t.text)") }
        if !s.selection.isEmpty { l.append("Selected text: \(s.selection.prefix(4000))") }
        if !s.text.isEmpty { l.append("Readable text in the window:\n\(s.text.prefix(6000))") }
        let a = Activity.shared.summary
        if Prefs.shared.activity, !a.isEmpty { l.append("Recent activity (oldest first):\n\(a)") }
        return "<screen_context>\n" + l.joined(separator: "\n") + "\n</screen_context>\n\n"
    }

    private func deliver(_ q: String, _ m: Model, _ context: String, _ images: [Data], _ mine: Int) {
        // Catch this model up on anything another model answered in the same chat.
        let end = chat.messages.count - 1
        let live = m.engine == .claude ? claude.holds(chat.claude) : openai.holds(chat.openai)
        let seen = !live ? 0 : m.engine == .claude ? chat.claudeSeen : chat.openaiSeen
        let missed = seen < end ? chat.messages[seen..<end].filter { !$0.failed } : []
        let history = missed.isEmpty ? "" : "<earlier_in_this_chat>\n" + missed.map { "\($0.role == .user ? "User" : "Assistant"): \($0.text)" }.joined(separator: "\n").suffix(24000) + "\n</earlier_in_this_chat>\n\n"
        let broke = spoken ? cutOff.map { "(They talked over your last answer. \($0.isEmpty ? "They had heard none of it" : "The last thing they heard was: \"\($0.suffix(160))\""). Respond to what they say now, and don't repeat yourself.)\n\n" } ?? "" : ""; cutOff = nil
        let aloud = spoken ? "\n\n(This is a live voice call and your answer is read aloud. Open with a very short sentence of two to six words that already answers or reacts, then go on. Talk like a sharp, friendly person: relaxed, contractions, varied sentence lengths. The words come from speech recognition, so work out what they meant if one looks wrong, and if they correct or redirect you, just go with it. One to three sentences in all. No lists, code, symbols or web addresses unless asked.)" : ""
        let t = Turn(text: history + context + broke + q + aloud, images: images)
        let h: (EngineEvent) -> Void = { [weak self] e in
            guard let self, mine == turn else { return }
            switch e {
            case .session(let id): if m.engine == .claude { chat.claude = id } else { chat.openai = id }
            case .searching: searching = true
            case .text(let s): if spoken, raw.isEmpty { Voice.shared.trace("first words from the model") }; if searching { searching = false }; raw += s; show(mine)
            case .done:
                let (text, pts) = Self.parse(raw, shot), go = Prefs.shared.act ? Tags.split(raw).go : nil
                var a = Message(role: .assistant, text: text, note: m.name, pointers: Prefs.shared.pointing ? pts : []); a.offer = go
                chat.messages.append(a); runModel = m
                if m.engine == .claude { chat.claudeSeen = chat.messages.count } else { chat.openaiSeen = chat.messages.count }
                working = false; liveText = ""; save()
                if Prefs.shared.pointing { onPointers?(pts) }
                if go != nil, Prefs.shared.bypass {
                    if spoken { Voice.shared.aside(text) }
                    accept(a, asked: false); return
                }
                if spoken { Voice.shared.answer(text, done: true) }
                if m.engine == .claude { Usage.shared.soon(20, force: true) }
            case .failed(let why, let limit):
                chat.messages.append(Message(role: .assistant, text: why, note: m.name, failed: true, limit: limit))
                if m.engine == .claude, chat.claudeSeen == 0 { chat.claude = nil; claude.stop() }
                working = false; liveText = ""; save()
                if spoken { Voice.shared.answer("Sorry, that didn't work.", done: true) }
            }
        }
        if m.engine == .claude { claude.ask(t, session: live ? chat.claude : nil, slug: m.slug, web: Prefs.shared.web, h) }
        else { openai.ask(t, thread: live ? chat.openai : nil, slug: m.slug, web: Prefs.shared.web, h) }
    }

    // MARK: going and doing
    private var runModel = Model.sonnet, confirming: ((Bool) -> Void)?, stepping: ((String?) -> Void)?
    /// The offer still waiting for an answer, if the last thing said was one.
    var offered: Message? { !working ? chat.messages.last.flatMap { $0.offer != nil && $0.answered == nil ? $0 : nil } : nil }

    var dry = false   // testing: plan the first step, touch nothing
    private func mark(_ m: Message, _ yes: Bool) { if let i = chat.messages.firstIndex(where: { $0.id == m.id }) { chat.messages[i].answered = yes } }
    func decline(_ m: Message) {
        mark(m, false); save()
        if Voice.shared.on { Voice.shared.hold(); Voice.shared.answer("Okay.", done: true) }
    }
    func answerConfirm(_ yes: Bool) { let c = confirming; confirming = nil; run?.confirm = nil; if Voice.shared.on { Voice.shared.hold() }; c?(yes) }

    func accept(_ m: Message, asked yes: Bool = true) {
        guard let goal = m.offer, !working else { return }
        guard Access.trusted(), CGPreflightScreenCaptureAccess() else {
            onSetup?()
            chat.messages.append(Message(role: .assistant, text: "I need Accessibility and Screen Recording turned on for \(Brand.name) before I can do that. I've opened the setup page for you.", note: "", failed: true)); save()
            if Voice.shared.on { Voice.shared.hold(); Voice.shared.answer("I need two permissions first. I've opened the setup page.", done: true) }
            return
        }
        mark(m, true); save()
        let model = runModel.id == "opus" && self.model.id == "auto" ? .sonnet : runModel, talk = Voice.shared.on
        if talk, yes { Voice.shared.hold() }
        let asked = chat.messages.last { $0.role == .user }?.text ?? goal
        working = true; liveText = ""; onPointers?([]); Usage.shared.hold(); run = Run(goal: goal); turn += 1
        let mine = turn
        onRun?(true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.12))
            var news = "\(yes ? "They said yes." : "Go ahead.") They asked: \(asked)\nGoal: \(goal)", end = ""
            steps: for i in 1...24 {
                let l = await Look.take()
                guard mine == turn else { return }
                if ScreenReader.hiddenApps.contains(l.bundle) { end = "I stopped because \(l.app) is a password app, and I stay out of those."; break }
                shot = l.shot; run?.steps = i
                guard let r = await step("<run>\n\(news)\n\n\(l.describe)\n</run>", l.shot.map { [$0.full] } ?? [], model), mine == turn else {
                    if mine == turn { end = "Something went wrong part way, so I stopped. Try again." }; break
                }
                if dry { end = r + "\n(\(l.app), \(l.controls.count) controls, picture \(l.shot != nil))"; print("STEP", end); break }
                let t = Tags.split(r)
                if t.moves.isEmpty, t.confirm == nil, t.bad.isEmpty { end = r; break }
                run?.note = String(Self.parse(r, nil).0.prefix(90))
                news = t.bad.isEmpty ? "Done." : "These weren't understood: \(t.bad.joined(separator: "; "))."
                for (i, m) in t.moves.enumerated() {
                    if !Prefs.shared.bypass, let q = Hand.needsOK(m, l) {
                        let yes = await confirm(q); guard mine == turn else { return }
                        if !yes { end = "Okay, I stopped before that. Nothing after it was done."; break steps }
                    }
                    await onStep?(Hand.spot(m, l))
                    guard mine == turn else { return }
                    let wrong = await Hand.perform(m, l)
                    try? await Task.sleep(for: .seconds(i == t.moves.count - 1 ? 0.4 : 0.2))   // let the screen settle before looking again
                    guard mine == turn else { return }
                    if let wrong { news = "Problem: \(wrong)"; break }
                }
                if let q = t.confirm {
                    let yes = await confirm(q); guard mine == turn else { return }
                    if !yes { end = "Okay, I stopped before that."; break }
                    news = "They said yes to: \(q)"
                }
            }
            guard mine == turn else { return }
            if end.isEmpty { end = "That took more steps than I expected, so I stopped here." }
            let n = run?.steps ?? 0, (text, pts) = Self.parse(end, shot)
            chat.messages.append(Message(role: .assistant, text: text, note: model.name + (n > 2 ? ", \(n - 1) steps" : ""), pointers: Prefs.shared.pointing ? pts : []))
            if model.engine == .claude { chat.claudeSeen = chat.messages.count } else { chat.openaiSeen = chat.messages.count }
            run = nil; working = false; save(); onRun?(false)
            if Prefs.shared.pointing { onPointers?(pts) }
            if talk { Voice.shared.answer(text, done: true) }
            Usage.shared.soon(20, force: true)
        }
    }
    private func confirm(_ q: String) async -> Bool {
        run?.confirm = q
        if Voice.shared.on { Voice.shared.answer(q, done: true) }
        return await withCheckedContinuation { c in confirming = { c.resume(returning: $0) } }
    }
    private func step(_ text: String, _ images: [Data], _ m: Model) async -> String? {
        await withCheckedContinuation { c in
            var out = ""; stepping = { c.resume(returning: $0) }
            let end: (String?) -> Void = { [weak self] r in let s = self?.stepping; self?.stepping = nil; s?(r) }
            let h: (EngineEvent) -> Void = { [weak self] e in
                switch e {
                case .session(let id): if m.engine == .claude { self?.chat.claude = id } else { self?.chat.openai = id }
                case .text(let s): out += s
                case .searching: break
                case .done: end(out)
                case .failed(let why, let limit): end(limit ? why : nil)
                }
            }
            let t = Turn(text: text, images: images)
            if m.engine == .claude { claude.ask(t, session: claude.holds(chat.claude) ? chat.claude : nil, slug: m.slug, web: Prefs.shared.web, h) }
            else { openai.ask(t, thread: openai.holds(chat.openai) ? chat.openai : nil, slug: m.slug, web: Prefs.shared.web, h) }
        }
    }

    private static let tag = try! NSRegularExpression(pattern: #"\s?\[\[point:\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*:([^\]]*)\]\]"#)
    static func parse(_ s: String, _ shot: Shot?) -> (String, [Pointer]) {
        let ns = s as NSString
        var pts: [Pointer] = []
        for m in tag.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let v = (1...4).compactMap { Double(ns.substring(with: m.range(at: $0))) }
            guard v.count == 4, let shot, v[0] < shot.size.width, v[1] < shot.size.height else { continue }
            pts.append(Pointer(label: ns.substring(with: m.range(at: 5)).trimmingCharacters(in: .whitespaces),
                               rect: shot.toScreen(CGRect(x: v[0], y: v[1], width: max(v[2], 8), height: max(v[3], 8)))))
        }
        var out = Tags.split(tag.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")).text
        if let r = out.range(of: "[[", options: .backwards), !out[r.lowerBound...].contains("]]") { out = String(out[..<r.lowerBound]) }
        else if out.hasSuffix("[") { out.removeLast() }
        return (out.trimmingCharacters(in: .whitespacesAndNewlines), Array(pts.prefix(4)))
    }
}
