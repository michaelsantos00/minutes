import SwiftUI
import EventKit
import Observation

/// Pulls today's meetings from the calendars you choose, so a recording can
/// be named and attributed automatically.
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
    }

    var upcoming: [Event] = []
    private(set) var calendars: [CalendarInfo] = []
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
                         source: $0.source?.title ?? "Other", color: Color(nsColor: $0.color))
        }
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
}
