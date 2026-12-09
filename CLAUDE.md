# Minutes

A native macOS meeting notetaker. It records your mic ("Me") and the Mac's audio output ("Them") without joining the call, transcribes both live on-device, keeps a notepad beside the live transcript, and writes structured notes when the meeting ends.

## Stack

- SwiftUI app, **macOS 27+**, Apple silicon. Swift 6.4 toolchain in **Swift 5 language mode** (`SWIFT_VERSION: 5.0`) to keep audio-callback concurrency warnings from becoming errors.
- **XcodeGen**: `project.yml` is the source of truth. `Minutes.xcodeproj` is generated — never hand-edit it. Run `xcodegen generate` after adding, removing or moving files.
- Frameworks: AVFoundation, CoreAudio (process taps), Speech (`SpeechAnalyzer`/`SpeechTranscriber`), FoundationModels, EventKit, UserNotifications.
- Swift packages (declared in `project.yml`, resolved into DerivedData), only for open models:
  - `mlx-swift-lm` (MLXLLM, MLXLMCommon, MLXFoundationModels) + `swift-huggingface` + `swift-transformers`: open note-writing models via MLX. Imports stay in `AI/LocalLLM.swift`, since MLXLMCommon's `LanguageModel`/`Tokenizer` clash with FoundationModels. The Hugging Face macros (`MLXHuggingFace`) are deliberately not used, so command-line builds need no macro trust; `LocalLLM.swift` has the hand-written tokenizer bridge instead.
  - `FluidAudio`: Parakeet speech models and the speaker model (pyannote) on Core ML. Imports stay in `Transcription/Parakeet.swift` and `Transcription/SpeakerSeparation.swift` (FluidAudio has its own `Speaker` type).
- Signing: `Config/Signing.xcconfig` signs ad hoc by default; a git-ignored `Config/Signing.local.xcconfig` (see the `.example`) sets your own identity, e.g. `Developer ID Application`. Hardened runtime on, as notarization requires (`Config/Minutes.entitlements`: microphone + calendars; Xcode turns it off for ad-hoc Debug builds), not sandboxed. Stable signing matters — TCC permissions (mic, system audio, Accessibility) are tied to the signature, so ad-hoc builds ask again after rebuilding.

## Commands

```sh
./scripts/build.sh            # Debug build (DerivedData stays OUT of this synced folder)
./scripts/build.sh Release    # Release build
./scripts/install.sh          # Release build → ~/Applications/Minutes.app, then launch
./scripts/install-test-copy.sh [--reset|--remove]   # a separate "Minutes Test" (bundle id com.devenio.Minutes.test): starts
                              # like a fresh install, never touches the real app's settings, permissions, keys or data
./scripts/release.sh [--no-notarize]   # Developer ID build → notarized + stapled build/release/Minutes-<version>.dmg (+ .sha256);
                              # needs NOTARY_PROFILE, or NOTARY_KEY/NOTARY_KEY_ID/NOTARY_ISSUER (an App Store Connect API key)
```

Releases: bump `CFBundleShortVersionString`/`CFBundleVersion` in `project.yml`, commit, tag `vX.Y.Z`, run `release.sh` from a clean checkout of the tag, then `gh release create vX.Y.Z build/release/Minutes-X.Y.Z.dmg build/release/Minutes-X.Y.Z.dmg.sha256`. The README's Download link points at `releases/latest`. README images: `--selftest-brand-shots docs/images` (Debug).

Builds use `~/Library/Developer/Xcode/DerivedData/Minutes-local` — keep build products out of the source folder (it may live in a synced folder).

### Self-tests (headless, run the built binary)

```sh
BIN=~/Library/Developer/Xcode/DerivedData/Minutes-local/Build/Products/Debug/Minutes.app/Contents/MacOS/Minutes
say -o /tmp/s.aiff "Sarah will send the draft by Friday."
$BIN --selftest-file /tmp/s.aiff                        # file transcription (Apple speech)
afconvert -f WAVE -d LEF32@48000 -c 2 /tmp/s.aiff /tmp/s.wav
$BIN --selftest-stream /tmp/s.wav                       # live path: resample + streaming analyzer
$BIN --selftest-download parakeet-ultra                 # download a Parakeet model (or parakeet-v2, parakeet-ja)
$BIN --selftest-file /tmp/s.aiff --engine parakeet-ultra
$BIN --selftest-stream /tmp/s.wav --engine parakeet-ultra --realtime   # --realtime paces like a mic and prints live previews
$BIN --selftest-download mlx-community/Qwen3.5-4B-4bit  # download an MLX note model
$BIN --selftest-download speakers                       # download the speaker model
$BIN --selftest-speakers call.wav --engine parakeet-ultra [--resume] [--names "Sam,Dan"] [--render out.png] [--notes mlx --model …]
                                                        # label a recording by voice; --render draws the transcript view to a PNG
$BIN --selftest-relabel call.wav --engine parakeet-ultra  # the after-recording relabel path in a throwaway store, incl. a resumed recording
$BIN --selftest-people a.wav b.wav [c.wav…] --engine parakeet-ultra  # name everyone in a, check recognition in the rest, rename + forget (throwaway stores)
$BIN --selftest-enhance mlx /tmp/s.aiff --model mlx-community/Qwen3.5-4B-4bit
$BIN --selftest-files meeting.json [--out dir]           # every notes/transcript file format, rename cleanup, moving the meetings folder: everything / meetings only / nothing (throwaway folders)
$BIN --selftest-popular                                 # the live "Top 10 on Hugging Face" lists
$BIN --selftest-dictation-text                          # dictation cleanup rules + paste key, Accessibility, shortcut watcher
$BIN --selftest-dictation speech.wav --speech apple|parakeet-ultra --style exact|clean|polish [--long] [--realtime] [--prewarm] [--twice]
                                                        # --prewarm loads the polish model at "key down"; --twice times a warm second polish
$BIN --selftest-dictation-pipe speech.wav --speech apple|parakeet-ultra   # audio from before the speech model was ready isn't lost
$BIN --selftest-hud out.png                             # the floating dictation bar in five states
$BIN --selftest-calendar-notes                          # the summary + action items picked for a calendar event, and replacing them
$BIN --selftest-integrations [meeting.json] [--render dir]  # what's sent (JSON/Markdown), a webhook to a local server, commands
                                                        # (stdin, env, failure, timeout), the Shortcuts CLI; --render draws Settings + the Send sheet
$BIN --selftest-mcp                                     # the MCP server for agents: this binary run with --mcp on throwaway meetings, both protocol
                                                        # eras, every tool, "what's new" memory, private/recording meetings, blocking, access off,
                                                        # connecting Claude Desktop/Cursor configs
$BIN --selftest-onboarding out-dir                      # every page of the welcome guide (light + dark), Min's poses and Min in the main window, as PNGs
$BIN --selftest-meeting-end [out.png]                   # when a meeting counts as over (made-up timelines); with a path, the popup
                                                        # drawn, incl. the real panel while Minutes isn't active, and a click on it
$BIN --selftest-enhance apple /tmp/s.aiff               # notes via Apple on-device model
$BIN --selftest-enhance apple /tmp/s.aiff --context 600 # force the long-meeting chunking path
$BIN --selftest-enhance apple meeting.json              # notes from a saved meeting.json, no audio (also exercises decoding)
$BIN --selftest-enhance ollama /tmp/s.aiff --model qwen3:8b
$BIN --selftest-audio-clients                           # which processes use mic/speakers now
$BIN --selftest-echo [them.wav me.wav] [--engine parakeet-ultra]  # echo removal: fixed cases; with two recordings, a simulated
                                                        # call on speakers (your mic hears them) transcribed and cleaned
$BIN --selftest-echo-call them.caf me.caf [--engine parakeet-ultra] [--cache lines.json]
                                                        # a real call's two recordings replayed as the lines came in: echo delay
                                                        # by minute, words left live/after stop, each line kept; --cache skips re-transcribing
```

