import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct Run: Equatable { var goal: String, note = "", steps = 0, confirm: String? = nil }

/// One thing Peek can do on screen, as the model writes it: [[do:click 12]].
enum Move: Equatable {
    case click(Int), at(CGPoint), double(Int), open(String), url(String), menu([String]), type(String), key(String), scroll(String), wait

    static func parse(_ s: String) -> Move? {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines), i = s.firstIndex(of: " ") ?? s.endIndex
        let v = s[..<i].lowercased(), r = i < s.endIndex ? String(s[s.index(after: i)...]) : ""
        let t = r.trimmingCharacters(in: .whitespaces)
        switch v {
        case "click":
            if let n = Int(t) { return .click(n) }
            let xy = t.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return xy.count == 2 ? .at(CGPoint(x: xy[0], y: xy[1])) : nil
        case "double": return Int(t).map { .double($0) }
        case "open": return t.isEmpty ? nil : .open(t)
        case "url":
            guard let u = URL(string: t), let k = u.scheme?.lowercased(), ["http", "https", "x-apple.systempreferences"].contains(k) else { return nil }
            return .url(t)
        case "menu": let p = t.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }; return p.count > 1 ? .menu(p) : nil
        case "type": return r.isEmpty ? nil : .type(r)
        case "key": return Hand.combo(t) == nil ? nil : .key(t.lowercased())
        case "scroll": return ["up", "down", "left", "right"].contains(t.lowercased()) ? .scroll(t.lowercased()) : nil
        case "wait": return .wait
        default: return nil
        }
    }
}

struct Control { var el: AXUIElement, role: String, label: String, rect: CGRect }

/// What the model gets to see before each step.
struct Look {
    var app = "", bundle = "", pid: pid_t = 0, window = "", url = "", shot: Shot?, controls: [Control] = [], text = ""

    static func take() async -> Look {
        let front = await MainActor.run { () -> NSRunningApplication? in
            let f = NSWorkspace.shared.frontmostApplication; return f?.processIdentifier == ScreenReader.me ? Activity.shared.front : f
        }
        let l = await Task.detached { () -> Look in
            var l = Look(); guard let front else { return l }
            l.app = front.localizedName ?? ""; l.bundle = front.bundleIdentifier ?? ""; l.pid = front.processIdentifier
            guard !ScreenReader.hiddenApps.contains(l.bundle) else { return l }
            let a = ScreenReader.app(l.pid)
            if let w = AX.el(a, kAXFocusedWindowAttribute) ?? AX.el(a, kAXMainWindowAttribute) { l.window = AX.str(w, kAXTitleAttribute); l.scan(w) }
            return l
        }.value
        var out = l
        guard !ScreenReader.hiddenApps.contains(l.bundle) else { return out }
        let mid = l.controls.first.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) } ?? ScreenReader.windows().first { $0.pid == l.pid }.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) } ?? .zero
        out.shot = await ScreenReader.capture(at: mid, closeup: nil)
        return out
    }
    static let roles: Set<String> = ["AXButton", "AXLink", "AXTextField", "AXTextArea", "AXComboBox", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
                                     "AXMenuItem", "AXRow", "AXSlider", "AXDisclosureTriangle", "AXSwitch", "AXTab", "AXIncrementor"]
    private mutating func scan(_ w: AXUIElement) {
        guard let wr = AX.rect(w) else { return }
        let end = Date().addingTimeInterval(0.8)
        var q = [w], i = 0, seen = Set<String>(), n = 0, lines: [String] = []
        while i < q.count, Date() < end, controls.count < 170 {
            let e = q[i]; i += 1
            let role = AX.str(e, kAXRoleAttribute)
            if role == "AXScrollBar" { continue }
            if role == "AXWebArea", url.isEmpty { url = AX.str(e, "AXURL") }
            let r = AX.rect(e)
            if let r, role != "AXMenu", role != "AXMenuItem", !r.intersects(wr) { continue }
            if let r, Self.roles.contains(role), r.width > 3, r.height > 3 {
                let own = AX.words(e), t = own.isEmpty || role == "AXRow" ? ScreenReader.gather(e) : own
                let label = String(t.replacingOccurrences(of: "\n", with: " ").prefix(70))
                if !label.isEmpty || role.contains("Text"), seen.insert("\(label)\(Int(r.midX)),\(Int(r.midY))").inserted { controls.append(Control(el: e, role: role, label: label, rect: r)) }
                if role == "AXRow" { continue }
            } else if role == "AXStaticText" || role == "AXHeading", n < 2500 {
                let t = AX.words(e).prefix(200); if t.count > 1 { lines.append(String(t)); n += t.count }
            }
            q += AX.kids(e).prefix(150)
        }
        text = lines.joined(separator: "\n")
    }
    var describe: String {
        var l = ["Front app: \(app)", "Window: \(window)"]
        if !url.isEmpty { l.append("Address: \(url)") }
        if let s = shot {
            l.append("Screenshot: \(Int(s.size.width))x\(Int(s.size.height)) pixels"); let k = s.size.width / s.display.width
            l.append("Controls (number, kind, label, centre):")
            for (i, c) in controls.enumerated() { l.append("\(i) \(c.role.dropFirst(2)) \"\(c.label)\" \(Int((c.rect.midX - s.display.minX) * k)),\(Int((c.rect.midY - s.display.minY) * k))") }
        }
        if !text.isEmpty { l.append("Other text:\n\(text)") }
        return l.joined(separator: "\n")
    }
}

