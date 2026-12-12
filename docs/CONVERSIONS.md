# Conversion tools plan

A plan for turning NotchShelf into a full file and data converter: documents, PDF, Office
files, images, video, audio, data formats and archives. Written 11 December 2026.

Everything was checked on this Mac (macOS 27.2.1, Apple M5) before being listed as built in.
Sizes are rough: **S** is a few hours, **M** a day or two, **L** several days.

> **Status, 11 December 2026: built.** Steps C1 to C7 are in, with the decisions in section 11
> taken as recommended. Where the build differs from this plan is listed in section 12. The
> `convert` self-test group runs 140 checks on files it makes itself, and the `matrix` group
> (12 December 2026) runs every conversion on every kind of file it takes. With ffmpeg and
> LibreOffice installed that's 3,526 runs on 92 files of 37 kinds, all passing or rightly
> turning down damaged files, with 7 skipped for Pages, Keynote and Numbers (see section 12).

## 1. Where conversions show up

- **Shelf menu.** Right-click a file (or several) and choose **Convert to ▸**. The menu lists
  only the targets that make sense for what's selected, and works on many files at once.
  - Results land on the shelf next to the original and never overwrite it.
  - A progress ring shows in the notch for long jobs, and clicking it cancels.
- **Convert tab** in the notch. Drop files on it, click a format (each one is a button), or
  pick a tool from the **Tools** menu at the top, and set options such as quality, size, page
  range or trim. The button at the bottom says what it will run, such as "Convert to Word".
- **Clipboard.** Text items get a **Transform ▸** menu (Beautify JSON, JSON to YAML, CSV to
  Markdown table and so on). The result is copied and saved as a new clipboard item.
- **Data workspace.** A small floating window with input on the left and output on the right.
  - Pick the formats, and it converts as you type.
  - Errors show their line and column.
  - Opens from the Convert tab, a clipboard item's menu, or its own shortcut.
- **Detection.** The input type is worked out from the content, not just the file extension.
  So a `.txt` that holds JSON is offered JSON conversions.

## 2. Engines

NotchShelf tries the engines in this order and picks the best one available for each job.

