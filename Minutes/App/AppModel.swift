import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Observation
import EventKit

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
    /// Agents on the web (Grok Bot…) reach Minutes through the relay.
    let relay = AgentRelay()
    /// A `var` only so a self-test can draw Settings with made-up integrations.
    var integrations = IntegrationStore()
    var alertMessage: String?
    /// The alert's title; nil means "Something went wrong".
    var alertTitle: String?

    @ObservationIgnored private var keepLoadedObserver: NSObjectProtocol?
    /// Recordings still being finished (speakers, notes, sending), for
    /// agents: how many finishes are under way for each (a resumed recording
    /// can stop again before the last one's notes are done).
    private var finishing: [UUID: Int] = [:]
    /// Meetings created but not yet recording or transcribing, so agents
    /// don't take them for finished (empty) meetings.
    private var starting: Set<UUID> = []
    @ObservationIgnored private var lastAgentStatus: AgentStatus?

    /// Set by the main window so notifications and the menu bar can reopen it.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    /// A fresh install, until the welcome guide is finished or closed. The
    /// guide opens with the main window, which meanwhile doesn't ask for
    /// calendar or notification access itself: the guide asks, in context.
    private(set) var welcomePending = false

    init() {
        welcomePending = Self.isFreshInstall(store)
        recorder.onFinished = { [weak self] recording in self?.recordingFinished(recording) }
        detector.app = self
        meetingEnd.app = self
        Notifier.shared.setUp()
        Notifier.shared.onStartRecording = { [weak self] appID in self?.startFromDetection(appID, automatically: false) }
        Notifier.shared.onOpen = { [weak self] in self?.showWindow() }
        dictation.app = self
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) {
            detector.start()
            dictation.activate()
            // Load a kept model now, and follow the setting from here on.
            MLXUsage.applyKeepLoaded()
            syncAgentStatus()
            relay.follow()
            keepLoadedObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { MLXUsage.applyKeepLoaded() }
                }
        }
    }

    func showWindow() {
        DockIcon.shared.windowWillOpen()
        openMainWindow?()
        NSApp.activate()
    }

    // MARK: Welcome guide

    /// Decided on the first launch of a version with the guide, then kept
    /// (the guide saves settings as you go, so quitting halfway still brings
    /// it back): fresh means no meetings and none of the main settings ever
    /// saved. Someone who used Minutes before the guide existed is marked as
    /// done, so it only opens when they ask for it (Help menu).
    private static func isFreshInstall(_ store: MeetingStore) -> Bool {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) else { return false }
        let d = UserDefaults.standard
        if let done = d.object(forKey: AppSettings.Key.welcomeDone) as? Bool { return !done }
        // Only what was saved, not the registered defaults.
        let saved = Bundle.main.bundleIdentifier.flatMap { d.persistentDomain(forName: $0) } ?? [:]
        let used = [AppSettings.Key.userName, AppSettings.Key.provider, AppSettings.Key.speechEngine,
                    AppSettings.Key.meetingsFolder, AppSettings.Key.callDetection, AppSettings.Key.mlxModel,
                    AppSettings.DictationKey.enabled]
        let fresh = store.meetings.isEmpty && !used.contains(where: { saved[$0] != nil })
        d.set(!fresh, forKey: AppSettings.Key.welcomeDone)
        return fresh
    }

    /// The welcome guide closed: don't open it by itself again, and start
    /// following the calendar if access was given.
    func welcomeFinished() {
        UserDefaults.standard.set(true, forKey: AppSettings.Key.welcomeDone)
        welcomePending = false
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            Task { await calendar.activate() }
        }
    }

    // MARK: Recording

    /// `callApp` is the watched app whose call this is, when call detection
    /// started it.
    func startNewMeeting(from event: CalendarService.Event? = nil, callApp: String? = nil, automatically: Bool = false) {
        if recorder.isBusy {
            store.selectedID = recorder.meetingID
            return
        }
        let event = event ?? calendar.currentEvent()
        let meeting = store.create(title: event?.title ?? "", attendees: event?.attendees ?? [], eventID: event?.id)
        meetingEnd.recordingWillStart(callApp: callApp)
        starting.insert(meeting.id)
        Task {
            await recorder.start(meetingID: meeting.id, store: store, automaticallyStarted: automatically)
            starting.remove(meeting.id)
        }
    }

    /// Starts a recording because a watched app began a call.
    func startFromDetection(_ appID: String, automatically: Bool) {
        if !automatically { showWindow() }
        startNewMeeting(callApp: appID.isEmpty ? nil : appID, automatically: automatically)
    }

    func startRecording(_ id: UUID) {
        guard !recorder.isBusy else { return }
        meetingEnd.recordingWillStart(callApp: nil)
        starting.insert(id)
        Task {
            await recorder.start(meetingID: id, store: store)
            starting.remove(id)
        }
    }

    func stopRecording() {
        meetingEnd.recordingStopped()
        Task { await recorder.stop() }
    }

    /// Tells speakers apart, then writes the notes, so they can use the names.
    private func recordingFinished(_ recording: FinishedRecording) {
        let id = recording.meetingID
        let settings = AppSettings.current
        if let meeting = store[id],
           let reason = settings.automaticRecordingFilter.discardReason(for: meeting, automaticallyStarted: recording.automaticallyStarted) {
            recording.removeTemporaryAudio()
            let duration = Fmt.clock(meeting.duration)
            do {
                let destination = try store.delete(id)
                meetingEnd.dismissStoppedCard(for: id)
                let message = switch destination {
                case .trash: "Moved an automatic recording to Trash"
                case .recentlyDeleted: "Moved an automatic recording to Recently Deleted"
                case nil: "The automatic recording’s folder was already gone"
                }
                detector.record("\(message) (\(duration), \(reason.rawValue))")
            } catch {
                detector.record("Couldn’t delete an automatic recording (\(duration)). \(error.localizedDescription)")
            }
            return
        }
        finishing[id, default: 0] += 1
        Task {
            defer {
                finishing[id, default: 1] -= 1
                if finishing[id] == 0 { finishing.removeValue(forKey: id) }
            }
            await notes.separateSpeakers(after: recording, store: store, people: people)
            if settings.autoEnhance, settings.llmConfigured,
               let meeting = store[id], !meeting.transcript.isEmpty {
                await notes.enhance(id, store: store)
                await addNotesToCalendarAutomatically(id)
            }
            await sendAutomatically(id)
        }
    }

    // MARK: AI agents

    /// Keeps AgentStatus.json (read by `Minutes --mcp`) up to date: what's
    /// recording and what's still being written up, so agents wait for it.
    /// Written as soon as any of that changes (observation re-registers
    /// itself each time).
    private func syncAgentStatus() {
        let status = withObservationTracking {
            let recording = recorder.isBusy ? recorder.meetingID : nil
            var busy = Set(finishing.keys).union(starting).union(notes.enhancing).union(notes.transcribing.keys)
            if let recording { busy.remove(recording) }
            return AgentStatus(recording: recording, processing: busy.sorted { $0.uuidString < $1.uuidString })
        } onChange: { [weak self] in
            Task { @MainActor in self?.syncAgentStatus() }
        }
        guard status != lastAgentStatus else { return }
        status.write(AgentPaths.app)
        lastAgentStatus = status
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
        Task {
            await notes.enhance(id, store: store)
            await addNotesToCalendarAutomatically(id)
        }
    }

    // MARK: Calendar

    /// What adding the meeting's summary and action items to Calendar would
    /// do, to confirm first. Nil, with an alert, when it can't be done.
    func calendarNotesPlan(_ id: UUID) async -> CalendarService.NotesPlan? {
        guard let meeting = store[id], CalendarNotes.block(for: meeting) != nil else { return nil }
        guard await calendar.ensureAccess() else {
            showAlert("Minutes can't use your calendars",
                      "Allow Minutes in System Settings › Privacy & Security › Calendars, then try again.")
            return nil
        }
        let plan = calendar.notesPlan(for: meeting)
        guard plan.eventTitle != nil || plan.newCalendar != nil else {
            showAlert("No calendar to add to", (plan.blocked.map { $0 + " " } ?? "") + "There's no calendar Minutes can add events to.")
            return nil
        }
        return plan
    }

    /// Adds the summary and action items to the meeting's event (or the one
    /// they went to before), or to a new event in the notes calendar.
    func addNotesToCalendar(_ id: UUID, newEvent: Bool, quietly: Bool = false) {
        guard let meeting = store[id] else { return }
        do {
            let event = try calendar.addNotes(meeting, toNewEvent: newEvent)
            store.mutate(id) { $0.calendarNotesEventID = event.id }
            store.saveNow(id)
            if !quietly {
                showAlert(newEvent ? "Event created" : "Added to Calendar",
                          "The summary and action items are in “\(event.title)”.")
            }
        } catch {
            showAlert("Couldn't add the notes to Calendar", error.localizedDescription)
        }
    }

    /// With "Add notes to Calendar" on, right after notes are written: into
    /// the meeting's event if you can change it, otherwise a new event.
    /// Imported files without a calendar event are left out: their time is
    /// when they were imported, not when the meeting was.
    private func addNotesToCalendarAutomatically(_ id: UUID) async {
        guard AppSettings.current.addNotesToCalendar, notes.errors[id] == nil,
              let meeting = store[id], CalendarNotes.block(for: meeting) != nil,
              meeting.calendarEventID != nil || meeting.calendarNotesEventID != nil
                || meeting.transcript.contains(where: { $0.speaker != .recording }) else { return }
        guard await calendar.ensureAccess() else {
            showAlert("Minutes can't use your calendars",
                      "To add meeting notes to Calendar, allow Minutes in System Settings › Privacy & Security › Calendars, or turn it off in Settings › Calendars.")
            return
        }
        let plan = calendar.notesPlan(for: meeting)
        addNotesToCalendar(id, newEvent: plan.eventTitle == nil, quietly: true)
    }

    // MARK: Integrations

    /// Meetings being sent, by meeting and integration ("<meeting>/<integration>").
    private(set) var sending: Set<String> = []

    func isSending(_ meetingID: UUID, via integrationID: UUID) -> Bool {
        sending.contains("\(meetingID)/\(integrationID)")
    }

    /// Sends a meeting to an integration and keeps a record of it with the
    /// meeting. `content` and `instructions` override the integration's own,
    /// for this send only.
    @discardableResult
    func send(_ meetingID: UUID, via integrationID: UUID, content: Integration.Content? = nil,
              instructions: String? = nil, automatic: Bool = false) async -> SendRecord? {
        guard let meeting = store[meetingID], let integration = integrations[integrationID] else { return nil }
        // Marked private while an automatic send was waiting its turn.
        if automatic && meeting.keepPrivate { return nil }
        let key = "\(meetingID)/\(integrationID)"
        guard !sending.contains(key) else { return nil }
        sending.insert(key)
        defer { sending.remove(key) }
        let outcome = await IntegrationRunner.send(meeting, folder: store.folder(for: meetingID), via: integration,
                                                   content: content, instructions: instructions,
                                                   trigger: automatic ? .automatic : .manual)
        let record = SendRecord(integrationID: integrationID, name: integration.displayName,
                                automatic: automatic, ok: outcome.ok, detail: outcome.detail)
        store.mutate(meetingID) { $0.sends.append(record) }
        store.saveNow(meetingID)
        return record
    }

    /// When a recording ends (after its notes): to each integration set to
    /// "Send after each meeting", unless the meeting is kept private. Failures
    /// show as a notification and in the meeting's Send sheet.
    private func sendAutomatically(_ id: UUID) async {
        for integration in integrations.automatic {
            // Read afresh each time: earlier sends take a while, and the
            // meeting may have been marked private or changed meanwhile.
            guard let meeting = store[id], !meeting.keepPrivate, !meeting.transcript.isEmpty else { return }
            guard MeetingPayload.hasContent(meeting, integration.content),
                  let record = await send(id, via: integration.id, automatic: true), !record.ok else { continue }
            Notifier.shared.post(title: "Couldn't send “\(meeting.displayTitle)” to \(integration.displayName)",
                                 body: record.detail)
        }
    }

    private func showAlert(_ title: String, _ message: String) {
        alertTitle = title
        alertMessage = message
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
        starting.insert(meeting.id)
        Task {
            defer { starting.remove(meeting.id) }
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
        do {
            try store.delete(id)
            meetingEnd.dismissStoppedCard(for: id)
        } catch {
            showAlert("Couldn't Delete Meeting", error.localizedDescription)
        }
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
        guard store[id] != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([store.folder(for: id)])
    }
}
