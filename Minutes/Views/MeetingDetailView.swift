import SwiftUI

struct MeetingDetailView: View {
    @Environment(AppModel.self) private var app
    let meetingID: UUID

    enum DetailTab: String, CaseIterable, Identifiable {
        case notes = "Notes", myNotes = "My Notes", transcript = "Transcript", ask = "Ask"
        var id: String { rawValue }
    }

    @State private var tab: DetailTab = .notes
    @State private var showLiveTranscript = true
    @State private var question = ""
    @State private var calendarPlan: CalendarService.NotesPlan?
    /// The integration the Send sheet is open for.
    @State private var sendTo: SendTarget?
    @Environment(\.openSettings) private var openSettings

    struct SendTarget: Identifiable {
        let id: UUID
    }

    private var meeting: Meeting { app.store[meetingID] ?? Meeting(id: meetingID) }
    private var binding: Binding<Meeting> { app.store.binding(for: meetingID) }
    private var isLive: Bool { app.recorder.isActive(meetingID) }

    private var visibleTabs: [DetailTab] {
        DetailTab.allCases.filter { $0 != .ask || !meeting.chat.isEmpty || tab == .ask }
    }

    var body: some View {
        VStack(spacing: 0) {
            MeetingHeader(meeting: binding, meetingID: meetingID, column: !isLive)
            if isLive, let warning = app.recorder.warning {
                Banner(text: warning)
            }
            Divider()
            if isLive {
                liveBody
            } else {
                Picker("View", selection: $tab) {
                    ForEach(visibleTabs) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
                .padding(.top, 18)
                .padding(.bottom, 6)
                tabBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            AskBar(question: $question, isBusy: app.notes.answering.contains(meetingID), onSubmit: submitQuestion)
        }
        .toolbar { toolbarContent }
        .confirmationDialog(calendarPlan?.title ?? "",
                            isPresented: Binding(get: { calendarPlan != nil }, set: { if !$0 { calendarPlan = nil } }),
                            titleVisibility: .visible, presenting: calendarPlan) { plan in
            if plan.eventTitle != nil {
                Button(plan.updating ? "Update Event" : "Add to Event") {
                    app.addNotesToCalendar(plan.meetingID, newEvent: false)
                }
            }
            if let calendar = plan.newCalendar {
                Button(plan.eventTitle == nil ? "Create Event" : "Create a New Event in “\(calendar)” Instead") {
                    app.addNotesToCalendar(plan.meetingID, newEvent: true)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text(plan.message)
        }
        .sheet(item: $sendTo) { target in
            SendMeetingSheet(meetingID: meetingID, integrationID: target.id)
        }
        .onAppear(perform: pickInitialTab)
        .onChange(of: isLive) { _, live in
            if !live { tab = .notes }
        }
    }

    // MARK: Live

    private var liveBody: some View {
        HSplitView {
            NotesEditor(text: binding.notes,
                        placeholder: "Write notes as you go — a few words is plenty. Minutes fills in the rest from the transcript.")
                .frame(minWidth: 360, maxHeight: .infinity)
            if showLiveTranscript {
                TranscriptView(meeting: meeting, volatile: app.recorder.volatileText, live: true)
                    .frame(minWidth: 280, idealWidth: 380, maxWidth: 560, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.05))
            }
        }
    }

    // MARK: Tabs

    @ViewBuilder private var tabBody: some View {
        switch tab {
        case .notes:
            EnhancedNotesView(meetingID: meetingID)
        case .myNotes:
            NotesEditor(text: binding.notes, placeholder: "Your own notes from this meeting.", column: true)
        case .transcript:
            TranscriptView(meeting: meeting, volatile: [:], live: false)
        case .ask:
            ChatView(messages: meeting.chat, isAnswering: app.notes.answering.contains(meetingID))
        }
    }

    private func pickInitialTab() {
        if isLive { return }
        if meeting.enhancedNotes == nil && meeting.transcript.isEmpty && !meeting.notes.isEmpty {
            tab = .myNotes
        } else {
            tab = .notes
        }
    }

    private func submitQuestion() {
        let q = question.trimmed
        guard !q.isEmpty else { return }
        question = ""
        if !isLive { tab = .ask }
        app.ask(q, about: meetingID)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isLive {
                Button { showLiveTranscript.toggle() } label: {
                    Label("Live Transcript", systemImage: showLiveTranscript ? "text.bubble.fill" : "text.bubble")
                }
                .help("Show or hide the live transcript")
            }
            Menu {
                Picker("Template", selection: binding.template) {
                    ForEach(NoteTemplate.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Regenerate Notes") {
                    tab = .notes
                    app.enhance(meetingID)
                }
                .disabled(isLive || app.notes.enhancing.contains(meetingID))
            } label: {
                Label("Template", systemImage: "wand.and.stars")
            }
            .help("Choose a note template and regenerate the notes")

            Menu {
                Button("Copy as Markdown") { app.copyMarkdown(meetingID) }
                Button("Export Markdown…") { app.exportMarkdown(meetingID) }
                Button(meeting.calendarNotesEventID == nil ? "Add to Calendar…" : "Update in Calendar…") {
                    Task { calendarPlan = await app.calendarNotesPlan(meetingID) }
                }
                .disabled(isLive || app.notes.enhancing.contains(meetingID) || (meeting.enhancedNotes?.trimmed.isEmpty ?? true))
                .help("Add the summary and action items to this meeting's calendar event, or to a new event")
                Menu("Send to") {
                    ForEach(app.integrations.items) { item in
                        Button {
                            sendTo = SendTarget(id: item.id)
                        } label: {
                            Label(item.displayName, systemImage: item.kind.symbol)
                        }
                        .disabled(!item.isReady)
                    }
                    if !app.integrations.items.isEmpty { Divider() }
                    Button(app.integrations.items.isEmpty ? "Set Up Integrations…" : "Manage Integrations…") {
                        UserDefaults.standard.set("integrations", forKey: SettingsView.tabKey)
                        openSettings()
                    }
                }
                .disabled(isLive)
                Toggle("Keep Private", isOn: binding.keepPrivate)
                    .help("Not sent by integrations set to send after each meeting, and hidden from AI agents")
                Divider()
                Button("Show in Finder") { app.revealInFinder(meetingID) }
                Divider()
                Button("Delete Meeting", role: .destructive) { app.delete(meetingID) }
                    .disabled(isLive)
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }
}

// MARK: - Header

struct MeetingHeader: View {
    @Binding var meeting: Meeting
    let meetingID: UUID
    /// Line up with the reading column below (not while recording, when the
    /// notes and live transcript fill the window side by side).
    var column = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                TextField("Untitled meeting", text: $meeting.title)
                    .font(.display(30))
                    .textFieldStyle(.plain)
                Spacer(minLength: 16)
                RecordingControl(meetingID: meetingID, hasTranscript: !meeting.transcript.isEmpty)
            }
            HStack(spacing: 18) {
                Label(meeting.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                if meeting.duration > 0 {
                    Label(Fmt.duration(meeting.duration), systemImage: "clock")
                }
                if !meeting.attendees.isEmpty {
                    Label(meeting.attendees.joined(separator: ", "), systemImage: "person.2")
                        .lineLimit(1)
                        .help(meeting.attendees.joined(separator: "\n"))
                }
                if meeting.template != .general {
                    Label(meeting.template.title, systemImage: "wand.and.stars")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, column ? Reading.margin : 28)
        .padding(.top, 26)
        .padding(.bottom, 20)
        .frame(maxWidth: column ? Reading.width : .infinity)
        .frame(maxWidth: .infinity)
    }
}

struct RecordingControl: View {
    @Environment(AppModel.self) private var app
    let meetingID: UUID
    let hasTranscript: Bool

    var body: some View {
        let recorder = app.recorder
        if recorder.isActive(meetingID) {
            switch recorder.phase {
            case .preparing(let message):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(message).foregroundStyle(.secondary)
                }
            case .finishing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finishing transcript…").foregroundStyle(.secondary)
                }
            default:
                HStack(spacing: 12) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse)
                    if let started = recorder.startedAt {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            Text(Fmt.clock(context.date.timeIntervalSince(started)))
                                .monospacedDigit()
                        }
                    }
                    LevelMeter(level: recorder.micLevel, symbol: "mic.fill")
                        .help("Your microphone")
                    LevelMeter(level: recorder.systemLevel, symbol: "speaker.wave.2.fill", dimmed: !recorder.capturingSystemAudio)
                        .help("Your Mac's audio — the other people on the call")
                    Button { app.stopRecording() } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        } else if !recorder.isBusy {
            Button { app.startRecording(meetingID) } label: {
                Label(hasTranscript ? "Resume recording" : "Start recording", systemImage: "record.circle")
            }
            .buttonStyle(.bordered)
        }
    }
}

struct LevelMeter: View {
    let level: Float
    let symbol: String
    var dimmed = false

    private var normalized: Double {
        guard level > 0 else { return 0 }
        let db = 20 * log10(Double(level))
        return min(1, max(0, (db + 55) / 45))
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule()
                        .fill(!dimmed && normalized > Double(i) / 5 ? Color.green : Color.secondary.opacity(0.25))
                        .frame(width: 3, height: 5 + CGFloat(i) * 2)
                }
            }
            .animation(.easeOut(duration: 0.1), value: normalized)
        }
        .opacity(dimmed ? 0.5 : 1)
    }
}

