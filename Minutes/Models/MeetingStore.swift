import SwiftUI
import Observation
import AppKit
import os

/// Stores each meeting as JSON (plus optional audio and readable copies of the
/// notes and transcript) in <meetings folder>/<id>/. The folder defaults to
/// ~/Library/Application Support/Minutes/Meetings and can be changed in Settings.
@MainActor @Observable
final class MeetingStore {
    var meetings: [Meeting] = []
    var selectedID: UUID?
    var searchText = ""
    /// Meeting folders whose meeting.json couldn't be read. They're left
    /// untouched on disk (never saved over) and listed in the sidebar.
    private(set) var unreadableFolders: [URL] = []

    private(set) var rootURL: URL
    /// Set when the chosen meetings folder can't be found (say, a drive
    /// that isn't connected) and Minutes fell back to its own folder.
    private(set) var folderProblem: String?
    private let log = Logger(subsystem: "com.devenio.Minutes", category: "store")
    @ObservationIgnored private var saveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var exportTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var savedFolders: [UUID: [URL]] = [:]
    /// What the readable files were last written from, to skip rewriting them.
    @ObservationIgnored private var exportKeys: [UUID: Int] = [:]
    /// Saves wait while meetings are being moved to another folder.
    @ObservationIgnored private var moving = false
    @ObservationIgnored private var savedWhileMoving: Set<UUID> = []
    /// False for stores on a throwaway folder (self-tests): they never touch settings.
    private let usesSettings: Bool

    static let defaultRoot = AppFolder.data.appendingPathComponent("Meetings", isDirectory: true)

    var isDefaultFolder: Bool { rootURL.standardizedFileURL == Self.defaultRoot.standardizedFileURL }
    private var recentlyDeletedFolder: URL {
        rootURL.appendingPathComponent("Recently Deleted", isDirectory: true)
    }

