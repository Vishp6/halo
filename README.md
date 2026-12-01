<p align="center">
  <img src="Resources/AppIcon.png" width="140" alt="Vishy Island Pro icon">
</p>

<h1 align="center">Vishy Island Pro</h1>

<p align="center">
  <b>A Dynamic Island for your Mac's notch.</b><br>
  Music, notifications, texts, timers, clipboard and quick controls, living in the black space around the camera.
</p>

<p align="center">
  <a href="https://github.com/Vishp6/vishy-island-pro/releases/latest"><b>⬇︎ Download the latest release</b></a>
  &nbsp;·&nbsp; macOS 13+ &nbsp;·&nbsp; Apple Silicon &nbsp;·&nbsp; Free and open source (MIT)
</p>

---

## Screenshot

<p align="center">
  <img src="docs/notification-glow.png" width="620" alt="A notification popping out of the island with a glowing border">
</p>
<p align="center"><sub>A notification popping out of the notch, with its glowing border.</sub></p>

## Features

**The island**
- A black shape fused to the notch, with flared corners like the hardware. When nothing is going on it's just the notch. Macs without a notch get a small pill at the top centre.
- **Click** to open it, or turn on **open on hover**. Close it with a click elsewhere, **Esc**, or a swipe.
- **Two-finger swipes that follow your fingers.** Swipe down to open and up (on the top strip) to close. The island tracks the swipe in real time and snaps open or closed with a spring. Swipe sideways to skip songs.
- **Volume and brightness HUDs** around the notch.
- Built to idle at about **0% CPU**. Updates are push-based wherever macOS allows it, and animations only run while you can see them.

**Music**
- Now playing for **Apple Music and Spotify**: artwork, scrolling title, a draggable progress bar and controls.
- While music plays the island **glows in the artwork's colour**, and the compact view shows art and tinted bars on either side of the notch.
- **Library tab** (Apple Music): search your library or the Apple Music catalogue and play results, see *Up Next* from the current playlist, and use tiles for your recently played playlists.

**Notifications**
- Notifications from **Messages, calls and other apps** pop out of the island, with the sender, app icon and a preview.
- **Glowing borders per app.** Messages and calls glow green, and other apps glow in their icon's colour. The glow pulses on arrival, then settles. You can turn it off and set its strength.
- **Pull down to reply.** Swipe down on a text to open a card with the full message and a reply field. Return sends the reply through Messages.
- **Calls** get **Accept / Decline** buttons. Other apps get **Open / Dismiss**.
- Texts arrive **even with Messages' Desktop banners turned off**, because the island reads new messages straight from Messages' database. If a macOS banner still appears, the island closes it right away.
- You can hide previews.

**Tabs and tools**
- **Clipboard:** the last 10 things you copied, plus recent **screenshots** with thumbnails. Click one to copy it again, or drag a screenshot out. It's kept in memory only, and password-manager copies are skipped.
- **Timer:** 1 / 5 / 10 / 25 minute presets, shown live in the island.
- **Quick Apps:** your favourite apps one click away.
- **Controls:** volume, display brightness and keyboard backlight sliders.
- **Battery:** level, charging state and time remaining, plus charging alerts.
- **Clean Keyboard:** locks the keyboard (media keys too) and trackpad for a minute so you can wipe them. Press and hold the on-screen ring for 1.5 s to unlock early.
- **Recent:** what the island showed lately.

**Settings that stay out of the way**
- A **Settings tab** inside the island, with sections for Island, Tabs & menus, Music, Features, Notifications, Clean Keyboard and Permissions. Each switch has a one-line explanation.
- **Hide any tab or menu-bar item** you don't use. The tab bar reflows. Turning a feature off also stops its background work.
- A **built-in updater** that checks daily, plus *Check for Updates…* in the menu bar.

## Install