struct Banner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.08))
    }
}

// MARK: - Notes

struct NotesEditor: View {
    @Binding var text: String
    let placeholder: String
    /// Keep to the reading column (the My Notes tab) rather than the pane.
    var column = false

    var body: some View {
        // The text view insets its text by 5 points; the placeholder matches.
        let margin = column ? Reading.margin : 32
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: Reading.bodySize))
                .lineSpacing(Reading.lineSpacing)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, margin - 5)
                .padding(.vertical, 24)
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: Reading.bodySize))
                    .lineSpacing(Reading.lineSpacing)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, margin)
                    .padding(.vertical, 24)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: column ? Reading.width : .infinity)
        .frame(maxWidth: .infinity)
    }
}

struct EnhancedNotesView: View {
    @Environment(AppModel.self) private var app
    let meetingID: UUID

    var body: some View {
        let meeting = app.store[meetingID] ?? Meeting(id: meetingID)
        let generating = app.notes.enhancing.contains(meetingID)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                let hasNotes = !(meeting.enhancedNotes?.isEmpty ?? true)
                if let status = app.notes.transcribing[meetingID] {
                    if hasNotes || generating {
                        StatusRow(text: status)
                    } else {
                        MinCallout(pose: .think, thought: "waveform", message: status)
                            .padding(.top, 40)
                    }
                }
                if let error = app.notes.errors[meetingID] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if let notes = meeting.enhancedNotes, !notes.isEmpty {
                    MarkdownView(text: notes)
                    if generating { StatusRow(text: app.notes.enhanceStatus[meetingID] ?? "Writing…") }
                } else if generating {
                    MinCallout(pose: .write, title: "Writing your notes…",
                               message: app.notes.enhanceStatus[meetingID] ?? "Reading the transcript and writing it up.")
                        .padding(.top, 40)
                } else if app.notes.transcribing[meetingID] == nil {
                    emptyState(meeting)
                }
            }
            .padding(.horizontal, Reading.margin)
            .padding(.top, 18)
            .padding(.bottom, 56)
            .frame(maxWidth: Reading.width, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func emptyState(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if meeting.transcript.isEmpty && meeting.notes.trimmed.isEmpty {
                Text("Nothing here yet. Start recording, and your summary will show up here when the meeting ends.")
                    .font(.system(size: Reading.bodySize))
                    .lineSpacing(Reading.lineSpacing)
                    .foregroundStyle(.secondary)
            } else if !AppSettings.current.llmConfigured {
                Text("Choose a model to turn this into notes.")
                    .font(.display(21, weight: .semibold))
                Text(AppSettings.current.llmNotConfiguredReason)
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                SettingsLink { Text("Open Settings…") }
            } else {
                Text("Turn your transcript and notes into a clean summary.")
                    .font(.display(21, weight: .semibold))
                Button { app.enhance(meetingID) } label: {
                    Label("Generate notes", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.top, 8)
    }
}

struct StatusRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Transcript

struct TranscriptView: View {
    let meeting: Meeting
    let volatile: [Speaker: String]
    let live: Bool

    private var segments: [TranscriptSegment] { meeting.transcript }

    private var volatileEntries: [(Speaker, String)] {
        [Speaker.them, .me].compactMap { speaker in
            guard let text = volatile[speaker], !text.isEmpty else { return nil }
            return (speaker, text)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if !live, !meeting.voicesInTranscript.isEmpty {
                        PeopleStrip(meeting: meeting)
                            .padding(.bottom, 4)
                    }
                    ForEach(segments) { segment in
                        SegmentBubble(speaker: segment.speaker, label: meeting.label(for: segment),
                                      voice: segment.voice.flatMap { VoiceTag(meeting: meeting, id: $0) },
                                      time: segment.start, text: segment.text, isVolatile: false)
                    }
                    ForEach(volatileEntries, id: \.0) { speaker, text in
                        SegmentBubble(speaker: speaker, label: speaker.label, voice: nil, time: nil, text: text, isVolatile: true)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, live ? 22 : Reading.margin)
                .padding(.vertical, live ? 20 : 24)
                .frame(maxWidth: live ? .infinity : Reading.width)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: segments.count) {
                if live { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
            }
            .onChange(of: volatile) {
                if live { proxy.scrollTo("end", anchor: .bottom) }
            }
            .overlay {
                if segments.isEmpty && volatileEntries.isEmpty {
                    if live {
                        ListeningCallout()
                    } else {
                        ContentUnavailableView("No transcript", systemImage: "text.bubble",
                                               description: Text("This meeting doesn't have a transcript yet."))
                    }
                }
            }
        }
    }
}

/// Min listening along (stretching with the sound) until the first words come in.
private struct ListeningCallout: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        MinCallout(pose: .listen, level: AudioMeter.level(rms: max(app.recorder.micLevel, app.recorder.systemLevel)),
                   size: 120, title: "Listening…", message: "The transcript appears here as people talk.")
    }
}

/// A voice on a line: who it is, its color, and what to suggest when naming it.
struct VoiceTag {
    let meetingID: UUID
    let id: Int
    let name: String
    let personID: UUID?
    let embedding: [Float]
    /// Show the colored dot: there's more than one voice, or this one has a name.
    let distinct: Bool
    /// Calendar attendees not already used for another voice.
    let invitees: [String]

