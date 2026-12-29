import Accelerate
import AVFoundation

/// Real FFT helper on 512 samples (257 useful bins).
private final class FFT {
    static let n = 512, bins = 257
    private let f = vDSP_DFT_zop_CreateSetup(nil, 512, .FORWARD)!, i = vDSP_DFT_zop_CreateSetup(nil, 512, .INVERSE)!
    private var zero = [Float](repeating: 0, count: 512), junk = [Float](repeating: 0, count: 512)
    deinit { vDSP_DFT_DestroySetup(f); vDSP_DFT_DestroySetup(i) }
    func forward(_ x: [Float]) -> Spectrum {
        var r = [Float](repeating: 0, count: 512), m = r; vDSP_DFT_Execute(f, x, zero, &r, &m)
        return Spectrum(re: Array(r[0..<257]), im: Array(m[0..<257]))
    }
    func inverse(_ s: Spectrum) -> [Float] {
        var r = s.re + [Float](repeating: 0, count: 255), m = s.im + [Float](repeating: 0, count: 255), o = zero
        for k in 1..<256 { r[512 - k] = s.re[k]; m[512 - k] = -s.im[k] }
        vDSP_DFT_Execute(i, r, m, &o, &junk); vDSP.multiply(1 / 512, o, result: &o); return o
    }
}
private struct Spectrum {
    var re = [Float](repeating: 0, count: 257), im = [Float](repeating: 0, count: 257)
    mutating func add(_ a: Spectrum, _ b: Spectrum) { for k in 0..<257 { re[k] += a.re[k] * b.re[k] - a.im[k] * b.im[k]; im[k] += a.re[k] * b.im[k] + a.im[k] * b.re[k] } }
}

/// Takes Peek's own voice out of the microphone, so you can talk over it without headphones.
/// It knows exactly what is being played and when, and keeps learning how the room and speakers change it.
final class Echo {
    static let shared = Echo()
    static let block = 256, rate = 16000.0
    private struct Play { let id: Int; var start: Double, end: Double; let pcm: [Float] }
    private let lock = NSLock(); private var plays: [Play] = []

    // MARK: what is being played (host-clock seconds)
    func playing(_ id: Int, _ pcm: [Float], from t: Double) {
        lock.lock(); defer { lock.unlock() }
        plays.removeAll { $0.end < t - 3 || $0.id == id }; plays.append(Play(id: id, start: t, end: t + Double(pcm.count) / Self.rate, pcm: pcm))
    }
    func silence(at t: Double) {
        lock.lock(); defer { lock.unlock() }
        plays.removeAll { $0.start >= t }; for i in plays.indices { plays[i].end = min(plays[i].end, t) }
    }
    func reference(at t: Double, count: Int) -> [Float] {
        var o = [Float](repeating: 0, count: count)
        lock.lock(); defer { lock.unlock() }
        for p in plays where p.start < t + Double(count) / Self.rate && p.end > t {
            let from = Int(((t - p.start) * Self.rate).rounded()), stop = min(p.pcm.count, Int((p.end - p.start) * Self.rate))
            for i in max(0, -from)..<count where from + i < stop { o[i] += p.pcm[from + i] }
        }
        return o
    }

    // MARK: cancelling. One filter learns all the time; its result is used only once it proves better, so your voice can't spoil it.
    private let fft = FFT(), parts = 16, lead = 0.02
    private var X: [Spectrum], use: [Spectrum], learn: [Spectrum], old = [Float](repeating: 0, count: 256), turn = 0
    private var eUse: Float = 0, eLearn: Float = 0, eMic: Float = 0, quietBlocks = 99
    /// Is a person talking right now? Judged after Peek's voice is taken out, against the usual background noise.
    private(set) var person = false
    private(set) var maybe = false      // this one moment sounds like a person
    var playing: Bool { quietBlocks < parts + 2 }
    private var floor: Float = 1e-6, recent = [Bool](repeating: false, count: 12), sure = 0, leak: Float = 0.1, own: Float = 0   // own: how loud Peek has been in the microphone lately
    private func judge(_ mic: Float, _ clean: Float, playing: Bool) {
        floor = clean < floor ? max(floor * 0.8 + clean * 0.2, 2e-8) : min(floor * 1.005, 1e-3)
        own = playing ? max(own * 0.985, person ? 0 : mic) : 0
        let loud = clean > max(floor * 8, 4e-6, own * 0.03)
        if playing, mic > 1e-7, clean < mic * 0.12 || !loud { sure = min(sure + 1, 200) }   // it can tell the two apart, or you're on headphones
        let share = clean / max(mic, 1e-9)      // how much of the sound isn't explained by Peek's own voice
        maybe = loud && (!playing || (sure > 20 && share > min(max(0.3, leak * 3), 0.75)))
        recent.removeFirst(); recent.append(maybe)
        if playing, loud, !person { leak += (min(share, 0.4) - leak) * 0.02 }
        let n = recent.filter { $0 }.count; person = person ? n > 2 : n > 7
    }
    init() { let z = [Spectrum](repeating: Spectrum(), count: 16); X = z; use = z; learn = z }

