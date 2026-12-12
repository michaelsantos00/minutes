import SwiftUI
import AppKit
import UserNotifications

// MARK: - Call detection

struct CallDetectionSettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.callDetection) private var mode = "notify"
    @State private var notificationStatus: UNAuthorizationStatus?

    var body: some View {
        @Bindable var detector = app.detector
        let watchedIDs = Set(detector.watched.map(\.bundleID))
        let others = detector.active.filter { !watchedIDs.contains($0.id) }

        Form {
            Section {
                Picker("When a watched app starts a call", selection: $mode) {
                    Text("Ask me with a notification").tag("notify")
                    Text("Start recording automatically").tag("auto")
                    Text("Don't watch").tag("off")
                }
                notificationRow
            } footer: {
                Text("Minutes only checks which apps are using your microphone and speakers. It doesn't listen to anything until a recording starts. How recordings end is under Recording.")
            }

            Section {
                ForEach($detector.watched) { $watched in
                    HStack(spacing: 10) {
                        AppIcon(bundleID: watched.bundleID)
                        Text(watched.name)
                        AudioActivity(state: detector.state(for: watched.bundleID))
                        Spacer()
                        Toggle(isOn: $watched.onMic) { Text("Mic") }
                            .toggleStyle(.checkbox)
                            .help("Treat it as a call when \(watched.name) starts using the microphone")
                        Toggle(isOn: $watched.onSpeakers) { Text("Speakers") }
                            .toggleStyle(.checkbox)
                            .help("Treat it as a call when \(watched.name) starts playing audio")
                        Button { detector.unwatch(watched.bundleID) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Stop watching \(watched.name)")
                    }
                }
                Button("Add App…") { detector.addAppFromPanel() }
            } header: {
                Text("Watched apps")
            } footer: {
                Text("Browsers cover Google Meet and other web calls. Speakers are best left off for browsers and Slack, since music and videos use them too.")
            }

            Section("Using audio right now") {
                if others.isEmpty {
                    Text("No other apps are using the mic or speakers.")
                        .foregroundStyle(.secondary)
                }
                ForEach(others) { active in
                    HStack(spacing: 10) {
                        AppIcon(bundleID: active.id)
                        Text(active.name)
                        AudioActivity(state: active)
                        Spacer()
                        Button("Watch") { detector.watch(active) }
                    }
                }
            }

            AutomaticRecordingCleanupSettings()

            Section("Recent activity") {
                if detector.log.isEmpty {
                    Text("Nothing yet. Activity from watched apps shows up here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(detector.log.prefix(20)) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(event.date.formatted(date: .omitted, time: .shortened))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 70, alignment: .leading)
                        Text(event.text)
                    }
                    .font(.callout)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: detector.watched) { detector.saveWatched() }
        .task { notificationStatus = await Notifier.shared.authorizationStatus() }
    }

    @ViewBuilder private var notificationRow: some View {
        switch notificationStatus {
        case .denied:
            HStack {
                Label("Notifications are off for Minutes", systemImage: "bell.slash.fill")
                    .foregroundStyle(.orange)
                Spacer()
                Button("Open Notification Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.devenio.Minutes") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        case .notDetermined:
            HStack {
                Text("Minutes needs permission to notify you.")
                Spacer()
                Button("Allow Notifications") {
                    Task {
                        await Notifier.shared.requestAuthorization()
                        notificationStatus = await Notifier.shared.authorizationStatus()
                    }
                }
            }
        default:
            EmptyView()
        }
    }
}

/// When a recording should stop. Kept with Recording rather than Call
/// Detection because it also applies to recordings started by hand or from
/// the menu bar.
struct RecordingLifecycleSettings: View {
    @AppStorage(AppSettings.Key.meetingEnd) private var meetingEnd = MeetingEndAction.ask
    @AppStorage(AppSettings.Key.quietMinutes) private var quietMinutes = 5

    var body: some View {
        Section {
            Picker("When a meeting seems over", selection: $meetingEnd) {
                Text("Ask whether to stop").tag(MeetingEndAction.ask)
                Text("Stop after a \(Int(MeetingEndMonitor.countdown))-second countdown").tag(MeetingEndAction.stop)
                Text("Keep recording").tag(MeetingEndAction.off)
            }
            Picker(selection: $quietMinutes) {
                Text("2 minutes").tag(2)
                Text("5 minutes").tag(5)
                Text("10 minutes").tag(10)
                Text("15 minutes").tag(15)
                Text("Never").tag(0)
            } label: {
                Text("Or after a silence of")
                Text("Only once someone has spoken, and not while a call app is still in the call.")
            }
            .disabled(meetingEnd == .off)
        } header: {
            Text("When a meeting ends")
        } footer: {
            Text("A meeting seems over when the app its call is in stops using your microphone and speakers for \(Int(MeetingEndRules.callGrace)) seconds, or when no one has said anything for a while. A card in the top-right corner lets you stop or keep recording.")
        }
    }
}

/// Rules for the false starts Call Detection can create when an app opens the
/// microphone for something that isn't a meeting.
struct AutomaticRecordingCleanupSettings: View {
    @AppStorage(AppSettings.Key.automaticRecordingMinimumSeconds) private var minimumSeconds = 0
    @AppStorage(AppSettings.Key.discardAutomaticRecordingsWithoutSpeech) private var discardWithoutSpeech = false

    var body: some View {
        Section {
            Toggle("Discard recordings without transcribed speech", isOn: $discardWithoutSpeech)
            Picker("Discard recordings shorter than", selection: $minimumSeconds) {
                Text("Off").tag(0)
                ForEach([15, 30, 45, 60, 90, 120, 180, 300], id: \.self) { seconds in
                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))
                        .tag(seconds)
                }
            }
        } header: {
            Text("Automatic recording cleanup")
        } footer: {
            Text("Applies to new recordings started automatically here. Recordings with your notes are kept. Recover discarded recordings from Trash or the Recently Deleted folder in your meetings folder. See Recent activity below.")
        }
    }
}

struct AudioActivity: View {
    let state: CallDetector.ActiveApp?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "mic.fill")
                .foregroundStyle(state?.mic == true ? Color.green : Color.secondary.opacity(0.3))
                .help(state?.mic == true ? "Using the microphone now" : "Not using the microphone")
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(state?.speakers == true ? Color.green : Color.secondary.opacity(0.3))
                .help(state?.speakers == true ? "Playing audio now" : "Not playing audio")
        }
        .font(.caption)
    }
}

