# How Dictor is built

Five minutes of reading for someone who wants to know what happens between
pressing a key and text appearing in a field, and which parts of this code are
load-bearing.

## Three processes, not one

`main.swift` is the only place where this is visible, and it explains most of
the rest of the design.

| Process | Started by | What it owns |
|---|---|---|
| `Dictor --agent` | LaunchAgent `com.raul.dictor.agent` | the event tap, audio, recognition, insertion, the recording capsule, the menu-bar item and its popover |
| `Dictor` (no arguments) | the person, or the agent on demand | the main window: Today, History, Statistics, Dictionary, Settings |
| `Dictor --update-progress …` | the updater | the progress window during an update |

The agent is `LSUIElement` and lives forever; the window is an ordinary app that
comes and goes. They are **separate processes sharing one bundle**, which is why
settings travel through `UserDefaults` and not through memory: the window
writes, the agent re-reads once a second (`settingsWatchTimerFired`) and applies
what changed. Anything that must reach the running service without a restart —
hotkeys, the floating capsule, the microphone, the dictionary — is applied
there.

The third process exists because a bundle cannot replace itself while running:
the helper has to outlive the bundle it is overwriting.

## The path of one dictation

Eight links, `handleRelease` in `AppDictation.swift` being the spine:

1. **`HotkeyListener`** — a `CGEventTap` sees the key go down and up. Only the
   bound key is swallowed; its companion modifier is left to the system, because
   eating Command breaks Cmd+Tab in a way that is very hard to attribute later.
2. **`AudioCapture`** — accumulates float samples from the open input and
   converts them to 16 kHz mono. Deliberately **not** `@MainActor`: buffers
   arrive on an audio thread, and main-actor entry would trap under Swift 6
   strict concurrency. `AudioInputOpener` picks the input and opens it off the
   main thread with a deadline: a direct `AudioQueue` bound to the device when
   the microphone is chosen by hand, `AVAudioEngine` for the system default.
3. **`TranscriptionWorker`** — an actor holding FluidAudio's `AsrManager` with
   Parakeet Ultra running through CoreML on the Neural Engine. One
   `[Float]` in, one string out; there is no streaming.
4. **`RecordingLifecycle.processedDictationText`** — the single place where text
   is transformed: model repair, then the dictionary (the user's entries, 239
   built-in spellings, 74 Latin-script restorations), then filler-word removal.
   The order is an invariant: an explicit user correction must win.
5. **`SmartInsertion`** — two rules that fit the text to the place it lands
   in: a dictation that continues a sentence starts lowercase and gets a space
   if the cursor stands flush against the previous word, and a short message
   in a chat app loses its final period. What stands before the cursor is read
   through the Accessibility API *while the model is still transcribing*, so
   it costs no time, and insertion waits for it 150 ms at most. No language
   model is involved, and the rules stay silent whenever they are not sure: an
   unreadable field, a symbol instead of a word, a first word the system
   dictionary does not know in lowercase (a name) or one whose spelling the
   dictionary set (Python) — the text goes in as dictated. Terminals are not
   read, except Apple's Terminal, whose caret sits in the Claude Code input
   line; a shell prompt ends in a sign and the rules leave it alone. Claude for
   Mac (Electron) names its focused field only after Dictor sets
   `AXManualAccessibility` on it, once per process, at the hotkey press. The two rules must not feed each other: a message that lost its
   period ends in a word, so in chat apps only a comma or a dash counts as
   continuation, and the period goes only when the dictation is the whole
   message.
6. **`TextInsertion`** — the text is placed in the clipboard **lazily** and
   ⌘V is synthesised. The receiving app pulls the text when it asks for it, and
   only then does the previous clipboard come back. If nobody pulls the text
   within 10 seconds, the paste never happened: the dictation stays in the
   clipboard for a manual ⌘V, Enter-after-insert is withheld, and the person
   is told — a silent rollback would leave the optimistic “Inserted” HUD as
   an unfixable lie.
   The exception is a text field inside a Chrome web page: there Chrome drops
   Dictor's ⌘V intermittently — the page gets an empty clipboard although Chrome
   did pull the text — so the text is typed as Unicode key events instead, and
   the clipboard is not touched (`BrowserTyping`). It is a workaround: the
   trigger inside Chrome was not found.
7. **`Statistics` and history** — normally saved after paste dispatch so a
   large archive cannot hold up insertion. History keeps the result of smart
   insertion even if the paste fails. The leading space and the configured
   suffix are omitted.
8. **`DictationLatencyMetrics`** — 26 measurements of that path, one line per
   dictation in `~/Library/Logs/Dictor.log`.

