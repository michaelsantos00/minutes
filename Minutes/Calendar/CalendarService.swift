import SwiftUI
import EventKit
import Observation

/// Pulls today's meetings from the calendars you choose, so a recording can
/// be named and attributed automatically, and adds a meeting's summary and
/// action items to its event (or a new one).
@MainActor @Observable
final class CalendarService {
    struct Event: Identifiable, Hashable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let attendees: [String]
    }

    struct CalendarInfo: Identifiable, Hashable {
        let id: String
        let title: String
        let source: String
        let color: Color
        /// Events can be added and changed.
        let writable: Bool
    }

    var upcoming: [Event] = []
    private(set) var calendars: [CalendarInfo] = []
    /// Where new events go unless you choose a calendar for meeting notes.
    private(set) var defaultCalendarTitle: String?
    private(set) var hiddenIDs: Set<String>
    private(set) var accessDenied = false

    @ObservationIgnored private let eventStore = EKEventStore()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?

    private static let meetingLinkHosts = ["zoom.us/", "meet.google.com", "teams.microsoft.com", "teams.live.com",
                                           "webex.com", "facetime.apple.com", "whereby.com", "gotomeeting.com", "chime.aws"]

    init() {
        hiddenIDs = Set(UserDefaults.standard.stringArray(forKey: AppSettings.Key.hiddenCalendars) ?? [])
    }

    var calendarGroups: [(source: String, calendars: [CalendarInfo])] {
        Dictionary(grouping: calendars, by: \.source)
            .map { (source: $0.key, calendars: $0.value.sorted { $0.title < $1.title }) }
            .sorted { $0.source < $1.source }
    }

    func isVisible(_ id: String) -> Bool { !hiddenIDs.contains(id) }

    func setVisible(_ id: String, _ visible: Bool) {
        if visible { hiddenIDs.remove(id) } else { hiddenIDs.insert(id) }
        UserDefaults.standard.set(Array(hiddenIDs), forKey: AppSettings.Key.hiddenCalendars)
        refresh()
    }

    func activate() async {
        guard AppSettings.current.useCalendar else {
            upcoming = []
            return
        }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = try? await eventStore.requestFullAccessToEvents()
        }
        refresh()
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: eventStore, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        if refreshTask == nil {
            refreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(120))
                    self?.refresh()
                }
            }
        }
    }

    func refresh() {
        let status = EKEventStore.authorizationStatus(for: .event)
        accessDenied = status == .denied || status == .restricted || status == .writeOnly
        guard status == .fullAccess else {
            calendars = []
            upcoming = []
            return
        }
        let all = eventStore.calendars(for: .event)
        calendars = all.map {
            CalendarInfo(id: $0.calendarIdentifier, title: $0.title,
                         source: $0.source?.title ?? "Other", color: Color(nsColor: $0.color),
                         writable: $0.allowsContentModifications)
        }
        defaultCalendarTitle = eventStore.defaultCalendarForNewEvents?.title
        guard AppSettings.current.useCalendar else {
            upcoming = []
            return
        }
        let visible = all.filter { !hiddenIDs.contains($0.calendarIdentifier) }
        guard !visible.isEmpty else {
            upcoming = []
            return
        }
        let now = Date()
        let calendar = Calendar.current
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return }
        let onlyMeetings = AppSettings.current.onlyMeetingEvents
        let predicate = eventStore.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: endOfDay, calendars: visible)
        upcoming = eventStore.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now && $0.status != .canceled && !Self.declined($0) }
            .filter { !onlyMeetings || !Self.attendees(of: $0).isEmpty || Self.hasMeetingLink($0) }
            .sorted { $0.startDate < $1.startDate }
            .prefix(6)
            .map { event in
                Event(id: event.eventIdentifier ?? UUID().uuidString,
                      title: event.title ?? "Untitled event",
                      start: event.startDate,
                      end: event.endDate,
                      attendees: Self.attendees(of: event))
            }
    }

    /// The meeting happening now (or starting within 10 minutes).
    func currentEvent() -> Event? {
        let now = Date()
        return upcoming.first { $0.start <= now.addingTimeInterval(600) && $0.end > now }
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined
    }

    private static func hasMeetingLink(_ event: EKEvent) -> Bool {
        let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: " ").lowercased()
        return meetingLinkHosts.contains { text.contains($0) }
    }

    private static func attendees(of event: EKEvent) -> [String] {
        (event.attendees ?? [])
            .filter { !$0.isCurrentUser }
            .compactMap { participant in
                if let name = participant.name, !name.isEmpty { return name }
                let address = participant.url.absoluteString
                return address.hasPrefix("mailto:") ? String(address.dropFirst(7)) : nil
            }
    }

    // MARK: Meeting notes

    /// Calendars you can add events to.
    var writableCalendars: [CalendarInfo] {
        calendars.filter(\.writable).sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    /// Asks for calendar access if it hasn't been asked yet. True when Minutes
    /// can read and change events.
    func ensureAccess() async -> Bool {
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            _ = try? await eventStore.requestFullAccessToEvents()
            refresh()
        }
        return EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// What adding a meeting's summary and action items to Calendar would do.
    struct NotesPlan: Identifiable {
        let id = UUID()
        let meetingID: UUID
        /// The event they'd go in: the one they went to before, or else the
        /// meeting's own when you can change it.
        var eventTitle: String?
        /// That event already has them; adding again replaces them.
        var updating = false
        /// That event has other people invited, who can see its notes.
        var shared = false
        /// Why the meeting's own event can't take them.
        var blocked: String?
        /// The calendar a new event would go in.
        var newCalendar: String?

        var title: String {
            if let eventTitle {
                return updating ? "Update the notes in “\(eventTitle)”?" : "Add the summary and action items to “\(eventTitle)”?"
            }
            return "Create a calendar event with the summary and action items?"
        }

        var message: String {
            if eventTitle != nil {
                let what = updating ? "The summary and action items Minutes added before are replaced with the current ones."
                    : "They go at the end of the event's notes."
                return shared ? what + " Everyone invited can see them." : what
            }
            let event = "The event goes in your “\(newCalendar ?? "")” calendar at the time of this meeting."
            return blocked.map { $0 + " " + event } ?? event
        }
    }

    func notesPlan(for meeting: Meeting) -> NotesPlan {
        var plan = NotesPlan(meetingID: meeting.id)
        if let earlier = event(meeting.calendarNotesEventID, near: meeting.createdAt), Self.whyLocked(earlier) == nil {
            plan.eventTitle = Self.name(of: earlier)
            plan.updating = CalendarNotes.isIn(earlier.notes)
            plan.shared = earlier.hasAttendees
            return plan
        }
        if let own = event(meeting.calendarEventID, near: meeting.createdAt) {
            if let reason = Self.whyLocked(own) {
                plan.blocked = reason
            } else {
                plan.eventTitle = Self.name(of: own)
                plan.updating = CalendarNotes.isIn(own.notes)
                plan.shared = own.hasAttendees
            }
        }
        plan.newCalendar = notesCalendar()?.title
        return plan
    }

    /// Puts the meeting's summary and action items at the end of its event's
    /// notes (replacing ones Minutes added before), or in a new event at the
    /// time of the meeting. Returns the event's identifier and title.
    func addNotes(_ meeting: Meeting, toNewEvent: Bool) throws -> (id: String, title: String) {
        guard let block = CalendarNotes.block(for: meeting) else {
            throw CalendarNotes.Failure("This meeting has no notes yet.")
        }
        if !toNewEvent {
            let target = [meeting.calendarNotesEventID, meeting.calendarEventID]
                .lazy
                .compactMap { self.event($0, near: meeting.createdAt) }
                .first { Self.whyLocked($0) == nil }
            guard let target else { throw CalendarNotes.Failure("The meeting's event can't be changed.") }
            target.notes = CalendarNotes.merge(block, into: target.notes)
            // One occurrence of a repeating meeting, not the whole series.
            try eventStore.save(target, span: .thisEvent, commit: true)
            return (target.eventIdentifier, Self.name(of: target))
        }
        guard let calendar = notesCalendar() else {
            throw CalendarNotes.Failure("There's no calendar Minutes can add events to.")
        }
        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = meeting.displayTitle
        event.startDate = meeting.createdAt
        event.endDate = meeting.createdAt.addingTimeInterval(max(meeting.duration, 15 * 60))
        event.availability = .free
        event.notes = block
        try eventStore.save(event, span: .thisEvent, commit: true)
        return (event.eventIdentifier, Self.name(of: event))
    }

    /// The chosen calendar for new events, else the default one.
    private func notesCalendar() -> EKCalendar? {
        let chosen = AppSettings.current.notesCalendar
        if !chosen.isEmpty, let calendar = eventStore.calendar(withIdentifier: chosen), calendar.allowsContentModifications {
            return calendar
        }
        return eventStore.defaultCalendarForNewEvents
    }

    /// The event with this identifier on the day of the meeting: for a
    /// repeating meeting, that day's occurrence.
    private func event(_ id: String?, near date: Date) -> EKEvent? {
        guard let id, !id.isEmpty else { return nil }
        let day: TimeInterval = 86_400
        let predicate = eventStore.predicateForEvents(withStart: date - day, end: date + day, calendars: nil)
        let found = eventStore.events(matching: predicate).filter { $0.eventIdentifier == id }
        if let nearest = found.min(by: { abs($0.startDate.timeIntervalSince(date)) < abs($1.startDate.timeIntervalSince(date)) }) {
            return nearest
        }
        // Moved to another day. For a repeating one this would be its first
        // occurrence, so not that.
        guard let event = eventStore.event(withIdentifier: id), !event.hasRecurrenceRules else { return nil }
        return event
    }

    /// Why you can't add notes to `event`, or nil when you can. Someone
    /// else's invitation counts as locked: the change would at best stay on
    /// your copy, and Google and Exchange refuse it.
    private static func whyLocked(_ event: EKEvent) -> String? {
        guard let calendar = event.calendar, calendar.allowsContentModifications else {
            return "“\(name(of: event))” is in a calendar you can't change."
        }
        if event.hasAttendees, let organizer = event.organizer, !organizer.isCurrentUser {
            let who = organizer.name.flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }.map { "\($0)'s" } ?? "someone else's"
            return "“\(name(of: event))” is \(who) invitation, so you can't add to it."
        }
        return nil
    }

    private static func name(of event: EKEvent) -> String {
        let title = event.title?.trimmed ?? ""
        return title.isEmpty ? "Untitled event" : title
    }
}

