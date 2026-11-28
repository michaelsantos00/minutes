<div align="center">

![Minutes: a coral app icon with a white sound wave, beside the name Minutes](Brand/banner.png)

**Private meeting notes, written on your Mac.**

</div>

Minutes records both sides of a call, your microphone and your Mac's audio, without joining the meeting. It transcribes as people talk, keeps a notepad beside the live transcript, and writes up clean notes when the call ends. Everything happens on your Mac unless you choose a cloud model.

> **Early preview.** Minutes is new. Some paths haven't been tried on real calls yet; see [Status](#status).

![A meeting's notes in Minutes: summary, key points, decisions and action items](docs/images/notes.png)

## What it does

- **Records without a bot.** Your microphone is "Me" and everything your Mac plays is "Them", so it works with any call app.
- **Transcribes live, on your Mac.** Apple's built-in speech engine, or an open model you download (NVIDIA Parakeet) for higher accuracy.
- **Tells people apart.** When a call ends, each voice gets its own label. Name someone once and Minutes recognizes them in later calls.
- **Writes notes you can act on.** Your own notes and the transcript become a summary, decisions and action items, with templates for 1:1s, client calls, interviews and more. You can ask questions about any meeting.
- **Lets you choose the model.** Apple Intelligence on your Mac, Private Cloud Compute, open models you download (MLX), Ollama, any OpenAI-compatible server, or Claude with your own key.
- **Dictates anywhere.** Hold a key, talk, let go: the text lands in whatever app you're typing in, exactly as said, cleaned up, or polished.
- **Keeps your files readable.** Store meetings in any folder, with notes saved as Markdown, Word, Rich Text or HTML and transcripts as SRT or WebVTT.
- **Knows your calendar.** Meetings are named from your calendar, and Minutes can offer to record when a call starts.

<table>
<tr>
<td width="50%"><img src="docs/images/transcript.png" alt="A transcript with each speaker labelled by name in their own color"></td>
<td width="50%"><img src="docs/images/dictation.png" alt="The dictation bar showing live words over an email being written"></td>
</tr>
</table>

## Privacy

- Audio and transcripts stay on your Mac.
- Notes are written on your Mac unless you pick Private Cloud Compute, Claude, or a server of your own. Then only the transcript and your notes are sent, when notes are written or you ask a question.
- Models are downloaded only when you ask, from Hugging Face, Apple or Ollama. There are no accounts, analytics or telemetry.
- Voiceprints of people you choose to remember stay in a file on your Mac. Delete them any time in Settings › People.

## Requirements

- macOS 27 or later on Apple silicon
- Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) to build

## Build and run

```sh
brew install xcodegen
git clone https://github.com/michaelsantos00/minutes.git
cd minutes
./scripts/build.sh       # Debug build
./scripts/install.sh     # Release build into ~/Applications, then launch
```

The first build fetches the Swift packages and compiles MLX, which takes a few minutes.

Builds are signed ad hoc, so macOS asks for permissions again after each rebuild. To sign with your own certificate and keep them, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and fill in your team.

The app has headless self-tests for transcription, speaker labels, notes, file formats and dictation. [CLAUDE.md](CLAUDE.md) lists them and explains how the app fits together.

## Permissions

| Permission | Why |
| --- | --- |
| Microphone | Your side of the call, and dictation |
| System audio recording | The other side of the call |
| Speech recognition | Transcription on your Mac |
| Calendars (optional) | Meeting titles and attendees |
| Notifications (optional) | "Call detected" prompts |
| Accessibility (dictation only) | Noticing the shortcut in other apps and pasting what you said |

## Models

Minutes works out of the box with the models built into macOS. Optional models download from Settings › Models, each under its own license:

- **Speech:** the NVIDIA Parakeet family, as Core ML builds by [FluidInference](https://huggingface.co/FluidInference): CC BY 4.0.
- **Speakers:** pyannote community-1 with WeSpeaker, as a Core ML build by FluidInference: see its [notice](https://huggingface.co/FluidInference/speaker-diarization-coreml/blob/main/NOTICE.md).
- **Notes:** open models from [mlx-community](https://huggingface.co/mlx-community), such as Qwen (Apache 2.0), Gemma (Gemma Terms of Use) and Llama (Llama 3.2 Community License).

Check a model's license before you rely on it.

## Status

Tested with the app's self-tests: file and live transcription with Apple's engine and Parakeet; notes with Apple's on-device model, downloaded MLX models and Ollama; speaker labels on a real four-person meeting, and recognizing the same people in a later meeting; every file format; and dictation's recognition, cleanup and AI polish.

Not yet tried end to end: a full live recording of a real call, switching audio devices mid-call, dictation pasting into every app, and notes with Claude or Private Cloud Compute. Bug reports are welcome.

## License

Minutes is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE). You may use, change and share it for any noncommercial purpose, such as personal use, research, teaching or a nonprofit's work. Commercial use isn't permitted, which is why it isn't "open source" in the OSI sense.

Swift packages keep their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The name, icon and colors are described in [docs/brand.md](docs/brand.md).

Minutes isn't affiliated with Apple, NVIDIA, Google, Meta, Anthropic or Hugging Face. Their names and marks belong to their owners.
