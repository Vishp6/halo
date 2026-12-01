<p align="center">
  <img src="Resources/AppIcon.png" width="160" alt="Vishy Island Pro icon">
</p>

# Vishy Island Pro

A small, free menu bar app that turns your MacBook's notch into an
iPhone-style Dynamic Island: now playing, timers, battery, clipboard history,
volume/brightness HUDs, quick controls and trackpad swipes. Written in Swift
and SwiftUI, with no third-party code, and it sits at about 0% CPU when idle.

## Requirements

- macOS 13 Ventura or later
- An Apple Silicon Mac (M1 or later). It's built for MacBooks with a notch;
  on other Macs it shows as a small pill at the top center of the screen.

## Install

1. Download `VishyIslandPro.dmg` from the
   [Releases](../../releases) page.
2. Open it and drag **Vishy Island Pro** to **Applications**.
3. The app isn't signed with an Apple Developer ID, so the first time,
   **right-click** it in Applications > **Open** > **Open**. On macOS 15 and
   later, if there's no Open button, go to System Settings > Privacy &
   Security and click **Open Anyway**.
4. When it first sees Music or Spotify running, macOS asks whether Vishy
   Island Pro may control that app. Click **OK**. That's how it reads the
   song and handles play/pause/skip.

There's no Dock icon. Look for the capsule icon in the menu bar.
**Settings…** (⌘,) is in its menu.

## Build from source

You need Apple's Command Line Tools (`xcode-select --install`) or Xcode.

```
git clone <this repo>
cd vishy-island-pro
swift build -c release          # just compile
./make_app.sh --install --open  # build "Vishy Island Pro.app", copy to /Applications, open
./make_dmg.sh                   # build VishyIslandPro.dmg for sharing
```

## Features

- **Island.** A black shape fused to the notch, with flared top corners like
  the hardware. When nothing is going on it's exactly the notch, so you can't
  see it. On a Mac without a notch, an invisible pill sits at the top center
  and shows when you hover over it.
- **Compact live activity.** Split around the notch like the iPhone island:
  album art on the left and bars tinted to the artwork on the right while
  music plays, or a countdown while a timer runs, or the battery when it's
  low (20% or less).