On the ordinary path, the model has accounted for about **97% of the delay**.
Early transcription, on by default, overlaps that work with a pause while the
recording is still going (up to 30 seconds, and only while there are no live drafts: either live text in
the capsule or text at the cursor turns it off, and fresh installs start with the
latter, so they do not get it). It scans newly completed 20 ms frames, keeping the
levels in time order and sorted for the two noise percentiles. Each attempt
saves its own sample count and threshold. On release only the tail and two
overlapping frames need checking. Resumed speech cancels the attempt at once,
so the model is free for the next pause or for the final pass; FluidAudio
honours cancellation between Core ML calls. Resumed speech or a language
change sends the full recording through the ordinary path. With early transcription,
`asr_total` can exceed `release_to_paste` because recognition began earlier.

One deliberate exit from this path: the 20-minute recording ceiling. An
auto-stopped recording is almost always a forgotten toggle-mode one, so the
text goes to History (or, with history off or unreadable, to the clipboard) — never to the
cursor, which by then may sit in an unrelated field — and the error capsule
says where to find it.

## Changing the model without downtime

A new model arrives with an app update, and the update used to begin by
downloading 630 MB: no dictation until it finished, none at all without a
network — while the previous model sat on disk, intact. `SpeechModelPackage`
therefore describes two models, `current` and `previous`, each with its own
integrity manifest, and `TranscriptionWorker.load` chooses between three
plans: the current model if it is on disk and verifies; otherwise the previous
one; otherwise the old blocking download. A verified model is loaded with
`AsrModels.loadLocal`, never `load`: the latter answers any failure by wiping
the cache and downloading again, which cannot help once the hashes match. If
Core ML refuses a verified current model, the service stays on the previous
one and says so, instead of failing to start.

While the service runs on the previous model, `SpeechModelUpdater` fetches the
current one in the background — **as files only**. Preparing a model for the
Neural Engine takes tens of seconds and must not happen next to a live
dictation, so the switch itself is an ordinary service restart, taken once
dictation has been quiet for two minutes. It is
the same path the service walks after every app update, which is the point:
no new state to get wrong. Swapping the model in place under a running
dictation was considered and refused — it means two models in memory and a
Core ML compile beside live inference, and its failure mode is exactly the one
this exists to prevent.

The window says which model is actually transcribing. "Ready" stays "ready" —
nothing is asked of the person — but the second line and the model card in
the Status and diagnostics page name the previous model and the state of the download.

At the next model change `current` becomes `previous` and the model two
versions back stops being a fallback.

## Invariants that cost something to learn

- `AudioCapture` is not `@MainActor` (above).
- Opening or closing an audio input never runs on the main thread without a
  deadline. With headphones connected `AVAudioEngine.inputNode` was seen
  spinning for up to 41 minutes, until they were unplugged, and a fresh engine
  spun the same way. The engine is never switched to another device
  (`kAudioOutputUnitProperty_CurrentDevice`): that switch came before every hang.
- `AVAudioEngine` stops when headphones are connected or removed, even if its own
  microphone stays, and does not always report it. `AudioRouteLog` watches the
  default input instead; audio lost right after a change is reopened after 0.2 s,
  not 2 s. During a recording, never restart on the signal alone: a direct input
  survives the change.
- Outside a recording, with "System default", the same signal closes the input
  that is still open or opened too late for the last recording (after insertion if
  a dictation is being processed), and the next press opens the new one. A headphone
  change never opens an input and never disables the hotkey: that probe used to
  swallow presses for up to 13 s.
- The iPhone microphone is used only when chosen by hand or when the Mac has no
  other: macOS can make it the default input on its own.
- `AVAudioConverter`'s input block must return `.noDataNow`, never
  `.endOfStream` — the latter puts the converter in a terminal state and every
  press after the first captures silence.
- AVFoundation raises Objective-C exceptions that Swift cannot catch, and an
  uncaught raise on a background thread does not crash: AppKit swallows it and
  suspends the thread, leaving the app frozen behind a healthy-looking status.
  Anything that can raise goes through `withObjCExceptionsAsErrors`, which is
  why there is a tiny Objective-C target in the package.
- Resources are loaded through `Bundle.main`, never `Bundle.module`: SwiftPM's
  generated resource bundle has no Info.plist and breaks `codesign --deep`.
- Self-tests run **before** `NSApplication` is created, so they can build views
  without an app being up.
- The LaunchAgent uses `KeepAlive: {SuccessfulExit: false}`. Plain `true` means
  "relaunch after any exit", which once made the app impossible to quit.
