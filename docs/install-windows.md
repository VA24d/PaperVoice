# Installing PaperVoice from Windows

A shorter version of this guide is on the website: [papervoice-app.github.io/install](https://papervoice-app.github.io/install/).

Xcode only runs on macOS, so on Windows you install the prebuilt app from the [releases page](https://github.com/papervoice-app/PaperVoice/releases). Pick one option.

| Option | You need | Renewal every 7 days |
|---|---|---|
| [1. SideStore](#1-sidestore) | The PC once | SideStore renews on the iPhone over Wi-Fi |
| [2. AltStore](#2-altstore) | AltServer, iTunes and iCloud running on the PC | AltServer renews when the PC and iPhone share Wi-Fi |
| [3. Sideloadly](#3-sideloadly) | Sideloadly and iTunes | Install the IPA again by hand |

> [!IMPORTANT]
> Install **iTunes** (and, for AltStore, **iCloud**) from Apple's website, not from the Microsoft Store. AltServer and Sideloadly don't work with the Microsoft Store versions. If you already have them, uninstall them and download Apple's installers. Keep the "Apple Mobile Device Support" and "Apple Application Support" components installed.

## 1. SideStore

Needs 64-bit Windows 8 or later. Windows on ARM is not supported.

1. On the iPhone, install **LocalDevVPN** from the App Store.
2. On the PC, install iTunes from Apple (see the note above).
3. Download **iloader** from [iloader.app](https://iloader.app) or its [GitHub releases](https://github.com/nab138/iloader/releases) and run the `.msi` installer. Windows SmartScreen may warn about an unrecognised publisher; choose **More info → Run anyway**.
4. Connect the iPhone by USB, unlock it, and tap **Trust**.
5. In iloader, sign in with your Apple ID and install SideStore. If the iPhone asks to approve a sign-in, approve it and type the code it shows into iloader. The alert may name a "MacBook Pro": iloader identifies itself that way.
6. Open SideStore on the iPhone, go to **Sources**, tap **+**, and add:
   ```
   https://github.com/papervoice-app/PaperVoice/releases/latest/download/altstore-source.json
   ```
7. Open the PaperVoice source and tap **Get**.

SideStore renews its apps over Wi-Fi with no computer. If SideStore itself expires and won't open, run iloader again. Full guide: [docs.sidestore.io](https://docs.sidestore.io).

## 2. AltStore

1. Install iTunes and iCloud from Apple's website (see the note above) and sign in to iCloud.
2. Download AltServer for Windows from [altstore.io](https://altstore.io) and install it.
3. Connect the iPhone by USB, open iTunes, select the iPhone and turn on **Sync with this iPhone over Wi-Fi**.
4. Click the AltServer icon in the taskbar's notification area, choose **Install AltStore → your iPhone**, and sign in with your Apple ID. If it fails, right-click AltServer and choose **Run as administrator**.
5. On the iPhone, open AltStore → **Sources** → **+**, add the source URL from option 1, and tap **Get** on PaperVoice.

AltStore renews apps when AltServer, iTunes and iCloud are running on a PC on the same Wi-Fi. AltStore's own guide: [faq.altstore.io](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows).

## 3. Sideloadly

The simplest route for a one-off install. There is no automatic renewal, so you repeat it every 7 days.

1. Install iTunes from Apple (see the note above), then [Sideloadly](https://sideloadly.io).
2. Download [`PaperVoice.ipa`](https://github.com/papervoice-app/PaperVoice/releases/latest/download/PaperVoice.ipa).
3. Connect the iPhone by USB and unlock it. In Sideloadly, drop the IPA onto the window, enter your Apple ID and click **Start**.
4. Every 7 days, run Sideloadly again with the same Apple ID and the newest IPA. Your library and progress stay on the iPhone.

## After installing

Trust your Apple ID on the iPhone (Settings → General → VPN & Device Management) and turn on Developer Mode if iOS asks. [install.md](install.md) lists the free Apple ID limits and fixes for common errors.
