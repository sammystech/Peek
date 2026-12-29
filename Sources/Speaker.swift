import AVFoundation
import AppKit

/// Says things in a natural voice (Chatterbox, running on this Mac) and reports each word as it is really heard.
final class Speaker {
    static let shared = Speaker()
    static let voices: [(id: String, name: String)] = [("natural", "Natural"), ("am_michael", "Michael"), ("am_onyx", "Onyx, deep"), ("am_fenrir", "Fenrir"), ("bf_emma", "Emma, British"), ("bm_george", "George, British")]
    static var chosen: String { voices.contains { $0.id == Prefs.shared.voice } ? Prefs.shared.voice : "natural" }

    struct Clip { let id: Int, text: String, sound: AVAudioPCMBuffer, words: [(at: Int, time: Double)], loud: [CGFloat], bands: [[Float]], echo: [Float]; var start = 0.0, told = false; var length: Double { Double(sound.frameLength) / 24000 } }
    var onWord: ((String, Int, Bool) -> Void)?      // sentence, position in it, is it a new sentence
    var onLevel: ((CGFloat) -> Void)?, onDone: (() -> Void)?, onFail: ((String) -> Void)?
    var mute = false
    private(set) var spokenClips = 0
    private var origin: Double?      // host-clock time of the player's zero

private static var python: String? { [Paths.root + "/voice-kit/env/bin/python", NSHomeDirectory() + "/.mlx-audio-venv/bin/python"].first(where: FileManager.default.isExecutableFile(atPath:)) }
    private static let models = ["chatterbox-turbo-8bit", "Kokoro-82M-bf16"].map { NSHomeDirectory() + "/.cache/huggingface/hub/models--mlx-community--\($0)/snapshots" }
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var worker: Process?, pipe: FileHandle?, buffer = Data(), next = 0, waiting: [Int: String] = [:], deadline: Timer?
    private var engine: AVAudioEngine?, player: AVAudioPlayerNode?, clips: [Clip] = [], end = 0.0, timer: Timer?, word = -1, last = -1.0, stuck = Date()

