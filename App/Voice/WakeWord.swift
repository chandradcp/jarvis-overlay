import AVFoundation
import Foundation
import Speech

@MainActor
final class WakeWordMonitor {
    var onWake: (() -> Void)?
    private var engine: AVAudioEngine?
    private var armed = false
    private var transcribeTask: Task<Void, Never>?
    private var transcribing = false

    func start() {
        guard AppSettings.shared.wakeWordEnabled, !AppSettings.shared.hotkeyOnlyMic else { return }
        arm()
    }

    func arm() {
        armed = true
        startEngine()
    }

    func stop() {
        armed = false
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        transcribeTask?.cancel()
        transcribeTask = nil
        transcribing = false
    }

    private func startEngine() {
        if engine != nil { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            DiagnosticBridge.log("wake", "no audio input format")
            return
        }
        var ring = [Float]()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let rms = Self.rms(buffer)
            if rms < 0.02 { return }
            let frames = Int(buffer.frameLength)
            if let data = buffer.floatChannelData?[0] {
                ring.append(contentsOf: UnsafeBufferPointer(start: data, count: frames))
                let maxSamples = Int(format.sampleRate * 2)
                if ring.count > maxSamples {
                    ring.removeFirst(ring.count - maxSamples)
                }
            }
            if ring.count >= Int(format.sampleRate * 1.2) {
                let snapshot = ring
                ring.removeAll(keepingCapacity: true)
                Task { @MainActor in
                    self?.inspect(samples: snapshot, sampleRate: format.sampleRate)
                }
            }
        }
        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
        } catch {
            DiagnosticBridge.log("wake", error.localizedDescription)
            input.removeTap(onBus: 0)
        }
    }

    private func inspect(samples: [Float], sampleRate: Double) {
        guard armed, !transcribing else { return }
        transcribing = true
        transcribeTask = Task { @MainActor [weak self] in
            let text = (try? await SpeechTranscribe.once(samples: samples, sampleRate: sampleRate)) ?? ""
            guard let self else { return }
            self.transcribing = false
            guard self.armed, !Task.isCancelled else { return }
            if Self.matches(text) {
                DiagnosticBridge.log("wake", "matched \(text)")
                self.onWake?()
            }
        }
    }

    static func matches(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("jarvis") { return true }
        let tokens = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return tokens.contains { word in
            Self.levenshtein(word, "jarvis") <= 1 && word.count >= 5
        }
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        return sqrt(sum / Float(max(n, 1)))
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a), bChars = Array(b)
        var prev = Array(0...bChars.count)
        for (i, ac) in aChars.enumerated() {
            var cur = [i + 1]
            for (j, bc) in bChars.enumerated() {
                cur.append(min(prev[j + 1] + 1, cur[j] + 1, prev[j] + (ac == bc ? 0 : 1)))
            }
            prev = cur
        }
        return prev.last ?? 99
    }
}

enum SpeechTranscribe {
    static func once(samples: [Float], sampleRate: Double) async throws -> String {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "id-ID"))
        guard let recognizer else { return "" }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            buffer.floatChannelData?[0].update(from: ptr.baseAddress!, count: samples.count)
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = true
        request.append(buffer)
        request.endAudio()
        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceResume()
            let box = SpeechTaskBox()
            box.timeout = Task {
                try? await Task.sleep(for: .seconds(2.5))
                box.task?.cancel()
                once.take { continuation.resume(returning: "") }
            }
            box.task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    box.timeout?.cancel()
                    once.take { continuation.resume(throwing: error) }
                    return
                }
                if let result, result.isFinal {
                    box.timeout?.cancel()
                    once.take { continuation.resume(returning: result.bestTranscription.formattedString) }
                }
            }
        }
    }
}

private final class OnceResume: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func take(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}

/// Written from the caller and read from both the timeout task and the recognition callback thread.
private final class SpeechTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedTask: SFSpeechRecognitionTask?
    private var storedTimeout: Task<Void, Never>?

    var task: SFSpeechRecognitionTask? {
        get { lock.withLock { storedTask } }
        set { lock.withLock { storedTask = newValue } }
    }

    var timeout: Task<Void, Never>? {
        get { lock.withLock { storedTimeout } }
        set { lock.withLock { storedTimeout = newValue } }
    }
}
