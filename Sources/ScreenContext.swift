import AppKit
import ScreenCaptureKit
import ApplicationServices

/// All rects here are in global display points with a top-left origin, as Accessibility and CoreGraphics use.
struct Target: Equatable {
    enum Kind { case window, element, selection }
    var rect: CGRect
    var label: String
    var text: String = ""
    var app: String = ""
    var kind: Kind = .element
}

struct ScreenSnapshot {
    var app = "", bundle = "", window = "", url = "", selection = "", text = ""
    var pid: pid_t = 0
    var windowRect: CGRect?
    var selectionRect: CGRect?
}

struct Shot {
    var full: Data, size: CGSize, display: CGRect
    var closeup: Data?
    /// Screenshot pixels to global points.
    func toScreen(_ r: CGRect) -> CGRect {
        let k = display.width / size.width
        return CGRect(x: display.minX + r.minX * k, y: display.minY + r.minY * k, width: r.width * k, height: r.height * k)
    }
}

enum AX {
    static func get(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    static func str(_ e: AXUIElement, _ k: String) -> String {
        let v = get(e, k)
        if let s = v as? String { return s }
        if let u = v as? URL { return u.absoluteString }
        return ""
    }
    static func el(_ e: AXUIElement, _ k: String) -> AXUIElement? {
        guard let v = get(e, k), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func kids(_ e: AXUIElement) -> [AXUIElement] { get(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    static func rect(_ e: AXUIElement) -> CGRect? {
        guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var o = CGPoint.zero, z = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &o); AXValueGetValue(s as! AXValue, .cgSize, &z)
        return z.width > 0 && z.height > 0 ? CGRect(origin: o, size: z) : nil
    }
    static func words(_ e: AXUIElement) -> String {
        if str(e, kAXSubroleAttribute) == "AXSecureTextField" { return "" }
        for k in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            let s = str(e, k).trimmingCharacters(in: .whitespacesAndNewlines); if !s.isEmpty { return s }
        }
        return ""
    }
}

enum ScreenReader {
    static let me = ProcessInfo.processInfo.processIdentifier
    static let hiddenApps: Set<String> = ["com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
                                          "com.bitwarden.desktop", "com.apple.keychainaccess", "com.lastpass.LastPass",
                                          "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc"]
    static let codeApps: Set<String> = ["com.apple.dt.Xcode", "com.apple.Terminal", "com.microsoft.VSCode",
                                        "com.todesktop.230313mzl4w4u92", "com.googlecode.iterm2"]

    static func app(_ pid: pid_t) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(a, 0.3)
        // Electron apps only describe their contents once something asks for it.
        lock.lock(); let new = woken.insert(pid).inserted; lock.unlock()
        if new { AXUIElementSetAttributeValue(a, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        return a
    }
    private static var woken = Set<pid_t>()
    private static let lock = NSLock()

    /// Web pages often cover everything with an invisible layer, so look under it: the smallest real thing at the point.
    private static func under(_ p: CGPoint, pid: pid_t, window: CGRect) -> (AXUIElement, String, CGRect)? {
        let end = Date().addingTimeInterval(0.15), area = window.width * window.height
        var stack = [AXUIElement](), best: (AXUIElement, String, CGRect)?
        let a = app(pid)
        for w in AX.get(a, kAXWindowsAttribute) as? [AXUIElement] ?? [] where AX.rect(w)?.contains(p) == true { stack.append(w); break }
        while let e = stack.popLast(), Date() < end {
            for k in AX.kids(e) {
                let r = AX.rect(k)
                if let r, !r.contains(p) { continue }
                stack.append(k)
                guard let r, r.width >= 24, r.height >= 14, r.width * r.height < area * 0.7 else { continue }
                if best == nil || r.width * r.height <= best!.2.width * best!.2.height { best = (k, AX.str(k, kAXRoleAttribute), r) }
            }
        }
        return best
    }

    /// What's known about an app without asking it anything.
    static func name(of front: NSRunningApplication?) -> ScreenSnapshot {
        var s = ScreenSnapshot(); guard let front else { return s }
        s.app = front.localizedName ?? ""; s.bundle = front.bundleIdentifier ?? ""; s.pid = front.processIdentifier; return s
    }
    /// Fast facts about the front app. Under ~100 ms in most apps.
    static func snapshot(_ front: NSRunningApplication?) -> ScreenSnapshot {
        var s = name(of: front); guard s.pid != 0 else { return s }
        if hiddenApps.contains(s.bundle) { s.window = "(private app, not read)"; return s }
        let a = app(s.pid)
        if let w = AX.el(a, kAXFocusedWindowAttribute) ?? AX.el(a, kAXMainWindowAttribute) {
            s.window = AX.str(w, kAXTitleAttribute); s.windowRect = AX.rect(w); s.url = AX.str(w, kAXDocumentAttribute)
        }
        if s.windowRect == nil { s.windowRect = windows().first { $0.pid == s.pid }?.rect }
        if let f = AX.el(a, kAXFocusedUIElementAttribute), AX.str(f, kAXSubroleAttribute) != "AXSecureTextField" {
            s.selection = AX.str(f, kAXSelectedTextAttribute)
            if !s.selection.isEmpty, let r = AX.get(f, kAXSelectedTextRangeAttribute) {
                var v: CFTypeRef?
                AXUIElementCopyParameterizedAttributeValue(f, kAXBoundsForRangeParameterizedAttribute as CFString, r, &v)
                if let v, CFGetTypeID(v) == AXValueGetTypeID() {
                    var b = CGRect.zero; AXValueGetValue(v as! AXValue, .cgRect, &b)
                    if b.width > 2, b.height > 2 { s.selectionRect = b }
                }
            }
        }
        return s
    }

    /// Readable text and stand-out pieces of the front window, bounded in time so it never stalls an answer.
    static func readWindow(_ pid: pid_t, budget: TimeInterval) -> (text: String, url: String, pieces: [Target]) {
        let a = app(pid), end = Date().addingTimeInterval(budget)
        guard let w = AX.el(a, kAXFocusedWindowAttribute) ?? AX.el(a, kAXMainWindowAttribute), let wr = AX.rect(w) else { return ("", "", []) }
        var out: [String] = [], n = 0, url = "", pieces: [Target] = [], queue = [w], i = 0, seen = Set<String>()
        while i < queue.count, Date() < end, n < 7000 {
            let e = queue[i]; i += 1
            let role = AX.str(e, kAXRoleAttribute)
            if ["AXMenuBar", "AXScrollBar", "AXMenu"].contains(role) { continue }
            if role == "AXWebArea", url.isEmpty { url = AX.str(e, "AXURL") }
            let r = AX.rect(e)
            if let r, !r.intersects(wr) { continue }
            if ["AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXLink", "AXButton", "AXImage", "AXCell"].contains(role) {
                let t = String(AX.words(e).prefix(1500))
                if t.count > 1, seen.insert(t).inserted { out.append(role == "AXButton" ? "[button] \(t)" : t); n += t.count }
            }
            if let r, ["AXImage", "AXSheet", "AXDialog", "AXTextArea", "AXTable", "AXVideo"].contains(role),
               r.width > 90, r.height > 50, r.width * r.height < wr.width * wr.height * 0.6 {
                pieces.append(Target(rect: r.intersection(wr), label: name(role), text: String(AX.words(e).prefix(300))))
            }
            queue += AX.kids(e).prefix(200)
        }
        return (out.joined(separator: "\n"), url, pieces.sorted { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height })
    }

    static func name(_ role: String) -> String {
        ["AXImage": "Image", "AXButton": "Button", "AXTextArea": "Text", "AXTextField": "Field", "AXStaticText": "Text",
         "AXLink": "Link", "AXCell": "Cell", "AXRow": "Row", "AXTable": "Table", "AXSheet": "Dialog", "AXDialog": "Dialog",
         "AXVideo": "Video", "AXHeading": "Heading", "AXWebArea": "Page", "AXToolbar": "Toolbar", "AXPopUpButton": "Menu",
         "AXCheckBox": "Checkbox", "AXMenuItem": "Menu item", "AXSlider": "Slider"][role] ?? "Area"
    }

    struct Win { var pid: pid_t; var rect: CGRect; var app: String; var title: String }
    private static let testApp = ProcessInfo.processInfo.environment["PEEK_APP"]
    static func windows() -> [Win] {
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return l.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me, testApp == nil || w[kCGWindowOwnerName as String] as? String == testApp, w[kCGWindowLayer as String] as? Int == 0,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 60, r.height > 40 else { return nil }
            return Win(pid: pid, rect: r, app: w[kCGWindowOwnerName as String] as? String ?? "", title: w[kCGWindowName as String] as? String ?? "")
        }
    }

    /// The most sensible thing under a point: an element if there is a clear one, else the window.
    static func target(at p: CGPoint) -> Target? {
        guard let w = windows().first(where: { $0.rect.contains(p) }) else { return nil }
        let whole = Target(rect: w.rect, label: w.app, text: w.title, app: w.app, kind: .window)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app(w.pid), Float(p.x), Float(p.y), &hit) == .success, var e = hit else { return whole }
        let area = w.rect.width * w.rect.height
        for _ in 0..<8 {
            guard let r = AX.rect(e) else { break }
            let role = AX.str(e, kAXRoleAttribute), big = r.width * r.height
            if big > area * 0.7 || role == "AXWindow" {
                guard let (x, xr, xb) = under(p, pid: w.pid, window: w.rect) else { return whole }
                return Target(rect: xb.intersection(w.rect), label: name(xr), text: gather(x), app: w.app)
            }
            let up = AX.el(e, kAXParentAttribute)
            if r.width >= 24, r.height >= 14 {
                // A line of text usually belongs to a paragraph or card, so prefer that when it stays small.
                if role == "AXStaticText" || role == "AXLink", let up, let ur = AX.rect(up), ur.width * ur.height < area * 0.12,
                   ur.contains(p), AX.str(up, kAXRoleAttribute) != "AXWindow" {
                    return Target(rect: ur, label: "Text", text: gather(up), app: w.app)
                }
                return Target(rect: r.intersection(w.rect), label: name(role), text: gather(e), app: w.app)
            }
            guard let up else { break }
            e = up
        }
        return whole
    }
    static func gather(_ e: AXUIElement) -> String {
        var out: [String] = [], q = [e], i = 0
        while i < q.count, i < 60 { let x = q[i]; i += 1; let t = AX.words(x); if !t.isEmpty, !out.contains(t) { out.append(t) }; q += AX.kids(x).prefix(30) }
        return String(out.joined(separator: " ").prefix(1200))
    }

    static func capture(at p: CGPoint, closeup: CGRect?) async -> Shot? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let d = content.displays.first(where: { $0.frame.contains(p) }) ?? content.displays.first else { return nil }
        let hide = content.applications.filter { $0.processID == me || hiddenApps.contains($0.bundleIdentifier) }
        let filter = SCContentFilter(display: d, excludingApplications: hide, exceptingWindows: [])
        let native = CGFloat(filter.pointPixelScale), k = min(1568 / max(d.frame.width, d.frame.height), native)
        let size = CGSize(width: (d.frame.width * k).rounded(), height: (d.frame.height * k).rounded())
        // The system scales the picture as it takes it, which is far less work than taking a huge one and shrinking it.
        func shoot(_ out: CGSize, _ part: CGRect? = nil) async -> Data? {
            let c = SCStreamConfiguration(); c.width = Int(out.width); c.height = Int(out.height); c.showsCursor = false; c.captureResolution = .best
            if let part { c.sourceRect = part }
            return (try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c)).flatMap(jpeg)
        }
        var near: (CGRect, CGSize)?
        if let r = closeup?.insetBy(dx: -12, dy: -12).intersection(d.frame), r.width > 8, r.height > 8 {
            let f = min(native, 1568 / max(r.width, r.height)); near = (r.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY), CGSize(width: (r.width * f).rounded(), height: (r.height * f).rounded()))
        }
        async let whole = shoot(size)
        let close = near == nil ? nil : await shoot(near!.1, near!.0)
        guard let full = await whole else { return nil }
        return Shot(full: full, size: size, display: d.frame, closeup: close)
    }
    static func jpeg(_ img: CGImage) -> Data? {
        let d = NSMutableData()
        guard let o = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(o, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(o) ? d as Data : nil
    }
}

