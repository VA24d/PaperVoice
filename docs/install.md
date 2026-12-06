# Installing PaperVoice

PaperVoice is not on the App Store. There are three ways to get it onto an iPhone or iPad running iOS or iPadOS 26 or later, and none of them needs a paid Apple Developer account.

| Path | You need | Renewal every 7 days |
|---|---|---|
| [SideStore or AltStore](#1-sidestore-or-altstore-no-mac-needed) | An iPhone and an Apple ID | SideStore refreshes on the phone over Wi-Fi |
| [Build with Xcode](#2-build-with-xcode-on-a-mac) | A Mac with Xcode and a USB cable once | Run `make device` again |
| [Auto-deploy over Wi-Fi](#3-auto-deploy-over-wi-fi) | The Mac from path 2, left on | A LaunchAgent on the Mac does it |

Apple signs apps from a free account for 7 days. After that the app stops opening until it is signed again. Your papers, books, progress and settings stay on the device either way.

## 1. SideStore or AltStore (no Mac needed)

Each [GitHub release](https://github.com/VA24d/PaperVoice/releases) has an unsigned `PaperVoice.ipa` and a source file for SideStore and AltStore. They sign the app with your own Apple ID on the phone.

1. Install [SideStore](https://sidestore.io) (refreshes over Wi-Fi with no computer after setup) or [AltStore](https://altstore.io) (refreshes when AltServer on a computer is on the same Wi-Fi).
2. In SideStore or AltStore, open **Sources**, tap **+**, and add this URL:
   ```
   https://github.com/VA24d/PaperVoice/releases/latest/download/altstore-source.json
   ```
3. Open the PaperVoice source and tap **Get**. New releases show up as updates in the same place.

To install one build without the source, download `PaperVoice.ipa` from the release page in Safari, then open it in SideStore with **My Apps → +**.

## 2. Build with Xcode on a Mac

You need Xcode 26 or later, [Homebrew](https://brew.sh), and the device's USB cable for the first install.

1. Install XcodeGen:
   ```bash
   brew install xcodegen
   ```
2. In Xcode, open **Settings → Accounts**, click **+**, choose **Apple ID** and sign in. A team called "Personal Team" appears under your name.
3. Find your 10-character team ID:
   ```bash
   security find-identity -v -p codesigning
   ```
   The code in parentheses, for example `A1B2C3D4E5`, is the team ID.
4. Connect the iPhone by USB, unlock it and tap **Trust**. Turn on **Settings → Privacy & Security → Developer Mode** and restart when asked.
5. Build and install:
   ```bash
   DEVELOPMENT_TEAM=A1B2C3D4E5 make device
   ```
   Add `DEVICE_ID=<name or UDID>` when more than one device is connected, or `BUNDLE_ID=com.you.papervoice` to pick your own bundle ID. The default is `local.papervoice.<team ID>`.
6. The first launch shows "Untrusted Developer". Open **Settings → General → VPN & Device Management**, tap your Apple ID and tap **Trust**.

After the first USB install, Xcode can reach the phone over Wi-Fi whenever both are on the same network, so later `make device` runs work without the cable. Check with `xcrun devicectl list devices`: the phone should say `available (paired)`.

## 3. Auto-deploy over Wi-Fi

With path 2 working, the Mac can keep the app signed by itself:

```bash
DEVELOPMENT_TEAM=A1B2C3D4E5 make auto-deploy-install
```

This installs a LaunchAgent (`~/Library/LaunchAgents/local.papervoice.autodeploy.plist`) that wakes every 6 hours and runs `App/scripts/auto-deploy.sh`. Each run checks every paired iPhone and iPad it can reach, and reinstalls the app on a device when any of these is true:

- the provisioning profile expires within 48 hours. The script deletes the old profile first so Xcode fetches a new 7-day one;
- the `main` branch on GitHub has a commit that device does not have yet;
- the device has never had a deploy from this Mac (a new iPad, say). Plug it in by USB once so Xcode pairs it and registers it with your team.

Otherwise it logs "nothing to do" and exits. It builds from its own clone in `~/Library/Application Support/PaperVoice/auto-deploy/src`, so only commits pushed to `main` reach the phone; edits in your working copy stay off it until you push them.

The phone has to be on the same Wi-Fi network and unlocked while the install runs. If it is away or locked, the run is logged and retried at the next interval, and a macOS notification tells you to unlock it. With 48 hours of slack and a 6-hour interval, the app gets about eight chances to renew before it expires.

| Command | What it does |
|---|---|
| `make auto-deploy-now` | Deploy once, now, and renew the profile |
| `./App/scripts/auto-deploy.sh --status` | Settings, last deploy, profile expiry, recent log lines |
| `make auto-deploy-uninstall` | Remove the LaunchAgent (the clone and logs stay) |

Environment variables for `make auto-deploy-install`: `INTERVAL_HOURS` (default 6), `BRANCH` (default `main`), `REPO_URL` (default this checkout's `origin`), `DEVICE_ID`. `RENEW_HOURS` (default 48) is read at run time. The log is `~/Library/Application Support/PaperVoice/auto-deploy/auto-deploy.log`.

## Free Apple ID limits

- **3 apps.** A free account can have 3 sideloaded apps installed at once, and SideStore counts as one of them.
- **10 app IDs a week.** PaperVoice has no extensions, so it uses one.
- **No iCloud capability.** Free accounts can't sign iCloud entitlements, so PaperVoice syncs through a folder you pick in Files: **Settings → Choose Sync Folder**, then choose a folder in iCloud Drive on each device. Single papers can also be AirDropped as `.papervoice` files.

## Publishing a release

Push a version tag:

```bash
git tag v1.2.0 && git push origin v1.2.0
```

`.github/workflows/release.yml` builds an unsigned IPA on a macOS runner with `App/scripts/build-ipa.sh`, writes `altstore-source.json` with `App/scripts/altstore-source.py`, and attaches both to the release. The source URL above always points at the newest release. The workflow can also be started by hand from the Actions tab with a version number.

## Troubleshooting

- **"The bundle identifier cannot be registered to your development team".** Another Apple ID registered that ID. Pass `BUNDLE_ID=com.yourname.papervoice`.
- **"Developer Mode is disabled".** Turn it on in **Settings → Privacy & Security → Developer Mode**, restart, unlock.
- **"No iPhone or iPad found".** Unlock the phone, check it is on the same Wi-Fi or plugged in, and run `xcrun devicectl list devices`. A phone that has never been connected by USB to this Mac won't appear over Wi-Fi.
- **"Device is locked" during install.** Unlock the phone and run `make auto-deploy-now` or `make device` again.
- **App closes right after launch.** The profile is not trusted yet (**Settings → General → VPN & Device Management**) or it has expired; run `make auto-deploy-now`.