- **Hover** grows it a little (or opens it, if you turn on "Open the island
  when the pointer rests on it" in Settings). **Click** opens it with a bouncy spring. Click
  the top row, click anywhere else, or press **Esc** to close it. The artwork
  flies between the small and large views.
- **Trackpad swipes** with two fingers on the island: left = previous song,
  right = next song, down = open, up = close. One action per swipe; momentum
  scrolling is ignored.
- **Volume and brightness HUDs.** When you change the volume or screen
  brightness, the island shows an icon on the left of the notch and a level bar
  on the right, then hides after about 1.5 s. The standard macOS indicator
  still shows too (hiding it would need hacks).
- **Notifications from other apps.** Messages, calls (FaceTime / iPhone) and
  other apps (Mail, Discord, ...) pop out of the island with the sender, app
  icon and a preview, then close after about 5 s. Click to open the app (or
  the conversation). **Swipe down** on one to pull it into a card with the
  full text and Open / Dismiss (Accept / Decline for calls); for Messages the
  card has a reply field, and Return sends the reply through Messages. The
  card stays until you swipe up, press Esc or click elsewhere.
  With **Full Disk Access** the island reads notifications straight from the
  macOS notification database, which is filled even when an app's alert style
  is *None*, so you can turn the macOS banners off (System Settings >
  Notifications > each app > None, keeping "Show in Notification Center" on)
  and see them only in the island. Without Full Disk Access it reads the
  banners through **Accessibility** instead (like Alcove and NotchNook); with
  both, Accessibility adds the call buttons and closes banners that still
  show. Previews can be hidden.
- **Clean Keyboard.** Blocks the keyboard (including media, brightness and
  volume keys) and trackpad clicks/scrolling for 1 minute so you can wipe them.
  A dim overlay shows a "Hold to unlock" ring: press and hold it for 1.5 s to
  unlock early (a wipe won't hold still on it). It always unlocks when the
  time runs out, and the island shows the countdown. Needs **Accessibility**;
  without it, it tells you instead of locking.
- **Expanded view** tabs:
  - **Now Playing:** large artwork with a tinted glow, a scrolling title,
    a progress bar you can drag to seek, and previous/play-pause/next
    (Music and Spotify).
  - **Library** (Apple Music): search your library (Return plays the top
    result) or the Apple Music catalog, "Up next from <playlist>", and tiles
    for your most recently played playlists (click to play).
  - **Timer:** 1, 5, 10, or 25 minutes, plus start/pause/resume and reset. A
    notification and sound play when it finishes.
  - **Quick Apps:** Finder, Safari, Chrome, Music, Spotify, Messages, Notes,
    Calendar, System Settings, and Terminal (only the ones installed). Click
    **+** to add any app. Right-click an icon to remove it.
  - **Clipboard:** the last 10 things you copied, newest first: text,
    copied images, and new screenshots (up to 5 images) with thumbnails,
    whether the screenshot went to a file, the clipboard, or both (it shows
    once). Click one to copy it again; drag a screenshot out to drop the file.
    Screenshots are picked up from your screenshot folder (System Settings or
    `defaults read com.apple.screencapture location`, else the Desktop). macOS
    may ask once to let the app access that folder. Everything is kept in
    memory only, and password-manager copies are skipped. You can turn it off
    in Settings.
  - **Controls:** volume (with mute), display brightness, and keyboard
    backlight. Sliders this Mac can't control are hidden.
  - **Battery:** percent, charging state, and time to full or time left.
  - **Recent:** the last few events this app showed.
  - **Settings** (gear): a switch for every feature (Now Playing, Up Next,
    playlists, search, clipboard, screenshots, notifications, calls, Clean
    Keyboard, timer, battery, charging alerts, Quick Apps, Controls, HUDs,
    swipes, hover, launch at login) and Quit. A feature that's off disappears
    and its watchers stop, right away. Under **Tabs & menus** you can hide
    any tab (Now Playing, Library, Timer, Quick Apps, Clipboard, Controls,
    Battery, Recent), the header battery, and the menu-bar items (Hide/Show,
    Open Island, Start Timer, Clean Keyboard) without turning the feature
    off; the tab column reflows to fill the space. Settings can't be hidden,
    and Settings… and Quit always stay in the menu-bar menu.
- **Live activity pops.** The island springs open right away when a timer finishes, the
  charger is plugged in or out, the battery hits 20% or 10%, or the song changes.
- **Menu bar menu.** Show/Hide Island, Open Island, Start Timer (presets,
  pause, reset), Settings… (⌘,), Quit Vishy Island Pro.
- **Settings window.** Switches for hover to open, trackpad swipes,
  volume/brightness HUDs, the Quick Apps tab, clipboard history, and launch at
  login.

## Power use

It's built to sit idle at about 0% CPU:

- **Now playing** updates when Music or Spotify announces a change, with no
  polling. As a backup it checks every 15 s while playing (60 s when paused),
  only while one of them is open, and never while the screen is locked or
  asleep. The progress bar moves forward on its own, without asking the player.
- **Animations.** The music bars are Core Animation loops, so macOS draws them
  smoothly at full frame rate without the app doing work every frame. They,
  the scrolling title, and the progress bar only run when music is playing and
  the island can be seen. They stop when it's hidden or covered, the display
  is off, the screen is locked, or the Mac is asleep. The window never
  resizes; only the shape inside it animates.
- **Battery** updates come from macOS when something changes, with no timer.
- **Clipboard** looks for changes every 2 s with loose timer tolerance (it's
  only a counter read), and pauses while the screen is locked or asleep.
- **Screenshots** are noticed by a kernel file-system event on the screenshot
  folder (a DispatchSource), with no polling. The folder is only listed when
  something in it changes, and thumbnails are made in the background.
- **Volume** changes come from CoreAudio listeners and **brightness** changes
  from DisplayServices notifications. Both are push-based, with no polling, and
  only active while the HUDs are on or the Controls tab is open. The
  **keyboard backlight** is checked every 2 s only while the Controls tab is open.
- **Swipes and hover** only see events while the pointer is over the island.
- The **timer** ticks once a second only while it runs and the screen is on.
  It's the only time the app asks macOS not to put it to sleep (App Nap), so
  the alert isn't late. The rest of the time App Nap can slow it down as usual.

To check it on your Mac, leave the app running and run:
```
./measure_cpu.sh
```
Run it once with nothing playing, then once with music playing. Or for a single sample:
`ps -o %cpu,rss -p $(pgrep -x VishyIslandPro)`

## First launch and permissions

macOS doesn't let an installer grant privacy permissions, so on first launch
(and whenever one is missing) a **Setup** window lists each one with a live
status: Accessibility, Full Disk Access, Automation for Music and Messages,
and (optional) turning macOS banners off. **Grant** shows the system prompt or
opens the exact System Settings pane and turns green once it's allowed;
**Grant all** walks through them in order. Reopen it from the menu-bar icon >
Permissions Setup…, the Settings window, or the island's Settings tab.

The DMG includes a "READ ME FIRST" note: the app isn't notarized, so the first
time, right-click it in Applications > Open (or System Settings > Privacy &
Security > Open Anyway).

## Updates

The app checks for updates once a day (toggle in Settings; also menu-bar
icon > Check for Updates…). When one is out, the island's Settings tab shows
**Update available** with an Install button. Install downloads the DMG,
checks its size and SHA-256 against the feed, mounts it read-only, checks the
app inside (bundle id, version, signature), then quits, swaps the app in place
(the old one is kept until the copy succeeds) and relaunches.

The feed is `update.json` on the latest GitHub release, falling back to
`update.json` on the main branch, from the repo `Vishp6/vishy-island-pro`
(`UpdateConfig.githubRepo` in `Updater.swift`). The updater fetches the feed
without signing in, so it only works once the repo is **public** and a
release with `update.json` and the DMG is published; while the repo is
private the check fails quietly ("couldn't check") and nothing breaks. `./make_release.sh` builds the DMG, the update package and
`update.json` into `../release-<version>/`.

**Coming from 1.1 or earlier** (no built-in updater): open
**Update Vishy Island Pro.pkg**. It quits the running app, installs the new
one into /Applications over the old one (same bundle id, so settings stay)
and relaunches it. The new build is signed differently, so macOS may ask for
permissions again; the Setup window walks through them.

## Known limits

- **Up Next** is the rest of the current playlist: Music's AppleScript doesn't
  expose the real Up Next queue (MediaRemote, which did, is blocked since
  macOS 15.4). With shuffle on the order may differ, and it says so.
- **Catalog songs** (not in your library): Music can't start them by script,
  so the app opens the song in Music and presses its Play button through
  Accessibility, then checks that the right song is playing. Without
  Accessibility it can only open the song for you.
- **Spotify** has no queue, playlist or search access for other apps.
- **Ad-hoc builds and permissions.** Each rebuild of an unsigned app looks
  like a new app to macOS, so Accessibility (and Automation) must be turned
  off and on again for it in System Settings after rebuilding.

- **Replies** go through Messages' AppleScript, so macOS asks once to let
  Vishy Island Pro control Messages. When the chat can't be found that way, it
  uses the banner's Reply button, or copies your reply and opens Messages.
- **Now playing covers Music and Spotify only.** macOS 15.4 and later block
  the private MediaRemote framework that showed every app's now-playing info,
  so this app asks Music and Spotify directly through AppleScript. Browsers,
  YouTube, Podcasts, and other players won't show up.
- If you click **Don't Allow** on the Automation prompt, turn it back on in
  System Settings > Privacy & Security > Automation > Vishy Island Pro, then
  click **Retry** in the Media tab.
- The build is signed only on this Mac (ad-hoc). After a rebuild, macOS may ask
  for Automation permission again. If it acts stuck, run
  `tccutil reset AppleEvents com.vish.vishyislandpro` and reopen the app.
- **Sharing the DMG.** It isn't notarized (that needs a paid Apple Developer
  account). On another Mac, drag the app to Applications, then right-click it >
  **Open** > **Open** the first time. On newer macOS, if there's no Open
  button: System Settings > Privacy & Security > **Open Anyway**.
- The brightness HUD skips slow auto-brightness changes. It shows for brightness
  keys, Control Center, and any jump of 5% or more.
- Esc works after you've clicked the island, since that's when it has
  keyboard focus.
- With several displays, the island stays on the built-in notched screen.
- **Keyboard backlight** uses Apple's private CoreBrightness framework, looked
  up while the app runs. If it's missing, the slider is hidden.
- **Brightness** uses Apple's private DisplayServices framework (there's no
  public API on Apple Silicon). If a macOS update breaks it, the Controls tab
  says brightness isn't available and everything else keeps working. It only
  controls the built-in screen.
