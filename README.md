# J.A.R.V.I.S Overlay

Native SwiftUI + AppKit **macOS 26** menu-bar overlay that orchestrates Claude Code, Codex, Cursor, and related harnesses. The brain is a local or cloud [Ollama](https://ollama.com) model; voice is on-device dictation plus optional ElevenLabs TTS.

This is a new codebase (`com.jarvis.app`). It is not the older [chandradcp/J.A.R.V.I.S](https://github.com/chandradcp/J.A.R.V.I.S) desktop companion.

## Requirements

- macOS 26+, Xcode 26
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- [Ollama](https://ollama.com) running locally (`ollama pull glm-5.2:cloud` or another chat model)

## Build & run

```bash
make sign    # one-time local "Jarvis Dev" codesign identity
make test
make run
```

Hotkey: **⌥Space**. Grant **Accessibility** (computer use / UI tree) and **Screen Recording** (OCR fallback) to the Debug `Jarvis` app under System Settings → Privacy & Security. After rebuilding with a new signing identity, toggle those grants off and on again.

## Layout

- `App/` — overlay, voice, Accessibility drivers
- `Packages/JarvisCore/` — agent loop, Ollama client, Claude/Codex CLI drivers, tools
- `scripts/` — codesign, doctor
- `Tools/AXSpike/` — Accessibility probe
