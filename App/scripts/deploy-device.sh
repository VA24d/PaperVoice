#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_DIR="$ROOT_DIR/App"
DERIVED_DATA="$APP_DIR/.build"
BUNDLE_ID="${BUNDLE_ID:-}"
CONFIGURATION="${CONFIGURATION:-Debug}"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is not installed. Run: brew install xcodegen" >&2
  exit 1
fi

if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  echo "error: DEVELOPMENT_TEAM is not set." >&2
  echo "Find your Team ID in Xcode -> Settings -> Accounts (or Keychain Access) and run:" >&2
  echo "  DEVELOPMENT_TEAM=YOURTEAMID $0" >&2
  exit 1
fi

# Free Personal Teams cannot reuse a bundle id registered by anyone else: make it unique per team.
BUNDLE_ID="${BUNDLE_ID:-local.papervoice.${DEVELOPMENT_TEAM:-app}}"

echo "==> Generating Xcode project..."
(cd "$APP_DIR" && xcodegen generate)

# Pick connected iOS/iPadOS device via devicectl if DEVICE_ID is not provided.
DEVICES_JSON="$(mktemp /tmp/papervoice-devices.XXXXXX.json)"
trap 'rm -f "$DEVICES_JSON"' EXIT

xcrun devicectl list devices --json-output "$DEVICES_JSON" >/dev/null

PY_BIN="$(command -v python || command -v python3)"
DEVICE_INFO="$("$PY_BIN" - "$DEVICES_JSON" "${DEVICE_ID:-}" <<'PY'
import json, sys

json_path = sys.argv[1]
requested = sys.argv[2].strip()

with open(json_path, "r", encoding="utf-8") as f:
    data = json.load(f)

devices = data.get("result", {}).get("devices", [])
candidates = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    props = d.get("deviceProperties", {})
    platform = hw.get("platform", "")
    if platform not in ("iOS", "iPadOS"):
        continue
    if hw.get("reality") == "simulated":
        continue
    dev_id = d.get("identifier", "")
    udid = hw.get("udid", "")
    name = props.get("name", "iOS Device")
    pairing = conn.get("pairingState", "")
    tunnel = conn.get("tunnelState", "")
    candidates.append({
        "identifier": dev_id,
        "udid": udid,
        "name": name,
        "paired": pairing == "paired",
        "connected": tunnel == "connected",
    })

if requested:
    for c in candidates:
        if requested in (c["identifier"], c["udid"], c["name"]):
            print(f"{c['identifier']}|{c['udid']}|{c['name']}")
            sys.exit(0)
    sys.exit(2)

paired = [c for c in candidates if c["paired"]]
connected = [c for c in paired if c["connected"]]
chosen = (connected or paired or candidates)
if not chosen:
    sys.exit(1)
c = chosen[0]
print(f"{c['identifier']}|{c['udid']}|{c['name']}")
PY
)" || {
  status=$?
  if [[ $status -eq 2 ]]; then
    echo "error: Requested DEVICE_ID '$DEVICE_ID' not found among connected iOS/iPadOS devices." >&2
  else
    echo "error: No iPhone or iPad found. Connect your device via USB, unlock it, and trust this Mac." >&2
  fi
  exit 1
}

IFS='|' read -r DEVICECTL_ID XCODE_UDID DEVICE_NAME <<<"$DEVICE_INFO"
echo "==> Target device: $DEVICE_NAME (UDID: $XCODE_UDID)"

echo "==> Building PaperVoice ($CONFIGURATION)..."
xcodebuild \
  -project "$APP_DIR/PaperVoice.xcodeproj" \
  -scheme PaperVoice \
  -destination "platform=iOS,id=$XCODE_UDID" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

APP_PATH="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/PaperVoice.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "error: Built app not found at $APP_PATH" >&2
  exit 1
fi

echo "==> Installing $APP_PATH onto $DEVICE_NAME..."
xcrun devicectl device install app --device "$DEVICECTL_ID" "$APP_PATH"

echo "==> Installed PaperVoice on $DEVICE_NAME."
echo "If this is your first install with a free Apple ID, trust your profile on the device:"
echo "  Settings -> General -> VPN & Device Management"