/// Clicks and types. Everything it posts is tagged, so your own clicks and keys can be told apart and take over.
enum Hand {
    static let tag: Int64 = 0x5045454B
    static let shells: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty"]
    private static let grave = try! NSRegularExpression(pattern: #"\b(send|post|publish|submit|delete|remove|erase|trash|discard|buy|purchase|pay|order|checkout|check out|subscribe|unsubscribe|confirm|transfer|sign out|log out|uninstall|reset|format|empty|install|agree|accept|allow|authorize|shut down|restart|donate|book now|place|don.t save|overwrite|replace)\b"#, options: .caseInsensitive)
    static func isGrave(_ s: String) -> Bool { s.count < 90 && grave.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    /// A question to put to the person first, or nil if this step is harmless.
    static func needsOK(_ m: Move, _ l: Look) -> String? {
        switch m {
        case .click(let n), .double(let n):
            guard l.controls.indices.contains(n) else { return nil }
            return isGrave(l.controls[n].label) ? "Click \u{201C}\(l.controls[n].label)\u{201D} in \(l.app)?" : nil
        case .at(let p):
            guard let s = l.shot else { return nil }
            let g = s.toScreen(CGRect(origin: p, size: .zero)).origin
            let c = l.controls.filter { $0.rect.contains(g) }.min { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
            return c.map { isGrave($0.label) } == true ? "Click \u{201C}\(c!.label)\u{201D} in \(l.app)?" : nil
        case .menu(let p): return isGrave(p.last!) ? "Choose \u{201C}\(p.last!)\u{201D} in \(l.app)?" : nil
        case .type(let t):
            if shells.contains(l.bundle) { return "Type this in \(l.app)? \(t.prefix(80))" }
            return t.contains(where: \.isNewline) ? returnCheck(l) : nil
        case .key(let k):
            let c = combo(k)!
            if c.code == UInt16(kVK_Return) { return c.flags.isEmpty ? returnCheck(l) : "Press \(k) in \(l.app)?" }
            if c.code == UInt16(kVK_Delete), c.flags.contains(.maskCommand) { return "Delete the selected item in \(l.app)?" }
            if k.hasSuffix("+q"), c.flags.contains(.maskCommand) { return "Quit \(l.app)?" }
            return nil
        case .url(let u): return u.count > 300 ? "Open this long link? \(u.prefix(80))" : nil
        default: return nil
        }
    }
    /// Return is fine in search and address boxes. Anywhere else it can send or confirm something.
    private static func returnCheck(_ l: Look) -> String? {
        if shells.contains(l.bundle) { return "Run this command in \(l.app)?" }
        let a = ScreenReader.app(l.pid)
        if let w = AX.el(a, kAXFocusedWindowAttribute), let b = AX.el(w, kAXDefaultButtonAttribute), isGrave(AX.words(b)) { return "Press \u{201C}\(AX.words(b))\u{201D} in \(l.app)?" }
        guard let f = AX.el(a, kAXFocusedUIElementAttribute), AX.str(f, kAXRoleAttribute).contains("Text") || AX.str(f, kAXRoleAttribute) == "AXComboBox" else { return nil }
        let about = ([kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXDOMIdentifier"].map { AX.str(f, $0) }).joined(separator: " ").lowercased()
        return ["search", "address", "url", "find", "filter", "go to"].contains(where: about.contains) ? nil : "Press Return in \(l.app)? It might send or save."
    }

    struct Combo: Equatable { var code: UInt16, flags: CGEventFlags }
    static func combo(_ s: String) -> Combo? {
        let p = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }; guard let k = p.last else { return nil }
        var f: CGEventFlags = []
        for m in p.dropLast() { switch m { case "cmd", "command": f.insert(.maskCommand); case "shift": f.insert(.maskShift); case "alt", "option": f.insert(.maskAlternate); case "ctrl", "control": f.insert(.maskControl); default: return nil } }
        let named: [String: Int] = ["return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "escape": kVK_Escape, "esc": kVK_Escape, "delete": kVK_Delete, "backspace": kVK_Delete,
                                    "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown, ",": kVK_ANSI_Comma,
                                    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
                                    "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46]
        return named[k].map { Combo(code: UInt16($0), flags: f) }
    }

    private static let source = CGEventSource(stateID: .privateState)
    private static func post(_ e: CGEvent?) { e?.setIntegerValueField(.eventSourceUserData, value: tag); e?.post(tap: .cghidEventTap) }
    private static func nap(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// Where the step lands on screen, for the on-screen cursor.
    static func spot(_ m: Move, _ l: Look) -> CGPoint? {
        switch m {
        case .click(let n), .double(let n): return l.controls.indices.contains(n) ? CGPoint(x: l.controls[n].rect.midX, y: l.controls[n].rect.midY) : nil
        case .at(let p): return l.shot?.toScreen(CGRect(origin: p, size: .zero)).origin
        default: return nil
        }
    }

    /// Does it. Returns what went wrong, or nil.
    static func perform(_ m: Move, _ l: Look) async -> String? {
        switch m {
        case .click(let n):
            guard l.controls.indices.contains(n) else { return "There is no control \(n)." }
            let c = l.controls[n]
            if ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXDisclosureTriangle", "AXSwitch", "AXTab"].contains(c.role) {
                let ok = await Task.detached { () -> Bool in
                    var names: CFArray?; AXUIElementCopyActionNames(c.el, &names)
                    guard (names as? [String])?.contains(kAXPressAction) == true else { return false }
                    let r = AXUIElementPerformAction(c.el, kAXPressAction as CFString)
                    return r == .success || r == .cannotComplete   // an opened menu holds the reply until it closes
                }.value
                if ok { return nil }
            }
            guard let p = spot(m, l) else { return "Couldn't click that." }
            await click(p, 1)
        case .double(let n): guard l.controls.indices.contains(n), let p = spot(m, l) else { return "There is no control \(n)." }; await click(p, 2)
        case .at: guard let p = spot(m, l) else { return "There was no screenshot to click on." }; await click(p, 1)
        case .open(let name):
            let ok = await Task.detached { () -> Bool in
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-a", name]; p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return false }; p.waitUntilExit(); return p.terminationStatus == 0
            }.value
            guard ok else { return "No app called \(name) was found." }
            for _ in 0..<20 { await nap(0.15); if NSWorkspace.shared.frontmostApplication?.processIdentifier != l.pid { break } }
            await nap(0.7)
        case .url(let u): guard let x = URL(string: u), NSWorkspace.shared.open(x) else { return "Couldn't open that address." }; await nap(1.6)
        case .menu(let path): return await Task.detached { menu(path, l.pid) }.value
        case .type(let t):
            if let e = await blocked(l) { return e }
            var rest = Substring(t)
            while !rest.isEmpty {
                let part = rest.prefix(16); rest = rest.dropFirst(16); let u = Array(String(part).utf16)
                for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down); e?.flags = []; e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u); post(e) }
                await nap(0.02)
            }
        case .key(let k):
            if let e = await blocked(l) { return e }
            let c = combo(k)!
            for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: c.code, keyDown: down); e?.flags = c.flags; post(e); await nap(0.03) }
        case .scroll(let d):
            let r = ScreenReader.windows().first { $0.pid == l.pid }?.rect ?? .zero, old = ChatStore.mouse
            CGWarpMouseCursorPosition(CGPoint(x: r.midX, y: r.midY)); await nap(0.05)
            for _ in 0..<6 {
                post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: d == "up" ? 90 : d == "down" ? -90 : 0, wheel2: d == "left" ? 90 : d == "right" ? -90 : 0, wheel3: 0)); await nap(0.02)
            }
            CGWarpMouseCursorPosition(old)
        case .wait: await nap(1.2)
        }
        return nil
    }
    private static func click(_ p: CGPoint, _ n: Int) async {
        let old = ChatStore.mouse
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)); await nap(0.04)
        for i in 1...n { for t in [CGEventType.leftMouseDown, .leftMouseUp] {
            let e = CGEvent(mouseEventSource: source, mouseType: t, mouseCursorPosition: p, mouseButton: .left); e?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); post(e); await nap(0.03)
        } }
        await nap(0.05); CGWarpMouseCursorPosition(old)
    }
    private static func blocked(_ l: Look) async -> String? {
        if IsSecureEventInputEnabled() { return "A password box is active, so typing is off. The person has to do this part." }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != l.pid { return "\(l.app) is no longer in front, so nothing was typed." }
        let f = AX.el(ScreenReader.app(l.pid), kAXFocusedUIElementAttribute)
        return f.map { AX.str($0, kAXSubroleAttribute) == "AXSecureTextField" } == true ? "That's a password box. The person has to fill it in." : nil
    }
    private static func menu(_ path: [String], _ pid: pid_t) -> String? {
        func same(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
        guard var e = AX.el(ScreenReader.app(pid), kAXMenuBarAttribute) else { return "This app has no menu bar." }
        for (i, name) in path.enumerated() {
            var k = AX.kids(e); if k.count == 1, AX.str(k[0], kAXRoleAttribute) == "AXMenu" { k = AX.kids(k[0]) }
            guard let hit = k.first(where: { same(AX.str($0, kAXTitleAttribute)) == same(name) }) else {
                return "No menu item \(name). There are: \(k.map { AX.str($0, kAXTitleAttribute) }.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))"
            }
            e = hit
            if i == path.count - 1 {
                if (AX.get(e, kAXEnabledAttribute) as? Bool) == false { return "\(name) is greyed out right now." }
                let r = AXUIElementPerformAction(e, kAXPressAction as CFString); return r == .success || r == .cannotComplete ? nil : "Couldn't choose \(name)."
            }
        }
        return nil
    }
}

