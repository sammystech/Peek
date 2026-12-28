import SwiftUI
import AVFoundation

/// Accessibility permission. macOS 27.3 renamed it, made it per app, and shows no pop-up for it: people add the app with a + button.
/// The two names are looked up while running, so Peek still builds and runs on older systems.
enum Access {
    private static func name(_ s: String) -> String? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), s).map { $0.assumingMemoryBound(to: CFString.self).pointee as String }
    }
    private static let every: [String: Any] = {
        guard let k = name("kAXTrustedCheckOptionTargetBundleIdentifier"), let all = name("kAXTrustedCheckTargetAllApplications") else { return [:] }
        return [k: all]
    }()
    static var byHand: Bool { !every.isEmpty }                       // 27.3 or later
    static var partly: Bool { byHand && !trusted() && AXIsProcessTrusted() }   // allowed for some apps only
    @discardableResult static func trusted(ask: Bool = false) -> Bool {
        var o = every; o[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String] = ask
        return AXIsProcessTrustedWithOptions(o as CFDictionary)
    }
}

/// What's connected and allowed. Sign-ins happen in the official tools; Peek only asks them whether you're signed in.
final class Setup: ObservableObject {
    static let shared = Setup()
    enum Link: Equatable { case checking, missing, out, on(String) }
    enum Test: Equatable { case idle, running, good(String), bad(String) }
    @Published var claude = Link.checking
    @Published var gpt = Link.checking
    @Published var test = Test.idle
    @Published var waiting: Set<String> = []      // rows whose Terminal step is still going
    @Published var tick = 0
    @Published var asked: [String: Date] = [:]    // when each Allow was last pressed
    @Published var granted = false                // Screen Recording is on, but this run of the app started before that
    private var timer: Timer?, engine: ClaudeEngine?, other: OpenAIEngine?

    var canRead: Bool { Access.trusted() }
    var canSee: Bool { CGPreflightScreenCaptureAccess() }
    var canHear: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    var account: Bool { claude.ok || gpt.ok }
    var ready: Bool { account && canRead && canSee }

