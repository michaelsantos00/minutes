<div align="center">

![Minutes: a coral app icon with a white sound wave, beside the name Minutes](Brand/banner.png)

**Private meeting notes, written on your Mac.**

[**Download Minutes**](https://github.com/michaelsantos00/minutes/releases/latest)

For Macs with Apple silicon and macOS 27 or later · Free for personal use

</div>

Minutes listens to your calls the way you do, through your microphone and your Mac's speakers. No bot joins the meeting. It writes down what everyone says as they say it, keeps a notepad beside the transcript, and turns it all into clean notes when the call ends. Everything stays on your Mac unless you choose otherwise.

![A meeting's notes in Minutes: summary, key points, decisions and action items](docs/images/notes.png)

## What it does

- **Works with any call app.** Zoom, Teams, Google Meet, Slack, FaceTime, a phone call through your Mac: if you can hear it, Minutes can write it down. Your microphone is "Me" and everything your Mac plays is "Them".
- **Transcribes live, on your Mac.** With Apple's built-in speech recognition, or a free open model you download for higher accuracy.
- **Knows who said what.** When a call ends, each voice gets its own label. Name someone once and Minutes recognizes them in later calls.
- **Writes notes you can act on.** Your notes and the transcript become a summary, decisions and action items. There are templates for 1:1s, client calls, standups, interviews and sales calls, and you can ask questions about any meeting ("What did we agree on?").
- **Notices your meetings.** It names meetings from your calendar, can offer to record when a call starts, asks whether to stop when the call is over, and can add the summary and action items to the calendar event.
- **Lets you choose the AI.** Apple Intelligence on your Mac, open models you download, or, if you prefer, Private Cloud Compute, Claude with your own key, Ollama or any OpenAI-compatible server.
- **Dictates anywhere.** Hold a key, talk, let go: your words land in whatever app you're typing in, exactly as said, tidied up, or polished.
- **Keeps your notes yours.** Meetings are saved as ordinary files (Markdown, Word, Rich Text or HTML notes; text, SRT or WebVTT transcripts) in any folder you like.

<table>
<tr>
<td width="50%"><img src="docs/images/transcript.png" alt="A transcript with each speaker labelled by name in their own color"></td>
<td width="50%"><img src="docs/images/dictation.png" alt="The dictation bar showing live words over an email being written"></td>
</tr>
</table>

## Getting started

1. [Download the latest version](https://github.com/michaelsantos00/minutes/releases/latest), open the disk image and drag **Minutes** into **Applications**.
2. Open Minutes. Min, the little bar with a pencil behind its ear, walks you through setup: allowing the microphone and your Mac's sound, picking how to transcribe and write notes, and the optional extras. Downloads keep going in the background, and you can change everything later in Settings.
3. When a call starts, click **Record** (or let Minutes offer to). Type your own notes as you go if you like. When the call ends, your notes are written for you.

![The welcome guide: Min waving beside "Hi, I'm Min!" and what Minutes does](docs/images/welcome.png)

Minutes asks for these permissions when it needs them:

| Permission | What it's for |
| --- | --- |
| Microphone | Your side of the call, and dictation |
| Screen & System Audio Recording | The other side of the call. Minutes records your Mac's sound only, never the screen. |
| Speech recognition | Transcribing on your Mac |
| Calendars (optional) | Meeting names and who's invited, and adding notes to events |
| Notifications (optional) | "Call detected" prompts |
| Accessibility (dictation only) | Noticing the dictation key in other apps and pasting what you said |

## Privacy

- Audio and transcripts stay on your Mac.
- Notes are written on your Mac unless you choose Private Cloud Compute, Claude or a server of your own. Then only the transcript and your notes are sent, when notes are written or you ask a question.
- Models download only when you ask, from Apple, Hugging Face or Ollama.
- There are no accounts, no analytics and no tracking.
- Voiceprints of people you choose to remember stay in a file on your Mac. Forget anyone any time in Settings › People.

## Questions

**Will the other people know?** Minutes doesn't join the call, so nobody sees a bot or a notice. That makes telling them your job. In many places it's the law that everyone agrees before a call is recorded or transcribed, so ask first.

**Headphones or speakers?** Either. On speakers your microphone hears the call too, so Minutes removes those repeated words from your side of the transcript.

**What does it cost?** Nothing for personal and other noncommercial use. If you choose a paid cloud model, such as Claude with your own key, that provider bills you.

**Where are my meetings kept?** In `~/Library/Application Support/Minutes/Meetings`, or any folder you choose in Settings › Storage. Each meeting is a folder with its notes and transcript as readable files.

**How do I update?** Download the new version and drag it into Applications, replacing the old one. Your meetings and settings stay. To hear about new versions, watch this repository's releases (Watch › Custom › Releases).

**How do I remove it?** Quit Minutes and move it to the Trash. Your meetings stay in the folder above until you delete it, and downloaded models are in `~/Library/Application Support/Minutes/Models`.

**Does it work on Intel Macs or older macOS?** No. It relies on Apple silicon and on speech and AI features that arrived in macOS 27.

## Early preview

Minutes is new. Transcription, speaker labels, notes and dictation are tested, but it hasn't yet been through many real calls on many Macs. If something goes wrong, please [open an issue](https://github.com/michaelsantos00/minutes/issues/new/choose) and say what happened. Please don't attach recordings or transcripts of real meetings.

<div align="center">

![Min through a meeting: waving hello, listening, thinking, writing, and celebrating when the notes are done](docs/images/min.png)

</div>

---

## The bits and pieces

Everything below is for developers: how to build Minutes, how it's put together, and how a release is made.

### Building from source

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/michaelsantos00/minutes.git
cd minutes
./scripts/build.sh       # Debug build
./scripts/install.sh     # Release build into ~/Applications, then launch
```

The first build fetches the Swift packages and compiles MLX, which takes a few minutes. `project.yml` is the source of truth for the Xcode project; the scripts regenerate `Minutes.xcodeproj`, so never edit it by hand. Build products go to `~/Library/Developer/Xcode/DerivedData/Minutes-local`, outside the source folder.

Builds are signed ad hoc, so macOS asks for permissions again after every rebuild. To keep them, sign with your own certificate: copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` (git-ignored) and fill in your team.

### How it fits together

A SwiftUI app with no server. The main parts, in `Minutes/`:

| Folder | What's there |
| --- | --- |
| `Audio/` | The microphone (plain `AVAudioEngine`, no voice processing, so the call app's mic is left alone) and the Mac's output through a Core Audio process tap |
| `Transcription/` | Apple's `SpeechAnalyzer` or Parakeet on Core ML, live per stream; telling speakers apart after the call (pyannote via [FluidAudio](https://github.com/FluidInference/FluidAudio)); echo removal; `RecordingSession`, which runs a recording |
| `AI/` | Writing notes with any provider, including long meetings split into parts and merged; open models through [MLX](https://github.com/ml-explore/mlx-swift-lm) behind the same `FoundationModels` session as Apple's |
| `Dictation/` | The shortcut watcher, recognizers, cleanup and polish, pasting, and the floating bar |
| `Detection/` | Noticing calls from Core Audio's process list, and deciding when a meeting is over |
| `Calendar/` | EventKit: meeting names, attendees, notes in events |
| `Models/`, `Support/` | Meetings and people as JSON, settings, readable exports |
| `Views/` | The windows, the welcome guide and Min, who is drawn from shapes rather than images |

[CLAUDE.md](CLAUDE.md) is the detailed tour: how each piece works, the measurements behind the choices, conventions, and what's verified.

### Self-tests

The built app runs headless checks and prints `SELFTEST OK` or `SELFTEST ERROR: …`. For example:

```sh
BIN=~/Library/Developer/Xcode/DerivedData/Minutes-local/Build/Products/Debug/Minutes.app/Contents/MacOS/Minutes
say -o /tmp/s.aiff "Sarah will send the draft by Friday."
$BIN --selftest-file /tmp/s.aiff                          # transcribe a file with Apple's engine
$BIN --selftest-enhance apple /tmp/s.aiff                 # notes with Apple's on-device model
$BIN --selftest-speakers call.wav --engine parakeet-ultra # label a recording by voice
$BIN --selftest-onboarding /tmp/guide                     # draw every page of the welcome guide
```

There are about twenty, covering file and live transcription, speakers and people, notes, echo removal, file formats, dictation, calendar notes and the welcome guide. CLAUDE.md lists them all. The README images come from `--selftest-brand-shots docs/images` (Debug builds).

### A test copy

`./scripts/install-test-copy.sh` installs "Minutes Test" beside the real app, with its own bundle id, settings, permissions, keychain items and data folder. It starts like a fresh install, welcome guide and all, and never touches your real meetings. `--reset` starts it over; `--remove` deletes it.

### Making a release

`./scripts/release.sh` builds with the hardened runtime, signs with your Developer ID, has Apple notarize the app and the disk image, staples both and writes `build/release/Minutes-<version>.dmg` with its SHA-256. It needs a Developer ID Application certificate (named in `Config/Signing.local.xcconfig`) and notarization credentials: either `NOTARY_PROFILE` (saved with `xcrun notarytool store-credentials`) or an App Store Connect API key in `NOTARY_KEY`, `NOTARY_KEY_ID` and `NOTARY_ISSUER`. `--no-notarize` builds and signs only. The version lives in `project.yml`.

Install `dmgbuild` for the Finder installer layout with `pipx install dmgbuild==1.6.5`, or set `DMGBUILD` to an executable in a Python virtual environment. To preview the installer with an existing app build, run `./scripts/package-dmg.sh /path/to/Minutes.app /tmp/Minutes-preview.dmg`.

### Models and their licenses

Minutes works out of the box with the models built into macOS. Optional models download from Settings › Models, each under its own license:

- **Speech:** the NVIDIA Parakeet family, as Core ML builds by [FluidInference](https://huggingface.co/FluidInference): CC BY 4.0.
- **Speakers:** pyannote community-1 with WeSpeaker, as a Core ML build by FluidInference: see its [notice](https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/main/NOTICE.md).
- **Notes:** open models from [mlx-community](https://huggingface.co/mlx-community), such as Qwen (Apache 2.0), Gemma (Gemma Terms of Use) and Llama (Llama 3.2 Community License).

Check a model's license before you rely on it.

### What's tested, and what isn't yet

Tested with the self-tests: file and live transcription with Apple's engine and Parakeet; notes with Apple's on-device model, downloaded MLX models and Ollama; speaker labels on a real four-person meeting, and recognizing the same people in a later one; echo removal replayed from a real call's two recordings; every file format; dictation's recognition, cleanup and polish; and every page of the welcome guide.

Not yet tried end to end: many live recordings of real calls, switching audio devices mid-call, dictation pasting into every app, and notes with Claude or Private Cloud Compute. CLAUDE.md keeps the full list.

### Contributing

Bug reports, especially from real calls, help most right now. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Minutes is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE). You may use, change and share it for any noncommercial purpose, such as personal use, research, teaching or a nonprofit's work. Commercial use isn't permitted, which is why it isn't "open source" in the OSI sense.

Swift packages keep their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The name, icon, colors and Min are described in [docs/brand.md](docs/brand.md).

Minutes isn't affiliated with Apple, NVIDIA, Google, Meta, Anthropic or Hugging Face. Their names and marks belong to their owners.
