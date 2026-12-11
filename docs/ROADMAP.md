# NotchShelf roadmap

A plan for bringing the rest of the feature list into NotchShelf. Written 11 December 2026,
against build 3 plus the YouTube Music fix, on a Mac running macOS 27.2.1 (Apple M5).

Everything here is NotchShelf's own design and naming. No other app's code, names or assets
are used, so the share-link feature is just "Share link", phone sync is "Phone sync", and the
toggleable modules are "Tools".

Sizes are rough: **S** is a few hours, **M** a day or two, **L** several days.

> **Status, 11 December 2026: Phase 0 and Phase 1 are built** and pass 126 self-tests, plus the
> real key-press check run from the installed app. What was built, and where it differs from
> the plan, is under "Built" at the end of sections 3 and 4. Phase 2 is next.

## 1. Where things stand

| Area | Already in NotchShelf | Still to build |
|---|---|---|
| Shelf and floating basket | Drag in and out, AirDrop and storage zones, jiggle-to-open basket, move or copy to a folder, zip and unzip | Temporary share links |
| File and media actions | Convert to PNG, JPEG, HEIC, TIFF, **BMP, GIF**; compress images; **video presets, Make GIF, Extract Audio**; remove background; OCR; combine into PDF; **Save to Downloads** | — |
| Clipboard manager | Text, links, images and files; search; **pins**; **rich text**; **colour swatches**; **per-app exclusions**; OCR; ⌘⇧Space panel (**shortcut can be changed**); auto-paste | — |
| Phone sync | — | Skipped for now (decided 11 Dec) |
| Media | Now Playing, seek, transport, live activity. **Open now launches YT Music** (fixed today) | Synced lyrics, queue, per-app volume |
| Calls and messages | — | Mic and camera controls for Zoom, Teams and Meet; message replies |
| Toggleable tools | A toggle per feature in Settings; **Tools framework and tab; focus timer, system stats, coding-agent status** | Window snapping, screenshots and recording, dictation |

**Lock Screen controls need no work.** The Mac Lock Screen already shows Now Playing for any
player that reports to macOS, YT Music included. Apps can't add their own controls there.

## 2. What "seamless and smooth" means here

These rules apply to every phase:

- **Nothing runs unless it's turned on.** Each tool starts when its toggle goes on and stops
  completely when it goes off. No timers, monitors or servers run for tools that are off.
- **Permissions are asked at the moment they're needed**, with one sentence saying why, never
  all at launch. Settings shows each permission's state with a button to fix it.
- **Nothing leaves the Mac unless you ask.** Share links upload only the file you pick.
  Lyrics send only the song's title, artist and length. Phone sync stays on your Wi-Fi.
- **Performance budget:** under 1% CPU at idle with every tool on, animations at the display's
  full refresh rate, and the notch opening in the same time it takes today.
- **Every feature ships with self-tests** for its logic and snapshots of its UI, as the
  calendar and Home features do now. Things only real hardware can show (haptics,
  permissions, a real call) get a short checklist for you to try.

## 3. Phase 0: foundation (M)

The new features hang off this, so it comes first.

1. **Tools framework.** Each tool declares its name, icon, the permissions it needs, a
   start/stop pair, an optional live activity, an optional panel and its own settings.
   - Settings gets a **Tools** page listing every tool with a toggle and its permission state.
   - The notch gets a **Tools** tab: a grid of the tools that are on.
2. **Live activity queue.** The collapsed notch can show one or two things at a time.
   The order of priority is:
   1. recording in progress
   2. a call's mic state
   3. a running focus timer
   4. a coding agent waiting for you
   5. music
   6. the shelf count

   The existing HUDs still pre-empt all of these.
3. **Shortcut manager.** The ⌘⇧Space code becomes a general shortcut service, and each tool's
   shortcuts can be changed in Settings.
4. **Local event server.** A small HTTP server on 127.0.0.1 only, with a random token stored in
   Application Support. Agent hooks and phone sync use it. It runs only while a tool needs it.
