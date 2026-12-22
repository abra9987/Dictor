# Privacy

Dictor is designed for local dictation.

## Data that stays on the Mac

- Microphone audio is processed locally and is not sent to a transcription API.
- Successful transcripts, timing statistics, corrections, and preferences are
  stored in the app's preferences file,
  `~/Library/Preferences/com.raul.dictor.plist`. Service state and the
  crash-recovery journal live under `~/Library/Application Support/Dictor`.
- With history turned off, no transcript text is stored; the counts behind
  Statistics still are. If a dictation could
  not be inserted (the Mac went to sleep, a permission disappeared, the
  recording hit its length limit, the app was interrupted), its text is put on
  the clipboard instead, and the app says so. A dictation you cancel yourself is
  dropped.
- Diagnostic logs are stored under `~/Library/Logs` and avoid transcript text;
  they do record the name of the app each dictation was inserted into and the
  names of the audio devices connected to this Mac, which can include their
  owner's name ("Anna's AirPods").
- Pending audio is kept only as a crash-recovery safeguard and is removed after
  it has been handled.
- There is one exception, off by default and with no switch in the window:
  `defaults write com.raul.dictor diagnostic_audio_samples_v1 -int N`, meant for
  investigating recognition errors. While it is set, the sound and the text of
  the latest N dictations are kept in
  `~/Library/Application Support/Dictor/AudioSamples`, also with history turned
  off. Setting it back to 0 stops the recording but does not delete the files;
  the Privacy section says how many are left, and "Erase history…" removes
  them, naming them in its warning.
- The speech model is cached by FluidAudio under
  `~/Library/Application Support/FluidAudio/Models`.

## Network access

Dictor uses the network only to download the speech model — the files come
from `huggingface.co`, where FluidAudio hosts them — and to ask the update
channel at `https://dictor.raulgumerov.com` for the latest version number:
shortly after it starts, when its window opens, and every six hours. Turn the
update check off in Settings → Fine-tuning → App and the app stops going online
on its own, with two exceptions, both of them the speech model from
`huggingface.co`: it is re-downloaded if the cached files ever fail their
integrity check, and a new one is downloaded when an app update brings it.

In that second case dictation keeps
working on the model already on the Mac while the new one is downloaded in the
background from the same place; nothing else is requested, and the old model
is never downloaded again.

When an update is installed, the archive is downloaded from that same channel;
its address is derived from the version number rather than taken from the
manifest, and both its SHA-256 checksum and its code signature are verified
before anything is replaced.

The request carries no identifier of you or your machine, and nothing is sent
back: the app asks for a file and reads a version number out of it. There is no
account system, advertising, analytics, or telemetry. The one thing the app
ever uploads is a report you write and send yourself — see "Reporting a
problem or an idea" below.

## The update server's logs

Like any web server, the update channel records an ordinary access log: the
time, the file requested, and the IP address the request came from. It is used
for two things — counting how many times a release was downloaded and how many
times the page was opened.

Requests the app makes to the update manifest are deliberately **not** counted.
They would show how many installs are alive and when they are in use, and that
is watching people rather than watching a download page.

Those logs are not kept. An hourly job reduces them to per-day counts —
downloads per version, page views, number of distinct addresses — and stores
those numbers. For automated visitors (search robots, scanners, command-line
tools) it also keeps the five most frequent program names of each day. No
address is written to the summary. The container's own
log holds at most 30 MB and rotates away on its own.

Nothing in this comes from the app on its own. It reports nothing unless you
write a report and press Send.

## Reporting a problem or an idea

"Report a Problem or Idea…" in the menu-bar menu, or "Write to the author" in
Settings → Main → Status and diagnostics, opens a small form: problem or idea,
your text, an optional way to reach you, and a checkbox "Attach the log and
diagnostics" (ticked for a problem, unticked for an idea). Nothing leaves until you press Send. Then it goes over HTTPS to
`https://dictor.raulgumerov.com/api/feedback`, a server run by the developer:

- always: your text, whether it is a problem or an idea, what you typed to be
  reached at, the Dictor version and build, the macOS version, and the language
  of the interface;
- only with the checkbox: a zip archive with the diagnostics report, the tail
  of the app's own log (no dictated text, by construction), crash reports for
  Dictor from `~/Library/Logs/DiagnosticReports` and samples of the app's
  stacks taken when it stopped responding (`~/Library/Logs/Dictor-stalls`),
  plus the notable lines of that log as text. The log and the diagnostics
  report name the audio devices connected to this Mac, which can include their
  owner's name.

Crash reports and stack samples are written by macOS, not by Dictor, and are
attached as they are: they can contain your macOS account name inside file
paths, the Mac model and the macOS build. They hold no dictated text and no
audio. Untick the checkbox to send the report without them.

The server stores the report for the developer to read. Your IP address is not
stored: only a salted hash of it, used to limit how many reports one address
can send. If sending fails, the form offers the old way — a new message in
your mail app with the archive attached, which goes out only if you press
Send there.

## Sharing your dictionary

"Share the dictionary" (Settings → Fine-tuning → Dictionary file) writes your own corrections — what the
model hears and what the text should say — into one file, the same file Export
produces, and opens a new message in your mail app with it attached and the
recipient filled in. The built-in sets are not included, and the file holds no
dictated text. As with a problem report, nothing is sent by the app: the
message goes out only if you press Send, and the file can be opened and read
first. Corrections can contain names you taught the app, so look before you
send.

## What smart insertion reads

To tell whether a dictation continues a sentence, smart insertion looks at the
last 80 characters before the cursor in the field the text is about to go
into, and at which app that field belongs to. It does this through the
Accessibility permission the app already needs for inserting text. Those
characters are used for one decision and dropped: they are not stored, not
written to the log, and not sent anywhere. Password fields are not read, and
neither are most terminal apps — what stands before the cursor there is a
prompt, not a sentence. The exception is Apple's Terminal, where the cursor
sits in the input line of the program you type into. Switch smart insertion
off in Settings → Fine-tuning → Text and the app stops reading the field altogether.

Claude for Mac, like other apps built on Electron, does not describe its text
fields to the system unless asked. When you dictate into it, the app asks it
once, through the standard `AXManualAccessibility` attribute, so the field the
text goes into becomes visible. This changes nothing in what is read: the same
80 characters, dropped after one decision.

## macOS permissions

- **Microphone** records speech while dictation is active.
- **Accessibility** inserts the resulting text into the focused field and, with
  smart insertion on, reads the few characters before the cursor there.
- **Input Monitoring** observes the configured global hotkey.
