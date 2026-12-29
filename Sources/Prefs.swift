import SwiftUI
import ServiceManagement

enum Shortcut: String, CaseIterable, Identifiable {
    case command, control, option, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .command: "Double-tap ⌘"
        case .control: "Double-tap ⌃"
        case .option: "Double-tap ⌥"
        case .off: "Off"
        }
    }
}

final class Prefs: ObservableObject {
    static let shared = Prefs()
    @AppStorage("shortcut") var shortcut: Shortcut = .command
    @AppStorage("model") var modelID = "auto"
    @AppStorage("seeScreen") var seeScreen = true
    @AppStorage("suggest") var suggest = true
    @AppStorage("quick") var quick = true       // one-click questions in the empty panel
    @AppStorage("pointing") var pointing = true
    @AppStorage("activity") var activity = true
    @AppStorage("web") var web = true
    @AppStorage("act") var act = true
    @AppStorage("bypass") var bypass = false   // do what was asked without a Yes card
    @AppStorage("speak") var speak = true
    @AppStorage("voice") var voice = ""
    @AppStorage("talks") var talks = false          // the last question was spoken
    @AppStorage("interrupt") var interrupt = true   // talking over Peek stops it
    @AppStorage("welcomed") var welcomed = false

    var atLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            if newValue { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }
}

struct Model: Identifiable, Equatable {
    enum Engine: String, Codable { case claude, openai }
    let id, name, blurb, slug: String
    let engine: Engine
    static let auto = Model(id: "auto", name: "Auto", blurb: "Sonnet for quick, Opus for hard", slug: "", engine: .claude)
    static let sonnet = Model(id: "sonnet", name: "Sonnet 5.6", blurb: "Fast everyday answers", slug: "sonnet", engine: .claude)
    static let opus = Model(id: "opus", name: "Opus 5.6", blurb: "Harder questions", slug: "opus", engine: .claude)
    static let fable = Model(id: "fable", name: "Fable 5.2", blurb: "Toughest problems, uses the most", slug: "fable", engine: .claude)
    static let haiku = Model(id: "haiku", name: "Haiku 5.5", blurb: "Lightest, saves usage", slug: "haiku", engine: .claude)
    static let astra = Model(id: "astra", name: "GPT-6.3 Astra", blurb: "OpenAI's best", slug: "gpt-6.3-astra", engine: .openai)
    static let sol = Model(id: "sol", name: "GPT-6.2 Sol", blurb: "OpenAI's fast one", slug: "gpt-6.2-sol", engine: .openai)
    static let claude = [auto, fable, opus, sonnet, haiku]
    static let openai = [astra, sol]
    static func find(_ id: String) -> Model { (claude + openai).first { $0.id == id } ?? auto }

    /// Auto: quick look-ups go to Sonnet, anything that needs real thinking goes to Opus.
    static func route(_ q: String, codeApp: Bool) -> Model {
        let s = q.lowercased()
        // Opus takes over twice as long to start, so it's kept for questions that are worth the wait.
        let hard = ["debug", "solve", "prove", "calculate", "analyz", "analys", "strategy", "in depth", "think hard", "think about", "derive", "integral", "equation", "why does", "why is", "why isn", "why doesn", "review this", "review my"]
        if s.count > 280 || hard.contains(where: s.contains) { return opus }
        return codeApp && ["why", "bug", "error", "fix", "wrong"].contains(where: s.contains) ? opus : sonnet
    }
}
