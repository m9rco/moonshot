#!/usr/bin/env bash
# Build unsigned Release IPA for Moonshot and publish it to the private
# self-hosted SideStore source while preserving existing Redlander/TmuxLink apps.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="${SIDESTORE_CONFIG:-$HOME/.config/redlander/sidestore-source.json}"

STAGE_DIR=""
NOTES=""
BUILD_RUST=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --stage-dir) STAGE_DIR="$2"; shift 2 ;;
    --notes) NOTES="$2"; shift 2 ;;
    --build-rust) BUILD_RUST=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "Missing SideStore source config: $CONFIG_FILE" >&2
  exit 1
fi

read_cfg() {
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2], ""))' "$CONFIG_FILE" "$1"
}

BASE_URL="$(read_cfg base_url)"
TOKEN="$(read_cfg token)"
SSH_HOST="$(read_cfg ssh_host)"
SSH_KEY="$(read_cfg ssh_key)"
REMOTE_DIR="$(read_cfg remote_dir)"
SOURCE_NAME="$(read_cfg source_name)"
SOURCE_ID="$(read_cfg source_identifier)"
SOURCE_URL="${BASE_URL%/}/sidestore/${TOKEN}"

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)
[[ -n "$SSH_KEY" ]] && SSH_OPTS+=(-i "$SSH_KEY")

CLEANUP_STAGE=0
if [[ -z "$STAGE_DIR" ]]; then
  STAGE_DIR="$(mktemp -d /tmp/moonshot-sidestore.XXXXXX)"
  CLEANUP_STAGE=1
fi
trap 'if [[ $CLEANUP_STAGE -eq 1 ]]; then rm -rf "$STAGE_DIR"; fi' EXIT
mkdir -p "$STAGE_DIR/out"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [[ $BUILD_RUST -eq 1 || ! -f "$REPO_ROOT/target/aarch64-apple-ios/release/libbluelander_mobile.a" ]]; then
  echo "==> Building libbluelander_mobile.a (aarch64-apple-ios)..."
  (cd "$REPO_ROOT" && IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build --locked -p bluelander-mobile --release --target aarch64-apple-ios)
fi

(cd "$REPO_ROOT/ios" && xcodegen generate)

echo "==> Building Moonshot (Release, unsigned for SideStore)..."
xcodebuild \
  -project "$REPO_ROOT/ios/Moonshot.xcodeproj" \
  -scheme Moonshot \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$STAGE_DIR/derived-moonshot" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build | tail -n 12

APP_PATH="$STAGE_DIR/derived-moonshot/Build/Products/Release-iphoneos/Moonshot.app"
VER="$(plutil -extract CFBundleShortVersionString raw "$APP_PATH/Info.plist")"
WORK="$STAGE_DIR/pkg-moonshot"
rm -rf "$WORK"
mkdir -p "$WORK/Payload"
ditto "$APP_PATH" "$WORK/Payload/Moonshot.app"
rm -rf "$WORK/Payload/Moonshot.app/_CodeSignature" \
       "$WORK/Payload/Moonshot.app/embedded.mobileprovision" \
       "$WORK/Payload/Moonshot.app/PlugIns"
MOONSHOT_IPA="$STAGE_DIR/out/Moonshot-${VER}.ipa"
rm -f "$MOONSHOT_IPA"
(cd "$WORK" && zip -qry "$MOONSHOT_IPA" Payload)
echo "    Built: $MOONSHOT_IPA ($(stat -f%z "$MOONSHOT_IPA") bytes)"

EXISTING_JSON="$STAGE_DIR/existing-apps.json"
ssh "${SSH_OPTS[@]}" "$SSH_HOST" "cat '$REMOTE_DIR/apps.json' 2>/dev/null || true" > "$EXISTING_JSON" || true

OUT_JSON="$STAGE_DIR/out/apps.json"
python3 - "$OUT_JSON" "$EXISTING_JSON" "$SOURCE_URL" "${SOURCE_NAME:-Marco Private Source}" "${SOURCE_ID:-dev.redlander.sidestore.source}" "$MOONSHOT_IPA" "$NOTES" <<'PY'
import datetime as dt, hashlib, json, os, plistlib, sys, zipfile

