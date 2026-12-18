#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bundle_id=local.flipkey.FlipKey
if [[ -f FlipKey.app/Contents/Info.plist ]]; then
  bundle_id=$(plutil -extract CFBundleIdentifier raw FlipKey.app/Contents/Info.plist)
fi
[[ "$bundle_id" =~ ^[a-zA-Z0-9.-]+$ ]] || exit 1
stage=$(mktemp -d ./.stage.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
a="$stage/FlipKey.app/Contents"
mkdir -p "$a/MacOS" .build/cache
swiftc -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/cache FlipKey.swift -o "$a/MacOS/FlipKey"
cat > "$a/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${bundle_id}</string>
<key>CFBundleExecutable</key><string>FlipKey</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>9</string>
<key>CFBundleShortVersionString</key><string>0.8.1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
# Use the existing local identity when available. Never silently fall back
# to ad-hoc signing when replacing a certificate-signed application.
identity="${FLIPKEY_SIGN_ID:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -p codesigning | awk -F '"' '$2 == "FlipKey Local Signing" {split($1,a," "); print a[2]; exit}')
fi
if [[ -z "$identity" || "$identity" == "-" ]]; then
  codesign --force --sign - "$stage/FlipKey.app"
else
  if ! [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "Expected a 40-character certificate fingerprint" >&2
    exit 1
  fi
  rule="identifier \"${bundle_id}\" and certificate leaf = H\"$identity\""
  codesign --force --sign "$identity" -r="designated => $rule" "$stage/FlipKey.app"
  codesign -v -R="$rule" "$stage/FlipKey.app"
fi
codesign --verify "$stage/FlipKey.app"
"$stage/FlipKey.app"/Contents/MacOS/FlipKey --test
"$stage/FlipKey.app"/Contents/MacOS/FlipKey --keys
if [[ -d FlipKey.app ]]; then
  if [[ -z "$identity" ]] && codesign -dr - FlipKey.app 2>&1 | grep 'certificate leaf' >/dev/null; then
    echo "Existing app is signed. Set FLIPKEY_SIGN_ID explicitly." >&2
    exit 1
  fi
  mv FlipKey.app "$stage/previous.app"
fi
if ! mv "$stage/FlipKey.app" FlipKey.app; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" FlipKey.app; fi
  exit 1
fi