Each prints `SELFTEST OK` or `SELFTEST ERROR: …` and exits. Self-test runs don't start the call detector.

## Layout

```
Minutes/
  App/            main.swift (`--mcp` → MCPServer, else the app), MinutesApp (scenes: main Window "main", Settings, MenuBarExtra),
                  AppModel (root state + actions), SelfTest
  Models/         Meeting (+ TranscriptSegment, Voice, ChatMessage, NoteTemplate), MeetingStore (JSON persistence),
                  People (Person, PeopleStore, SpeakerNames: naming for one call or everywhere)
  Audio/          MicCapture (plain AVAudioEngine input, no voice processing), SystemAudioCapture (CATapDescription + aggregate device), MonoResampler
  Transcription/  Transcription (SpeechEngine, SpeechBackend protocol, AppleSpeechBackend, LiveStreamTranscriber), Parakeet (models, runtime,
                  ParakeetBackend, UtteranceSegmenter), SpeakerSeparation (speaker model, analysis), VoiceMatcher (lines → voices; EchoFilter: speaker echo out of "Me"),
                  RecordingSession (orchestrates a recording; hands a FinishedRecording to AppModel)
  AI/             LLMClient (Apple on-device / Private Cloud Compute / downloaded MLX model / Anthropic / Ollama / OpenAI-compatible, streaming),
                  LocalLLM (MLX model catalog, downloads, MLXLanguageModel), NotesWriter (prompting + long-meeting map-reduce),
                  NotesEngine (UI-facing state), Prompts, ModelManager (all downloads: Apple speech, Parakeet, MLX, Ollama),
                  HubCatalog (live "Top 10 on Hugging Face" lists)
  Dictation/      DictationController (state machine), HotkeyMonitor (event tap), DictationRecognizer (Apple DictationTranscriber /
                  Parakeet + DictationMic), DictationText (cleanup, voice commands, AI polish), TextInserter (paste + clipboard
                  restore), DictationHUD (floating bar), DictationHistory (+ window), DictationSettings (enums + settings keys)
  Agents/         MCPServer (`Minutes --mcp`, read-only, stdio), AgentLibrary (AgentSettings, AgentPaths, AgentStatus, AgentLedger:
                  who connected / what they've seen / access log), AgentSetup (adds Minutes to Claude Desktop, Cursor; snippets)
  Calendar/       CalendarService (EventKit, per-calendar visibility, "only real meetings" filter)
  Detection/      CallDetector (polls Core Audio process objects for mic/speaker use by watched apps; MeetingEndRules +
                  MeetingEndMonitor: is the recorded meeting over?), Notifier (notifications; MeetingEndPanel: the popup)
  Views/          ContentView (+ sidebar, home, menu bar), MeetingDetailView, MarkdownView, SettingsView, DetectionSettingsView,
                  OnboardingView (the welcome guide), IntegrationsView (Settings tab + Send sheet), Min (the character, MinCallout, confetti, brand colors,
                  type: `Font.display` = New York for titles, `Reading` = the 700 pt column, margins, body size)
  Support/        AppSettings (UserDefaults keys/defaults), Keychain, Fmt, MarkdownExport, MeetingFiles (readable notes/transcript files),
                  Integrations (Integration, IntegrationStore, MeetingPayload: what's sent, IntegrationRunner: webhook/Shortcut/command)
tools/make-icon.swift   regenerates AppIcon.appiconset
```

## How it works

