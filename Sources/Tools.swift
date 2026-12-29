import SwiftUI
import AppKit
import Speech
import AVFoundation

/// Developer commands: draw the UI to PNGs and ask real questions from the command line.
enum Tools {
    static func run(_ a: [String]) -> Bool {
        ChatStore.testing = true; defer { ChatStore.testing = false }
        switch a[1] {
        case "--icon": MainActor.assumeIsolated { png(AppIconArt(), a[2], 1) }
        case "--render": Theme.registerFonts(); MainActor.assumeIsolated { render(a[2]) }
        case "--ask": Theme.registerFonts(); ask(a)
        case "--check": check()
        case "--bench": MainActor.assumeIsolated { Bench.run() }
        case "--wave":   // frames of the voice animation: --wave recording out.png [--light]
            MainActor.assumeIsolated {
                let dark = !a.contains("--light"), x = Rehearsal.load(a[2]), b = Bands(), wave = Wave(); var cells: [NSImage] = [], beat = 0
                let talk = min(x.count / 267, 200)
                for f in 0..<(talk + 60) {
                    let v = f < talk ? b.next(Array(x[f * 267..<(f + 1) * 267])) : [Float](repeating: 0, count: 16); if f < talk, f % 17 == 0 { beat += 1 }
                    wave.step(1 / 60, bands: v, beat: beat, state: f >= talk ? .thinking : f < talk / 2 ? .listening : .speaking)
                    if f % ((talk + 60) / 15) == 8 { let r = ImageRenderer(content: Canvas { c, s in wave.draw(&c, s, dark: dark) }.frame(width: 420, height: 112).background(Theme.bg).environment(\.colorScheme, dark ? .dark : .light)); r.scale = 1; cells.append(r.nsImage!) }
                }
                png(VStack(spacing: 4) { ForEach(0..<5, id: \.self) { y in HStack(spacing: 4) { ForEach(0..<3, id: \.self) { x in if y * 3 + x < cells.count { Image(nsImage: cells[y * 3 + x]) } } } } }, a[3], 1, dark: dark)
            }
        case "--plan":
            let c = ChatStore.shared; c.dry = true; c.useScreen = true; Activity.shared.start(); c.snap = ScreenReader.snapshot(Activity.shared.front)
            c.draft = a[2]; c.send(using: .sonnet); let end = Date().addingTimeInterval(45)
            while c.working, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            print("SAID", c.chat.messages.last?.text ?? "", "| OFFER", c.offered?.offer ?? "none")
            if a.contains("--bypass") { print("started by itself:", c.chat.messages.contains { $0.offer != nil && $0.answered == true }) }
            if let o = c.offered { c.accept(o); while c.working, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
            c.claude.stop()
        case "--setup":   // real sign-in status and the real check
            let m = Setup.shared; m.watch(); let end = Date().addingTimeInterval(50)
            while m.claude == .checking, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            print("claude", m.claude, "| chatgpt", m.gpt, "| read", m.canRead, "see", m.canSee, "voice", Speaker.available)
            m.check(); while m.test == .running, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            print("check", m.test); m.unwatch()
        case "--cansee": print(CGPreflightScreenCaptureAccess() ? "yes" : "no", "accessibility:", Access.trusted())
        case "--mic":   // sets the microphone up without switching it on
            let (_, c) = AsyncStream<AnalyzerInput>.makeStream(), e = try! Voice.mic(Hearing(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!, c) { _, _, _ in })
            print("mic:", e.device.localizedName, "built-in:", e.device.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn), "usual:", AVCaptureDevice.default(for: .audio)?.localizedName ?? "none", "running:", e.session.isRunning)
            // the same path a real sound takes, with a made-up tone
            let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: true)!, p = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 1024)!; p.frameLength = 1024
            for i in 0..<1024 { p.floatChannelData![0][i] = 0.3 * sin(Float(i) * 0.05) }
            var s: CMSampleBuffer?; var t = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: f.formatDescription, sampleCount: 1024, sampleTimingEntryCount: 1, sampleTimingArray: &t, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &s)
            CMSampleBufferSetDataBufferFromAudioBufferList(s!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: p.audioBufferList)
            let back = Ear.buffer(s!); print("tone in \(Voice.loudness(p)) out \(back.map { Voice.loudness($0) } ?? -1), \(back?.frameLength ?? 0) samples")
        case "--hear": hear(a[2])
        case "--talk":   // a whole call, silently: --talk question [--then words] [--after seconds] [--when speaking|thinking] [--echo loudness]
            func opt(_ n: String) -> String? { a.firstIndex(of: n).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
            let v = Voice.shared, t0 = Date(), room = Rehearsal(a[2], echo: Float(opt("--echo") ?? "0") ?? 0); var was = "", spoke: Date?, cue: Date?, turns = 0
            let when = opt("--when") ?? "speaking"; v.rehearsal = room; v.start(hold: false)
            func at() -> String { String(format: "%5.2f", Date().timeIntervalSince(t0)) }
            if a.contains("--trace") { v.trace = { print("   ", at(), $0) } }
            var hushed = false
            while Date().timeIntervalSince(t0) < 26 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                let now = "\(v.state)"
                if now != was {
                    if now == "speaking" { print(at(), "SPEAKING", String(format: "%.2fs after you stopped:", Date().timeIntervalSince(room.doneAt)), v.saying); turns += 1; spoke = Date() }
                    else if was == "speaking", let c = cue, room.busy || Date().timeIntervalSince(room.doneAt) < 1 { print(at(), "LISTENING", String(format: "%.2fs after you started talking:", Date().timeIntervalSince(c)), v.heard) }
                    else { print(at(), now, String(format: "(%.2fs after you stopped)", Date().timeIntervalSince(room.doneAt)), v.heard) }
                    fflush(stdout); was = now; if now == when, spoke == nil { spoke = Date() }
                }
                if let c = cue, !hushed, Speaker.shared.paused || v.state == .listening { hushed = true; print(at(), "WENT QUIET", String(format: "%.2fs after you started talking", Date().timeIntervalSince(c))) }
                if let f = opt("--then"), cue == nil, let s = spoke, Date().timeIntervalSince(s) > Double(opt("--after") ?? "1.5")! { cue = Date(); room.say(f); print(at(), "you talk over it") }
                if v.state == .off, Date().timeIntervalSince(t0) > 1 { break }
                if v.state == .listening, v.heard.isEmpty, turns > 0, opt("--then") == nil || cue != nil, !room.busy, Date().timeIntervalSince(room.doneAt) > 4 { break }
            }
            for m in ChatStore.shared.chat.messages { print("-", m.text) }
            print("natural sentences finished:", Speaker.shared.spokenClips, "beats:", v.beat, "mic:", Ear.pick?.localizedName ?? "none"); Speaker.shared.rest()
            print("problem:", v.problem ?? "none"); ChatStore.shared.claude.stop()
        case "--usage":
            let u = Usage.shared; u.refresh()
            let end = Date().addingTimeInterval(12); while u.week == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            print(u.line, u.session as Any, u.week as Any); ChatStore.shared.claude.stop()
        case "--target":   // what the picker would choose at each x,y pair
            _ = ScreenReader.target(at: CGPoint(x: Double(a[2])!, y: Double(a[3])!)); usleep(700_000)
            for i in stride(from: 2, to: a.count - 1, by: 2) {
                let t = ScreenReader.target(at: CGPoint(x: Double(a[i])!, y: Double(a[i + 1])!))
                print(a[i], a[i + 1], ScreenReader.windows().first?.app ?? "", t.map { "\($0.kind) \($0.label) \($0.rect.integral) \($0.text.prefix(60))" } ?? "nothing")
            }
        default: return false
        }
        return true
    }
    @MainActor static func png<V: View>(_ v: V, _ path: String, _ scale: CGFloat, dark: Bool = false) {
        let h = NSHostingView(rootView: v.environment(\.colorScheme, dark ? .dark : .light))
        h.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.frame = NSRect(origin: .zero, size: h.fittingSize)
        let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.appearance = h.appearance; w.backgroundColor = .clear; w.isOpaque = false; w.contentView = h
        for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.06)); h.layoutSubtreeIfNeeded() }
        let s = h.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s.width * scale), pixelsHigh: Int(s.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = s; h.cacheDisplay(in: h.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    @MainActor static func render(_ dir: String) {
        _ = NSApplication.shared
        func store(_ msgs: [Message], live: String? = nil, target: Target? = nil) -> ChatStore {
            let s = ChatStore(); s.recent = []; s.chat.messages = msgs; s.chat.title = msgs.first?.text ?? ""
            s.snap.app = "Safari"; s.snap.pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier ?? 0
            s.target = target; if let live { s.working = true; s.liveText = live }
            return s
        }
        let q = Message(role: .user, text: "Which of these settings makes the export smaller?")
        let good = Message(role: .assistant, text: "Lower the **bitrate** first. It's at 80 Mbps, and 20 looks the same for a phone video.\n\n1. Set *Target Bitrate* to `20`\n2. Leave the resolution alone\n\n```\nffmpeg -i in.mov -b:v 20M out.mp4\n```\n\nThat takes the file from about 600 MB to 150 MB.", note: "Sonnet 5.6",
                           pointers: [Pointer(label: "Target Bitrate", rect: .zero), Pointer(label: "Export", rect: .zero)])
        let bad = Message(role: .assistant, text: "You've hit your weekly limit. It resets at 11 PM.", note: "Opus 5.6", failed: true, limit: true)
        for dark in [false, true] {
            let k = dark ? "dark" : "light"
            func panel(_ n: String, _ s: ChatStore) { png(PanelView(s: s, act: PanelActions()).padding(20).background(Color.gray.opacity(0.35)), "\(dir)/\(n)-\(k).png", 2, dark: dark) }
            panel("empty", store([], target: Target(rect: .zero, label: "Image", app: "Safari")))
            panel("chat", store([q, good]))
            panel("live", store([q], live: "Lower the bitrate"))
            panel("limit", store([q, bad]))
            for (n, w, s) in [("plus", "Accessibility", Guide.Stage.list), ("warn", "Accessibility", .dialog), ("screen", "ScreenCapture", .list), ("done", "Accessibility", .done)] {
                let g = Guide(); g.what = w; g.stage = s; png(GuideCard(g: g), "\(dir)/guide-\(n)-\(k).png", 2, dark: dark)
            }
            png(SetupView(demo: (.out, .missing, false, .idle)), "\(dir)/setup-new-\(k).png", 2, dark: dark)
            png(SetupView(demo: (.on("Connected, Max plan"), .out, true, .good("Claude answered and Peek can see your screen."))), "\(dir)/setup-done-\(k).png", 2, dark: dark)
            png(SettingsView(demo: (false, false)), "\(dir)/settings-\(k).png", 2, dark: dark)
            Usage.shared.session = .init(used: 11, resets: Date().addingTimeInterval(7000)); Usage.shared.week = .init(used: 95, resets: Date().addingTimeInterval(90000))
            func win(_ n: String, _ s: ChatStore) {
                s.recent = ["Which export setting is smaller?", "Is this story real", "What's wrong with this wiring", "Translate this menu", "Why won't Xcode sign this"].enumerated().map { i, t in
                    var c = Chat(); c.title = t; c.updated = Date().addingTimeInterval(-86400 * Double(i / 2)); c.messages = [q]; if i == 0 { c.id = s.chat.id }; return c }
                png(MainView(s: s, act: PanelActions()).frame(width: 980, height: 660), "\(dir)/window-\(n)-\(k).png", 1.5, dark: dark)
            }
            var of = Message(role: .assistant, text: "Dark mode is in System Settings. Want me to take you there?", note: "Sonnet 5.6"); of.offer = "Open the Appearance settings"
            panel("offer", store([q, of]))
            let rs = store([q]); rs.working = true; rs.run = Run(goal: "Open the Appearance settings", note: "Opening System Settings"); panel("run", rs)
            rs.run?.confirm = "Click \u{201C}Send\u{201D} in Mail?"; panel("confirm", rs)
            win("home", store([])); win("chat", store([q, good]))
            Voice.shared.state = .listening; Voice.shared.heard = "What does this error mean and how do I"; Voice.shared.level = 0.7; Bands.now = [0.5, 0.7, 0.85, 0.8, 0.6, 0.45, 0.6, 0.7, 0.5, 0.35, 0.3, 0.42, 0.3, 0.2, 0.15, 0.1]
            panel("voice", store([])); win("voice", store([]))
            Voice.shared.state = .speaking; Voice.shared.saying = "It's in the sidebar, right under Appearance."; Voice.shared.spokenAt = 12; panel("speaking", store([]))
            Voice.shared.state = .off; Voice.shared.heard = ""
        }
    }

    /// `--ask <model> <question> [out.png]`: the real path end to end, then the answer's boxes drawn over the screenshot.
    static func ask(_ a: [String]) {
        _ = NSApplication.shared
        Activity.shared.start()
        let s = ChatStore.shared, before = Prefs.shared.modelID
        defer { Prefs.shared.modelID = before }
        Prefs.shared.modelID = a[2]
        s.snap = ScreenReader.snapshot(Activity.shared.front); s.warm()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        let t0 = Date(); var first: TimeInterval?
        for q in a[3].components(separatedBy: "||") {
            let t1 = Date(); first = nil
            s.draft = q; s.send()
            while s.working, Date().timeIntervalSince(t1) < 50 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                if first == nil, !s.liveText.isEmpty { first = Date().timeIntervalSince(t1) }
            }
            let m = s.chat.messages.last!
            print("Q: \(q)\nA [\(m.note)] first \(String(format: "%.1f", first ?? -1))s, total \(String(format: "%.1f", Date().timeIntervalSince(t1)))s failed=\(m.failed)\n\(m.text)\npointers: \(m.pointers.map { "\($0.label) \($0.rect.integral)" })\n")
        }
        print("session \(s.chat.claude ?? "-") thread \(s.chat.openai ?? "-") in \(Int(Date().timeIntervalSince(t0)))s")
        if a.count > 4, let m = s.chat.messages.last {
            let done = DispatchSemaphore(value: 0); var shot: Shot?
            Task.detached { shot = await ScreenReader.capture(at: CGPoint(x: 100, y: 100), closeup: nil); done.signal() }
            while done.wait(timeout: .now()) != .success { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            if let shot, let img = NSImage(data: shot.full) {
                let o = OverlayModel(); o.pointers = m.pointers
                MainActor.assumeIsolated {
                    png(ZStack { Image(nsImage: img).resizable(); OverlayView(m: o, origin: shot.display.origin, size: shot.display.size) }.frame(width: shot.display.width, height: shot.display.height), a[4], 1)
                }
            }
        }
        s.claude.stop(); s.openai.stop()
    }

    /// `--hear file`: runs a recording through the same recognizer the microphone uses.
    static func hear(_ path: String) {
        var done = false
        Task {
            do {
                let t = try await Voice.transcriber(), a = SpeechAnalyzer(modules: [t])
                let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t])!
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: path)), conv = AVAudioConverter(from: file.processingFormat, to: f)!
                let (stream, c) = AsyncStream<AnalyzerInput>.makeStream(); let t0 = Date()
                let read = Task { var s = ""; for try await r in t.results where r.isFinal { s += String(r.text.characters) }; return s }
                try await a.start(inputSequence: stream)
                while file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) {
                    try file.read(into: b); if b.frameLength == 0 { break }
                    if let o = Voice.convert(b, conv, f) { c.yield(AnalyzerInput(buffer: o)) }
                }
                c.finish(); try await a.finalizeAndFinishThroughEndOfInput()
                print("heard: \(try await read.value) (\(String(format: "%.2f", Date().timeIntervalSince(t0)))s)")
            } catch { print("error \(error)") }
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    /// Fast checks of the pure logic.
    static func check() {
        var bad = 0
        func ok(_ n: String, _ c: Bool) { print(c ? "ok   \(n)" : "FAIL \(n)"); if !c { bad += 1 } }
        let shot = Shot(full: Data(), size: CGSize(width: 1000, height: 500), display: CGRect(x: 100, y: 50, width: 2000, height: 1000))
        let (t, p) = ChatStore.parse("Click **Share** [[point:10,20,30,40:Share button]] now.", shot)
        ok("tag removed from text", t == "Click **Share** now.")
        ok("point mapped to screen", p.first?.rect == CGRect(x: 120, y: 90, width: 60, height: 80) && p.first?.label == "Share button")
        ok("half-arrived tag hidden", ChatStore.parse("Click Share [[point:10,2", shot).0 == "Click Share")
        ok("off-screen point dropped", ChatStore.parse("x [[point:5000,2,3,4:a]]", shot).1.isEmpty)
        ok("at most four points", ChatStore.parse(String(repeating: "[[point:1,2,3,4:a]]", count: 9), shot).1.count == 4)
        ok("quick question to Sonnet", Model.route("what is this", codeApp: false) == .sonnet)
        ok("hard question to Opus", Model.route("why does this fail", codeApp: false) == .opus)
        func taps(_ seq: [(UInt16, Bool, TimeInterval)], key at: TimeInterval? = nil) -> Bool {
            let d = DoubleTap(); var hit = false; d.fire = { hit = true }
            for (c, down, ts) in seq {
                if let at, ts > at { d.see(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: at, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!) }
                d.see(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .command : [], timestamp: ts, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: c)!)
            }
            return hit
        }
        if Prefs.shared.shortcut == .command {
            ok("double ⌘ opens", taps([(55, true, 1), (55, false, 1.08), (55, true, 1.2), (55, false, 1.28)]))
            ok("slow taps ignored", !taps([(55, true, 1), (55, false, 1.08), (55, true, 1.9), (55, false, 1.98)]))
            ok("⌘C then ⌘ ignored", !taps([(55, true, 1), (55, false, 1.15), (55, true, 1.3), (55, false, 1.4)], key: 1.05))
            ok("typing between taps ignored", !taps([(55, true, 1), (55, false, 1.08), (55, true, 1.2), (55, false, 1.28)], key: 1.14))
            ok("holding ⌘ ignored", !taps([(55, true, 1), (55, false, 1.08), (55, true, 1.2), (55, false, 1.9)]))
            let h = DoubleTap(); var log = ""; h.fire = { log += "F" }; h.hold = { log += $0 ? "D" : "U" }
            func k(_ down: Bool, _ ts: TimeInterval) { h.see(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .command : [], timestamp: ts, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)!) }
            k(true, 1); k(false, 1.08); k(true, 1.2); RunLoop.main.run(until: Date().addingTimeInterval(0.5)); k(false, 1.7)
            ok("holding the second tap talks until release", log == "DU")
            ok("left then right ⌘ ignored", !taps([(55, true, 1), (55, false, 1.08), (54, true, 1.2), (54, false, 1.28)]))
        }
        let sp = Talk.words("The moon is drifting away from us, and it's slowly getting farther.")
        ok("mm-hm doesn't interrupt", !Talk.cutsIn("Mm hmm, yeah.", of: sp, final: true) && !Talk.cutsIn("hem Yeah", of: sp, final: false))
        ok("stop and why interrupt", Talk.cutsIn("Wait", of: sp, final: false) && Talk.cutsIn("Why?", of: sp, final: true) && Talk.cutsIn("Yes do it", of: sp, final: true))
        ok("its own words don't interrupt", Talk.strip("the moon is drifting", of: sp).1 == 0 && Talk.strip("away from us what about Mars", of: sp).0 == "what about Mars")
        ok("waits when you trail off", Talk.patience("How far away is the") > 1 && Talk.patience("How far is Mars?") < 0.5 && Talk.patience("I was thinking,") > 1)
        ok("stop and bye are understood", Talk.isStop("Wait, stop.") && Talk.isBye("That's all, thanks.") && !Talk.isStop("Stop the timer"))
        ok("a long opener starts with its first half", Voice.parts("The settings you want are in the menu at the top, right next to the search field.", opening: true).first == "The settings you want are in the menu at the top,")
        ok("a short opener goes first", Voice.parts("It's 56. Easy one to remember.", opening: true) == ["It's 56.", "Easy one to remember."])
        let v = Voice.next("Hi there. How are", from: 0, done: false)
        ok("speaks whole sentences only", v.0 == "Hi there." && Voice.next("Hi there. How are you?", from: v.1, done: true).0 == "How are you?")
        ok("speech drops markup", Voice.next("Set **this** to `20`.", from: 0, done: true).0 == "Set this to 20.")
        ok("code isn't read out", Voice.next("Run:\n```\nrm x\n```\nDone.", from: 0, done: true).0.contains("rm") == false)
        ok("waits inside code", Voice.next("Run:\n```\nrm x\n", from: 0, done: false).0 == "")
        ok("usage read", Usage.read(["utilization": 95, "resets_at": "2026-12-28T18:00:00+00:00"]).map { Usage.left($0) == 5 && $0.resets != nil } == true)
        var c = Chat(); c.title = "t"; c.claude = "abc"
        ok("saved chats hold no Claude session", (try? JSONEncoder().encode(c)).map { !String(decoding: $0, as: UTF8.self).contains("abc") } == true)
        ok("old history still opens", (try? JSONDecoder().decode([Chat].self, from: Data(#"[{"id":"\(UUID())","title":"x","messages":[],"claudeSeen":2,"openaiSeen":0,"updated":1,"inClaude":true}]"#.replacingOccurrences(of: #"\(UUID())"#, with: UUID().uuidString).utf8))) != nil)
        ok("moves read", Move.parse("click 12") == .click(12) && Move.parse("click 640, 380") == .at(CGPoint(x: 640, y: 380)) && Move.parse("menu View > Show Sidebar") == .menu(["View", "Show Sidebar"]) && Move.parse("key cmd+f") == .key("cmd+f"))
        ok("odd moves refused", Move.parse("url file:///etc/passwd") == nil && Move.parse("url javascript:alert(1)") == nil && Move.parse("run rm") == nil && Move.parse("key foo+z") == nil)
        let tg = Tags.split("Opening it. [[do:open Notes]] [[do:key cmd+n]]")
        ok("steps split from words", tg.text == "Opening it." && tg.moves == [.open("Notes"), .key("cmd+n")])
        ok("offer hidden from the answer", ChatStore.parse("Want me to? [[go:Open Notes]]", nil).0 == "Want me to?" && Tags.split("x [[go:Open Notes]]").go == "Open Notes")
        ok("yes and no understood", Tags.isYes("Yes, please.") == true && Tags.isYes("Yeah go ahead") == true && Tags.isYes("no thanks") == false && Tags.isYes("Okay but what does it do?") == nil && Tags.isYes("Now what is this") == nil && Tags.isYes("Google it") == nil && Tags.isYes("Notes app") == nil)
        ok("serious buttons ask first", ["Send", "Delete Photo", "Place your order", "Don\u{2019}t Save", "Buy now"].allSatisfy(Hand.isGrave) && !["Appearance", "Search", "Sender names", "Next", "Postcards"].contains(where: Hand.isGrave))
        var lk = Look(); lk.app = "Mail"; lk.controls = [Control(el: AXUIElementCreateSystemWide(), role: "AXButton", label: "Send", rect: CGRect(x: 0, y: 0, width: 10, height: 10))]
        ok("clicking Send asks", Hand.needsOK(.click(0), lk) != nil && Hand.needsOK(.key("cmd+return"), lk) != nil && Hand.needsOK(.menu(["File", "Move to Trash"]), lk) != nil && Hand.needsOK(.key("cmd+f"), lk) == nil)
        ok("sign-in status read", Setup.claudeLink((0, #"{"loggedIn":true,"subscriptionType":"max"}"#)) == .on("Connected, Max plan") && Setup.claudeLink((1, #"{"loggedIn":false}"#)) == .out && Setup.claudeLink(nil) == .missing && Setup.gptLink((0, "Logged in using ChatGPT")) == .on("Connected") && Setup.gptLink((1, "Not logged in")) == .out)
        ok("sentences split for speaking", Voice.parts("Yeah. That one is under Appearance in Settings. Want me to go there? Ok.") == ["Yeah. That one is under Appearance in Settings.", "Want me to go there? Ok."])
        var asked = 0
        ok("bypass needs two yeses", Bypass.approved { _ in asked += 1; return true } && asked == 2)
        asked = 0; ok("first no stops bypass", !Bypass.approved { _ in asked += 1; return false } && asked == 1)
        asked = 0; ok("second no stops bypass", !Bypass.approved { _ in asked += 1; return asked == 1 } && asked == 2)
        ok("typing can't approve bypass", Bypass.warnings().allSatisfy { $0.buttons.count == 2 && $0.buttons.allSatisfy { $0.keyEquivalent != "\r" } && !$0.buttons[1].acceptsFirstResponder })
        let kept = Prefs.shared.bypass; Prefs.shared.bypass = true; let free = Prompt.system; Prefs.shared.bypass = false; let ask = Prompt.system; Prefs.shared.bypass = kept
        ok("bypass changes the rules", free.contains("no question") && !free.contains("Want me to take you there") && ask.contains("Want me to take you there") && ask.contains("Before anything that sends") && !ask.contains("Bypass") && free.contains("Never type passwords"))
        lk.bundle = "com.apple.Terminal"; ok("typing in Terminal asks", Hand.needsOK(.type("ls"), lk) != nil)
        print(bad == 0 ? "all passed" : "\(bad) failed"); exit(bad == 0 ? 0 : 1)
    }
}

/// A pretend room for testing: recordings play as the person, and Peek's own voice leaks back in, late, echoing and a little distorted.
final class Rehearsal {
    private let lock = NSLock(), gain: Float; private var line: [Float], room: [Float], live = true
    private(set) var doneAt = Date()
    var busy: Bool { lock.lock(); defer { lock.unlock() }; return !line.isEmpty }
    init(_ path: String, echo: Float) {
        gain = echo; line = Self.load(path); srand48(4)
        room = (0..<2000).map { i in Float(drand48() - 0.5) * exp(-Float(i) / 380) * (i % 3 == 0 ? 0.35 : 0.1) }; room[0] = 1; room[37] = -0.4; room[210] = 0.3
    }
    static func load(_ p: String) -> [Float] {
        guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: p)), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { return [] }
        let to = AVAudioFormat(standardFormatWithSampleRate: Echo.rate, channels: 1)!
        guard let c = AVAudioConverter(from: f.processingFormat, to: to), let o = Voice.convert(b, c, to) else { return [] }
        let x = Array(UnsafeBufferPointer(start: o.floatChannelData![0], count: Int(o.frameLength)))
        return Array(x[...(x.lastIndex { abs($0) > 0.01 } ?? x.count - 1)])   // end when the words end
    }
    func say(_ p: String) { let x = Self.load(p); lock.lock(); line += x; lock.unlock() }
    func start(_ h: Hearing) {
        Thread.detachNewThread { [self] in
            var t = Speaker.clock; let n = 480
            while live {
                var x = [Float](repeating: 0, count: n)
                lock.lock(); let k = min(n, line.count); for i in 0..<k { x[i] = line[i] }; line.removeFirst(k); if k > 0 { doneAt = Date() }; lock.unlock()
                if gain > 0 {
                    let far = Echo.shared.reference(at: t - 0.035 - Double(room.count) / Echo.rate, count: n + room.count)
                    if far.contains(where: { $0 != 0 }) { for i in 0..<n { var s: Float = 0; for j in 0..<room.count { s += room[j] * far[i + room.count - j] }; x[i] += tanh(s * 0.8) / 0.8 * gain } }
                }
                for i in 0..<n { x[i] += Float(drand48() - 0.5) * 0.002 }
                h.hear(x, at: t); t += Double(n) / Echo.rate; Thread.sleep(forTimeInterval: max(0, t - Speaker.clock))
            }
        }
    }
}
