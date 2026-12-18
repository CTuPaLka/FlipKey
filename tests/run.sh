#!/bin/bash
# Never install an app or publish the locally signed package from tests.
set -euo pipefail
cd "$(dirname "$0")/.."
sources=(./*.swift Sources/FlipKeyCore/*.swift)
for file in "${sources[@]}" tests/Checks/*.swift tests/FlipKeyCoreTests/*.swift; do
  if (( $(awk 'END { print NR }' "$file") > 200 )); then
    echo "$file exceeds 200 lines" >&2
    exit 1
  fi
done
if grep -nE 'NSPasteboard|UIPasteboard|pasteboardItems|clearContents[(]|pb(copy|paste)|kVK_ANSI_V|[.]post[(]' "${sources[@]}"; then
  echo 'Unexpected clipboard or synthetic paste path' >&2
  exit 1
fi
# Only the two PID-targeted events of the verified Unicode input route are allowed.
[[ $(grep -hE '[.]postToPid[(]' "${sources[@]}" | sed 's/^[[:space:]]*//') == $'down.postToPid(pid)\nup.postToPid(pid)' ]]
# Secure Input is advisory. The editor still rejects password fields.
if grep -n 'IsSecureEventInputEnabled' Editor.swift EditOperation.swift EditPlan.swift || grep -n 'if .*IsSecureEventInputEnabled' "${sources[@]}"; then
  echo 'Unexpected global Secure Input gate' >&2
  exit 1
fi
grep -q 'kAXSecureTextFieldSubrole' Editor.swift
if [[ ${CI:-} == true ]] || xcrun --find xctest >/dev/null 2>&1; then
  swift test
else
  echo "XCTest unavailable. Running standalone checks."
fi
./build.sh --check