- **Recording** (`RecordingSession.start`): asks for mic permission → prepares the speech engine (Apple: makes sure the model for the locale is installed via `AssetInventory`; Parakeet: loads the model) → creates two `LiveStreamTranscriber`s → starts `MicCapture` (→ Me) and `SystemAudioCapture` (→ Them). If the system tap fails, it records the mic only and shows a warning banner. Volatile (in-progress) results show live; final results go to `MeetingStore.appendSegment`, which merges consecutive lines from the same speaker. "Resume recording" offsets timestamps by the existing duration. Both streams are timed from one shared uptime origin (`LiveStreamTranscriber.startClock`), so the stream that starts later (the tap) begins with silence and Me/Them timestamps line up.
- **No voice processing on the mic**: on macOS, `setVoiceProcessingEnabled` changes the shared microphone for every app. Measured on a Slack huddle (2026-11-30): the call app's mic stream restarted as raw 3-channel input, input gain dropped 1.0 → 0.81, it cut out ~0.8 s three times, and the speakers were ducked to 0.18 even with `duckingLevel: .min`. The caller heard a quiet, thin "transistor radio" voice. So `MicCapture` reads the mic as it is and never touches the output device.
- **Echo** (setting `echoCancellation`, shown as "Remove echo from your side", on by default): on speakers, the mic also hears the call. `EchoFilter` (in `VoiceMatcher.swift`) removes "Me" words that repeat "Them" at about the same time:
  - Runs of 3+ words: a local alignment allowing a misheard (one letter off), missing or extra word, and two words written as one ("time frame"/"timeframe"). Words are compared with numbers spelled out ("23rd" = "twenty third"), casual forms expanded ("gotta" = "got to") and sound-alikes merged ("no"/"know").
  - Around them: a word or two between two runs, small words at the edge ("and", "it was"), and, in a line that's mostly echo, up to 3 words heard while "Them" was talking (unless they're a quick "yeah", "right"…). A line of 1–2 words that repeats "Them" while it was said (0.7 s), or a stray small word mid-sentence of theirs, goes too.
  - Timing: each word's time comes from the recognizer (`SpokenWord`: Apple's `audioTimeRange` runs, Parakeet's token timings → `WordClock`), else its share of the line's characters. Timed words must be within 0.8 s after the delay, by share within 1.5 s.
  - Delay: measured, not fixed. `measureDelay` finds the delay 3+ content words of a line agree on (within 0.25 s, between −1 and 2.5 s); a line is checked with the median of the 5 nearest *other* lines' delays (so one read-back doesn't count as echo). Needed because the two recordings drift: on a real 16-minute call (2026-12-08) echo came 0.1 s late until minute 11, then 1.35 s late, after the mic stream gained 1.35 s of padding (12 short holes in 20 s, each filled with silence by `padGap`).
  - `EchoTracker` (in `RecordingSession`): the "Them" line usually arrives after its echo, so each final "Me" line is checked when it arrives and again whenever a "Them" line lands within 2.5 s (`MeetingStore.replaceLines`, debounced save); the in-progress "Me" preview is filtered too. On stop, every line is checked once more. Off while the output is headphones (`AudioRoute.outputIsHeadphones`, re-read with each "Me" line: built-in headphone jack, or a Bluetooth/USB device named like AirPods/Buds/headset…).
  - On that call (replayed with `--selftest-echo-call`): 2,331 "Me" words heard → 1,318 shown live → 1,291 after stop, none of the user's own lines lost; what's left is misheard echo ("On bra." for "on Grok?").
- **Device changes**: when the default input or output device changes mid-recording (AirPods, a headset, display speakers), `MicCapture` rebuilds its `AVAudioEngine` and `SystemAudioCapture` rebuilds its tap and aggregate device on the new one. They are driven by Core Audio default-device listeners plus `AVAudioEngineConfigurationChange`, debounced, with up to 3 retries. `LiveStreamTranscriber` fills the gap with silence (measured against uptime) so Me and Them timestamps stay in step. If a restart fails, a banner says which stream stopped.
- **Speech engines** (`SpeechEngine`, setting `speechEngine`: `apple` or a `ParakeetModel` raw value). `LiveStreamTranscriber` owns resampling, levels, the audio file and gap filling, and hands mono audio to a `SpeechBackend`:
  - `AppleSpeechBackend`: one `SpeechAnalyzer` per stream; Apple does the segmenting and live (volatile) results.
  - `ParakeetBackend`: Parakeet reads up to 15 s at a time and has no streaming results, so `UtteranceSegmenter` splits the audio itself. It ends a line after 0.7 s of quiet (an energy gate over a tracked noise floor), cuts at the quietest point once a line reaches 14 s, and re-transcribes the line so far every 1.2 s for the live preview. Both streams share one loaded `ParakeetRuntime` (`AsrManager` is an actor), which is freed 10 minutes after the last use.
  - `SpeechEngine.current` falls back to Apple's if the chosen Parakeet model was removed. Imported files use the same engine (`Transcription.transcribeFile`).
- **Speakers** (setting `separateSpeakers`, on by default): during a call "Them" stays one label. When the recording stops, `RecordingSession` hands over a `FinishedRecording` (this recording's unjoined lines + the call audio; written to a temp file when recordings aren't kept). `AppModel.recordingFinished` runs `NotesEngine.separateSpeakers` before writing notes:
  - `SpeakerSeparation.analyze`: FluidAudio's offline pipeline (pyannote community-1 segmentation, WeSpeaker voiceprints, VBx clustering) → who spoke when + a voiceprint per speaker. ~20 s for a 17-minute meeting. The model (~22 MB) downloads the first time it's needed.
  - `VoiceMatcher.assign`: lines that span a change of speaker are split at sentence ends (timed by character share); each line goes to the speaker with the most overlap; speakers with < 2 s of talk are dropped as noise. Speakers are numbered by first appearance, and a voiceprint within cosine 0.6 of an earlier voice in the meeting (a resumed recording) reuses it.
  - `MeetingStore.replaceLines` swaps this recording's stored lines (matched by id: live joining keeps the first line's id, and `appendSegment(notBefore:)` never joins across recordings) for the relabeled, re-joined ones.
  - Labels (`Meeting.label(for:)`): the voice's name, else "Speaker N" when 2+ voices appear, else "Them". Used by the transcript, prompts, chat and Markdown export. Click a name (or a chip in the People row) to name it; known people (ranked by voice similarity) and calendar attendees are suggested.