    static var available: Bool {
        python != nil && Bundle.main.url(forResource: "voice", withExtension: "py") != nil && models.contains(where: FileManager.default.fileExists(atPath:))
    }
    /// Load the voice ahead of time so the first answer isn't late.
    func warm() {
        guard worker?.isRunning != true, Self.available, let python = Self.python, let script = Bundle.main.url(forResource: "voice", withExtension: "py") else { return }
        let p = Process(), i = Pipe(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: python); p.arguments = ["-u", script.path]
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment; env["PYTHONDONTWRITEBYTECODE"] = "1"; p.environment = env
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { DispatchQueue.main.async { if self?.worker === p { self?.read(d) } } }
        }
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { if self?.worker === p { self?.worker = nil; self?.failAll() } } }
        buffer = Data(); fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? p.run()) != nil else { return }
        worker = p; pipe = i.fileHandleForWriting
    }
    func rest() { guard waiting.isEmpty, clips.isEmpty else { return }; let w = worker; worker = nil; try? pipe?.close(); pipe = nil; w?.terminate() }

    func say(_ text: String, voice: String = Speaker.chosen) {
        warm(); next += 1; let flat = text.replacingOccurrences(of: "\n", with: " ")
        waiting[next] = flat
        let job: [String: Any] = ["id": next, "text": flat, "voice": voice]
        guard let pipe, let d = try? JSONSerialization.data(withJSONObject: job), (try? pipe.write(contentsOf: d + Data([10]))) != nil else { return failAll() }
        deadline?.invalidate(); deadline = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
            guard let self, !waiting.isEmpty else { return }; let w = worker; worker = nil; w?.terminate(); failAll()
        }
    }
    /// Hold still mid-word while it works out whether you're interrupting. Costs nothing if you weren't.
    private(set) var paused = false
    func pause() { guard !paused else { return }; paused = true; player?.pause(); Echo.shared.silence(at: Self.clock + (engine?.outputNode.presentationLatency ?? 0)); for i in clips.indices { clips[i].told = false }; onLevel?(0) }
    func resume() { guard paused else { return }; paused = false; origin = nil; stuck = Date(); if !clips.isEmpty { player?.play() } }
    func stop() {
        paused = false
        if !waiting.isEmpty, let d = "{\"drop\":\(next)}\n".data(using: .utf8) { try? pipe?.write(contentsOf: d) }   // don't finish sentences nobody will hear
        waiting = [:]; clips = []; end = 0; word = -1; last = -1; deadline?.invalidate(); timer?.invalidate(); timer = nil
        Echo.shared.silence(at: Self.clock + (engine?.outputNode.presentationLatency ?? 0)); origin = nil
        player?.stop(); engine?.stop(); player = nil; engine = nil
    }
    private func failAll() { let t = waiting.sorted { $0.key < $1.key }.map(\.value); waiting = [:]; t.forEach { onFail?($0) } }

    private func read(_ d: Data) {
        buffer += d
        while let n = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<n]); buffer = Data(buffer[(n + 1)...])
            guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = j["id"] as? Int, let text = waiting.removeValue(forKey: id) else { continue }
            guard let s = j["pcm"] as? String, let raw = Data(base64Encoded: s), raw.count >= 4800,
                  let b = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(raw.count / 4)) else { onFail?(text); continue }
            b.frameLength = b.frameCapacity; raw.withUnsafeBytes { memcpy(b.floatChannelData![0], $0.baseAddress!, raw.count) }
            let w = (j["words"] as? [[Double]] ?? []).map { (at: Int($0[0]), time: $0[1]) }
            play(Clip(id: id, text: text, sound: b, words: w, loud: Self.levels(b), bands: Self.bands(b), echo: Self.slow(b)))
        }
    }
    static var clock: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
    private static func bands(_ b: AVAudioPCMBuffer) -> [[Float]] {   // one per 1/30 s
        let f = Bands(), d = UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))
        return stride(from: 0, to: d.count, by: 800).map { f.next(Array(d[$0..<min($0 + 800, d.count)])) }
    }
    private static func slow(_ b: AVAudioPCMBuffer) -> [Float] {   // 16 kHz, for the echo canceller
        let f = AVAudioFormat(standardFormatWithSampleRate: Echo.rate, channels: 1)!
        guard let c = AVAudioConverter(from: format, to: f), let o = Voice.convert(b, c, f) else { return [] }
        return Array(UnsafeBufferPointer(start: o.floatChannelData![0], count: Int(o.frameLength)))
    }
    static func levels(_ b: AVAudioPCMBuffer) -> [CGFloat] {   // one per 1/30 s
        let d = b.floatChannelData![0], n = Int(b.frameLength)
        return stride(from: 0, to: n, by: 800).map { i in
            var s: Float = 0; let e = min(i + 800, n); for k in i..<e { s += d[k] * d[k] }
            return CGFloat(min(max((10 * log10(max(s / Float(e - i), 1e-9)) + 42) / 28, 0), 1))
        }
    }
    private func play(_ c: Clip) {
        do { try open() } catch { onFail?(c.text); return }
        var c = c; c.start = max(end, now ?? 0); end = c.start + c.length
        clips.append(c); player?.scheduleBuffer(c.sound); if !paused { player?.play() }
        if timer == nil { stuck = Date(); timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.tick() } }
    }
    /// Nothing left to say: let the Mac's sound hardware sleep.
    private func hush() {
        let e = engine
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, let e, e === engine, clips.isEmpty, waiting.isEmpty else { return }
            player?.stop(); e.stop(); player = nil; engine = nil; end = 0; last = -1
        }
    }
    private func open() throws {
        guard engine?.isRunning != true else { return }
        let e = AVAudioEngine(), p = AVAudioPlayerNode()
        e.attach(p); e.connect(p, to: e.mainMixerNode, format: Self.format); if mute { e.mainMixerNode.outputVolume = 0 }
        e.prepare(); try e.start(); engine = e; player = p; end = 0; last = -1; origin = nil
    }
    private var now: Double? {
        guard let p = player, let r = p.lastRenderTime, let t = p.playerTime(forNodeTime: r) else { return nil }
        return Double(t.sampleTime) / t.sampleRate - (engine?.outputNode.presentationLatency ?? 0)   // what the ear hears, headphones included
    }
    /// Pin each sentence to the moment it leaves the speakers.
    private func sync() {
        guard let p = player, let r = p.lastRenderTime, r.isHostTimeValid, let t = p.playerTime(forNodeTime: r) else { return }
        let o = AVAudioTime.seconds(forHostTime: r.hostTime) - Double(t.sampleTime) / t.sampleRate + (engine?.outputNode.presentationLatency ?? 0)
        let moved = origin.map { abs($0 - o) > 0.003 } ?? true; if moved { origin = o }
        for i in clips.indices where moved || !clips[i].told { clips[i].told = true; Echo.shared.playing(clips[i].id, clips[i].echo, from: origin! + clips[i].start) }
    }
    private func tick() {
        if paused { stuck = Date(); return }
        guard let c = clips.first else { return }
        let t = now ?? last; sync()
        if t > last { last = t; stuck = Date() }
        else if Date().timeIntervalSince(stuck) > 0.7 {   // headphones changed or sound was cut off: pick up from this sentence
            Echo.shared.silence(at: Self.clock); let left = clips.map { var c = $0; c.told = false; return c }; clips = []; player?.stop(); engine?.stop(); engine = nil; player = nil; word = -1; stuck = Date(); left.forEach(play); return
        }
        let at = t - c.start; guard at >= 0 else { return }
        if at >= c.length { clips.removeFirst(); word = -1; spokenClips += 1; onLevel?(0); if clips.isEmpty { timer?.invalidate(); timer = nil; hush() }; onDone?(); return }
        onLevel?(c.loud[min(Int(at * 30), c.loud.count - 1)]); Bands.now = c.bands[min(Int(at * 30), c.bands.count - 1)]
        let w = c.words.lastIndex { $0.time <= at } ?? -1
        if word == -1, w == -1 { word = -2; onWord?(c.text, 0, true) }
        else if w >= 0, w > word { let first = word == -1; word = w; onWord?(c.text, c.words[w].at, first) }
    }
}

