import SwiftUI
import AppKit

/// `--bench`: how long the things you wait for take. Shows no windows, asks no AI and saves nothing.
enum Bench {
    static func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
    static func report(_ n: String, _ ms: [Double], cpu: Double? = nil) {
        let s = ms.sorted(); print(n.padding(toLength: 34, withPad: " ", startingAt: 0), String(format: "median %6.1f ms   worst %6.1f ms", s[s.count / 2], s.last!), cpu.map { String(format: "  cpu %5.1f ms each", $0 * 1000 / Double(ms.count)) } ?? ""); fflush(stdout)
    }
    static func time(_ n: String, _ count: Int, _ f: () -> Void) {
        var t: [Double] = []; let c = cpu()
        for _ in 0..<count { let a = Date(); f(); t.append(Date().timeIntervalSince(a) * 1000) }
        report(n, t, cpu: cpu() - c)
    }
    static func wait(_ f: @escaping () async -> Void) {
        var done = false; Task { @MainActor in await f(); done = true }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    }
    @MainActor static func run() {
        _ = NSApplication.shared; Theme.registerFonts(); Activity.shared.start()
        let front = Activity.shared.front; print("front app:", front?.localizedName ?? "none")
        time("read front app", 8) { _ = ScreenReader.snapshot(front) }
        if let p = front?.processIdentifier { time("read window text", 5) { _ = ScreenReader.readWindow(p, budget: 0.35) } }
        let at = ChatStore.mouse
        time("screenshot", 6) { wait { _ = await ScreenReader.capture(at: at, closeup: nil) } }
        time("screenshot with close-up", 6) { wait { _ = await ScreenReader.capture(at: at, closeup: CGRect(x: 200, y: 200, width: 500, height: 300)) } }
        if let s = { () -> Shot? in var s: Shot?; wait { s = await ScreenReader.capture(at: at, closeup: nil) }; return s }() { print("screenshot size", s.full.count / 1024, "KB", s.size) }

        let old = ChatStore(); old.recent = []
        let long = (0..<12).map { "Paragraph \($0) with **bold** words, `code`, and plain text that explains a thing in a sentence or two.\n\n- one item\n- another item" }.joined(separator: "\n\n")
        for i in 0..<3 { old.chat.messages += [Message(role: .user, text: "Question \(i)"), Message(role: .assistant, text: long, note: "Sonnet")] }
        let h = NSHostingView(rootView: PanelView(s: old, act: PanelActions())); h.frame = NSRect(x: 0, y: 0, width: 440, height: 560)
        let w = NSWindow(contentRect: h.frame, styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = h
        h.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        old.working = true; var raw = ""; let bits = long.split(separator: " ", omittingEmptySubsequences: false).map { $0 + " " }
        time("each word of an answer", bits.count) { raw += bits[raw.split(separator: " ", omittingEmptySubsequences: false).count % bits.count]; old.liveText = ChatStore.parse(raw, nil).0; RunLoop.main.run(until: Date()); h.layoutSubtreeIfNeeded() }
        old.working = false; old.liveText = ""; RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        time("each key you type", 60) { old.draft += "a"; RunLoop.main.run(until: Date()); h.layoutSubtreeIfNeeded() }
        old.recent = (0..<300).map { _ in var c = Chat(); c.title = "A chat"; c.messages = old.chat.messages; return c }
        time("packing 300 saved chats", 5) { _ = try? JSONEncoder().encode(old.recent) }
        time("starting page", 1) { let m = NSHostingView(rootView: MainView(s: old, act: PanelActions())); m.frame = NSRect(x: 0, y: 0, width: 980, height: 680); m.layoutSubtreeIfNeeded() }
    }
}
