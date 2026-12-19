# How Perch works

The technical side of [Perch](../README.md): where each feature gets its data, what Perch runs on your Mac,
what it asks permission for, and how to build and change it. If you only want to use the app, the README is enough.

- [The big picture](#the-big-picture)
- [Where each feature gets its data](#where-each-feature-gets-its-data)
- [Feature details](#feature-details)
- [Permissions](#permissions)
- [Privacy](#privacy)
- [Install script and updates](#install-script-and-updates)
- [Signing and notarization](#signing-and-notarization)
- [Build from source](#build-from-source)
- [Project layout](#project-layout)
- [Developer tools](#developer-tools)
- [Roadmap](#roadmap)

## The big picture

Perch is a native macOS app written in Swift (SwiftPM only, no Xcode project). It is one borderless, non-activating
`NSPanel` that sits over the notch; everything inside it is SwiftUI, driven by `@Observable` models.

```mermaid
flowchart LR
    subgraph Mac["Your Mac"]
        direction TB
        P["Panel over the notch<br/>(hover, drag, swipe detection)"] --> V["SwiftUI views<br/>Home + Nest slides"]
        V --> M["Models<br/>Claude · Music · Calendar · Timer · Widgets"]
        M --> L["token-meter ledger<br/>+ session transcripts"]
        M --> C["claude -p"]
        M --> A["Spotify / Music<br/>(AppleScript)"]
        M --> E["EventKit<br/>(calendars)"]
        M --> S["Shortcuts<br/>(Do Not Disturb)"]
        M --> Y["Brave or hidden web view<br/>(YouTube audio)"]
    end
    M -. "only when a widget or update check is on" .-> N["GitHub · Open-Meteo"]
```

- The panel sits at `.statusBar + 1`, ignores mouse events everywhere except over the notch, and opens from global
  mouse-moved monitors (and a drag poll for file drags).
- Models are created once in `AppEnvironment` (`AppDelegate.swift`) and injected into the views.
- Nothing runs while the notch is closed except the Claude stats refresh, the clipboard watcher (if that widget is on),
  and the once-a-day update check.

## Where each feature gets its data

| Feature | Source | Runs when |
| --- | --- | --- |
| Claude tokens, cost, burn, budget | token-meter's ledger in `~/.claude/token-meter/` | Every few seconds (every second while a session is responding); cheap file reads |
| Codex limits and tokens (when Codex is the usage meter) | Codex's session logs in `~/.codex/sessions/` (`.jsonl`, or `.jsonl.zst` unpacked by Perch's own zstd decoder) | Every 15 seconds and on open; only new or changed logs are read again |
| Model in use | Tail of the session transcript in `~/.claude/projects/` | With each stats refresh |
| Ask Claude | Your own `claude` command (`claude -p`) | When you press Return |
| Spotify and Apple Music | AppleScript, plus the apps' own track-change notifications | While the app is running |
| AirDrop and shelf | `NSSharingService` (AirDrop sheet); the shelf stores file references | When you drop files |
| Meeting countdown beside the notch, Today's calendar | EventKit (the Calendar database on your Mac) | Every 30 s and on change |
| Screenshot and Record | macOS's own `screencapture` tool | When you press a button |
| Focus timer, Do Not Disturb | Two signed Shortcuts, run with the `shortcuts` command | When a timer starts or ends |
| Focus music | `AVAudioPlayer` (files); a hidden Brave or web view (YouTube) | While a focus timer runs |
| Auto and Glass themes | The wallpaper file (`NSWorkspace.desktopImageURL`) | When the wallpaper changes |
| Nest: clipboard, GitHub, scratchpad, system, weather, sound and brightness | See [Nest widgets](#nest-widgets) | Only once a widget is switched on |
| Update notice | GitHub's releases API | Once a day, if allowed |

## Feature details

### Claude Code at a glance
`LedgerKit` (no UI code, so a menu-bar app or CLI could reuse it) reads the files the
[token-meter](https://github.com/tanmayhc7/claude-token-meter) plugin writes: one JSON file per session and a
`budget.json`. From them it computes:

- tokens in the budget window (5 hours by default) and today, counting cache reads the way token-meter's budgets do
  (weighted by price), the estimated cost, and the burn rate with a 30-minute sparkline;
- which sessions are responding, active or idle;
- the share of the all-sessions budget used. Set one in Claude Code with `/token-budget all 5M` (or `all $20`).

The **model name** is the one thing that comes from elsewhere: Perch opens the last part of the current session's
transcript (`~/.claude/projects/*/<sessionId>.jsonl`) and takes the `message.model` of the newest assistant reply. It
doesn't keep or show anything else from it. Results are cached per transcript.

**Setting the budget.** Swiping the Claude tile left turns to a second page with the options of token-meter's
all-sessions budget: a token limit, a dollar limit (either or both) and the window they count over (5h, 24h, 7d, or a
value of your own, typed like `3M`, `$15` or `12h`, parsed the way token-meter parses them). Each choice edits
`budget.json` in place (`Ledger.updateBudget`: whole-file atomic write, other keys kept, values checked), which is exactly
what `/token-budget all …` writes, and every Claude Code session re-reads it. Two limits aren't offered because they
aren't in a file Perch can safely write: a session's own budget and the burn-rate threshold live in Claude Code's private
plugin store, so those stay with `/token-budget 500k` and `/token-budget rate 60k`. A caveat: token-meter's own
pop-up warnings are remembered per session, so a session that already warned at 80% under the old budget may not warn again
under the new one; Perch's own alerts do re-arm. The swipe over this tile turns its pages instead of changing the Nest
slide, like the music tile. The usage page's ring shows the burn rate (counted tokens per minute, filling toward
token-meter's 40k/min warning line); the budget's "% left" is on the budget page's header.

**Clearing the budget.** The budget page ends with one **Clear budget** button.
Claude Code has no call for another app to make, so Perch does what `/token-budget all off` does to the shared file: it
asks first, then removes the `tokens` and `usd` limits from `~/.claude/token-meter/budget.json` (writing the whole file
at once, and keeping the window and any other key). Every Claude Code session reads that file, so none has a budget
afterwards; a session's own `/token-budget 500k` is stored by the plugin and isn't touched. A notice offers **Undo**,
which puts the limits back unless a new budget was set in the meantime. A session's status line catches up at its next
update.

The glow around the notch, the live token count beside it, and the alerts (80% and 100% of budget, high burn rate,
optionally a finished session) all come from the same stats.

### Ask Claude from the notch
Pressing Return runs, in your home folder:

```
claude -p --model <haiku|sonnet|opus> --output-format stream-json --verbose --include-partial-messages
```

- The question goes in on **stdin**, never as an argument, so typing `--help` into the notch is a question, not a flag.
- `PATH` is extended with `/opt/homebrew/bin`, `/usr/local/bin` and `~/.local/bin`, because apps don't inherit your
  shell's `PATH`.
- Answers stream in as `text_delta` events; the final `result` event carries the cost shown next to the answer.
- It uses your own Claude Code login and plan, so Perch holds no key and talks to no server of its own.
- Cancelling terminates the process, and each run reads only into its own state, so a cancelled run's last bytes can't
  land in the next answer.

### Spotify and Apple Music
`PlayerModel` talks to each app with AppleScript (`NSAppleScript`), listens to their distributed notifications for
track changes, and checks every 5 seconds while the app is running. Perch never launches either app; a closed app shows an
**Open** button. Spotify artwork is fetched from Spotify's image URL; Apple Music's comes from the Music app.
The two share one tile (a horizontal paging scroll view); the focus music adds a third page.

### Drop zone and shelf
While files are dragged anywhere, a hint slides out of the notch; dropping on the notch shows the targets. **AirDrop**
uses `NSSharingService(named: .sendViaAirDrop)`. The **shelf** only keeps references to your files (never copies or
uploads them). Entries stay until you remove them, clear the shelf, or Perch quits (the list is in memory only); dragging a
file out leaves it on the shelf. At most 60 are kept. Each time the notch opens, entries whose file is *certainly* gone are
dropped, checked off the main thread: only a "no such file" answer counts, because a protected folder (Desktop, Documents,
Downloads) answers an app that hasn't been allowed in as if the file were missing, and treating that as "gone" made the shelf
empty itself a visit after files were dropped. Dragging an item back out carries the file's own address
(like a drag out of Finder), so the copy keeps its exact name; `NSItemProvider(contentsOf:)` would offer the file's contents
with no name, and the receiver would invent one.

### Screenshot and Record
The top-right tile of the Home slide has two buttons that run `/usr/sbin/screencapture`, so the files are exactly what the
system's own shortcuts produce and land where the system saves them (the folder set in the Screenshot app, else the
Desktop), named the way macOS names them (`Screenshot 2026-11-19 at 10.31.22.png`).

- **Screenshot** closes the notch, then runs `screencapture -i`: drag for an area, Space for a window, Esc to cancel, hold
  Control to copy to the clipboard instead. A notice offers **Show** (reveals the file in Finder).
- **Record** runs `screencapture -v` on the main display and the button becomes a red **Stop** with the elapsed time; a
  red dot and the time also show beside the closed notch. Stop sends the tool Control-C (SIGINT), which lets it finish the
  file; quitting Perch does the same, so a recording is never left unplayable. No audio is recorded.
- **Permission.** macOS needs Screen Recording allowed for Perch. Perch asks the first time a button is pressed
  (`CGRequestScreenCaptureAccess`) and checks before every capture (`CGPreflightScreenCaptureAccess`), because without it
  `screencapture` quietly returns a picture with only the wallpaper. Nothing is captured, and nothing is sent anywhere,
  until you press a button.

### Calendar
EventKit, with access requested only when you click **Show my calendar** (on the Today's calendar widget in the Nest). Perch reads every calendar on the Mac (iCloud,
Google, Exchange… as added in System Settings → Internet Accounts), minus the ones you switch off under
**⋯ → Calendars** (stored as a list of *hidden* calendar ids, so a calendar added later is included). The next meeting
is the earliest non-declined event in the next 24 hours; the join link is found by a regular expression over the
event's URL, location and notes (Zoom, Meet, Teams, Webex, FaceTime…).

### Focus timer and Do Not Disturb
macOS has no public API to change Focus, so Perch ships two small signed shortcuts (`Resources/Perch Focus.shortcut` and
`Perch Focus Off.shortcut`, generated by `scripts/focus-shortcut.py` with `shortcuts sign --mode anyone`; they carry no
personal details). `FocusLink` runs them with `shortcuts run`, remembers which Focus was on before so it can put it
back, and persists a running session so a quit, crash or sleep can't leave Do Not Disturb stuck on.

### Focus music
- **Files** play through `AVAudioPlayer`, looping, with fades in and out.
- **YouTube** plays in a hidden browser. If [Brave](https://brave.com) is installed, `BravePage` starts it headless with
  its own profile (`Application Support/Perch/Brave`) and `--remote-debugging-port=0`, finds the port in
  `DevToolsActivePort`, and drives the page over a WebSocket (Chrome DevTools Protocol, `Runtime.evaluate` with a user
  gesture). Brave's Shields block YouTube's ads. The debugging port listens on `127.0.0.1` only. Otherwise `WebKitPage`
  uses an off-screen `WKWebView`, where ads play and Perch presses Skip when it appears.
- Swift drives `play()` and the volume (every second, and at 20 Hz during fades), because timers in a hidden page are
  throttled. The page pauses itself if it hears nothing from Perch for 10 s; a 25 s watchdog gives up on a start that
  never plays; a page paused for two minutes is closed (resuming reopens it where it was).
- Cleanup has three layers so no browser is left behind: a watcher shell that kills Brave when Perch's process
  disappears, a sweep at launch, and closing on timer end.

### Themes
- **Auto** reads the wallpaper *file* (no screen capture, so no Screen Recording permission), samples the strip behind
  the menu bar for the accent colours and the area below the open notch for the surface colour, and re-reads when the
  wallpaper or Space changes. A dynamic or aerial wallpaper with no picture file falls back to the system accent colour.
- **Glass** uses `glassEffect(.clear, in:)` (Liquid Glass) on macOS 26 and later, and `NSVisualEffectView`
  (`.behindWindow`) before that. Tiles are darker panes on the glass; after a click inside the notch they turn solid
  (`NotchState.engaged`) so they stay readable on any background. The panel uses `becomesKeyOnlyIfNeeded`, because a
  focused window draws Liquid Glass clearer; only the Ask field and the Scratchpad take keyboard focus.
- A Mac without a notch gets a small pill at the top centre that behaves the same way.

### Slides and the Nest
- Two fingers sideways switch slides. A local `NSEvent` scroll-wheel monitor accumulates the gesture's horizontal
  movement (following the fingers whichever way natural scrolling is set), switches once it passes 45 points and is
  clearly horizontal, and does nothing for a swipe that starts over the music tile (which pages by itself).
- The slides are laid side by side and slid with an offset animation. **Home** is fixed. The Nest holds the widgets you
  switch on, **three to a slide**: `AppSettings.pages` splits them in the order of the `Widget` enum, so a new slide
  exists exactly when there are more than three. Widths are shared by weight (the calendar counts twice).
- Widget choices are stored as an *enabled* list, so every widget added in future starts off.

### Nest widgets
Each does nothing until switched on, and the polling ones run only while the notch is open.

| Widget | How it works |
| --- | --- |
| Today's calendar | The same EventKit store as the next meeting, for the whole day; scrolls to what's on now |
| Quick links | A list of up to four `{title, url}` saved in preferences; opens with `NSWorkspace` |
| Clipboard history | Polls `NSPasteboard.changeCount` once a second; keeps ten plain-text items **in memory only** (never written to disk); skips copies tagged `org.nspasteboard.ConcealedType`, `TransientType`, `AutoGeneratedType` or by 1Password; cleared when the widget is switched off |
| GitHub | One `gh api graphql` call: your open PRs with their `statusCheckRollup` state, plus a search for PRs waiting for your review. Uses the `gh` you're signed in with (found in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `/usr/bin`); refreshes at most every 90 s; killed after 25 s |
| Scratchpad | A `TextEditor` saved to preferences as you type (20,000 characters at most) |
| System glance | `IOPSCopyPowerSourcesInfo` (battery), `host_statistics` (CPU ticks), `host_statistics64` and the `kern.memorystatus_vm_pressure_level` sysctl (memory), the volume's available capacity (disk), and `system_profiler -json SPBluetoothDataType` every two minutes for AirPods and other devices; sampled every 2 s |
| Weather | [Open-Meteo](https://open-meteo.com) for the forecast, fetched at most every 30 minutes (°F or °C by your region). The city comes from a picker window: about 500 major cities are built in (`CityList.swift`: name and country only, with other spellings; matching forgives typos by edit distance), and for anything else, from three letters on, open-meteo.com's place search is asked a moment after you stop typing. A built-in city's coordinates are looked up in its own country when you pick it. The location arrow on the tile uses CoreLocation once (kilometre accuracy) and Apple's reverse geocoder for the place's name |
| Volume & brightness | Core Audio (`'vmvc'`, the virtual main volume the volume keys use, and `kAudioDevicePropertyMute`); brightness through the private `DisplayServices` library, looked up with `dlopen`/`dlsym` at run time. If that is missing the slider is hidden |

## Permissions

| When | Permission | Why |
| --- | --- | --- |
| First time Spotify is open | Automation → Spotify | To read the current track and play, pause and skip |
| First time Apple Music is open | Automation → Music | The same, for Apple Music |
| You click **Show my calendar** | Calendars | To show today's agenda, and the countdown beside the notch before a meeting |
| Perch first checks a shelved file in Desktop, Documents or Downloads | Files and Folders | To tell whether it's still there; if you say No, the files simply stay on the shelf |
| You tap the weather tile's location arrow | Location Services | To find the weather where you are; only read when you tap it |
| You press **Screenshot** or **Record** | Screen Recording | To capture the screen; without it macOS would return a picture with only the wallpaper in it |
| You turn on **Do Not Disturb during focus timer** | Adding two shortcuts in Shortcuts | To turn Do Not Disturb on and off for the timer |
| Your wallpaper is in Desktop, Documents or Downloads, and you choose **Auto** | Files and Folders | To read the wallpaper file to pick colours |

You can turn any of these off in **System Settings → Privacy & Security**. Permissions carry over between updates because
every release is signed with the same certificate (see [Signing](#signing-and-notarization)); the update that first
switched to it (0.5.2) asks once more.

## Privacy

- Everything stays on your Mac. Perch has no analytics, no telemetry and no server of its own.
- It reads `~/.claude/token-meter/` for usage, and the model name from the tail of the current session's transcript.
  Your conversation isn't displayed, kept or sent anywhere.
- Questions typed into the notch are sent to Anthropic by your own `claude` command, exactly as if you ran `claude -p`
  in Terminal, and use your Claude Code plan or API credits.
- Spotify artwork is downloaded from Spotify's image servers; nothing is sent to Spotify beyond what its own app does.
- The Auto theme reads your wallpaper file; it never captures the screen.
- Calendar events are read on your Mac with EventKit and never leave it.
- YouTube focus music loads youtube.com in a hidden page, like opening the video in a browser; nothing else is sent.
- The Focus option runs the two Perch shortcuts with Apple's `shortcuts` command; they read and set your Focus only.
- Nest widgets run only once switched on. **Clipboard history** is text, in memory, never saved or sent. **GitHub** runs
  your own `gh`. **Weather** sends what you type in the city window (from three letters, and only for places not in the built-in list), then the chosen place's coordinates, to open-meteo.com. The location arrow reads your location only when you tap it (macOS asks once) and sends those coordinates to open-meteo.com for the forecast and to Apple's geocoder for the place's name.
- **Updates:** once a day Perch asks GitHub (`api.github.com`) for the latest release; no personal data is in the
  request. It never installs anything without a click. Turn the check off under **⋯ → Tell me when an update is out**.
- Files on the shelf are only referenced, never copied or uploaded.

## Install script and updates

**`install.sh`** (about 100 lines; read it before you run it) does, in order:

1. checks for macOS 14 or later;
2. finds the latest release (the redirect of `/releases/latest`) and downloads `perch-<version>.zip`;
3. checks it against the SHA-256 GitHub lists for that asset (skipped, with a note, if the API can't be reached);
4. quits a running Perch from the install folder, then copies `Perch.app` into `/Applications` (or `~/Applications` if
   that isn't writable) with `ditto`;
5. clears the `com.apple.quarantine` flag, because releases aren't notarized yet, and opens the app.

It never uses `sudo`. For testing, `PERCH_INSTALL_DIR=<folder>` installs elsewhere and `PERCH_NO_OPEN=1` doesn't launch.

**In-app updates** (`Updater.swift`) follow the same steps without a shell script: fetch `releases/latest`, compare the
version, download the asset (HTTPS from `github.com` only), verify the SHA-256 from the release's asset digest and that
the app inside has Perch's bundle identifier, then hand a small shell the swap: it waits for Perch to quit, moves the old
app aside, copies the new one in (restoring the old one if the copy fails), clears quarantine, reopens it and removes
the temp folder. The daily check only sets "an update is available"; it never starts the download.

## Signing and notarization

**Stable identity, so permissions persist.** macOS ties permissions (Calendar, Automation…) to an app's code signature.
Ad-hoc signing gives each build a signature of its own (the hash of that exact binary), so every update or reinstall looked
like a new app and asked for Calendar access again. Since 0.5.2, releases are signed with one self-made certificate,
**Perch Release Signing**, so every build has the same designated requirement,
`identifier "io.github.tanmayhc7.perch" and certificate leaf = H"87fb…"`, and permissions carry over.

- `scripts/build-app.sh` signs with that certificate when it is in the login keychain (or the identity named in
  `PERCH_SIGN_IDENTITY`), and falls back to ad-hoc without it. Someone building from source gets an ad-hoc build and will be
  asked again after each rebuild; that is expected.
- The certificate is not trusted by Apple, so it changes nothing about Gatekeeper: releases are still **not notarized**,
  which is why the install script clears the quarantine flag.
- To make a certificate like it: a 20-year self-signed certificate with the *Code Signing* extended key usage
  (`openssl req -x509 … -addext extendedKeyUsage=codeSigning`), exported as `.p12` and imported with
  `security import cert.p12 -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign`.
- **Keep the private key.** Losing it means the next release has a new identity and everyone is asked once more.
  Back up the `.p12` somewhere private and never commit it.

**Notarization** needs a paid Apple Developer account. With one, the release steps become:

1. Sign with a Developer ID certificate and the hardened runtime:
   `codesign --force --options runtime --timestamp --sign "Developer ID Application: <Name> (<TEAMID>)" dist/Perch.app`
2. Zip and submit:
   `ditto -c -k --keepParent dist/Perch.app perch.zip`
   `xcrun notarytool submit perch.zip --apple-id <id> --team-id <TEAMID> --password <app-specific-password> --wait`
3. Staple and re-zip: `xcrun stapler staple dist/Perch.app`

`notarytool` and `stapler` ship with Xcode, so this needs Xcode or a CI runner that has it.

## Build from source

You need the Xcode **Command Line Tools** (`xcode-select --install`) with Swift 5.10 or later. The full Xcode app isn't
needed.

```bash
git clone https://github.com/tanmayhc7/perch.git
cd perch
./scripts/build-app.sh          # → dist/Perch.app and dist/perch-<version>.zip
open dist/Perch.app
```

`build-app.sh` builds arm64 and x86_64 slices, joins them with `lipo`, assembles the bundle outside the repo (a folder
synced by iCloud can make `codesign` refuse it), draws the icon with the app itself (`Perch --icon`) and signs it (see
[Signing](#signing-and-notarization)).
Set `VERSION=x.y.z` to override the version taken from the latest git tag.

## Project layout

| Path | What's there |
| --- | --- |
| `Sources/LedgerKit` | Reads token-meter's ledger, computes the stats, and finds the model name in a transcript. No UI code. |
| `Sources/LedgerCheck` | Checks for the ledger reader: `swift run LedgerCheck` |
| `Sources/Perch/NotchController.swift` | The panel over the notch, hover, drag and swipe detection, debug hooks |
| `Sources/Perch/RootView.swift`, `ExpandedView.swift`, `Components.swift` | The SwiftUI views and shared pieces |
| `Sources/Perch/Slides.swift`, `NestWidgets.swift`, `WidgetModels.swift` | The slides, the Nest's paging, each widget's view, and the models behind them |
| `Sources/Perch/CityList.swift`, `CityPicker.swift`, `Location.swift` | The weather tile's city window: the built-in cities and typo-tolerant search, the picker window with live suggestions, and the one-shot location lookup |
| `Sources/Perch/ClaudeModel.swift`, `PromptModel.swift` | The Claude stats and Ask Claude |
| `Sources/Perch/PlayerModel.swift`, `FocusMusic.swift`, `YouTubeAudio.swift` | Music players; focus music and the hidden YouTube page |
| `Sources/Perch/Models.swift`, `FocusLink.swift` | Shelf, calendar, timer; the Do Not Disturb shortcuts |
| `Sources/Perch/AutoPalette.swift`, `NotchState.swift`, `NotchShape.swift` | Theme colours, settings and state, the notch's shape and sizes |
| `Sources/Perch/Updater.swift` | The update check and one-click update |
| `Sources/Perch/Snapshots.swift` | Renders the README screenshots and the video's frames from sample data |
| `scripts/build-app.sh`, `scripts/focus-shortcut.py`, `scripts/debug.sh` | Build, generate the shortcuts, drive a debug build |
| `install.sh` | The one-line installer |

## Developer tools

```bash
swift run LedgerCheck                              # checks for the ledger reader
./scripts/check-cities.sh                          # checks for the city search (typos, old names, the list itself)
swift run Perch --snapshot docs/images             # re-render the README screenshots from sample data
swift run Perch --snapshot-bare <dir>              # the notch alone on a transparent background (for videos)
PERCH_DEBUG=1 open dist/Perch.app                  # then:
./scripts/debug.sh expand | collapse | toast | drop | slide:next | widget:github:on | shot:/tmp/notch.png
```

With `PERCH_DEBUG=1`, a debug build listens for distributed notifications named `perch.debug` (that is what
`scripts/debug.sh` sends) to open and close the notch, move between slides, switch widgets, feed it a question, and save
a screenshot of the panel, all without Screen Recording permission. Output that macOS would redact from the log is
written to the file named in `PERCH_DEBUG_LOG`.

The launch video in `docs/media/` is built from `--snapshot-bare` frames composed in a web page and captured with
headless Chrome, with a score generated in Python.

## Roadmap

- A menu-bar version of the Claude stats (sharing `LedgerKit`)
- An estimate of claude.ai chat usage next to Claude Code's
- Signed and notarized releases, and Homebrew