- launchd reads the plist once, when the job is bootstrapped. Deleting the file
  therefore removes autostart without touching the running service — which is
  exactly what "Start dictation in the background" promises, and why switching
  it off does not kill the current session. Stopping dictation *now* is the
  pause toggle in the menu-bar panel; quitting is Quit.
- Code signing uses a stable self-signed certificate. Ad-hoc signatures change
  every build, and macOS ties microphone, accessibility and input-monitoring
  grants to the signature — with ad-hoc, every install demands all three again.

## How the settings are divided

By how often a person touches them. **Main** holds the six rows without which
dictation is not set up; a self-test keeps it at six. **Fine-tuning** holds
everything else in seven closed sections, in two groups: dictation, and data and
the app. One section is open at a time. News is the exception: an available,
running or failed update stands in the header of every settings page, because
nobody opens a section to look for it.

Two consequences worth keeping:

- **State is not a preference.** Permissions, the model, the measurements and
  the maintenance actions have nothing to toggle. They live on a page of their
  own ("Service", opened from Main) whose caption says so in words — a tab row promises
  preferences, and the promise has to be withdrawn out loud. A tab that is
  settings-free declares itself in `SETTINGS_TABS` with a reason; every other
  tab must hold at least one row, which is how the old empty "Model" tab is
  kept from coming back. The sidebar stays what it is: data only.
- **Facts are not switches.** "Notifications: never sent", "audio: deleted",
  "network: version check, model" are answers, and they sit in their own muted card
  with no control column. A switch that switches nothing is worse than an
  absent one, but the fact itself must not disappear either.

Navigation stays shallow: two tabs, and sections that open in place. The header
is reserved for news the person would otherwise miss — an update — and not for
state, which already calls out from the sidebar footer, the "Status and
diagnostics" row on Main and the "text wasn't inserted" banner.

## Where state lives

| What | Where |
|---|---|
| Settings, history, statistics, dictionary | `~/Library/Preferences/com.raul.dictor.plist` |
| Service status for the window, panel PID, dictionary sync file | `~/Library/Application Support/Dictor/` |
| Log | `~/Library/Logs/Dictor.log`; rotated to `Dictor.log.1` past 8 MB; launchd captures the agent's raw stderr (runtime crashes, not app log lines) into `~/Library/Logs/Dictor-agent.launchd.log` |
| Speech model (~630 MB, downloaded once) | `~/Library/Application Support/FluidAudio/Models/` |
| Audio | nowhere after the text exists; during recording, a crash-recovery journal that is deleted as soon as the dictation is handled. Only when `diagnostic_audio_samples_v1` is set: the latest N recordings in `~/Library/Application Support/Dictor/AudioSamples/` (`DiagnosticAudioSamples`), and the Privacy tab says so. They outlive the setting; only "Erase history…" deletes them, and its warning names them |

## Updates

The app updates itself from a self-hosted channel, and the reasoning behind each
check — why the archive URL is derived from the version instead of read from the
manifest, why a pinned leaf certificate rather than plain `codesign --verify` —
is written out in [docs/updates.md](docs/updates.md).

## How the project checks itself

- **`scripts/check.sh`** — static: manifests, the signing pin against the
  keychain, site markup and asset existence, and grep rules that guard defects
  this project has actually shipped. It does not compile.
- **Self-tests** — 46 suites registered in `SelfTests.swift`, 43 in `all`, three excluded
  by name because they need a live machine. They exist only in DEBUG builds.
  Several assert *reachability* rather than behaviour: that a control is not
  covered by another view, that an action has a receiver, that a suite is
  reachable from `all`.
- **Rendered screens** — every screen can be exported to PNG in both themes
  without launching the app; that is how layout is reviewed.
- **CI** (`.github/workflows/build.yml`) — runs the first two on every push,
  plus a release build and a set of assertions about the produced bundle. It
  cannot build the disk image (Finder scripting) or publish a release (SSH).

## A decision that was measured and refused

[docs/vocabulary-boosting.md](docs/vocabulary-boosting.md) records why the app
does **not** feed the recogniser a custom vocabulary: the encoder required for
it has 1024 tokens and not one of them is Cyrillic, so every Russian name
collapses into the same run of unknowns. It is here because a documented "no" is
worth as much as a feature, and it stopped this question from being reopened.

## The files