5. **Permission centre and Info.plist.** Add usage descriptions for the microphone, speech
   recognition, system audio recording, Apple Events and the local network.
   - macOS 27.3 splits Accessibility into two settings, so the permission centre should send
     you to the right one.
6. **Check that permissions survive updates.** NotchShelf pins its ad-hoc signature to its
   bundle ID, which already keeps Accessibility across rebuilds. Before shipping anything that
   needs Screen Recording, system audio or the microphone, test that those grants survive a CI
   update too.
   - If they don't, the fallback is a self-made signing certificate used for local and CI builds.

### Built (11 December 2026)

- **Tools framework** (`Tools/ToolCore.swift`): each tool has a start/stop pair, its permissions, an
  optional live activity, a tile and its own settings. Settings › Tools lists them with a toggle,
  and the notch's Tools tab shows the ones that are on, three across.
- **Live activities**: the collapsed notch shows the single most urgent one. The order is
  recording 100, call 90, agent just finished 75, focus timer 70, file job 65, agent needs you 60,
  music 50, agent working 40, CPU readout 20, shelf 10, with HUDs ahead of all of them.
  Showing two at once was dropped: the notch's sides are too small to read two things at a glance.
- **Shortcut manager** (`Core/Shortcuts.swift`): every global shortcut is registered there with
  a default. Settings records new ones, warns about clashes and can clear or reset them.
- **Local event server** (`Core/LocalServer.swift`): loopback only, POST only, a 48-character token
  kept in a file only your user can read. It runs only while a tool needs it, and removes its
  port file when it stops.
- **Permission centre** (`Core/PermissionCenter.swift`) and a **Privacy** settings page. Usage
  strings for the microphone, speech recognition and Apple Events are in Info.plist.
  - A Local Network string isn't needed: loopback doesn't ask for that permission.
  - The system-audio string comes with recording in Phase 2.
- **Permissions surviving updates**: confirmed again for Accessibility. After many rebuilds,
  the installed app still posts key events. Screen Recording and the microphone are still to
  check, before Phase 2's recording ships.
- A copy started from Terminal runs under Terminal's permissions, not NotchShelf's. To check a
  permission, launch with `open`.

## 4. Phase 1: quick wins, all on-device

| Feature | How | Size |
|---|---|---|
| **BMP and GIF conversion** | ImageIO writes both. Add them to the Convert Image menu. Animated GIF output from a video goes here too. | S |
| **Video size presets** | AVAssetExportSession presets offered as a submenu: smaller, 1080p, 720p, and audio only. | S |
| **Save to…** | A save panel for any shelf item, and Save to Downloads as a one-click option. | S |
| **Clipboard pinning and rich text** | Pinned items sit at the top and are never trimmed. Keep RTF alongside plain text, show a colour swatch for hex and RGB values, and add a list of apps to ignore. | M |
| **Focus timer** | Work and break cycles with a ring in the collapsed notch, a haptic and sound at the end, and pause, skip and reset. | S |
| **System stats** | CPU, memory, network and disk from Mach and IOKit. A compact tile in Tools, and optional readouts beside the notch. Sampled once a second only while visible. | M |
| **Coding-agent status** | See below. | M |

### Coding-agent status

Each agent reports to NotchShelf's local server through its own hook system. On this Mac,
Claude (desktop app, `~/.claude`) and Antigravity are installed. Cursor and Codex aren't, but
supporting them costs little.

| Agent | Hook | What NotchShelf can show |
|---|---|---|
| Claude Code (terminal, IDE and desktop app) | `~/.claude/settings.json` hooks, which can post straight to an HTTP URL | Session started, **asking for permission** (and approving it from the notch is possible), waiting for input, finished, failed |
| Antigravity | `~/.gemini/config/hooks.json`, command hooks | Started, waiting (when it asks a question), finished |
| Codex CLI | `~/.codex/hooks.json`, command hooks | Started, asking for permission, finished. Codex makes you approve new hooks once in its `/hooks` screen |
| Cursor (now Grok Build) | `~/.cursor/hooks.json`, command hooks | Started, finished. Cursor has no event for its own approval prompts |

- **Command hooks:** for the agents that only run commands, NotchShelf ships a tiny forwarder
  script inside the app that passes the event to the local server.
