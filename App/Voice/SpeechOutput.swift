import AVFoundation
import Foundation
import JarvisCore

@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var playContinuation: CheckedContinuation<Void, Never>?
    private var currentUtterance: AVSpeechUtterance?
    /// Bumped by every `stop()`; lets an interrupted `speak` detect that a newer one took over.
    private var generation = 0
    var onFinished: (() -> Void)?
    var onBargeIn: (() -> Void)?
    private(set) var speaking = false

    override init() {
        super.init()
        synth.delegate = self
    }

    func speak(_ text: String) async {
        stop()
        speaking = true
        let generation = self.generation
        var finishedNaturally = false
        if let key = KeychainStore.get(.elevenLabsAPIKey), !key.isEmpty {
            do {
                try await speakElevenLabs(text, apiKey: key)
                finishedNaturally = generation == self.generation
            } catch {
                DiagnosticBridge.log("tts", "ElevenLabs failed: \(error.localizedDescription); falling back")
            }
        }
        if generation == self.generation, !finishedNaturally {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: inferredLanguage(text))
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            currentUtterance = utterance
            await withCheckedContinuation { continuation in
                playContinuation = continuation
                synth.speak(utterance)
            }
            finishedNaturally = generation == self.generation
        }
        if finishedNaturally {
            speaking = false
            teardownAudio()
            onFinished?()
        }
    }

    func stop() {
        generation &+= 1
        currentUtterance = nil
        synth.stopSpeaking(at: .immediate)
        teardownAudio()
        speaking = false
        finishPlayback()
    }

    func bargeIn() {
        let wasSpeaking = speaking
        stop()
        if wasSpeaking { onBargeIn?() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current = self.currentUtterance, ObjectIdentifier(current) == id else { return }
            self.currentUtterance = nil
            self.finishPlayback()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current = self.currentUtterance, ObjectIdentifier(current) == id else { return }
            self.currentUtterance = nil
            self.finishPlayback()
        }
    }

    private func inferredLanguage(_ text: String) -> String {
        let idHints = ["yang", "dan", "untuk", "dengan", "ini", "itu", "tidak", "bisa"]
        let lower = text.lowercased()
        if idHints.contains(where: { lower.contains($0) }) { return "id-ID" }
        return "en-US"
    }

    private func speakElevenLabs(_ text: String, apiKey: String) async throws {
        let voice = AppSettings.shared.elevenLabsVoiceID
        guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)/stream?output_format=pcm_24000") else {
            throw OllamaError("bad voice url")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        let body: [String: String] = ["text": text, "model_id": "eleven_flash_v2_5"]
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OllamaError(String(data: data, encoding: .utf8) ?? "elevenlabs http error")
        }
        try await playPCM24(data)
    }

    private func playPCM24(_ data: Data) async throws {
        teardownAudio()
        let generation = self.generation
        guard let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else {
            throw OllamaError("could not create playback format")
        }
        let frameCount = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
        guard frameCount > 0,
              let destBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: frameCount),
              let channel = destBuffer.floatChannelData?[0]
        else {
            throw OllamaError("elevenlabs returned no audio")
        }
        let converted = data.withUnsafeBytes { raw -> Bool in
            let samples = raw.bindMemory(to: Int16.self)
            guard samples.count >= Int(frameCount) else { return false }
            for i in 0..<Int(frameCount) {
                channel[i] = Float(samples[i]) / 32768.0
            }
            return true
        }
        guard converted else { throw OllamaError("pcm conversion failed") }
        destBuffer.frameLength = frameCount

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outputFormat)
        try engine.start()
        self.engine = engine
        self.player = player
        await withCheckedContinuation { continuation in
            playContinuation = continuation
            player.scheduleBuffer(destBuffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    self.finishPlayback()
                }
            }
            player.play()
        }
    }

    private func teardownAudio() {
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
    }

    private func finishPlayback() {
        let pending = playContinuation
        playContinuation = nil
        pending?.resume()
    }
}
