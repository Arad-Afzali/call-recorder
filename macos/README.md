# Call Recorder for macOS

How the macOS app works, its settings and its files. Installing it is
described in the [main README](../README.md#install). The program inside the
app is a single Swift binary called `quill`.

For development:

```sh
cd macos
swift build
swift test
```

`scripts/install-macos` signs the app with your first code signing
certificate, or with the one in `QUILL_SIGN_IDENTITY`, so that macOS keeps the
permissions after a new build. Without a certificate it asks for them again.

`scripts/package-macos` makes the disk image for a release. The app in it is
signed ad hoc and not notarized.

**Requires:** macOS 15+ (Core Audio process taps for system audio — no
virtual device, no kernel extension). Apple Silicon recommended for
transcription speed.

## How to use

1. **Open Call Recorder.** Started as `quill` in a terminal, macOS gives the
   permissions to the terminal instead, and the call's side can be silent.
2. **Start Recording** (⌘R). First use prompts for microphone and System Audio
   Recording permissions. The window shows the time and both levels, the Dock
   icon shows `REC`, and macOS shows the purple recording indicator.
3. **Stop Recording** when the meeting ends. Transcription starts
   automatically; a notification fires when the text is ready.

Each session lands in `~/Recordings/<yyyy.MM.dd-HHmm>/`:

| File | Contents |
|---|---|
| `mic.aac` | your side (default input device, AAC) |
| `system.aac` | everything the Mac played — the other side of the call (AAC) |
| `mic-002.aac`, `system-002.aac`, … | additional segments, present only if capture had to restart mid-session (see below) |
| `meta.json` | start/end timestamps, duration, per-track segments/offsets, and capture status (`complete`/`recovered`/`incomplete`) |
| `recording.json` | only while recording: what is needed to finish the session after a crash |
| `transcript.json` | canonical transcript — engine provenance + timed, speaker-tagged segments |
| `transcript.md` | the same transcript rendered for reading |
| `transcribe.log` | transcription progress/errors for this session |

Two tracks on purpose: speech models do better on clean single-source audio,
and mic-vs-system is free two-party diarization — `me` vs `them` with no
speaker-identification model. Plain AAC (ADTS) on purpose: every packet stands
alone, so if the process dies mid-meeting, everything already written is still
readable. In a CAF or M4A file the packet table is written at the end, and
without it the file cannot be opened. Older sessions with `.caf` files still
work.

## Capture recovery

macOS audio routes are not stable for the length of a meeting — connecting or
disconnecting AirPods, or changing the default device, can silently stop a
capture stream. Quill watches both tracks (a one-second watchdog over callback
progress, plus route-change notifications) and, if a track stalls, restarts it
on the current route into a new numbered segment (`mic-002.aac`, …). The
already-recorded segment is never modified.

What you see while recording:

- no warning, `REC` on the Dock icon: both tracks are healthy;
- `Restarting the microphone`: a track stalled and is being restarted (up to
  three attempts);
- `The microphone was lost`: recovery failed; you get one notification, and
  the session will be marked incomplete;
- `No sound from the call`: the track is running, but it has
  been completely silent for 45 seconds while you were talking. For the
  microphone it takes 15 seconds. You get one notification, and the times are
  written in `meta.json` and at the top of the transcript.

With any warning, the Dock icon shows `!`.

On macOS 27.3 or later there is also a Live Activity in the menu bar: a red
circle and the time while recording, an orange triangle with a warning, and a
blue speech bubble while the text is written. It is drawn by the widget in
`Contents/PlugIns`, so it only works in the installed app, not from `swift run`.

At stop you get a notification if the session is `incomplete`, and the transcript header carries the same status. Transcription
still runs — every segment that has audio is transcribed and merged on the
session clock, with the gap left visible in the timestamps.

After an incident, inspect `meta.json` in the session folder: each track lists
its `segments` (with session-clock start/end offsets and frame counts) and
`interruptions` (when the stall was detected, when capture resumed, how many
attempts it took). `status` tells you whether the track is `complete`,
`recovered` (usable, with a bounded gap), or `incomplete` (audio missing at
the tail or an unrecovered stall).

## After a crash

When the app opens, it looks for session folders without `meta.json`. It builds
that file from the audio and from `recording.json`, marks the session
`incomplete`, and transcribes it like any other. The transcript says where the
recording was cut.

While it records, a small shell process waits next to the app. If the app dies,
it opens the app again, which saves the recording and clears the menu bar. The
app does not start recording again by itself: if the call is still going, click
**Start Recording**. After a power cut or a restart of the Mac, open the app
yourself.

A file or a part that cannot be transcribed is skipped and named in the
transcript. If nothing could be transcribed, no transcript is saved and the
session is tried again at the next launch.

## Transcription

On-device and automatic. The default engine is **Whisper large-v3-turbo**
through [mlx-whisper](https://github.com/ml-explore/mlx-examples/tree/main/whisper),
which you install once with `uv tool install --python 3.11 mlx-whisper`. The
model (about 1.6 GB) is downloaded on the first transcription. Only the parts
where somebody speaks are given to Whisper, in pieces of at most 28 seconds. Short ones close together are joined, and each
piece gets the word list from the settings.

The other engine is **Parakeet TDT 0.6B v2**, quill's original. It is faster,
but only for English. It runs through
[FluidAudio](https://github.com/FluidInference/FluidAudio), and its models
(about 600 MB) are also downloaded on first use.

Before that, the app checks if the call's sound is also in the microphone track,
a moment later. That happens with speakers. If it is there, it is removed from
the audio given to the engine; the files on disk are not changed. With
headphones nothing is found and nothing is touched. `transcribe.log` says when
it was used.

Each track is transcribed separately, shifted by its start offset so both
share one clock, and merged by timestamp. Jobs run in a serial queue — you can
start a new recording while the last one transcribes. Unfinished jobs resume
on next launch (the filesystem is the queue: a session with `meta.json` but no
`transcript.json` is pending). Failures append to the session's
`transcribe.log` and never block later jobs.

## Config

The Settings window writes to `~/.config/quill/config.json`. It keeps keys it
does not show, such as `on_stop`:

```json
{
  "recordings_dir": "~/Recordings",
  "transcription": { "enabled": true, "engine": "whisper", "language": "en", "words": ["Kubernetes"] },
  "on_stop": "my-hook"
}
```

- `recordings_dir` — where sessions land. Resolution order: `--out` flag >
  config > `~/Recordings`.
- `transcription.enabled` — set `false` to just record.
- `transcription.engine`: `whisper` or `parakeet`.
- `transcription.language`: a Whisper language code. Without it, the language
  is detected.
- `transcription.words`: names and terms for Whisper to spell right.
- `mic_voice_processing` — Apple's echo cancellation on the mic (default off).
  Not needed for speakers any more, because the call's sound is removed after
  the recording. While the voice unit is live, macOS also lowers other playback
  slightly.
- `on_stop` — shell command spawned with the session directory as its
  argument, **after the transcript is written** (or right after recording if
  transcription is disabled). Wire it to whatever comes next: summarization,
  filing, indexing.

## CLI

```sh
quill                        # open the app (^C to quit)
quill run --out <dir>        # custom recordings root (default ~/Recordings)
quill transcribe <path>      # an audio file, or a session folder again
quill doctor                 # check permissions, recordings folder, models
```

## Stack

- **Swift** — single SPM executable target
- **Core Audio process tap** (`AudioHardwareCreateProcessTap`, macOS 14.2+) —
  system audio capture via a private aggregate device
- **AVAudioEngine** — mic capture
- **AVAudioFile** — streaming AAC encode into ADTS files
- **mlx-whisper** or **FluidAudio / Parakeet** — on-device transcription
- **SwiftUI**: the main window and the Settings window
- **ActivityKit and WidgetKit**: the Live Activity in the menu bar

## Gotchas

- A global tap records *everything* the Mac plays — notification dings,
  music, all of it. Don't play Spotify during meetings (or ask for a
  per-process picker if it bothers you).
- If recordings come out silent, check System Settings → Privacy & Security →
  Screen & System Audio Recording.
- Parakeet v2 is English-only.
- The binary embeds its Info.plist (`__TEXT,__info_plist`) so TCC can
  attribute permissions to quill itself when it runs outside the app bundle.