1. Download **`VishyIslandPro.dmg`** from the [latest release](https://github.com/Vishp6/vishy-island-pro/releases/latest).
2. Open it and drag **Vishy Island Pro** into **Applications**.
3. **First launch:** the app isn't notarized by Apple, so **right-click it › Open › Open**. If there's no Open button, go to **System Settings › Privacy & Security** and click **Open Anyway**.
4. A **Setup** window lists every permission with a live status. Click **Grant all** and approve each one as it comes up; rows turn green as you go. You can reopen it any time from the menu bar (*Permissions Setup…*).

There's no Dock icon. The app lives in the menu bar (capsule icon) and in the notch.

## Updating

- **From 1.2 or later:** the app checks for updates once a day. You can also use **menu bar › Check for Updates…**. Click **Install**: it downloads the new DMG, checks its size and SHA-256, swaps the app and relaunches.
- **From 1.1 or earlier** (no built-in updater): download **`Update.Vishy.Island.Pro.pkg`** from the [latest release](https://github.com/Vishp6/vishy-island-pro/releases/latest) and open it. It quits the old app, installs the new one in /Applications and relaunches. Your settings carry over.

## Recommended notification settings

To see notifications **only** in the island, with nothing sliding in at the side:

1. **System Settings › Notifications › Messages:** **uncheck Desktop**, and keep **Notification Centre** checked.
2. Do the same for any other app you'd rather see only in the island.
3. Keep **Full Disk Access** on for Vishy Island Pro (see below). That's how it still gets notifications with Desktop off.

On older macOS versions the same thing is called **Alert style › None**. If you leave Desktop banners on, everything still works: the island closes each banner as soon as it appears, but macOS draws it for a split second first.

## Permissions

macOS doesn't let apps grant these themselves, so the Setup window walks you through them.

| Permission | Why it's needed |
|---|---|
| **Accessibility** | Closes macOS banners, Accept/Decline for calls, Clean Keyboard (blocking keys and clicks), and pressing *Play* on Apple Music catalogue results. |
| **Full Disk Access** | Reads the macOS notification database and Messages' database (read-only), so notifications and texts reach the island even with Desktop banners off, and replies go to the right chat. Also reads Contacts' database to show names instead of phone numbers. |
| **Automation: Music / Spotify** | Now playing info and play/pause/skip, Up Next, playlists and search. macOS asks the first time. |
| **Automation: Messages** | Sending replies from the island. |
| **Screenshot folder access** | Asked once if your screenshots save to a protected folder, so the Clipboard tab can show them. |

All of them are optional. Features that need a missing permission tell you so instead of breaking.

## Privacy

- Notifications, texts, contact names and clipboard items are read **locally and read-only**, and are **kept in memory**. They're never written to disk or sent anywhere.
- The only things saved to disk are your settings, a cache of your playlist names and artwork (`~/Library/Caches`), and the app's log (`~/Library/Logs/VishyIslandPro.log`). The log records events and app names, **never message text**.
- The app only connects to the internet for:
  - **Apple Music catalogue search:** your search text goes to Apple's iTunes Search API, only when you search the catalogue.
  - **Artwork images** for Spotify tracks and catalogue results.
  - **Update checks:** `update.json` and the DMG from this repo's GitHub releases. You can turn off daily checks in Settings.
- No analytics, no accounts, no third-party code.

## Requirements

- **macOS 13 Ventura or later**, tested on macOS 27.
- **Apple Silicon** Mac. It's made for MacBooks with a notch, and works on other Macs as a pill at the top of the screen.

## Build from source

You need Xcode or the Command Line Tools (`xcode-select --install`). There are no dependencies.

```sh
git clone https://github.com/Vishp6/vishy-island-pro.git
cd vishy-island-pro
swift build -c release            # compile
./make_app.sh --install --open    # build the .app, copy it to /Applications, launch it
./make_release.sh                 # DMG + update .pkg + update.json in ../release-<version>/
```

If you build it yourself, macOS sees a different code signature, so you may need to re-grant permissions. The Setup window handles it.

## License

MIT. See [LICENSE](LICENSE).

---

<p align="center">Made by <b>Vish</b> (<a href="https://github.com/Vishp6">@Vishp6</a>)</p>
