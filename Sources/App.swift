import SwiftUI
import AppKit

final class PeekPanel: NSPanel {
    var onEscape: (() -> Void)?
    var working = false   // while Peek uses the screen, keys belong to the app it is using
    override var canBecomeKey: Bool { !working }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    // There is no menu bar for a helper like this, so the editing shortcuts are handled here.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: e) { return true }
        guard e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).subtracting(.shift) == .command else { return false }
        let a: Selector? = switch e.charactersIgnoringModifiers?.lowercased() {
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "x": #selector(NSText.cut(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": Selector((e.modifierFlags.contains(.shift) ? "redo:" : "undo:"))
        default: nil
        }
        return a.map { NSApp.sendAction($0, to: nil, from: self) } ?? false
    }
}

/// Buttons work on the first click even while another app has the keyboard.
final class PanelHost: NSHostingView<PanelView> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }

/// Notices the same modifier key tapped twice quickly with nothing else pressed.
final class DoubleTap {
    var fire: (() -> Void)?, hold: ((Bool) -> Void)?     // hold: true when talking starts, false on release
    private var holdTimer: Timer?, held = false
    private var monitors: [Any] = [], downAt: TimeInterval = 0, lastTap: TimeInterval = 0, key: UInt16 = 0, clean = false
    func start() {
        stop()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.see($0) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] in self?.see($0); return $0 }) { monitors.append(m) }
    }
    func stop() { monitors.forEach(NSEvent.removeMonitor); monitors = [] }
    func see(_ e: NSEvent) {
        guard e.type == .flagsChanged else { if !held { clean = false; lastTap = 0; holdTimer?.invalidate() }; return }
        let want: NSEvent.ModifierFlags, codes: [UInt16]
        switch Prefs.shared.shortcut {
        case .command: want = .command; codes = [54, 55]
        case .control: want = .control; codes = [59, 62]
        case .option: want = .option; codes = [58, 61]
        case .off: return
        }
        let flags = e.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        if flags == want, codes.contains(e.keyCode), !clean {
            if e.keyCode != key { lastTap = 0 }
            key = e.keyCode; downAt = e.timestamp; clean = true
            if lastTap > 0, e.timestamp - lastTap < 0.35 {
                holdTimer?.invalidate()
                holdTimer = Timer.scheduledTimer(withTimeInterval: 0.33, repeats: false) { [weak self] _ in guard let self, clean else { return }; held = true; hold?(true) }
            }
        } else if flags.isEmpty, clean, e.keyCode == key {
            clean = false; holdTimer?.invalidate()
            if held { held = false; lastTap = 0; hold?(false); return }
            guard e.timestamp - downAt < 0.28 else { lastTap = 0; return }
            if e.timestamp - lastTap < 0.4 { lastTap = 0; fire?() } else { lastTap = e.timestamp }
        } else if !held { clean = false; lastTap = 0; holdTimer?.invalidate() }   // both ⌘ keys together, or another modifier
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = ChatStore.shared, overlay = Overlay(), tap = DoubleTap()
    var item: NSStatusItem!, panel: PeekPanel!, main: NSWindow?
    var picking = false, pullTimer: Timer?, mouse: [Any] = [], hitBusy = false, grow = false, trustTimer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        if offerMove() { return }
        Theme.registerFonts()
        Activity.shared.start()
        // A full menu bar hides new icons, so the first launch asks for a spot near the clock. Later moves (⌘-drag) are kept.
        let spot = "NSStatusItem Preferred Position \(Brand.id)"
        if UserDefaults.standard.object(forKey: spot) == nil { UserDefaults.standard.set(230.0, forKey: spot) }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = Brand.id
        let r = ImageRenderer(content: PeekMark(size: 17).foregroundStyle(.black)); r.scale = 3
        let img = r.nsImage ?? NSImage(); img.size = NSSize(width: 17, height: 17); img.isTemplate = true
        item.button?.image = img; item.button?.toolTip = "\(Brand.name): click, or drag onto anything"
        item.button?.target = self; item.button?.action = #selector(pressed)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        makePanel(); makeMenus()
        store.onPointers = { [weak self] in self?.overlay.point($0) }
        store.onSetup = { [weak self] in self?.showSetup() }
        store.onRun = { [weak self] in self?.running($0) }
        store.onStep = { [weak self] p in await self?.showStep(p) }
        overlay.onPick = { [weak self] in self?.choose($0) }
        tap.fire = { [weak self] in self?.toggle() }
        tap.hold = { [weak self] down in
            guard let self else { return }
            if down { if !panel.isVisible { open(near: nil, target: nil) }; Voice.shared.start(hold: true) } else { Voice.shared.finish() }
        }
        tap.start()
        if !Access.trusted() {   // key monitoring only starts working once allowed
            trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
                if Access.trusted() { t.invalidate(); self?.tap.start() }
            }
        }
        if let q = ProcessInfo.processInfo.environment["PEEK_DEMO"] { return demo(q) }
        let ev = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = ev?.eventID == AEEventID(kAEOpenApplication) && ev?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        let ready = Access.trusted() && CGPreflightScreenCaptureAccess()
        if !atLogin || !ready { Page.shared.setup = !ready || !Prefs.shared.welcomed; showWindow() }
    }
    /// Permissions stick to a copy in Applications. One opened from the disk image or Downloads loses them.
    private func offerMove() -> Bool {
        let here = Bundle.main.bundleURL, there = URL(fileURLWithPath: "/Applications/\(here.lastPathComponent)")
        guard ["/Volumes/", "/AppTranslocation/", "/Downloads/", "/Desktop/"].contains(where: here.path.contains) else { return false }
        NSApp.activate()
        let a = NSAlert(); a.messageText = "Move \(Brand.name) to Applications?"; a.informativeText = "It needs to be there for its permissions to stick."
        a.addButton(withTitle: "Move and open"); a.addButton(withTitle: "Not now")
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        let fm = FileManager.default
        do {
            let new = there.deletingLastPathComponent().appendingPathComponent(".\(here.lastPathComponent).new"); try? fm.removeItem(at: new)
            try fm.copyItem(at: here, to: new)
            if fm.fileExists(atPath: there.path) { _ = try fm.replaceItemAt(there, withItemAt: new) } else { try fm.moveItem(at: new, to: there) }
        } catch { let e = NSAlert(); e.messageText = "Couldn't move it"; e.informativeText = "Drag \(Brand.name) to Applications in Finder, then open it from there."; e.runModal(); return false }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 0.7; /usr/bin/xattr -dr com.apple.quarantine \"$0\"; /usr/bin/open \"$0\"", there.path]   // still marked "downloaded", macOS would run it from a hidden temporary folder
        try? p.run(); NSApp.terminate(nil); return true
    }
    /// Testing: waits for the shortcut or a pull to open the panel, asks `q`, and logs what happened.
    private func demo(_ q: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let b = self.item.button!.window!.frame, top = NSScreen.screens[0].frame.maxY
            print("ITEM \(Int(b.midX)) \(Int(top - b.midY))"); fflush(stdout)
        }
        var at = NSPoint.zero, asked = false, done = false, was = "", ran = "", shown = false
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if store.draft != was { was = store.draft; print("DRAFT \(was)"); fflush(stdout) }
            if panel.isVisible, panel.frame.origin != at { at = panel.frame.origin; print("AT \(Int(at.x)) \(Int(NSScreen.screens[0].frame.maxY - panel.frame.maxY)) voice=\(Voice.shared.state)"); fflush(stdout) }
            if panel.isVisible != shown { shown = panel.isVisible; print(shown ? "SHOWN key=\(panel.isKeyWindow)" : "HIDDEN"); fflush(stdout) }
            if panel.isVisible, !asked {
                asked = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                    print("OPEN key=\(self.panel.isKeyWindow) frame=\(self.panel.frame) candidates=\(self.overlay.model.candidates.map { "\($0.label) \($0.rect.integral)" }) target=\(self.store.target.map { "\($0.label) \($0.rect.integral) \($0.text.prefix(80))" } ?? "none") app=\(self.store.snap.app)"); fflush(stdout)
                    if !q.isEmpty { self.store.draft = q; self.store.send() }
                }
            }
            if let r = store.run, "\(r)" != ran { ran = "\(r)"; print("RUN \(r.steps) \(r.note) confirm=\(r.confirm ?? "-") front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "") panel=\(panel.frame.origin) key=\(panel.isKeyWindow)"); fflush(stdout) }
            if ProcessInfo.processInfo.environment["PEEK_YES"] != nil {   // testing: say yes to the offer, no to anything serious
                if let o = store.offered { print("OFFER \(o.text) | \(o.offer!)"); fflush(stdout); store.accept(o); return }
                if store.run?.confirm != nil { store.answerConfirm(false) }
                if store.run != nil { return }
            }
            if asked, !done, !store.working, let m = store.chat.messages.last, m.role == .assistant { print("ANSWER [\(m.note)] \(m.text)"); fflush(stdout); done = true
                Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { _ in self.close(); print("CLOSED"); fflush(stdout) } }
        }
    }
    func applicationWillTerminate(_ n: Notification) { store.saved(); store.claude.stop(); store.openai.stop() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return false }

    // MARK: panel
    private func makePanel() {
        panel = PeekPanel(contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 104), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true; panel.isMovableByWindowBackground = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1); panel.hidesOnDeactivate = false; panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if picking { stopPicking() } else if Voice.shared.on { Voice.shared.stop() } else if store.working { store.cancel() } else { close() }
        }
        render()
    }
    private var actions: PanelActions {
        PanelActions(close: { [weak self] in self?.close() }, pick: { [weak self] in self.map { $0.picking ? $0.stopPicking() : $0.startPicking() } },
                             window: { [weak self] in self?.close(); self?.showWindow() }, show: { [weak self] in self?.overlay.point($0) },
                             resized: { [weak self] in self?.resize($0) }, typed: { [weak self] in self?.typed() })
    }
    private func render() {
        let v = PanelView(s: store, act: actions, picking: picking)
        if let h = panel.contentView as? PanelHost { h.rootView = v }
        else { let h = PanelHost(rootView: v); h.sizingOptions = []; panel.contentView = h }
    }
    private func resize(_ h: CGFloat) {
        guard h > 20, abs(panel.frame.height - h) > 0.5 else { return }
        var f = panel.frame
        let vis = (panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        f.origin.y = grow ? f.minY : f.maxY - h
        f.size.height = h
        if f.minY < vis.minY + 6 { f.origin.y = vis.minY + 6 }
        if f.maxY > vis.maxY - 2 { f.origin.y = vis.maxY - 2 - h }
        panel.setFrame(f, display: true); panel.invalidateShadow()
    }
    func toggle() { panel.isVisible ? close() : open(near: nil, target: nil) }

    /// `near` is a Cocoa point the panel should hang from. Without one it sits by what you're likely asking about.
    func open(near: NSPoint?, target: Target?) {
        let front = Activity.shared.front, m = NSEvent.mouseLocation
        store.snap = ScreenReader.name(of: front)   // a slow app can take a second to describe itself, so the panel doesn't wait for it
        store.target = target; store.useScreen = true
        if store.chat.messages.isEmpty == false, Date().timeIntervalSince(store.chat.updated) > 900, !store.working { store.chat = Chat() }
        let screen = NSScreen.screens.first { $0.frame.contains(near ?? m) } ?? NSScreen.main!
        let v = screen.visibleFrame, size = panel.frame.size
        var o: NSPoint
        if let near { o = NSPoint(x: near.x - size.width / 2, y: near.y - size.height + 4) }
        else { o = NSPoint(x: m.x - size.width / 2, y: m.y - size.height - 22) }
        grow = o.y < v.minY + v.height * 0.3
        o.x = min(max(o.x, v.minX + 10), v.maxX - size.width - 10); o.y = min(max(o.y, v.minY + 10), v.maxY - size.height - 6)
        panel.setFrameOrigin(o); panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil); panel.invalidateShadow()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.09; panel.animator().alphaValue = 1 }
        store.focusTick += 1
        overlay.model.pointers = []
        if let target { overlay.show(); overlay.model.picked = target }
        let hint = target == nil && Prefs.shared.suggest && Prefs.shared.seeScreen
        look(front) { [weak self] in if hint, let self, panel.isVisible { suggest() } }
        watchMouse()
        DispatchQueue.main.async { self.store.warm(); Usage.shared.soon(20); if Prefs.shared.talks, Prefs.shared.speak { Speaker.shared.warm() } }   // the voice takes seconds to load, so start now if you usually talk
    }
    /// Fill in the window title and selection without holding anything up.
    private func look(_ front: NSRunningApplication?, then: @escaping () -> Void = {}) {
        DispatchQueue.global(qos: .userInteractive).async {
            let s = ScreenReader.snapshot(front)
            DispatchQueue.main.async { if self.store.snap.pid == s.pid { self.store.snap = s }; then() }
        }
    }
    func close() {
        if store.run != nil { store.cancel() }
        stopPicking(); unwatch(); overlay.clear()
        if Voice.shared.on { Voice.shared.stop() }
        panel.orderOut(nil); store.useScreen = false; store.target = nil; store.rest()
    }
    private func typed() {   // once you're typing, the outlines have done their job
        if !store.draft.isEmpty, !overlay.model.candidates.isEmpty, !picking { overlay.model.candidates = []; overlay.model.hover = nil; overlay.catching(false); overlay.hideIfEmpty() }
    }

    // MARK: working on screen
    private var takeover: Any?
    private func running(_ on: Bool) {
        if let t = takeover { NSEvent.removeMonitor(t); takeover = nil }
        if on {
            if main?.isVisible == true { main?.orderOut(nil); NSApp.setActivationPolicy(.accessory) }
            stopPicking(); unwatch(); overlay.clear()
            if NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == ScreenReader.me { Activity.shared.front?.activate() }
            store.useScreen = true; store.target = nil
            // Out of the way, top right, and never holding the keyboard.
            let v = (panel.isVisible ? panel.screen : nil)?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            panel.orderOut(nil); panel.working = true; grow = false
            panel.setFrameTopLeftPoint(NSPoint(x: v.maxX - panel.frame.width - 14, y: v.maxY - 10)); panel.alphaValue = 1; panel.orderFrontRegardless()
            takeover = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
                guard e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Hand.tag else { return }
                self?.store.cancel()   // you clicked or typed, so it's yours again
            }
        } else {
            panel.working = false; panel.ignoresMouseEvents = false; overlay.model.cursor = nil; overlay.hideIfEmpty(); watchMouse()
        }
    }
    /// Slide Peek's cursor to where the next click goes, so you can see it coming.
    @MainActor private func showStep(_ p: CGPoint?) async {
        guard let p else { return }
        overlay.show()
        if overlay.model.cursor == nil { overlay.model.cursor = ChatStore.mouse; try? await Task.sleep(for: .seconds(0.05)) }
        overlay.model.cursor = p; panel.ignoresMouseEvents = true
        try? await Task.sleep(for: .seconds(0.26)); overlay.model.pressing = true
        Task { try? await Task.sleep(for: .seconds(0.3)); overlay.model.pressing = false; panel.ignoresMouseEvents = false }
    }

    // MARK: suggestions and picking
    private func suggest() {
        let s = store.snap, at = ChatStore.mouse
        guard s.pid != 0, !ScreenReader.hiddenApps.contains(s.bundle) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var c: [Target] = []
            if let r = s.selectionRect { c.append(Target(rect: r, label: "Selection", text: s.selection, app: s.app, kind: .selection)) }
            if let t = ScreenReader.target(at: at), t.kind != .window { c.append(t) }
            for t in ScreenReader.readWindow(s.pid, budget: 0.3).pieces where c.count < 4 {
                if !c.contains(where: { let x = $0.rect.intersection(t.rect); return !x.isNull && x.width * x.height > 0.5 * min($0.rect.width * $0.rect.height, t.rect.width * t.rect.height) }) {
                    var t = t; t.app = s.app; c.append(t)
                }
            }
            DispatchQueue.main.async {
                guard self.panel.isVisible, self.store.draft.isEmpty, self.store.target == nil, !self.store.working, !c.isEmpty else { return }
                self.overlay.show(); self.overlay.model.candidates = c
            }
        }
    }
    func startPicking() { picking = true; overlay.model.candidates = []; overlay.model.pointers = []; overlay.show(); overlay.catching(true); NSCursor.crosshair.push(); render() }
    func stopPicking() { guard picking else { return }; picking = false; NSCursor.pop(); overlay.model.hover = nil; overlay.catching(false); overlay.hideIfEmpty(); render() }
    private func choose(_ t: Target) {
        store.target = t; store.useScreen = true
        stopPicking(); overlay.model.candidates = []; overlay.model.hover = nil; overlay.catching(false); overlay.show(); overlay.model.picked = t
        panel.makeKeyAndOrderFront(nil); store.focusTick += 1
    }
    private func watchMouse() {
        unwatch()
        let f: (NSEvent) -> Void = { [weak self] e in self?.mouseEvent(e) }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .scrollWheel]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: f) { mouse.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { f($0); return $0 }) { mouse.append(m) }
    }
    private func unwatch() { mouse.forEach(NSEvent.removeMonitor); mouse = [] }
    private func mouseEvent(_ e: NSEvent) {
        let overPanel = panel.frame.contains(NSEvent.mouseLocation), p = ChatStore.mouse
        if e.type != .mouseMoved {
            // The page moved or you clicked elsewhere, so old outlines no longer line up.
            if !overPanel, !picking, overlay.model.hover == nil { overlay.clear() }
            return
        }
        if picking { overlay.catching(!overPanel); overPanel ? (overlay.model.hover = nil) : hit(p); return }
        if store.target == nil, !overlay.model.candidates.isEmpty {
            let h = overPanel ? nil : overlay.model.candidates.filter { $0.rect.contains(p) }.min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
            if overlay.model.hover != h { overlay.model.hover = h }
            overlay.catching(h != nil)
        }
    }
    private func hit(_ p: CGPoint) {
        guard !hitBusy else { return }
        hitBusy = true
        DispatchQueue.global(qos: .userInteractive).async {
            let t = ScreenReader.target(at: p)
            DispatchQueue.main.async { self.hitBusy = false; if self.picking || self.overlay.model.pull != nil { self.overlay.model.hover = t } }
        }
    }

    // MARK: menu bar icon: click, right-click, or pull it down onto something
    @objc private func pressed() {
        if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true { return menu() }
        let start = NSEvent.mouseLocation, b = item.button!.window!.frame, home = NSPoint(x: b.midX, y: b.minY)
        var pulling = false
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        pullTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 90, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            let now = NSEvent.mouseLocation
            if NSEvent.pressedMouseButtons & 1 == 0 {
                t.invalidate()
                if !pulling { panel.isVisible ? close() : open(near: home, target: nil); return }
                let picked = overlay.model.hover
                overlay.model.pull = nil; overlay.model.hover = nil
                now.y > home.y ? overlay.clear() : open(near: NSPoint(x: now.x, y: now.y - 6), target: picked)
                return
            }
            if !pulling, hypot(now.x - start.x, now.y - start.y) > 7 {
                pulling = true; if panel.isVisible { close() }; overlay.show()
            }
            if pulling {
                overlay.model.pull = (CGPoint(x: home.x, y: top - home.y), CGPoint(x: now.x, y: top - now.y))
                hit(CGPoint(x: now.x, y: top - now.y))
            }
        }
        RunLoop.main.add(t, forMode: .common); pullTimer = t
    }
    private func menu() {
        let m = NSMenu()
        func add(_ t: String, _ s: Selector) { m.addItem(withTitle: t, action: s, keyEquivalent: "").target = self }
        add("New chat", #selector(menuNew)); add("Open \(Brand.name)", #selector(showWindow)); add("Settings…", #selector(showSettings)); m.addItem(.separator())
        m.addItem(withTitle: "Quit \(Brand.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = m; item.button?.performClick(nil); item.menu = nil
    }
    @objc private func menuNew() { store.newChat(); let b = item.button!.window!.frame; if !panel.isVisible { open(near: NSPoint(x: b.midX, y: b.minY), target: nil) } }
    @objc func showSettings() { Page.shared.setup = false; Page.shared.settings = true; showWindow() }
    @objc func updates() { NSWorkspace.shared.open(URL(string: "https://github.com/sammystech/Peek/releases/latest")!) }
    @objc func showSetup() { Page.shared.setup = true; showWindow() }

    // MARK: the app window
    @objc func showWindow() {
        if panel.isVisible { close() }
        if main == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "\(Brand.name)"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden; w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainView(s: store, act: actions)); w.contentMinSize = NSSize(width: 760, height: 500)
            w.center(); w.setFrameAutosaveName("PeekMain"); w.delegate = self; main = w
        }
        store.useScreen = false; store.snap = ScreenReader.name(of: Activity.shared.front); look(Activity.shared.front)
        NSApp.setActivationPolicy(.regular); NSApp.activate(); main?.makeKeyAndOrderFront(nil)
        store.warm(); Usage.shared.soon(5); store.focusTick += 1
    }
    func windowWillClose(_ n: Notification) {   // back to living in the menu bar only
        if Voice.shared.on { Voice.shared.stop() }
        store.rest(); NSApp.setActivationPolicy(.accessory)
        DispatchQueue.main.async { self.main?.contentView = nil; self.main = nil }   // a hidden window would keep redrawing
    }
    @objc private func newInWindow() { Page.shared.settings = false; Page.shared.setup = false; store.newChat() }
    private func makeMenus() {
        let bar = NSMenu()
        func menu(_ t: String, _ items: [(String, Selector?, String)]) {
            let m = NSMenu(title: t)
            for (n, a, k) in items { if n.isEmpty { m.addItem(.separator()) } else { m.addItem(withTitle: n, action: a, keyEquivalent: k) } }
            let i = NSMenuItem(); i.submenu = m; bar.addItem(i)
        }
        menu("\(Brand.name)", [("Settings…", #selector(showSettings), ","), ("Set Up…", #selector(showSetup), ""), ("Check for Updates…", #selector(updates), ""), ("", nil, ""), ("Hide \(Brand.name)", #selector(NSApplication.hide(_:)), "h"), ("Quit \(Brand.name)", #selector(NSApplication.terminate(_:)), "q")])
        menu("File", [("New Chat", #selector(newInWindow), "n"), ("Close Window", #selector(NSWindow.performClose(_:)), "w")])
        menu("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("", nil, ""), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        menu("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), ("Zoom", #selector(NSWindow.performZoom(_:)), "")])
        NSApp.mainMenu = bar
    }
}

@main
enum Main {
    static func main() {
        let a = CommandLine.arguments
        if a.count > 1, Tools.run(a) { return }
        let app = NSApplication.shared, d = AppDelegate()
        app.delegate = d; app.setActivationPolicy(.accessory); app.run()
    }
}