struct AppIcon: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "app.dashed")
                .frame(width: 20, height: 20)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Calendars

struct CalendarSettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.useCalendar) private var useCalendar = true
    @AppStorage(AppSettings.Key.onlyMeetingEvents) private var onlyMeetings = false
    @AppStorage(AppSettings.Key.addNotesToCalendar) private var addNotes = false
    @AppStorage(AppSettings.Key.notesCalendar) private var notesCalendar = ""

    var body: some View {
        let service = app.calendar
        Form {
            Section {
                Toggle("Show upcoming meetings from Calendar", isOn: $useCalendar)
                Toggle(isOn: $onlyMeetings) {
                    Text("Only show real meetings")
                    Text("Skips events with no other attendees and no Zoom, Meet, Teams or Webex link.")
                }
                .disabled(!useCalendar)
            } footer: {
                Text("Minutes uses these events to name recordings and list who attended.")
            }

            Section {
                Toggle(isOn: $addNotes) {
                    Text("Add notes to Calendar when they're written")
                    Text("The summary and action items go at the end of the meeting's event when you can change it, otherwise in a new event. Everyone invited to an event can see its notes.")
                }
                Picker("New events go in", selection: $notesCalendar) {
                    Text(service.defaultCalendarTitle.map { "Default calendar (\($0))" } ?? "Default calendar").tag("")
                    ForEach(service.writableCalendars) { calendar in
                        Text("\(calendar.title) – \(calendar.source)").tag(calendar.id)
                    }
                    if !notesCalendar.isEmpty, !service.writableCalendars.contains(where: { $0.id == notesCalendar }) {
                        Text("A calendar that's gone (uses the default)").tag(notesCalendar)
                    }
                }
            } header: {
                Text("Meeting notes")
            } footer: {
                Text("Someone else's invitation can't be changed, so its notes go in a new event. You can also add a meeting's notes from its Share menu.")
            }
            .onChange(of: addNotes) { _, on in
                if on { Task { _ = await service.ensureAccess() } }
            }

            if service.accessDenied {
                Section {
                    HStack {
                        Label("Minutes can't see your calendars.", systemImage: "calendar.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Open Privacy Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }

            ForEach(service.calendarGroups, id: \.source) { group in
                Section(group.source) {
                    ForEach(group.calendars) { calendar in
                        Toggle(isOn: Binding(get: { service.isVisible(calendar.id) },
                                             set: { service.setVisible(calendar.id, $0) })) {
                            HStack(spacing: 8) {
                                Circle().fill(calendar.color).frame(width: 10, height: 10)
                                Text(calendar.title)
                            }
                        }
                    }
                }
                .disabled(!useCalendar)
            }
        }
        .formStyle(.grouped)
        .onChange(of: useCalendar) { Task { await service.activate() } }
        .onChange(of: onlyMeetings) { service.refresh() }
        .task { await service.activate() }
    }
}
