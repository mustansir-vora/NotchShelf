# NotchShelf roadmap

A plan for bringing the rest of the feature list into NotchShelf. Written 11 December 2026,
against build 3 plus the YouTube Music fix, on a Mac running macOS 27.2.1 (Apple M5).

Everything here is NotchShelf's own design and naming. No other app's code, names or assets
are used, so the share-link feature is just "Share link", phone sync is "Phone sync", and the
toggleable modules are "Tools".

Sizes are rough: **S** is a few hours, **M** a day or two, **L** several days.

> **Status, 11 December 2026: Phases 0, 1 and 2 are built, and so are the conversion tools.**
> Phase 2 adds screen capture and recording, window snapping, dictation, meeting controls and
> synced lyrics. Per-app volume and the queue were dropped (your call, 11 December). The
> conversions are described in [CONVERSIONS.md](CONVERSIONS.md). Phase 3 (share links and
> message replies) is built too. What was built, and where it differs from the plan, is under
> "Built" at the end of sections 3 to 6.

## 1. Where things stand

| Area | Already in NotchShelf | Still to build |
|---|---|---|
| Shelf and floating basket | Drag in and out, AirDrop and storage zones, jiggle-to-open basket, move or copy to a folder, zip and unzip, **share links that expire** | — |
| File and media actions | **Convert tab and Convert to ▸ / Tools ▸ menus** for documents, PDF, images, video, audio, data and archives (see [CONVERSIONS.md](CONVERSIONS.md)); remove background; OCR; **Save to Downloads** | — |
| Clipboard manager | Text, links, images and files; search; **pins**; **rich text**; **colour swatches**; **per-app exclusions**; OCR; panel with a shortcut you can change; **picking an item pastes it where the cursor is**; **Transform ▸** menu and **Data workspace** | — |
| Phone sync | — | Skipped for now (decided 11 Dec) |
| Media | Now Playing, seek, transport, live activity, **synced lyrics** | Queue and per-app volume dropped (decided 11 Dec) |
| Calls and messages | **Mic and camera controls** for Zoom, Teams, Webex, Slack, Discord, FaceTime and Meet; **iMessage replies, WhatsApp and Telegram drafts, banner replies (experimental)** | — |
| Toggleable tools | Tools framework; focus timer, system stats, coding-agent status; **screen capture and recording, window snapping, dictation, meeting controls**, each in its own notch tab | — |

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

Per-app volume and the queue were planned here too, and dropped on 11 December 2026.

### Built (11 December 2026)

Five new tools, each off until switched on in Settings › Tools.

**The notch's tabs.** The focus timer, system stats and coding agents still share the Tools
tab, which now fits without scrolling. Screen capture, window snapping, dictation, meeting
controls and Convert each get a tab of their own, to the right of the camera, with their
options laid out there instead of only in Settings. Opening the notch goes to whatever is
happening now (a recording, dictation, a call, a timer, an agent, a conversion, or music on
Home); with nothing happening, it opens Home or the last view, as set in Settings.

- **Screen capture.**
  - Screenshots of an area, a window or the whole screen, through ScreenCaptureKit.
    - Picking works like macOS's own tool: drag for an area, Space for a window, Return for
      the screen, Escape to cancel.
    - NotchShelf's own windows never appear in captures.
    - Window shots get an optional soft shadow, and colours match macOS's own screenshots.
  - Recordings of an area, a window or the screen, optionally with the Mac's sound, the
    microphone (macOS 15+) and highlighted clicks (macOS 15+).
    - The notch shows a red timer, and clicking it stops the recording.
    - Results go on the shelf and into `~/Pictures/NotchShelf`.
  - An option adds screenshots taken with ⌘⇧3/4/5 to the shelf.
  - **Differs from the plan:** recording uses one path on every macOS version (frames straight
    into a movie writer) instead of a separate macOS 15 recorder.
- **Window snapping.**
  - Halves, quarters, thirds, two-thirds, fill and center, with an optional gap.
  - Dragging to an edge or corner shows a preview, and a snapped window dragged away gets its
    size back.
  - Shortcuts use ⌃⌥ with arrows, U/I/J/K, D/F/G, E/T, Return, C and Delete (restore).
  - The notch tile has a button per layout.
  - macOS 15+ has its own edge tiling, on by default. Settings warns when both are on, and
    the bottom edge (thirds) is left to NotchShelf since macOS doesn't use it.
- **Dictation.**
  - Hold ⌥⇧Space and speak, or tap it to start and tap again to stop.
  - On macOS 26+ it uses Apple's on-device dictation model, with punctuation; the model
    downloads once per language. macOS 14–25 use the older on-device recogniser.
  - The words appear in the notch as you speak and are typed where the cursor is. The
    clipboard is put back afterwards, and the dictated text is kept out of clipboard history.
