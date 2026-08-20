#!/usr/bin/env bash
# Environment check for J.A.R.V.I.S: toolchain, Ollama, harness CLIs, signing, TCC hints.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
WARN=0

green() { printf "  \033[32mOK\033[0m    %s\n" "$*"; }
red()   { printf "  \033[31mFAIL\033[0m  %s\n" "$*"; }
yellow(){ printf "  \033[33mWARN\033[0m  %s\n" "$*"; }

ok()   { green "$1"; PASS=$((PASS + 1)); }
bad()  { red "$1"; FAIL=$((FAIL + 1)); }
warn() { yellow "$1"; WARN=$((WARN + 1)); }

echo "J.A.R.V.I.S doctor"
echo "root: $ROOT"
echo

echo "== Toolchain"
if command -v xcodegen >/dev/null; then ok "xcodegen $(xcodegen --version 2>/dev/null | head -1)"; else bad "xcodegen missing"; fi
if command -v swift >/dev/null; then ok "swift $(swift --version 2>/dev/null | head -1)"; else bad "swift missing"; fi
if command -v xcodebuild >/dev/null; then ok "xcodebuild $(xcodebuild -version 2>/dev/null | head -1)"; else bad "xcodebuild missing"; fi
if command -v openssl >/dev/null; then ok "openssl present"; else bad "openssl missing"; fi

echo
echo "== Code signing"
if security find-identity -v -p codesigning 2>/dev/null | grep -F "Jarvis Dev" >/dev/null; then
  ok "identity 'Jarvis Dev' is trusted for code signing"
elif security find-identity -p codesigning 2>/dev/null | grep -F "Jarvis Dev" >/dev/null; then
  warn "identity 'Jarvis Dev' exists but is not trusted (CSSMERR_TP_NOT_TRUSTED)"
  warn "optional: Keychain Access → Jarvis Dev → Trust → Code Signing: Always Trust"
  warn "if a password dialog appears for codesign, click Always Allow — not Allow"
else
  warn "no 'Jarvis Dev' identity — run ./scripts/make-signing-cert.sh so TCC grants survive rebuilds"
fi

echo
echo "== Ollama"
if command -v ollama >/dev/null; then
  ok "ollama $(ollama --version 2>/dev/null | head -1)"
else
  bad "ollama not on PATH"
fi

if curl -fsS --max-time 2 http://127.0.0.1:11434/api/tags >/tmp/jarvis-ollama-tags.json 2>/dev/null; then
  ok "ollama daemon at localhost:11434"
  if python3 - "$ROOT" >/dev/null 2>&1 <<'PY'
import json,sys
data=json.load(open("/tmp/jarvis-ollama-tags.json"))
names=[m.get("name","") for m in data.get("models",[])]
sys.exit(0)
PY
  then
    if python3 - <<'PY'
import json,sys
data=json.load(open("/tmp/jarvis-ollama-tags.json"))
names=[m.get("name","") for m in data.get("models",[])]
need="glm-5.2:cloud"
ok=any(need in n or n.startswith("glm-5.2") for n in names)
print("\n".join(names))
sys.exit(0 if ok else 1)
PY
    then
      ok "model glm-5.2:cloud visible (or glm-5.2*)"
    else
      warn "glm-5.2:cloud not listed — run: ollama signin && ollama pull glm-5.2:cloud"
    fi
    if python3 - <<'PY'
import json,sys
data=json.load(open("/tmp/jarvis-ollama-tags.json"))
names=[m.get("name","") for m in data.get("models",[])]
sys.exit(0 if any("qwen2.5:0.5b" in n for n in names) else 1)
PY
    then
      ok "model qwen2.5:0.5b present (ghost-text hot path)"
    else
      warn "qwen2.5:0.5b missing — run: ollama pull qwen2.5:0.5b"
    fi
  fi
else
  bad "cannot reach http://127.0.0.1:11434 — start Ollama"
fi

echo
echo "== Harness CLIs"
if command -v claude >/dev/null; then
  ok "claude $(command -v claude)"
  if claude -p --help 2>/dev/null | grep -q "stream-json"; then
    ok "claude supports --output-format stream-json"
  else
    warn "claude -p help did not mention stream-json (parser stays tolerant)"
  fi
else
  bad "claude CLI not on PATH"
fi

if command -v codex >/dev/null; then
  ok "codex $(command -v codex)"
  if codex exec --help 2>/dev/null | grep -q -- "--json"; then
    ok "codex exec supports --json"
  else
    warn "codex exec help did not mention --json"
  fi
else
  bad "codex CLI not on PATH"
fi

echo
echo "== Desktop apps (optional GUI drivers)"
for spec in \
  "Claude Desktop|com.anthropic.claudefordesktop" \
  "Codex desktop|com.openai.codex" \
  "Cursor|com.todesktop.230313mzl4w4u92"
do
  IFS='|' read -r label bundle <<<"$spec"
  if lsappinfo find "bundleid=$bundle" >/dev/null 2>&1 || mdfind "kMDItemCFBundleIdentifier == '$bundle'" 2>/dev/null | grep -q .; then
    ok "$label ($bundle) installed"
  else
    warn "$label ($bundle) not found — GUI driver for it will be idle"
  fi
done

echo
echo "== TCC (best-effort; full grant check needs the running app)"
if [[ -d /Applications ]]; then
  warn "Accessibility / Screen Recording / Microphone / Speech / Input Monitoring: grant from Jarvis onboarding (System Settings → Privacy)"
fi

SPIKE="$ROOT/build/DerivedData/Build/Products/Debug/jarvis-ax-spike"
if [[ -x "$SPIKE" ]]; then
  echo
  echo "== AX spike"
  "$SPIKE" || warn "AX spike exited non-zero (Electron tree may need AXManualAccessibility + Accessibility grant)"
else
  warn "jarvis-ax-spike not built yet — run: make ax-spike"
fi

echo
echo "result: $PASS ok, $WARN warn, $FAIL fail"
if [[ "$FAIL" -gt 0 ]]; then exit 1; fi
exit 0
