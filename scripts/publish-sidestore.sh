#!/usr/bin/env bash
# Build unsigned Release IPA for Moonshot and publish it to the private
# self-hosted SideStore source while preserving existing Redlander/TmuxLink apps.
set -euo pipefail
umask 077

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
[[ "$REMOTE_DIR" =~ ^/[a-zA-Z0-9_./-]+$ && "$REMOTE_DIR" != *..* ]] || {
  echo "Invalid private source directory" >&2; exit 1
}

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
BUILD="$(plutil -extract CFBundleVersion raw "$APP_PATH/Info.plist")"
[[ "$VER" =~ ^[a-zA-Z0-9.+-]+$ && "$BUILD" =~ ^[0-9.]+$ ]] || {
  echo "Invalid release version or build number" >&2; exit 1
}
MOONSHOT_IPA="$STAGE_DIR/out/Moonshot-${VER}-${BUILD}.ipa"
"$SCRIPT_DIR/package-ios.sh" "$APP_PATH" "$MOONSHOT_IPA"

EXISTING_JSON="$STAGE_DIR/existing-apps.json"
# A failed read must never replace the shared catalog with a Moonshot-only one.
# shellcheck disable=SC2029 # REMOTE_DIR is validated above.
ssh "${SSH_OPTS[@]}" "$SSH_HOST" "cat '$REMOTE_DIR/apps.json'" > "$EXISTING_JSON"

OUT_JSON="$STAGE_DIR/out/apps.json"
ICON="$REPO_ROOT/ios/Moonshot/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
ICON_FILE="$(python3 - "$OUT_JSON" "$EXISTING_JSON" "$SOURCE_URL" "${SOURCE_NAME:-Marco Private Source}" "${SOURCE_ID:-dev.redlander.sidestore.source}" "$MOONSHOT_IPA" "$NOTES" "$ICON" <<'PY'
import datetime as dt, hashlib, json, os, plistlib, sys, zipfile
from pathlib import Path

out_json, existing_json, source_url, source_name, source_id, ipa_path, notes, icon_path = sys.argv[1:]
parsed = json.loads(Path(existing_json).read_text())
existing = {app["bundleIdentifier"]: app for app in parsed["apps"]}
if len(existing) != len(parsed["apps"]):
    raise ValueError("Duplicate application identifier in existing source")

size = os.path.getsize(ipa_path)
sha256 = hashlib.sha256(Path(ipa_path).read_bytes()).hexdigest()
icon = Path(icon_path).read_bytes()
icon_name = f"moonshot-icon-{hashlib.sha256(icon).hexdigest()[:16]}.png"
icon_url = f"{source_url}/{icon_name}"
with zipfile.ZipFile(ipa_path, "r") as zf:
    info_name = [n for n in zf.namelist() if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2][0]
    info = plistlib.loads(zf.read(info_name))

bid = info["CFBundleIdentifier"]
if bid != "dev.moonshot.mobile":
    raise ValueError("Unexpected Moonshot bundle identifier")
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

previous = existing.get(bid, {})
existing[bid] = {
    **previous,
    "name": "Moonshot",
    "bundleIdentifier": bid,
    "developerName": "Marco",
    "subtitle": "Unified multi-Lander hub (Redlander AI Agents + Bluelander tmux)",
    "localizedDescription": "Project Wanderer (流浪计划) — Unified encrypted mobile control center combining Redlander (AI coding agents) and Bluelander (Ocean-Blue tmux terminal) with extensible multi-color Lander plugins.",
    "iconURL": icon_url,
    "tintColor": "0EA5E9",
    "beta": False,
    "version": ver,
    "versionDate": today,
    "versionDescription": ver_desc,
    "downloadURL": dl_url,
    "size": size,
    "versions": [new_ver] + prev_versions,
    "appPermissions": {"entitlements": [], "privacy": privacy},
}
if "buildVersion" in previous:
    existing[bid]["buildVersion"] = build
if "sha256" in previous:
    existing[bid]["sha256"] = sha256

ordered = []
for key in ("dev.moonshot.mobile", "dev.redlander.mobile", "dev.tmuxlink.mobile"):
    if key in existing:
        ordered.append(existing.pop(key))
ordered.extend(existing.values())

source_doc = {
    "name": source_name,
    "identifier": source_id,
    "subtitle": "Self-hosted private builds for Moonshot, Redlander & Tmux Link",
    "tintColor": "0EA5E9",
    "news": [],
    **parsed,
    "sourceURL": f"{source_url}/apps.json",
    "iconURL": icon_url,
    "apps": ordered,
}
Path(out_json).with_name(icon_name).write_bytes(icon)
with open(out_json, "w") as f:
    json.dump(source_doc, f, indent=2, ensure_ascii=False)
    f.write("\n")
print(icon_name)
PY
)"

# Publish the manifest last so SideStore cannot cache a missing icon or IPA.
echo "==> Uploading Moonshot artifacts to the private source ..."
UPLOAD=".moonshot-$(uuidgen)"
PRIOR_SHA="$(shasum -a 256 "$EXISTING_JSON" | cut -d' ' -f1)"
mkdir -m 700 "$STAGE_DIR/$UPLOAD"
cp "$MOONSHOT_IPA" "$STAGE_DIR/out/$ICON_FILE" "$OUT_JSON" "$STAGE_DIR/$UPLOAD/"
scp "${SSH_OPTS[@]}" -r "$STAGE_DIR/$UPLOAD" "$SSH_HOST:$REMOTE_DIR/"
# shellcheck disable=SC2029 # Only pass validated paths and generated identifiers.
ssh "${SSH_OPTS[@]}" "$SSH_HOST" "cd '$REMOTE_DIR' && python3 - '$UPLOAD' '$PRIOR_SHA'" <<'PY'
import fcntl, hashlib, json, os, shutil, sys
from pathlib import Path

stage, prior = Path(sys.argv[1]), sys.argv[2]
index = Path("apps.json")
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

try:
    manifest = stage / index
    doc = json.loads(manifest.read_bytes())
    latest = next(a for a in doc["apps"] if a["bundleIdentifier"] == "dev.moonshot.mobile")["versions"][0]
    ipa = Path(latest["downloadURL"]).name
    icon = Path(doc["iconURL"]).name
    if digest(stage / ipa) != latest["sha256"] or icon != f"moonshot-icon-{digest(stage / icon)[:16]}.png":
        raise SystemExit("Uploaded files do not match the manifest")
    with index.open("rb") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        if digest(index) != prior:
            raise SystemExit("Private source changed during upload. Retry with the new catalog.")
        for name in (ipa, icon):
            if Path(name).exists() and digest(Path(name)) != digest(stage / name):
                raise SystemExit("Artifact already published with different contents. Increment the build.")
        for name in (ipa, icon, index):
            (stage / name).chmod(0o644)
            os.replace(stage / name, name)
finally:
    shutil.rmtree(stage)
PY
echo "==> Published Moonshot $VER ($BUILD) to the private SideStore source."