/// The summary and action items as they go into a calendar event: plain
/// text between two marker lines, so adding them again replaces them and
/// leaves the rest of the event's notes (the call link, an agenda) alone.
@MainActor
enum CalendarNotes {
    static let startMarker = "—— Meeting notes from Minutes ——"
    static let endMarker = "—— End of meeting notes ——"

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// The block for a meeting's written-up notes; nil when there are none.
    static func block(for meeting: Meeting) -> String? {
        guard let notes = meeting.enhancedNotes?.trimmed, !notes.isEmpty else { return nil }
        let text = MeetingFiles.plainText(fromMarkdown: highlights(of: notes)).trimmed
        guard !text.isEmpty else { return nil }
        var when = meeting.createdAt.formatted(date: .abbreviated, time: .shortened)
        if meeting.duration > 0 { when += " · " + Fmt.duration(meeting.duration) }
        return [startMarker, when, "", text, endMarker].joined(separator: "\n")
    }

    /// The summary and the action items (or next steps, follow-ups) of the
    /// notes, with their headings. All of the notes when neither is there.
    static func highlights(of markdown: String) -> String {
        var kept: [String] = []
        var inside: Int?
        var tookSummary = false
        for line in markdown.components(separatedBy: "\n") {
            if let (level, title) = heading(line) {
                if let current = inside, level <= current { inside = nil }
                if inside == nil {
                    let lower = title.lowercased()
                    let summary = !tookSummary && summaryWords.contains { lower.contains($0) }
                    if summary || actionWords.contains(where: { lower.contains($0) }) {
                        if summary { tookSummary = true }
                        if !kept.isEmpty, kept.last?.trimmed.isEmpty == false { kept.append("") }
                        inside = level
                        kept.append(line)
                    }
                    continue
                }
            }
            if inside != nil { kept.append(line) }
        }
        return kept.contains(where: { heading($0) == nil && !$0.trimmed.isEmpty }) ? kept.joined(separator: "\n") : markdown
    }

