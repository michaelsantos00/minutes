import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Observation

@MainActor @Observable
final class AppModel {
    static var shared: AppModel?

    let store = MeetingStore()
    let people = PeopleStore()
    let recorder = RecordingSession()
    let notes = NotesEngine()
    let calendar = CalendarService()
    let models = ModelManager()
    let detector = CallDetector()
    let meetingEnd = MeetingEndMonitor()
    let dictation = DictationController()
    var alertMessage: String?

    @ObservationIgnored private var keepLoadedObserver: NSObjectProtocol?

    /// Set by the main window so notifications and the menu bar can reopen it.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    init() {
        recorder.onFinished = { [weak self] recording in self?.recordingFinished(recording) }
        detector.app = self
        meetingEnd.app = self
        Notifier.shared.setUp()
        Notifier.shared.onStartRecording = { [weak self] appID in self?.startFromDetection(appID, openWindow: true) }
        Notifier.shared.onOpen = { [weak self] in self?.showWindow() }
        dictation.app = self
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) {
            detector.start()
            dictation.activate()
            // Load a kept model now, and follow the setting from here on.
            MLXUsage.applyKeepLoaded()
            keepLoadedObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { MLXUsage.applyKeepLoaded() }
                }
        }
    }

    func showWindow() {
        openMainWindow?()
        NSApp.activate()
    }

    // MARK: Recording

    /// `callApp` is the watched app whose call this is, when call detection
    /// started it.
    func startNewMeeting(from event: CalendarService.Event? = nil, callApp: String? = nil) {
        if recorder.isBusy {
            store.selectedID = recorder.meetingID
            return
        }
        let event = event ?? calendar.currentEvent()
        let meeting = store.create(title: event?.title ?? "", attendees: event?.attendees ?? [], eventID: event?.id)
        meetingEnd.recordingWillStart(callApp: callApp)
        Task { await recorder.start(meetingID: meeting.id, store: store) }
    }

    /// Starts a recording because a watched app began a call.
    func startFromDetection(_ appID: String, openWindow: Bool) {
        if openWindow { showWindow() }
        guard !recorder.isBusy else {
            store.selectedID = recorder.meetingID
            return
        }
        startNewMeeting(callApp: appID.isEmpty ? nil : appID)
    }

    func startRecording(_ id: UUID) {
        guard !recorder.isBusy else { return }
        meetingEnd.recordingWillStart(callApp: nil)
        Task { await recorder.start(meetingID: id, store: store) }
    }

    func stopRecording() {
        meetingEnd.recordingStopped()
        Task { await recorder.stop() }
    }

    /// Tells speakers apart, then writes the notes, so they can use the names.
    private func recordingFinished(_ recording: FinishedRecording) {
        Task {
            await notes.separateSpeakers(after: recording, store: store, people: people)
            let id = recording.meetingID
            let settings = AppSettings.current
            guard settings.autoEnhance, settings.llmConfigured,
                  let meeting = store[id], !meeting.transcript.isEmpty else { return }
            await notes.enhance(id, store: store)
        }
    }

    // MARK: Files

    /// Progress of rewriting every meeting's readable files, shown in Settings.
    var fileUpdate: String?

    /// Moves (or just switches) to another meetings folder. Returns a message
    /// for anything that didn't go to plan.
    func changeMeetingsFolder(to url: URL, move: MeetingStore.FolderContents?) async -> String? {
        guard !recorder.isBusy else { return "Stop recording before changing the meetings folder." }
        do {
            fileUpdate = move == nil ? nil : "Moving…"
            defer { fileUpdate = nil }
            let result = try await store.changeFolder(to: url, move: move) { done, total in
                self.fileUpdate = "Moving… \(min(done + 1, total)) of \(total)"
            }
            guard result.failed.isEmpty else {
                let count = result.failed.count
                let what = move == .everything ? "item" : "meeting"
                return "\(count) \(what)\(count == 1 ? "" : "s") couldn't be moved and stayed in the old folder. Something with the same name may already be in the new folder."
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Rewrites the notes and transcript files of every meeting in the
    /// current formats.
    func rewriteMeetingFiles() {
        Task {
            await store.exportAll { done, total in
                self.fileUpdate = done < total ? "Updating files… \(done) of \(total)" : nil
            }
            fileUpdate = nil
        }
    }

    // MARK: Speakers

    /// Names a voice in one meeting. With `remember`, the voice is linked to a
    /// known person (found by name, or added), so Minutes recognizes them in
    /// later calls; if it was already linked and the name is new, that person
    /// is renamed everywhere. Without it, the name is for this call only.
    func nameVoice(_ voiceID: Int, in meetingID: UUID, to name: String, remember: Bool) {
        SpeakerNames.nameVoice(voiceID, in: meetingID, to: name, remember: remember, store: store, people: people)
    }

    /// Renames a known person in every call.
    func renamePerson(_ id: UUID, to name: String) {
        SpeakerNames.renamePerson(id, to: name, store: store, people: people)
    }

    /// Deletes a person's voiceprints. Past calls keep the name.
    func forgetPerson(_ id: UUID) {
        SpeakerNames.forgetPerson(id, store: store, people: people)
    }

    // MARK: Notes

    func enhance(_ id: UUID) {
        Task { await notes.enhance(id, store: store) }
    }

    func ask(_ question: String, about id: UUID) {
        Task { await notes.ask(question, meetingID: id, store: store) }
    }

    func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a recording to transcribe"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let meeting = store.create(title: url.deletingPathExtension().lastPathComponent)
        Task {
            await notes.transcribeFile(url, into: meeting.id, store: store, people: people)
            let settings = AppSettings.current
            if settings.autoEnhance, settings.llmConfigured, !(store[meeting.id]?.transcript.isEmpty ?? true) {
                await notes.enhance(meeting.id, store: store)
            }
        }
    }

    // MARK: Files

    func delete(_ id: UUID) {
        guard !recorder.isActive(id) else {
            NSSound.beep()
            return
        }
        store.delete(id)
    }

    func copyMarkdown(_ id: UUID) {
        guard let meeting = store[id] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MarkdownExport.render(meeting), forType: .string)
    }

    func exportMarkdown(_ id: UUID) {
        guard let meeting = store[id] else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = meeting.displayTitle.replacingOccurrences(of: "/", with: "-") + ".md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MarkdownExport.render(meeting).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func revealInFinder(_ id: UUID) {
        NSWorkspace.shared.activateFileViewerSelecting([store.folder(for: id)])
    }
}
