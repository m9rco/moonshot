#!/usr/bin/env bash
# Package an unsigned iPhone Release build locally. No SideStore config or network required.
set -euo pipefail

fail() { echo "$*" >&2; exit 1; }
[[ $# -eq 2 && "$2" == *.ipa ]] || fail "Usage: $0 /path/to/Moonshot.app /path/to/output.ipa"
mkdir -p "$(dirname "$2")"
work="$(mktemp -d "$(dirname "$2")/.moonshot-ipa.XXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/Payload/Moonshot.app"
widget="$app/PlugIns/MoonshotStatusWidget.appex"
mkdir "$work/Payload"
ditto "$1" "$app"

check_key() {
  local value
  value="$(plutil -extract "$2" raw "$1/Info.plist")"
  [[ "$value" == "$3" ]] || fail "$(basename "$1"): expected $2 = $3, got $value"
}

[[ -d "$widget" ]] || fail "Missing embedded MoonshotStatusWidget.appex"
check_key "$app" NSSupportsLiveActivities true
check_key "$widget" NSExtension.NSExtensionPointIdentifier com.apple.widgetkit-extension
check_key "$widget" CFBundleIdentifier "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist").status"
for key in CFBundleShortVersionString CFBundleVersion; do
  check_key "$widget" "$key" "$(plutil -extract "$key" raw "$app/Info.plist")"
done
for bundle in "$app" "$widget"; do
  check_key "$bundle" CFBundleSupportedPlatforms.0 iPhoneOS
  exe="$(plutil -extract CFBundleExecutable raw "$bundle/Info.plist")"
  [[ -x "$bundle/$exe" ]] || fail "Missing executable: $exe"
  xcrun lipo "$bundle/$exe" -verify_arch arm64
  if codesign --display "$bundle/$exe" 2>/dev/null; then
    fail "$exe already signed. Build with CODE_SIGNING_ALLOWED=NO."
  fi
done

(cd "$work" && zip -qry Moonshot.ipa Payload -x '*/_CodeSignature/*' '*/embedded.mobileprovision')
ipa="$work/Moonshot.ipa"
unzip -tq "$ipa"
unzip -Z1 "$ipa" > "$work/entries"
grep -Fxq 'Payload/Moonshot.app/PlugIns/MoonshotStatusWidget.appex/MoonshotStatusWidget' "$work/entries" ||
  fail "Missing widget executable in IPA"
if grep -E '/(_CodeSignature/|embedded.mobileprovision$)' "$work/entries"; then
  fail "Unexpected signing files in IPA"
fi
mv -f "$ipa" "$2"
echo "Built $2 with MoonshotStatusWidget.appex"