/// Pulls [[go:]], [[do:]] and [[confirm:]] out of an answer.
enum Tags {
    private static let re = try! NSRegularExpression(pattern: #"\s?\[\[(go|do|confirm):(.*?)\]\]"#, options: [.dotMatchesLineSeparators])
    static func split(_ s: String) -> (text: String, go: String?, moves: [Move], bad: [String], confirm: String?) {
        let ns = s as NSString, all = NSRange(location: 0, length: ns.length)
        var go: String?, moves: [Move] = [], bad: [String] = [], ok: String?
        for m in re.matches(in: s, range: all) {
            let v = ns.substring(with: m.range(at: 2))
            switch ns.substring(with: m.range(at: 1)) {
            case "go": go = v.trimmingCharacters(in: .whitespacesAndNewlines)
            case "do": if let x = Move.parse(v) { moves.append(x) } else { bad.append(v) }
            default: ok = v.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (re.stringByReplacingMatches(in: s, range: all, withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines), go, moves, bad, ok)
    }
    static func isYes(_ s: String) -> Bool? {
        let w = s.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted)
        guard w.count < 32 else { return nil }
        if w.range(of: #"^(yes|yeah|yep|yup|sure|ok|okay|go ahead|go for it|do it|please do|yes please|go)\b"#, options: .regularExpression) != nil, !w.contains("but"), !w.contains("don") { return true }
        if w.range(of: #"^(no|nope|nah|not now|don.?t|stop|cancel|never ?mind)\b"#, options: .regularExpression) != nil { return false }
        return nil
    }
}
