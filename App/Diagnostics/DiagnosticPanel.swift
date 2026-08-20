import AppKit
import ApplicationServices
import JarvisCore
import SwiftUI

struct DiagnosticPanel: View {
    var onClose: (() -> Void)?
    @State private var ollama = "checking…"
    @State private var claude = ProcessStreamer.which("claude") ?? "missing"
    @State private var codex = ProcessStreamer.which("codex") ?? "missing"
    @State private var ax = "idle"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Diagnostics").font(.title2.weight(.semibold))
            Group {
                labeled("Ollama", ollama)
                labeled("claude", claude)
                labeled("codex", codex)
                ForEach(PermissionKind.allCases) { kind in
                    labeled(kind.title, PermissionMonitor.isGranted(kind) ? "granted" : "missing")
                }
            }
            HStack {
                Button("Close") { onClose?() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Ping Ollama") {
                    Task {
                        let ok = await OllamaClient().ping()
                        ollama = ok ? "localhost:11434 up" : "unreachable"
                    }
                }
                Button("AX spike") {
                    ax = "running…"
                    Task { ax = await AXSpikeReport.run() }
                }
            }
            if !ax.isEmpty && ax != "idle" {
                ScrollView {
                    Text(ax).font(.caption.monospaced()).textSelection(.enabled)
                }
                .frame(height: 120)
            }
            ScrollView {
                Text(RingLog.shared.lines.suffix(40).joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .task {
            let ok = await OllamaClient().ping()
            ollama = ok ? "localhost:11434 up" : "unreachable"
        }
    }

    private func labeled(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption.monospaced())
        }
    }
}

enum AXSpikeReport {
    /// Must stay off the main actor: the accessibility walk is synchronous, so an unresponsive
    /// target would beachball the whole app.
    static func run() async -> String {
        var lines: [String] = []
        for target in DesktopApps.all {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier)
            guard let app = apps.first else {
                lines.append("\(target.displayName): not running")
                continue
            }
            let element = AXAppDriver.appElement(pid: app.processIdentifier)
            if let field = AXAppDriver.findTextArea(element) {
                lines.append("\(target.displayName): AXTextArea found, pid \(app.processIdentifier), sample=\((AXAppDriver.stringValue(field) ?? "").prefix(80))")
            } else {
                var count = 0
                let tree = AXAppDriver.dumpTree(element, count: &count)
                lines.append("\(target.displayName): no text area (nodes=\(count))\n\(tree.prefix(400))")
            }
        }
        return lines.joined(separator: "\n\n")
    }
}
