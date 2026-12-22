# Contributing

Issues and pull requests are welcome. Keep changes focused, preserve local-only
transcription, and test on an Apple Silicon Mac running macOS 14 or newer.

## Before opening a pull request

The same three commands CI runs, in the same order:

```bash
./scripts/check.sh
swift build -c debug --package-path swift
swift/.build/debug/Dictor --self-test all
```

`check.sh` compiles nothing — it is a static pass over the manifests, the
signing pin, the site markup and a set of grep rules. If you edited Swift, build
first, or the self-tests run yesterday's binary.

`--self-test` and the `--export-*` flags run on a scratch settings store,
`com.raul.dictor.selftest`, emptied at every start: the samples they write never
reach your dictation history, whether the binary is bare or packed as an app.
The other debug tools (`--transcribe-file`, `--time-main-window` and the like)
read the real settings on purpose.

Three suites are deliberately outside `all` and have to be run by name:

| Suite | Why it is separate |
|---|---|
| `insertion-target-live` | probes the accessibility API of whatever app is in front |
| `clipboard-paste-live` | uses the real clipboard and a second process to read it |
| `corrections-cost` | prints a measurement, asserts nothing |

## Screens

Every screen is verified by rendering it, not by eye:

```bash
swift/.build/debug/Dictor --export-settings-preview   /tmp/shots   # 16 PNG
swift/.build/debug/Dictor --export-history-preview    /tmp/shots ru
swift/.build/debug/Dictor --export-onboarding-preview /tmp/shots
swift/.build/debug/Dictor --export-popover-preview    /tmp/shots ru
swift/.build/debug/Dictor --export-update-preview     /tmp/shots
swift/.build/debug/Dictor --export-status-preview     /tmp/shots
swift/.build/debug/Dictor --export-capsule-preview    /tmp/shots ru
swift/.build/debug/Dictor --export-hud-animation      /tmp/shots ru
```

Without a language argument a screen is rendered in the default language, not in
the one chosen in your copy of the app.

The loop is: render → look at the PNG → fix → render again. Check the pixel
width of what you rendered, not only how it looks: a label that refuses to wrap
makes the whole tab wider than the window, and the picture still looks fine.

## Things a render cannot show

Two debug-only tools exist for behaviour that depends on the machine it runs
on. Neither is part of `--self-test all`.

```bash
# What smart insertion sees in whichever app is in front, five seconds from now.
# Letters are printed as «L» and digits as «9» — the text itself never is.
swift/.build/debug/Dictor --probe-insertion-context 5

# The same audio through the same path a dictation takes.
swift/.build/debug/Dictor --transcribe-file auto <audio>

# …and as on the first launch after an update: the current model "is not on
# disk", so the service has to come up on the previous one. The real model
# files are not touched.
swift/.build/debug/Dictor --transcribe-file auto --as-after-update <audio>
```

## Measuring early transcription

The optimized benchmark runs on synthetic 16 kHz audio without loading a model
or reading preferences. `-DDEBUG` includes the full-scan reference for comparison.

```bash
mkdir -p swift/.build
swiftc -O -DDEBUG -whole-module-optimization swift/Sources/Dictor/SpeechPause.swift \
    scripts/benchmark-speech-pause.swift -o swift/.build/benchmark-speech-pause
swift/.build/benchmark-speech-pause
```

`full_ms` and `scan_ms` measure all pause checks for one recording at 50 ms
intervals. `recheck_ms` and `cached_ms` measure a single release check with
the threshold recomputed or saved. Each column reports the median of seven
batches. The benchmark checks that the pause positions and release decisions
agree. Run `swift/.build/debug/Dictor --self-test speech-pause` for edge cases.

For the delay a person experiences, group `release_to_paste` in Dictor's
latency log by `early` and recording duration. A `hit` means the transcript
was ready on release, `waited` means it finished afterward, and `miss` means
the full recording went through recognition on release. `off` means the pause
search never ran: the switch is off, or live drafts (live text, text at the
cursor) held the model. It is on by default and stops 30 seconds into a
recording.

## Versions and releases

The version lives in `swift/Info.plist` and nowhere else — the git tag, the
update manifest and the archive URL are all derived from it. Published assets
are immutable: release a new version rather than replacing an archive people may
already have.

Two things you cannot run without access to this project's machine, and that is
expected:

- `scripts/make-dmg.sh` arranges the Finder window through AppleScript and needs
  automation permission;
- `scripts/make-release.sh` needs `scripts/release.env` and an SSH key to the
  update channel.

## Style

Comments are written in Russian and explain *why*, not *what* — the code already
says what. User-visible strings are bilingual through `t("рус", "eng")`.
`ARCHITECTURE.md` in the repository root describes how the pieces fit together
and which invariants are load-bearing; read it before refactoring concurrency,
resource loading or code signing.