    /// One block of 256 samples at 16 kHz, recorded at host time `t`.
    func clean(_ mic: [Float], at t: Double) -> [Float] {
        let far = reference(at: t + lead, count: 256)
        quietBlocks = vDSP.sumOfSquares(far) > 1e-5 ? 0 : quietBlocks + 1
        X.removeLast(); X.insert(fft.forward(old + far), at: 0); old = far
        guard quietBlocks < parts + 2 else { let e = vDSP.sumOfSquares(mic) / 256; judge(e, e, playing: false); return mic }
        func out(_ w: [Spectrum]) -> [Float] {
            var y = Spectrum(); for p in 0..<parts { y.add(w[p], X[p]) }
            return vDSP.subtract(mic, Array(fft.inverse(y)[256...]))
        }
        let a = out(use), b = out(learn)
        let m = vDSP.sumOfSquares(mic), ea = vDSP.sumOfSquares(a), eb = vDSP.sumOfSquares(b)
        eMic = 0.9 * eMic + 0.1 * m; eUse = 0.9 * eUse + 0.1 * ea; eLearn = 0.9 * eLearn + 0.1 * eb
        // learn
        let E = fft.forward([Float](repeating: 0, count: 256) + b)
        var power = [Float](repeating: 0.02, count: 257)
        for p in 0..<parts { for k in 0..<257 { power[k] += X[p].re[k] * X[p].re[k] + X[p].im[k] * X[p].im[k] } }
        for p in 0..<parts { for k in 0..<257 {
            let g = 0.6 / power[k]
            learn[p].re[k] += g * (X[p].re[k] * E.re[k] + X[p].im[k] * E.im[k])
            learn[p].im[k] += g * (X[p].re[k] * E.im[k] - X[p].im[k] * E.re[k])
        } }
        turn = (turn + 1) % parts
        for p in [turn, (turn + 8) % parts] { var w = fft.inverse(learn[p]); for i in 256..<512 { w[i] = 0 }; learn[p] = fft.forward(w) }
        if eLearn < eUse * 0.85, eLearn < eMic { use = learn; eUse = eLearn }
        else if eLearn > eUse * 2 + 1e-6 { learn = use; eLearn = eUse }
        judge(m / 256, min(ea, m) / 256, playing: true)
        return ea < m * 1.1 ? a : mic
    }
}

/// The shape of a sound right now: 16 bands from low to high, 0 to 1. The voice animation draws this.
final class Bands {
    static let count = 16
    static var now = [Float](repeating: 0, count: 16)   // main thread
    private let fft = FFT(), window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 512, isHalfWindow: false)
    private var tail = [Float](repeating: 0, count: 512)
    func next(_ x: [Float]) -> [Float] {
        tail = Array((tail + x).suffix(512))
        let s = fft.forward(vDSP.multiply(tail, window))
        return (0..<Self.count).map { b in   // about 90 Hz to 6 kHz at 16 kHz
            let a = Int(3 * pow(64.0, Double(b) / 16)), z = max(a + 1, Int(3 * pow(64.0, Double(b + 1) / 16)))
            var p: Float = 0; for k in a..<min(z, 257) { p += s.re[k] * s.re[k] + s.im[k] * s.im[k] }
            let db = 10 * log10(p / Float(z - a) + 1e-9) + Float(b) * 1.1   // highs are naturally quieter
            return min(max((db + 14) / 40, 0), 1)
        }
    }
}

