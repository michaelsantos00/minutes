import SwiftUI
import AppKit

struct ContentView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
        } detail: {
            if let id = app.store.selectedID, app.store[id] != nil {
                MeetingDetailView(meetingID: id)
                    .id(id)
            } else {
                HomeView()
            }
        }
        .task {
            // On a fresh install the welcome guide asks for these, in context.
            guard !app.welcomePending else { return }
            await app.calendar.activate()
        }
        .task {
            if !app.welcomePending, AppSettings.current.callDetection != "off" {
                await Notifier.shared.requestAuthorization()
            }
        }
        .onAppear {
            app.openMainWindow = { openWindow(id: "main") }
            if app.welcomePending { openWindow(id: "welcome") }
        }
        .alert("Couldn't start recording",
               isPresented: Binding(get: { app.recorder.errorMessage != nil },
                                    set: { if !$0 { app.recorder.errorMessage = nil } })) {
            Button("Open Privacy Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.recorder.errorMessage ?? "")
        }
        .alert(app.alertTitle ?? "Something went wrong",
               isPresented: Binding(get: { app.alertMessage != nil },
                                    set: { if !$0 { app.alertMessage = nil; app.alertTitle = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.alertMessage ?? "")
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var store = app.store
        List(selection: $store.selectedID) {
            if !app.calendar.upcoming.isEmpty && store.searchText.isEmpty {
                Section("Coming up") {
                    ForEach(app.calendar.upcoming) { event in
                        UpcomingRow(event: event)
                    }
                }
            }
            ForEach(store.groupedMeetings, id: \.0) { title, meetings in
                Section(title) {
                    ForEach(meetings) { meeting in
                        MeetingRow(meeting: meeting, isRecording: app.recorder.isActive(meeting.id))
                            .tag(meeting.id)
                            .contextMenu {
                                Button("Copy as Markdown") { app.copyMarkdown(meeting.id) }
                                Button("Show in Finder") { app.revealInFinder(meeting.id) }
                                Divider()
                                Button("Delete Meeting", role: .destructive) { app.delete(meeting.id) }
                                    .disabled(app.recorder.isActive(meeting.id))
                            }
                    }
                }
            }
        }
        .searchable(text: $store.searchText, placement: .sidebar, prompt: "Search meetings")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let problem = store.folderProblem {
                    FolderProblemNotice(text: problem)
                }
                if !store.unreadableFolders.isEmpty {
                    UnreadableMeetingsNotice(folders: store.unreadableFolders)
                }
            }
        }
        .overlay {
            if store.meetings.isEmpty {
                ContentUnavailableView("No meetings yet", systemImage: "waveform",
                                       description: Text("Press ⌘N when your next call starts."))
            } else if store.filteredMeetings.isEmpty {
                ContentUnavailableView.search(text: store.searchText)
            }
        }
        .toolbar {
            ToolbarItem {
                Button { app.startNewMeeting() } label: {
                    Label("New Meeting", systemImage: "square.and.pencil")
                }
                .help("Start a new meeting (⌘N)")
            }
        }
    }
}

/// The chosen meetings folder is missing, so Minutes is using its own.
struct FolderProblemNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.orange)
            Text("Meetings folder not found")
                .lineLimit(1)
            Spacer(minLength: 4)
            SettingsLink { Text("Settings") }
                .buttonStyle(.link)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .help(text)
    }
}

/// Meetings whose files couldn't be read (damaged, or saved by a newer
/// version of Minutes). They stay on disk untouched; this points to them.
struct UnreadableMeetingsNotice: View {
    let folders: [URL]

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(folders.count == 1 ? "1 meeting couldn't be opened" : "\(folders.count) meetings couldn't be opened")
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(folders) }
                .buttonStyle(.link)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .help("These meeting files couldn't be read. Minutes left them untouched.")
    }
}

