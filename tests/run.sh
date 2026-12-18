#!/bin/bash
# Never install an app or publish the locally signed package from tests.
set -euo pipefail
cd "$(dirname "$0")/.."
sources=(./*.swift Sources/FlipKeyCore/*.swift)
if grep -nE 'NSPasteboard|UIPasteboard|pasteboardItems|clearContents[(]|pb(copy|paste)|kVK_ANSI_V|[.]post(ToPid)?[(]' "${sources[@]}"; then
  echo 'Unexpected clipboard or synthetic paste path' >&2
  exit 1
fi
# Secure Input is advisory. The editor still rejects password fields.
if grep -n 'IsSecureEventInputEnabled' Editor.swift || grep -n 'if .*IsSecureEventInputEnabled' main.swift; then
  echo 'Unexpected global Secure Input gate' >&2
  exit 1
fi
grep -q 'kAXSecureTextFieldSubrole' Editor.swift
if [[ ${CI:-} == true ]] || xcrun --find xctest >/dev/null 2>&1; then
  swift test
else
  echo "XCTest unavailable. Running built-in tests only."
fi
./build.sh --check