/// Remembers which apps and windows were in front lately. Kept in memory only.
final class Activity {
    static let shared = Activity()
    private(set) var log: [(Date, String)] = []
    private(set) var front: NSRunningApplication?
    private var timer: Timer?

    func start() {
        front = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            if let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, a.processIdentifier != ScreenReader.me {
                self.front = a; self.note()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in self.note() }
        timer?.tolerance = 5
        note()
    }
    private func note() {
        guard Prefs.shared.activity else { log = []; return }
        guard let a = front, Access.trusted(), !ScreenReader.hiddenApps.contains(a.bundleIdentifier ?? "") else { return }
        let pid = a.processIdentifier, name = a.localizedName ?? ""
        DispatchQueue.global(qos: .utility).async {
            let e = ScreenReader.app(pid)
            let t = AX.el(e, kAXFocusedWindowAttribute).map { AX.str($0, kAXTitleAttribute) } ?? ""
            let line = t.isEmpty || t == name ? name : "\(name): \(t.prefix(110))"
            DispatchQueue.main.async {
                if self.log.last?.1 != line { self.log.append((Date(), line)); if self.log.count > 25 { self.log.removeFirst() } }
            }
        }
    }
    var summary: String {
        log.suffix(12).map { "\($0.0.formatted(date: .omitted, time: .shortened)) \($0.1)" }.joined(separator: "\n")
    }
}
