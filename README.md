# NotchShelf

NotchShelf is a notch utility for macOS. It turns the MacBook notch into a file shelf, media player and live-activity display, and adds a floating drop basket and a clipboard manager. On Macs without a notch it shows a Dynamic Island–style pill at the top of the screen instead.

Hovering over the notch opens **Home**, which shows Now Playing next to an interactive calendar. Dragging a file towards the notch opens the **Shelf** instead.

It is written from scratch in Swift and SwiftUI. It has no third-party dependencies and doesn't connect to the network.

## Download

<!-- download:start -->
**[Download NotchShelf.dmg](https://github.com/mustansir-vora/NotchShelf/releases/download/build-3/NotchShelf.dmg)**: build 3, from commit [`d01c95b`](https://github.com/mustansir-vora/NotchShelf/commit/d01c95b0233b829758da6c52e4c1266affdebfa2), built 11 December 2026.
<!-- download:end -->

Every push to `main` builds a new installer, and the link above is updated to point to it. The 15 most recent builds stay on the [Releases](https://github.com/mustansir-vora/NotchShelf/releases) page. NotchShelf needs macOS 14 or later on an Apple silicon Mac.

To install, open the DMG and drag NotchShelf onto Applications. The app isn't notarised by Apple, which needs a paid developer account, so macOS blocks it the first time you open it. To allow it, open System Settings › Privacy & Security, scroll down and click **Open Anyway**. Or run this once in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/NotchShelf.app
```

Permissions you grant, such as Accessibility, carry over when you install a newer build.

## Features

| | |
|---|---|
| **Home** | This is the main screen and opens when you hover. On the left, Now Playing shows the album art, a progress bar you can drag to seek, and play/pause/next/previous. On the right, a horizontal day wheel turns like the iPhone alarm picker. Hold the pointer on the arrow at either end to spin it: it starts slowly and speeds up the longer you stay, moving the pointer back the other way slows it down, and moving off the arrow lets it coast to a stop on a whole day. You can also swipe or scroll over it. Every day that passes gives a haptic tick. The selected day's events are listed below the wheel. Today and the selected day are highlighted in red, or in your accent colour when Match accent colour is on. Click a day to jump to it, or click an event to open it in Calendar. The toggle in the calendar's header switches to a month view: the whole month replaces the wheel and the events list and fills the card, with a dot on days that have events. Change month with the header arrows or by scrolling over the grid, and click a selected day again to see its events. The view you pick is remembered. The split follows playback: while a track is playing, Now Playing takes three quarters of the width and the calendar shrinks to a compact strip; while it is paused, the two share the width equally; once the player is closed, Now Playing becomes a quarter-width tile and the calendar gets three quarters. A skip between tracks doesn't count as a pause. You can switch to "open the last used view" in Settings. |
| **Notch shelf** | Drag files onto the notch to keep them there, and drag them back out to any app or folder. Selecting several files and dragging them out together works too. The shelf is saved between launches. |
| **Shelf layout** | AirDrop is on the left and storage is on the right, and both are always visible. Drop files on either one, or drag shelf files onto AirDrop. Clicking AirDrop sends the selected files, or all of them if none are selected. The zone under your pointer lights up while you drag. |
| **Floating basket** | Shake (jiggle) the pointer left and right while dragging to bring up a basket under the cursor. You can drop files into it, drag them out again, AirDrop them or move them to the shelf. The basket closes once it's empty. |
| **File actions** (right-click) | Open, Quick Look, Show in Finder, Copy, Copy Path, Share, AirDrop. You can also convert images (PNG, JPEG, HEIC, TIFF, BMP, GIF), compress images, remove image backgrounds, copy text out of images and PDFs (OCR), combine files into one PDF, compress to and extract ZIP, rename, move, copy, and move to Trash. Videos can be compressed to 1080p, 1080p HEVC, 720p or 480p, turned into a looping GIF, or have their sound saved as M4A. **Save to Downloads** copies items there in one click; you can pick another folder in Settings › Shelf. Long jobs show a progress ring beside the notch. |
| **Anything droppable** | Files, file promises (Photos, Mail), and images, links and text from browsers. Images, links and text are saved as files in the stash folder. |
| **Now Playing** | Works with Music, Spotify, YouTube Music in a browser, and anything else that reports Now Playing to macOS. |
| **Live activities** | While something plays, the collapsed notch shows the album art and an equalizer tinted to the artwork. Tools can show things there too. When several want the space, the most urgent wins: a file job's progress or a running focus timer, then a coding agent that needs you, then music, then a working agent, the CPU readout and the shelf count. HUDs always come first. |
| **HUDs** | Volume, brightness, charger connected or disconnected, low battery and Caps Lock appear in the notch. There are three styles: **Linear** shows an icon and a slim bar, **Hierarchical** shows an icon that fills with the level plus a percentage, and **Notch expands** grows the notch into a panel with a full-width bar. Each style has **Glowing effect**, **Match accent colour** and **Show percentage** toggles. With the percentage off, a short level bar takes its place. The app can optionally replace the system volume and brightness pop-ups. |
| **Haptic feedback** | The trackpad taps when the notch opens, when you switch views, when a dragged file moves over a drop zone, when files land, when the basket appears, when you pick a clipboard item, and for every day the calendar wheel turns. This needs a Force Touch trackpad. |
| **Clipboard manager** | Keeps a history of text, links, images and files, with search. **Pin** items to keep them at the top; pinned items are never trimmed or cleared. Formatted text keeps its formatting when you paste it back, or press **⌥↩** to paste plain text. Colours such as `#1E90FF`, `rgb(…)` and `hsl(…)` show a swatch and can be copied as hex or RGB. You can copy text out of an image clip (OCR). Password managers' concealed items are skipped, and you can list apps whose copies are never kept (Keychain Access and Passwords to start with), or right-click an item to stop keeping copies from its app. Press **⌘⇧Space** (you can change it) to open it, use **↑↓** and **↩** to pick an item, **⌘1–9** to pick quickly, and **⌘P** to pin. It can paste the item for you automatically. |
| **Tools** | Modules you switch on in Settings › Tools. Each runs only while it's on, and the ones that are on share the notch's Tools tab. **Focus timer**: focus and break cycles with a ring and countdown beside the notch, a sound and haptic at the end, pause, skip, reset and an optional shortcut. It counts from an end time, so it stays exact through sleep. **System stats**: CPU, memory, network and disk with small graphs, sampled once a second only while the tile is open or the optional CPU readout beside the notch is on. **Coding agents**: shows whether Claude Code, Codex, Cursor or Antigravity is working, needs your permission or an answer, or is done, per project. Clicking a session brings its app forward. |
| **Settings** | Launch at login, open on hover or on click, which view hovering opens, hover delay, haptics with a test button, HUD style with live previews, calendar access, basket sensitivity, a toggle for each feature, recordable shortcuts, and a menu bar icon. The **Privacy** page lists every permission something you've switched on uses, with its state and a button to grant it. |

## Build from source

You only need the **Xcode Command Line Tools**, not the full Xcode app.

```bash
xcode-select --install
```

```bash
./scripts/build-app.sh --install
```

```bash
open /Applications/NotchShelf.app
```

Leave out `--install` if you only want to build. The app is then at `build/NotchShelf.app`. The first build takes several minutes because Swift compiles the macOS SDK module cache. Later builds are fast.

To make the installer disk image yourself, run `./scripts/make-dmg.sh` after building. It writes `build/NotchShelf.dmg`.

For a quick debug run without bundling, use `swift build && .build/debug/NotchShelf`. Run it from this folder so it can find the media adapter.

## Permissions

Most features work without any permission. The calendar asks for **Calendar** access the first time you click "Allow Calendar Access" on Home. Two optional settings need **Accessibility** access, which you grant in System Settings › Privacy & Security › Accessibility:

- **Replace the system volume and brightness HUD**, which intercepts the media keys.
- **Paste automatically when picking a clipboard item**, which sends ⌘V for you.

The app is signed ad hoc, with its signature tied to its bundle ID, so Accessibility access survives rebuilds and updates. To sign with your own certificate instead: `SIGN_IDENTITY="Your Certificate Name" ./scripts/build-app.sh --install`.

### Coding agents

The Coding agents tool needs no permission. It follows each agent through that agent's own hook system:

- **Connect…** next to an agent shows the exact file and events it will add, and writes them only when you confirm. Everything else in the file stays as it is. The first time an existing file is changed, a copy is saved beside it as `<file>.notchshelf-backup`.
- Each hook runs a small script, `~/Library/Application Support/NotchShelf/notchshelf-hook`. It passes the event to NotchShelf and returns at once (about 10 ms). It prints nothing and never changes what the agent does.
- NotchShelf listens on `127.0.0.1` only, for requests carrying a secret token stored in Application Support that only your user can read. It listens only while the tool is on, and it can't be reached from the network.
- **Disconnect**, or switching the tool off, takes the hooks back out.
- Codex runs new hooks only after you approve them: open Codex and type `/hooks` once.

## How Now Playing works

Since macOS 15.4, Apple only lets its own signed processes read "Now Playing" data. NotchShelf includes a small helper library, `MediaAdapter/adapter.m`. The system's `/usr/bin/perl`, which is Apple-signed, loads that library, and the library streams the current track to the app as JSON. If a future macOS update blocks this, the Now Playing tab says so and the rest of the app keeps working.

## Project layout

```
Sources/NotchShelf/
  App/         AppDelegate, AppModel (wires everything), menu bar item
  Notch/       Window controller, view model, notch shape and views
  Shelf/       Shelf store, drag & drop, file actions, right-click menu, thumbnails
  Basket/      Global drag and jiggle detection, floating basket
  Media/       Now Playing controller and views
  HUD/         Volume, brightness, battery, Caps Lock, media-key tap
  Clipboard/   History store, views, ⌘⇧Space panel, colour parsing
  Home/        Home screen (Now Playing and calendar widgets)
  Calendar/    EventKit calendar model
  Tools/       Tools framework and tab, focus timer, system stats, coding-agent status
  Settings/    Settings window
  Core/        Settings storage, paths, HUD centre, shortcuts, permissions, local server, @State replacement
MediaAdapter/  The Now Playing helper (Objective-C + perl loader)
scripts/       build-app.sh, make-dmg.sh, make-icon.swift, update-readme-download.py
.github/workflows/build.yml   Builds the DMG, publishes a release and updates the download link on every push
```

## Data locations

- Shelf contents and clipboard history: `~/Library/Application Support/NotchShelf/`. Clipboard images and formatting are in its `Clips` folder.
- Coding agents: the hook script `notchshelf-hook`, plus `server-token` and, while the tool is on, `server-port`, in the same folder.
- Dropped text, images and links, plus results of actions where the original folder isn't writable: `~/Library/Application Support/NotchShelf/Stash/`
- Converted files, ZIPs and similar results are saved next to the original file when that folder is writable.

## Uninstall

1. If you connected any coding agents, switch off Settings › Tools › Coding agents first so their hooks are removed.
2. Quit NotchShelf from its menu bar icon.
3. Delete `/Applications/NotchShelf.app`.
4. Delete `~/Library/Application Support/NotchShelf`.

## Development checks

Two environment variables run built-in checks and then quit. They don't affect normal use.

- `NOTCHSHELF_SELFTEST=1 .build/debug/NotchShelf` runs the file actions on temporary files: convert, compress, OCR, ZIP, PDF and drop import. It also checks the notch's hover and drag logic, the calendar, the tools, video and GIF jobs, the clipboard and the system readers. Each check prints PASS, FAIL or SKIP. Set it to `tools`, `media` or `clipboard` to run just those groups.
  - The agent checks write hook files only in temporary folders, never in your real `~/.claude`, `~/.codex`, `~/.cursor` or `~/.gemini`.
  - The shortcut check presses keys for real, which needs Accessibility. Run it from the installed app with `open -W -n --env NOTCHSHELF_SELFTEST=tools --stdout /tmp/out.txt /Applications/NotchShelf.app`. A copy started from Terminal runs under Terminal's permissions and skips it.
- `NOTCHSHELF_SNAPSHOT_DIR=/tmp/snaps .build/debug/NotchShelf` saves a PNG of each notch state (collapsed, HUDs, expanded tabs, drop zones, basket, clipboard window). Add `NOTCHSHELF_SNAPSHOT_SET=tools` for the Tools set: live activities, the Tools tab, clipboard rows and the Tools and Privacy settings, using made-up agent events and a demo clipboard.
