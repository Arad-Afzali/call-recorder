<p align="center"><img src="docs/icon.png" width="96" alt="Call Recorder icon"></p>

# Call Recorder

A small Mac app that records your online calls and writes them down. It saves your microphone and the sound of the call as two separate tracks, so the text shows who said what: `me` or `them`. The recording and the transcription both run on your Mac.

<p align="center"><img src="docs/screenshot.png" width="760" alt="The Call Recorder window, with a list of recordings and the text of a made-up call"></p>

This is an early version. The transcription was tested on recordings, but the app has been used on only one real call so far, so keep a second recording of anything important.

## Features

- It is not tied to one call app or website, because it records the sound of the Mac. No bot joins the call.
- Whisper large-v3-turbo writes the text, in many languages. It only gets the parts where somebody is speaking, because it tends to invent words in silence.
- You can give it a list of names and technical terms, so it has a better chance to spell them right.
- It works with headphones or speakers, without a setting. If your microphone also heard the call through the speakers, that sound is removed before the transcription.
- While you record, the window shows a sound level for each side. If one side goes silent when it should not, you get a warning and a notification, and the time is written in the transcript.
- On macOS 27.3 or later, a Live Activity in the menu bar shows the time while it records or writes the text.
- If the app or the Mac stops in the middle of a call, the recording up to that point is kept. After a crash the app opens again by itself, finishes the recording and writes the text. It does not start a new recording.
- It also turns voice files into text, for example a phone recording of a meeting. You can add several at once, put them in order and get one text.
- It does not start at login, and it has no account and no cloud.

## Install

You need macOS 15 or later and a Mac with Apple Silicon.

1. Download the `.dmg` file from the [releases page](https://github.com/Arad-Afzali/call-recorder/releases/latest), open it, and drag Call Recorder to Applications.
2. Open the app. The first time macOS blocks it, because the app is not notarized by Apple. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You do this once for each version.
3. Install [uv](https://docs.astral.sh/uv/), then run this in the Terminal to install Whisper:

   ```sh
   uv tool install --python 3.11 mlx-whisper
   ```

The first transcription downloads the Whisper model (about 1.6 GB). After that it works offline. If you only need English, you can skip step 3 and choose Parakeet in the settings.

### Build it yourself

This also needs Xcode. An app you build is not blocked by macOS.

```sh
git clone https://github.com/Arad-Afzali/call-recorder.git
cd call-recorder
./scripts/build-macos
./scripts/install-macos
```

To use the command line tool as well, link it to a folder in your `PATH`:

```sh
ln -s "/Applications/Call Recorder.app/Contents/MacOS/quill" ~/.local/bin/quill
```

## Record a call

1. Open Call Recorder and click **Start Recording**. The first time, macOS asks for the microphone and for system audio.
2. Check that both level bars, *Me* and *Them*, move when each side talks. You can close the window during the call: the Dock icon shows `REC` while it records, and `!` if something is wrong.
3. Click **Stop Recording** at the end. The transcription starts by itself, and a notification tells you when it is ready.

The text appears in the window, where you can copy it. It is also saved as `~/Recordings/<date-time>/transcript.md`, next to the audio.

Headphones still give the best result. With speakers, the app removes the other side from your microphone track, but a word can be lost when both of you talk at the same time. The app records everything the Mac plays, so turn on Do Not Disturb.

Ask the other people before you record them. In many places the law requires it.

## Transcribe voice files

Click **Add Voice Files**, or drop the files on the window. It reads the usual formats, such as M4A, MP3 and WAV, and the Opus files of WhatsApp.

If you add two or more, you can drag them into the right order first. Then choose one text for all of them, with the name of each file above its part, or a separate text for each file.

The app keeps a copy of the files with your other recordings. The text has no speaker names.

From the terminal:

```sh
quill transcribe meeting.m4a
```

This saves the text as `meeting.md` in the same folder.

## Settings

Open them with **Call Recorder > Settings**: the engine, the language, your names and terms, and where recordings are saved.

They are stored in `~/.config/quill/config.json`, which you can also edit by hand:

```json
{
  "recordings_dir": "~/Recordings",
  "transcription": {
    "engine": "whisper",
    "language": "en",
    "words": ["Kubernetes", "Grafana"]
  }
}
```

The [macOS documentation](macos/README.md) has the other keys, the files of a recording and troubleshooting.

## Credits

Call Recorder is based on [quill](https://github.com/humanitas-labs/quill) by Humanitas Labs. Quill does the difficult part, capturing the sound of the call, and the command line tool still has its name. The app window, Whisper, the removal of the speaker sound, the warnings and the crash recovery were added here.

The transcription uses [mlx-whisper](https://github.com/ml-explore/mlx-examples/tree/main/whisper) and OpenAI's Whisper model, or [FluidAudio](https://github.com/FluidInference/FluidAudio) with Parakeet, which is faster but only knows English.

The `windows` and `linux` folders come from quill and are unchanged. Call Recorder itself is only for the Mac.

## License

[MIT](LICENSE)