    func watch() {
        refresh(); timer?.invalidate(); var n = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            n += 1; tick += 1; if n % 3 == 0, !waiting.isEmpty { refresh() }
            if n % 2 == 0, !canSee, !granted, asked["ScreenCapture"] != nil { recheckScreen() }
        }
    }
    func unwatch() { timer?.invalidate(); timer = nil; engine?.stop(); engine = nil; other?.stop(); other = nil; if test == .running { test = .idle } }
    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let c = Self.claudeLink(Self.run("claude", ["auth", "status"])), g = Self.gptLink(Self.run("codex", ["login", "status"]))
            DispatchQueue.main.async {
                if self.claude != c { self.claude = c }; if self.gpt != g { self.gpt = g }
                if c.ok { self.waiting.remove("claude") }; if g.ok { self.waiting.remove("chatgpt") }; if Speaker.available { self.waiting.remove("voice") }
                // Only one account? Then that's the one to use.
                let openai = Model.find(Prefs.shared.modelID).engine == .openai
                if g.ok, !c.ok, c != .checking, !openai { Prefs.shared.modelID = Model.astra.id }
                if c.ok, !g.ok, g != .checking, openai { Prefs.shared.modelID = Model.auto.id }
            }
        }
    }
    static func run(_ tool: String, _ a: [String]) -> (Int32, String)? {
        guard let bin = Paths.tool(tool) else { return nil }
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: bin); p.arguments = a; p.environment = Paths.env
        p.currentDirectoryURL = URL(fileURLWithPath: Paths.chats); p.standardOutput = o; p.standardError = o; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { p.terminate() } }
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    static func claudeLink(_ r: (Int32, String)?) -> Link {
        guard let r else { return .missing }
        guard let j = try? JSONSerialization.jsonObject(with: Data(r.1.utf8)) as? [String: Any], j["loggedIn"] as? Bool == true else { return .out }
        let plan = (j["subscriptionType"] as? String ?? "").capitalized; return .on(plan.isEmpty ? "Connected" : "Connected, \(plan) plan")
    }
    static func gptLink(_ r: (Int32, String)?) -> Link {
        guard let r else { return .missing }
        return r.0 == 0 && r.1.contains("Logged in") ? .on("Connected") : .out
    }

    /// Sign-ins and installs run where you can see them: a short script in Terminal.
    func terminal(_ script: String, _ row: String) {
        guard let from = Bundle.main.url(forResource: script, withExtension: "sh"), let s = try? String(contentsOf: from, encoding: .utf8) else { return }
        let top = "#!/bin/bash\nexport PEEK_HOME='\(Paths.root)' PEEK_PLAN='\(Brand.plan ? "1" : "")'\n", d = Data((top + s).utf8)
        let to = URL(fileURLWithPath: Paths.root + "/\(script).command")
        do {
            try d.write(to: to); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: to.path)
            waiting.insert(row); NSWorkspace.shared.open(to)
        } catch { waiting.remove(row) }
    }
    /// Always ends with the right System Settings page open. macOS's own pop-up only shows the first time.
    func allow(_ what: String) {
        asked[what] = Date()
        switch what {
        case "Accessibility": Access.trusted(ask: true)
        case "ScreenCapture": CGRequestScreenCaptureAccess()
        default:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.tick += 1 } }; return }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Self.pane(what) }
    }
    /// A switch can look on but belong to an older copy of the app. This clears Peek's own entry and asks again.
    func reset(_ what: String) {
        DispatchQueue.global().async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil"); p.arguments = ["reset", what, Bundle.main.bundleIdentifier ?? ""]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { p.waitUntilExit() }
            DispatchQueue.main.async { self.allow(what) }
        }
    }
    func stuck(_ what: String) -> Bool { asked[what].map { Date().timeIntervalSince($0) > 15 } ?? false }
    /// macOS tells a running app "no" until it restarts, so ask through a fresh copy.
    private func recheckScreen() {
        guard let me = Bundle.main.executableURL else { return }
        DispatchQueue.global().async {
            let p = Process(), o = Pipe(); p.executableURL = me; p.arguments = ["--cansee"]; p.standardOutput = o; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let yes = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).hasPrefix("yes")
            DispatchQueue.main.async { if yes { self.granted = true } }
        }
    }
    static func pane(_ s: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(s)")!) }
    static func relaunch() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run(); NSApp.terminate(nil)
    }

    /// One tiny real question, with a real look at the screen, through the account you connected.
    func check() {
        guard test != .running else { return }
        guard account else { test = .bad("Connect Claude or ChatGPT first."); return }
        guard canSee else { test = .bad("Allow Screen Recording first, then try again."); return }
        guard canRead else { test = .bad("Allow Accessibility first, then try again."); return }
        test = .running
        Task { @MainActor in
            guard await ScreenReader.capture(at: ChatStore.mouse, closeup: nil) != nil else { test = .bad("Peek still can't see the screen. Restart Peek and try again."); return }
            var said = ""; let useClaude = claude.ok, who = useClaude ? "Claude" : "ChatGPT"
            let h: (EngineEvent) -> Void = { [weak self] e in
                guard let self, test == .running else { return }
                switch e {
                case .text(let s): said += s
                case .done: test = said.isEmpty ? .bad("\(who) connected but didn't answer. Try again.") : .good("\(who) answered and Peek can see your screen."); engine?.stop(); other?.stop()
                case .failed(let why, _): test = .bad(why); engine?.stop(); other?.stop()
                default: break
                }
            }
            let q = Turn(text: "Setup check. Reply with the single word: ready", images: [])
            for _ in 0..<2 {   // a fresh start fixes most stalls, so try twice
                said = ""
                if useClaude { let e = ClaudeEngine(); engine = e; e.ask(q, session: nil, slug: Model.haiku.slug, web: false, h) }
                else { let e = OpenAIEngine(); other = e; e.ask(q, thread: nil, slug: Model.sol.slug, web: false, h) }
                for _ in 0..<50 where test == .running { try? await Task.sleep(for: .milliseconds(500)) }
                if test != .running { return }
                engine?.stop(); other?.stop()
            }
            test = .bad("\(who) didn't answer. Check your internet and try again.")
        }
    }
}
extension Setup.Link { var ok: Bool { if case .on = self { return true }; return false } }

