# Changes

## 1.4 (build 7)

- **Renamed to Halo.** The app, bundle and GitHub repo now use this name.
- **Focus / Pomodoro.** A 25-minute Focus session from the Timer tab mutes
  message and app pop-outs while it runs (calls still come through). The
  closed island stays a plain black pill: a small Focus-purple moon or
  timer inside a thin flat countdown ring on the left, and crisp white
  monospaced digits on the right. No purple (or orange) glow, edge or
  wash around the pill. Finished sessions are logged in Recent.
- **Standalone circles.** A circle appears only when two activities run at
  once — the primary one stays in the island (music playing, a slideshow,
  or the timer) and the second splits into a small black circle the size
  of a menu-bar icon (~22 pt, 14 pt glyph), vertically centered in the
  menu bar, with a thin flat tinted ring and no glow. A lone Focus or
  timer session stays in the pill with no circle. Privacy, downloads,
  calendar and live notices follow the same rule. Turn circles off in
  Settings › Island.
- **Click what you see.** Clicking a standalone circle opens that
  activity's own panel (Focus/timer with time left, pause/resume, +5 min
  and end; a download, privacy indicator or live activity gets its own
  panel too). Clicking the main island opens whatever is in the pill.
  Each circle has its own 22 pt hit area (plus a little padding) so
  clicks and hover don't fall through to the island or the app behind it.
- **Circle panels grow from the circle.** Opening a standalone circle
  spring-morphs the panel out of that circle's position and shape (the
  same spring as a notification pop-out; content fades in after the
  shape). Closing shrinks it back into the circle. The main island still
  morphs from the pill, and stays put while a circle panel is open.
  Reduce Motion falls back to a fade. Applies to timer, Focus, progress,
  privacy and live-activity circles.
- **Live activities.** Ride and delivery ETAs, sports scores and flight
  status parsed from notification text linger as circles beside the notch
  (up to 30 minutes). A Calendar countdown to your next event (next 12
  hours) can sit there too — access is requested only from Settings ›
  Grant, never at launch.
- **Privacy indicators.** Coloured dots when the microphone (orange),
  camera (green) or screen recording (purple) is in use, using public
  CoreAudio / CoreMediaIO / process signals — the camera is never opened
  just to check, and screen recording is detected without a capture
  prompt.
- **Download and build progress.** Rings for Safari / Chrome downloads,
  AirDrop and an Xcode build in progress.
- **Bluetooth connect pop-out.** When a device connects, the island shows a
  brief card — "<name> Connected" and a simple icon — and dismisses after
  about 2 seconds. Already-connected devices don't pop at launch. There is
  no standalone Bluetooth circle, no battery readout, and no disconnect
  alert.
- **Context mode.** The island adapts to the frontmost app, driven by
  NSWorkspace activation notifications (no polling while idle). A Keynote
  or PowerPoint slideshow shows a clean "Slide 3/12" and elapsed "2:41" on
  the closed island (no truncation), and expanding it opens a presentation
  panel (previous / next, timer with reset, slide count, end show) instead
  of music. Slide index is read with AppleScript and polled every 1 s only
  while a show is running. Other contexts (a call, a build, a download)
  likewise expand to their own panel. Master toggle plus per-app group
  on/off in Settings.
- **Replace system HUD.** A Settings toggle (on by default) intercepts the
  volume, brightness and keyboard-light keys with a CGEventTap (Accessibility),
  applies the change (CoreAudio on the default output, including AirPods;
  DisplayServices brightness; Option+Shift fine steps) and shows only the
  island HUD. Keys pass through if the tap can't start; a tap disabled by
  timeout is re-enabled.
- **Standalone circles sit beside the notch.** Circles were being drawn with
  AppKit screen y-coordinates inside a SwiftUI view, so they appeared at the
  bottom of the transparent island panel — a small floating icon in the
  middle of the screen. They now convert to SwiftUI y (down from the top)
  and sit next to the notch.
