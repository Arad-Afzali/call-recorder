# Changelog

Versions up to 0.1.3 are quill's. From 0.2.0 on they are Call Recorder's.

## 0.4.0 - 2026-12-30

- Add several voice files at once, put them in order, and get one text or a
  separate text for each.
- Short bits of speech close together are transcribed as one piece, and an unclear
  piece is tried again once instead of five times. This is much faster on a call
  with many short replies, and fewer words are invented.
- The window shows how far the transcription is.

## 0.3.0 - 2026-12-23

First release as a disk image.

- The app is a normal Mac app with a window and settings.
- Whisper large-v3-turbo writes the text, with a list of names and terms.
- The tracks are saved as plain AAC, which still plays after a crash. A cut
  recording is finished when the app opens again.
- The call's sound is removed from the microphone track when you use speakers.
- A warning appears when one side goes silent.
- Whisper stops when the app quits while it writes the text. The text is written
  when the app opens again.
- A Live Activity in the menu bar shows the time, on macOS 27.3 or later.

## 0.1.3 - 2026-08-04

- Fixed macOS route changes silently truncating capture: both tracks now have
  callback-progress health monitoring, route-change observation, and automated
  recovery that restarts a stalled track on the current audio route into a new
  numbered segment without touching audio already written.
- Introduced session metadata schema v2 (`tracks[].segments[]` with monotonic
  session-clock offsets, interruption records, and a
  complete/recovered/incomplete status); v1 sessions remain transcribable.
- Made the menu bar and notifications surface recovering, degraded, and
  incomplete capture instead of always showing a healthy recording, and
  carried the capture status into the readable transcript header.
- Added a deterministic macOS test suite covering the health state machine,
  recovery orchestration, stop races, schema compatibility, and
  offset-preserving transcript merges.
- Organized Quill as a multiplatform repository with native macOS, Windows,
  and Linux platform roots, stable macOS build scripts, and an explicit shared
  architecture boundary.

## 0.1.2 - 2026-08-02

- Made Windows WAV checkpoints durably order PCM and header updates so an
  interrupted recording remains decodable without declaring unwritten audio.
- Added subprocess crash tests that abort at every checkpoint boundary and
  verify the resulting files with an independent WAV decoder.

## 0.1.1 - 2026-08-02

- Fixed Windows capture startup so recording is reported only after the WAV
  file and WASAPI stream are ready.
- Resolved audio renderer processes to their user-facing application roots
  without broadening capture into shell, terminal, or service processes.
- Made process-loopback recording stop with a diagnostic when its target exits
  instead of silently continuing against an obsolete PID.
