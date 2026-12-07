#!/usr/bin/env bash
# Keeps PaperVoice installed on your iPhone over Wi-Fi with a free Apple ID.
#
# Apps signed by a free (Personal Team) account stop opening 7 days after their provisioning
# profile was made. This script runs every few hours from a LaunchAgent and reinstalls the app
# when the profile is close to expiring, or when new commits land on the deploy branch. It builds
# from its own clean clone, so your working copy is never touched.
#
#   make auto-deploy-install     # DEVELOPMENT_TEAM=XXXXXXXXXX make auto-deploy-install
#   make auto-deploy-now         # deploy once, right now
#   make auto-deploy-uninstall
#   ./App/scripts/auto-deploy.sh --status
#
# The phone must have been paired with this Mac once over USB (Xcode > Window > Devices),
# be on the same Wi-Fi network, and be unlocked when the install runs. If it is not reachable,
# the run is skipped and retried at the next interval.
set -euo pipefail

LABEL="local.papervoice.autodeploy"
STATE_DIR="$HOME/Library/Application Support/PaperVoice/auto-deploy"
CONFIG="$STATE_DIR/config"
STATE="$STATE_DIR/state"
LOG="$STATE_DIR/auto-deploy.log"
CLONE="$STATE_DIR/src"
LOCK_DIR="$STATE_DIR/lock"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

INTERVAL_HOURS="${INTERVAL_HOURS:-6}"   # how often launchd wakes the script
RENEW_HOURS="${RENEW_HOURS:-48}"        # renew when the profile has less than this left

mkdir -p "$STATE_DIR"

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG" >&2; }
notify() { osascript -e "display notification \"$2\" with title \"PaperVoice\" subtitle \"$1\"" >/dev/null 2>&1 || true; }

