import Foundation
import JarvisCore

@main
struct JarvisCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            return
        }
        do {
            switch command {
            case "chat":
                let yes = args.contains("--yes")
                let prompt = args.dropFirst().filter { $0 != "--yes" }.joined(separator: " ")
                guard !prompt.isEmpty else { throw CLIError("usage: jarvis-cli chat \"...\"") }
                try await chat(prompt, yes: yes)
            case "tools":
                await listTools()
            case "harness":
                try await harness(Array(args.dropFirst()))
            case "resume":
                try await resumeLast()
            case "-h", "--help", "help":
                printUsage()
            default:
                throw CLIError("unknown command \(command)")
            }
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }
    }

    static func printUsage() {
        print(
            """
            jarvis-cli — headless J.A.R.V.I.S brain
              jarvis-cli chat "ringkas file ini" [--yes]
              jarvis-cli tools
              jarvis-cli harness claude --prompt "..." [--cwd DIR]
              jarvis-cli harness codex --prompt "..." [--cwd DIR]
              jarvis-cli resume
            """
        )
    }

    static func makeRuntime(yes: Bool) async -> (AgentLoop, ToolRegistry) {
        let catalog = HarnessCatalog()
        await catalog.register(ClaudeCodeCLIDriver())
        await catalog.register(CodexCLIDriver())
        let memory = MemoryStore()
        let registry = ToolRegistry(
            handlers: BuiltinTools.make(catalog: catalog, memory: memory),
            policy: yes ? ApprovalPolicy(defaults: Dictionary(
                uniqueKeysWithValues: ApprovalPolicy.standard.defaults.keys.map { ($0, ApprovalMode.auto) }
            )) : .standard
        )
        let loop = AgentLoop(
            client: OllamaClient(config: ChatClientConfig(
                model: ProcessInfo.processInfo.environment["JARVIS_MODEL"] ?? "glm-5.2:cloud"
            )),
            registry: registry,
            config: AgentLoopConfig(
                model: ProcessInfo.processInfo.environment["JARVIS_MODEL"] ?? "glm-5.2:cloud"
            )
        )
        return (loop, registry)
    }

    static func chat(_ prompt: String, yes: Bool) async throws {
        let (loop, _) = await makeRuntime(yes: yes)
        let sink = CollectingSink()
        let gate: any ApprovalGate = yes ? AutoApprovalGate() : CLIApprovalGate(yes: false)
        _ = try await loop.run(userText: prompt, gate: gate, sink: sink)
        let events = await sink.events
        for event in events {
            switch event {
            case .thinking(let text):
                fputs(text, stderr)
            case .text(let text):
                print(text, terminator: "")
            case .done:
                break
            case .toolStarted(let call):
                fputs("\n→ \(call.name) \(call.argumentsJSON)\n", stderr)
            case .toolFinished(let name, let output, _):
                fputs("← \(name): \(output.prefix(400))\n", stderr)
            case .error(let message):
                fputs("\nerror: \(message)\n", stderr)
            default:
                break
            }
        }
        if !events.contains(where: { if case .done = $0 { return true }; return false }) {
            print()
        } else {
            print()
        }
    }

    static func listTools() async {
        let (_, registry) = await makeRuntime(yes: true)
        for spec in await registry.specs() {
            print("\(spec.function.name) — \(spec.function.description)")
        }
    }

    static func harness(_ args: [String]) async throws {
        guard let name = args.first else { throw CLIError("usage: jarvis-cli harness <claude|codex> --prompt \"...\"") }
        var prompt = ""
        var cwd: String?
        var index = 1
        while index < args.count {
            let token = args[index]
            if token == "--prompt", index + 1 < args.count {
                prompt = args[index + 1]
                index += 2
            } else if token.hasPrefix("--prompt=") {
                prompt = String(token.dropFirst("--prompt=".count))
                index += 1
            } else if token == "--cwd", index + 1 < args.count {
                cwd = args[index + 1]
                index += 2
            } else {
                index += 1
            }
        }
        if prompt.isEmpty {
            prompt = args.dropFirst().joined(separator: " ")
        }
        guard !prompt.isEmpty else { throw CLIError("missing --prompt") }
        let driver: any HarnessDriver
        switch name {
        case "claude": driver = ClaudeCodeCLIDriver()
        case "codex": driver = CodexCLIDriver()
        default: throw CLIError("unknown harness \(name)")
        }
        let run = try await driver.send(prompt, session: HarnessSession(workingDirectory: cwd))
        for await event in run.events {
            switch event {
            case .session(let id): print("session \(id)")
            case .text(let text), .result(let text): print(text, terminator: "")
            case .toolUse(let tool, let input): print("\n[\(tool)] \(input)")
            case .toolResult(_, let output): print(output)
            case .error(let message): fputs("\nerror: \(message)\n", stderr)
            case .thinking(let text): fputs(text, stderr)
            case .raw(let line): print(line)
            }
        }
        print()
    }

    static func resumeLast() async throws {
        let store = SessionStore()
        guard let session = await store.incomplete() else {
            print("no incomplete session")
            return
        }
        print("resuming \(session.id) — \(session.userText.prefix(80))")
        let (loop, _) = await makeRuntime(yes: true)
        _ = try await loop.run(
            userText: session.userText,
            resume: session,
            gate: AutoApprovalGate(),
            sink: CollectingSink()
        )
    }
}

struct CLIError: Error, LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