| Engine | Comes with | Covers |
|---|---|---|
| **Built into macOS** | Every Mac | Images (ImageIO), PDF (PDFKit), video (AVFoundation and the hardware encoders), audio (AudioToolbox), Word/RTF/ODT/HTML text (AppKit's text system), HTML and Markdown to PDF (WebKit), OCR (Vision), archives (bsdtar), JSON, plist and XML (Foundation) |
| **Pages, Keynote, Numbers** | Free from Apple; installed on this Mac | The best free quality for Word, PowerPoint and Excel files. Driven in the background by AppleScript: open, export, close. macOS asks once per app for Automation permission |
| **LibreOffice** | Free download, used if installed | Old `.doc`, `.ppt` and `.xls` files, OpenDocument files, Visio and Publisher files, and Office conversions on Macs without Pages or Keynote |
| **ffmpeg** | Free; see decision 1 | WebM, MKV, WMV, FLV and old AVI codecs; MP3 encoding; AV1 and VP9 |

When a conversion needs an engine that isn't installed, the menu still shows it with a
**Get…** button and one line on what to install, rather than hiding it.

## 3. Documents and PDF

| From | To | Engine | What to expect |
|---|---|---|---|
| Word (.docx, .doc) | PDF | Pages, LibreOffice, else built in | Pages and LibreOffice: close to what Word prints. Built in: text, styles, lists, tables and images, but no headers, footers, columns or text boxes |
| Word | Plain text, RTF, HTML, ODT, Markdown | Built in | Good. Markdown keeps headings, lists, bold, italic, links and tables |
| PDF | Word (.docx) | Built in | Editable text with fonts, sizes, bold and italic, paragraphs and images, and OCR for scanned pages. Not a layout copy: columns and positioned art become ordinary flowing text. No free engine matches Acrobat here |
| PDF | Text, Markdown, HTML, RTF | Built in | Good for text-based PDFs; scanned pages go through OCR |
| PDF | PNG, JPEG, HEIC (one per page) | Built in | Exact, at a resolution you choose (72 to 600 dpi) |
| PowerPoint (.pptx, .ppt), Keynote | PDF, images per slide, video, PowerPoint ⇄ Keynote | Keynote, else LibreOffice | Keynote: very close, and can export the deck as a video. LibreOffice: good. Nothing built in can draw slides |
| Excel (.xlsx), CSV | CSV per sheet, JSON, Markdown table | Built in | `.xlsx` is zipped XML, so values are read directly. Formulas give their saved results |
| Excel (.xlsx, .xls), Numbers | PDF | Numbers, else LibreOffice | Close to what Excel prints |
| CSV, JSON | Excel (.xlsx) | Built in | One sheet per table, numbers and dates typed, bold header row |
| Pages, Keynote, Numbers files | Word, PowerPoint, Excel, PDF | Pages, Keynote, Numbers | Very close |
| Markdown | PDF, HTML, Word, RTF | Built in | Tables, task lists, code blocks and images, in a clean print style |
| HTML, web archive | PDF, Markdown, Word, text | Built in | Good for articles and docs. HTML to Markdown keeps structure, not styling |
| EPUB | Text, Markdown, HTML, PDF | Built in | Text and images in reading order |

**PDF tools** (all built in): merge, split into pages, extract a page range, reorder and rotate
pages, compress, add or remove a password, add page numbers, and **Make searchable**, which
adds an invisible OCR text layer to scanned PDFs.

## 4. Images

Already built: PNG, JPEG, HEIC, TIFF, BMP and GIF; compress; remove background; OCR.

| Addition | Engine |
|---|---|
| Write **AVIF**, ICO, ICNS, PSD (flattened), TGA, OpenEXR, JPEG 2000 | Built in (all confirmed writable here) |
| Read RAW camera files, WebP, JPEG XL, PSD, EXR, DDS and about 60 other formats | Built in |
| Write **WebP**, still and animated | Google's libwebp, compiled into the app (BSD licence, about 300 KB). macOS can read WebP but not write it |
| SVG to PNG or PDF | Built in (WebKit draws it) |
| Resize: presets, longest side, exact size, percentage | Built in |
| Strip location and camera details | Built in |
| App icon set (.icns plus every size) and favicon set (.ico plus PNGs) | Built in |
| Image to Base64 data URI, and back | Built in |
| QR code from text or a link; read QR codes in an image | Built in (Core Image and Vision) |

JPEG XL output is left out: its encoder is large and few apps ask for it yet.

## 5. Video

Already built: four presets (1080p, 1080p HEVC, 720p, 480p), Make GIF, Extract Audio.

**Built in (hardware-accelerated, no installs):**

- **Opens:** MP4, MOV, M4V, 3GP, MPEG-1 and MPEG-2 (.mpg), MPEG-TS (.ts, .mts and AVCHD), DV.
  AVI and VOB open only when the codec inside is one macOS decodes, and most older DivX or
  Xvid AVIs aren't.
- **Writes:** MP4 and M4V (H.264, HEVC, HEVC with transparency), MOV (H.264, HEVC, ProRes 422
  and 4444).
- **Options:**
  - Resolution: 4K, 1080p, 720p, 480p or custom.
  - Frame rate, plus quality or a target file size ("make it under 25 MB").
  - Trim, crop, rotate and flip.
  - Remove the sound, or change the speed (0.5× to 2×).
- **Other jobs:**
  - Merge several clips into one.
  - Save frames as PNGs, either every N seconds or one at a chosen time.
  - Turn images or a GIF into an MP4.
  - Burn subtitles from an SRT file into the video.
  - Animated PNG output, alongside the existing GIF.

**With ffmpeg:** opens and writes WebM (VP9, AV1), MKV, AVI, WMV, FLV and OGV, and pulls
subtitle tracks out of MKV files.

## 6. Audio

**Built in.** Tested on this Mac: WAV, FLAC, Opus and ALAC encode; MP3 doesn't.

- **Opens:** MP3, AAC/M4A, ALAC, WAV, AIFF, CAF, FLAC, Opus, Ogg, AC-3, AMR.
- **Writes:** M4A (AAC or Apple Lossless), WAV, AIFF, CAF, FLAC, Opus, AC-3, M4R (iPhone
  ringtone, trimmed to 40 seconds), M4B (audiobook).
- **Options:**
  - Bitrate, sample rate, mono or stereo.
  - Trim, fade in and out, and even out the loudness.
  - Merge several files into one.
- **Transcribe:** an audio or video file becomes text or SRT subtitles, on-device. This shares
  the speech engine with Phase 2's dictation.
- **Read aloud to file:** the whole text becomes an M4A file. It uses the best voice installed
  for your language unless you pick another; novelty voices (Zarvox, Bubbles, Bad News…) are
  left out. Enhanced and Premium voices sound the most natural: add them in System Settings ›
  Accessibility › Spoken Content › System Voice › Manage Voices.

**With ffmpeg:** MP3 output, and Ogg Vorbis, WMA and other uncommon formats.

## 7. Data and text

All built in, on-device and instant. These work on shelf files, clipboard text and the Data
workspace.

**Tables convert to tables:** CSV, TSV, JSON (array of objects), JSON Lines, Markdown table,
HTML table, Excel (.xlsx) and SQL `INSERT` statements.
- CSV follows the standard rules: quoted fields, commas and line breaks inside quotes.
- The delimiter and header row are detected automatically.

**Trees convert to trees:** JSON, YAML, TOML, XML and property lists (XML or binary).

**Formatting:**
- Beautify or minify, with 2-space, 4-space or tab indents.
- Sort keys.
- Validate, with the line and column of any error.
- Tolerant input: comments and trailing commas in JSON are accepted (JSON5-style).
- Escape or unescape a string for JSON.

**Text tools:**

- Case: UPPER, lower, Title, camelCase, snake_case, kebab-case.
- Lines: trim, sort, remove duplicates; counts of words, characters and lines.
- Line endings (LF or CRLF), and re-encoding to UTF-8 from any detected encoding.
- Encodings: Base64 (text or file), URL encoding, HTML entities.
- Hashes: MD5, SHA-1, SHA-256, SHA-512, for text or files.
- Decoders:
  - JWT: header and payload are shown, and nothing is sent anywhere.
  - Unix time ⇄ date.
  - Number bases (hex, decimal, binary).
  - UUIDs.
- Documents: Markdown ⇄ HTML ⇄ rich text (copy Markdown, paste formatted).
- **Contacts and calendars:** vCard (.vcf) ⇄ CSV and iCalendar (.ics) ⇄ CSV.
- **Subtitles:** SRT ⇄ WebVTT, and shifting every timing by a set amount.

## 8. Archives

Built in through macOS's bsdtar (7z writing and reading confirmed here):

- **Create:** zip (already built), zip with a password, 7z, tar, tar.gz, tar.bz2 and tar.xz.
  Also a disk image (.dmg) from a folder.
- **Extract:** all of the above, plus RAR, ISO, XAR, CPIO and single gz, bz2 or xz files.

**Passwords:** macOS's tools write only the old zip encryption, which is weak, and can't
encrypt 7z at all. So the menu labels a zip password as "light protection", and offers an
encrypted disk image (AES-256) for anything sensitive.

## 9. How it's built

- **One conversion registry.** Each converter declares:
  - the input types it accepts, found by content sniffing as well as file type;
  - its outputs, engine, options and a one-line quality note.

  The shelf menu, the Converter tool, the clipboard menu and the Data workspace all read from
  the registry, so a new converter appears everywhere at once.
- **One job queue**, off the main thread, with the notch progress ring and cancel.
  - Several files are processed in parallel: up to four at a time, or half the cores.
  - Outside engines run as separate processes with a timeout.
  - Pages, Keynote and Numbers are opened hidden. NotchShelf closes the document, and quits
    the app if it was the one that opened it.
- **Nothing leaves the Mac.** No conversion uploads anything.
- **Libraries added**, all with permissive licences and compiled into the app:
  - Yams (YAML, MIT)
  - swift-markdown (Apple's Markdown parser, Apache 2.0)
  - libwebp (BSD)

  TOML, CSV, XLSX and the rest are written in-house.
- **Tests.** Each converter gets self-tests with files generated during the test:
  - Word files made by the text system, and CSVs with quotes and line breaks.
  - JSON with emoji and deep nesting, short audio and video clips.
  - Round trips such as CSV → JSON → CSV, which must come back identical.

  Pages, Keynote and Numbers checks run only when those apps are installed.

## 10. Order and size

| Step | Contents | Size |
|---|---|---|
| C1 | Registry, Converter tool, job queue; data and text (section 7), Data workspace, clipboard Transform menu | L |
| C2 | Documents and PDF, built in: Word/RTF/ODT/HTML family, PDF tools, PDF to Word, Markdown and HTML to PDF, XLSX read and write, EPUB | L |
| C3 | Office through Pages, Keynote and Numbers, and LibreOffice when installed | M |
| C4 | Video and audio additions, transcription, read aloud | M |
| C5 | Image additions, WebP, QR codes | M |
| C6 | Archives | S |
| C7 | ffmpeg, once decision 1 is made | S to M |

The conversions don't depend on Phase 2, so they can start as soon as you're happy with this
plan. The default order is to start them once Phase 2's first features are in.

## 11. Decisions (taken as recommended, 11 December 2026)

1. **ffmpeg** (WebM, MKV, MP3 output and other formats outside Apple's):
   - **A. Use it if installed** (recommended). The app stays about 2 MB. A **Get ffmpeg** button
     copies `brew install ffmpeg` (Homebrew is on this Mac) or opens the download page.
   - **B. Download on first use.** One click fetches a pinned build (about 30 MB), checks its
     checksum and keeps it in Application Support. No Homebrew needed.
   - **C. Ship it inside the app.** It always works, but the download grows from about 2 MB to
     about 35 MB, and it must be a build under the LGPL licence, without the GPL-only encoders.
2. **Pages, Keynote and Numbers:** use them automatically when installed? Each asks once for
   Automation permission. The default is yes.
3. **Libraries:** OK to add Yams, swift-markdown and libwebp (section 9)? The default is yes.

## 12. Built (11 December 2026)

Everything in sections 1 to 8 is in, with these differences:

- **Where conversions show up.** The shelf menu has **Convert to ▸** for formats and **Tools ▸**
  for everything else (resize, trim, merge, PDF tools, archives), each grouped with headings.
  Conversions that need an engine you don't have show "needs ffmpeg" and offer to get it.
  The Converter is its own **Convert** tab rather than a tile in the Tools tab. There, every
  format is a button of its own and the tools are in a **Tools** menu in the tab's header, so
  the format you want is always in sight. Files dragged
  to the right of the camera go to Convert, and to the left go to the Shelf, as their tabs sit.
  While the notch is closed, the side the file is on is lit.
- **Office files.** Pages, Keynote and Numbers are used when installed (a setting turns this
  off), then LibreOffice, then the built-in path where there is one.
- **Audio.** MP3 and AC-3 can't be written by macOS's encoder, so MP3 needs ffmpeg and AC-3
  was left out. Opus is written in a `.caf` file, which is how macOS stores it.
- **Video.** Size is picked from presets (4K, 1080p, 720p, 480p) or a target file size; there is
  no custom size or frame rate yet, and no HEVC with transparency.
- **Images.** Data URIs are copy-only: "Copy as Data URI" puts one on the clipboard, and the
  clipboard's Base64 tools decode text.
- **Clipboard Transform.** The result is copied, so it lands in clipboard history as a new item.
- **Checks.** Pages, Keynote and Numbers checks run only with `NOTCHSHELF_TEST_IWORK=1`, because
  macOS asks for Automation permission the first time. When ffmpeg and LibreOffice are installed
  (Homebrew's `ffmpeg` and `libreoffice`), the matrix makes real files with them: WebM, MKV
  with a subtitle track, Ogg and MP3 with ffmpeg; PowerPoint (.pptx and .ppt), OpenDocument
  slides, Excel .xls and OpenDocument sheets with LibreOffice. It checks every result they
  give: streams and length with `ffprobe`, and the text kept in slides and sheets. Without
  them, those files are placeholders and the checks confirm the menus offer to install them.
- **The matrix.** `NOTCHSHELF_SELFTEST=matrix` makes dummy files of every kind (documents, data,
  pictures, PDFs, video, sound, archives, plus damaged, empty and oddly named ones) and runs
  every conversion each is offered, with each option that matters: qualities, sizes, trims
  inside and past the end, right and wrong passwords, page lists that exist and don't. Every
  new format a conversion writes is fed back in once. It also tries pairs, threes, every pair
  of kinds and a mixed archive, and the Convert tab's own rules (choosing, clearing, asking for
  missing options, cancelling). A result passes when it opens as its format and kept what it
  should: the text, the size asked for, the page count, the length, the line endings, fonts
  other apps can use. Damaged files must be turned down with a reason, originals must never
  change and nothing may hang. Keynote, Numbers, Pages and camera RAW files can't be made
  without those apps or a camera, so they're placeholders that only check refusals (as are the
  ffmpeg and LibreOffice formats when those aren't installed).

  What the first run found, now fixed: lists in JSON couldn't become XML or TOML; a CSV with
  no names made an empty contacts file (a calendar with no readable dates now says so too); checksums
  and Base64 were offered for `.rtfd` packages (folders); AVIF at 100% quality, ICO from
  pictures over 256 pixels and ICNS at 1024 and 64 pixels couldn't be saved; resizing an ICO
  or ICNS failed; SVGs came out at twice the size asked for, measured by width rather than
  the longer side; Remove Details couldn't re-save WebP; Make Mono failed for FLAC, Opus and
  M4B; Opus offered a sample rate it ignores; Make It Smaller Than… turned down 0.2 MB;
  Remove Password "unlocked" PDFs that had none; Burn In Subtitles was offered without a
  video; cancelling a video could leave a half-made file; damaged sound and video gave
  macOS's own errors ("Cannot Open"), and damaged zips gave unzip's; Word, ODT and RTF files
  kept code in the Mac's private screen font, so other apps showed it in another font; a zip
  with a password wasn't recognised as one (the check expected an exact run of spaces in
  `zipinfo`'s output). And when Pages, Keynote, Numbers or LibreOffice fails (not allowed, stuck
  on a welcome screen, timed out), a conversion the built-in path can also do now falls back
  to it instead of failing: on this Mac, Word → PDF through Pages hung until Apple Events gave up.
  Running the matrix in the installed app found the worst one: every command-line tool a
  conversion ran (afconvert, ditto, zip, hdiutil…) kept its pipes open for an hour, and some of
  their readers spun at full speed once the output ended. After a few hundred conversions the
  app had 1,800 pipes open and was starving itself of CPU. Each tool's pipes now close when it
  ends, and the matrix checks that nothing is left open.

  With ffmpeg and LibreOffice installed, it found more: Ogg Vorbis asked for `libvorbis`, which
  Homebrew's ffmpeg doesn't include (it now uses ffmpeg's own encoder, in stereo, when that's
  missing); MP3 or Ogg from a video with no sound, and the subtitle track from a video without
  one, gave ffmpeg's own errors; PowerPoint was offered for `.pptx` files and then turned them
  down; "Word, keeping layout" was offered for `.docx` (making a copy) and `.rtfd` (which
  LibreOffice can't open); and damaged or renamed Office files were read as plain text, by
  LibreOffice and macOS alike, and came out as documents of their raw bytes. Those are now
  turned down by name before anything reads them.

- **Read aloud.** It stopped at the voice's first pause, about 20 seconds into a long text, so
  only the first line or paragraph was spoken. And the voices were sorted by name backwards, so
  the default was Zarvox, a novelty voice. It now records until the voice says it has finished,
  leaves novelty voices out, picks the voice macOS uses for your language (Premium and Enhanced
  voices first), doesn't read out list bullets or table tabs, and stops at once when cancelled.
- **In the background.** While a conversion, export or upload shows its progress ring, the app
  tells macOS it's doing work you asked for, so App Nap doesn't slow it while the notch is
  closed. The tests' own video maker could stall at random (it fed sound and video in turns,
  and the writer could end up waiting for each); it now lets the writer ask for each.
