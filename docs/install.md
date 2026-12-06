# Deploying PaperVoice with a Free Apple ID

PaperVoice is built for personal use on iPhone and iPad (iOS/iPadOS 26+) and can be sideloaded with a free Apple ID (Personal Team). No paid Apple Developer Program membership is required.

## Prerequisites

- Mac with Xcode 26+ installed
- Homebrew `xcodegen`:
  ```bash
  brew install xcodegen
  ```
- iPhone or iPad running iOS/iPadOS 26+ and a USB cable

## Step-by-Step Setup & Install

1. **Sign in with your Apple ID in Xcode**
   - Open Xcode -> **Settings** (`Cmd+,`) -> **Accounts**.
   - Click **+** -> **Apple ID**, sign in, and verify that **Personal Team** appears under your account.

2. **Find your Team ID (`DEVELOPMENT_TEAM`)**
   - In terminal, list your signing identities:
     ```bash
     security find-identity -v -p codesigning
     ```
     The 10-character alphanumeric code in parentheses (for example `A1B2C3D4E5`) is your `DEVELOPMENT_TEAM`.
   - Alternatively, run `make project`, open `App/PaperVoice.xcodeproj`, select the `PaperVoice` target -> **Signing & Capabilities**, choose your Personal Team, and inspect the Team ID in the build settings.

3. **Enable Developer Mode on iPhone / iPad**
   - Connect your device to your Mac via USB and tap **Trust** if prompted.
   - On the device, open **Settings** -> **Privacy & Security** -> **Developer Mode**, toggle it **On**, and restart the device when prompted.
   - After reboot, unlock the device and confirm turning on Developer Mode.

4. **Build and install via USB**
   - Run:
     ```bash
     DEVELOPMENT_TEAM=YOURTEAMID make device
     ```
   - Optional overrides:
     - `BUNDLE_ID=com.yourname.papervoice` to pick your own bundle ID. The default is `local.papervoice.<TEAMID>`, so it won't clash with an ID another team registered.
     - `DEVICE_ID=<udid-or-name>` if multiple devices are connected.

5. **Trust the developer certificate on your device**
   - After the first install, tapping PaperVoice shows an "Untrusted Developer" prompt.
   - Open **Settings** -> **General** -> **VPN & Device Management**, tap your Apple ID under **Developer App**, and tap **Trust**.

## 7-Day Renewal & SideStore

Apps signed with a free Personal Team expire after **7 days**.

- **Option A, re-run over USB:** Plug in your iPhone/iPad and run `DEVELOPMENT_TEAM=YOURTEAMID make device` again. Your imported papers and reading progress in Documents are preserved.
- **Option B, SideStore (on-device Wi-Fi renewal):**
  1. Build a `.ipa` package:
     ```bash
     make ipa
     ```
     (You can pass `DEVELOPMENT_TEAM=...` or leave it unset; SideStore re-signs the IPA with your Apple ID.)
  2. Transfer `App/build/PaperVoice.ipa` to your iPhone/iPad via AirDrop or iCloud Drive / Files.
  3. Open `PaperVoice.ipa` in **SideStore** to install and refresh every 7 days directly on-device.

## Free Apple ID Limits

- **3-app limit:** At most 3 sideloaded apps can be active on a device at once (including SideStore itself).
- **10 App IDs per week:** Free accounts can register at most 10 new Bundle IDs in a rolling 7-day window. PaperVoice uses no app extensions (no Share Extension, no Widgets) so it consumes only 1 App ID.
- **No iCloud / Push / App Groups entitlements:** Free Personal Teams cannot sign the iCloud capability. Instead, PaperVoice syncs between iPhone and iPad using the **Files** app: go to **Settings -> Choose Sync Folder...** and pick a folder in your iCloud Drive. You can also AirDrop single papers as `.papervoice` packages.

## Troubleshooting

- **"The bundle identifier … cannot be registered to your development team"**
  Another Apple ID already registered that identifier. Pass a different one:
  ```bash
  DEVELOPMENT_TEAM=YOURTEAMID BUNDLE_ID=com.yourhandle.papervoice make device
  ```
- **"Developer Mode is disabled"**
  Enable **Settings -> Privacy & Security -> Developer Mode**, reboot the device, and unlock it before running `make device`.
- **"No iPhone or iPad found"**
  Ensure the device is unlocked, connected by cable, and you tapped **Trust This Computer**. Verify detection with `xcrun devicectl list devices`.
- **"Device is locked" or provisioning update fails**
  Keep the device awake and unlocked during `xcodebuild` and `devicectl` install, and confirm your Apple ID session in Xcode -> Settings -> Accounts has not signed out.
- **App crashes immediately after launch**
  Verify you trusted your Apple ID profile in **Settings -> General -> VPN & Device Management**.
