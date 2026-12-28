import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var p = Prefs.shared
    @State private var tick = 0
    var demo: (Bool, Bool)? = nil   // for drawing previews
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var canSee: Bool { _ = tick; return demo?.0 ?? CGPreflightScreenCaptureAccess() }
    private var canRead: Bool { _ = tick; return demo?.1 ?? Access.trusted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Mark().fill(Theme.accent).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Settings").font(Theme.serif(25)).foregroundStyle(Theme.text)
                    Text(p.shortcut == .off ? "Drag the menu bar icon onto anything and ask." : "\(p.shortcut.label) to type. Hold the second tap to talk. Or drag the menu bar icon onto anything.")
                        .font(Theme.sans(13.5)).foregroundStyle(Theme.sub)
                }
            }
            group(nil) {
                row("Accounts and permissions", canSee && canRead ? nil : "Something still needs your OK") {
                    Button(canSee && canRead ? "Set up" : "Finish setup") { Page.shared.setup = true }
                }
                line; row("Shortcut", nil) {
                    Picker("", selection: $p.shortcut) { ForEach(Shortcut.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
                }
                line; toggle("See my screen", "Sends a screenshot with each question", $p.seeScreen)
                line; toggle("Suggest things to ask about", "Outlines likely things when it opens", $p.suggest)
                line; toggle("Point at things in answers", nil, $p.pointing)
                line; toggle("Go and do things on screen", p.bypass ? "Starts as soon as you ask. Esc stops it." : "Asks you first, every time. Esc stops it.", Binding(get: { p.act }, set: { p.act = $0; fresh() }))
                if p.act { line; toggle("Bypass permissions", "Never asks, even to send, delete or buy", Binding(get: { p.bypass }, set: { $0 ? sure() : { p.bypass = false; fresh() }() })) }
                line; toggle("Remember what I was doing", "Recent app and window names, never saved", $p.activity)
                line; toggle("Search the web", nil, $p.web)
                line; toggle("Read answers aloud", "When you ask by voice", $p.speak)
                line; row("Voice", Speaker.available ? nil : "Using the Mac's voice. Install the natural one in Set up.") {
                    if Speaker.available { HStack(spacing: 8) {
                        Button("Play") { if !Voice.shared.on { let s = Speaker.shared; s.stop(); s.onWord = nil; s.onLevel = nil; s.onDone = nil; s.onFail = nil; s.say("Hey, it's me. Ask me anything about what's on your screen.") } }
                        Picker("", selection: Binding(get: { Speaker.chosen }, set: { p.voice = $0 })) { ForEach(Speaker.voices, id: \.id) { Text($0.name).tag($0.id) } }.labelsHidden().frame(maxWidth: 150)
                    } }
                }
                line; toggle("Open at login", nil, Binding(get: { p.atLogin }, set: { p.atLogin = $0 }))
            }
        }
        .padding(26).padding(.top, 14).frame(width: 520).background(Theme.bg)
        .onReceive(timer) { _ in tick += 1 }
    }
    /// The helpers read their rules when they start, so start them again.
    private func fresh() { if !ChatStore.shared.working { ChatStore.shared.claude.stop(); ChatStore.shared.openai.stop() } }
    private func sure() {
        let a = NSAlert(); a.messageText = "Let Peek act without asking?"
        a.informativeText = "Peek will click, type, send, delete and buy as soon as you ask, with no Yes button first. It can make mistakes, and a misleading web page could trick it. Esc, a click or any key stops it. It still won't type passwords or open password apps."
        a.addButton(withTitle: "Turn on"); a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { p.bypass = true; fresh() }
    }
    private var line: some View { Rectangle().fill(Theme.line).frame(height: 1) }
    private func group<V: View>(_ t: String?, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let t { Text(t).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.sub) }
            VStack(spacing: 0, content: v).background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
        }
    }
    private func row<V: View>(_ t: String, _ d: String?, @ViewBuilder _ v: () -> V) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(Theme.sans(14)).foregroundStyle(Theme.text)
                if let d { Text(d).font(Theme.sans(12)).foregroundStyle(Theme.sub) }
            }
            Spacer(); v()
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }
    private func toggle(_ t: String, _ d: String?, _ b: Binding<Bool>) -> some View {
        row(t, d) { Toggle(t, isOn: b).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent) }
    }
    private func need(_ t: String, _ d: String, _ a: @escaping () -> Void) -> some View {
        row(t, d) {
            Button(action: a) {
                Text("Allow").font(Theme.sans(13, .semibold)).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Theme.accentDeep, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }.buttonStyle(.plain)
        }
    }
}