- **Installing hooks:** turning the tool on shows the exact lines it will add to each file and
  writes them only when you confirm. Turning it off removes them.
- **The notch:** a pulsing dot while an agent works, an amber badge when one needs you, and a
  tick when it's done. The Tools tab lists sessions by project folder, and clicking one brings
  its window forward.

### Built (11 December 2026)

- **Files:** BMP and GIF conversion. Compress Video is a submenu offering 1080p, 1080p HEVC,
  720p and 480p. Make GIF writes 12.5 fps: GIF stores delays in hundredths of a second, so
  12.5 fps keeps the timing exact. It uses the first 15 seconds, at most 480 px wide, and loops.
  Extract Audio saves an M4A, and says so when a video has no sound. Long jobs show a progress
  ring beside the notch.
- **Save to…:** a one-click **Save to Downloads**; the folder can be changed in Settings › Shelf.
  The existing **Copy to…** already gives a folder picker, so no separate save panel was added.
- **Clipboard:**
  - Favourites became **pins**, which are listed first. ⌘P pins and unpins.
  - RTF and HTML are kept beside the text, and **⌥↩** pastes plain text.
  - Colour swatches cover hex (3, 4, 6 and 8 digits), `rgb()`/`rgba()` and `hsl()`/`hsla()`,
    with "Copy as hex" and "Copy as RGB".
  - The per-app exclusion list starts with Keychain Access and Passwords. Right-clicking an
    item can add its app.
- **Focus timer, system stats:** as planned. System stats samples only while its tile is open
  or its readout is on.
- **Coding agents:**
  - Every agent, Claude Code included, uses the same command-hook forwarder rather than Claude
    Code's HTTP hooks, because the server's port can change between launches.
  - The forwarder takes about 10 ms. It is rewritten only when its contents change, because
    macOS checks a new executable on its first run.
  - Connecting asks for confirmation, keeps the rest of the file, backs up the original once,
    and refuses to touch a file that isn't valid JSON. Disconnecting, or switching the tool off,
    removes only NotchShelf's entries.
  - **Not built yet:** approving a Claude Code permission request from the notch. It needs a
    blocking hook that answers for you, which deserves its own careful design.

## 5. Phase 2: system integrations

| Feature | How | Permission | Size |
|---|---|---|---|
| **Window snapping** | Drag a window to an edge or corner for halves, quarters and thirds, with a preview, plus keyboard shortcuts. Uses the Accessibility API to move and resize windows. | Accessibility | M |
| **Screenshots** | Area, window or full screen with ScreenCaptureKit. The result lands on the shelf, ready to drag, annotate or share. | Screen Recording | M |
| **Screen recording** | Full screen, window or area. macOS 15+ records straight to a file, and macOS 14 uses a stream writer. The notch shows a red timer, and clicking it stops the recording. | Screen Recording (macOS may ask again about monthly) | M |
| **Dictation** | Hold a shortcut and speak; the text is typed where your cursor is, or copied. Uses Apple's newer on-device speech model on macOS 26+ and the older on-device recogniser on 14–25. Nothing is sent online. | Microphone, Speech Recognition | M |
| **Meeting controls** | Notices when Zoom, Teams or a Meet tab is using the mic and shows mic and camera buttons in the notch. The buttons press each app's own shortcut (Zoom ⌘⇧A/⌘⇧V, Teams ⌘⇧M/⌘⇧O, Meet ⌘D/⌘E). | Accessibility; Automation for the browser (to find the Meet tab) | M |
| **Synced lyrics** | Looks up the song on LRCLIB by title, artist and length, and scrolls the lines in time on Home. Works with any player, YT Music included. Results are cached, and only the song details are sent. | Network | M |
| **Per-app volume** | A slider per app that's playing sound. Works without installing an audio driver by tapping each app's audio and playing it back at your chosen level (macOS 14.2+; open-source apps do this on 15+). | System Audio Recording | L |
| **Queue** | See the note below. | — | M |

