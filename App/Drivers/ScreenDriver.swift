import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision
import JarvisCore

struct ScreenDriver {
    private static let maxPixelDimension = 4096

    func ocrMainDisplay() async throws -> String {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw OllamaError("screen recording permission not granted — enable Jarvis in System Settings → Privacy & Security → Screen Recording, then retry")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw OllamaError("no display")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let size = Self.captureSize(for: display)
        config.width = size.width
        config.height = size.height
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return try await recognize(shot)
    }

    /// `SCDisplay.width` is in points; capturing at that size on a Retina display halves the
    /// resolution OCR sees. Scale up to native pixels but clamp so a 6K display cannot ask for
    /// a several-hundred-megabyte frame.
    private static func captureSize(for display: SCDisplay) -> (width: Int, height: Int) {
        var width = Double(display.width)
        var height = Double(display.height)
        if let mode = CGDisplayCopyDisplayMode(display.displayID), mode.width > 0 {
            let scale = Double(mode.pixelWidth) / Double(mode.width)
            width *= scale
            height *= scale
        }
        let longest = max(width, height)
        if longest > Double(maxPixelDimension) {
            let factor = Double(maxPixelDimension) / longest
            width *= factor
            height *= factor
        }
        return (max(Int(width.rounded()), 1), max(Int(height.rounded()), 1))
    }

    private func recognize(_ image: CGImage) async throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US", "id-ID"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
        return text.isEmpty ? "(no OCR text)" : text
    }
}