    init(meeting: Meeting, id: Int) {
        self.meetingID = meeting.id
        self.id = id
        let voice = meeting.voices.first { $0.id == id }
        name = voice?.name.trimmed ?? ""
        personID = voice?.personID
        embedding = voice?.embedding ?? []
        distinct = meeting.voicesInTranscript.count > 1 || !name.isEmpty
        let me = AppSettings.current.userName.lowercased()
        let taken = Set(meeting.voices.filter { $0.id != id }.map { $0.name.trimmed.lowercased() })
        invitees = meeting.attendees
            .map(\.trimmed)
            .filter { !$0.isEmpty && $0.lowercased() != me && !taken.contains($0.lowercased()) }
    }

    var color: Color {
        let palette: [Color] = [.teal, .orange, .purple, .pink, .indigo, .green, .brown, .cyan]
        return palette[(max(id, 1) - 1) % palette.count]
    }
}

/// Everyone told apart by voice, as chips you can click to name.
struct PeopleStrip: View {
    let meeting: Meeting

    var body: some View {
        HStack(spacing: 6) {
            Text(meeting.voicesInTranscript.count == 1 ? "Other person" : "People")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(meeting.voicesInTranscript) { voice in
                VoiceNameButton(tag: VoiceTag(meeting: meeting, id: voice.id),
                                label: meeting.voicesInTranscript.count == 1 && voice.name.trimmed.isEmpty ? "Them" : meeting.voiceLabel(voice.id),
                                chip: true)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A speaker's name; click it to name or rename that voice.
struct VoiceNameButton: View {
    let tag: VoiceTag
    let label: String
    var chip = false
    @State private var naming = false

    var body: some View {
        Button { naming = true } label: {
            HStack(spacing: 4) {
                if tag.distinct || chip {
                    Circle().fill(tag.color).frame(width: 7, height: 7)
                }
                Text(label)
                    .fontWeight(.semibold)
                    .foregroundStyle(tag.distinct ? AnyShapeStyle(tag.color) : AnyShapeStyle(.secondary))
            }
            .padding(.horizontal, chip ? 8 : 0)
            .padding(.vertical, chip ? 3 : 0)
            .background(chip ? AnyShapeStyle(tag.color.opacity(0.10)) : AnyShapeStyle(.clear), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.caption)
        .help(tag.personID != nil ? "\(tag.name), recognized by voice — click to change" : "Name this speaker")
        .popover(isPresented: $naming, arrowEdge: .bottom) {
            VoiceNamer(tag: tag)
        }
    }
}

/// Names a voice, for this call or everywhere.
struct VoiceNamer: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let tag: VoiceTag
    @State private var name: String
    @State private var remember: Bool

    init(tag: VoiceTag) {
        self.tag = tag
        _name = State(initialValue: tag.name)
        // Remembering is the default, unless this voice was named for this call only.
        _remember = State(initialValue: tag.personID != nil || tag.name.isEmpty)
    }

    private var linked: Person? { app.people.person(tag.personID) }

    /// Known people, best voice match first, then invitees Minutes doesn't know yet.
    private var suggestions: [(name: String, soundsLike: Bool)] {
        let typed = name.trimmed.lowercased()
        let known = app.people.ranked(for: tag.embedding)
            .filter { $0.person.name.lowercased() != typed }
            .prefix(4)
            .map { ($0.person.name, $0.similarity >= PeopleStore.recognizeAt - 0.1) }
        let knownNames = Set(app.people.people.map { $0.name.lowercased() })
        let invitees = tag.invitees
            .filter { !knownNames.contains($0.lowercased()) && $0.lowercased() != typed }
            .prefix(4)
            .map { ($0, false) }
        return Array(known) + Array(invitees)
    }

    /// What Done will do, in words.
    private var outcome: String {
        let typed = name.trimmed
        if typed.isEmpty {
            return tag.name.isEmpty ? "Type a name, or pick one." : "Goes back to “Speaker \(tag.id)” in this call."
        }
        guard remember else { return "Only in this call." }
        if let existing = app.people.person(named: typed) {
            if existing.id == linked?.id { return "Minutes recognizes \(existing.name) in other calls." }
            return "This is \(existing.name), whom Minutes already knows."
        }
        if let linked { return "Renames \(linked.name) to \(typed) in every call." }
        return "Minutes will recognize this voice in other calls."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who's speaking?").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { save(name) }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(suggestions, id: \.name) { suggestion in
                        HStack(spacing: 6) {
                            Button(suggestion.name) { save(suggestion.name) }
                                .buttonStyle(.link)
                            if suggestion.soundsLike {
                                Text("sounds like them")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Toggle("Recognize this voice in other calls", isOn: $remember)
                .toggleStyle(.checkbox)
            Text(outcome)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Done") { save(name) }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: 260)
        .padding(14)
    }

    private func save(_ value: String) {
        app.nameVoice(tag.id, in: tag.meetingID, to: value, remember: remember)
        dismiss()
    }
}

struct SegmentBubble: View {
    let speaker: Speaker
    let label: String
    let voice: VoiceTag?
    let time: TimeInterval?
    let text: String
    let isVolatile: Bool

    private var isMe: Bool { speaker == .me }

    var body: some View {
        HStack {
            if isMe { Spacer(minLength: 56) }
            VStack(alignment: isMe ? .trailing : .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if let voice {
                        VoiceNameButton(tag: voice, label: label)
                    } else {
                        Text(label).fontWeight(.semibold)
                    }
                    if let time { Text(Fmt.clock(time)).monospacedDigit() }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .italic(isVolatile)
                    .foregroundStyle(isVolatile ? .secondary : .primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(isMe ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if !isMe { Spacer(minLength: 56) }
        }
    }
}

// MARK: - Ask

struct ChatView: View {
    let messages: [ChatMessage]
    let isAnswering: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(messages) { message in
                        if message.role == .user {
                            Text(message.text)
                                .font(.display(20, weight: .semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, message.id == messages.first?.id ? 0 : 26)
                        } else if message.text.isEmpty && isAnswering {
                            ProgressView().controlSize(.small)
                        } else {
                            MarkdownView(text: message.text)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, Reading.margin)
                .padding(.top, 18)
                .padding(.bottom, 40)
                .frame(maxWidth: Reading.width, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: messages.last?.text) {
                proxy.scrollTo("end", anchor: .bottom)
            }
            .overlay {
                if messages.isEmpty {
                    MinCallout(pose: .think, thought: "questionmark", title: "Ask about this meeting",
                               message: "Try “What did we agree on?” or “Draft a follow-up email.”")
                }
            }
        }
    }
}

struct AskBar: View {
    @Binding var question: String
    let isBusy: Bool
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
            TextField("Ask anything about this meeting…", text: $question)
                .textFieldStyle(.plain)
                .onSubmit(onSubmit)
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Button(action: onSubmit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(question.trimmed.isEmpty ? Color.secondary : Color.accentColor)
                .disabled(question.trimmed.isEmpty)
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        .frame(maxWidth: Reading.column)
        .padding(.horizontal, 32)
        .padding(.top, 10)
        .padding(.bottom, 18)
    }
}