**About the queue:** your YT Music is a Safari web app, and web apps don't expose their queue
to other apps. Showing and editing the queue needs a desktop YouTube Music app with an API.
Pear Desktop (free, open source) has a local API with queue, volume and seek; Kaset (native)
has AppleScript. NotchShelf would detect whichever is installed and show the queue only then.

## 6. Phase 3: share links and message replies

Decided on 11 December 2026:

- **Share links: both hosts.** Encrypted Litterbox by default, and your own Cloudflare R2
  bucket for anyone who sets it up.
- **Phone sync: skipped for now.** Universal Clipboard and AirDrop cover iPhone.
- **Messages: iMessage replies, WhatsApp and Telegram drafts, and experimental replies from
  any app's notification banner.** Banner replies sit behind their own toggle marked
  experimental.

The options as they were weighed:

### Share links that expire after 3 days (L)

NotchShelf has no server, so links need a host. The options:

- **A. Encrypted upload to Litterbox.** Free, no account, and files expire after exactly 72 hours.
  - The file is encrypted on your Mac before upload, and the key lives only in the link.
  - The person you send it to opens a small decrypt page, which can be hosted free on this
    repository's GitHub Pages, and their browser decrypts and downloads it.
  - Downsides: Litterbox is a one-person hobby service, some ISPs block it (Comcast,
    Spectrum, Verizon among others), and its terms forbid commercial use.
- **B. Your own Cloudflare R2 bucket.**
  - Reliable and private. The free tier is 10 GB with free downloads, links can last up to
    7 days, and a rule deletes files after 3.
  - Needs a Cloudflare account and a one-time setup in Settings.
- **C. Both:** A by default, B for anyone who sets it up.

### Phone sync (L to XL)

- **A. A web companion your Mac serves on Wi-Fi.** Nothing to install on the phone: scan a QR
  code, then add it to the Home Screen.
  - Works on iPhone and Android.
  - Sends clipboard items, files, notes and timers both ways, end-to-end encrypted with a key
    from the QR code.
  - Limits: the page has to be open to sync (phones don't let web pages sync in the
    background), and it works only on the same Wi-Fi.
  - Encryption protects against snooping, but full protection against someone tampering with
    your Wi-Fi needs you to install a certificate on the phone once.
- **B. Native iPhone and Android apps.**
  - Background sync and share-sheet support.
  - Costs: a lot more work, and the iPhone app needs the full Xcode app (not installed here).
  - Without a paid Apple developer account ($99 a year), the iPhone app has to be reinstalled
    every 7 days. Android installs work directly from an APK.
- **C. Skip it.** iPhone already has Universal Clipboard and AirDrop.

### Replying to messages (M to L)

- **iMessage can be done properly:**
  - read new messages from the Messages database (needs Full Disk Access)
  - reply through the Messages app's scripting support (needs Automation)
- **WhatsApp and Telegram have no supported way to send.** The best NotchShelf can do is open
  the chat with your reply typed in, for you to press Send.
- **Replying from any app's notification banner** means driving Notification Center through
  Accessibility. One open-source tool does this, but Apple changes that interface between
  versions, typing into the reply field is unconfirmed on recent macOS, and macOS 27.3 shows
  an indicator while it runs. It would be experimental.

## 7. Suggested order

1. Phase 0, then Phase 1. Each shipped feature goes out as its own CI build.
2. Phase 2, starting with screenshots and recording, window snapping and dictation, then
   meeting controls, lyrics and per-app volume.
3. Phase 3: share links (Litterbox first, then R2), then iMessage replies and drafts, then
   banner replies.

## 8. Risks to keep in view

- **Permission resets after updates** (Phase 0, step 6). This is the biggest risk for Screen
  Recording, the microphone and system audio.
- **macOS 27.3** changes Accessibility and Full Disk Access settings; anything that relies on
  them must be checked on 27.3 once it's out.
- **Accessibility-driven features** (window snapping, meeting shortcuts, notification replies)
  can break when Apple or the target app changes its interface. Each one checks its result and
  says so when it can't act, rather than failing silently.
- **Hook formats can change** between agent releases. The forwarder accepts unknown fields, and
  the status only depends on the event name.
