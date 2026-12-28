import SwiftUI
import AVFoundation
import Speech
import AudioToolbox

/// Talk to ask, hear the answer. Speech becomes text on this Mac with Apple's recognizer; audio is never saved or sent.
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Voice()
    enum State { case off, listening, thinking, speaking }
    @Published var state = State.off
    @Published var heard = ""
    @Published var level: CGFloat = 0
    @Published var problem: String?
    @Published var saying = ""      // the sentence being read aloud, and how far into it
    @Published var spokenAt = 0
    private(set) var sentence = 0, beat = 0   // beat: one per word, in either direction
    private var lines: [ObjectIdentifier: String] = [:]
    /// Keep going back and forth until it's closed. Holding the shortcut asks a single question instead.
    private var conversation = false, holding = false

    private var engine: Ear?, analyzer: SpeechAnalyzer?, feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reading: Task<Void, Never>?, timer: Timer?, settled = "", changed = Date(), began = Date(), loud = Date(), run = 0

    var on: Bool { state != .off }

    func start(hold: Bool) {
        guard state == .off || state == .speaking else { return }
        quiet(); if Prefs.shared.speak { Speaker.shared.warm() }; problem = nil; holding = hold; conversation = !hold
        run += 1; let mine = run
        state = .listening; heard = ""; settled = ""
        let ask: (@escaping (Bool) -> Void) -> Void = { done in self.mute ? done(self.rehearsal != nil) : AVCaptureDevice.requestAccess(for: .audio, completionHandler: done) }
        ask { ok in
            DispatchQueue.main.async {
                guard mine == self.run, self.state == .listening else { return }
                guard ok else { self.fail("Peek needs the microphone. Turn it on in System Settings, under Privacy & Security."); return }
                Task { @MainActor in
                    do { try await self.listen(mine) } catch { if mine == self.run { self.fail("Couldn't start listening. Check your microphone and try again.") } }
                }
            }
        }
    }

    static func transcriber() async throws -> SpeechTranscriber {
        let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) ?? Locale(identifier: "en_US")
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let need = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await need.downloadAndInstall() }
        return t
    }

    @MainActor private func listen(_ mine: Int) async throws {
        let t = try await Self.transcriber()
        let a = SpeechAnalyzer(modules: [t])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw CocoaError(.featureUnsupported) }
        guard mine == run, state == .listening else { return }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let heardSome: (CGFloat) -> Void = { [weak self] l in DispatchQueue.main.async { self?.level = l; if l > 0.25 { self?.loud = Date() } } }
        let e: Ear?
        if let rehearsal { e = nil; try Self.play(rehearsal, to: format, cont, heardSome); self.rehearsal = nil }
        else { e = try Self.mic(to: format, cont, heardSome) }
        analyzer = a; feed = cont; engine = e; began = Date(); changed = Date(); loud = Date()
        reading = Task { @MainActor [weak self] in
            do {
                for try await r in t.results {
                    guard let self, mine == self.run else { return }
                    let s = String(r.text.characters), before = heard.split(separator: " ").count
                    if r.isFinal { settled += s; heard = settled } else { heard = settled + s }
                    changed = Date(); if heard.split(separator: " ").count > before { beat += 1 }
                }
            } catch {}
        }
        try await a.start(inputSequence: stream)
        guard mine == run, state == .listening else { return }
        e?.start()
        if holding { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, state == .listening else { return }
            let said = !heard.trimmingCharacters(in: .whitespaces).isEmpty
            if said, Date().timeIntervalSince(changed) > 1.3, Date().timeIntervalSince(loud) > 0.9 || Date().timeIntervalSince(changed) > 3 { finish() }
            else if !said, Date().timeIntervalSince(began) > 15 { stop() }
        }
    }
    // These run on the audio thread, so they stay clear of anything tied to the main thread.
    static func mic(to f: AVAudioFormat, _ c: AsyncStream<AnalyzerInput>.Continuation, _ level: @escaping (CGFloat) -> Void) throws -> Ear {
        var conv: AVAudioConverter?
        return try Ear { b in
            if conv?.inputFormat != b.format { conv = AVAudioConverter(from: b.format, to: f) }
            level(loudness(b)); if let conv, let o = convert(b, conv, f) { c.yield(AnalyzerInput(buffer: o)) }
        }
    }
    /// For testing: a recording stands in for the microphone, at real speed, and answers are spoken at zero volume.
    var rehearsal: String? { didSet { if rehearsal != nil { mute = true } } }
    private var mute = false
    private static func play(_ path: String, to f: AVAudioFormat, _ c: AsyncStream<AnalyzerInput>.Continuation, _ level: @escaping (CGFloat) -> Void) throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        guard let conv = AVAudioConverter(from: file.processingFormat, to: f) else { throw CocoaError(.featureUnsupported) }
        Thread.detachNewThread {
            while let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) {
                if file.framePosition < file.length { try? file.read(into: b) } else { b.frameLength = 2048; memset(b.floatChannelData![0], 0, 8192) }
                level(loudness(b)); guard let o = convert(b, conv, f) else { continue }
                if case .terminated = c.yield(AnalyzerInput(buffer: o)) { return }
                Thread.sleep(forTimeInterval: Double(b.frameLength) / b.format.sampleRate)
            }
        }
    }
    static func convert(_ b: AVAudioPCMBuffer, _ c: AVAudioConverter, _ f: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let o = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * f.sampleRate / b.format.sampleRate) + 64) else { return nil }
        var given = false
        c.convert(to: o, error: nil) { _, s in
            if given { s.pointee = .noDataNow; return nil }
            given = true; s.pointee = .haveData; return b
        }
        return o.frameLength > 0 ? o : nil
    }
    static func loudness(_ b: AVAudioPCMBuffer) -> CGFloat {
        guard let d = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var s: Float = 0; for i in 0..<Int(b.frameLength) { s += d[i] * d[i] }
        let db = 10 * log10(max(s / Float(b.frameLength), 1e-9))
        return CGFloat(min(max((db + 52) / 36, 0), 1))
    }

    /// You're done talking: settle the last words, then ask.
    func finish() {
        guard state == .listening else { return }
        let mine = run
        state = .thinking; closeMic(); feed?.finish()
        let a = analyzer, r = reading
        Task { @MainActor in
            let settle = Task { try? await a?.finalizeAndFinishThroughEndOfInput(); await r?.value }
            Task { try? await Task.sleep(for: .seconds(1.5)); r?.cancel(); await a?.cancelAndFinishNow() }
            _ = await settle.value
            guard mine == self.run, self.state == .thinking else { return }
            self.analyzer = nil; self.reading = nil
            let q = self.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { self.stop(); return }
            self.spokenTo = 0; self.queued = 0; self.complete = false
            ChatStore.shared.draft = q; ChatStore.shared.send(voice: true)
        }
    }
    /// Peek is busy on screen: stop listening but stay in the conversation.
    func hold() {
        guard on else { return }
        run += 1; quiet(); closeMic(); feed?.finish(); reading?.cancel(); reading = nil
        let a = analyzer; analyzer = nil; Task { await a?.cancelAndFinishNow() }
        state = .thinking; heard = ""; spokenTo = 0; queued = 0; complete = false
    }
    private func closeMic() {
        timer?.invalidate(); timer = nil
        engine?.stop(); engine = nil; level = 0
    }
    /// End voice completely. An answer that is still coming keeps arriving as text.
    func stop() {
        run += 1; quiet(); closeMic(); feed?.finish(); reading?.cancel(); reading = nil
        let a = analyzer; analyzer = nil; Task { await a?.cancelAndFinishNow() }
        state = .off; heard = ""
    }
    private func fail(_ s: String) { stop(); problem = s }

    // MARK: reading answers aloud
    private lazy var mouth: AVSpeechSynthesizer = { let m = AVSpeechSynthesizer(); m.delegate = self; return m }()
    private var spokenTo = 0, queued = 0, complete = false

    /// Called as the answer grows. Each finished sentence is spoken right away.
    func answer(_ text: String, done: Bool) {
        guard state == .thinking || state == .speaking else { return }
        complete = done
        if Prefs.shared.speak {
            let (say, upTo) = Self.next(text, from: spokenTo, done: done)
            spokenTo = upTo
            if !say.isEmpty {
                if Speaker.available { natural(); for part in Self.parts(say) { queued += 1; Speaker.shared.say(part) } } else { queued += 1; basic(say) }
            }
        }
        if done, queued == 0 { turnOver() }
    }
    private func natural() {
        let s = Speaker.shared; s.mute = mute
        s.onWord = { [weak self] t, at, first in
            guard let self, state == .thinking || state == .speaking else { return }
            if first { sentence += 1; saying = t }
            spokenAt = at; beat += 1; if state != .speaking { state = .speaking }
        }
        s.onLevel = { [weak self] l in if self?.state == .speaking { self?.level = l } }
        s.onDone = { [weak self] in self?.said() }
        s.onFail = { [weak self] t in self?.basic(t) }
    }
    /// The Mac's own voice, only if the natural one can't run.
    private func basic(_ say: String) {
        let u = AVSpeechUtterance(string: say); u.voice = Self.best; u.rate = 0.52; if mute { u.volume = 0 }
        lines[ObjectIdentifier(u)] = say; if state != .speaking { saying = ""; spokenAt = 0 }; state = .speaking; mouth.speak(u)
    }
    private func said() {
        guard state == .speaking || state == .thinking, queued > 0 else { return }
        queued -= 1; if queued == 0 { level = 0; if complete { turnOver() } }
    }
    /// Sentence by sentence, so talking starts sooner. Tiny ones ride along with the next.
    static func parts(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        s.enumerateSubstrings(in: s.startIndex..., options: .bySentences) { t, _, _, _ in
            cur += t ?? ""; if cur.count > 28 { out.append(cur.trimmingCharacters(in: .whitespacesAndNewlines)); cur = "" }
        }
        let rest = cur.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { if out.isEmpty || rest.count > 12 { out.append(rest) } else { out[out.count - 1] += " " + rest } }
        return out
    }
    /// Say something while staying busy: "On it", then the work, then the real answer.
    func aside(_ text: String) { answer(text + "\n ", done: false); spokenTo = 0 }
    /// The next stretch of whole sentences after `from`, cleaned up for speech.
    static func next(_ text: String, from: Int, done: Bool) -> (String, Int) {
        let c = Array(text); guard from < c.count else { return ("", from) }
        var end = done ? c.count : from
        if !done {
            for i in stride(from: c.count - 2, through: from, by: -1) where ".!?:\n".contains(c[i]) && c[i + 1].isWhitespace || c[i] == "\n" { end = i + 1; break }
            let sofar = String(c[0..<end]).components(separatedBy: "```").count
            if sofar % 2 == 0 { return ("", from) }   // inside a code block: wait for it to close
        }
        guard end > from else { return ("", from) }
        var s = String(c[from..<end])
        s = s.replacingOccurrences(of: #"(?s)```.*?```"#, with: " The code is on screen. ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*(#+|[-*•])\s+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*`_|]"#, with: "", options: .regularExpression)
        return (s.trimmingCharacters(in: .whitespacesAndNewlines), end)
    }
    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
    }
    static var best: AVSpeechSynthesisVoice? {
        voices.first { $0.quality != .default && $0.language == "en-US" } ?? voices.first { $0.quality != .default }
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }
    private func quiet() { queued = 0; lines = [:]; complete = false; Speaker.shared.stop(); if mouth.isSpeaking { mouth.stopSpeaking(at: .immediate) } }
    private func turnOver() {
        if conversation { state = .off; start(hold: false) } else { state = .off; heard = "" }
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        DispatchQueue.main.async {
            if let t = self.lines[ObjectIdentifier(u)] {
                let flat = t.replacingOccurrences(of: "\n", with: " "); if r.location == 0 || self.saying != flat { self.sentence += 1; self.saying = flat }
            }
            self.spokenAt = r.location; self.beat += 1
        }
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        DispatchQueue.main.async { guard self.lines.removeValue(forKey: ObjectIdentifier(u)) != nil else { return }; self.said() }
    }
}