/// The microphone. AirPods drop to phone-call sound when their own mic opens, so Peek listens through the Mac's instead.
final class Ear: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession(), device: AVCaptureDevice
    private let queue = DispatchQueue(label: "peek.ear"), heard: (AVAudioPCMBuffer, Double) -> Void

    static var pick: AVCaptureDevice? {
        let d = AVCaptureDevice.default(for: .audio)
        guard let d, [Int32(bitPattern: kAudioDeviceTransportTypeBluetooth), Int32(bitPattern: kAudioDeviceTransportTypeBluetoothLE)].contains(d.transportType), !lidClosed else { return d }
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        return all.first { $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn) } ?? d
    }
    static var lidClosed: Bool {
        let r = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain")); defer { IOObjectRelease(r) }
        return IORegistryEntryCreateCFProperty(r, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }
    init(_ heard: @escaping (AVAudioPCMBuffer, Double) -> Void) throws {
        guard let d = Self.pick else { throw CocoaError(.featureUnsupported) }
        device = d; self.heard = heard; super.init()
        let i = try AVCaptureDeviceInput(device: d), o = AVCaptureAudioDataOutput()
        guard session.canAddInput(i), session.canAddOutput(o) else { throw CocoaError(.featureUnsupported) }
        session.addInput(i); session.addOutput(o)
        o.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
        o.setSampleBufferDelegate(self, queue: queue)
    }
    func start() { queue.async { self.session.startRunning() } }
    func stop() { queue.async { self.session.stopRunning() } }
    func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let b = Self.buffer(s) else { return }
        var t = CMSampleBufferGetPresentationTimeStamp(s); if let k = session.synchronizationClock { t = CMSyncConvertTime(t, from: k, to: CMClockGetHostTimeClock()) }
        heard(b, t.seconds)
    }
    static func buffer(_ s: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let d = CMSampleBufferGetFormatDescription(s) else { return nil }
        let f = AVAudioFormat(cmAudioFormatDescription: d), n = AVAudioFrameCount(CMSampleBufferGetNumSamples(s))
        guard n > 0, let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n) else { return nil }
        b.frameLength = n
        return CMSampleBufferCopyPCMDataIntoAudioBufferList(s, at: 0, frameCount: Int32(n), into: b.mutableAudioBufferList) == noErr ? b : nil
    }
}