- **Quick reply for more apps.** The island offers Reply when a banner
  exposes a Reply action (Instagram, Discord and others, when macOS
  allows it), not only Messages.
- **Notification delivery fixes.** The same text is no longer delivered
  twice (chat.db and the notification database are matched by thread,
  title and body). Already-read new texts still appear (another device
  can mark a text read before the watcher sees it). Threaded replies
  (type 3) are kept; tapbacks and effects (type 1000+) are skipped.
  Usernoted pops are skipped while Messages is frontmost. A pop-out is
  no longer dropped just because the island panel is open (the panel
  collapses and the pop is shown, except over a reply card). The updater
  retries once after 15 minutes if a silent check fails, so a missed
  feed no longer waits until the next day or a relaunch.

## 1.3 (build 6)


- **Glowing notification border.** Each pop-out glows in its source's
  colour, like the music glow: Messages and calls green, other apps the
  dominant colour of their icon (sampled once per app from a 24×24 render;
  grey icons get a soft white). A gradient border that fades out toward
  the notch, a faint inner radial glow and a coloured shadow. On arrival
  it pulses brighter and settles over ~1.4 s (one SwiftUI animation, no
  timers). Settings › Notifications: "Glowing border" (on by default) and
  "Glow strength" (0.3–1, default 0.75); the full Settings window has the
  toggle too.
- **Smoother pop-out.** The pill morphs into the notification with a softer
  spring (response 0.42, damping 0.76; before 0.34 / 0.66), and the
  content blur-fades in ~90 ms after the shape starts (blur 6 → 0, scale
  0.95 → 1). On dismiss the content fades first (0.12 s) and the shape
  springs back into the pill. The border and glow stay in the view tree
  and only fade, so they morph with the shape instead of popping in at the
  final size. Reduce Motion: plain fades, no pulse.

## 1.3 (build 5)

- **Texts reach the island with Messages' Desktop notifications off.**
  Before, the island only saw a text through its Desktop banner (or the
  notification database row, which macOS writes ~7–10 s later). Now it
  watches Messages' own database (~/Library/Messages/chat.db, read-only,
  Full Disk Access): a file watch on chat.db / chat.db-wal plus a 1 s stat
  check, then it reads only rows newer than the last one seen. New incoming,
  unread, ordinary messages from the last 90 s pop at once (tapbacks, your
  own messages and iCloud-synced old messages are skipped; nothing while
  Messages is the frontmost app). Sender names come from the Contacts
  database files (same access, no Contacts prompt); group chats show the
  group name and "Sender: text". The chat id comes with it, so replies work
  straight away.
- **Each text pops once.** The chat.db text, its banner (if Desktop is still
  on: it's closed at once and only gives the contact name) and the
  notification row (only fills in name and chat id) are matched by message
  text within 30 s. This also fixes 1.3 build 4 popping a text twice (banner,
  then the row 5 s later).
- **macOS 26+ notification settings.** Per-app settings moved from
  com.apple.ncprefs to group.com.apple.usernoted.plist (same flag bits:
  3 = Temporary, 4 = Persistent, 25 = allowed). The setup window and
  Settings now read it, so "Messages: uncheck Desktop" shows the real state.
  Texts say "uncheck Desktop" (macOS 27 has no "None" style).

## 1.3 (build 4)

- **Notifications: banners after a relaunch.** Notification Center draws every
  banner in one shared full-screen window (layer 23) that it creates once and
  reuses, so after the app relaunched it never looked at that window and
  banners were only picked up later from the database. The app now treats any
  Notification Center window above the normal window layer as a banner host,
  as long as it isn't a desktop widget (widgets sit at desktop level, far
  below, and are also skipped by the widget check) and doesn't look like the
  open Notification Center list (scroll area / more than 12 texts).
- **Notifications: no more moving windows off screen.** 1.2 hid Messages
  banners by moving their window to -20000,-20000. Because that window is the
  shared host, every later banner (calls too, maybe the Notification Center
  list) was drawn off screen. 1.3 never moves windows; it closes banners via
  their Close action. For Messages it first reads the database row (about 1 s)
  so replies still have the chat id, then closes the banner after 1.5 s.
  On launch it also moves the host window back to 0,0 if 1.2 left it off
  screen (logs "moved Notification Center's banner window back on screen").
