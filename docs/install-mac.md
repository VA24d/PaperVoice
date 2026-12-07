# Installing PaperVoice on and from a Mac

PaperVoice also runs on the Mac. [The Mac app](#the-mac-app) is covered first. The rest of this guide is for installing the iPhone and iPad app from a Mac.

A shorter version of this guide is on the website: [papervoice-app.github.io/install](https://papervoice-app.github.io/install/).

For the phone, pick one option. 1 and 2 put an app store on the iPhone that renews PaperVoice for you. 3 builds the app from source, and 4 lets the Mac renew it over Wi-Fi.

| Option | You need | Renewal every 7 days |
|---|---|---|
| [1. SideStore](#1-sidestore) | The Mac once | SideStore renews on the iPhone over Wi-Fi |
| [2. AltStore](#2-altstore) | AltServer running on the Mac | AltServer renews when the Mac and iPhone share Wi-Fi |
| [3. Xcode](#3-build-it-yourself-with-xcode) | Xcode and a USB cable once | Run `make device` again |
| [4. Auto-deploy](#4-keep-it-signed-automatically-auto-deploy-over-wi-fi) | Option 3, and a Mac left on | A LaunchAgent on the Mac does it |

## 1. SideStore

1. On the iPhone, install **LocalDevVPN** from the App Store. SideStore uses it to sign apps on the phone.
2. On the Mac, download **iloader** from [iloader.app](https://iloader.app) or its [GitHub releases](https://github.com/nab138/iloader/releases). Those are its only official sources.
3. Connect the iPhone by USB, unlock it, and tap **Trust**.
4. In iloader, sign in with your Apple ID and install SideStore. iloader also writes the pairing file SideStore needs. The sign-in alert on the iPhone may name a "MacBook Pro": iloader identifies itself that way.
5. Open SideStore on the iPhone, go to **Sources**, tap **+**, and add:
   ```
   https://github.com/papervoice-app/PaperVoice/releases/latest/download/altstore-source.json
   ```
6. Open the PaperVoice source and tap **Get**.

SideStore renews its apps over Wi-Fi with no computer. If SideStore itself expires and won't open, run iloader again. An iOS update or reset can invalidate the pairing file; iloader writes a new one. Full guide: [docs.sidestore.io](https://docs.sidestore.io).

## 2. AltStore

1. Download AltServer for Mac from [altstore.io](https://altstore.io) and open it; it lives in the menu bar.
2. Connect the iPhone by USB, unlock it, and tap **Trust**. In Finder, select the iPhone and turn on **Show this iPhone when on Wi-Fi**.
3. In the AltServer menu, choose **Install AltStore → your iPhone** and sign in with your Apple ID.
4. On the iPhone, open AltStore → **Sources** → **+**, add the source URL from option 1, and tap **Get** on PaperVoice.

AltStore renews apps in the background when AltServer is running on a Mac on the same Wi-Fi. macOS already has the Apple components AltServer needs.

## 3. Build it yourself with Xcode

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

## 4. Keep it signed automatically (auto-deploy over Wi-Fi)

With option 3 working, the Mac can keep the app signed by itself:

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

## The Mac app

The Mac app is the iPhone and iPad app built for the Mac with Mac Catalyst. It runs on Apple Silicon Macs with macOS 26 or later; Intel Macs are not supported. It is sandboxed, signed ad hoc and not notarized.

1. Download [PaperVoice-mac.zip](https://github.com/papervoice-app/PaperVoice/releases/latest/download/PaperVoice-mac.zip) from the latest [release](https://github.com/papervoice-app/PaperVoice/releases).
2. Unzip it and drag **PaperVoice** into **Applications**.
3. Open it. macOS blocks the first launch because the app is not notarized. Use any one of these:
   - Right-click PaperVoice in Applications, choose **Open**, then click **Open** in the dialog.
   - Open **System Settings > Privacy & Security**, scroll to the message about PaperVoice and click **Open Anyway**.
   - Remove the quarantine flag in Terminal:
     ```bash
     xattr -dr com.apple.quarantine /Applications/PaperVoice.app
     ```

You only do this once. An ad-hoc signature does not expire, so the app needs no weekly renewal.

**Updating.** Download the new zip and replace the app in Applications, or build from source with Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
make mac
```

`make mac` runs `App/scripts/build-mac.sh --install`. It quits PaperVoice if it is running and replaces `/Applications/PaperVoice.app`. `App/scripts/build-mac.sh --zip` writes `App/build/PaperVoice-mac.zip` instead.

**Where your data is.** The library, highlights and settings live in the app's sandbox container under `~/Library/Containers`. Deleting the app from Applications leaves the container behind.

**Sync.** The Mac app does not sync with your phone on its own. To share a library, choose the same sync folder on both devices in Settings, for example a folder in iCloud Drive.