struct MeetingRow: View {
    let meeting: Meeting
    let isRecording: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if isRecording {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                }
                Text(meeting.displayTitle)
                    .fontWeight(.medium)
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        var parts = [meeting.createdAt.formatted(date: .omitted, time: .shortened)]
        if meeting.duration > 0 { parts.append(Fmt.duration(meeting.duration)) }
        if !meeting.attendees.isEmpty {
            parts.append(meeting.attendees.count == 1 ? meeting.attendees[0] : "\(meeting.attendees.count) people")
        }
        return parts.joined(separator: " · ")
    }
}

struct UpcomingRow: View {
    @Environment(AppModel.self) private var app
    let event: CalendarService.Event

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).lineLimit(1)
                Text("\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { app.startNewMeeting(from: event) } label: {
                Image(systemName: "record.circle")
            }
            .buttonStyle(.borderless)
            .help("Start recording this meeting")
            .disabled(app.recorder.isBusy)
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 28) {
            // Min waves hello, or listens along while a meeting records.
            Min(pose: app.recorder.isBusy ? .listen : .wave,
                level: app.recorder.isBusy
                    ? AudioMeter.level(rms: max(app.recorder.micLevel, app.recorder.systemLevel)) : 0,
                size: 170)
                .padding(.bottom, -22)
            VStack(spacing: 12) {
                Text(app.recorder.isBusy ? "Recording in progress" : "Ready when you are")
                    .font(.display(34))
                Text("Start recording when your call begins. Jot down notes as you go — Minutes transcribes both sides on your Mac and writes up the summary when you're done.")
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 440)
            }
            if app.recorder.isBusy {
                Button("Go to the meeting") { app.store.selectedID = app.recorder.meetingID }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                Button { app.startNewMeeting() } label: {
                    Label("Start recording", systemImage: "record.circle")
                        .font(.headline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if let next = app.calendar.upcoming.first {
                    NextEventCard(event: next)
                }
                Button("Transcribe an audio file…") { app.importAudio() }
                    .buttonStyle(.link)
            }
        }
        .padding(56)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NextEventCard: View {
    @Environment(AppModel.self) private var app
    let event: CalendarService.Event

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "calendar")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title).font(.headline).lineLimit(1)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Start notes") { app.startNewMeeting(from: event) }
        }
        .padding(16)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: 440)
    }

    private var detail: String {
        var parts = ["\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"]
        if !event.attendees.isEmpty { parts.append(event.attendees.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Menu bar

struct MenuBarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if app.recorder.isRecording, let id = app.recorder.meetingID {
            Text("Recording: \(app.store[id]?.displayTitle ?? "Meeting")")
            Button("Stop Recording") { app.stopRecording() }
            Button("Show Notes") {
                app.store.selectedID = id
                show()
            }
        } else if app.recorder.isBusy {
            Text("Working…")
        } else {
            Button("Start New Meeting") {
                show()
                app.startNewMeeting()
            }
            ForEach(app.calendar.upcoming.prefix(3)) { event in
                Button("Record “\(event.title)” · \(event.start.formatted(date: .omitted, time: .shortened))") {
                    show()
                    app.startNewMeeting(from: event)
                }
            }
        }
        if AppSettings.current.dictationEnabled || !app.dictation.history.entries.isEmpty {
            Divider()
            if let last = app.dictation.history.entries.first {
                Button("Copy Last Dictation") { DictationHistory.copy(last.text) }
            }
            Button("Dictation History…") {
                DockIcon.shared.windowWillOpen()
                openWindow(id: "dictation")
                NSApp.activate()
            }
        }
        Divider()
        Button("Open Minutes") { show() }
        Button("Settings…") {
            DockIcon.shared.windowWillOpen()
            openSettings()
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Minutes") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show() {
        DockIcon.shared.windowWillOpen()
        openWindow(id: "main")
        NSApp.activate()
    }
}

/// The menu bar icon. It's there from launch, so it also gives notifications
/// and the menu bar a way to open the main window when that didn't open at
/// launch (the main window sets the same when it appears).
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: app.recorder.isRecording ? "record.circle.fill" : "waveform")
            .onAppear {
                if app.openMainWindow == nil { app.openMainWindow = { openWindow(id: "main") } }
            }
    }
}
