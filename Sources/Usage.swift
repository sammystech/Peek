import SwiftUI

/// How much of the Claude plan is used, straight from Claude Code's own usage report.
final class Usage: ObservableObject {
    static let shared = Usage()
    struct Limit: Equatable { var used: Double; var resets: Date? }
    @Published var session: Limit?
    @Published var week: Limit?
    private var last = Date.distantPast

    private var later: Timer?
    /// Claude can't start on a question while it looks this up (about 2.5 s), so it waits for a quiet moment.
    func soon(_ s: Double, force: Bool = false) {
        later?.invalidate(); later = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { [weak self] _ in if !ChatStore.shared.working { self?.refresh(force: force) } }
    }
    func hold() { later?.invalidate() }
    func refresh(force: Bool = false) {
        guard Date().timeIntervalSince(last) > (force ? 5 : 60) else { return }
        last = Date()
        ChatStore.shared.claude.usage { [weak self] u in
            self?.session = Self.read(u["five_hour"]); self?.week = Self.read(u["seven_day"])
        }
    }
    static func read(_ v: Any?) -> Limit? {
        guard let d = v as? [String: Any], let n = (d["utilization_precise"] as? NSNumber ?? d["utilization"] as? NSNumber)?.doubleValue else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        let g = ISO8601DateFormatter(); g.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let s = d["resets_at"] as? String ?? ""
        return Limit(used: min(max(n, 0), 100), resets: f.date(from: s) ?? g.date(from: s))
    }
    /// The limit that will run out first.
    var tight: (Limit, String)? {
        [(session, "this session"), (week, "this week")].compactMap { l, n in l.map { ($0, n) } }.max { $0.0.used < $1.0.used }
    }
    var line: String { tight.map { "\(Self.left($0.0))% left \($0.1)" } ?? "Usage" }
    static func left(_ l: Limit) -> Int { max(0, 100 - Int(l.used.rounded())) }
}

struct UsageRing: View {
    let used: Double?
    var size: CGFloat = 15
    var body: some View {
        ZStack {
            Circle().stroke(Theme.line, lineWidth: 2.5)
            Circle().trim(from: 0, to: (used ?? 0) / 100).stroke(Theme.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }.frame(width: size, height: size)
    }
}

struct UsageCard: View {
    @ObservedObject var u = Usage.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if u.session == nil, u.week == nil { Text("Checking your usage…").font(Theme.sans(12.5)).foregroundStyle(Theme.sub) }
            if let s = u.session { row("Current session", s) }
            if let w = u.week { row("This week", w) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
    }
    private func row(_ t: String, _ l: Usage.Limit) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text(t).foregroundStyle(Theme.text); Spacer(); Text("\(Usage.left(l))% left").foregroundStyle(Theme.sub) }.font(Theme.sans(12.5, .medium))
            Capsule().fill(Theme.line).frame(height: 5)
                .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Theme.accent).frame(width: max(5, g.size.width * l.used / 100)) } }
            if let r = l.resets { Text("Resets \(when(r))").font(Theme.sans(11.5)).foregroundStyle(Theme.sub) }
        }
    }
    private func when(_ d: Date) -> String {
        let t = d.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(d) ? "at \(t)" : "\(d.formatted(.dateTime.weekday(.wide))) at \(t)"
    }
}