- **Meeting controls.**
  - Core Audio says when the microphone is in use; only then does NotchShelf check which app
    has it.
  - Zoom, Teams, Webex, Slack, Discord, FaceTime and Google Meet (a browser tab titled Meet)
    are recognised.
  - Mute and camera buttons press each app's own shortcut and hand the focus back. Zoom's
    menus also show whether it's muted.
  - An optional setting makes a click on the notch mute.
  - **Not tested against live calls:** the shortcut delivery is tested on a stand-in window,
    but each app's own response needs a real call. FaceTime has no shortcuts, so it only shows
    the call.
- **Synced lyrics.**
  - Looks the song up on LRCLIB by title, artist, album and length. It retries with a tidied
    title (no "(Official Video)", no "- Topic") and then by search, matching the length.
  - The current and next lines scroll in time under the song in Now Playing on Home. There is
    no separate lyrics tile or tab.
  - Answers are cached on disk; "not found" is retried after three days.

**Clipboard.** Clicking an item or pressing Return copies it and, when the cursor is in a
text field or editor that takes a paste, pastes it there too. It checks the focused element
through Accessibility and falls back to whether the app's own Edit › Paste is enabled.

**Checks to try on real hardware:**
- Area and window picking.
- A real Zoom or Teams call.
- Dictation into a few apps, such as Notes, a browser and Slack.
- The self-tests that drag the real pointer and type (`NOTCHSHELF_TEST_INPUT=1`), run while
  nobody is using the Mac.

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

### Built (11 December 2026)

**Share links.** Right-click shelf files › **Share Link ▸**.
- **Litterbox (default).** The file is encrypted on the Mac with AES-256-GCM, in 1 MiB
  records that can't be reordered, dropped or cut off unnoticed, under a new random key per
  file. The upload carries no file name. The link is
  `…/share/#l/<file>/<key>`: the part after `#` never reaches a server.
  - The decrypt page is `docs/share/index.html`: one static file with no outside scripts and
    a content policy that only lets it fetch from Litterbox. It downloads the file, decrypts it
    with WebCrypto and offers it as a download; it never opens the file in the page.
  - Litterbox allows any site to fetch its files (checked: it sends
    `Access-Control-Allow-Origin: *`). Where a network blocks Litterbox, the page offers the
    encrypted file to download by hand and decrypts it when it's dropped on the page.
  - Expiry: 1, 12 or 24 hours, or 3 days. The first upload explains Litterbox once.
  - **To do on your side:** enable GitHub Pages for the repository (Settings › Pages › Deploy
    from a branch › `main`, folder `/docs`). Until then links point to a page that isn't up. Another address can be set in Settings › Shelf.
- **Your Cloudflare R2 bucket.** Uploads go to `notchshelf/<random>/<name>` in your bucket
  and the link is signed (SigV4) for 1, 3 or 7 days. A button checks the keys and adds a rule
  that deletes uploads after 3 days, but only to a bucket with no lifecycle rules of its own,
  since setting rules replaces all of them. The secret key is kept in the keychain. Removing an
  R2 link deletes the file.
- Several files, or a folder, are zipped into one link. Settings › Shelf lists the links until
  a day after they expire. Clicking the progress ring cancels an upload.
- **Not checked live:** no real upload was made while building this. Everything was tested
  against a fake network, the signing against AWS's published examples, and the decrypt page
  in WebKit on files encrypted by the app.

**Messages** (a tool with its own tab, off until switched on).
- Reads `~/Library/Messages/chat.db` read-only with Full Disk Access, checking for new rows
  every 2 seconds while the tool is on. Text stored only in `attributedBody` is read by a small
  parser rather than unarchiving, which can crash on bad data.
- New messages show beside the notch with the unread count, which clears when they're read
  on any device, and as a short banner (who and what, or only who).
- The tab shows recent conversations and the latest messages. Replies go through the Messages
  app by AppleScript, with the text passed as an argument so nothing in it can change the
  script. Names come from Contacts when allowed.
- **WhatsApp and Telegram drafts:** a phone number (or a Telegram @username) and text open the
  chat with the text typed in, in the app if it's installed, else on the web.
- **Banner replies (experimental, off by default):** Notification Center's banners are read
  through Accessibility. The reply is typed through the banner's own Reply field. If that
  can't be done, the reply is copied and the app brought forward.
- **Not checked live:** no message was sent while building this, and banner replies were
  tested on a made-up accessibility tree. Try a reply to yourself and a WhatsApp banner.

## 7. Suggested order

1. Phase 0, then Phase 1. Done.
2. Phase 2 and the conversion tools in [CONVERSIONS.md](CONVERSIONS.md). Done.
3. Phase 3: share links, iMessage replies and drafts, banner replies. Done; needs the live
   checks listed under "Built" in section 6.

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