    /// - Parameter rootURL: another folder, for self-tests.
    init(rootURL: URL? = nil) {
        usesSettings = rootURL == nil
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let configured = Self.configuredRoot()
            self.rootURL = configured.url
            folderProblem = configured.problem
        }
        try? FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        #if DEBUG
        DecoderCoverage.check()
        #endif
        load()
    }

    /// The folder chosen in Settings, or the default. A chosen folder that's
    /// missing isn't recreated (it may be on a drive that isn't connected).
    static func configuredRoot() -> (url: URL, problem: String?) {
        let path = UserDefaults.standard.string(forKey: AppSettings.Key.meetingsFolder)?.trimmed ?? ""
        guard !path.isEmpty else { return (defaultRoot, nil) }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return (url, nil)
        }
        return (defaultRoot, "Your meetings folder (\(url.path)) isn't available, so new meetings are saved in Minutes' own folder. Reconnect it and restart Minutes, or choose another folder in Settings.")
    }

    // MARK: Lookup

    subscript(id: UUID) -> Meeting? {
        meetings.first { $0.id == id }
    }

    func binding(for id: UUID) -> Binding<Meeting> {
        Binding(
            get: { self[id] ?? Meeting(id: id) },
            set: { self.update($0) }
        )
    }

    func folder(for id: UUID) -> URL {
        if let folders = savedFolders[id], folders.count == 1, let folder = folders.first {
            return folder
        }
        return rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // MARK: Mutation

    @discardableResult
    func create(title: String = "", attendees: [String] = [], eventID: String? = nil) -> Meeting {
        var meeting = Meeting()
        meeting.title = title
        meeting.attendees = attendees
        meeting.calendarEventID = eventID
        meetings.insert(meeting, at: 0)
        selectedID = meeting.id
        saveNow(meeting.id)
        return meeting
    }

    func update(_ meeting: Meeting) {
        guard let index = meetings.firstIndex(where: { $0.id == meeting.id }) else { return }
        meetings[index] = meeting
        scheduleSave(meeting.id)
    }

    func mutate(_ id: UUID, _ body: (inout Meeting) -> Void) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        body(&meetings[index])
        scheduleSave(id)
    }

    /// Adds a finished transcript phrase, merging it into the previous line
    /// when the same person keeps talking.
    /// Adds a live line, joining it to the previous one from the same speaker.
    /// Lines from an earlier recording (before `notBefore`) are never joined,
    /// so each recording's lines can be replaced on their own later.
    func appendSegment(_ segment: TranscriptSegment, to id: UUID, notBefore: TimeInterval = 0) {
        mutate(id) { meeting in
            var transcript = meeting.transcript
            if let last = transcript.indices.last,
               transcript[last].start >= notBefore,
               transcript[last].speaker == segment.speaker,
               transcript[last].voice == segment.voice,
               segment.start - transcript[last].end < 2.0,
               transcript[last].text.count < 500 {
                transcript[last].text += " " + segment.text
                transcript[last].end = max(transcript[last].end, segment.end)
            } else {
                let index = transcript.lastIndex(where: { $0.start <= segment.start }).map { $0 + 1 } ?? 0
                transcript.insert(segment, at: index)
            }
            meeting.transcript = transcript
        }
    }

    /// Swaps one recording's lines for `lines`, e.g. once speakers have been
    /// told apart, and saves the voices. Live lines are joined into the first
    /// line of each run, so every stored line of the recording has the id of
    /// one of its unjoined lines (`replacing`). While recording, `saveNow:
    /// false` leaves the save to the usual debounce.
    func replaceLines(in id: UUID, replacing ids: Set<UUID>, with lines: [TranscriptSegment], voices: [Voice], saveNow save: Bool = true) {
        mutate(id) { meeting in
            meeting.transcript.removeAll { ids.contains($0.id) }
            meeting.transcript = (meeting.transcript + TranscriptMerge.merge(lines)).sorted { $0.start < $1.start }
            meeting.voices = voices
        }
        if save { saveNow(id) }
    }

    /// Names one voice in one meeting, linked to a known person or not.
    func setVoice(_ voice: Int, in id: UUID, name: String, personID: UUID?) {
        mutate(id) { meeting in
            guard let index = meeting.voices.firstIndex(where: { $0.id == voice }) else { return }
            meeting.voices[index].name = name.trimmed
            meeting.voices[index].personID = personID
        }
    }

    /// Renames a known person in every meeting they're in.
    func renamePerson(_ personID: UUID, to name: String) {
        for meeting in meetings where meeting.voices.contains(where: { $0.personID == personID }) {
            mutate(meeting.id) { m in
                for i in m.voices.indices where m.voices[i].personID == personID { m.voices[i].name = name }
            }
        }
    }

    /// After a person is forgotten: their voices keep the name, but only as a
    /// name for that call.
    func unlinkPerson(_ personID: UUID) {
        for meeting in meetings where meeting.voices.contains(where: { $0.personID == personID }) {
            mutate(meeting.id) { m in
                for i in m.voices.indices where m.voices[i].personID == personID { m.voices[i].personID = nil }
            }
        }
    }

    /// How many meetings a known person is in.
    func meetingCount(for personID: UUID) -> Int {
        meetings.filter { $0.voices.contains { $0.personID == personID } }.count
    }

    enum DeletionError: LocalizedError {
        case moving
        case duplicate
        case unavailable
        case invalidRecoveryFolder

        var errorDescription: String? {
            switch self {
            case .moving: "Wait for Minutes to finish moving the meetings folder, then try again."
            case .duplicate: "More than one folder contains this meeting. Check the meetings folder in Finder."
            case .unavailable: "Minutes couldn’t open the meetings folder. Check that it’s available and try again."
            case .invalidRecoveryFolder: "Minutes couldn’t use Recently Deleted. Check for a conflicting item in the meetings folder."
            }
        }
    }

    enum DeletionDestination {
        case trash(URL?)
        case recentlyDeleted(URL)
    }

    @discardableResult
    func delete(_ id: UUID, trash: (URL) throws -> URL? = MeetingStore.trashInFinder) throws -> DeletionDestination? {
        guard self[id] != nil else { return nil }
        guard !moving else { throw DeletionError.moving }
        guard (savedFolders[id]?.count ?? 0) <= 1 else { throw DeletionError.duplicate }
        let destination = try moveForDeletion(folder(for: id), trash: trash)
        meetings.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        saveTasks.removeValue(forKey: id)?.cancel()
        exportTasks.removeValue(forKey: id)?.cancel()
        exportKeys[id] = nil
        savedFolders[id] = nil
        return destination
    }

    private nonisolated static func trashInFinder(_ folder: URL) throws -> URL? {
        var destination: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &destination)
        return destination as URL?
    }

    nonisolated static func isInCloudStorage(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage", isDirectory: true).resolvingSymlinksInPath()
        let path = folder.resolvingSymlinksInPath().path
        return path == cloudStorage.path || path.hasPrefix(cloudStorage.path + "/")
    }

    private func moveForDeletion(_ folder: URL, trash: (URL) throws -> URL?) throws -> DeletionDestination? {
        if Self.isInCloudStorage(rootURL) {
            guard try containsFolder(folder) else { return nil }
            return .recentlyDeleted(try moveToRecentlyDeleted(folder))
        }

        do {
            return .trash(try trash(folder))
        } catch let error as CocoaError {
            log.info("Couldn't move meeting to Trash (Cocoa error \(error.code.rawValue))")
            guard try containsFolder(folder) else { return nil }
            guard error.code == .fileReadUnknown || error.code == .featureUnsupported else { throw error }
            return .recentlyDeleted(try moveToRecentlyDeleted(folder))
        }
    }

    private func containsFolder(_ folder: URL) throws -> Bool {
        guard let remaining = try? FileManager.default.contentsOfDirectory(atPath: rootURL.path) else {
            throw DeletionError.unavailable
        }
        return remaining.contains(folder.lastPathComponent)
    }

    private func moveToRecentlyDeleted(_ folder: URL) throws -> URL {
        let files = FileManager.default
        let recovery = recentlyDeletedFolder
        do {
            try files.createDirectory(at: recovery, withIntermediateDirectories: false)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {}
        let properties = try recovery.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true,
              !files.fileExists(atPath: recovery.appendingPathComponent("meeting.json").path) else {
            throw DeletionError.invalidRecoveryFolder
        }

        var destination = recovery.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        if files.fileExists(atPath: destination.path) {
            destination = recovery.appendingPathComponent("\(folder.lastPathComponent) \(UUID().uuidString)", isDirectory: true)
        }
        try files.moveItem(at: folder, to: destination)
        return destination
    }

    // MARK: Persistence

    func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)) ?? []
        var loaded: [Meeting] = []
        var unreadable: [URL] = []
        var foldersByID: [UUID: [URL]] = [:]
        for folder in folders {
            let file = folder.appendingPathComponent("meeting.json")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            do {
                var meeting = try decoder.decode(Meeting.self, from: Data(contentsOf: file))
                // The folder name is where it gets saved, so it wins over the stored id.
                if let folderID = UUID(uuidString: folder.lastPathComponent) { meeting.id = folderID }
                loaded.append(meeting)
                foldersByID[meeting.id, default: []].append(folder)
            } catch {
                unreadable.append(folder)
                log.error("Couldn't read \(file.path, privacy: .public): \(String(describing: error), privacy: .public)")
                print("[Minutes] Couldn't read \(file.path): \(error)")
            }
        }
        savedFolders = foldersByID
        meetings = loaded.sorted { $0.createdAt > $1.createdAt }
        unreadableFolders = unreadable.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func scheduleSave(_ id: UUID, delay: Double = 0.8) {
        saveTasks[id]?.cancel()
        saveTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.saveNow(id)
        }
    }

    func saveNow(_ id: UUID) {
        saveTasks[id]?.cancel()
        saveTasks[id] = nil
        guard !moving else {
            savedWhileMoving.insert(id)
            return
        }
        writeJSON(id)
        // The readable files trail behind, so streaming notes don't rebuild a
        // Word file every second.
        exportTasks[id]?.cancel()
        exportTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.exportNow(id)
        }
    }

    private func writeJSON(_ id: UUID) {
        guard let meeting = self[id] else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(meeting)
            let folder = folder(for: id)
            let file = folder.appendingPathComponent("meeting.json")
            let files = FileManager.default
            let firstSave = savedFolders[id] == nil
            if firstSave {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
            } else if !files.fileExists(atPath: file.path) {
                return
            }
            try data.write(to: file, options: .atomic)
            if firstSave { savedFolders[id] = [folder] }
        } catch {
            print("[Minutes] Failed to save meeting \(id): \(error)")
        }
    }

    /// Writes the readable notes and transcript files in the chosen formats,
    /// and removes ones written before under another name or format.
    func exportNow(_ id: UUID) {
        exportTasks[id]?.cancel()
        exportTasks[id] = nil
        guard !moving, let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        let meeting = meetings[index]
        let settings = AppSettings.current
        let folder = folder(for: id)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("meeting.json").path) else { return }

        // Skip when nothing that goes into the files has changed.
        var hasher = Hasher()
        hasher.combine(MeetingFiles.baseName(meeting))
        hasher.combine(settings.notesFormat)
        hasher.combine(settings.transcriptFormat)
        hasher.combine(MeetingFiles.notesMarkdown(meeting))
        hasher.combine(MeetingFiles.transcriptText(meeting, as: settings.transcriptFormat))
        let key = hasher.finalize()
        let present = meeting.exportedFiles.allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        if exportKeys[id] == key, present { return }

        let outputs = MeetingFiles.outputs(for: meeting, notes: settings.notesFormat, transcript: settings.transcriptFormat)
        let names = outputs.map(\.name)
        for output in outputs {
            do {
                try output.data.write(to: folder.appendingPathComponent(output.name), options: .atomic)
            } catch {
                log.error("Couldn't write \(output.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // Only ever remove files this app writes: a plain file directly in this
        // meeting's folder, with a notes or transcript extension. meeting.json
        // can come from elsewhere, so never trust its list beyond that.
        for old in meeting.exportedFiles where !names.contains(old) {
            guard let url = MeetingFiles.exportURL(named: old, in: folder) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
        exportKeys[id] = key
        if meeting.exportedFiles != names {
            meetings[index].exportedFiles = names
            writeJSON(id)
        }
    }

    /// Rewrites every meeting's readable files, e.g. after the format changed.
    func exportAll(progress: (Int, Int) -> Void = { _, _ in }) async {
        exportKeys = [:]
        let ids = meetings.map(\.id)
        for (index, id) in ids.enumerated() {
            exportNow(id)
            progress(index + 1, ids.count)
            await Task.yield()
        }
    }

    func saveAll() {
        for meeting in meetings {
            saveNow(meeting.id)
            exportNow(meeting.id)
        }
    }

    // MARK: Meetings folder

    /// Meeting folders (with a meeting.json) in a folder.
    static func meetingFolders(in root: URL) -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("meeting.json").path) }
    }

    /// Everything else in a meetings folder: files and folders someone put
    /// there. Finder's own bookkeeping files don't count.
    static func otherItems(in root: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let meetings = Set(meetingFolders(in: root).map(\.lastPathComponent))
        return items
            .filter { !meetings.contains($0.lastPathComponent) && ![".DS_Store", ".localized"].contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// What moves along when the meetings folder changes.
    enum FolderContents {
        /// Only the meeting folders (audio included).
        case meetings
        /// The meeting folders and everything else in the folder.
        case everything
    }

    enum FolderError: LocalizedError {
        case nested
        var errorDescription: String? {
            "Choose a folder that isn't inside the current meetings folder, and doesn't contain it."
        }
    }

    struct FolderMove {
        var moved = 0
        /// Items that couldn't be moved; they stay in the old folder.
        var failed: [String] = []
    }

    /// Switches to another meetings folder. With `move`, the meeting folders
    /// (audio included), or everything in the folder, move there first;
    /// without it they stay where they are and Minutes shows what's in the new
    /// folder. Anything that can't move (or whose name is already taken there)
    /// is left in the old folder and reported. `progress` gets (done, total).
    @discardableResult
    func changeFolder(to newRoot: URL, move: FolderContents?,
                      progress: (@MainActor @Sendable (Int, Int) -> Void)? = nil) async throws -> FolderMove {
        let old = rootURL.standardizedFileURL
        let new = newRoot.standardizedFileURL
        guard new != old else { return FolderMove() }
        if new.path.hasPrefix(old.path + "/") || old.path.hasPrefix(new.path + "/") { throw FolderError.nested }

        saveAll()
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)

        var result = FolderMove()
        if let move {
            moving = true
            let items = Self.meetingFolders(in: old) + (move == .everything ? Self.otherItems(in: old) : [])
            result = await Task.detached(priority: .userInitiated) {
                var result = FolderMove()
                for (index, item) in items.enumerated() {
                    await progress?(index, items.count)
                    let target = new.appendingPathComponent(item.lastPathComponent)
                    do {
                        // moveItem never replaces anything either; this just skips the attempt.
                        guard !FileManager.default.fileExists(atPath: target.path) else {
                            result.failed.append(item.lastPathComponent)
                            continue
                        }
                        try FileManager.default.moveItem(at: item, to: target)
                        result.moved += 1
                    } catch {
                        result.failed.append(item.lastPathComponent)
                    }
                }
                await progress?(items.count, items.count)
                return result
            }.value
        }

        rootURL = new
        folderProblem = nil
        exportKeys = [:]
        if usesSettings {
            UserDefaults.standard.set(new == Self.defaultRoot.standardizedFileURL ? "" : new.path, forKey: AppSettings.Key.meetingsFolder)
        }
        moving = false
        load()
        for id in savedWhileMoving where self[id] != nil { saveNow(id) }
        savedWhileMoving = []
        if !result.failed.isEmpty {
            log.error("Couldn't move \(result.failed.count) meeting folders to \(new.path, privacy: .public)")
        }
        return result
    }

    // MARK: Sidebar helpers

    var filteredMeetings: [Meeting] {
        let query = searchText.trimmed
        guard !query.isEmpty else { return meetings }
        return meetings.filter { m in
            m.title.localizedCaseInsensitiveContains(query)
                || m.notes.localizedCaseInsensitiveContains(query)
                || (m.enhancedNotes ?? "").localizedCaseInsensitiveContains(query)
                || m.attendees.contains { $0.localizedCaseInsensitiveContains(query) }
                || m.transcript.contains { $0.text.localizedCaseInsensitiveContains(query) }
        }
    }

    var groupedMeetings: [(String, [Meeting])] {
        let calendar = Calendar.current
        var groups: [(String, [Meeting])] = []
        for meeting in filteredMeetings {
            let date = meeting.createdAt
            let key: String
            if calendar.isDateInToday(date) {
                key = "Today"
            } else if calendar.isDateInYesterday(date) {
                key = "Yesterday"
            } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
                key = date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            } else {
                key = date.formatted(.dateTime.month(.abbreviated).day().year())
            }
            if groups.last?.0 == key {
                groups[groups.count - 1].1.append(meeting)
            } else {
                groups.append((key, [meeting]))
            }
        }
        return groups
    }
}
