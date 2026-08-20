#!/usr/bin/env bash
# Re-sign Jarvis.app with the local "Jarvis Dev" identity.
# Xcode often falls back to ad-hoc because the cert is self-signed (CSSMERR_TP_NOT_TRUSTED).
# A stable signature keeps Keychain ACLs and TCC grants across rebuilds.
set -u

APP="${1:-}"
if [[ -z "$APP" || ! -e "$APP" ]]; then
  echo "codesign-jarvis: skip (missing app path: ${APP:-unset})" >&2
  exit 0
fi

if ! security find-identity -p codesigning 2>/dev/null | grep -F 'Jarvis Dev' >/dev/null; then
  echo "codesign-jarvis: no 'Jarvis Dev' identity; leaving existing signature" >&2
  exit 0
fi

if /usr/bin/codesign -dv "$APP" 2>&1 | grep -q 'Authority=Jarvis Dev'; then
  echo "codesign-jarvis: already signed with Jarvis Dev"
  exit 0
fi

if /usr/bin/codesign --force --sign "Jarvis Dev" --timestamp=none \
  --preserve-metadata=entitlements,flags,runtime \
  "$APP" 2>/tmp/jarvis-codesign.err
then
  echo "codesign-jarvis: signed with Jarvis Dev"
  exit 0
fi

echo "codesign-jarvis: failed to sign with Jarvis Dev" >&2
cat /tmp/jarvis-codesign.err >&2 || true
echo "If macOS asked for your Keychain password, click Always Allow (not Allow) for 'codesign' / 'Jarvis Dev'." >&2
exit 0
