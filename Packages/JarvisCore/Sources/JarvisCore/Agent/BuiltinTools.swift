import Foundation

public struct BuiltinTools {
    public static func make(
        catalog: HarnessCatalog,
        memory: MemoryStore,
        desktop: (any DesktopAutomation)? = nil,
        asker: any UserAsker = CLIUserAsker(),
        notifier: any Notifier = PrintNotifier(),
        defaultDirectory: @escaping @Sendable () -> URL = { URL(fileURLWithPath: NSHomeDirectory()) }
    ) -> [any ToolHandler] {
        [
            HarnessListTool(catalog: catalog),
            HarnessSendTool(catalog: catalog, defaultDirectory: defaultDirectory),
            HarnessReadTool(catalog: catalog),
            HarnessCancelTool(catalog: catalog),
            FileReadTool(),
            FileWriteTool(),
            FileListTool(),
            ShellRunTool(defaultDirectory: defaultDirectory),
            ScreenCaptureTool(desktop: desktop),
            UITreeTool(desktop: desktop),
            UIClickTool(desktop: desktop),
            UITypeTool(desktop: desktop),
            NotifyTool(notifier: notifier),
            AskUserTool(asker: asker),
            RememberTool(memory: memory),
            RecallTool(memory: memory),
            WaitTool(),
        ]
    }
}