/// What people mean when they talk over someone.
enum Talk {
    static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "’", with: "'").split { !($0.isLetter || $0.isNumber || $0 == "'") }.map { $0.replacingOccurrences(of: "'", with: "") }
    }
    private static let nods: Set = ["m", "mmm", "hum", "em", "yeah", "yes", "yep", "yup", "ok", "okay", "uh", "um", "huh", "mm", "mhm", "mmhmm", "hmm", "hm", "right", "sure", "cool", "nice", "oh", "ah", "wow", "great", "alright", "got", "it", "i", "see", "good", "haha", "ha"]
    /// "mm-hm", "yeah", "got it": they're listening, not interrupting.
    static func isNod(_ s: String) -> Bool { let w = words(s); return w.count <= 4 && w.allSatisfy(nods.contains) }
    /// Enough to stop for: "stop", "why?", or a couple of real words. Everything else waits until the phrase is finished.
    static func cutsIn(_ mine: String, of spoken: [String], final: Bool) -> Bool {
        let w = words(mine), new = w.filter { x in x.count > 1 && !nods.contains(x) && !spoken.contains { same(x, $0) } }
        return startsStop(w) || w.first.map(cues.contains) ?? false || new.count >= 2 || final && w.count >= 3 && !new.isEmpty
    }
    private static let cues: Set = ["why", "what", "how", "who", "where", "when", "no", "actually", "but", "hey", "really"]
    private static let stops: Set = ["stop", "wait", "hold on", "hang on", "shut up", "be quiet", "quiet", "pause", "never mind", "nevermind", "enough", "stop talking", "one second", "one sec", "hold up", "stop it", "thats enough", "cancel", "no stop", "no wait", "okay stop", "ok stop", "wait wait", "stop stop", "wait stop", "wait hold on", "stop please", "please stop"]
    static func isStop(_ s: String) -> Bool { stops.contains(words(s).joined(separator: " ")) }
    static func startsStop(_ w: [String]) -> Bool { w.first.map { ["stop", "wait", "pause", "cancel", "nevermind"].contains($0) } ?? false || ["hold on", "hang on", "shut up", "never mind", "hold up"].contains(w.prefix(2).joined(separator: " ")) }
    private static let byes: Set = ["bye", "goodbye", "bye bye", "thats all", "thats it", "im done", "were done", "thanks bye", "thank you bye", "ok bye", "okay bye", "thats all thanks", "thats all thank you", "end call", "hang up", "stop listening"]
    static func isBye(_ s: String) -> Bool { byes.contains(words(s).joined(separator: " ")) }

    /// How long a pause means "your turn". Short after a finished thought, longer when they trail off mid-sentence.
    static func patience(_ s: String) -> Double {
        let t = s.trimmingCharacters(in: .whitespaces); guard let last = words(t).last else { return 9 }
        if t.hasSuffix(",") || t.hasSuffix("…") || t.hasSuffix("-") || open.contains(last) { return 1.4 }
        return t.hasSuffix("?") || t.hasSuffix("!") ? 0.34 : words(t).count < 3 ? 0.6 : 0.44
    }
    private static let open: Set = ["and", "but", "or", "so", "because", "the", "a", "an", "to", "of", "at", "for", "with", "my", "your", "is", "are", "was", "if", "when", "like", "um", "uh", "then", "from", "about", "its", "im", "i", "how", "what", "where", "why", "can", "could", "would", "should", "do", "does", "these", "those", "than", "as", "just", "also", "maybe", "well", "which"]

    private static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.count, b.count) > 3 else { return false }
        if a.hasPrefix(b) || b.hasPrefix(a) { return true }
        let x = Array(a), y = Array(b); guard abs(x.count - y.count) <= 1 else { return false }   // one letter off
        var row = Array(0...y.count)
        for i in 1...x.count { var prev = row[0]; row[0] = i; for j in 1...y.count { let c = row[j]; row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1)); prev = c } }
        return row[y.count] <= 1
    }
    /// Drop whatever is only Peek hearing itself. Returns the person's words, and how many of them Peek didn't say.
    static func strip(_ heard: String, of spoken: [String]) -> (String, Int) {
        let raw = heard.split(separator: " ").map(String.init)
        let mine = raw.map { w in let n = words(w); return n.isEmpty || n.allSatisfy { x in spoken.contains { same(x, $0) } } }
        guard let first = mine.firstIndex(of: false) else { return ("", 0) }
        return (raw[first...].joined(separator: " "), mine.filter { !$0 }.count)
    }
}
