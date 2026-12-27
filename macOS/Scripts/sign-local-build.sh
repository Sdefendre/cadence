#!/bin/zsh
# For local ad-hoc builds only. With no Team ID, Library Validation cannot
# establish that the embedded Swift frameworks share a developer with the host.
set -euo pipefail
app="${1:?Pass the path of the local Cadence.app}"
extension="$app/Contents/PlugIns/CadenceEffects.appex"
[[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "com.defendresolutions.cadence.native" ]]
for product in "$extension" "$app"; do
  codesign -dv --verbose=3 "$product" 2>&1 | grep '^Signature=adhoc$' >/dev/null || {
    echo 'This script is for ad-hoc Cadence builds only.' >&2
    exit 1
  }
done
folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
for product in "$extension" "$app"; do
  plist="$folder/entitlements.plist"
  codesign -d --entitlements :- "$product" > "$plist" 2>/dev/null
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.get-task-allow' "$plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.cs.disable-library-validation' "$plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$plist"
  codesign --force --sign - --options runtime --timestamp=none --entitlements "$plist" "$product"
done
codesign --verify --strict --deep --verbose "$app"