- The clipboard can only be checked on a timer, since macOS has no
  "clipboard changed" event.

## Troubleshooting

- `/Applications/Vishy\ Island\ Pro.app/Contents/MacOS/VishyIslandPro --diagnose`
  prints what this Mac supports: notch size, volume, brightness, keyboard
  backlight, battery, and Quick Apps.
- `~/Library/Logs/VishyIslandPro.log` records song changes, swipes, HUDs, and
  Automation permission problems (one line each).
- The SwiftUI that comes with the Command Line Tools on newer macOS can't
  build `@State`, so the code doesn't use it.

## Uninstall

1. Menu bar icon > **Settings…** > turn off **Launch at Login** (if you turned
   it on). Then menu bar icon > **Quit Vishy Island Pro**.
2. Delete the app:
   ```
   rm -rf /Applications/Vishy\ Island\ Pro.app
   ```
3. Optional cleanup:
   ```
   defaults delete com.vish.vishyislandpro
   tccutil reset AppleEvents com.vish.vishyislandpro
   rm -f ~/Library/Logs/VishyIslandPro.log
   ```

## Project layout

```
Package.swift                 Swift package (macOS 13+, Swift 5 mode)
make_app.sh                   builds and signs "Vishy Island Pro.app"
make_dmg.sh                   packs it into VishyIslandPro.dmg
tools/make_icon.py            makes the icon PNGs from Resources/AppIcon-source.jpg
Resources/AppIcon.icns        app icon (AppIcon.png is the 1024 px version)
measure_cpu.sh                samples the running app's CPU and memory
Resources/Info.plist          bundle settings (no Dock icon, Automation text)
Sources/VishyIslandPro/
  VishyIslandProApp.swift     entry point (@main)
  AppDelegate.swift           creates and connects everything
  IslandModel.swift           state, notch geometry, sizes, live activities
  IslandWindow.swift          floating panel, hit testing, hover, swipes, Esc
  IslandRootView.swift        pill + compact, HUD and pop views
  Preferences.swift           settings values and the Settings window
  ExpandedView.swift          expanded tabs (now playing, timer, quick apps,
                              clipboard, controls, battery, recent)
  Components.swift            artwork, waveform, battery glyph, buttons
  IslandShape.swift           notch-hugging outline
  NowPlayingService.swift     Music/Spotify via AppleScript
  TimerService.swift          countdown timer
  BatteryService.swift        IOKit power source info
  QuickAppsService.swift      Quick Apps launcher
  Diagnostics.swift           --diagnose output and the small event log
  ClipboardService.swift      clipboard history
  SystemControlsService.swift volume (CoreAudio), brightness, keyboard light
  SystemActivityMonitor.swift screen lock / sleep / display-off tracking
  MenuBarController.swift     menu bar icon and menu
  SystemServices.swift        notifications, launch at login, formatting
```

## License

MIT. See [LICENSE](LICENSE).
