# Building 1.3 on the Mac

The 1.3 source is on the box (/workspace/dim-new). On the Mac:

1. Copy the changed files over the repo at
   ~/Documents/Desktop Files/Vishy Island Pro/vishy-island-pro
   (Grok Bot can do this: zip from the box, CopyFromBox, unzip -o):
   Sources/VishyIslandPro/NotificationMonitor.swift
   Sources/VishyIslandPro/CleanKeyboard.swift
   Sources/VishyIslandPro/MusicLibraryService.swift
   Sources/VishyIslandPro/IslandSettingsPage.swift
   Sources/VishyIslandPro/IslandModel.swift
   Sources/VishyIslandPro/IslandWindow.swift
   Sources/VishyIslandPro/IslandRootView.swift
   Sources/VishyIslandPro/PermissionsSetup.swift
   Sources/VishyIslandPro/Preferences.swift
   Sources/VishyIslandPro/Updater.swift (repo = Vishp6/vishy-island-pro)
   Resources/Info.plist
   CHANGES.md, BUILD-1.3.md

2. Build the DMG, the update pkg and update.json (does NOT install or quit
   the running app):

   cd ~/Documents/Desktop\ Files/Vishy\ Island\ Pro/vishy-island-pro
   swift build -c release 2>&1 | grep -E "error|Build complete"
   (These files were only syntax-checked on Linux. If the compiler
   complains, it's most likely a type-check detail in IslandSettingsPage,
   IslandRootView or IslandWindow; fix and rebuild.)
   ./make_release.sh            # -> ../release-1.3/

3. Check it:

   cd ../release-1.3
   hdiutil verify VishyIslandPro.dmg
   pkgutil --expand "Update Vishy Island Pro.pkg" /tmp/vip-pkg && \
     grep -o 'relocatable="[a-z]*"\|install-location="[^"]*"' /tmp/vip-pkg/PackageInfo; rm -rf /tmp/vip-pkg
   shasum -a 256 VishyIslandPro.dmg "Update Vishy Island Pro.pkg"; cat update.json

4. Install for yourself when ready: open "Update Vishy Island Pro.pkg"
   (or ./make_app.sh --install --open). Permissions carry over (same
   signing identity).

5. If banners are still invisible before 1.3 is running, Notification
   Center's banner window is still off screen from 1.2: run
   `killall NotificationCenter` (it restarts by itself) or just launch 1.3.

Morning tests:
- osascript -e 'display notification "test" with title "Vishy"' -> the island
  shows it at once, the macOS banner closes, and the log has
  "macOS banner closed via action Name:Close".
- Relaunch the app, send another test -> still caught immediately.
- Open Notification Center (click the clock) with the app running -> no fake
  notification pops in the island.
- Desktop widgets updating (clock/weather) -> no fake notifications.
- A text from someone -> island pop, card pull-down, reply goes through
  ("reply sent via chat id" in the log).
- Clean Keyboard (Controls tab) -> press and hold the BOTTOM edge of the ring
  for 1.5 s -> unlocks.
- Library search: type a song, press Return right away -> plays that song.
- Settings tab: click through every section; rows fit on one line, switches
  toggle and stick (`defaults read com.vish.vishyislandpro`).
- Swipe: two fingers down slowly on the closed island -> it grows with your
  fingers; stop halfway and lift -> snaps back (under half) or open (over
  half); a quick flick opens even from a short swipe. Same upward on the
  header strip while open. Scroll to the end of the clipboard/search list ->
  the island must NOT close. Sideways still skips songs. Watch for any
  flash at the moment it snaps.
- Messages: get a text with banners still on -> banner should vanish
  almost instantly; pull down the island card and reply -> log has
  "chat lookup found the chat" and "reply sent via chat id".
- Setup window: "Messages alert style: None" row -> Open lands on
  Notifications > Messages; set None -> row turns green within a second.
  Then texts should never touch the side of the screen.
