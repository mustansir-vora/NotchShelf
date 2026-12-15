# NotchShelf

NotchShelf is a notch utility for macOS. It turns the MacBook notch into a file shelf, media player and live-activity display, and adds a floating drop basket and a clipboard manager. On Macs without a notch it shows a Dynamic Island–style pill at the top of the screen instead.

Hovering over the notch opens **Home**, which shows Now Playing next to an interactive calendar, unless something is happening (a recording, a call, a file job), in which case it opens to that. Dragging a file towards the notch opens the **Shelf** (with AirDrop) when it's left of the camera, and **Convert** when it's right of it, where their tabs sit; moving across the middle switches between them.

It is written from scratch in Swift and SwiftUI. Conversions use three small open-source libraries compiled into the app: Yams (YAML), swift-markdown and libwebp. NotchShelf connects to the network only for synced lyrics when you turn them on, and to upload a file when you choose Share Link.

## Download

<!-- download:start -->
**[Download NotchShelf.dmg](https://github.com/mustansir-vora/NotchShelf/releases/download/build-7/NotchShelf.dmg)**: build 7, from commit [`209f8b0`](https://github.com/mustansir-vora/NotchShelf/commit/209f8b0165495466590fa3f1ed19a180cab9b65a), built 15 December 2026.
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
| **Home** | This is the main screen and opens when you hover. On the left, Now Playing shows the album art, a progress bar you can drag to seek, and play/pause/next/previous. On the right, a horizontal day wheel turns like the iPhone alarm picker. Hold the pointer on the arrow at either end to spin it: it starts slowly and speeds up the longer you stay, moving the pointer back the other way slows it down, and moving off the arrow lets it coast to a stop on a whole day. You can also swipe or scroll over it. Every day that passes gives a haptic tick. The selected day's events are listed below the wheel. Today and the selected day are highlighted in your accent colour (see **Colour** under Settings). Click a day to jump to it, or click an event to open it in Calendar. The toggle in the calendar's header switches to a month view: the whole month replaces the wheel and the events list and fills the card, with a dot on days that have events. Change month with the header arrows or by scrolling over the grid, and click a selected day again to see its events. The view you pick is remembered. The split follows playback: while a track is playing, Now Playing takes three quarters of the width and the calendar shrinks to a compact strip; while it is paused, the two share the width equally; once the player is closed, Now Playing becomes a quarter-width tile and the calendar gets three quarters. A skip between tracks doesn't count as a pause. You can switch to "open the last used view" in Settings. |
| **Notch shelf** | Drag files onto the left half of the notch to keep them there (the right half is Convert), and drag them back out to any app or folder. Selecting several files and dragging them out together works too. The shelf is saved between launches. |
| **Shelf layout** | AirDrop is on the left and storage is on the right, and both are always visible. Drop files on either one, or drag shelf files onto AirDrop. Clicking AirDrop sends the selected files, or all of them if none are selected. The zone under your pointer lights up while you drag. |
| **Floating basket** | Shake (jiggle) the pointer left and right while dragging to bring up a basket under the cursor. You can drop files into it, drag them out again, AirDrop them or move them to the shelf. The basket closes once it's empty. |
| **File actions** (right-click) | Open, Quick Look, Show in Finder, Copy, Copy Path, Share, AirDrop, remove image backgrounds, copy text out of images and PDFs (OCR), compress to and extract archives, rename, move, copy, and move to Trash. **Convert to ▸** and **Tools ▸** list every conversion that fits the selected files (see Convert below). **Save to Downloads** copies items there in one click; you can pick another folder in Settings › Shelf. Long jobs show a progress ring beside the notch, and clicking it cancels them. |
| **Convert** | Converts documents, PDFs, images, video, audio, data and archives, all on your Mac. Drop files on the notch's **Convert** tab, click a format (or pick a tool from its **Tools** menu) and set its options, and the results are saved next to the originals and put on the Shelf. The same conversions are in the Shelf's right-click menu. **Documents:** Word, RTF, ODT, HTML, Markdown, EPUB, text and PDF into each other; Word, PowerPoint and Excel through Pages, Keynote and Numbers when installed, or LibreOffice. **PDF:** merge, split, pick or reorder pages, rotate, compress, add or remove a password, page numbers, **make a scanned PDF searchable** (OCR), and pages to images. **Images:** PNG, JPEG, HEIC, AVIF, WebP (still and animated), TIFF, GIF, BMP, ICO, ICNS, PSD, TGA, OpenEXR, JPEG 2000 and PDF; SVG input; resize, compress, strip location, app icon and favicon sets, QR codes. **Video:** MP4, HEVC, MOV, ProRes, GIF, animated PNG and WebP; size presets, a target file size, trim, speed, mute, rotate, flip, crop, merge, frames, burned-in subtitles and slideshows. **Audio:** M4A, Apple Lossless, WAV, AIFF, FLAC, Opus, ringtones and audiobooks; trim, fade, even out loudness, mono, merge; **transcribe** to text or subtitles, and **read text aloud** to a file. **Data:** CSV, TSV, JSON, JSON Lines, YAML, TOML, XML, property lists, Excel, Markdown and HTML tables, SQL inserts, vCard, iCalendar, SRT and WebVTT. **Archives:** zip (with or without a password), 7z, tar, tar.gz, tar.bz2, tar.xz, disk images (optionally AES-256 encrypted), and extracting all of those plus RAR and ISO. WebM, MKV, AVI and MP3 need [ffmpeg](https://ffmpeg.org) (`brew install ffmpeg`); the menus show what each needs. The **Data workspace** is a window that converts text as you type (JSON, YAML, TOML, CSV and the text tools), with the line and column of any error. |
| **Share links** | Right-click shelf files and choose **Share Link ▸** to upload them and copy a link that expires. By default the file is encrypted on your Mac (AES-256) and uploaded to [Litterbox](https://litterbox.catbox.moe), a free host that deletes it after 1 hour to 3 days; the key is only in the link's `#` part, which browsers never send to a server, so the host can't open the file. The link opens a small page that downloads and decrypts it in the browser. Or connect your own **Cloudflare R2** bucket in Settings › Shelf: files go straight to your bucket and the signed link stops working after 1 to 7 days. Several files are zipped into one link, and Settings › Shelf lists your links so you can copy them again or delete an R2 file early. |
| **Anything droppable** | Files, file promises (Photos, Mail), and images, links and text from browsers. Images, links and text are saved as files in the stash folder. |
| **Now Playing** | Works with Music, Spotify, YouTube Music in a browser, and anything else that reports Now Playing to macOS. |
| **Live activities** | While something plays, the collapsed notch shows the album art and an equalizer tinted to the artwork. Tools can show things there too. When several want the space, the most urgent wins: a screen recording's red timer, then dictation, a call's mic state, a running focus timer or a file job's progress, then a coding agent that needs you, then music, then a working agent, the CPU readout and the shelf count. HUDs always come first. |
| **HUDs** | Volume, brightness, charger connected or disconnected, low battery and Caps Lock appear in the notch. There are three styles: **Linear** shows an icon and a slim bar, **Hierarchical** shows an icon that fills with the level plus a percentage, and **Notch expands** grows the notch into a panel with a full-width bar. Each style has **Glowing effect**, **Use the system accent colour** and **Show percentage** toggles. With the percentage off, a short level bar takes its place. The app can optionally replace the system volume and brightness pop-ups. |
| **Haptic feedback** | The trackpad taps when hovering opens the notch, when a dragged file moves over a drop zone, when files land, when the basket appears, for every day you swipe the calendar wheel past, and when a focus timer phase ends or a coding agent needs you. Clicks get no extra tap, since a Force Touch trackpad's click is already one. This needs a Force Touch trackpad. |
| **Clipboard manager** | Keeps a history of text, links, images and files, with search. **Pin** items to keep them at the top; pinned items are never trimmed or cleared. Formatted text keeps its formatting when you paste it back, or press **⌥↩** to paste plain text. Colours such as `#1E90FF`, `rgb(…)` and `hsl(…)` show a swatch and can be copied as hex or RGB. You can copy text out of an image clip (OCR). Password managers' concealed items are skipped, and you can list apps whose copies are never kept (Keychain Access and Passwords to start with), or right-click an item to stop keeping copies from its app. Press **⌘⇧Space** (you can change it) to open it, use **↑↓** and **↩** to pick an item, **⌘1–9** to pick quickly, and **⌘P** to pin. Picking an item copies it and, when the cursor is in something that takes a paste, pastes it there too. Right-click a text item for **Transform ▸**: beautify or minify JSON, convert between JSON, YAML, TOML, XML and CSV, Markdown and HTML, change case, sort or dedupe lines, Base64, URL and HTML encoding, hashes, JWT and Unix time decoding, and more. The result is copied. |
| **Tools** | Modules you switch on in Settings › Tools. Each runs only while it's on. The focus timer, system stats and coding agents share the notch's **Tools** tab; screen capture, window snapping, dictation, meeting controls and Convert each get a tab of their own, right of the camera, with their options laid out there (the meeting tab gives all its room to the call; its options are in Settings). **Focus timer**: focus and break cycles with a ring and countdown beside the notch, a sound and haptic at the end, pause, skip, reset and an optional shortcut. It counts from an end time, so it stays exact through sleep. **System stats**: CPU, memory, network and disk with small graphs, sampled once a second only while the tile is open or the optional CPU readout beside the notch is on. **Coding agents**: shows whether Claude Code, Codex, Cursor or Antigravity is working, needs your permission or an answer, or is done, per project. Clicking a session brings its app forward. **Screen capture**: screenshots of an area, a window or the screen, and screen recordings (optionally with the Mac's sound and your microphone), that land on the shelf. Pick an area or window like macOS's own tool: drag, press Space for a window, Return for the whole screen. While recording, a red timer sits beside the notch and clicking it stops. Screenshots you take with ⌘⇧3/4/5 can go on the shelf too. Files are saved in `~/Pictures/NotchShelf`. **Window snapping**: drag a window to an edge or corner for halves, quarters, thirds or the full screen, with a preview, or use ⌃⌥ shortcuts (arrows, U/I/J/K, D/F/G, E/T, Return, C). Dragging a snapped window away gives it back its size. **Dictation**: hold ⌥⇧Space (or tap it to start and stop) and speak; the words are typed where your cursor is. It uses Apple's on-device dictation model on macOS 26 and later, with punctuation, and nothing is sent online. **Meeting controls**: during a Zoom, Teams, Webex, Slack, Discord, FaceTime or Google Meet call, the notch shows the call and offers mute and camera buttons that use the app's own menus, shortcuts and call controls. The buttons change the moment you press them and then follow the app, including changes made in the app itself; the camera button follows whether the camera is running. Calls are noticed on any microphone, AirPods and headsets included, and also when the call app opens after its call has already taken the mic (as when a FaceTime call is answered from a notification): while there's no call, the tool also looks again whenever an app opens or comes forward, and every two seconds. For FaceTime the notch also has Add People, Desk View, Captions (lit while on, press again to stop), Share Screen and End. The camera, Add People, Desk View and Share Screen go through macOS's own Audio and Video Controls panel (the camera in the menu bar during a call), so they work with FaceTime behind other windows, in the Dock or hidden, without bringing it forward or moving the pointer. That panel (and, for Share Screen, macOS's sharing picker) has to open for a moment; with Screen & System Audio Recording allowed, a still picture of the screen covers it meanwhile, so all you see is the change itself. The notch stays live above the picture. You can switch this off in Settings › Tools. Add People comes up on its own in the middle of the screen, even with FaceTime in the Dock or hidden: the call window waits hidden behind it, and goes back where it was once you close it. Share Screen shares your whole screen straight away, with no picker to answer, and turns into a purple Stop Sharing button that ends the share. It also turns into Stop Sharing when you start sharing in FaceTime itself, and back when you stop sharing there. Captions and End aren't in that panel, so they use FaceTime's own call controls, which FaceTime shows only while the pointer is over its window: FaceTime comes forward, the pointer visits the call for a moment and comes straight back, with the notch held open, and FaceTime then goes back as it was. **Synced lyrics**: the words of the song, in time, under the song in Now Playing on Home. Only the song's title, artist, album and length are sent to the free LRCLIB database, and answers are cached. |
| **Messages** | A tool with its own tab. New iMessages and texts appear beside the notch with an unread count, and as a short banner in the notch. The tab lists your recent conversations and the latest messages, and you can reply there; the Messages app sends it. **WhatsApp and Telegram** can't be sent to by other apps, so you type a draft and NotchShelf opens the chat with it filled in for you to send. **Banner replies (experimental, off by default)**: when another app's notification banner appears, reply to it from the notch; if the banner can't take the reply, it's copied and the app opened. |
| **Settings** | **Colour**: everything highlighted in the notch, the basket and the clipboard window (buttons, switches, selections, drop zones, progress, recording, the calendar and the HUD) uses your Mac's accent colour; switch it off for red (the HUD turns white). Warnings such as a muted microphone stay red, and the Capture tab's screenshot and record buttons stay white. Also: launch at login, open on hover or on click, which view hovering opens, hover delay, haptics with a test button, HUD style with live previews, calendar access, basket sensitivity, a toggle for each feature, recordable shortcuts, and a menu bar icon. The **Privacy** page lists every permission something you've switched on uses, with its state and a button to grant it. |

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
- **Paste the item where the cursor is, too** (clipboard), which checks for a text field and sends ⌘V for you.

Some tools need more, and ask when you first use them. Settings › Tools shows each one's state with a button to fix it:

- **Screen capture** needs **Screen & System Audio Recording**, plus the **Microphone** if you record your voice.
- **Window snapping** and **Meeting controls** need **Accessibility**, to move windows and to press the call app's menus, shortcuts and call controls. Meeting controls also use **Screen & System Audio Recording**, if you allow it, to hide macOS's call panel while FaceTime's buttons use it.
- **Dictation** needs the **Microphone**, and **Accessibility** to type the words for you. Without Accessibility it copies them instead. Before macOS 26 it also needs **Speech Recognition**.
- **Convert** asks for **Automation** the first time it uses Pages, Keynote or Numbers (you can switch that off in its settings), and **Speech Recognition** before macOS 26 to transcribe.
- **Messages** needs **Full Disk Access** to read the Messages database (read-only; nothing leaves the Mac), **Contacts** to show names (optional), and **Automation** for Messages the first time you send a reply. Banner replies need **Accessibility**.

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
  Tools/       Tools framework and tab, focus timer, system stats, coding-agent status,
               screen capture, window snapping, dictation, meeting controls, lyrics
  Convert/     Conversion registry and job queue, data formats, text tools, document, PDF,
               image, video, audio and archive converters, outside engines, Convert tab,
               Data workspace
  Share/       Share-link encryption, Litterbox and R2 uploads, link list and settings
  Messages/    Messages database reader, replies, WhatsApp and Telegram drafts, banner replies,
               Messages tab
  Settings/    Settings window
  Core/        Settings storage, paths, HUD centre, shortcuts, permissions, local server, @State replacement
MediaAdapter/  The Now Playing helper (Objective-C + perl loader)
Resources/     Info.plist, and MeetingIcons: the call apps' own icons (from their App Store
               listings), shown in the Meetings tab when an app isn't installed. They belong to
               their makers and are used only to name the apps.
docs/share/    The page share links open; it decrypts the file in the browser (served by GitHub Pages)
scripts/       build-app.sh, make-dmg.sh, make-icon.swift, update-readme-download.py
.github/workflows/build.yml   Builds the DMG, publishes a release and updates the download link on every push
```

## Data locations

- Shelf contents and clipboard history: `~/Library/Application Support/NotchShelf/`. Clipboard images and formatting are in its `Clips` folder.
- Coding agents: the hook script `notchshelf-hook`, plus `server-token` and, while the tool is on, `server-port`, in the same folder.
- Screenshots and screen recordings: `~/Pictures/NotchShelf`. Cached lyrics: the `Lyrics` folder in Application Support.
- Dropped text, images and links, plus results of actions where the original folder isn't writable: `~/Library/Application Support/NotchShelf/Stash/`
- Converted files, archives and similar results are saved next to the original file when that folder is writable, and never replace it.
- Share links you've made: `shared-links.json` in Application Support. Your R2 secret key: the login keychain, as "NotchShelf Cloudflare R2".

## Uninstall

1. If you connected any coding agents, switch off Settings › Tools › Coding agents first so their hooks are removed.
2. Quit NotchShelf from its menu bar icon.
3. Delete `/Applications/NotchShelf.app`.
4. Delete `~/Library/Application Support/NotchShelf`.
5. If you set up Cloudflare R2, delete "NotchShelf Cloudflare R2" in Keychain Access.

## Development checks

Two environment variables run built-in checks and then quit. They don't affect normal use.

- `NOTCHSHELF_SELFTEST=1 .build/debug/NotchShelf` runs the file actions on temporary files: convert, compress, OCR, ZIP, PDF and drop import. It also checks the notch's hover and drag logic, the calendar, the tools, video and GIF jobs, the clipboard and the system readers. Each check prints PASS, FAIL or SKIP. Set it to `tools`, `media`, `clipboard`, `phase2`, `phase3` or `convert` to run just those groups; `matrix` and `picker` run only when named. `phase2` covers screen capture, window snapping, dictation, lyrics and meeting controls; its screen tests skip while the display is asleep or locked. `convert` runs every converter on files it makes itself. `matrix` goes further: it makes about 70 dummy files (every kind the converter reads, plus damaged, empty and oddly named ones), runs every conversion each file is offered with each option that matters, feeds every new format back in, and tries pairs, threes and mixed selections. It checks each result opens as its format and kept what it should, that damaged files are turned down with a reason, that originals are never changed and that nothing hangs. When ffmpeg and LibreOffice are installed it makes real WebM, MKV, Ogg, MP3 and Office files with them and checks those conversions too. It takes about five minutes; set `NOTCHSHELF_MATRIX_REPORT` to a path for a tab-separated report and `NOTCHSHELF_MATRIX_KEEP=1` to keep the files. Copies go to the test, not the clipboard. A test or snapshot run keeps its own shelf and clipboard history, so it can run next to the copy you use without writing over yours. `testvideo` makes a 20-second test video ten times and times each, to tell a slow encoder from a stuck one. `picker` opens the Convert tab's Tools menu and picks an item with events sent to the app, without moving the pointer. `phase3` checks share links against a fake network (nothing is uploaded), including the decrypt page itself in WebKit, and Messages against a made-up database (nothing is sent).
  - Checks that drag the real pointer, press shortcut keys or type into another window run only with `NOTCHSHELF_TEST_INPUT=1`, so start them only when nobody is using the Mac. The Pages, Keynote and Numbers checks run only with `NOTCHSHELF_TEST_IWORK=1`, because macOS asks for Automation permission.
  - The agent checks write hook files only in temporary folders, never in your real `~/.claude`, `~/.codex`, `~/.cursor` or `~/.gemini`.
  - The shortcut check, and the `phase2` checks that snap a real window, type dictated text and press a call app's shortcut, need Accessibility. Run it from the installed app with `open -W -n --env NOTCHSHELF_SELFTEST=tools --stdout /tmp/out.txt /Applications/NotchShelf.app`. A copy started from Terminal runs under Terminal's permissions and skips it.
  - `meetings` runs the meeting checks that need no call. `meetinglive` tests the calls in progress right now, so join one first: it presses NotchShelf's own mute and camera buttons twice each, times when the notch and then the app change, and checks they agree. Add `NOTCHSHELF_MEETING_APP=FaceTime` for one app, `NOTCHSHELF_MEETING_WINDOWS=1` to press mute and camera with the call window behind another app, minimised and hidden (checking each reaches the call and the window goes back as it was), `NOTCHSHELF_MEETING_ACTION="Share Screen"` (or another button's title) to press just that button and close what it opened, `NOTCHSHELF_MEETING_ACTIONS=1` to also try the app's extra buttons (captions on and off, screen sharing and adding people, each closed again; End and Desk View are only looked for), `NOTCHSHELF_MEETING_COVER=1` to open and close macOS's call panel under the cover, pressing nothing in it, checking every 10 ms that the cover is up before the panel shows and hides all of it, and that the cover looks the same as the screen, `NOTCHSHELF_MEETING_LOOKOUT=1` to make the tool miss the call once and check it finds it again by itself (no buttons are pressed), `NOTCHSHELF_MEETING_ADDCENTRE=1` to press Add People with FaceTime in the Dock, behind another app and hidden, checking its sheet comes up alone in the middle of the screen and FaceTime goes back as it was once it's cancelled, `NOTCHSHELF_MEETING_PANEL=1` to switch the camera off and on and press Add People through macOS's Audio and Video Controls panel, checking the pointer and the call window never move and your app stays in front, `NOTCHSHELF_MEETING_FOCUS=1` to share and stop through the notch with the test's own empty window picked instead of the screen, checking your app stays in front, `NOTCHSHELF_MEETING_PHOTO=1` to photograph the open Meeting tab, `NOTCHSHELF_MEETING_SHARESTOP=1` to share your whole screen with the notch for a few seconds and stop it with Stop Sharing (checking the share really starts and stops, with no picker left open and the pointer still), then share an empty test window of the test's own from FaceTime itself and stop it from FaceTime and from the notch, and check cancelling FaceTime's picker leaves the button alone, `NOTCHSHELF_MEETING_SCREEN=1` to photograph the open notch just after each press, `NOTCHSHELF_MEETING_READONLY=1` to only list each call's controls, `NOTCHSHELF_MEETING_MINIMIZE=1` to send the call window back to the Dock afterwards, and `NOTCHSHELF_MEETING_DIR` for the screenshots. It mutes and unmutes your real call, moves the pointer over FaceTime when its controls are hidden, and with `SHARESTOP` shares your screen and clicks in the sharing picker, so run it from the installed app when that's fine, in a call with nobody else in it for `SHARESTOP`.
- `NOTCHSHELF_SNAPSHOT_DIR=/tmp/snaps .build/debug/NotchShelf` saves a PNG of each notch state (collapsed, HUDs, expanded tabs, drop zones, basket, clipboard window). Add `NOTCHSHELF_SNAPSHOT_SET=tools` for the Tools set: live activities, the Tools tab, clipboard rows and the Tools and Privacy settings, using made-up agent events and a demo clipboard. `NOTCHSHELF_SNAPSHOT_SET=phase2` renders the Phase 2 tabs, Home with lyrics from a made-up song, the recording, dictation and call activities, and their settings. `NOTCHSHELF_SNAPSHOT_SET=convert` renders the Convert tab with files and options, a finished job, the Data workspace and the Convert settings. `NOTCHSHELF_SNAPSHOT_SET=phase3` renders the Messages tab with made-up chats and the Share links settings.
