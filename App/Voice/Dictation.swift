import AVFoundation
import Foundation
import Speech

@MainActor
final class DictationSession {
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var engine: AVAudioEngine?
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?

    func start() {
        stop()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "id-ID"))
            ?? SFSpeechRecognizer(locale: Locale.current) else {
            DiagnosticBridge.log("dictation", "no speech recognizer")
            return
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        self.request = request
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            DiagnosticBridge.log("dictation", "no audio input format")
            stop()
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = result?.isFinal ?? false
            let failure = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.engine != nil else { return }
                if let text {
                    if finished {
                        self.onFinal?(text)
                    } else {
                        self.onPartial?(text)
                    }
                }
                guard finished || failure != nil else { return }
                if let failure, !finished {
                    DiagnosticBridge.log("dictation", failure)
                }
                self.stop()
            }
        }
        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
        } catch {
            DiagnosticBridge.log("dictation", error.localizedDescription)
            input.removeTap(onBus: 0)
            stop()
        }
    }

    func stop() {
        request?.endAudio()
        task?.cancel()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        task = nil
        request = nil
    }
}