struct HarnessListTool: ToolHandler {
    let catalog: HarnessCatalog
    var spec: ToolSpec {
        ToolSpec(
            name: "harness_list",
            description: "List available coding harnesses and their capabilities.",
            parameters: ToolSchema.object(properties: [:])
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        _ = arguments
        let rows = await catalog.list().map { driver in
            let caps = driver.capabilities
            return "\(driver.id): streaming=\(caps.streaming) resume=\(caps.sessionResume) readBack=\(caps.readBack) files=\(caps.fileAccess) gui=\(caps.gui)"
        }
        return ToolResult(output: rows.isEmpty ? "no harnesses registered" : rows.joined(separator: "\n"))
    }
}

struct HarnessSendTool: ToolHandler {
    let catalog: HarnessCatalog
    var defaultDirectory: @Sendable () -> URL = { URL(fileURLWithPath: NSHomeDirectory()) }
    var spec: ToolSpec {
        ToolSpec(
            name: "harness_send",
            description: "Compose-ready: send a prompt to a harness (claude, codex, claude-desktop, cursor, ...). Returns streamed result text.",
            parameters: ToolSchema.object(
                properties: [
                    "harness": ToolSchema.string("Harness id from harness_list"),
                    "prompt": ToolSchema.string("Prompt to send"),
                    "session_id": ToolSchema.string("Optional session to resume"),
                    "cwd": ToolSchema.string("Working directory the harness may access"),
                ],
                required: ["harness", "prompt"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let id = arguments["harness"]?.stringValue, let prompt = arguments["prompt"]?.stringValue else {
            return ToolResult(output: "harness and prompt are required", isError: true)
        }
        guard let driver = await catalog.driver(id: id) else {
            return ToolResult(output: "unknown harness: \(id)", isError: true)
        }
        let cwd = arguments["cwd"]?.stringValue ?? defaultDirectory().path
        let sessionID = arguments["session_id"]?.stringValue
        let session = sessionID.map { HarnessSession(id: $0, workingDirectory: cwd) }
            ?? HarnessSession(id: nil, workingDirectory: cwd)
        let run = try await driver.send(prompt, session: session)
        await catalog.rememberRun(id: id, run: run)
        var text = ""
        var lastSession = sessionID
        var error: String?
        await withTaskCancellationHandler {
            for await event in run.events {
                switch event {
                case .session(let sid):
                    lastSession = sid
                    await catalog.rememberSession(harness: id, sessionID: sid)
                case .text(let chunk):
                    text += chunk
                case .result(let chunk):
                    // Harnesses repeat the final answer in their result event; only keep it once.
                    if !chunk.isEmpty, !text.contains(chunk) { text += chunk }
                case .toolUse(let name, let input):
                    text += "\n[tool \(name) \(input)]\n"
                case .toolResult(_, let output):
                    text += output
                case .error(let message):
                    error = message
                case .thinking, .raw:
                    break
                }
            }
        } onCancel: {
            run.cancel()
        }
        if let lastSession {
            text += "\n\n[session_id=\(lastSession)]"
        }
        await catalog.rememberOutput(harness: id, text: text)
        if let error {
            return ToolResult(output: text.isEmpty ? error : "\(text)\nERROR: \(error)", isError: true)
        }
        return ToolResult(output: text.isEmpty ? "(no output)" : text)
    }
}

struct HarnessReadTool: ToolHandler {
    let catalog: HarnessCatalog
    var spec: ToolSpec {
        ToolSpec(
            name: "harness_read",
            description: "Read the last captured output for a harness session.",
            parameters: ToolSchema.object(
                properties: [
                    "harness": ToolSchema.string("Harness id"),
                ],
                required: ["harness"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let id = arguments["harness"]?.stringValue else {
            return ToolResult(output: "harness is required", isError: true)
        }
        let output = await catalog.lastOutput(harness: id) ?? "(no captured output)"
        return ToolResult(output: output)
    }
}

struct HarnessCancelTool: ToolHandler {
    let catalog: HarnessCatalog
    var spec: ToolSpec {
        ToolSpec(
            name: "harness_cancel",
            description: "Cancel the in-flight harness run.",
            parameters: ToolSchema.object(
                properties: ["harness": ToolSchema.string("Harness id")],
                required: ["harness"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let id = arguments["harness"]?.stringValue else {
            return ToolResult(output: "harness is required", isError: true)
        }
        await catalog.cancel(harness: id)
        return ToolResult(output: "cancelled \(id)")
    }
}

struct FileReadTool: ToolHandler {
    var spec: ToolSpec {
        ToolSpec(
            name: "fs_read",
            description: "Read a UTF-8 text file.",
            parameters: ToolSchema.object(
                properties: [
                    "path": ToolSchema.string("Absolute or ~ path"),
                    "limit": ToolSchema.number("Max bytes (default 200000)"),
                ],
                required: ["path"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let raw = arguments["path"]?.stringValue else {
            return ToolResult(output: "path is required", isError: true)
        }
        let url = expandedPath(raw)
        let limit = arguments["limit"]?.intValue ?? 200_000
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: limit) ?? Data()
            guard let text = String(data: data, encoding: .utf8) else {
                return ToolResult(output: "not utf-8 text", isError: true)
            }
            return ToolResult(output: text)
        } catch {
            return ToolResult(output: error.localizedDescription, isError: true)
        }
    }
}

struct FileWriteTool: ToolHandler {
    var spec: ToolSpec {
        ToolSpec(
            name: "fs_write",
            description: "Write UTF-8 text to a file, creating parent directories.",
            parameters: ToolSchema.object(
                properties: [
                    "path": ToolSchema.string("Destination path"),
                    "content": ToolSchema.string("File contents"),
                ],
                required: ["path", "content"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let raw = arguments["path"]?.stringValue, let content = arguments["content"]?.stringValue else {
            return ToolResult(output: "path and content are required", isError: true)
        }
        let url = expandedPath(raw)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url, options: .atomic)
            return ToolResult(output: "wrote \(url.path)")
        } catch {
            return ToolResult(output: error.localizedDescription, isError: true)
        }
    }
}

struct FileListTool: ToolHandler {
    var spec: ToolSpec {
        ToolSpec(
            name: "fs_list",
            description: "List a directory (non-recursive).",
            parameters: ToolSchema.object(
                properties: ["path": ToolSchema.string("Directory path")],
                required: ["path"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let raw = arguments["path"]?.stringValue else {
            return ToolResult(output: "path is required", isError: true)
        }
        let url = expandedPath(raw)
        do {
            let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
            let lines = items.map { item in
                let dir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return "\(dir ? "d" : "f") \(item.lastPathComponent)"
            }.sorted()
            return ToolResult(output: lines.joined(separator: "\n"))
        } catch {
            return ToolResult(output: error.localizedDescription, isError: true)
        }
    }
}

struct ShellRunTool: ToolHandler {
    var defaultDirectory: @Sendable () -> URL
    var spec: ToolSpec {
        ToolSpec(
            name: "shell_run",
            description: "Run a zsh command. Default approval is ask.",
            parameters: ToolSchema.object(
                properties: [
                    "command": ToolSchema.string("Shell command"),
                    "cwd": ToolSchema.string("Working directory"),
                    "timeout": ToolSchema.number("Seconds (default 60)"),
                ],
                required: ["command"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let command = arguments["command"]?.stringValue else {
            return ToolResult(output: "command is required", isError: true)
        }
        let cwd = arguments["cwd"]?.stringValue.map(expandedPath) ?? defaultDirectory()
        let timeout = arguments["timeout"]?.doubleValue ?? 60
        do {
            let result = try await ProcessStreamer.run(
                executable: "/bin/zsh",
                arguments: ["-lc", command],
                directory: cwd.path,
                timeout: timeout
            )
            var text = result.stdout
            if !result.stderr.isEmpty {
                text += (text.isEmpty ? "" : "\n") + result.stderr
            }
            if result.exitCode != 0 {
                text += "\n(exit \(result.exitCode))"
            }
            return ToolResult(output: text.isEmpty ? "(no output)" : text, isError: result.exitCode != 0)
        } catch {
            return ToolResult(output: error.localizedDescription, isError: true)
        }
    }
}

struct ScreenCaptureTool: ToolHandler {
    var desktop: (any DesktopAutomation)?
    var spec: ToolSpec {
        ToolSpec(
            name: "screen_capture",
            description: "OCR the screen. Fallback when Accessibility cannot read a harness UI.",
            parameters: ToolSchema.object(properties: [:])
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        _ = arguments
        guard let desktop else { return ToolResult(output: "screen capture unavailable in this runtime", isError: true) }
        do {
            return ToolResult(output: try await desktop.capture())
        } catch {
            return ToolResult(
                output: "screen_capture failed: \(error.localizedDescription). Grant Screen Recording to Jarvis, or use ui_tree on the target app.",
                isError: true
            )
        }
    }
}

struct UITreeTool: ToolHandler {
    var desktop: (any DesktopAutomation)?
    var spec: ToolSpec {
        ToolSpec(
            name: "ui_tree",
            description: "Dump the Accessibility tree of the frontmost or named app.",
            parameters: ToolSchema.object(properties: [
                "app": ToolSchema.string("Optional bundle id or app name"),
            ])
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let desktop else { return ToolResult(output: "ui_tree unavailable in this runtime", isError: true) }
        do {
            return ToolResult(output: try await desktop.tree(app: arguments["app"]?.stringValue))
        } catch {
            return ToolResult(output: "ui_tree failed: \(error.localizedDescription)", isError: true)
        }
    }
}

struct UIClickTool: ToolHandler {
    var desktop: (any DesktopAutomation)?
    var spec: ToolSpec {
        ToolSpec(
            name: "ui_click",
            description: "Click an Accessibility element id from ui_tree.",
            parameters: ToolSchema.object(
                properties: ["id": ToolSchema.string("Element id")],
                required: ["id"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let desktop else { return ToolResult(output: "ui_click unavailable", isError: true) }
        guard let id = arguments["id"]?.stringValue else { return ToolResult(output: "id is required", isError: true) }
        return ToolResult(output: try await desktop.click(elementID: id))
    }
}

struct UITypeTool: ToolHandler {
    var desktop: (any DesktopAutomation)?
    var spec: ToolSpec {
        ToolSpec(
            name: "ui_type",
            description: "Type text into the focused field via Accessibility.",
            parameters: ToolSchema.object(
                properties: ["text": ToolSchema.string("Text to type")],
                required: ["text"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let desktop else { return ToolResult(output: "ui_type unavailable", isError: true) }
        guard let text = arguments["text"]?.stringValue else { return ToolResult(output: "text is required", isError: true) }
        return ToolResult(output: try await desktop.type(text: text))
    }
}

struct NotifyTool: ToolHandler {
    var notifier: any Notifier
    var spec: ToolSpec {
        ToolSpec(
            name: "notify",
            description: "Show a user notification.",
            parameters: ToolSchema.object(
                properties: [
                    "title": ToolSchema.string("Title"),
                    "body": ToolSchema.string("Body"),
                ],
                required: ["body"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        let title = arguments["title"]?.stringValue ?? "Jarvis"
        let body = arguments["body"]?.stringValue ?? ""
        await notifier.notify(title: title, body: body)
        return ToolResult(output: "notified")
    }
}

struct AskUserTool: ToolHandler {
    var asker: any UserAsker
    var spec: ToolSpec {
        ToolSpec(
            name: "ask_user",
            description: "Ask the user a question and wait for the reply.",
            parameters: ToolSchema.object(
                properties: ["prompt": ToolSchema.string("Question")],
                required: ["prompt"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        let prompt = arguments["prompt"]?.stringValue ?? "Need input"
        let answer = await asker.ask(prompt)
        return ToolResult(output: answer.isEmpty ? "(no answer)" : answer)
    }
}

struct RememberTool: ToolHandler {
    var memory: MemoryStore
    var spec: ToolSpec {
        ToolSpec(
            name: "remember",
            description: "Store a durable fact for later recall.",
            parameters: ToolSchema.object(
                properties: [
                    "key": ToolSchema.string("Memory key"),
                    "value": ToolSchema.string("Value"),
                ],
                required: ["key", "value"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let key = arguments["key"]?.stringValue, let value = arguments["value"]?.stringValue else {
            return ToolResult(output: "key and value are required", isError: true)
        }
        await memory.set(key, value: value)
        return ToolResult(output: "remembered \(key)")
    }
}

struct RecallTool: ToolHandler {
    var memory: MemoryStore
    var spec: ToolSpec {
        ToolSpec(
            name: "recall",
            description: "Recall a stored fact, or list keys if key is omitted.",
            parameters: ToolSchema.object(properties: ["key": ToolSchema.string("Memory key")])
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        if let key = arguments["key"]?.stringValue {
            return ToolResult(output: await memory.get(key) ?? "(missing)")
        }
        return ToolResult(output: await memory.list().joined(separator: "\n"))
    }
}

struct WaitTool: ToolHandler {
    var spec: ToolSpec {
        ToolSpec(
            name: "wait",
            description: "Wait a number of seconds.",
            parameters: ToolSchema.object(
                properties: ["seconds": ToolSchema.number("Seconds to wait")],
                required: ["seconds"]
            )
        )
    }

    func call(_ arguments: [String: JSONValue]) async throws -> ToolResult {
        let seconds = min(max(arguments["seconds"]?.doubleValue ?? 1, 0.1), 30)
        try await Task.sleep(for: .seconds(seconds))
        return ToolResult(output: "waited \(seconds)s")
    }
}

func expandedPath(_ raw: String) -> URL {
    let expanded = (raw as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded)
}
