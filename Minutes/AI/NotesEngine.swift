import Foundation
import AVFoundation
import Observation

/// Generates enhanced notes, answers questions, and transcribes imported files.
@MainActor @Observable
final class NotesEngine {
    var enhancing: Set<UUID> = []
    var enhanceStatus: [UUID: String] = [:]
    var answering: Set<UUID> = []
    var transcribing: [UUID: String] = [:]
    var errors: [UUID: String] = [:]

    func enhance(_ id: UUID, store: MeetingStore) async {
        guard !enhancing.contains(id), let meeting = store[id] else { return }
        let settings = AppSettings.current
        guard settings.llmConfigured else {
            errors[id] = settings.llmNotConfiguredReason
            return
        }
        guard !meeting.transcript.isEmpty || !meeting.notes.trimmed.isEmpty else {
            errors[id] = "Nothing to summarize yet — record the meeting or write some notes first."
            return
        }
        errors[id] = nil
        enhancing.insert(id)
        defer {
            enhancing.remove(id)
            enhanceStatus[id] = nil
        }

        let keepTitle = !meeting.title.trimmed.isEmpty
        let previous = meeting.enhancedNotes
        store.mutate(id) { $0.enhancedNotes = "" }
        var wroteSomething = false
        do {
            let client = try LLMClient(settings: settings)
            try await NotesWriter.enhance(
                meeting, client: client, userName: settings.userName,
                status: { [weak self] text in await MainActor.run { self?.enhanceStatus[id] = text } },
                onText: { buffer in
                    await MainActor.run {
                        let (title, body) = Prompts.splitTitle(buffer)
                        if !body.isEmpty { wroteSomething = true }
                        store.mutate(id) { m in
                            m.enhancedNotes = body
                            if !keepTitle, let title { m.title = title }
                        }
                    }
                })
            store.saveNow(id)
        } catch {
            errors[id] = error.localizedDescription
            if !wroteSomething { store.mutate(id) { $0.enhancedNotes = previous } }
        }
    }

    func ask(_ question: String, meetingID id: UUID, store: MeetingStore) async {
        let q = question.trimmed
        guard !q.isEmpty, let meeting = store[id] else { return }
        let settings = AppSettings.current
        guard settings.llmConfigured else {
            errors[id] = settings.llmNotConfiguredReason
            return
        }
        let history = meeting.chat.filter { !$0.text.trimmed.isEmpty && !$0.text.hasPrefix("⚠️") }

        store.mutate(id) {
            $0.chat.append(ChatMessage(role: .user, text: q))
            $0.chat.append(ChatMessage(role: .assistant, text: ""))
        }
        answering.insert(id)
        defer { answering.remove(id) }

        do {
            let client = try LLMClient(settings: settings)
            try await NotesWriter.answer(question: q, meeting: meeting, history: history, client: client,
                                         userName: settings.userName) { answer in
                await MainActor.run {
                    store.mutate(id) { m in
                        if let last = m.chat.indices.last { m.chat[last].text = answer }
                    }
                }
            }
        } catch {
            store.mutate(id) { m in
                if let last = m.chat.indices.last { m.chat[last].text = "⚠️ " + error.localizedDescription }
            }
        }
        store.saveNow(id)
    }

    func transcribeFile(_ url: URL, into id: UUID, store: MeetingStore, people: PeopleStore) async {
        transcribing[id] = "Preparing \(url.lastPathComponent)…"
        defer { transcribing[id] = nil }
        do {
            transcribing[id] = "Transcribing \(url.lastPathComponent)… this takes a moment for long recordings."
            let audio = try await SpeechModel.readableAudioURL(for: url)
            var lines = try await Transcription.transcribeFile(url: audio)
            var voices: [Voice] = []
            if let analysis = await analyzeSpeakers(audio, for: id) {
                lines = VoiceMatcher.assign(lines, analysis: analysis, offset: 0, voices: &voices)
                if AppSettings.current.recognizePeople {
                    voices = people.recognize(voices, among: Set(voices.map(\.id)))
                }
            }
            let segments = TranscriptMerge.merge(lines, maxGap: 1.5, maxChars: 400)
            let duration: TimeInterval
            if let file = try? AVAudioFile(forReading: url) {
                duration = Double(file.length) / file.processingFormat.sampleRate
            } else {
                duration = segments.last?.end ?? 0
            }
            store.mutate(id) {
                $0.transcript = segments
                $0.voices = voices
                $0.duration = duration
            }
            store.saveNow(id)
        } catch {
            errors[id] = "Couldn't transcribe this file: \(error.localizedDescription)"
        }
    }

    // MARK: Speakers

    /// After a recording, tells the people on the call apart by voice and
    /// relabels this recording's "Them" lines.
    func separateSpeakers(after recording: FinishedRecording, store: MeetingStore, people: PeopleStore) async {
        defer {
            if recording.remoteAudioIsTemporary, let url = recording.remoteAudio {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let id = recording.meetingID
        guard let url = recording.remoteAudio, recording.lines.contains(where: { $0.speaker == .them }),
              let analysis = await analyzeSpeakers(url, for: id),
              var voices = store[id]?.voices else { return }
        let earlier = Set(voices.map(\.id))
        let lines = VoiceMatcher.assign(recording.lines, analysis: analysis, offset: recording.offset, voices: &voices)
        // New voices that sound like someone you've named get their name.
        if AppSettings.current.recognizePeople {
            voices = people.recognize(voices, among: Set(voices.map(\.id)).subtracting(earlier))
        }
        store.replaceLines(in: id, replacing: Set(recording.lines.map(\.id)), with: lines, voices: voices)
    }

    /// Runs the speaker model on an audio file, downloading it the first time.
    /// Returns nil when it's turned off or fails; the transcript then keeps
    /// its plain "Them" labels.
    private func analyzeSpeakers(_ url: URL, for id: UUID) async -> SpeakerAnalysis? {
        guard AppSettings.current.separateSpeakers else { return nil }
        let previous = transcribing[id]
        defer { transcribing[id] = previous }
        do {
            if !SpeakerSeparation.isInstalled {
                transcribing[id] = "Downloading the speaker model…"
                try await SpeakerSeparation.download()
            }
            transcribing[id] = "Telling speakers apart…"
            return try await SpeakerSeparation.analyze(url)
        } catch {
            print("[Minutes] Couldn't tell speakers apart: \(error)")
            return nil
        }
    }
}