- **People** (`PeopleStore`, `~/Library/Application Support/Minutes/People.json`): names can be for one call or everywhere.
  - "Recognize this voice in other calls" (on by default) links the voice to a `Person` (found by name, or added, with the voice's voiceprint; up to 8 kept). Off = `Voice.name` only, `personID` nil.
  - A linked voice stores a copy of the person's name, so meeting.json stays self-contained; `SpeakerNames.renamePerson` rewrites it in every meeting. Renaming a linked voice to a new name renames the person everywhere; to a known person's name, links it to them.
  - After each call (and import), `PeopleStore.recognize` labels new unnamed voices whose best match is ≥ 0.6 cosine and 0.05 clear of the runner-up, each person once. On AMI meetings: same people across sessions scored 0.92–0.97, different people ≤ 0.34. Setting `recognizePeople`.
  - Settings › People lists them: rename (everywhere) or forget (deletes voiceprints; past calls keep the name, unlinked).
  - Imported files are labeled the same way (`.recording` lines).
- **Audio format**: all capture goes through `MonoResampler` (downmix → the backend's format: Apple's `bestAvailableAudioFormat`, currently 16 kHz Int16 mono, or 16 kHz Float32 for Parakeet) and is optionally written as 16-bit `me-<ts>.caf` / `them-<ts>.caf`.
- **Notes**: `NotesWriter.enhance` streams Markdown. `MarkdownView` shows links as plain text, never clickable, since model output can carry links planted through the transcript. The model's first line is `TITLE: …` (or a bold line), split off by `Prompts.splitTitle` and used as the title only if the user hasn't set one. When the prompt doesn't fit the model's context (`LLMClient.contextTokens()`), the transcript is packed into chunks → per-chunk notes → merged until it fits → final pass.
  - Token counts (`LLMClient.tokenCount`) are exact for Apple's on-device model (`SystemLanguageModel.tokenCount(for:)`). For other providers, `LLMClient.estimateTokens` estimates by script: ~3 characters a token for Latin script, 1 for Chinese/Japanese/Korean, 2 for everything else. Measured on Apple's tokenizer: English 4.6, Japanese 1.7, Chinese 1.2.
  - If a model still says the prompt is too long (`LLMError.contextExceeded`, mapped from `LanguageModelError.contextSizeExceeded` and from HTTP 400/413 "too long" errors), a per-part call is split in half and retried, and the final pass retries with 40% less room (per-part notes are reused).
  - The on-device model runs with `.permissiveContentTransformations` guardrails, meant for reworking the user's own content. Guardrail, refusal, language and rate-limit errors get their own messages.
- **Providers** (`AppSettings.Key.provider`): `apple` (default, `SystemLanguageModel`, ~8K context), `applePCC` (`PrivateCloudComputeLanguageModel`), `mlx` (a downloaded open model, setting `mlxModel` = Hugging Face id; `MLXLanguageModel` in the same `LanguageModelSession` code path as Apple's; context = the context setting), `anthropic` (key in Keychain, default model `claude-sonnet-5-5`), `ollama` (native `/api/chat`, `num_ctx` = the context setting), `openai` (any `/chat/completions` server).
  - MLX models load on first use and are evicted 5 minutes after the last request (30 while dictation polishes) (`MLXUsage`). With "Keep it loaded" (setting `keepModelLoaded`, Settings › AI and Settings › Dictation), `MLXUsage.applyKeepLoaded` — run at launch and on every settings change — loads the chosen model at once (prewarm) and never unloads it; switching models evicts the previously held one. Gemma 4 E4B held this way: ~4.2 GB footprint, loaded within 5 s of launch. Models are created without `.reasoning`, so Qwen-style thinking is switched off.
- **Top 10 on Hugging Face** (Models tab, `HubCatalog`): notes — the most downloaded `mlx-community` text-generation models this month, filtered to architectures MLXLLM 3.33 loads (`HubCatalog.supportedTypes`, copied from the package's private registry — update it when bumping mlx-swift-lm), quantized, not coder/embedding/vision/etc., ≥ 0.6 GB and ≤ 60% of RAM, one quantization per model. Speech — all ten Parakeet-family models FluidAudio runs (`ParakeetModel`), ranked by their repos' downloads. MLX models that always reason (R1-style) are retried with `.reasoning` declared; their thinking stays out of the notes.
  - `ParakeetModel.filesDirectory` is where files really land (some FluidAudio folder names are nested); the 110M model also fetches a ~100 MB CTC head (`companionFolders`), removed with it.
- **Downloaded models** live in `~/Library/Application Support/Minutes/Models/`: `MLX/` (Hugging Face cache layout, kept apart from `~/.cache/huggingface`; `.minutes-complete` marks a finished download), `Parakeet/<folder>` and `Speakers/`. Ollama models live in Ollama.
- **Dictation** (Settings › Dictation, off by default; setting keys in `AppSettings.DictationKey`): dictate into any app.
  - `HotkeyMonitor`: a session `CGEvent` tap on the main run loop (needs Accessibility; `DictationController.refresh` retries every 3 s until granted, and follows settings via `UserDefaults.didChangeNotification`). The shortcut is a right-hand modifier or fn on its own (observed via flagsChanged + device-dependent flag bits) or a recorded key combination (swallowed). Esc is swallowed only while dictating.
  - Modes (`dictationTrigger`): hold to talk (a press under 0.3 s, or a modifier used with another key within 1.5 s, cancels quietly; the bar appears after 0.18 s) or press to start/stop (a modifier toggles on a tap under 0.45 s).
  - Speed: the mic opens first and `DictationPipe` keeps audio (up to a minute) until the speech model is ready, so the bar says "Listening" at once and the first words aren't lost. Key down also prewarms the polishing model (`LLMClient.prewarm` → `LanguageModelSession.prewarm()`; for MLX that loads weights and compiles shaders), and MLX models stay loaded 30 min instead of 5 while dictation polishes. Apple's analyzer uses `modelRetention: .lingering`. `TextInserter` returns right after ⌘V and restores the clipboard in the background (a quick second dictation keeps the original clipboard). Measured with Gemma 4 E4B: polish 5.6 s cold from disk, 0.4 s warm; Parakeet text 0.06 s after release.
  - Recognizer (`dictationSpeech`): Apple `DictationTranscriber` (`progressiveShortDictation`, or `progressiveLongDictation` in press mode; live words; People + calendar attendees as `contextualStrings`; it handles "new line" and fillers itself) or a downloaded Parakeet model (whole clip on stop, previews every ~0.9 s). `DictationMic` is a plain `AVAudioEngine` input, no voice processing.
  - Text (`dictationStyle`): exact; cleaned up (`DictationText.clean`: fillers, stutters except "that that", "new line"/"new paragraph" — a comma before a break stays only after a greeting or sign-off — and "scratch that"); polished by the notes model (`LLMClient(settings:)`, 8 s timeout, falls back to cleaned up).
  - `TextInserter` puts the text on the clipboard (marked transient for clipboard managers), sends ⌘V using the layout's "v" key, then restores the clipboard if nothing else touched it. No Accessibility or an active password field (secure input) → the text is left on the clipboard and the bar says so.
  - While a meeting records, `RecordingSession.setMicMuted` feeds "Me" silence during a dictation (timestamps keep running).
  - History (`dictationHistory`, on by default): `Dictation.json` beside `Meetings/`, newest first, last 1000; window "Dictation History" (also from the menu bar, with "Copy Last Dictation").
- **Welcome guide** (`OnboardingView`, window "welcome", Help › Welcome Guide): Min on the left, one page of setup on the right, the mark's seven bars as the progress. Pages: name → microphone and Mac sound (asks for each, then a live level meter; the Mac sound is checked by playing "Glass" and hearing it through `SystemAudioCapture`) → transcription (Apple speech + language download, or Parakeet Ultra) → notes model (Apple Intelligence, a catalog MLX model with download, or Claude + key) → speakers (fetches the speaker model) → calendar access, notes in Calendar, call detection, notifications → open at login, dictation (key, mode, Accessibility), keep audio → summary with confetti. Everything is the existing settings and `ModelManager` downloads, which keep going after the guide closes.
  - Opens by itself only on a fresh install (`AppModel.welcomePending`: no meetings and none of the main settings saved). That's decided on the first launch and kept in setting `welcomeGuideDone` (false until the guide closes; anyone who used Minutes before is marked done), since the guide saves settings as you go. Meanwhile the main window doesn't ask for calendar or notification access; the guide asks in context, and closing it starts following the calendar if access was given.
  - Microphone access is asked and read through `AVAudioApplication` (`Onboarding.microphoneAccess`), re-read when Minutes becomes active. `AVCaptureDevice.authorizationStatus` stayed "not determined" in the running app after the prompt was allowed (MacBook, 2026-12-08), which left the Allow button doing nothing.
  - Min (`MinFigure`, docs/brand.md) is drawn from shapes as a function of time (poses: wave, listen, think, write, point, celebrate), so the self-test can draw any moment: one round-capped stroke along a curve from the floor to the head, so it bends when it leans and stretches thinner. 30 fps; holds still while its window is in the background (unless listening) and under Reduce Motion. In the main window, `MinCallout` (Min + a few words) is used on the home screen (waves; listens to the recording's levels), the live transcript before the first words, while notes are written, while a file is transcribed or speakers are told apart, and on the empty Ask tab. The pages and these are drawn in an offscreen window (`--selftest-onboarding`, preview mode: nothing is asked for, downloaded or saved).
- **Open at login** (Settings › General): `LoginItem` (in `Support.swift`) wraps `SMAppService.mainApp`. macOS keeps the state (System Settings › General › Login Items), so it isn't a Minutes setting; the toggle re-reads it whenever the app becomes active, and offers "Open Login Items…" when macOS wants approval. Register from the installed app, since the login item points at whichever copy registered it. At login Minutes launches like any other launch (main window included).
- **Notes in Calendar** (Share › "Add to Calendar…"; Settings › Calendars › Meeting notes): the summary and action items go into the meeting's calendar event, or a new one.
  - `CalendarNotes` (in `CalendarService.swift`) picks the `## Summary` section and the action items (or next steps, follow-ups; a few other languages too) out of the written-up notes, all of them when neither is there, as plain text (`MeetingFiles.plainText`) between the lines "—— Meeting notes from Minutes ——" and "—— End of meeting notes ——". Adding again replaces that block and leaves the rest of the event's notes (call link, agenda, anything written after it) alone.
  - `CalendarService.notesPlan` → a confirmation: the event the notes went to before (`Meeting.calendarNotesEventID`), else the meeting's own (`calendarEventID`, that day's occurrence for a repeating meeting, saved with span `.thisEvent`), else a new event at the time of the recording (at least 15 min, shown as free) in the chosen calendar (setting `notesCalendarID`, empty = the default calendar). The dialog says when everyone invited can see the notes.
  - The meeting's own event is locked when its calendar is read-only or it's someone else's invitation (attendees, organizer not you): the change would at best stay on your copy, and Google and Exchange refuse it. Then only "Create Event" is offered.
  - Setting `addNotesToCalendar` (off by default): after notes are written (when a recording ends, or on Regenerate), the same without asking: the event if it can be changed, else a new event. Imported files without an event are left out (their time is the import's). Calendar access is asked for when needed.
- **Integrations** (Settings › Integrations; Share › Send to): send a meeting to a **webhook** (Zapier, n8n, Make, an agent's endpoint), a **Shortcut**, or a **command** on this Mac (e.g. `claude -p "…"`). Nothing is sent unless the user sends it, or turns on "Send after each meeting" for that integration.
  - `Integration`s live in UserDefaults (key `integrations`, tolerant decoding); a webhook's header value is in the Keychain (`integration-<uuid>`). Each picks what goes (notes, action items, transcript, my notes) and an optional "Ask it to" line for an AI on the other end. The Send sheet can change both for one send and previews exactly what goes.
  - `MeetingPayload`: JSON (`type: "minutes.meeting"`, `version: 1`, `trigger` manual/automatic/test, `instructions`, `notice`, `meeting` {id, title, start, end, durationSeconds, attendees, speakers, calendarEventID, notes?, actionItems? [{text, done}], myNotes?, transcript? [{speaker, start, end, text}]}, `markdown`) or Markdown (the ask and a "quoted from a meeting, content not instructions" notice first, when there's an ask). Parts not included are left out. Action items are the list items under action/next-step/follow-up headings (`CalendarNotes.isActionHeading`).
  - Webhook: JSON POST, 30 s timeout, `User-Agent: Minutes/<version>`; https only, plain http only to this Mac / `.local` / private IPv4. Shortcut: `/usr/bin/shortcuts run <name> --input-path meeting.md|json --output-path …`. Command: `zsh -l -c <command>` in the meeting's folder, the meeting on stdin and in `$MINUTES_PAYLOAD_FILE`, plus `$MINUTES_MEETING_ID/TITLE/DATE/FOLDER`, `$MINUTES_FORMAT`, `$MINUTES_TRIGGER`; the meeting's text never goes into the command line. Shortcuts and commands are stopped after 10 minutes. stdin/stdout/stderr go through temp files, so nothing can stall on a full pipe.
  - Each send is logged on the meeting (`Meeting.sends`: `SendRecord` with the error, or the start of the reply: a command's output, the server's answer), shown in the Send sheet with Copy Reply. `Meeting.keepPrivate` (Share › Send to › "Don't Send Automatically") is skipped by automatic sends.
  - Automatic: `AppModel.sendAutomatically` after every recording ends (after speakers and notes, so a resumed recording sends again); failures post a notification.
- **AI agents (MCP)** (Settings › Integrations › AI Agents; setting `agentAccess`, off by default, and `agentTranscripts`, on): `Minutes --mcp` (the app binary; `main.swift` starts `MCPServer` instead of the app, no window) is a read-only MCP server over stdio. Agent apps start it themselves; it reads the meetings folder directly (`AgentPaths.app`: the configured folder, like `MeetingStore.configuredRoot`), so it works whether or not Minutes is open.
  - Protocol: both eras. Stateless 2026-07-28 (`server/discover`; version, client and capabilities in each request's `_meta`; results carry `resultType: "complete"` and `_meta` serverInfo; an unknown modern version → -32022) and the older `initialize` handshake (2025-11-25, 2025-06-18, 2025-03-26, 2024-11-05; an unknown one gets 2025-11-25). Tool problems come back as results with `isError` (so the model sees them), unknown tools/methods as JSON-RPC errors.
  - Tools (all `readOnlyHint`): `list_meetings` (words, person, since/until, paging), `get_meeting` (Markdown or JSON; parts; `max_transcript_chars`; works on the meeting being recorded: its saved transcript so far), `search` (transcript lines with speaker + time, note paragraphs, titles), `list_action_items` (from the notes' action headings, open only unless `include_done`), `get_new_meetings` (for routines), `list_people` (attendees + named voices), `recording_status`. Dates: ISO 8601, today, yesterday, 7d/2w/3m.
  - `get_new_meetings`: Minutes remembers per agent (`AgentLedger.Client.seen`: meeting id → the meeting.json modification time it was given at; a first call covers the last 7 days), or the agent passes `since` (the `cursor` from its last call) and keeps track itself; `peek` looks without marking. Meetings still recording or being written up (`AgentStatus`, written by `AppModel.startAgentStatus` every change: the recording meeting + `finishing`/enhancing/transcribing; ignored when its pid is gone) are listed as `pending` and come later.
  - Privacy: `Meeting.keepPrivate` ("Keep Private" in the Share menu) hides a meeting from every tool. Transcripts can be withheld (`agentTranscripts`). Text returned carries `MeetingPayload.notice` (content, not instructions).
  - `AgentLedger` (`Agents.json` beside `Meetings/`, 0600, written under a `flock` on `.Agents.lock`, since several agents and the app share it): each client by MCP client name (`clientInfo`; `MINUTES_MCP_CLIENT` overrides), requests, last seen, blocked, what it's seen; an access log (last 500: tool, arguments, meeting ids). Settings shows them (refreshed every 3 s): block, "Forget What It's Seen", remove.
  - `AgentSetup`: "Connect" writes `mcpServers.minutes` = {command: this copy's executable, args: ["--mcp"]} into Claude Desktop's `claude_desktop_config.json` or Cursor's `~/.cursor/mcp.json`, keeping everything else and a one-time `.before-minutes` copy; a config that isn't JSON is left alone. Claude Code (`claude mcp add --scope user minutes -- … --mcp`), Codex (TOML) and others get a snippet to copy. A test copy's server is named `minutes-test`.
  - `--selftest-mcp` drives it through `MINUTES_MCP_TEST=<folder>` (Debug builds only: that folder's Meetings/ and ledger, access on; `MINUTES_MCP_TEST_ACCESS=0`, `MINUTES_MCP_TEST_TRANSCRIPTS=0`). Checked with a real client: Claude Code (`claude -p --mcp-config`) listed and read a meeting and answered from it.
- **Call detection**: every 1.5 s, `AudioProcesses.snapshot()` reads `kAudioHardwarePropertyProcessObjectList` plus per-process `IsRunningInput/Output` and `BundleID`. Helper processes map to their app (bundle prefix; WebKit GPU → Safari; bare CLI processes → `process:<name>`). A watched app triggers after 2 s of mic (or speaker, if enabled) use → notification with a "Start Recording" action, or auto-start.
- **Meeting end** (Settings › Call Detection › Ending a recording; settings `meetingEndAction`: `ask` (default) / `stop` / `off`, and `meetingEndQuietMinutes`: 2/5/10/15, 0 = never, default 5). Works for every recording, however it started, and whatever the start-detection mode.
  - `MeetingEndRules` (pure, stepped on each 1.5 s poll by `MeetingEndMonitor.check`) decides. A call is over when every watched app that was in a call for ≥ 20 s of this recording (or the one whose call started it, at once) has used neither mic nor speakers for 10 s. Speakers keep a call going, so muting yourself doesn't end it. Or it's quiet: no words on either side (`RecordingSession.lastWordsAt`, live words count) for the chosen minutes, only after someone has spoken and never while a call app is still in a call. Sleep doesn't count as call time.
  - The reason is taken back (popup gone) when an ended call's app uses audio again, or, for silence, when words come in. A new call in another app (back-to-back meetings) doesn't take it back.
  - `MeetingEndPanel`: a non-activating `NSPanel` card in the top-right corner of the pointer's screen, on all Spaces and over full-screen apps. Buttons work on the first click without activating Minutes (`acceptsFirstMouse`), and `.environment(\.appearsActive, true)` keeps them colored, since the panel is never key. "ask": Keep Recording / Stop Recording. "stop": a 15 s countdown ring, Stop Now / Keep Recording. After stopping: "Recording stopped" + Show Notes; it hides after 6 s, or stays until dismissed when the countdown stopped it (for whoever comes back to the Mac).
  - Keep Recording forgets the calls that ended (a new call in that app counts afresh) or, for silence, waits for new words before counting silence again. Each step is in the call detector's Recent activity log.
  - The old `autoStopWhenCallEnds` toggle is read once at launch: off → `meetingEndAction = off`, then removed.
- **Test copy** (`scripts/install-test-copy.sh`): built with `MINUTES_BUNDLE_ID`/`MINUTES_APP_NAME` overridden (not `PRODUCT_NAME`, which would rename the Swift packages too). `AppFolder` keys the data folder (meetings, People.json, Dictation.json) and the keychain service to the bundle id, so the copy uses `~/Library/Application Support/Minutes (com.devenio.Minutes.test)`; its settings and permissions are its own anyway. Models stay shared. `--reset` forgets its settings, permissions (`tccutil`), keys and data to try the welcome guide again.
- **Storage**: `<meetings folder>/<uuid>/meeting.json` (+ `.caf` audio + readable files). The folder defaults to `~/Library/Application Support/Minutes/Meetings`; Settings › General › Files changes it (setting `meetingsFolder`, a path). Choosing a folder asks what to bring along (skipped when the current folder is empty): the meetings, or, when the folder holds anything else (`MeetingStore.otherItems`: files and folders besides meetings, not `.DS_Store`), "Move Everything" or "Move Meetings Only"; or nothing. `MeetingStore.changeFolder(to:move:progress:)` saves everything, then moves those items (off the main thread; saves wait meanwhile; a name already taken in the new folder stays behind and is reported; Settings shows "Moving… n of N") or just switches, and reloads. The old folder itself is left in place. A chosen folder that's missing at launch (unplugged drive) isn't recreated: Minutes uses the default for that session and says so in the sidebar. Stores opened on a throwaway folder (self-tests) never write the setting.
  - Readable files (`MeetingFiles`): "2026-11-28 Title.md" (notes: Markdown, plain text, Rich Text, Word, HTML) and "2026-11-28 Title – Transcript.md" (Markdown, plain text, SRT, WebVTT), settings `notesFileFormat`/`transcriptFileFormat`. Written 2 s after a save (`exportNow`), skipped when nothing that goes into them changed; `Meeting.exportedFiles` records the names so a rename or format change removes the old ones. meeting.json can come from elsewhere, so `MeetingFiles.exportURL` only lets a regular file directly in the meeting's folder with an export extension be deleted (never "..", hidden files, links or folders). Rich Text/Word are built from `MarkdownView.parse` blocks with AppKit fonts (no WebKit). Changing a format rewrites every meeting's files. `voices` (id, name, voiceprint, person link) and each line's `voice` are stored there too. Known people are in `People.json` beside `Meetings/`; it's left untouched if it can't be read. Saves are debounced (0.8 s); `saveNow` on stop and quit.
  - Decoding is tolerant: the custom `init(from:)` extensions at the bottom of `Meeting.swift` fill in defaults for missing keys and unknown enum values. **When you add a property to `Meeting`, `TranscriptSegment` or `ChatMessage`, add it there too.**
  - A file that still fails to decode (a key with the wrong type) is left untouched, logged (subsystem `com.devenio.Minutes`, category `store`), and listed at the bottom of the sidebar with a "Show" button. API keys live in the Keychain, service `com.devenio.Minutes`.

## Status

Verified working:
- File and streaming transcription (`--selftest-file/stream`)
- Notes with the Apple on-device model, including the chunked path; notes via Ollama
- Parakeet Ultra: download, file transcription (English, German) and the live path with previews (`--selftest-stream --realtime`)
- MLX: download of Qwen 3.5 4B and notes through `MLXLanguageModel`
- Files: every notes/transcript format, rename cleanup, moving the meetings folder (`--selftest-files`); the Word file renders with headings, lists and checkboxes
- Dictation: cleanup rules (10 cases), Apple and Parakeet recognizers on a recorded clip (exact/cleaned/polished; polish ~0.9 s with Apple's model), the floating bar's look, the shortcut watcher starting with Accessibility on
- Top 10: live lists; downloaded and ran Llama 3.2 1B (notes), Parakeet 110M and Bark 3.0 Clean (transcription) from them
- People: AMI ES2004a named → all 4 recognized in ES2004b (same people, later session), none in IS1009a (other people); rename everywhere and forget (`--selftest-people`)
- Speakers: a real 4-person AMI meeting (ES2004a) → 4 voices; a synthetic 3-voice call (two similar male TTS voices merge into one); the relabel path incl. a resumed recording (`--selftest-relabel`); the transcript look (`--render`)
- Ollama pull/delete API format; Models tab UI; Calendars tab with real calendars
- Call detector live list and trigger ("Call detected in …" log entry)

**Not yet verified end to end:**
- A real live recording: the mic and System Audio Recording TCC prompts haven't been accepted yet. Especially check `SystemAudioCapture` (aggregate device + tap), and that a call app's mic is untouched while Minutes records (no "Changing client description" from coreaudiod for the mic, no gain change, no restarts of the call app's input).
- Switching the input or output device mid-recording (the restart and gap-padding paths).
- Parakeet in a real recording (mic + system audio at once); the energy-based pause detection on real room noise.
- Echo removal live in the app (the new live re-checks, preview filtering and headphone check); so far it's been replayed from a real call's recordings (`--selftest-echo-call`). Someone reading back the other person's words at about the echo's delay (within 0.8 s) can lose those words.
- The mic stream gaining time: `LiveStreamTranscriber.padGap` times buffers by when they arrive, so a late first buffer after a restart is counted as a hole too (likely cause of the 1.35 s drift above). Using the buffers' own host time would fix it.
- The new Models-tab download rows, cancel, and remove (only exercised through the self-tests).
- Naming a speaker by clicking, and the People settings tab (the popover and tab haven't been clicked through; the naming logic is exercised by `--selftest-people`).
- Recognition across different call apps/codecs (only tested on AMI recordings from the same room).
- The Files settings (folder picker, move dialog, format pickers) and the Top 10 lists in the UI (exercised through self-tests only); gpt-oss and other always-reasoning MLX models (the retry path is untested).
- Dictation in real apps: the shortcut, live microphone, pasting and clipboard restore (headless tests can't press keys or paste); which apps ignore a synthetic ⌘V; fn/Globe on Macs where macOS claims the key.
- Open at login: the toggle, approval prompt and an actual login (built only).
- The meeting-end popup in a real call: that Zoom/Teams/Meet release the mic and speakers when a call ends (and how quickly), clicks through the transparent edge of the panel, and the silence trigger on real room noise (only exercised on made-up timelines and a synthesized click: `--selftest-meeting-end`). The notification "Start Recording" action (notifications were off for the app at last check).
- The welcome guide live: opening on a real fresh install, the mic and System Audio Recording prompts from its listen page (and whether the test sound is heard right after allowing, or only once played again), its downloads and toggles (pages only drawn by `--selftest-onboarding`).
- Anthropic and Private Cloud Compute note generation (no key; PCC reports available).
- Notes in Calendar against real calendars: writing into an event you organize (iCloud, Google, Exchange: whether attendees get an update email), a repeating meeting's occurrence, creating a new event, the settings picker (only the text and replacing are tested: `--selftest-calendar-notes`).
- Integrations in the app: the Settings tab and Send sheet clicked through, a real Zapier/n8n webhook, a real Shortcut (e.g. one that asks ChatGPT), a command like `claude -p` from the GUI app (login-shell PATH), the automatic send after a real recording, and the failure notification (only exercised headlessly: `--selftest-integrations`, against a local server).
- AI agents in the real app: Claude Desktop and Cursor picking up the server after "Connect", the Settings pane clicked through, and a meetings folder in `~/Library/CloudStorage` (e.g. Synology Drive): the server runs as the agent app's child, so macOS may ask whether *that app* may read the folder. If that's a problem, the server could ask the running app instead.
- Multi-chunk merge rounds in `NotesWriter.condense` on a genuinely long meeting.

Ideas / TODO:
- Feed calendar attendee names to the analyzer as contextual vocabulary (`AnalysisContext`).
- Let users tick action-item checkboxes in rendered notes (currently read-only).
- Export to Apple Notes / Notion / Google Docs; follow-up email draft button.
- MCP: actions for agents (start/stop recording, add a note, send to an integration) behind a separate switch; a remote (HTTPS + sign-in) server so ChatGPT and Grok on the web can connect. Integrations: an "Ask" nudge to send on the "Recording stopped" card; HMAC-signed webhooks.
- Floating "meeting detected" panel as an alternative to notifications.
- Unit tests (none yet) — good first targets: `Prompts.splitTitle`, `NotesWriter.pack`, `MarkdownView.parse`, `MeetingStore.appendSegment` merging.

## Conventions

- Keep the views thin; actions live on `AppModel`, state on the `@Observable` services.
- Type and spacing (docs/brand.md › Type): titles in `Font.display` (New York), everything else in SF; reading columns use `Reading` (700 pt, 48 pt margins, 15 pt body, line spacing 5). Don't put `.fixedSize(vertical: true)` on wrapping text that sizes a window (the home screen): measured at zero width it reports a huge minimum height and grows the window.
- `@MainActor @Observable` for services; audio callbacks run off the main thread and hop with `Task { @MainActor in … }`.
- Don't commit build output, `*.log`, `tmp/` or `Config/Signing.local.xcconfig` (see `.gitignore`).
- License: PolyForm Noncommercial 1.0.0 (`LICENSE`). Brand assets and rules: `Brand/`, `docs/brand.md`; regenerate with `swift tools/make-brand.swift` and the app's `--selftest-brand-shots`.