- **Clean Keyboard: hold-to-unlock on the lower part of the ring.** The event
  tap only lets clicks through within the ring's radius around the screen
  center, but the ring was drawn ~45 pt below the center (the texts above it
  pushed it down), so presses on its lower part were swallowed. The ring is
  now exactly centered and the texts are overlays.
- **Library search: Return after typing.** Return could play the top result of
  the previous query if the new search hadn't run yet. It now only plays
  results that belong to the text (and scope) in the field; otherwise it
  searches first and plays the top hit.
- **Settings tab redesigned.** Sections on the left (Island, Tabs & menus,
  Music, Features, Notifications, Clean Keyboard, Permissions), and on the
  right one row per setting: a coloured icon, a title, a one-line subtitle
  and a switch. Quit and More settings… are two small buttons under the
  list; an update or a missing permission puts a dot on Permissions. The
  Permissions section shows live status for Accessibility, Full Disk
  Access and Messages' alert style, plus the setup window, the daily update
  check and Check now.
- **Messages banners close instantly.** The 1.5 s wait is gone: a Messages
  banner is closed the moment it's seen, like every other app's. Closing it
  deletes its notification row (which used to give the chat id for
  replies), so the chat id now comes from Messages' own database
  (~/Library/Messages/chat.db, read-only, same Full Disk Access): the most
  recent incoming message whose text matches the banner (it also reads
  the text newer macOS keeps only in attributedBody). It only answers when
  exactly one chat fits; if it can't tell, the reply falls back to opening
  Messages with the text copied, so a reply can never go to the wrong
  person.
- **Setup pushes Messages' alert style to None.** New setup row "Messages
  alert style: None", with a live check (read from com.apple.ncprefs: flags
  bit 3 = Banners, bit 4 = Alerts, bit 25 = notifications allowed; best
  effort, "Can't check" if the file looks different) and an Open button that
  deep-links to System Settings > Notifications > Messages. An orange note
  explains why while it isn't None, Grant all walks to it, and it counts as
  missing, so the setup window comes back at launch until it's set (or
  "Show at launch" is turned off). The Notifications section of the island
  Settings shows a "Fix" row too.
  *Honest limit:* macOS draws a banner before any app can see it, so with
  banners on, a text can still flash on the side for a split second (one or
  two frames) before it's closed. Apps can't change another app's alert
  style or suppress banners themselves; only None stops them completely.
  With None the island still gets every text from the notification
  database (Full Disk Access).
- **Swipe follows your fingers.** A vertical two-finger swipe on the island
  now drags it open or closed in real time: halfway through the swipe
  (75 pt of a 150 pt travel) it's halfway open, in either direction. Size,
  corner radii, shadow and content opacity are interpolated (the closed
  content fades out over the first ~45 %, the open content fades in from
  12 % to 72 %). On release it snaps open or closed with a spring, by
  position (past halfway) or speed (a flick faster than ~375 pt/s wins).
  Momentum scrolling never moves it; if scroll events stop mid-swipe (the
  pointer left) it snaps after 0.3 s; hover-to-open waits while dragging;
  the lists inside don't scroll while the island is being dragged.
  The scroll-at-bottom fix is kept: while open, a close-swipe can only start
  on the header strip beside the notch, never inside a list. Sideways
  swipes still skip songs. Pull-down on notifications works as before.
  The drag only re-renders the island's SwiftUI view per scroll event (no
  timers), which should hold 60–120 fps; check on the Mac.
- Version 1.3, build 4.

## 1.2 (build 3)

Built-in updater (daily check, Check for Updates…, verified install and
relaunch), "Update Vishy Island Pro.pkg" for 1.1 users, permissions Setup
window, Tabs & menus, pull-down notification cards with Messages replies,
notification database as the primary source, stable signing.
