import SwiftUI
import AppKit
import Speech

struct SettingsView: View {
    /// The open page; set before opening Settings to show one (e.g. "integrations").
    static let tabKey = "settingsTab"
    @AppStorage(SettingsView.tabKey) private var tab = SettingsPage.general.rawValue

    private var page: SettingsPage {
        SettingsPage(rawValue: tab) ?? .general
    }

    private var selection: Binding<SettingsPage?> {
        Binding(get: { page }, set: { if let page = $0 { tab = page.rawValue } })
    }

    private var groups: [(title: String, pages: [SettingsPage])] {
        [
            ("App", [.general, .recording, .dictation, .storage]),
            ("Meetings", [.detection, .calendars, .people]),
            ("Intelligence", [.ai, .models]),
            ("Connections", [.agents, .integrations]),
        ]
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.pages) { page in
                            Label(page.title, systemImage: page.symbol)
                                .lineLimit(1)
                                .tag(page)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 230, idealWidth: 240)
            .navigationSplitViewColumnWidth(min: 230, ideal: 240, max: 270)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(page.title)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(width: 900, height: 680)
    }

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .general:
            GeneralSettingsView()
        case .recording:
            GeneralSettingsView(pane: .recording)
        case .dictation:
            DictationSettingsView()
        case .storage:
            GeneralSettingsView(pane: .storage)
        case .detection:
            CallDetectionSettingsView()
        case .calendars:
            CalendarSettingsView()
        case .people:
            PeopleSettingsView()
        case .ai:
            AISettingsView()
        case .models:
            ModelsSettingsView()
        case .agents:
            AgentsSettingsView()
        case .integrations:
            SendSettingsView()
        }
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, recording, dictation, storage
    case detection, calendars, people
    case ai, models
    case agents
    case integrations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .recording: "Recording"
        case .dictation: "Dictation"
        case .storage: "Storage"
        case .detection: "Call Detection"
        case .calendars: "Calendars"
        case .people: "People"
        case .ai: "AI"
        case .models: "Models"
        case .agents: "AI Agents"
        case .integrations: "Send to"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .recording: "waveform"
        case .dictation: "mic"
        case .storage: "externaldrive"
        case .detection: "phone.badge.waveform"
        case .calendars: "calendar"
        case .people: "person.2"
        case .ai: "sparkles"
        case .models: "square.and.arrow.down"
        case .agents: "person.2.wave.2"
        case .integrations: "arrow.up.forward.app"
        }
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    enum Pane {
        case general, recording, storage
    }

    var pane: Pane = .general

    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.userName) private var userName = NSFullUserName()
    @AppStorage(AppSettings.Key.locale) private var localeID = ""
    @AppStorage(AppSettings.Key.speechEngine) private var speechEngine = SpeechEngine.apple.setting
    @AppStorage(AppSettings.Key.separateSpeakers) private var separateSpeakers = true
    @AppStorage(AppSettings.Key.echo) private var echo = true
    @AppStorage(AppSettings.Key.keepAudio) private var keepAudio = true
    @AppStorage(AppSettings.Key.autoEnhance) private var autoEnhance = true
    @AppStorage(AppSettings.Key.useCalendar) private var useCalendar = true
    @AppStorage(AppSettings.Key.notesFormat) private var notesFormat = NotesFileFormat.markdown.rawValue
    @AppStorage(AppSettings.Key.transcriptFormat) private var transcriptFormat = TranscriptFileFormat.markdown.rawValue
    @State private var chosenFolder: URL?
    /// What's in the current folder when another one is chosen.
    @State private var meetingsHere = 0
    @State private var othersHere: [String] = []
    @State private var folderMessage: String?
    @State private var openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    @State private var loginNeedsApproval = LoginItem.needsApproval
    @State private var loginMessage: String?
    @AppStorage(AppSettings.Key.dockIcon) private var dockIcon = DockIconMode.whileOpen.rawValue
    @AppStorage(AppSettings.Key.openWindowAtLaunch) private var openWindowAtLaunch = true

    var body: some View {
        Form {
            switch pane {
            case .general:
                generalSections
            case .recording:
                recordingSections
            case .storage:
                storageSections
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(moveTitle, isPresented: Binding(get: { chosenFolder != nil }, set: { if !$0 { chosenFolder = nil } })) {
            if othersHere.isEmpty {
                Button("Move Meetings") { switchFolder(move: .meetings) }
            } else {
                Button("Move Everything") { switchFolder(move: .everything) }
                Button("Move Meetings Only") { switchFolder(move: .meetings) }
            }
            Button("Don't Move") { switchFolder(move: nil) }
            Button("Cancel", role: .cancel) { chosenFolder = nil }
        } message: {
            Text(moveMessage)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginItem()
        }
        .task {
            refreshLoginItem()
            guard pane == .recording else { return }
            app.models.refreshParakeet()
            app.models.refreshSpeakers()
            await app.models.refreshSpeech()
        }
    }

    @ViewBuilder
    private var generalSections: some View {
        Section {
            TextField("Your name", text: $userName)
        } footer: {
            Text("Used to attribute your lines and your action items in the notes.")
        }
        Section {
            Toggle("Open Minutes at login", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
            if loginNeedsApproval {
                HStack {
                    Text("Allow Minutes in Login Items to finish turning this on.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Login Items…") { LoginItem.openSystemSettings() }
                }
            }
            if let loginMessage {
                Text(loginMessage).font(.caption).foregroundStyle(.orange)
            }
        } footer: {
            Text("Minutes starts when you log in, so call detection and dictation are ready. You can also change this in System Settings › General › Login Items.")
        }
        Section {
            Picker("Show in the Dock", selection: $dockIcon) {
                ForEach(DockIconMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            Toggle("Open the Minutes window when it starts", isOn: $openWindowAtLaunch)
        } header: {
            Text("Menu Bar")
        } footer: {
            Text(dockFooter)
        }
    }

    private var dockFooter: String {
        let start = "Minutes keeps running in the menu bar when you close its window, so call detection and dictation keep working."
        return switch DockIconMode(rawValue: dockIcon) ?? .whileOpen {
        case .whileOpen: start + " Its Dock icon shows only while a Minutes window is open."
        case .always: start + " Its Dock icon stays."
        case .never: start + " It never shows in the Dock or in ⌘-Tab; open it from the menu bar."
        }
    }

    @ViewBuilder
    private var recordingSections: some View {
        Section {
            Picker("Transcribe with", selection: $speechEngine) {
                Text("Apple speech").tag(SpeechEngine.apple.setting)
                ForEach(ParakeetModel.allCases.filter { app.models.isInstalled($0) || speechEngine == $0.rawValue }) { model in
                    Text(model.name).tag(model.rawValue)
                }
            }
            if speechEngine == SpeechEngine.apple.setting {
                Picker("Transcription language", selection: $localeID) {
                    Text("System default").tag("")
                    ForEach(app.models.languages) { language in
                        Text(language.installed ? language.name : "\(language.name) (downloads on first use)")
                            .tag(language.id)
                    }
                }
            } else {
                LabeledContent("Transcription language") {
                    Text(ParakeetModel(rawValue: speechEngine)?.languages ?? "Set by the model")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Transcription")
        } footer: {
            Text("Download more speech models and languages under Models.")
        }
        Section("Audio") {
            Toggle(isOn: $separateSpeakers) {
                Text("Tell speakers apart")
                Text(app.models.speakerDownload.map { "Downloading the speaker model… \(Int($0 * 100))%" }
                     ?? "After each call, labels the other people by voice — Speaker 1, Speaker 2. Click a name in the transcript to rename it.")
            }
            .onChange(of: separateSpeakers) { _, on in
                if on { app.models.downloadSpeakers() }
            }
            Toggle(isOn: $echo) {
                Text("Remove echo from your side")
                Text("When you're on speakers, your mic also hears the call. Minutes leaves those words out of \"Me\" without changing your microphone, so you sound the same on the call.")
            }
            Toggle(isOn: $keepAudio) {
                Text("Keep audio recordings")
                Text("Saves your mic and the call audio alongside each meeting.")
            }
        }
        Section("Notes") {
            Toggle("Write up notes automatically when a meeting ends", isOn: $autoEnhance)
        }
        RecordingLifecycleSettings()
    }

    @ViewBuilder
    private var storageSections: some View {
        Section {
            LabeledContent("Location") {
                HStack(spacing: 8) {
                    Text(displayPath(app.store.rootURL))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .help(app.store.rootURL.path)
                    Button("Change…", action: chooseFolder)
                        .disabled(app.recorder.isBusy || app.fileUpdate != nil)
                }
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.open(app.store.rootURL) }
                if !app.store.isDefaultFolder {
                    Button("Use Minutes' Own Folder") { propose(MeetingStore.defaultRoot) }
                        .disabled(app.recorder.isBusy || app.fileUpdate != nil)
                }
            }
            if let status = app.fileUpdate {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                }
            }
            if let problem = app.store.folderProblem ?? folderMessage {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Meetings folder")
        } footer: {
            Text("Each meeting has its own folder here, with meeting.json and any audio. On cloud storage or when macOS Trash is unavailable, deleted meetings go to Recently Deleted here. To restore one, move its folder back and reopen Minutes.")
        }
        Section {
            Picker("Save notes as", selection: $notesFormat) {
                ForEach(NotesFileFormat.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: notesFormat) { app.rewriteMeetingFiles() }
            Picker("Save transcript as", selection: $transcriptFormat) {
                ForEach(TranscriptFileFormat.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: transcriptFormat) { app.rewriteMeetingFiles() }
        } header: {
            Text("Readable copies")
        } footer: {
            Text("Notes and transcript copies are named by date and title, and update whenever the meeting changes.")
        }
    }
}

extension GeneralSettingsView {
    private var moveTitle: String {
        let name = chosenFolder?.lastPathComponent ?? ""
        return othersHere.isEmpty ? "Move your meetings to “\(name)”?" : "Move everything to “\(name)”?"
    }

    private var moveMessage: String {
        guard let chosenFolder else { return "" }
        let current = app.store.rootURL.lastPathComponent
        let there = MeetingStore.meetingFolders(in: chosenFolder).count
        var text = "“\(current)” has \(meetingsHere) meeting\(meetingsHere == 1 ? "" : "s")"
        if othersHere.isEmpty {
            text += ". Moving takes them and their recordings with you."
        } else {
            let names = othersHere.prefix(3).map { "“\($0)”" }.joined(separator: ", ")
            let more = othersHere.count > 3 ? " and \(othersHere.count - 3) more" : ""
            text += " and \(othersHere.count) other item\(othersHere.count == 1 ? "" : "s") (\(names)\(more)). Move Everything takes all of it; Move Meetings Only leaves the other items where they are."
        }
        text += " If you don't move anything, it stays in the current folder and Minutes shows what's in the new one."
        if there > 0 { text += " The new folder already has \(there) meeting\(there == 1 ? "" : "s"); they'll show up too." }
        return text
    }

    private func setOpenAtLogin(_ on: Bool) {
        loginMessage = LoginItem.set(on)
        refreshLoginItem()
    }

    /// Login Items can change in System Settings while this is open.
    private func refreshLoginItem() {
        openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
        loginNeedsApproval = LoginItem.needsApproval
    }

    /// Asks what to bring along, unless the current folder is empty.
    private func propose(_ url: URL) {
        let root = app.store.rootURL
        guard url.standardizedFileURL != root.standardizedFileURL else { return }
        meetingsHere = MeetingStore.meetingFolders(in: root).count
        othersHere = MeetingStore.otherItems(in: root).map(\.lastPathComponent)
        chosenFolder = url
        if meetingsHere == 0 && othersHere.isEmpty { switchFolder(move: nil) }
    }

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose where Minutes keeps your meetings"
        panel.directoryURL = app.store.rootURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        propose(url)
    }

    private func switchFolder(move: MeetingStore.FolderContents?) {
        guard let url = chosenFolder else { return }
        chosenFolder = nil
        Task { folderMessage = await app.changeMeetingsFolder(to: url, move: move) }
    }
}

// MARK: - AI

struct AISettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.provider) private var provider = AppSettings.defaultProvider
    @AppStorage(AppSettings.Key.anthropicModel) private var anthropicModel = AppSettings.defaultAnthropicModel
    @AppStorage(AppSettings.Key.ollamaModel) private var ollamaModel = ""
    @AppStorage(AppSettings.Key.mlxModel) private var mlxModel = ""
    @AppStorage(AppSettings.Key.keepModelLoaded) private var keepModelLoaded = false
    @AppStorage(AppSettings.Key.ollamaBaseURL) private var ollamaURL = AppSettings.defaultOllamaURL
    @AppStorage(AppSettings.Key.openAIBaseURL) private var baseURL = AppSettings.defaultOpenAIURL
    @AppStorage(AppSettings.Key.openAIModel) private var openAIModel = ""
    @AppStorage(AppSettings.Key.localContext) private var localContext = AppSettings.defaultLocalContext
    @State private var anthropicKey = Keychain.get(Keychain.anthropic) ?? ""
    @State private var openAIKey = Keychain.get(Keychain.openAI) ?? ""
    @State private var testResult: String?
    @State private var testing = false

    private var kind: LLMClient.Provider { LLMClient.Provider(rawValue: provider) ?? .apple }

    var body: some View {
        Form {
            Section {
                Picker("Write notes with", selection: $provider) {
                    ForEach(LLMClient.Provider.allCases, id: \.rawValue) { p in
                        Text(p.title).tag(p.rawValue)
                    }
                }
            } footer: {
                Text(footer)
            }

            switch kind {
            case .apple:
                Section("Apple Intelligence") {
                    StatusLine(status: AppleModels.onDeviceStatus())
                }
            case .applePCC:
                Section("Private Cloud Compute") {
                    StatusLine(status: AppleModels.privateCloudStatus())
                }
            case .mlx:
                Section("Downloaded model") {
                    if app.models.mlxInstalled.isEmpty {
                        Text("No models downloaded yet — get one under Models.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Model", selection: $mlxModel) {
                            if mlxModel.isEmpty { Text("Choose…").tag("") }
                            ForEach(app.models.mlxInstalled) { m in
                                Text("\(LocalLLM.displayName(m.id)) · \(Fmt.bytes(m.bytes))").tag(m.id)
                            }
                        }
                    }
                    Toggle(isOn: $keepModelLoaded) {
                        Text("Keep it loaded")
                        Text(keepLoadedDetail)
                    }
                    TextField("Context window (tokens)", value: $localContext, format: .number)
                }
                .task { app.models.refreshMLX() }
            case .anthropic:
                Section("Anthropic") {
                    SecureField("API key", text: $anthropicKey)
                        .onChange(of: anthropicKey) { Keychain.set(anthropicKey, for: Keychain.anthropic) }
                    TextField("Model", text: $anthropicModel)
                    Link("Get an API key from the Claude Console", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                }
            case .ollama:
                Section("Ollama model") {
                    if app.models.localModels.isEmpty {
                        Text(app.models.ollamaRunning == false
                             ? "Ollama isn't running. Open it, then download a model under Models."
                             : "No models downloaded yet — get one under Models.")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Model", selection: $ollamaModel) {
                            if ollamaModel.isEmpty { Text("Choose…").tag("") }
                            ForEach(app.models.localModels) { m in
                                Text("\(m.name) · \(Fmt.bytes(m.size))").tag(m.name)
                            }
                        }
                    }
                    TextField("Ollama address", text: $ollamaURL)
                    TextField("Context window (tokens)", value: $localContext, format: .number)
                }
                .task { await app.models.refreshOllama() }
            case .openai:
                Section("Server") {
                    TextField("Base URL", text: $baseURL)
                    TextField("Model", text: $openAIModel)
                    SecureField("API key (optional)", text: $openAIKey)
                        .onChange(of: openAIKey) { Keychain.set(openAIKey, for: Keychain.openAI) }
                    TextField("Context window (tokens)", value: $localContext, format: .number)
                }
            }

            Section {
                HStack(spacing: 10) {
                    Button("Test", action: test)
                        .disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult {
                        Text(testResult)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var keepLoadedDetail: String {
        let size = app.models.mlxInstalled.first { $0.id == mlxModel }.map { " (about \(Fmt.bytes($0.bytes)))" } ?? ""
        return "Notes and dictation start instantly, but the model uses its memory\(size) all the time. Off: it's unloaded after a few idle minutes."
    }

    private var footer: String {
        switch kind {
        case .apple:
            return "Apple's on-device model. Nothing leaves your Mac and there's no API key. Its context window is small, so long meetings are read in parts first."
        case .applePCC:
            return "Apple's larger server model. Requests are processed on Apple silicon in Apple's Private Cloud Compute and aren't stored."
        case .mlx:
            return "Runs an open model you've downloaded, on this Mac with MLX. Nothing leaves your Mac. Bigger context windows use more memory."
        case .anthropic:
            return "Audio and transcription stay on your Mac. The transcript and your notes go to Anthropic's API only when notes are written or you ask a question."
        case .ollama:
            return "Runs a model you've downloaded on this Mac through Ollama. Nothing leaves your Mac."
        case .openai:
            return "Works with LM Studio, OpenAI, or any server that speaks the OpenAI chat API."
        }
    }

    private func test() {
        testing = true
        testResult = nil
        Task { @MainActor in
            defer { testing = false }
            do {
                let client = try LLMClient(settings: .current)
                let reply = try await client.complete(system: "Reply with exactly the word: Connected", user: "Test", maxTokens: 20)
                testResult = "✓ \(reply.trimmed.isEmpty ? "Connected" : reply.trimmed)"
            } catch {
                testResult = "✗ \(error.localizedDescription)"
            }
        }
    }
}

struct StatusLine: View {
    let status: (available: Bool, message: String)

    var body: some View {
        Label(status.message, systemImage: status.available ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(status.available ? Color.green : Color.orange)
    }
}

// MARK: - People

/// Everyone Minutes recognizes by voice. Renaming someone here renames them
/// in every call.
struct PeopleSettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.recognizePeople) private var recognize = true
    @AppStorage(AppSettings.Key.separateSpeakers) private var separateSpeakers = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $recognize) {
                    Text("Recognize people you've named")
                    Text("When someone you've named speaks in a new call, Minutes labels them for you.")
                }
                .disabled(!separateSpeakers)
            } footer: {
                if !separateSpeakers {
                    Text("Turn on “Tell speakers apart” under Recording to use this.")
                }
            }
            Section {
                if app.people.people.isEmpty {
                    Text("No one yet. Click a speaker's name in a transcript, name them and keep “Recognize this voice in other calls” ticked — they'll show up here.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(app.people.people.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { person in
                        PersonRow(person: person, calls: app.store.meetingCount(for: person.id))
                    }
                }
            } header: {
                Text("People")
            } footer: {
                Text("A name changed here changes in every call. Forgetting someone deletes their voiceprint; calls you've had keep their name.")
            }
        }
        .formStyle(.grouped)
    }
}

struct PersonRow: View {
    @Environment(AppModel.self) private var app
    let person: Person
    let calls: Int
    @State private var draft: String
    @State private var confirmForget = false
    @FocusState private var editing: Bool

    init(person: Person, calls: Int) {
        self.person = person
        self.calls = calls
        _draft = State(initialValue: person.name)
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($editing)
                    .onSubmit(commit)
                    .onChange(of: editing) { _, focused in if !focused { commit() } }
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) { confirmForget = true } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Forget \(person.name)")
            .confirmationDialog("Forget \(person.name)?", isPresented: $confirmForget) {
                Button("Forget", role: .destructive) { app.forgetPerson(person.id) }
            } message: {
                Text("Minutes won't recognize their voice any more. Calls you've had keep the name.")
            }
        }
        .onChange(of: person.name) { _, name in draft = name }
    }

    private var detail: String {
        let callText = calls == 1 ? "In 1 call" : "In \(calls) calls"
        let voice = person.voiceprints.isEmpty ? "no voiceprint yet" : "recognized by voice"
        return "\(callText) · \(voice)"
    }

    private func commit() {
        let name = draft.trimmed
        if name.isEmpty {
            draft = person.name
        } else if name != person.name {
            app.renamePerson(person.id, to: name)
        }
    }
}

// MARK: - Models

struct ModelsSettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.provider) private var provider = AppSettings.defaultProvider
    @AppStorage(AppSettings.Key.ollamaModel) private var ollamaModel = ""
    @AppStorage(AppSettings.Key.mlxModel) private var mlxModel = ""
    @AppStorage(AppSettings.Key.locale) private var localeID = ""
    @AppStorage(AppSettings.Key.speechEngine) private var speechEngine = SpeechEngine.apple.setting
    @AppStorage(AppSettings.Key.separateSpeakers) private var separateSpeakers = true
    @State private var customModel = ""
    @State private var customMLX = ""
    @State private var showPopularMLX = false
    @State private var showPopularSpeech = false

    private var models: ModelManager { app.models }

    var body: some View {
        Form {
            appleSection
            mlxSection
            localSection
            engineSection
            speechSection
        }
        .formStyle(.grouped)
        .task {
            models.refreshMLX()
            models.refreshParakeet()
            models.refreshSpeakers()
            Task { await models.loadSpeechPopularity() }
            await models.refreshOllama()
            await models.refreshSpeech()
        }
    }

    // MLX

    private var mlxSection: some View {
        Section {
            ForEach(models.mlxInstalled) { model in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LocalLLM.displayName(model.id))
                        Text("Downloaded · \(Fmt.bytes(model.bytes))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    useButton(active: provider == LLMClient.Provider.mlx.rawValue && mlxModel == model.id, enabled: true) {
                        mlxModel = model.id
                        provider = LLMClient.Provider.mlx.rawValue
                    }
                    Button(role: .destructive) {
                        Task { await models.removeMLX(model.id) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete this model from your Mac")
                }
            }

            ForEach(models.mlxDownloads.keys.sorted(), id: \.self) { id in
                DownloadRow(title: LocalLLM.displayName(id), fraction: models.mlxDownloads[id]) {
                    models.cancelMLX(id)
                }
            }

            let installed = Set(models.mlxInstalled.map(\.id))
            ForEach(LocalLLM.catalog.filter { !installed.contains($0.id) && models.mlxDownloads[$0.id] == nil }) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                        Text("\(entry.detail) · about \(Fmt.bytes(entry.bytes))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Download") { models.downloadMLX(entry.id) }
                }
            }

            DisclosureGroup(isExpanded: $showPopularMLX) {
                popularMLXList
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top 10 on Hugging Face")
                    Text("The most downloaded MLX models this month that fit this Mac's memory.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: showPopularMLX) { _, open in
                if open, models.popularMLX.isEmpty { Task { await models.loadPopularMLX() } }
            }

            HStack {
                TextField("Any MLX model on Hugging Face, e.g. mlx-community/Qwen3-8B-4bit", text: $customMLX)
                    .onSubmit(downloadCustomMLX)
                Button("Download", action: downloadCustomMLX)
                    .disabled(customMLX.trimmed.isEmpty)
            }

            if let error = models.mlxError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Notes — downloaded models")
        } footer: {
            HStack(spacing: 4) {
                Text("Open models that run privately on your Mac. Nothing else to install.")
                Link("Browse MLX models", destination: URL(string: "https://huggingface.co/mlx-community")!)
            }
        }
    }

    @ViewBuilder
    private var popularMLXList: some View {
        if models.loadingPopularMLX {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking Hugging Face…").foregroundStyle(.secondary)
            }
        } else if let error = models.popularMLXError {
            HStack {
                Text(error).font(.caption).foregroundStyle(.red)
                Spacer()
                Button("Try Again") { Task { await models.loadPopularMLX() } }
            }
        } else {
            let installed = Set(models.mlxInstalled.map(\.id))
            ForEach(models.popularMLX) { model in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.name)
                        Text("\(HubCatalog.count(model.downloads)) downloads this month · \(Fmt.bytes(model.bytes))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if installed.contains(model.id) {
                        Label("Downloaded", systemImage: "checkmark.circle")
                            .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                    } else if models.mlxDownloads[model.id] != nil {
                        Text("Downloading…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Download") { models.downloadMLX(model.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func speechRow(_ model: ParakeetModel) -> some View {
        if let fraction = models.parakeetDownloads[model] {
            DownloadRow(title: model.name, fraction: fraction) { models.cancelParakeet(model) }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name)
                    Text(speechDetail(model)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if models.isInstalled(model) {
                    useButton(active: speechEngine == model.rawValue, enabled: true) {
                        speechEngine = model.rawValue
                    }
                    Button(role: .destructive) {
                        Task { await models.removeParakeet(model) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete this model from your Mac")
                } else {
                    Button("Download") { models.downloadParakeet(model) }
                }
            }
        }
    }

    private func speechDetail(_ model: ParakeetModel) -> String {
        var parts = [model.detail]
        if let size = models.parakeetSizes[model] {
            parts.append("Downloaded · \(Fmt.bytes(size))")
        } else {
            if let count = models.speechPopularity[model], count > 0 { parts.append("\(HubCatalog.count(count)) downloads") }
            parts.append("about \(Fmt.bytes(model.bytes))")
        }
        return parts.joined(separator: " · ")
    }

    private func downloadCustomMLX() {
        models.downloadMLX(customMLX)
        customMLX = ""
    }

    // Transcription engines

    private var engineSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple speech")
                    Text("Built into macOS. Many languages; pick yours under Recording.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                useButton(active: speechEngine == SpeechEngine.apple.setting, enabled: true) {
                    speechEngine = SpeechEngine.apple.setting
                }
            }
            // Downloaded and downloading models stay in view; the rest are
            // under the Hugging Face list.
            ForEach(models.rankedSpeechModels.filter { models.isInstalled($0) || models.parakeetDownloads[$0] != nil }) { model in
                speechRow(model)
            }
            DisclosureGroup(isExpanded: $showPopularSpeech) {
                ForEach(models.rankedSpeechModels.filter { !models.isInstalled($0) && models.parakeetDownloads[$0] == nil }) { model in
                    speechRow(model)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top 10 on Hugging Face")
                    Text("Open speech models that run on this Mac, most downloaded first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let fraction = models.speakerDownload {
                DownloadRow(title: "Speaker model", fraction: fraction) { models.cancelSpeakers() }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Speaker model")
                        Text(models.speakerModelSize.map { "Tells people apart by voice after each call · Downloaded · \(Fmt.bytes($0))" }
                             ?? "Tells people apart by voice after each call · about \(Fmt.bytes(SpeakerSeparation.bytes))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if models.speakerModelSize != nil {
                        if separateSpeakers {
                            Label("In use", systemImage: "checkmark.circle.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else {
                            Button("Use") { separateSpeakers = true }
                        }
                        Button(role: .destructive) { models.removeSpeakers() } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Delete the speaker model and stop telling speakers apart")
                    } else {
                        Button("Download") {
                            separateSpeakers = true
                            models.downloadSpeakers()
                        }
                    }
                }
            }
            if let error = models.parakeetError ?? models.speakerError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Speech — transcription models")
        } footer: {
            Text("Parakeet models are open speech models from NVIDIA that run on your Mac's Neural Engine. They apply to new recordings and imported files. The speaker model (pyannote) works with either engine.")
        }
    }

    // Apple

    private var appleSection: some View {
        Section {
            appleRow("Apple Intelligence (on-device)", status: AppleModels.onDeviceStatus(), tag: LLMClient.Provider.apple.rawValue)
            appleRow("Apple Private Cloud Compute", status: AppleModels.privateCloudStatus(), tag: LLMClient.Provider.applePCC.rawValue)
        } header: {
            Text("Notes — Apple models")
        } footer: {
            Text("Built into macOS, so there's nothing to download here. macOS keeps the on-device model up to date.")
        }
    }

    private func appleRow(_ title: String, status: (available: Bool, message: String), tag: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(status.message)
                    .font(.caption)
                    .foregroundStyle(status.available ? Color.secondary : Color.orange)
            }
            Spacer()
            useButton(active: provider == tag, enabled: status.available) { provider = tag }
        }
    }

    // Ollama

    private var localSection: some View {
        Section {
            if models.ollamaRunning == false {
                HStack {
                    Label("Ollama isn't running", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Ollama") { models.openOllama() }
                    Button("Retry") { Task { await models.refreshOllama() } }
                }
            }

            ForEach(models.localModels) { model in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.name)
                        Text("Downloaded · \(Fmt.bytes(model.size))").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    useButton(active: provider == LLMClient.Provider.ollama.rawValue && ollamaModel == model.name, enabled: true) {
                        ollamaModel = model.name
                        provider = LLMClient.Provider.ollama.rawValue
                    }
                    Button(role: .destructive) {
                        Task { await models.deleteLocal(model.name) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete this model from your Mac")
                }
            }

            ForEach(models.pulls.keys.sorted(), id: \.self) { name in
                if let progress = models.pulls[name] {
                    DownloadRow(title: name, fraction: progress.fraction, status: progress.status) {
                        models.cancelPull(name)
                    }
                }
            }

            let installed = Set(models.localModels.map(\.name))
            ForEach(ModelManager.suggestions.filter { !installed.contains($0.name) && models.pulls[$0.name] == nil }) { suggestion in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.name)
                        Text(suggestion.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Download") { models.startPull(suggestion.name) }
                        .disabled(models.ollamaRunning != true)
                }
            }

            HStack {
                TextField("Any other model, e.g. mistral-small3.2", text: $customModel)
                    .onSubmit(downloadCustom)
                Button("Download", action: downloadCustom)
                    .disabled(customModel.trimmed.isEmpty || models.ollamaRunning != true)
            }

            if let error = models.ollamaError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Notes — Ollama")
        } footer: {
            HStack(spacing: 4) {
                Text("If you already use Ollama, its models run privately on your Mac too.")
                Link("Browse the library", destination: URL(string: "https://ollama.com/library")!)
            }
        }
    }

    private func downloadCustom() {
        models.startPull(customModel)
        customModel = ""
    }

    // Speech

    private var speechSection: some View {
        Section {
            ForEach(models.languages) { language in
                HStack {
                    Text(language.name)
                    if localeID == language.id {
                        Text("Recording language")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }
                    Spacer()
                    if let progress = models.speechDownloads[language.id] {
                        ProgressView(value: progress).frame(width: 120)
                    } else if language.installed {
                        Label("Installed", systemImage: "checkmark.circle.fill")
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                            .foregroundStyle(.green)
                        if language.reserved {
                            Button("Remove") { Task { await models.removeSpeech(language.id) } }
                                .buttonStyle(.borderless)
                                .font(.caption)
                        }
                    } else {
                        Button("Download") { Task { await models.downloadSpeech(language.id) } }
                    }
                }
            }
            if let error = models.speechError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Speech — Apple languages")
        } footer: {
            Text("Your language downloads automatically the first time you record; get others here, then pick one under Recording.")
        }
    }

    @ViewBuilder
    private func useButton(active: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        if active {
            Label("In use", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            Button("Use", action: action)
                .disabled(!enabled)
        }
    }
}

/// A download in progress, with a bar and a Cancel button.
struct DownloadRow: View {
    let title: String
    let fraction: Double?
    var status = "Downloading…"
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("Cancel", action: cancel)
                    .buttonStyle(.borderless)
            }
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
        }
    }

    private var label: String {
        guard let fraction else { return status }
        return fraction >= 0.99 ? "Finishing…" : "\(status) \(Int(fraction * 100))%"
    }
}
