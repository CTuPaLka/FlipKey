#!/bin/bash
# Local installation and disposable source verification only.
set -euo pipefail
cd "$(dirname "$0")"

die() { echo "$*" >&2; exit 1; }
[[ $# -le 1 ]] || die 'Usage: ./build.sh [--check]'
mode=${1:---install}
[[ "$mode" == --install || "$mode" == --check ]] || die 'Usage: ./build.sh [--check]'
version=${FLIPKEY_VERSION:-1.0.16}
build=${FLIPKEY_BUILD:-29}
[[ "$version" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || die 'Invalid version or build number'

bundle_id=local.flipkey.FlipKey
identity=${FLIPKEY_SIGN_ID:-}
existing=false
if [[ "$mode" == --check ]]; then
  identity=-
elif [[ -e FlipKey.app || -L FlipKey.app ]]; then
  [[ -d FlipKey.app && ! -L FlipKey.app ]] || die 'Expected a local app directory'
  existing=true
  codesign --verify --strict FlipKey.app
  bundle_id=$(plutil -extract CFBundleIdentifier raw FlipKey.app/Contents/Info.plist)
  [[ "$bundle_id" =~ ^[a-zA-Z0-9.-]+$ ]] || die 'Invalid installed bundle ID'
  if codesign -dv FlipKey.app 2>&1 | grep 'Signature=adhoc' >/dev/null; then
    identity=${identity:--}
  else
    # Existing FlipKey builds designate the exact leaf certificate.
    # Unknown requirements need an explicit identity and must still match.
    if [[ -z "$identity" ]]; then
      identity=$(codesign -dr - FlipKey.app 2>&1 | sed -nE 's/^designated => .*certificate leaf = H"([[:xdigit:]]{40})".*/\1/p')
    fi
    [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]] || die 'Cannot preserve signing certificate. Supply the existing FLIPKEY_SIGN_ID.'
    codesign -v -R="identifier \"$bundle_id\" and certificate leaf = H\"$identity\"" FlipKey.app
  fi
elif [[ -z "$identity" ]]; then
  identity=$(security find-identity -p codesigning | awk -F '"' '$2 == "FlipKey Local Signing" && !seen++ {split($1,a," "); print a[2]}')
  identity=${identity:--}
fi
[[ "$identity" == - || "$identity" =~ ^[[:xdigit:]]{40}$ ]] || die 'Expected a 40-character fingerprint or -'

stage=$(mktemp -d ./.stage.XXXXXXXX)
backup=
cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n "$backup" && -d "$backup/FlipKey.app" && ! -e FlipKey.app ]]; then
    mv "$backup/FlipKey.app" FlipKey.app || echo "Recover the previous version from $backup/FlipKey.app" >&2
  fi
  rm -rf "$stage"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

app="$stage/FlipKey.app"
a="$app/Contents"
mkdir -p "$a/MacOS" .build/cache
sources=(main.swift Sources/FlipKeyCore/*.swift)
for file in ./*.swift; do
  case "$file" in ./Package.swift|./main.swift) continue ;; esac
  sources+=("$file")
done
compiler=(swiftc -O -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/cache)
# Keep fixtures and simulated keystrokes out of the shipped executable.
"${compiler[@]}" -D SELF_CHECKS "${sources[@]}" tests/Checks/*.swift -o "$stage/checks"
"$stage/checks" --test
"$stage/checks" --keys
"${compiler[@]}" "${sources[@]}" -o "$a/MacOS/FlipKey"
cat > "$a/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${bundle_id}</string>
<key>CFBundleExecutable</key><string>FlipKey</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>${build}</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
plutil -lint "$a/Info.plist"
if [[ "$identity" == - ]]; then
  codesign --force --sign - "$app"
else
  rule="identifier \"$bundle_id\" and certificate leaf = H\"$identity\""
  codesign --force --sign "$identity" -r="designated => $rule" "$app"
  codesign -v -R="$rule" "$app"
fi
codesign --verify --strict "$app"
"$a/MacOS/FlipKey" --diagnose >/dev/null
if [[ "$mode" == --check ]]; then
  echo "Verified FlipKey $version ($build) in temporary staging."
  exit 0
fi

if "$existing"; then
  backup=$(mktemp -d .build/rollback.XXXXXXXX)
  echo "Previous build: $backup/FlipKey.app"
  mv FlipKey.app "$backup/FlipKey.app"
fi
[[ ! -e FlipKey.app ]] || die 'Destination changed during build'
mv "$app" FlipKey.app
echo "Local FlipKey $version ($build) installed in $PWD/FlipKey.app"