    /// `block` in place of the one Minutes added before, or after the notes.
    static func merge(_ block: String, into notes: String?) -> String {
        let notes = notes ?? ""
        if let start = notes.range(of: startMarker) {
            let end = notes.range(of: endMarker, range: start.upperBound..<notes.endIndex)?.upperBound ?? notes.endIndex
            return String(notes[..<start.lowerBound]) + block + String(notes[end...])
        }
        let before = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return before.isEmpty ? block : before + "\n\n" + block
    }

    /// Whether event notes hold a block from Minutes.
    static func isIn(_ notes: String?) -> Bool {
        notes?.contains(startMarker) ?? false
    }

    /// The notes' summary section (without its heading); the notes up to
    /// their second heading when there's no summary heading.
    nonisolated static func summarySection(of markdown: String) -> String {
        var kept: [String] = []
        var inside: Int?
        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmed
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                if let level = inside {
                    if hashes <= level { break }
                    continue
                }
                let title = trimmed.dropFirst(hashes).lowercased()
                if summaryWords.contains(where: { title.contains($0) }) { inside = hashes }
                continue
            }
            if inside != nil { kept.append(line) }
        }
        if kept.contains(where: { !$0.trimmed.isEmpty }) { return kept.joined(separator: "\n").trimmed }
        // No summary heading: the start of the notes.
        var start: [String] = []
        var seen = 0
        for line in markdown.components(separatedBy: "\n") {
            if line.trimmed.hasPrefix("#") {
                seen += 1
                if seen > 1 && start.contains(where: { !$0.trimmed.isEmpty }) { break }
                continue
            }
            start.append(line)
        }
        return start.joined(separator: "\n").trimmed
    }

    /// Whether a heading names action items (next steps, follow-ups…).
    nonisolated static func isActionHeading(_ title: String) -> Bool {
        let lower = title.lowercased()
        return actionWords.contains { lower.contains($0) }
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let line = line.trimmed
        let hashes = line.prefix { $0 == "#" }.count
        let title = String(line.dropFirst(hashes)).trimmed
        guard (1...6).contains(hashes), !title.isEmpty else { return nil }
        return (hashes, title)
    }

    nonisolated private static let summaryWords = ["summary", "tl;dr", "overview", "zusammenfassung", "résumé", "resumen",
                                       "riepilogo", "samenvatting", "resumo", "要約", "概要", "总结", "摘要"]
    nonisolated private static let actionWords = ["action item", "actions", "action point", "next step", "follow-up", "follow up",
                                      "followup", "to-do", "todo", "to do", "aufgaben", "nächste schritte",
                                      "prochaines étapes", "próximos pasos", "azioni", "actiepunten",
                                      "アクション", "行动项", "待办"]
}