out_json, existing_json, source_url, source_name, source_id, ipa_path, notes = sys.argv[1:]
existing = {}
if os.path.exists(existing_json) and os.path.getsize(existing_json) > 0:
    try:
        parsed = json.loads(open(existing_json).read())
        for app in parsed.get("apps", []):
            existing[app["bundleIdentifier"]] = app
    except Exception:
        pass

size = os.path.getsize(ipa_path)
sha256 = hashlib.sha256(open(ipa_path, "rb").read()).hexdigest()
with zipfile.ZipFile(ipa_path, "r") as zf:
    info_name = [n for n in zf.namelist() if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2][0]
    info = plistlib.loads(zf.read(info_name))

bid = info["CFBundleIdentifier"]
ver = str(info.get("CFBundleShortVersionString", "0.1.0"))
build = str(info.get("CFBundleVersion", "1"))
min_os = str(info.get("MinimumOSVersion", "17.0"))
local_net = str(info.get("NSLocalNetworkUsageDescription", ""))
filename = os.path.basename(ipa_path)
today = dt.date.today().isoformat()
dl_url = f"{source_url}/{filename}"
ver_desc = notes or f"Moonshot {ver} (Build {build}) — Unified Redlander + Bluelander control plane."

new_ver = {
    "version": ver,
    "buildVersion": build,
    "date": today,
    "localizedDescription": ver_desc,
    "downloadURL": dl_url,
    "size": size,
    "minOSVersion": min_os,
    "sha256": sha256,
}
prev_versions = []
if bid in existing:
    for v in existing[bid].get("versions", []):
        if not (v.get("version") == ver and str(v.get("buildVersion", "")) == build):
            prev_versions.append(v)

privacy = {}
if local_net:
    privacy["NSLocalNetworkUsageDescription"] = local_net

existing[bid] = {
    "name": "Moonshot",
    "bundleIdentifier": bid,
    "developerName": "Marco",
    "subtitle": "Unified multi-Lander hub (Redlander AI Agents + Bluelander tmux)",
    "localizedDescription": "Project Wanderer (流浪计划) — Unified encrypted mobile control center combining Redlander (AI coding agents) and Bluelander (Ocean-Blue tmux terminal) with extensible multi-color Lander plugins.",
    "iconURL": f"{source_url}/moonshot-icon.png",
    "tintColor": "0EA5E9",
    "beta": False,
    "version": ver,
    "versionDate": today,
    "versionDescription": ver_desc,
    "downloadURL": dl_url,
    "size": size,
    "versions": [new_ver] + prev_versions[:4],
    "appPermissions": {"entitlements": [], "privacy": privacy},
}

ordered = []
for key in ("dev.moonshot.mobile", "dev.redlander.mobile", "dev.tmuxlink.mobile"):
    if key in existing:
        ordered.append(existing.pop(key))
ordered.extend(existing.values())

source_doc = {
    "name": source_name,
    "identifier": source_id,
    "subtitle": "Self-hosted private builds for Moonshot, Redlander & Tmux Link",
    "sourceURL": f"{source_url}/apps.json",
    "iconURL": f"{source_url}/moonshot-icon.png",
    "tintColor": "0EA5E9",
    "apps": ordered,
    "news": [],
}
with open(out_json, "w") as f:
    json.dump(source_doc, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY

ICON="$REPO_ROOT/ios/Moonshot/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
cp "$ICON" "$STAGE_DIR/out/moonshot-icon.png"

echo "==> Uploading Moonshot artifacts to $SSH_HOST:$REMOTE_DIR ..."
scp "${SSH_OPTS[@]}" "$OUT_JSON" "$MOONSHOT_IPA" "$STAGE_DIR/out/moonshot-icon.png" "$SSH_HOST:$REMOTE_DIR/"
ssh "${SSH_OPTS[@]}" "$SSH_HOST" "chmod 0644 '$REMOTE_DIR'/*"
echo "==> Published Moonshot to SideStore Source: ${SOURCE_URL}/apps.json"
