#!/bin/bash
# Run from a checkout without replacing FlipKey.app.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# P0: no clipboard snapshot, clear/restore or delayed paste shortcut.
if grep -nE 'NSPasteboard|UIPasteboard|pasteboardItems|clearContents[(]|pb(copy|paste)|kVK_ANSI_V|virtualKey:[[:space:]]*(9|0x09)[,)]' FlipKey.swift ||
   [[ $(grep -cE '[.]post(ToPid)?[(]' FlipKey.swift) != 1 ]] ||
   ! grep -qF 'event.postToPid(pid)' FlipKey.swift; then
  echo 'Unexpected clipboard or synthetic paste path' >&2
  exit 1
fi
swiftc -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$tmp/cache" FlipKey.swift -o "$tmp/FlipKey"
"$tmp/FlipKey" --test
"$tmp/FlipKey" --keys