| File | What it is |
|---|---|
| `main.swift` | entry point, argument handling, the three process modes |
| `App.swift`, `App*.swift` | the agent, `DictorApp`: `App.swift` holds its state and lifecycle, the rest are extensions by concern — `AppDictation` (press and release, the pipeline), `AppStartup` (model loading, background model update), `AppAudioRuntime` (sleep and wake, audio route), `AppReadiness` (permissions, live settings), `AppRecordingHUD` and `AppRecordingHUDPlacement` (menu-bar icon, the capsule and where it stands), `AppSystemAudioMute`, `AppMenu`, `AppPermissionMenu` (permission rows in the status-item menu), `AppHistoryAndDiagnostics`, `AppCorrectionSync`, `AppUpdates`, `AppQuickPanel` |
| `RecordingHUDView.swift`, `RecordingHUDExport.swift` | drawing the recording capsule, and its frame-by-frame export |
| `CapsuleGlass.swift` | the glass: blur backdrop under the recording capsule, glass background of the menu-bar panel |
| `EdgeGlow.swift`, `AppEdgeGlow.swift`, `ControlPanelEdgeGlow.swift` | the edge glow indicator: light layer and non-activating window; the hooks that drive glow, ghost text and corner counter through every dictation step; their settings rows |
| `GhostText.swift`, `GhostTextSelfTests.swift` | text at the cursor: the live draft drawn in italics in an overlay at the caret or inside the field (layout is a pure function), gone the moment the final text is pasted; self-tests for it, the corner counter and fresh-install defaults |
| `CornerCounter.swift` | corner counter (tab, pill, ring) in the screen corner without the Dock: recording time, voice wave and outcome when the draft has nowhere to anchor |
| `AppLiveText.swift`, `LiveTextRaceTool.swift` | live text: draft passes while the key is held, and the debug race check on the real model |
| `EarlyTranscription.swift`, `SpeechPause.swift`, `EarlyTranscriptionTool.swift`, `SegmentStitchTool.swift` | on by default, switch in Fine-tuning → Text: the final pass starts at a pause while the key is still held and is used only if the recording holds no speech after it; the pause rule is a pure function with a noise-relative threshold |
| `AppCaptureKeeper.swift` | capture keeper: retries the input while the key is held when it fails to open, stays silent or stops mid-recording; quickly after a headphone change |
| `Feedback.swift` | the "Report a problem or idea" form: problem/idea, text, contact, optional log archive; posts JSON to `FEEDBACK_ENDPOINT`, email stays as the fallback |
| `server/feedback/feedback.py`, `scripts/deploy-feedback.sh` | the feedback receiver on the personal Hetzner (container `dictor-feedback`, SQLite + archives in `/opt/dictor-feedback/data`); `list` / `show` / `status` read reports |
| `StallWatchdog.swift` | stall watchdog on its own thread: logs a main-thread stall while it lasts and saves a `sample` of all stacks to ~/Library/Logs/Dictor-stalls (they go into the problem report) |
| `AudioRouteLog.swift` | logs every default input/output and device-list change with name, transport, sample rate and channels, from its own queue |
| `HotkeyTapThread.swift`, `HotkeyStallTool.swift` | the hotkey event tap on its own thread (decisions under a lock, actions queued to main), main-thread checkpoints for late-press logging, and the debug stall check |
| `IndicatorSelfTests.swift` | self-tests for the edge glow and live text |
| `UpdateProgressApp.swift` | the separate process that shows install progress while the helper replaces the app |
| `ControlPanel.swift`, `ControlPanel*.swift` | the window, `DictorControlPanelApp`: `ControlPanel.swift` holds its state and lifecycle; sections (`Sidebar`, `Today`, `Stats`, `History`, `Dictionary`), settings (`Settings`, the Main tab in `DictationTab`, the folds in `FineTuning` with rows in `TextTab`, `LookTab`, `EdgeGlow`, `AppPrivacyTabs`, the status page in `ServiceTab`), `Updates`, `Refresh`, `Previews` |
| `MainWindow.swift`, `SettingsUI.swift`, `SDTheme.swift` | the design system — every control is drawn by hand to match the mockups in both themes. Window pieces: `MainWindowCards`, `MainWindowRows`, `HistoryListViews`, `EnamelAndHintViews`; settings pieces: `SettingsControls`, `SettingsFieldControls`, `SettingsCards`. Keyboard, focus ring and VoiceOver for all of them: `KeyboardControls`; keeping the focus when the window is rebuilt: `KeyboardFocus` |
| `HotkeyListener.swift`, `HotkeyRecorder.swift`, `HotkeyChoice.swift` | the event tap and chord handling; recording a new shortcut in the window; the shortcut type and key names |
| `AudioCapture.swift`, `AudioInputDevices.swift` | recording, conversion, the list of input devices and the default one |
| `AudioInputSession.swift`, `AudioInputOpener.swift`, `AudioInputSelfTests.swift` | the two ways to open a microphone (engine, direct `AudioQueue`); the order they are tried in, deadlines, inputs that open late; self-tests with an input that never answers, and `--self-test audio-live` on the real microphone |
| `PendingDictationRecovery.swift` | the on-disk journal of a recording, so a dictation survives a crash before it became text |
| `MissingMicrophone.swift` | no input device at all: the failure reason the window shows, no pointless retries, the device-list listener that restarts the service when a microphone appears |
| `TranscriptionWorker.swift` | the model |
| `TranscriptCorrections.swift`, `TranscriptCorrectionHelpers.swift`, `BuiltInSpellings.swift`, `LatinTermRestorations.swift`, `FillerWordRemoval.swift` | text after recognition; normalising, importing and sync-merging the dictionary |
| `CorrectionSyncState.swift`, `CorrectionSyncSelfTests.swift` | the shared dictionary file: what was in it last time (saved between runs), the three-way merge on read, when writing without reading is allowed; timer and alerts are in `AppCorrectionSync` |
| `SmartInsertion.swift` | what stands before the cursor, and the two rules that fit the text to it |
| `InsertionTarget.swift` | where the text will land: the focused field and caret through accessibility, and the capsule's target stabiliser |
| `TextInsertion.swift` | the insertion entry point, strategies and keystroke posting |
| `ClipboardPaste.swift` | paste through the clipboard: the lazy promise, the restore after the read, the never-read failsafe |
| `BrowserTyping.swift` | the one place insertion types instead of pasting: a text field inside a Chrome web page, where ⌘V is lost every other time |
| `Settings.swift`, `SettingsHistory.swift`, `SettingsUpdateState.swift`, `SettingsIndicators.swift`, `CoreTypes.swift`, `DictationOptions.swift`, `DictationHistoryTypes.swift` | stored settings (history and update state are `extension Settings`, which `check.sh` reads together with the class) and shared types: constants, dictation options, history and usage records |
| `SettingsCatalog.swift` | the tab list and the settings registry: every `Settings` var is declared shown-somewhere, internal, or user data — `check.sh` cross-checks the list, the `settings-reachable` suite proves the shown rows are clickable and that every declared tab exists and holds at least one row |
| `SettingsAdvanced.swift`, `ControlPanelFineTuning.swift` | the Fine-tuning tab: seven folds from `SETTINGS_FOLDS`, each closed until clicked; rows marked `fold:` in the registry live there; open state is per window session, never stored in `Settings` |
| `Statistics.swift`, `StatisticsCharts.swift` | what the Statistics section shows, and its charts |
| `UpdateCheck.swift`, `UpdateWindow.swift`, `UpdateHelperScript.swift` | the updater; the helper script that replaces the app, and the private files it writes |
| `UpdateIdleWait.swift` | when an update may take the service down: it waits for the dictation in progress, for both install paths |
| `UpdateDownload.swift` | fetching the archive over a bad link: a stall (not slowness) breaks the connection, the next attempt resumes with `Range`/`If-Range`, progress in bytes for both install paths |
| `ModelIntegrity.swift` | the two model descriptions with their manifests, per-file SHA-256 verification, cache paths, disk space |
| `SpeechModelUpdate.swift` | background download of the current model while the previous one works, and the decision when to switch |
| `ProblemReport.swift`, `DictionaryShare.swift` | the two things a person can choose to email: a diagnostics archive and their dictionary |
| `Permissions.swift`, `PermissionsDoctor.swift` | the three macOS permissions and the three reasons a granted one still gets asked for |
| `InstallLocation.swift` | moving the app into Applications, quarantine |
| `ServiceStatus.swift`, `FloatingCapsule.swift`, `FloatingCapsuleController.swift`, `QuickPanel*.swift` | service state, the floating capsule (drawing and clicks; its window, states and place on screen), the menu-bar popover (`QuickPanel` holds the panel, `QuickPanelStatusRows` and `QuickPanelRows` its rows, `QuickPanelViews` the small views, `QuickPanelPreviews` the export) |
| `Onboarding*.swift` | first-run flow inside the window |
| `DictationLanguage.swift`, `LanguageEditor.swift` | the set of dictation languages (script hint and Cyrillic retry are derived from it) and its editor, shared by settings and the first run |
| `SelfTests.swift`, `*SelfTests.swift` | the suite registry and `all` live in `SelfTests.swift`; suite bodies are `extension DictorSelfTest` in `*SelfTests.swift` grouped by area, or next to their module (DEBUG only) |
