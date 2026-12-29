import SwiftUI
import AVFoundation
import Speech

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

    // One call is one open microphone. Listening, thinking and speaking all happen while it stays open.
    private var engine: Ear?, analyzer: SpeechAnalyzer?, feed: AsyncStream<AnalyzerInput>.Continuation?
    private var reading: Task<Void, Never>?, timer: Timer?, run = 0, ear = Hearing()
    private var settled = "", changed = Date(), began = Date(), loud = Date(), voiced = false, flushed: Date?, waited: Date?
    private var cut = 0.0            // seconds of sound already dealt with
    private var quietAt = -9.0       // when Peek last stopped talking, in the same seconds
    private var asked = "", lately: [(text: String, at: Date)] = [], seen = ""

    var on: Bool { state != .off }

    func start(hold: Bool) {
        if state == .speaking, feed != nil, !hold { return interrupt("") }
        guard state == .off || state == .speaking else { return }
        stop(); if Prefs.shared.speak { Speaker.shared.warm() }; problem = nil; holding = hold; conversation = !hold
        run += 1; let mine = run
        state = .listening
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
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.audioTimeRange])
        if let need = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await need.downloadAndInstall() }
        return t
    }

    @MainActor private func listen(_ mine: Int) async throws {
        let t = try await Self.transcriber()
        let a = SpeechAnalyzer(modules: [t])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { throw CocoaError(.featureUnsupported) }
        guard mine == run, state == .listening else { return }
        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        let h = Hearing(format, cont) { [weak self] l, bands, person in
            DispatchQueue.main.async {
                guard let self, mine == self.run else { return }
                if person { self.loud = Date(); self.voiced = true; self.flushed = nil; self.noticed() }
                if self.state == .listening { self.level = l; Bands.now = bands }
            }
        }
        let e: Ear?
        if let rehearsal { e = nil; rehearsal.start(h); self.rehearsal = nil } else { e = try Self.mic(h) }
        ear = h; analyzer = a; feed = cont; engine = e; began = Date(); changed = Date(); loud = Date(); cut = 0; quietAt = -9
        reading = Task { @MainActor [weak self] in
            do {
                for try await r in t.results {
                    guard let self, mine == self.run else { return }
                    // Go by when the words were said. A result's own start includes the silence before them.
                    var text = "", from: Double?
                    for w in r.text.runs {
                        let s = String(r.text[w.range].characters), t = w.audioTimeRange
                        if let t, t.end.seconds <= cut + 0.05 { continue }
                        if from == nil, s.contains(where: { $0.isLetter || $0.isNumber }) { from = max(t?.start.seconds ?? r.range.start.seconds, cut) }
                        if from != nil { text += s }
                    }
                    if r.range.end.seconds > cut + 0.05 { heardPart(text, from: from ?? r.range.end.seconds, final: r.isFinal) }
                }
            } catch {}
        }
        try await a.start(inputSequence: stream)
        guard mine == run, on else { return }
        e?.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    }
    static func mic(_ h: Hearing) throws -> Ear { try Ear { b, t in h.hear(b, at: t) } }

    // MARK: taking turns
    private func heardPart(_ part: String, from: Double, final: Bool) {
        trace("heard\(final ? " (final)" : "") from \(String(format: "%.2f", from)): \(part)")
        // Around Peek's own speech, drop any of its words that leaked back in through the microphone.
        let leaky = state == .speaking || from < quietAt + 0.4
        let spoken = leaky ? Talk.words(lately.filter { $0.at.timeIntervalSinceNow > -25 }.map(\.text).joined(separator: " ")) : []
        let (mine, fresh) = leaky ? Talk.strip(part, of: spoken) : (part, Talk.words(part).count)
        if leaky, !mine.isEmpty, !voiced { return }   // nobody was talking, so it's only a badly recognized echo
        switch state {
        case .off: return
        case .listening:
            let before = heard.split(separator: " ").count
            if final { settled += mine.isEmpty || settled.isEmpty || settled.hasSuffix(" ") || mine.hasPrefix(" ") ? mine : " " + mine; heard = settled }
            else { heard = settled + (settled.isEmpty || settled.hasSuffix(" ") || mine.hasPrefix(" ") ? "" : " ") + mine }
            if heard != seen { seen = heard; changed = Date() }
            if heard.split(separator: " ").count > before { beat += 1 }
        case .thinking, .speaking:
            guard Prefs.shared.interrupt, fresh > 0 else { return }
            let w = Talk.words(mine)
            if ChatStore.shared.run != nil {   // busy on screen: only "stop" counts
                if Talk.startsStop(w) { ChatStore.shared.cancel() }; return
            }
            if Talk.isNod(mine) { if final { carryOn() }; return }
            if state == .speaking { if Talk.cutsIn(mine, of: spoken, final: final) { interrupt(mine, final) } }
            else if ChatStore.shared.takeBack() {   // they weren't finished: put it together and wait for the rest
                let start = asked.trimmingCharacters(in: CharacterSet(charactersIn: " .?!…")) + " ", rest = mine.trimmingCharacters(in: .whitespaces)
                heard = start + rest; settled = final ? heard : start
                quiet(); hearAgain()
            } else { heard = mine; settled = final ? mine : ""; quiet(); hearAgain() }
        }
    }
    private func hearAgain() { state = .listening; seen = heard; began = Date(); changed = Date(); waited = nil; beat += 1 }
    /// A voice, before any words are known: go quiet at once, then see what it was.
    private func noticed() {
        guard Prefs.shared.interrupt, waited == nil, state == .speaking || state == .thinking, ChatStore.shared.run == nil, feed != nil, !holding else { return }
        waited = Date(); trace("noticed a voice"); Speaker.shared.pause(); if mouth.isSpeaking { mouth.pauseSpeaking(at: .word) }
    }
    private func carryOn() {   // only a cough or an "mm-hm"
        guard waited != nil else { return }
        waited = nil; voiced = false; trace("carrying on"); Speaker.shared.resume(); if mouth.isPaused { mouth.continueSpeaking() }
    }

    /// You started talking, so Peek stops right away and listens.
    private func interrupt(_ words: String, _ final: Bool = false) {
        let told = (toldBefore + " " + (saying as NSString).substring(to: min(spokenAt, (saying as NSString).length))).trimmingCharacters(in: .whitespaces)
        quiet(); quietAt = ear.time; ChatStore.shared.interrupted(after: told)
        heard = words; settled = final ? words : ""; level = 0; hearAgain()
        if words.isEmpty { cut = ear.time }
    }

    private func tick() {
        let hush = Date().timeIntervalSince(loud)
        if hush > 0.3, voiced, flushed == nil {   // a pause: get the last words now instead of in a second
            flushed = Date(); if let a = analyzer { Task { try? await a.finalize(through: nil) } }
        }
        if let w = waited, state != .listening {
            if hush > 1, Date().timeIntervalSince(w) > 1 { carryOn() }
            return
        }
        guard state == .listening, !holding else { return }
        let said = !Talk.words(heard).isEmpty, still = Date().timeIntervalSince(changed)
        if said {
            if hush > 0.2 { ChatStore.shared.lookAhead() }
            let settledIn = flushed.map { Date().timeIntervalSince($0) > 0.35 } ?? !voiced
            if hush > Talk.patience(heard), heard == settled || settledIn || still > 1.3 { send() }
        } else if Date().timeIntervalSince(began) > 25, hush > 5 { stop() }
    }

    /// The "Ask now" button, or letting go of the shortcut.
    func finish() {
        guard state == .listening else { return }
        guard let a = analyzer, voiced || !heard.isEmpty else { return stop() }
        let mine = run
        Task { @MainActor in
            try? await a.finalize(through: nil); try? await Task.sleep(for: .seconds(0.1))
            if mine == run, state == .listening { send() }
        }
    }
    private func send() {
        cut = ear.time; voiced = false; flushed = nil; waited = nil
        let q = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if Talk.isStop(q) { heard = ""; settled = ""; seen = ""; began = Date(); changed = Date(); return }   // "wait": Peek is already quiet, so just keep listening
        if Talk.isBye(q) || Talk.words(q).isEmpty { return stop() }
        if holding { closeMic() }
        asked = q; state = .thinking; level = 0
        spokenTo = 0; queued = 0; complete = false; saying = ""; spokenAt = 0; toldBefore = ""
        trace("asked"); ChatStore.shared.draft = q; ChatStore.shared.send(voice: true)
    }
    /// Peek is busy on screen: stay in the call, but only listen for "stop".
    func hold() {
        guard on else { return }
        quiet(); cut = ear.time; waited = nil; voiced = false; asked = ""
        state = .thinking; level = 0; heard = ""; settled = ""; spokenTo = 0; toldBefore = ""; saying = ""
    }
    private func closeMic() {
        timer?.invalidate(); timer = nil; feed?.finish(); feed = nil; reading?.cancel(); reading = nil
        engine?.stop(); engine = nil; level = 0
        let a = analyzer; analyzer = nil; if let a { Task { await a.cancelAndFinishNow() } }
    }
    /// End voice completely. An answer that is still coming keeps arriving as text.
    func stop() {
        run += 1; quiet(); closeMic(); lately = []; waited = nil; flushed = nil; voiced = false
        state = .off; heard = ""; settled = ""; seen = ""; asked = ""; saying = ""
    }
    private func fail(_ s: String) { stop(); problem = s }

    /// For testing: recordings stand in for the microphone, and answers are spoken at zero volume.
    var rehearsal: Rehearsal? { didSet { if rehearsal != nil { mute = true } } }
    private var mute = false
    var trace: (String) -> Void = { _ in }   // testing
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

    // MARK: reading answers aloud
    private lazy var mouth: AVSpeechSynthesizer = { let m = AVSpeechSynthesizer(); m.delegate = self; return m }()
    private var spokenTo = 0, queued = 0, complete = false, toldBefore = ""   // toldBefore: sentences already heard in full

    /// Called as the answer grows. Each finished sentence is spoken right away.
    func answer(_ text: String, done: Bool) {
        guard state == .thinking || state == .speaking else { return }
        complete = done
        if Prefs.shared.speak {
            let (say, upTo) = Self.next(text, from: spokenTo, done: done)
            spokenTo = upTo
            if !say.isEmpty {
                trace("to say: \(say)")
                if Speaker.available { natural(); for part in Self.parts(say, opening: queued == 0 && toldBefore.isEmpty && state == .thinking) { queued += 1; Speaker.shared.say(part) } } else { queued += 1; basic(say) }
            }
        }
        if done, queued == 0 { turnOver() }
    }
    private func natural() {
        let s = Speaker.shared; s.mute = mute
        s.onWord = { [weak self] t, at, first in
            guard let self, state == .thinking || state == .speaking else { return }
            if first { sentence += 1; toldBefore += " " + saying; saying = t; lately.append((t, Date())); if lately.count > 12 { lately.removeFirst() } }
            spokenAt = at; beat += 1; if state != .speaking { state = .speaking }
        }
        s.onLevel = { [weak self] l in if self?.state == .speaking { self?.level = l } }
        s.onDone = { [weak self] in self?.said() }
        s.onFail = { [weak self] t in self?.basic(t) }
    }
    /// The Mac's own voice, only if the natural one can't run.
    private func basic(_ say: String) {
        let u = AVSpeechUtterance(string: say); u.voice = Self.best; u.rate = 0.52; if mute { u.volume = 0 }
        lines[ObjectIdentifier(u)] = say; lately.append((say, Date())); if state != .speaking { saying = ""; spokenAt = 0 }; state = .speaking; mouth.speak(u)
    }
    private func said() {
        guard state == .speaking || state == .thinking, queued > 0 else { return }
        queued -= 1; if queued == 0 { level = 0; quietAt = ear.time; if complete { turnOver() } }
    }
    /// Sentence by sentence, so talking starts sooner. Tiny ones ride along with the next.
    static func parts(_ s: String, opening: Bool = false) -> [String] {
        var out: [String] = [], cur = ""
        s.enumerateSubstrings(in: s.startIndex..., options: .bySentences) { t, _, _, _ in
            cur += t ?? ""; if cur.count > (opening && out.isEmpty ? 3 : 28) { out.append(cur.trimmingCharacters(in: .whitespacesAndNewlines)); cur = "" }
        }
        let rest = cur.trimmingCharacters(in: .whitespacesAndNewlines)
        if opening, let f = out.first ?? (rest.isEmpty ? nil : rest), f.count > 55, let c = f.range(of: ", ", range: f.index(f.startIndex, offsetBy: 12)..<f.index(f.endIndex, offsetBy: -12)) {
            let two = [String(f[..<c.upperBound]).trimmingCharacters(in: .whitespaces), String(f[c.upperBound...])]   // start with the first half of a long opener
            return two + (out.isEmpty ? [] : Array(out.dropFirst()) + (rest.isEmpty ? [] : [rest]))
        }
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
        guard conversation, feed != nil else { return stop() }
        heard = ""; settled = ""; asked = ""; quietAt = ear.time; cut = max(cut, quietAt - 1.5); voiced = false; hearAgain()   // someone may already have started
        ChatStore.shared.heardAll()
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

/// Where sound comes in: 16 kHz, Peek's own voice removed, then on to the recognizer. Runs on the audio thread.
final class Hearing {
    private let out: AVAudioFormat?, feed: AsyncStream<AnalyzerInput>.Continuation?, note: (CGFloat, [Float], Bool) -> Void
    private let flat = AVAudioFormat(standardFormatWithSampleRate: Echo.rate, channels: 1)!
    private var down: AVAudioConverter?, up: AVAudioConverter?, left: [Float] = [], held: [Float] = [], marks: [Bool] = [], bands = Bands(), n = 0
    private static let hold = 50   // blocks, 0.8 s
    private let lock = NSLock(); private var sent = 0
    /// Seconds of sound passed on so far. The recognizer's times count from the same start.
    var time: Double { lock.lock(); defer { lock.unlock() }; return Double(sent) / Echo.rate }
    init() { out = nil; feed = nil; note = { _, _, _ in } }
    init(_ f: AVAudioFormat, _ c: AsyncStream<AnalyzerInput>.Continuation, _ note: @escaping (CGFloat, [Float], Bool) -> Void) {
        out = f; feed = c; self.note = note; up = AVAudioConverter(from: flat, to: f)
    }
    func hear(_ b: AVAudioPCMBuffer, at t: Double) {
        if down?.inputFormat != b.format { down = AVAudioConverter(from: b.format, to: flat) }
        guard let down, let o = Voice.convert(b, down, flat) else { return }
        hear(Array(UnsafeBufferPointer(start: o.floatChannelData![0], count: Int(o.frameLength))), at: t)
    }
    func hear(_ x: [Float], at t: Double) {
        let from = t - Double(left.count) / Echo.rate; left += x; var i = 0, clean: [Float] = []
        let e = Echo.shared
        while left.count - i >= Echo.block {
            held += e.clean(Array(left[i..<i + Echo.block]), at: from + Double(i) / Echo.rate); i += Echo.block
            // While Peek talks, the recognizer gets silence unless a person speaks. The last moment is held back so their first word isn't clipped.
            marks.append(e.maybe)
            if !e.playing || e.person {
                let first = max(0, (marks.firstIndex(of: true) ?? marks.count) - 6) * Echo.block   // where they started, and a breath before it
                if marks.count > 1, e.playing { for k in 0..<min(first, held.count) { held[k] = 0 } }
                clean += held; held = []; marks = []
            } else if marks.count > Self.hold { clean += [Float](repeating: 0, count: Echo.block); held.removeFirst(Echo.block); marks.removeFirst() }
        }
        left.removeFirst(i)
        guard !clean.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: flat, frameCapacity: AVAudioFrameCount(clean.count)) else { return }
        b.frameLength = b.frameCapacity; b.floatChannelData![0].update(from: clean, count: clean.count)
        note(Voice.loudness(b), bands.next(clean), Echo.shared.person)
        guard let up, let out, let o = Voice.convert(b, up, out) else { return }
        lock.lock(); sent += clean.count; lock.unlock()
        feed?.yield(AnalyzerInput(buffer: o))
    }
}