# Profiles Xcode keeps for this app: "<path>|<expiry epoch>" per line.
profiles_for_app() {
  local app_id="$DEVELOPMENT_TEAM.$BUNDLE_ID" dir f tmp
  tmp="$(mktemp)"
  for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" \
             "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    [[ -d "$dir" ]] || continue
    for f in "$dir"/*.mobileprovision; do
      [[ -e "$f" ]] || continue
      security cms -D -i "$f" >"$tmp" 2>/dev/null || continue
      if [[ "$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$tmp" 2>/dev/null)" == "$app_id" ]]; then
        local exp
        exp="$(plutil -extract ExpirationDate raw -o - "$tmp" 2>/dev/null)"   # 2026-12-13T08:40:17Z
        printf '%s|%s\n' "$f" "$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$exp" +%s 2>/dev/null || echo 0)"
      fi
    done
  done
  rm -f "$tmp"
}

# Every paired physical iPhone/iPad devicectl can reach (USB or Wi-Fi), one "<id>|<name>|<transport>" per line.
reachable_devices() {
  local json
  json="$(mktemp)"
  xcrun devicectl list devices --json-output "$json" >/dev/null 2>&1 || { rm -f "$json"; return 1; }
  python3 - "$json" "${DEVICE_ID:-}" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1])).get("result", {}).get("devices", [])
want = sys.argv[2]
found = False
for d in devices:
    hw, conn, props = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    # "reality" is missing while a device is locked or Developer Mode is off; only skip simulators.
    if hw.get("reality") == "simulated" or hw.get("platform") not in ("iOS", "iPadOS"):
        continue
    if conn.get("pairingState") != "paired":
        continue
    if want and want not in (d.get("identifier"), hw.get("udid"), props.get("name")):
        continue
    # devicectl lists devices it saw recently even when they are gone; "transportType" is set only
    # while the device is actually reachable.
    transport = conn.get("transportType")
    if not transport:
        continue
    print(f'{d.get("identifier")}|{props.get("name", "iPhone")}|{transport}')
    found = True
sys.exit(0 if found else 1)
PY
  local rc=$?
  rm -f "$json"
  return $rc
}

install_agent() {
  : "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM (Xcode > Settings > Accounts > your team ID), e.g. DEVELOPMENT_TEAM=ABCDE12345 make auto-deploy-install}"
  local repo_url branch
  repo_url="${REPO_URL:-$(git -C "$REPO_DIR" remote get-url origin)}"
  branch="${BRANCH:-main}"
  cat >"$CONFIG" <<EOF
DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM
REPO_URL=$repo_url
BRANCH=$branch
DEVICE_ID=${DEVICE_ID:-}
EOF
  mkdir -p "$(dirname "$PLIST")"
  cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$SCRIPT_PATH</string><string>--run</string></array>
  <key>StartInterval</key><integer>$((INTERVAL_HOURS * 3600))</integer>
  <key>RunAtLoad</key><true/>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>StandardOutPath</key><string>$STATE_DIR/launchd.out</string>
  <key>StandardErrorPath</key><string>$STATE_DIR/launchd.out</string>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  log "installed LaunchAgent $LABEL: checks every ${INTERVAL_HOURS}h, deploys $branch of $repo_url"
  echo "Installed. Logs: $LOG"
}

uninstall_agent() {
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  rm -f "$PLIST"
  log "uninstalled LaunchAgent $LABEL (clone and logs kept in $STATE_DIR)"
  echo "Uninstalled."
}

show_status() {
  [[ -f "$CONFIG" ]] && cat "$CONFIG" || echo "not configured"
  launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 && echo "agent: loaded" || echo "agent: not loaded"
  for f in "$STATE_DIR"/state-*; do [[ -f "$f" ]] && { echo "--- ${f##*/state-}"; cat "$f"; }; done
  if [[ -f "$CONFIG" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG"; BUNDLE_ID="${BUNDLE_ID:-local.papervoice.$DEVELOPMENT_TEAM}"
    profiles_for_app | while IFS='|' read -r f exp; do echo "profile expires: $(date -r "$exp" '+%Y-%m-%d %H:%M')"; done
  fi
  echo "--- last log lines"; tail -5 "$LOG" 2>/dev/null || true
}

# Brings the build clone to the tip of $BRANCH (once per run).
update_clone() {
  [[ -n "${CLONE_READY:-}" ]] && return 0
  if [[ ! -d "$CLONE/.git" ]]; then
    git clone --quiet --branch "$BRANCH" "$REPO_URL" "$CLONE"
  fi
  git -C "$CLONE" fetch --quiet origin "$BRANCH"
  git -C "$CLONE" reset --quiet --hard "origin/$BRANCH"
  git -C "$CLONE" clean -qfdx -e App/.build -e App/.build-mac
  CLONE_READY=1
}

# The Mac app (Apple Silicon only) is ad-hoc signed and never expires, so it is rebuilt only for new
# commits. While PaperVoice is open on this Mac the install waits for the next run instead of quitting it.
deploy_mac() {
  local force="$1" mac_state="$STATE_DIR/state-mac" last="" head
  [[ "${MAC_DEPLOY:-1}" == 1 && "$(uname -m)" == arm64 ]] || return 0
  [[ -f "$mac_state" ]] && last="$(sed -n 's/^commit=//p' "$mac_state")"
  if [[ "$force" != 1 && -d /Applications/PaperVoice.app && -n "$last" ]] \
     && [[ -z "$remote_head" || "$remote_head" == "$last" ]]; then
    return 0
  fi
  if pgrep -f "/Applications/PaperVoice.app/" >/dev/null; then
    log "PaperVoice is open on this Mac; installing ${remote_head:0:7} on a later run"
    return 0
  fi
  update_clone
  head="$(git -C "$CLONE" rev-parse HEAD)"
  log "building ${head:0:7} for this Mac"
  if DERIVED_DATA="$STATE_DIR/mac-build" "$CLONE/App/scripts/build-mac.sh" --install >>"$LOG" 2>&1; then
    printf 'commit=%s\ndeployed=%s\n' "$head" "$(date '+%Y-%m-%d %H:%M')" >"$mac_state"
    log "installed ${head:0:7} on this Mac"
    notify "Updated on this Mac" "Build ${head:0:7} is in Applications."
  else
    log "Mac build failed; see $LOG"
    notify "Mac build failed" "See the auto-deploy log."
  fi
}

run_deploy() {
  local force="$1"
  [[ -f "$CONFIG" ]] || { echo "Run make auto-deploy-install first." >&2; exit 1; }
  # shellcheck disable=SC1090
  source "$CONFIG"
  BUNDLE_ID="${BUNDLE_ID:-local.papervoice.$DEVELOPMENT_TEAM}"
  export DEVELOPMENT_TEAM BUNDLE_ID DEVICE_ID

  # One run at a time (macOS has no flock): mkdir is atomic. A lock older than 2 h is stale.
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    if [[ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +120 2>/dev/null)" ]]; then rm -rf "$LOCK_DIR"; mkdir "$LOCK_DIR"
    else log "another run is active, skipping"; exit 0; fi
  fi
  trap 'rm -rf "$LOCK_DIR"' EXIT   # global: a local would be gone by the time the EXIT trap runs

  local now soonest="" renew_reason=""
  now="$(date +%s)"
  while IFS='|' read -r f exp; do
    [[ -z "$soonest" || "$exp" -gt "$soonest" ]] && soonest="$exp"
  done < <(profiles_for_app)
  if [[ -z "$soonest" ]]; then renew_reason="no profile yet"
  elif (( soonest - now < RENEW_HOURS * 3600 )); then renew_reason="profile expires $(date -r "$soonest" '+%a %d %b %H:%M')"
  fi

  local remote_head
  remote_head="$(git ls-remote "$REPO_URL" "refs/heads/$BRANCH" 2>/dev/null | cut -f1)"

  deploy_mac "$force" || true

  local devices
  if ! devices="$(reachable_devices)"; then
    log "no paired iPhone or iPad is reachable over Wi-Fi or USB; checking again in ${INTERVAL_HOURS}h"
    exit 0
  fi

  # Decide per device: each one keeps its own state file, so a device that was away gets the build later.
  local plan=() dev_id dev_name transport dev_state last_head reason
  while IFS='|' read -r dev_id dev_name transport; do
    dev_state="$STATE_DIR/state-$dev_id"
    last_head=""; [[ -f "$dev_state" ]] && last_head="$(sed -n 's/^commit=//p' "$dev_state")"
    if [[ "$force" == 1 ]]; then reason="forced"
    elif [[ -n "$renew_reason" ]]; then reason="$renew_reason"
    elif [[ -z "$last_head" ]]; then reason="first deploy to this device"
    elif [[ -n "$remote_head" && "$remote_head" != "$last_head" ]]; then reason="new commit ${remote_head:0:7}"
    else
      log "nothing to do for $dev_name: profile valid until $(date -r "$soonest" '+%a %d %b %H:%M'), $BRANCH at ${last_head:0:7}"
      continue
    fi
    plan+=("$dev_id|$dev_name|$transport|$reason")
  done <<<"$devices"
  (( ${#plan[@]} )) || exit 0

  # Renewing: drop the old profile once so Xcode asks Apple for a fresh 7-day one.
  if [[ -n "$renew_reason" || "$force" == 1 ]]; then
    profiles_for_app | while IFS='|' read -r f exp; do rm -f "$f"; done
  fi

  update_clone

  local entry head expiry failed=0
  head="$(git -C "$CLONE" rev-parse HEAD)"
  for entry in "${plan[@]}"; do
    IFS='|' read -r dev_id dev_name transport reason <<<"$entry"
    log "deploying ($reason) to $dev_name over $transport"
    if DEVICE_ID="$dev_id" CONFIGURATION=Release "$CLONE/App/scripts/deploy-device.sh" >>"$LOG" 2>&1; then
      expiry=""
      while IFS='|' read -r f exp; do expiry="$exp"; done < <(profiles_for_app)
      printf 'commit=%s\ndeployed=%s\ndevice=%s\nprofile_expires=%s\n' "$head" "$(date '+%Y-%m-%d %H:%M')" \
        "$dev_name" "$([[ -n "$expiry" ]] && date -r "$expiry" '+%Y-%m-%d %H:%M')" >"$STATE_DIR/state-$dev_id"
      log "installed ${head:0:7} on $dev_name"
      notify "Updated on $dev_name" "Build ${head:0:7} installed over $transport."
    else
      failed=1
      log "deploy to $dev_name failed (is it unlocked?); see $LOG, retrying in ${INTERVAL_HOURS}h"
      notify "Install failed" "Unlock $dev_name; PaperVoice retries in ${INTERVAL_HOURS} hours."
    fi
  done
  return $failed
}

case "${1:---run}" in
  --install) install_agent ;;
  --uninstall) uninstall_agent ;;
  --status) show_status ;;
  --force) run_deploy 1 ;;
  --run) run_deploy 0 ;;
  *) echo "usage: $0 [--install|--uninstall|--status|--force|--run]" >&2; exit 2 ;;
esac
