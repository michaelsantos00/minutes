import SwiftUI
import AppKit

// MARK: - Settings › Integrations

/// Two halves: places to send meetings to, and AI agents that read them (MCP).
struct IntegrationsSettingsView: View {
    static let paneKey = "integrationsPane"
    @AppStorage(IntegrationsSettingsView.paneKey) private var pane = "send"

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $pane) {
                Text("Send to").tag("send")
                Text("AI Agents").tag("agents")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 280)
            .padding(.top, 14)
            if pane == "agents" {
                AgentsSettingsView()
            } else {
                SendSettingsView()
            }
        }
    }
}

struct SendSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selectedID: UUID?
    @State private var secret = ""
    /// Whose header value `secret` holds, so switching integrations never
    /// saves one integration's value under another.
    @State private var secretOwner: UUID?
    @State private var shortcuts: [String] = []
    @State private var testResult: IntegrationRunner.Outcome?
    /// Integrations with a test running; a result only shows for its own.
    @State private var testingIDs: Set<UUID> = []
    @State private var confirmRemove = false

    private var store: IntegrationStore { app.integrations }
    private var selected: Integration? { selectedID.flatMap { store[$0] } }

    var body: some View {
        Form {
            Section {
                if store.items.isEmpty {
                    Text("No integrations yet. Add a webhook, a Shortcut or a command, then send meetings to it from a meeting's Share menu.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.items) { item in
                    IntegrationRow(item: item, selected: item.id == selectedID) { select(item.id) }
                }
                Menu {
                    ForEach(Integration.Kind.allCases) { kind in
                        Button {
                            select(store.add(kind).id)
                        } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                    }
                } label: {
                    Label("Add Integration", systemImage: "plus")
                }
                .fixedSize()
            } header: {
                Text("Send meetings to")
            } footer: {
                Text("A meeting goes out only when you send it (Share › Send to), or after each meeting for an integration you set to do that. Webhooks reach Zapier, n8n, Make or an agent's endpoint; a Shortcut or command can hand it to ChatGPT, Claude, Grok or a script on this Mac.")
            }

            if let item = selected {
                editor(for: binding(item.id), item: item)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if selectedID == nil { selectedID = store.items.first?.id }
            loadSecret()
        }
        .task { shortcuts = await IntegrationRunner.shortcutNames() }
        .confirmationDialog("Remove “\(selected?.displayName ?? "")”?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                guard let id = selectedID else { return }
                store.remove(id)
                select(store.items.first?.id)
            }
        } message: {
            Text("Meetings already sent keep their record of it.")
        }
    }

    private func select(_ id: UUID?) {
        selectedID = id
        testResult = nil
        loadSecret()
    }

    private func loadSecret() {
        secretOwner = selected?.id
        secret = selected?.secret ?? ""
    }

    private func binding(_ id: UUID) -> Binding<Integration> {
        Binding(get: { store[id] ?? Integration(id: id) }, set: { store.update($0) })
    }

    // MARK: Editor

    @ViewBuilder
    private func editor(for item: Binding<Integration>, item current: Integration) -> some View {
        Section(current.kind.title) {
            TextField("Name", text: item.name, prompt: Text(current.displayName))
            switch current.kind {
            case .webhook:
                TextField("URL", text: item.url, prompt: Text("https://hooks.zapier.com/…"))
                if !current.url.trimmed.isEmpty, let problem = urlProblem(current.url) {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                TextField("Header", text: item.headerName, prompt: Text("Authorization (optional)"))
                if !current.headerName.trimmed.isEmpty {
                    SecureField("Header value", text: $secret)
                        .onChange(of: secret) {
                            guard secretOwner == current.id, secret != current.secret else { return }
                            Keychain.set(secret, for: current.secretAccount)
                        }
                }
            case .shortcut:
                if shortcuts.isEmpty {
                    TextField("Shortcut", text: item.shortcut, prompt: Text("Name of the shortcut"))
                } else {
                    Picker("Shortcut", selection: item.shortcut) {
                        if current.shortcut.isEmpty { Text("Choose…").tag("") }
                        if !current.shortcut.isEmpty && !shortcuts.contains(current.shortcut) {
                            Text("\(current.shortcut) (not found)").tag(current.shortcut)
                        }
                        ForEach(shortcuts, id: \.self) { Text($0).tag($0) }
                    }
                }
                formatPicker(item)
            case .command:
                TextField("Command", text: item.command, prompt: Text("claude -p \"Draft a follow-up email\""), axis: .vertical)
                    .font(.body.monospaced())
                    .lineLimit(1...4)
                formatPicker(item)
            }
        }

        Section {
            Toggle("Notes", isOn: item.content.notes)
            Toggle("Action items", isOn: item.content.actionItems)
            Toggle("Transcript", isOn: item.content.transcript)
            Toggle("My notes", isOn: item.content.myNotes)
            TextField("Ask it to", text: item.instructions,
                      prompt: Text("Optional, for an AI: “Draft a follow-up email to everyone”"), axis: .vertical)
                .lineLimit(1...3)
        } header: {
            Text("What to send")
        } footer: {
            Text(contentFooter(current))
        }

        Section {
            Toggle(isOn: item.automatic) {
                Text("Send after each meeting")
                Text("When a recording ends, once its notes are written. Meetings marked “Keep Private” (in the Share menu) are skipped.")
            }
        }

        Section {
            HStack(spacing: 10) {
                Button("Send Test", action: test)
                    .disabled(testingIDs.contains(current.id) || !current.isReady)
                Button("Copy Example") { copyExample(current) }
                    .help("Copies what a meeting looks like when it's sent, with made-up content")
                if testingIDs.contains(current.id) { ProgressView().controlSize(.small) }
                Spacer()
                Button("Remove…", role: .destructive) { confirmRemove = true }
            }
            if let testResult {
                SendOutcomeView(ok: testResult.ok, detail: testResult.detail)
            }
        }
    }

    private func formatPicker(_ item: Binding<Integration>) -> some View {
        Picker("Send as", selection: item.format) {
            ForEach(Integration.Format.allCases) { Text($0.title).tag($0) }
        }
    }

    private func urlProblem(_ url: String) -> String? {
        do {
            _ = try IntegrationRunner.webhookURL(url)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func contentFooter(_ item: Integration) -> String {
        switch item.kind {
        case .webhook:
            return "Sent as a JSON POST: the meeting's title, times, attendees and speakers, the parts above, and all of it as Markdown. Use Copy Example to see it."
        case .shortcut:
            return "The Shortcut gets the meeting as its input (a file), so it can pass it to ChatGPT, Claude, Notes or anything else in Shortcuts. What it returns is kept with the meeting."
        case .command:
            return "Runs in zsh as a login shell, in the meeting's folder. The meeting comes in on stdin and in $MINUTES_PAYLOAD_FILE; also $MINUTES_MEETING_ID, $MINUTES_MEETING_TITLE, $MINUTES_MEETING_FOLDER and $MINUTES_TRIGGER. What it prints is kept with the meeting."
        }
    }

    private func copyExample(_ item: Integration) {
        let m = MeetingPayload.sample
        let text: String
        if item.sendsJSON {
            text = (try? MeetingPayload.json(m, content: item.content, instructions: item.instructions, trigger: .test))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
        } else {
            text = MeetingPayload.markdown(m, content: item.content, instructions: item.instructions)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func test() {
        guard let item = selected else { return }
        testingIDs.insert(item.id)
        testResult = nil
        Task {
            var content = item.content
            if !MeetingPayload.hasContent(MeetingPayload.sample, content) { content.notes = true }
            let outcome = await IntegrationRunner.send(MeetingPayload.sample, folder: nil, via: item,
                                                       content: content, trigger: .test)
            // Another integration may be selected by now.
            if selectedID == item.id { testResult = outcome }
            testingIDs.remove(item.id)
        }
    }
}

private struct IntegrationRow: View {
    let item: Integration
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Image(systemName: item.kind.symbol)
                    .frame(width: 20)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName).fontWeight(selected ? .semibold : .regular)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if item.automatic {
                    Text("After each meeting")
                        .font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var subtitle: String {
        if !item.isReady { return "\(item.kind.title) · not set up yet" }
        switch item.kind {
        case .webhook: return "Webhook · \(URL(string: item.url.trimmed)?.host() ?? "")"
        case .shortcut: return "Shortcut · \(item.shortcut)"
        case .command: return "Command · \(item.command.trimmed.prefix(40))"
        }
    }
}

struct SendOutcomeView: View {
    let ok: Bool
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(ok ? "Sent" : "Not sent", systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            if !detail.isEmpty {
                ScrollView {
                    Text(detail)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                if ok {
                    Button("Copy Reply") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(detail, forType: .string)
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - Send sheet

/// Share › Send to › an integration: what goes, a preview of it, and the result.
struct SendMeetingSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let meetingID: UUID
    let integrationID: UUID
    /// A meeting that isn't in the store, for drawing the sheet in a self-test.
    var previewMeeting: Meeting?

    @State private var content = Integration.Content()
    @State private var instructions = ""
    @State private var showPreview = false
    @State private var result: SendRecord?
    @State private var loaded = false

    private var meeting: Meeting { previewMeeting ?? app.store[meetingID] ?? Meeting(id: meetingID) }
    private var integration: Integration { app.integrations[integrationID] ?? Integration(id: integrationID) }
    private var sending: Bool { app.isSending(meetingID, via: integrationID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: integration.kind.symbol)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send “\(meeting.displayTitle)” to \(integration.displayName)")
                        .font(.headline)
                    Text(destination).font(.caption).foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    part("Notes", $content.notes, available: !(meeting.enhancedNotes?.trimmed.isEmpty ?? true))
                    part("Action items", $content.actionItems,
                         available: !MeetingPayload.actionItems(in: meeting.enhancedNotes ?? "").isEmpty)
                    part(meeting.duration > 0 ? "Transcript (\(Fmt.duration(meeting.duration)))" : "Transcript",
                         $content.transcript, available: !meeting.transcript.isEmpty)
                    part("My notes", $content.myNotes, available: !meeting.notes.trimmed.isEmpty)
                    TextField("Ask it to (optional)", text: $instructions, axis: .vertical)
                        .lineLimit(1...3)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            DisclosureGroup("Preview", isExpanded: $showPreview) {
                ScrollView {
                    Text(preview)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 220)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            }

            if let result {
                SendOutcomeView(ok: result.ok, detail: result.detail)
            } else if let last = meeting.sends.last(where: { $0.integrationID == integrationID }) {
                Text("Sent before: \(last.date.formatted(date: .abbreviated, time: .shortened))\(last.automatic ? " (automatically)" : "")\(last.ok ? "" : " — didn't go through")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if sending {
                    ProgressView().controlSize(.small)
                    Text(integration.kind == .webhook ? "Sending…" : "Running…").foregroundStyle(.secondary)
                }
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(result == nil ? "Send" : "Send Again", action: send)
                    .keyboardShortcut(.defaultAction)
                    .disabled(sending || !hasContent || !integration.isReady)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            // Parts the meeting doesn't have yet start off (their toggles
            // are disabled, so they couldn't be turned off otherwise).
            var start = integration.content
            start.notes = start.notes && !(meeting.enhancedNotes?.trimmed.isEmpty ?? true)
            start.actionItems = start.actionItems && !MeetingPayload.actionItems(in: meeting.enhancedNotes ?? "").isEmpty
            start.transcript = start.transcript && !meeting.transcript.isEmpty
            start.myNotes = start.myNotes && !meeting.notes.trimmed.isEmpty
            content = start
            instructions = integration.instructions
        }
    }

    private func part(_ title: String, _ on: Binding<Bool>, available: Bool) -> some View {
        Toggle(available ? title : "\(title) — none yet", isOn: on)
            .disabled(!available)
    }

    private var hasContent: Bool { MeetingPayload.hasContent(meeting, content) }

    private var destination: String {
        switch integration.kind {
        case .webhook:
            let host = URL(string: integration.url.trimmed)?.host() ?? "the webhook"
            return IntegrationRunner.isLocal(host) ? "Posts to \(host), on your Mac or network" : "Posts to \(host), over the internet"
        case .shortcut:
            return "Runs the Shortcut “\(integration.shortcut)” on this Mac"
        case .command:
            return "Runs a command on this Mac: \(integration.command.trimmed.prefix(60))"
        }
    }

    private var preview: String {
        guard hasContent else { return "Nothing chosen to send." }
        let text = integration.sendsJSON
            ? (try? MeetingPayload.json(meeting, content: content, instructions: instructions, trigger: .manual))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            : MeetingPayload.markdown(meeting, content: content, instructions: instructions)
        let limit = 30_000
        return text.count > limit ? String(text.prefix(limit)) + "\n\n… and \(text.count - limit) more characters" : text
    }

    private func send() {
        result = nil
        Task {
            result = await app.send(meetingID, via: integrationID, content: content, instructions: instructions)
        }
    }
}


// MARK: - Settings › Integrations › AI Agents

/// Unified icon for an AI app or agent: uses the real macOS app icon when
/// installed, falling back to a tinted SF Symbol badge.
struct AgentIconView: View {
    let appIcon: NSImage?
    let symbol: String
    let tint: Color
    var size: CGFloat = 26

    var body: some View {
        if let appIcon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: size, height: size)
        }
    }
}

/// Settings › Integrations › AI Agents: one clear switch, one unified list of
/// connected & installed apps (local and cloud together), and a compact activity
/// log sheet. Cloud relay details stay hidden until a cloud agent is connected.
struct AgentsSettingsView: View {
    /// Snapshot for rendering realistic states in self-tests without touching
    /// UserDefaults, Keychain or the real ledger.
    struct PreviewState {
        var access: Bool
        var transcripts: Bool = true
        var connectedLocal: Set<AgentSetup.Client> = []
        var installedLocal: Set<AgentSetup.Client> = []
        var installedWebApps: Set<WebAgent> = []
        var relayOn: Bool = false
        var relayState: AgentRelay.State = .off
        var relayAddress: URL? = nil
        var relayConnectors: [RelayConnector] = []
        var ledger: AgentLedger = AgentLedger()
        var ledgerUnreadable: Bool = false
    }

    private enum SheetTarget: Identifiable {
        case catalog
        case direct(ConnectableAgent)

        var id: String {
            switch self {
            case .catalog: return "catalog"
            case .direct(let agent): return "direct-\(agent.id)"
            }
        }
    }

    private struct ConnectedItem: Identifiable {
        enum Source {
            case local(AgentSetup.Client)
            case relay(RelayConnector, WebAgent)
            case ledgerOnly(String)
        }

        let id: String
        let title: String
        let appIcon: NSImage?
        let symbol: String
        let tint: Color
        let isCloud: Bool
        let requests: Int
        let lastSeen: Date?
        let blocked: Bool
        let ledgerKeys: [String]
        let source: Source
    }

    @Environment(AppModel.self) private var app
    @AppStorage(AgentSettings.Key.access) private var storedAccess = false
    @AppStorage(AgentSettings.Key.transcripts) private var storedTranscripts = true
    @AppStorage(RelaySettings.Key.enabled) private var storedRelayOn = false

    @State private var ledger = AgentLedger()
    @State private var connectedLocal: Set<AgentSetup.Client> = []
    @State private var installedLocal: Set<AgentSetup.Client> = []
    @State private var installedWebApps: Set<WebAgent> = []
    @State private var ledgerUnreadable = false
    @State private var notice: (text: String, isError: Bool)?
    @State private var sheetTarget: SheetTarget?
    @State private var showActivityLog = false
    @State private var confirmNewAddress = false
    @State private var copiedAddress = false

    let preview: PreviewState?

    init(preview: PreviewState? = nil) {
        self.preview = preview
    }

    private var accessOn: Bool { preview?.access ?? storedAccess }
    private var transcriptsOn: Bool { preview?.transcripts ?? storedTranscripts }
    private var relayOn: Bool { preview?.relayOn ?? storedRelayOn }
    private var relayState: AgentRelay.State { preview?.relayState ?? app.relay.state }
    private var relayAddress: URL? { preview?.relayAddress ?? app.relay.address }
    private var relayConnectors: [RelayConnector] { preview?.relayConnectors ?? app.relay.connectors }
    private var activeLedger: AgentLedger { preview?.ledger ?? ledger }
    private var activeConnectedLocal: Set<AgentSetup.Client> { preview?.connectedLocal ?? connectedLocal }
    private var activeInstalledLocal: Set<AgentSetup.Client> { preview?.installedLocal ?? installedLocal }
    private var activeInstalledWebApps: Set<WebAgent> { preview?.installedWebApps ?? installedWebApps }
    private var isLedgerUnreadable: Bool { preview?.ledgerUnreadable ?? ledgerUnreadable }

    private var accessBinding: Binding<Bool> {
        Binding(get: { accessOn }, set: { if preview == nil { storedAccess = $0 } })
    }

    private var transcriptsBinding: Binding<Bool> {
        Binding(get: { transcriptsOn }, set: { if preview == nil { storedTranscripts = $0 } })
    }

    var body: some View {
        let connected = connectedItems
        let available = detectedUnconnected
        let showCloudRow = !relayConnectors.isEmpty || isRelayRefused

        Form {
            Section {
                Toggle(isOn: accessBinding) {
                    Text("Let AI apps read your meetings")
                    Text("Read-only access to your meetings. Meetings marked “Keep Private” stay hidden.")
                }
                if accessOn {
                    Toggle(isOn: transcriptsBinding) {
                        Text("Include full transcripts")
                        Text("Off: apps only see titles, notes, and action items.")
                    }
                }
            } footer: {
                if !accessOn && !connected.isEmpty {
                    Text("\(connected.count == 1 ? "1 connected app is" : "\(connected.count) connected apps are") paused while access is off.")
                }
            }

            if accessOn {
                if !connected.isEmpty || showCloudRow {
                    Section("Connected") {
                        ForEach(connected) { item in
                            connectedRow(item)
                        }
                        if showCloudRow {
                            cloudRelayRow
                        }
                        if let notice {
                            Text(notice.text)
                                .font(.caption)
                                .foregroundStyle(notice.isError ? .orange : .secondary)
                        }
                    }
                }

                Section {
                    ForEach(available) { agent in
                        availableRow(agent)
                    }
                    if connected.isEmpty && available.isEmpty {
                        Text("Connect Claude, ChatGPT, Grok Bot, Cursor, and other AI apps.")
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        sheetTarget = .catalog
                    } label: {
                        Label(connected.isEmpty && available.isEmpty
                              ? "Connect an App or Agent…"
                              : "Connect Another App or Agent…",
                              systemImage: "plus")
                    }
                    .fixedSize()
                    if connected.isEmpty && !showCloudRow, let notice {
                        Text(notice.text)
                            .font(.caption)
                            .foregroundStyle(notice.isError ? .orange : .secondary)
                    }
                } header: {
                    Text(available.isEmpty ? "Apps & agents" : "Ready on this Mac")
                } footer: {
                    Text("Mac apps read meetings directly, even when Minutes is closed. Cloud agents like Grok Bot connect while Minutes is open.")
                }

                Section("Activity") {
                    if isLedgerUnreadable {
                        HStack {
                            Text("Minutes can't read its agent list (\(AgentPaths.app.ledger.lastPathComponent)), so access is paused until it's fixed or removed.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([AgentPaths.app.ledger])
                            }
                        }
                    } else {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Access log")
                                Text(activitySummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("View Log…") { showActivityLog = true }
                                .disabled(activeLedger.log.isEmpty)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $sheetTarget, onDismiss: reload) { target in
            switch target {
            case .catalog:
                ConnectAgentSheet()
            case .direct(let agent):
                ConnectAgentSheet(initial: agent)
            }
        }
        .sheet(isPresented: $showActivityLog, onDismiss: reload) {
            AgentActivitySheet(entries: Array(activeLedger.log.suffix(100).reversed()), onClear: clearLog)
        }
        .confirmationDialog("Reset cloud relay address?", isPresented: $confirmNewAddress) {
            Button("Reset Address", role: .destructive) {
                Task {
                    let oldNames = Set(app.relay.connectors.map(\.name))
                    await app.relay.newAddress()
                    if !oldNames.isEmpty {
                        AgentLedger.update(AgentPaths.app) { ledger in
                            for name in oldNames { ledger.clients.removeValue(forKey: name) }
                        }
                    }
                    storedRelayOn = false
                    reload()
                }
            }
        } message: {
            Text("Cloud agents using the current address stop working and will need to be connected again.")
        }
        .task {
            guard preview == nil else { return }
            // Agents write the ledger from their own processes.
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: Unified lists

    /// Merges configured local apps, cloud relay connectors, and `AgentLedger`
    /// records so each agent appears once with accurate status and actions.
    private var connectedItems: [ConnectedItem] {
        var items: [ConnectedItem] = []
        var consumedLedgerKeys: Set<String> = []
        let clients = activeLedger.clients

        // 1. Connected local apps.
        for client in AgentSetup.Client.allCases where client != .other && activeConnectedLocal.contains(client) {
            let matched = clients.values.filter { client.matchesLedgerName($0.name) }
            for entry in matched { consumedLedgerKeys.insert(entry.name) }
            let requests = matched.reduce(0) { $0 + $1.requests }
            let lastSeen = matched.map(\.lastSeen).max()
            let blocked = !matched.isEmpty && matched.allSatisfy(\.blocked)
            items.append(ConnectedItem(
                id: "local-\(client.rawValue)",
                title: client.title,
                appIcon: preview == nil ? client.appIcon : nil,
                symbol: client.symbol,
                tint: ConnectableAgent.local(client).tint,
                isCloud: false,
                requests: requests,
                lastSeen: lastSeen,
                blocked: blocked,
                ledgerKeys: matched.map(\.name),
                source: .local(client)
            ))
        }

        // 2. Cloud relay connectors (matched by exact connector name).
        for connector in relayConnectors {
            let entry = clients[connector.name]
            if entry != nil { consumedLedgerKeys.insert(connector.name) }
            let kind = WebAgent.infer(fromConnectorName: connector.name)
            items.append(ConnectedItem(
                id: "relay-\(connector.id.uuidString)",
                title: connector.name,
                appIcon: preview == nil ? kind.appIcon : nil,
                symbol: kind.icon,
                tint: kind.tint,
                isCloud: true,
                requests: entry?.requests ?? 0,
                lastSeen: entry?.lastSeen,
                blocked: entry?.blocked ?? false,
                ledgerKeys: [connector.name],
                source: .relay(connector, kind)
            ))
        }

        // 3. Any other client recorded in the ledger (e.g. a custom local MCP app).
        let remaining = clients.values
            .filter { !consumedLedgerKeys.contains($0.name) }
            .sorted { $0.lastSeen > $1.lastSeen }
        for entry in remaining {
            items.append(ConnectedItem(
                id: "ledger-\(entry.name)",
                title: entry.name,
                appIcon: nil,
                symbol: "cpu",
                tint: .secondary,
                isCloud: false,
                requests: entry.requests,
                lastSeen: entry.lastSeen,
                blocked: entry.blocked,
                ledgerKeys: [entry.name],
                source: .ledgerOnly(entry.name)
            ))
        }

        return items
    }

    /// Apps detected as installed on this Mac that aren't connected yet.
    private var detectedUnconnected: [ConnectableAgent] {
        let connectedWeb = Set(relayConnectors.map { WebAgent.infer(fromConnectorName: $0.name) })
        return ConnectableAgent.quickDetectOrder.filter { agent in
            switch agent {
            case .local(let client):
                return activeInstalledLocal.contains(client) && !activeConnectedLocal.contains(client)
            case .web(let web):
                return activeInstalledWebApps.contains(web) && !connectedWeb.contains(web)
            default:
                return false
            }
        }
    }

    private var isRelayRefused: Bool {
        if case .refused = relayState { return true }
        return false
    }

    private var activitySummary: String {
        let count = activeLedger.log.count
        guard count > 0, let last = activeLedger.log.last else { return "Nothing read yet" }
        return "\(count) recent request\(count == 1 ? "" : "s") · last \(last.date.formatted(.relative(presentation: .named)))"
    }

    // MARK: Rows

    @ViewBuilder
    private func connectedRow(_ item: ConnectedItem) -> some View {
        HStack(spacing: 10) {
            AgentIconView(appIcon: item.appIcon, symbol: item.symbol, tint: item.tint, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                Text(statusDetail(for: item))
                    .font(.caption)
                    .foregroundStyle(item.blocked ? .orange : .secondary)
            }
            Spacer()
            if item.blocked {
                Text("Paused")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
            } else {
                Circle()
                    .fill(item.isCloud && !relayOn ? Color.secondary.opacity(0.45) : Color.green)
                    .frame(width: 7, height: 7)
            }
            Menu {
                if !item.ledgerKeys.isEmpty {
                    Button(item.blocked ? "Resume Access" : "Pause Access") {
                        setBlocked(item, !item.blocked)
                    }
                    Button("Reset “What’s New”") {
                        forgetSeen(item.ledgerKeys)
                    }
                    Divider()
                }
                switch item.source {
                case .local(let client):
                    if client.canAutoConnect {
                        Button("Disconnect", role: .destructive) { disconnectLocal(client) }
                    } else if let cmd = AgentSetup.removeSnippet(client) {
                        Button("Copy Remove Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(cmd, forType: .string)
                            notice = ("Copied removal command — paste it in Terminal to disconnect \(client.title).", false)
                        }
                    }
                case .relay(let connector, _):
                    Button("Disconnect", role: .destructive) { disconnectRelay(connector) }
                case .ledgerOnly(let name):
                    Button("Remove from List", role: .destructive) { removeLedger(name) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private func statusDetail(for item: ConnectedItem) -> String {
        if item.blocked { return "Paused · won't receive meeting data" }
        if item.isCloud && !relayOn { return "Cloud relay is paused" }
        let prefix = item.isCloud ? "Cloud · " : ""
        if item.requests > 0, let last = item.lastSeen {
            return "\(prefix)\(item.requests) request\(item.requests == 1 ? "" : "s") · \(last.formatted(.relative(presentation: .named)))"
        }
        if item.isCloud {
            return "Cloud · Waiting for first request"
        }
        return "Connected · Restart \(item.title) if Minutes doesn't appear"
    }

    private var cloudRelayRow: some View {
        HStack(spacing: 10) {
            AgentIconView(appIcon: nil, symbol: "cloud", tint: relayStatusColor, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cloud relay")
                Text(relayStatusText)
                    .font(.caption)
                    .foregroundStyle(isRelayRefused ? .red : .secondary)
            }
            Spacer()
            if isRelayRefused {
                Button("New Address…") { confirmNewAddress = true }
                    .controlSize(.small)
            } else if !relayOn {
                Button("Resume") { storedRelayOn = true }
                    .controlSize(.small)
            } else {
                Circle()
                    .fill(relayStatusColor)
                    .frame(width: 7, height: 7)
            }
            Menu {
                if let address = relayAddress {
                    Button(copiedAddress ? "Copied Server Address" : "Copy Server Address") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(address.absoluteString, forType: .string)
                        copiedAddress = true
                    }
                }
                Button(relayOn ? "Pause Cloud Relay" : "Resume Cloud Relay") {
                    storedRelayOn.toggle()
                }
                Divider()
                Button("Reset Server Address…", role: .destructive) {
                    confirmNewAddress = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var relayStatusColor: Color {
        guard relayOn else { return .secondary }
        switch relayState {
        case .connected: return .green
        case .connecting, .waiting: return .orange
        case .refused: return .red
        case .off: return .secondary
        }
    }

    private var relayStatusText: String {
        guard relayOn else { return "Paused · cloud agents can't reach this Mac" }
        switch relayState {
        case .off: return "Off"
        case .connecting: return "Connecting…"
        case .connected: return "Online · works while Minutes is open"
        case .waiting(let reason, let at):
            return "Reconnecting (\(reason)) · \(at.formatted(.relative(presentation: .named)))"
        case .refused(let reason):
            return reason
        }
    }

    @ViewBuilder
    private func availableRow(_ agent: ConnectableAgent) -> some View {
        HStack(spacing: 10) {
            AgentIconView(appIcon: preview == nil ? agent.appIcon : nil,
                          symbol: agent.symbol,
                          tint: agent.tint,
                          size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.title)
                Text(agent.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Connect") {
                connectAvailable(agent)
            }
        }
    }

    // MARK: Actions

    private func connectAvailable(_ agent: ConnectableAgent) {
        if case .local(let client) = agent, client.canAutoConnect {
            do {
                try AgentSetup.connect(client)
                notice = nil
                if !storedAccess { storedAccess = true }
            } catch {
                notice = (error.localizedDescription, true)
            }
            reload()
        } else {
            sheetTarget = .direct(agent)
        }
    }

    private func disconnectLocal(_ client: AgentSetup.Client) {
        do {
            try AgentSetup.disconnect(client)
            notice = nil
        } catch {
            notice = (error.localizedDescription, true)
        }
        reload()
    }

    private func disconnectRelay(_ connector: RelayConnector) {
        app.relay.removeConnector(connector.id)
        AgentLedger.update(AgentPaths.app) { $0.clients.removeValue(forKey: connector.name) }
        if app.relay.connectors.isEmpty {
            storedRelayOn = false
        }
        notice = nil
        reload()
    }

    private func setBlocked(_ item: ConnectedItem, _ blocked: Bool) {
        AgentLedger.update(AgentPaths.app) { ledger in
            for key in item.ledgerKeys {
                if ledger.clients[key] != nil {
                    ledger.clients[key]?.blocked = blocked
                } else if item.isCloud {
                    // Create a placeholder ledger entry so a cloud connector
                    // can be paused before its first request.
                    ledger.clients[key] = AgentLedger.Client(name: key, blocked: blocked)
                }
            }
        }
        reload()
    }

    private func forgetSeen(_ keys: [String]) {
        AgentLedger.update(AgentPaths.app) { ledger in
            for key in keys {
                ledger.clients[key]?.seen = [:]
                ledger.clients[key]?.baseline = nil
            }
        }
        reload()
    }

    private func removeLedger(_ name: String) {
        AgentLedger.update(AgentPaths.app) { $0.clients.removeValue(forKey: name) }
        reload()
    }

    private func clearLog() {
        AgentLedger.update(AgentPaths.app) { $0.log = [] }
        reload()
    }

    private func reload() {
        guard preview == nil else { return }
        let paths = AgentPaths.app
        let loaded = AgentLedger.load(paths)
        ledgerUnreadable = loaded == nil
        ledger = loaded ?? AgentLedger()
        connectedLocal = Set(AgentSetup.Client.allCases.filter { $0.statusFile != nil && AgentSetup.isConnected($0) })
        installedLocal = Set(AgentSetup.Client.allCases.filter(\.isInstalled))
        installedWebApps = Set([WebAgent.grokBot, .muse].filter(\.appInstalled))
    }
}

// MARK: - Activity log sheet

/// Clean, readable log of what connected AI apps have read from Minutes.
struct AgentActivitySheet: View {
    @Environment(\.dismiss) private var dismiss
    let entries: [AgentLedger.Entry]
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Access log").font(.headline)
                    Text("\(entries.count) recent request\(entries.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !entries.isEmpty {
                    Button("Clear Log") {
                        onClear()
                        dismiss()
                    }
                }
            }

            if entries.isEmpty {
                ContentUnavailableView("Nothing read yet",
                                       systemImage: "clock",
                                       description: Text("When an AI app searches or reads a meeting, it shows up here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(Self.clientLabel(entry.client)).fontWeight(.medium)
                            Text("·").foregroundStyle(.tertiary)
                            Text(Self.toolLabel(entry.tool, meetings: entry.meetings.count))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !entry.detail.isEmpty {
                            Text(entry.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540, height: 420)
    }

    static func clientLabel(_ raw: String) -> String {
        if let match = AgentSetup.Client.allCases.first(where: { $0.matchesLedgerName(raw) }) {
            return match.title
        }
        return raw
    }

    static func toolLabel(_ tool: String, meetings: Int) -> String {
        let count = meetings > 0 ? " (\(meetings) meeting\(meetings == 1 ? "" : "s"))" : ""
        switch tool {
        case "list_meetings": return "Listed meetings\(count)"
        case "get_meeting": return "Read a meeting"
        case "search": return "Searched meetings\(count)"
        case "list_action_items": return "Checked action items\(count)"
        case "get_new_meetings": return "Checked for new meetings\(count)"
        case "list_people": return "Listed people"
        case "recording_status": return "Checked recording status"
        default: return "\(tool)\(count)"
        }
    }
}

// MARK: - Cloud agents & unified catalog

/// Agents that connect to Minutes through the cloud relay (Streamable HTTP +
/// Bearer token), each with its own setup prompt and manual steps.
enum WebAgent: String, CaseIterable, Identifiable {
    case claudeDuet, grokBot, grokWeb, muse, perplexity, n8n, xai, openAI, claudeAPI, other
    var id: String { rawValue }

    /// Templates offered inside "API or Remote Agent".
    static let customTemplates: [WebAgent] = [.other, .xai, .openAI, .claudeAPI]

    var title: String {
        switch self {
        case .claudeDuet: return "Claude Duet"
        case .grokBot: return "Grok Bot"
        case .grokWeb: return "Grok (Web)"
        case .muse: return "Muse"
        case .perplexity: return "Perplexity"
        case .n8n: return "n8n"
        case .xai: return "xAI API"
        case .openAI: return "OpenAI API"
        case .claudeAPI: return "Claude API"
        case .other: return "General MCP"
        }
    }

    /// Default name used for the connector in the relay and access log.
    var connectorName: String {
        switch self {
        case .grokWeb: return "Grok"
        case .other: return "Remote Agent"
        default: return title
        }
    }

    var subtitle: String {
        switch self {
        case .claudeDuet: return "Claude.ai, Duet & mobile"
        case .grokBot: return "xAI agent app"
        case .grokWeb: return "grok.com connectors"
        case .muse: return "Meta personal agent"
        case .perplexity: return "Custom MCP connector"
        case .n8n: return "Workflow automation"
        case .xai: return "Grok Responses API"
        case .openAI: return "OpenAI Responses API"
        case .claudeAPI: return "Anthropic MCP connector"
        case .other: return "Any HTTPS MCP client"
        }
    }

    var icon: String {
        switch self {
        case .claudeDuet: return "asterisk"
        case .grokBot: return "sparkles"
        case .grokWeb: return "globe"
        case .muse: return "wand.and.stars"
        case .perplexity: return "magnifyingglass"
        case .n8n: return "point.3.connected.trianglepath.dotted"
        case .xai: return "chevron.left.forwardslash.chevron.right"
        case .openAI: return "circle.hexagongrid"
        case .claudeAPI: return "asterisk"
        case .other: return "network"
        }
    }

    var tint: Color {
        switch self {
        case .claudeDuet: return .orange
        case .grokBot: return .purple
        case .grokWeb: return .indigo
        case .muse: return .blue
        case .perplexity: return .teal
        case .n8n: return .orange
        case .xai, .openAI, .claudeAPI, .other: return .secondary
        }
    }

    var bundleIDs: [String] {
        switch self {
        case .grokBot: return ["com.anysphere.sand"]
        case .muse: return ["com.meta.endo"]
        default: return []
        }
    }

    var appURL: URL? {
        AgentSetup.appURL(bundleIDs: bundleIDs)
    }

    var appIcon: NSImage? {
        AgentSetup.appIcon(bundleIDs: bundleIDs)
    }

    /// Infers the agent kind from a saved connector name (e.g. "Grok Bot 2").
    static func infer(fromConnectorName name: String) -> WebAgent {
        let lower = name.trimmed.lowercased()
        if lower.hasPrefix("claude duet") { return .claudeDuet }
        if lower.hasPrefix("grok bot") { return .grokBot }
        if lower == "grok" || lower.hasPrefix("grok ") || lower.hasPrefix("grok(") { return .grokWeb }
        if lower == "muse" || (lower.hasPrefix("muse ") && !lower.hasPrefix("muse code")) { return .muse }
        if lower.hasPrefix("perplexity") { return .perplexity }
        if lower.hasPrefix("n8n") { return .n8n }
        if lower.hasPrefix("xai") { return .xai }
        if lower.hasPrefix("openai") { return .openAI }
        if lower.hasPrefix("claude api") { return .claudeAPI }
        return .other
    }

    /// Whether this agent is primarily configured via a web/UI form (show URL &
    /// header/key upfront) rather than pasting a chat/coding prompt.
    var prefersDirectFields: Bool {
        self == .claudeDuet || self == .grokWeb || self == .perplexity
    }

    /// Web URL that opens the connector page directly, where one exists.
    var webLink: (title: String, url: URL)? {
        switch self {
        case .claudeDuet:
            return ("Open Claude Connectors", URL(string: "https://claude.ai/settings/connectors?modal=add-custom-connector&connectorName=Minutes")!)
        case .grokWeb:
            return ("Open grok.com/connectors", URL(string: "https://grok.com/connectors")!)
        default:
            return nil
        }
    }

    /// The steps, in the agent's own words.
    var steps: [String] {
        switch self {
        case .claudeDuet:
            return ["Open Customize › Connectors › Add custom connector (this syncs to Claude Duet, claude.ai, and mobile).",
                    "Name it Minutes and paste the server URL.",
                    "Set sign-in to No sign-in, add Request header → Authorization: Bearer, and paste the key."]
        case .grokBot:
            return ["In Grok Bot, open Connect apps › Add a custom connector.",
                    "Choose Remote HTTPS, name it Minutes, and paste the address as the server URL.",
                    "Under HTTP headers, paste the header, then click Add plugin."]
        case .grokWeb:
            return ["Open grok.com/connectors and click New Connector › Custom.",
                    "Choose Remote HTTPS, name it Minutes, and paste the server URL.",
                    "Under HTTP headers, paste the header and save."]
        case .muse:
            return ["Open a chat with Muse (on Mac, mobile, or agent.meta.ai).",
                    "Paste the setup request so Muse creates a custom connector for Minutes.",
                    "When Muse asks for the credential, confirm or paste the key into its secure store."]
        case .perplexity:
            return ["In Perplexity, open Connectors › Add custom › Add MCP connector.",
                    "Name it Minutes and paste the server URL.",
                    "Choose API Key / Bearer auth and paste the key."]
        case .n8n:
            return ["Add an MCP Client Tool to your AI Agent node.",
                    "Paste the address as the endpoint, choose HTTP Streamable, and Bearer Auth with the key."]
        case .xai:
            return ["Add Minutes to the tools array of your xAI Responses API request, as in the example.",
                    "Ask about your meetings: Grok calls Minutes while it answers."]
        case .openAI:
            return ["Add a tool of type “mcp” to your Responses API request: server_url = address, server_label = “minutes”.",
                    "Send the Authorization header with it. Set require_approval to “never” if you don't want manual prompts."]
        case .claudeAPI:
            return ["Add Minutes to mcp_servers in your Messages API request: url = address, authorization_token = key.",
                    "Add an mcp_toolset tool for it (see Anthropic's MCP connector docs for the beta header)."]
        case .other:
            return ["Add a remote MCP server using Streamable HTTP.",
                    "Paste the address as its URL and use the key as a Bearer token (Authorization header)."]
        }
    }

    /// Everything the agent (or the AI helping with the code) needs, as one
    /// message: paste it in and it sets Minutes up. Grok Bot adds the server
    /// from chat and asks to confirm. Kept under 1,000 characters for Grok
    /// Bot's prompt link.
    func setupPrompt(address: String, token: String) -> String {
        let tools = "Its tools are read-only: list_meetings, get_meeting, search, list_action_items, get_new_meetings, list_people and recording_status."
        switch self {
        case .claudeDuet:
            return "Connect Minutes as a custom remote MCP connector in Claude (Customize › Connectors › Add custom connector): URL \(address), sign-in No sign-in, Request header Authorization: Bearer \(token). \(tools)"
        case .grokBot:
            return "Add a custom MCP server called Minutes at \(address) with the HTTP header Authorization: Bearer \(token). It's my meeting notes app, read-only. Once it's added, list my meetings from the last 7 days to check that it works."
        case .grokWeb:
            return "Connect Minutes as a custom Remote HTTPS MCP connector at grok.com/connectors: URL \(address), HTTP header Authorization: Bearer \(token). \(tools)"
        case .muse:
            return "Create a custom connector for Minutes, my meeting notes app (read-only). It's a remote MCP server (Streamable HTTP) at \(address) using the HTTP header Authorization: Bearer \(token). Once it's connected, list my meetings from the last 7 days to check that it works."
        case .perplexity:
            return "Connect Minutes as a custom remote MCP connector in Perplexity: URL \(address), authentication API Key / Bearer token \(token). \(tools)"
        case .xai:
            return """
            Help me connect Minutes, my meeting notes app, to my xAI API code as a remote MCP tool. Minutes is an MCP server at \(address) (Streamable HTTP). Its key is \(token); keep it in an environment variable such as MINUTES_MCP_KEY, not in the code. In each Responses API request (https://api.x.ai/v1/responses), add this to "tools": {"type": "mcp", "server_url": "\(address)", "server_label": "minutes", "authorization": <the key>}. \(tools)
            """
        case .openAI:
            return """
            Help me connect Minutes, my meeting notes app, to my OpenAI API code as a remote MCP tool. Minutes is an MCP server at \(address) (Streamable HTTP). Its key is \(token); keep it in an environment variable such as MINUTES_MCP_KEY, not in the code. In each Responses API request, add this to "tools": {"type": "mcp", "server_label": "minutes", "server_url": "\(address)", "headers": {"Authorization": "Bearer <the key>"}, "require_approval": "never"}. \(tools)
            """
        case .claudeAPI:
            return """
            Help me connect Minutes, my meeting notes app, to my Claude API code with the MCP connector. Minutes is an MCP server at \(address) (Streamable HTTP). Its key is \(token); keep it in an environment variable such as MINUTES_MCP_KEY, not in the code. In each Messages API request, add to "mcp_servers": {"type": "url", "url": "\(address)", "name": "minutes", "authorization_token": <the key>}, plus an mcp_toolset tool for "minutes"; check Anthropic's MCP connector docs for the current beta header. \(tools)
            """
        case .n8n:
            return """
            Help me connect Minutes, my meeting notes app, to an n8n AI Agent. In the agent's tools, add an MCP Client Tool with Endpoint \(address), Server Transport "HTTP Streamable" and Authentication "Bearer Auth" with the token \(token) (save it as an n8n credential). \(tools)
            """
        case .other:
            return """
            Connect to Minutes, my meeting notes app, as a remote MCP server: URL \(address) (Streamable HTTP), with the header Authorization: Bearer \(token). \(tools)
            """
        }
    }

    /// Opens the agent's app with the setup message typed in, where it has a
    /// link for that (Grok Bot: `grokbot://app/v1/prompt?text=…`, prefilled
    /// for the primary Bot, not sent).
    func appLink(prompt: String) -> URL? {
        guard self == .grokBot else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let text = prompt.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "grokbot://app/v1/prompt?text=\(text)")
    }

    /// Where the agent's app adds connectors by hand.
    var settingsLink: URL? {
        self == .grokBot ? URL(string: "grokbot://app/v1/settings?id=connected-apps") : nil
    }

    /// Whether a desktop app for this cloud agent is installed on this Mac.
    var appInstalled: Bool {
        if appURL != nil { return true }
        if self == .grokBot, let probe = URL(string: "grokbot://app") {
            return NSWorkspace.shared.urlForApplication(toOpen: probe) != nil
        }
        return false
    }

    /// A ready-to-paste example, where one helps.
    func example(address: String, token: String) -> String? {
        switch self {
        case .xai:
            return """
            "tools": [{
              "type": "mcp",
              "server_url": "\(address)",
              "server_label": "minutes",
              "authorization": "\(token)"
            }]
            """
        default:
            return nil
        }
    }
}

/// Every app, coding tool, workflow or API Minutes can connect to — organized
/// by what the user knows, not by local-vs-relay plumbing.
enum ConnectableAgent: Hashable, Identifiable {
    case local(AgentSetup.Client)
    case web(WebAgent)
    case customRemote

    enum Category: String, CaseIterable, Identifiable {
        case assistants = "AI Assistants"
        case coding = "Coding & Desktop Tools"
        case custom = "Workflows & Custom"

        var id: String { rawValue }

        var agents: [ConnectableAgent] {
            switch self {
            case .assistants:
                return [.local(.claudeDesktop), .web(.claudeDuet), .local(.chatGPT), .web(.grokBot), .web(.grokWeb), .web(.muse), .web(.perplexity)]
            case .coding:
                return [.local(.cursor), .local(.claudeCode), .local(.museCode), .local(.vsCode), .local(.windsurf), .local(.raycast), .local(.geminiCLI)]
            case .custom:
                return [.web(.n8n), .local(.other), .customRemote]
            }
        }
    }

    /// Mac desktop/CLI apps checked on the user's machine for 1-click quick connect.
    static let quickDetectOrder: [ConnectableAgent] = [
        .local(.claudeDesktop),
        .local(.chatGPT),
        .web(.grokBot),
        .web(.muse),
        .local(.cursor),
        .local(.claudeCode),
        .local(.museCode),
        .local(.vsCode),
        .local(.windsurf),
        .local(.raycast),
        .local(.geminiCLI),
    ]

    var id: String {
        switch self {
        case .local(let c): return "local-\(c.rawValue)"
        case .web(let w): return "web-\(w.rawValue)"
        case .customRemote: return "custom-remote"
        }
    }

    var title: String {
        switch self {
        case .local(let c): return c.title
        case .web(let w): return w.title
        case .customRemote: return "API or Remote Agent"
        }
    }

    var subtitle: String {
        switch self {
        case .local(let c): return c.subtitle
        case .web(let w): return w.subtitle
        case .customRemote: return "xAI, OpenAI, Claude APIs"
        }
    }

    var symbol: String {
        switch self {
        case .local(let c): return c.symbol
        case .web(let w): return w.icon
        case .customRemote: return "network"
        }
    }

    var tint: Color {
        switch self {
        case .local(let c):
            switch c {
            case .claudeDesktop: return .orange
            case .chatGPT: return .green
            case .cursor: return .blue
            case .claudeCode: return .orange
            case .museCode: return .blue
            case .vsCode: return .blue
            case .windsurf: return .teal
            case .raycast: return .red
            case .geminiCLI: return .indigo
            case .other: return .secondary
            }
        case .web(let w):
            return w.tint
        case .customRemote:
            return .secondary
        }
    }

    var appIcon: NSImage? {
        switch self {
        case .local(let c): return c.appIcon
        case .web(let w): return w.appIcon
        case .customRemote: return nil
        }
    }
}

// MARK: - Unified Connect Sheet

/// Unified sheet for connecting any AI app, coding tool, workflow or remote API.
/// Replaces the old web-only picker so users never have to think about local vs relay.
struct ConnectAgentSheet: View {
    private enum Step {
        case catalog
        case localSetup(AgentSetup.Client)
        case customRemoteConfig
        case webSetup(agent: WebAgent, connectorID: UUID?, name: String, address: String, token: String)
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .catalog
    @State private var startedDirect = false
    @State private var initializedDirect = false
    @State private var connectedLocal: Set<AgentSetup.Client> = []
    @State private var catalogFeedback: (text: String, isError: Bool)?
    @State private var copied: String?
    /// Tracks whether the user copied/opened the newly created relay credentials;
    /// if they cancel before acting, the unused connector is cleaned up.
    @State private var hasActedOnToken = false
    @State private var relayWasEnabledBefore = false

    // Custom remote / API config state
    @State private var customTemplate: WebAgent = .xai
    @State private var customName = ""

    /// Self-test preview mode: skips mutating real settings/relay.
    private let previewMode: Bool
    private let initialAgent: ConnectableAgent?

    init(initial: ConnectableAgent? = nil) {
        self.initialAgent = initial
        self.previewMode = false
    }

    /// Self-test preview: draws a specific web-agent setup step with a made-up address and key.
    init(preview: (agent: WebAgent, address: String, token: String)) {
        self.initialAgent = nil
        self.previewMode = true
        _step = State(initialValue: .webSetup(agent: preview.agent,
                                              connectorID: nil,
                                              name: preview.agent.connectorName,
                                              address: preview.address,
                                              token: preview.token))
        _startedDirect = State(initialValue: true)
    }

    /// Self-test preview: draws the custom remote / API configuration step.
    init(previewCustomRemote: Bool) {
        self.initialAgent = nil
        self.previewMode = true
        _step = State(initialValue: previewCustomRemote ? .customRemoteConfig : .catalog)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch step {
            case .catalog:
                catalogView
            case .localSetup(let client):
                localSetupView(client)
            case .customRemoteConfig:
                customRemoteConfigView
            case .webSetup(let agent, let connectorID, let name, let address, let token):
                webSetupView(agent: agent, connectorID: connectorID, name: name, address: address, token: token)
            }
        }
        .padding(22)
        .frame(width: 540)
        .onAppear {
            guard !previewMode else { return }
            refreshLocal()
            if let initialAgent, !initializedDirect {
                initializedDirect = true
                startedDirect = true
                openAgent(initialAgent)
            }
        }
    }

    // MARK: Catalog step

    private var catalogView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connect an app or agent").font(.headline)
                Text("Choose where you want to use your meeting notes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let catalogFeedback {
                HStack(spacing: 6) {
                    Image(systemName: catalogFeedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(catalogFeedback.isError ? .orange : .green)
                    Text(catalogFeedback.text)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill((catalogFeedback.isError ? Color.orange : Color.green).opacity(0.1)))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(ConnectableAgent.Category.allCases) { category in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(category.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)

                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 6) {
                                ForEach(category.agents) { agent in
                                    catalogCard(agent)
                                }
                            }

                            if category == .assistants {
                                Text("ChatGPT on the web isn't supported yet — use the ChatGPT Mac app above.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: 500)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func catalogCard(_ agent: ConnectableAgent) -> some View {
        let isConnected = isAgentConnected(agent)
        return Button {
            openAgent(agent)
        } label: {
            HStack(spacing: 10) {
                AgentIconView(appIcon: previewMode ? nil : agent.appIcon,
                              symbol: agent.symbol,
                              tint: agent.tint,
                              size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(agent.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isConnected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 14))
                } else {
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.tertiary)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(isConnected ? Color.green.opacity(0.4) : Color.primary.opacity(0.09), lineWidth: 1))
    }

    private func isAgentConnected(_ agent: ConnectableAgent) -> Bool {
        switch agent {
        case .local(let client):
            return connectedLocal.contains(client)
        case .web(let web):
            return !previewMode && app.relay.connectors.contains { WebAgent.infer(fromConnectorName: $0.name) == web }
        case .customRemote:
            return false
        }
    }

    // MARK: Local manual / CLI setup step

    private func localSetupView(_ client: AgentSetup.Client) -> some View {
        let snippet = AgentSetup.snippet(client)
        let isCommand = client == .claudeCode
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AgentIconView(appIcon: previewMode ? nil : client.appIcon,
                              symbol: client.symbol,
                              tint: ConnectableAgent.local(client).tint,
                              size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect \(client.title)").font(.headline)
                    Text(localSetupLead(client))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            copyRow(isCommand ? "Terminal command" : "MCP configuration", snippet, multiline: !isCommand)

            if client == .other {
                copyRow("Command", "\(AgentSetup.executable) --mcp")
            }

            HStack {
                if !startedDirect {
                    Button("Back") { step = .catalog }
                }
                Spacer()
                Button {
                    copy("Snippet", snippet)
                } label: {
                    Label(copied == "Snippet" ? "Copied" : (isCommand ? "Copy Command" : "Copy Config"),
                          systemImage: copied == "Snippet" ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func localSetupLead(_ client: AgentSetup.Client) -> String {
        switch client {
        case .claudeCode:
            return "Run this command in Terminal to add Minutes across all projects."
        case .raycast:
            return "Open Raycast › Manage MCP Servers, press ⌘N, and paste this config."
        case .other:
            return "Paste this into any Mac app that supports local stdio MCP servers."
        default:
            return "\(client.title) wasn't found on this Mac. Install it first, or add this config manually."
        }
    }

    // MARK: Custom remote / API configuration step

    private var customRemoteConfigView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Connect an API or remote agent").font(.headline)
                Text("Minutes creates a private HTTPS endpoint and bearer key for your code or remote MCP client.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Template")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Template", selection: $customTemplate) {
                    ForEach(WebAgent.customTemplates) { template in
                        Text(template.title).tag(template)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Name (shown in your access log)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Name", text: $customName, prompt: Text(customTemplate.connectorName))
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                if !startedDirect {
                    Button("Back") { step = .catalog }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Connection") {
                    let chosenName = customName.trimmed.isEmpty ? customTemplate.connectorName : customName.trimmed
                    startWebSetup(for: customTemplate, name: chosenName)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Cloud / Web setup step

    private func webSetupView(agent: WebAgent, connectorID: UUID?, name: String, address: String, token: String) -> some View {
        let prompt = agent.setupPrompt(address: address, token: token)
        let appLink = agent.appLink(prompt: prompt)
        let opensAppLink = appLink != nil && (previewMode || agent.appInstalled)
        let launchesApp = agent == .muse && (previewMode || agent.appInstalled)
        let opensApp = opensAppLink || launchesApp

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AgentIconView(appIcon: previewMode ? nil : agent.appIcon,
                              symbol: agent.symbolForSheet,
                              tint: agent.tint,
                              size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Minutes to \(agent.title)").font(.headline)
                    Text(webSetupLead(agent: agent, opensApp: opensApp))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if agent.prefersDirectFields {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(agent.steps.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let web = agent.webLink {
                    Button {
                        hasActedOnToken = true
                        NSWorkspace.shared.open(web.url)
                    } label: {
                        Label(web.title, systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                copyRow("Server URL", address)
                if agent == .grokWeb {
                    copyRow("HTTP Header", "Authorization: Bearer \(token)")
                } else {
                    copyRow("Key", token)
                }
                DisclosureGroup("More details") {
                    VStack(alignment: .leading, spacing: 8) {
                        if agent == .grokWeb {
                            copyRow("Key", token)
                        } else {
                            copyRow("HTTP Header", "Authorization: Bearer \(token)")
                        }
                        copyPromptButton(agent: agent, prompt: prompt)
                            .buttonStyle(.bordered)
                    }
                    .padding(.top, 8)
                }
            } else {
                if agent == .muse {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("1.").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Text(launchesApp
                                 ? "Click **Copy & Open Muse** — Minutes copies the setup request and switches to Muse."
                                 : "Click **Copy Request** below to copy the setup request.")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("2.").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Text("Click into a Muse chat, press **⌘V**, and send it. Approve the connector if Muse asks.")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                }

                HStack(spacing: 10) {
                    if opensAppLink, let appLink {
                        Button {
                            copy("Prompt", prompt)
                            NSWorkspace.shared.open(appLink)
                        } label: {
                            Label("Set Up in \(agent.title)", systemImage: "arrow.up.forward.app")
                                .frame(minWidth: 170)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else if launchesApp {
                        Button {
                            copy("Prompt", prompt)
                            if let url = agent.appURL {
                                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                            }
                            AgentPasteCoach.shared.show(appName: agent.title, bundleIDs: agent.bundleIDs)
                        } label: {
                            Label("Copy & Open \(agent.title)", systemImage: "arrow.up.forward.app")
                                .frame(minWidth: 185)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    if opensApp {
                        copyPromptButton(agent: agent, prompt: prompt).buttonStyle(.bordered)
                    } else {
                        copyPromptButton(agent: agent, prompt: prompt).buttonStyle(.borderedProminent)
                    }
                }

                DisclosureGroup("Set up manually") {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(agent.steps.enumerated()), id: \.offset) { index, line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(index + 1).").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                    Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        copyRow("Server URL", address)
                        if agent == .grokBot || agent == .muse || agent == .openAI || agent == .other {
                            copyRow("HTTP Header", "Authorization: Bearer \(token)")
                        }
                        copyRow("Key", token)
                        if let example = agent.example(address: address, token: token) {
                            copyRow("Example", example, multiline: true)
                        }
                        if opensAppLink, let settings = agent.settingsLink {
                            Button("Open \(agent.title) Settings") {
                                hasActedOnToken = true
                                NSWorkspace.shared.open(settings)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            }

            Label("This key is shown once. Keep it private — if it's lost, disconnect “\(name)” and connect it again.",
                  systemImage: "key.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if !startedDirect && !hasActedOnToken {
                    Button("Back") {
                        cleanupUnusedConnector(connectorID)
                        step = .catalog
                    }
                }
                Text("Works while Minutes is open and your Mac is awake.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !hasActedOnToken && !previewMode {
                    Button("Cancel") {
                        cleanupUnusedConnector(connectorID)
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func webSetupLead(agent: WebAgent, opensApp: Bool) -> String {
        switch agent {
        case .claudeDuet:
            return "Add Minutes as a custom connector in Claude — it syncs across Claude Duet, claude.ai, and mobile."
        case .grokBot:
            return opensApp
                ? "Grok Bot opens with the setup request typed in. Send it, then click Add it when asked."
                : "Copy the request, paste it into a chat with Grok Bot and send it, then click Add it."
        case .grokWeb:
            return "Add Minutes as a custom connector at grok.com."
        case .muse:
            return "Muse doesn't support automatic setup links yet — paste the request into a Muse chat."
        case .perplexity:
            return "Add Minutes as a custom remote MCP connector in Perplexity."
        case .n8n:
            return "Copy the setup prompt for your AI assistant, or configure the MCP Client Tool below."
        default:
            return "Copy the setup prompt for the AI helping with your code, or set it up manually below."
        }
    }

    private func copyPromptButton(agent: WebAgent, prompt: String) -> some View {
        let isChatRequest = agent == .grokBot || agent == .muse
        return Button {
            copy("Prompt", prompt)
        } label: {
            Label(copied == "Prompt" ? "Copied" : (isChatRequest ? "Copy Request" : "Copy Setup Prompt"),
                  systemImage: copied == "Prompt" ? "checkmark" : "doc.on.doc")
                .frame(minWidth: 150)
        }
        .controlSize(.large)
    }

    private func copyRow(_ label: String, _ value: String, multiline: Bool = false) -> some View {
        HStack(alignment: multiline ? .top : .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(multiline ? nil : 1)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: multiline)
            }
            Spacer()
            Button(copied == label ? "Copied" : "Copy") {
                copy(label, value)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    // MARK: Transitions & helpers

    private func openAgent(_ agent: ConnectableAgent) {
        copied = nil
        switch agent {
        case .local(let client):
            if client.canAutoConnect && client.isInstalled {
                do {
                    try AgentSetup.connect(client)
                    UserDefaults.standard.set(true, forKey: AgentSettings.Key.access)
                    refreshLocal()
                    catalogFeedback = ("Connected to \(client.title). Restart \(client.title) if Minutes doesn't show up.", false)
                    if startedDirect { dismiss() }
                } catch {
                    catalogFeedback = (error.localizedDescription, true)
                }
            } else {
                step = .localSetup(client)
            }
        case .web(let web):
            startWebSetup(for: web, name: web.connectorName)
        case .customRemote:
            customTemplate = .xai
            customName = ""
            step = .customRemoteConfig
        }
    }

    private func startWebSetup(for agent: WebAgent, name: String) {
        relayWasEnabledBefore = UserDefaults.standard.bool(forKey: RelaySettings.Key.enabled)
        UserDefaults.standard.set(true, forKey: AgentSettings.Key.access)
        UserDefaults.standard.set(true, forKey: RelaySettings.Key.enabled)
        let token = app.relay.addConnector(named: name)
        let created = app.relay.connectors.last
        let address = app.relay.address?.absoluteString ?? ""
        hasActedOnToken = false
        step = .webSetup(agent: agent,
                         connectorID: created?.id,
                         name: created?.name ?? name,
                         address: address,
                         token: token)
    }

    private func cleanupUnusedConnector(_ id: UUID?) {
        guard let id, !previewMode else { return }
        app.relay.removeConnector(id)
        if !relayWasEnabledBefore && app.relay.connectors.isEmpty {
            UserDefaults.standard.set(false, forKey: RelaySettings.Key.enabled)
        }
    }

    private func copy(_ label: String, _ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copied = label
        hasActedOnToken = true
    }

    private func refreshLocal() {
        connectedLocal = Set(AgentSetup.Client.allCases.filter { $0.statusFile != nil && AgentSetup.isConnected($0) })
    }
}

private extension WebAgent {
    var symbolForSheet: String { icon }
}

// MARK: - Floating Paste Coach Overlay

/// Non-activating, click-through floating pill shown for a few seconds above
/// a target app's chat composer (e.g. Muse) after Minutes copies a setup
/// request and switches to that app. Never steals focus or blocks clicks.
@MainActor
final class AgentPasteCoach {
    @MainActor @Observable
    final class Model {
        var appName = "Muse"
        var pasted = false
    }

    static let shared = AgentPasteCoach()
    static let size = NSSize(width: 440, height: 108)

    private let model = Model()
    private var panel: NSPanel?
    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var activeObserver: NSObjectProtocol?
    private var keyMonitor: Any?

    func show(appName: String, bundleIDs: [String]) {
        showTask?.cancel()
        hideTask?.cancel()
        cleanupMonitors()

        model.appName = appName
        model.pasted = false

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.alphaValue = 0

        // Dismiss immediately if the user switches back to Minutes.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.dismiss(animated: true) }
        }

        // If Accessibility is enabled, celebrate the moment the user presses ⌘V.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .option, .control])
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
                Task { @MainActor in self?.markPasted() }
            }
        }

        showTask = Task { [weak self] in
            // Let the target app come to the front first.
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            self.place(panel, bundleIDs: bundleIDs, animated: false)
            panel.orderFrontRegardless()
            self.fadeIn(panel)

            // Re-align once the target app finishes opening its window.
            for delayMs in [400, 900] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let panel = self.panel, panel.isVisible else { return }
                self.place(panel, bundleIDs: bundleIDs, animated: true)
            }
        }

        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(9))
            guard !Task.isCancelled else { return }
            self?.dismiss(animated: true)
        }
    }

    private func fadeIn(_ panel: NSPanel) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 1
        }
    }

    private func markPasted() {
        guard !model.pasted else { return }
        model.pasted = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            self?.dismiss(animated: true)
        }
    }

    func dismiss(animated: Bool) {
        showTask?.cancel()
        hideTask?.cancel()
        cleanupMonitors()
        guard let panel else { return }
        if animated && panel.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak panel] in
                Task { @MainActor in panel?.orderOut(nil) }
            })
        } else {
            panel.orderOut(nil)
        }
    }

    private func cleanupMonitors() {
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: AgentPasteCoachCard(model: model))
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host
        return panel
    }

    /// Places the pill centered just above the target app's bottom chat composer,
    /// falling back to bottom-center of the pointer's screen.
    private func place(_ panel: NSPanel, bundleIDs: [String], animated: Bool) {
        let origin: NSPoint
        if let win = Self.targetWindowRect(bundleIDs: bundleIDs) {
            let screen = NSScreen.screens.first { $0.frame.intersects(win) } ?? NSScreen.main
            let bounds = (screen?.visibleFrame ?? win).insetBy(dx: 12, dy: 12)
            let desiredX = win.midX - Self.size.width / 2
            let desiredY = win.minY + 132
            let x = min(max(desiredX, bounds.minX), max(bounds.minX, bounds.maxX - Self.size.width))
            let y = min(max(desiredY, bounds.minY), max(bounds.minY, bounds.maxY - Self.size.height))
            origin = NSPoint(x: x, y: y)
        } else {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            guard let frame = screen?.visibleFrame else { return }
            origin = NSPoint(x: frame.midX - Self.size.width / 2, y: frame.minY + 120)
        }
        let targetFrame = NSRect(origin: origin, size: Self.size)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: false)
        }
    }

    /// Finds the frontmost normal window belonging to any of `bundleIDs` and
    /// converts its Quartz bounds into AppKit screen coordinates.
    private static func targetWindowRect(bundleIDs: [String]) -> NSRect? {
        let pids = Set(bundleIDs.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(\.processIdentifier)
        })
        guard !pids.isEmpty else { return nil }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        for info in list {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pids.contains(pid),
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let qRect = CGRect(dictionaryRepresentation: boundsDict),
                  qRect.width >= 300, qRect.height >= 200 else { continue }
            return NSRect(x: qRect.origin.x,
                          y: primaryHeight - qRect.origin.y - qRect.size.height,
                          width: qRect.size.width,
                          height: qRect.size.height)
        }
        return nil
    }
}

struct AgentPasteCoachCard: View {
    let model: AgentPasteCoach.Model

    private static let miniBars: [CGFloat] = [0.42, 0.72, 1.0, 0.62, 0.84]

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Brand.gradient)
                    HStack(alignment: .center, spacing: 2) {
                        ForEach(Self.miniBars.indices, id: \.self) { i in
                            Capsule()
                                .fill(.white)
                                .frame(width: 2.3, height: 15 * Self.miniBars[i])
                        }
                    }
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.pasted
                         ? "Pasted — send it in \(model.appName)"
                         : "Paste in \(model.appName) chat to connect")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(model.pasted
                         ? "Approve the connection when \(model.appName) asks"
                         : "Setup request copied from Minutes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if model.pasted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.green)
                } else {
                    Text("⌘V")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: 404)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.22), radius: 14, y: 5)

            if !model.pasted {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            }
        }
        .environment(\.appearsActive, true)
        .animation(.easeOut(duration: 0.18), value: model.pasted)
        .frame(width: AgentPasteCoach.size.width, height: AgentPasteCoach.size.height)
    }
}