/// One list: connect, allow, check. Everything ticks itself off.
struct SetupView: View {
    @ObservedObject var m = Setup.shared
    @ObservedObject var p = Prefs.shared
    var demo: (Setup.Link, Setup.Link, Bool, Setup.Test)? = nil   // for drawing previews
    var done: () -> Void = {}
    private var claude: Setup.Link { demo?.0 ?? m.claude }
    private var gpt: Setup.Link { demo?.1 ?? m.gpt }
    private var read: Bool { demo?.2 ?? m.canRead }
    private var see: Bool { demo?.2 ?? m.canSee }
    private var hear: Bool { demo?.2 ?? m.canHear }
    private var test: Setup.Test { demo?.3 ?? m.test }
    private var ready: Bool { (claude.ok || gpt.ok) && read && see }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Mark().fill(Theme.accent).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Set up \(Brand.name)").font(Theme.serif(25)).foregroundStyle(Theme.text)
                    Text("Ask about anything on your screen. This takes about two minutes.").font(Theme.sans(13.5)).foregroundStyle(Theme.sub)
                }
            }
            group("Connect an account (one is enough)") {
                account("Claude", "claude", claude, "connect-claude"); line
                account("ChatGPT", "chatgpt", gpt, "connect-chatgpt")
            }
            group("Allow these") {
                permit("Accessibility", "Accessibility", "For the shortcut, and to click for you when you say yes", read); line
                if demo == nil, !see, m.granted { item("Screen Recording", "Allowed. It starts working after a quick restart", false, "Restart") { Setup.relaunch() } }
                else { permit("Screen Recording", "ScreenCapture", "So it can see your screen when you ask", see) }
                line
                permit("Microphone", "Microphone", "Optional, for talking to it", hear); line
                item("Natural voice", m.waiting.contains("voice") ? "Installing in Terminal" : "Optional, about 2 GB, runs on this Mac", demo?.2 ?? Speaker.available, "Install") { m.terminal("install-voice", "voice") }
            }
            group("Choose what it does") {
                toggle("Go and do things on screen", p.bypass ? "Bypass permissions is on, so it won't ask" : "Asks you first, every time", $p.act); line
                toggle("Read answers aloud", "When you ask by voice", $p.speak); line
                toggle("Open at login", nil, Binding(get: { demo == nil && p.atLogin }, set: { p.atLogin = $0 }))
            }
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(checkTitle).font(Theme.sans(14, .medium)).foregroundStyle(Theme.text)
                    Text(checkText).font(Theme.sans(12.5)).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if case .good = test { big("Start using Peek") { p.welcomed = true; done() } }
                else {
                    if test == .running { PulsingSpark().frame(width: 20, height: 20) } else { if ready { big("Check it works") { m.check() } } else { Text("Check it works").font(Theme.sans(13, .semibold)).foregroundStyle(Theme.sub).padding(.horizontal, 14).padding(.vertical, 7).background(Theme.bubble, in: RoundedRectangle(cornerRadius: 8, style: .continuous)) } }
                }
            }
            if case .good = test {} else { Button("Skip for now") { p.welcomed = true; done() }.buttonStyle(.plain).font(Theme.sans(12.5)).foregroundStyle(Theme.sub) }
        }
        .padding(26).padding(.top, 14).frame(width: 560).background(Theme.bg)
        .onAppear { if demo == nil { m.watch() } }.onDisappear { if demo == nil { m.unwatch() } }
    }
    private var checkTitle: String { switch test { case .good: "Everything works"; case .bad: "Not working yet"; case .running: "Checking"; case .idle: ready ? "Ready to check" : "Almost there" } }
    private var checkText: String {
        switch test {
        case .good(let s), .bad(let s): s
        case .running: "Asking one tiny question"
        case .idle: ready ? "Peek asks one tiny question to make sure it all works." : !(claude.ok || gpt.ok) ? "Connect Claude or ChatGPT to continue." : "Allow Accessibility and Screen Recording to continue."
        }
    }
    private func account(_ name: String, _ row: String, _ l: Setup.Link, _ script: String) -> some View {
        let text = switch l { case .on(let s): s; case .checking: "Checking"; case .missing: "Installs \(row == "claude" ? "Claude Code" : "Codex"), then signs you in"
        case .out: row == "claude" && !Brand.plan ? "Signs in with an Anthropic API account, billed by use" : "Signs in with your \(name) plan, in your browser" }
        return item(name, !l.ok && m.waiting.contains(row) ? "Finish signing in, then come back here" : text, l.ok, "Connect") { m.terminal(script, row) }
    }
    @ViewBuilder private func permit(_ t: String, _ what: String, _ why: String, _ ok: Bool) -> some View {
        let asked = demo == nil && m.asked[what] != nil
        let steps = what == "Accessibility" && Access.byHand
        item(t, !ok && asked ? (steps ? "Three steps in the window that opened:" : "Switch on \(Brand.name) in the window that opened") : why, ok, asked ? "Open again" : "Allow") { m.allow(what) }
        if !ok, asked, steps {
            VStack(alignment: .leading, spacing: 5) {
                if Access.partly { step("\(Brand.name) is allowed for some apps only. Click ⓘ next to \(Brand.name) and let it control your entire Mac.") }
                else {
                    step("1. Click + under the list.")
                    step("2. Choose \(Brand.name) in Applications.")
                    step("3. Click Override System Protections, then OK each warning and allow it.")
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 12)
        }
        if !ok, demo == nil, m.stuck(what), !steps {
            HStack(spacing: 8) {
                Text("Already switched on?").font(Theme.sans(12)).foregroundStyle(Theme.sub); Spacer()
                if what == "ScreenCapture" { Pill("Restart") { Setup.relaunch() } }
                Pill("Reset and ask again") { m.reset(what) }
            }.padding(.horizontal, 14).padding(.bottom, 11)
        }
    }
    private func step(_ s: String) -> some View { Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
    private func item(_ t: String, _ d: String, _ ok: Bool, _ verb: String, _ a: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { Text(t).font(Theme.sans(14)).foregroundStyle(Theme.text); Text(d).font(Theme.sans(12)).foregroundStyle(Theme.sub) }
            Spacer()
            if ok { Label("On", systemImage: "checkmark").font(Theme.sans(13, .medium)).foregroundStyle(Theme.sub).padding(.trailing, 4) } else { big(verb, a) }
        }.padding(.horizontal, 14).padding(.vertical, 10).accessibilityElement(children: .contain)
    }
    private func big(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Text(t).font(Theme.sans(13, .semibold)).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 7).background(Theme.accentDeep, in: RoundedRectangle(cornerRadius: 8, style: .continuous)) }.buttonStyle(.plain)
    }
    private func toggle(_ t: String, _ d: String?, _ b: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) { Text(t).font(Theme.sans(14)).foregroundStyle(Theme.text); if let d { Text(d).font(Theme.sans(12)).foregroundStyle(Theme.sub) } }
            Spacer(); Toggle(t, isOn: b).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent)
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }
    private var line: some View { Rectangle().fill(Theme.line).frame(height: 1) }
    private func group<V: View>(_ t: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.sub)
            VStack(spacing: 0, content: v).background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
        }
    }
}
