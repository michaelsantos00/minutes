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

/// Lets AI agents read meetings through `Minutes --mcp`: the switch, connecting
/// agent apps, who has connected (block or forget each), and what they read.
struct AgentsSettingsView: View {
    @AppStorage(AgentSettings.Key.access) private var access = false
    @AppStorage(AgentSettings.Key.transcripts) private var transcripts = true
    @State private var ledger = AgentLedger()
    @State private var connected: Set<AgentSetup.Client> = []
    @State private var message: String?
    @State private var copied: AgentSetup.Client?
    /// Agents.json is there but can't be read (agents get nothing meanwhile).
    @State private var ledgerUnreadable = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $access) {
                    Text("Let AI agents read your meetings")
                    Text("Agents you connect below can list, search and read your meetings, notes and action items. They can't change anything, and meetings marked “Keep Private” stay hidden.")
                }
                Toggle(isOn: $transcripts) {
                    Text("Include transcripts")
                    Text("Off: agents get titles, notes and action items, but not what was said word for word.")
                }
                .disabled(!access)
            } footer: {
                Text("Agents run Minutes on this Mac as an MCP server, reading the meetings folder directly. What they read goes to the agent's AI service, like anything else you give it.")
            }

            Section("Connect an agent") {
                ForEach(AgentSetup.Client.allCases) { client in
                    clientRow(client)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(.orange)
                }
            }

            RelaySettingsSection(access: access)

            Section {
                if ledgerUnreadable {
                    Text("Minutes can't read its list of agents (\(AgentPaths.app.ledger.path)), so agents get nothing until it's fixed or removed.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AgentPaths.app.ledger]) }
                } else if ledger.clients.isEmpty {
                    Text("No agent has connected yet.").foregroundStyle(.secondary)
                }
                ForEach(ledger.clients.values.sorted { $0.lastSeen > $1.lastSeen }) { client in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(client.name)
                            Text("\(client.requests) request\(client.requests == 1 ? "" : "s") · last \(client.lastSeen.formatted(.relative(presentation: .named)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Blocked", isOn: Binding(get: { client.blocked }, set: { block(client.name, $0) }))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        Menu {
                            Button("Forget What It's Seen") { forgetSeen(client.name) }
                            Button("Remove", role: .destructive) { remove(client.name) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            } header: {
                Text("Agents that have connected")
            } footer: {
                Text("Blocked agents get nothing. “Forget What It's Seen” makes its next “what's new” start over from the last 7 days.")
            }

            Section("Recent access") {
                let recent = Array(ledger.log.suffix(15).reversed())
                if recent.isEmpty {
                    Text("Nothing read yet.").foregroundStyle(.secondary)
                }
                ForEach(recent) { entry in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(entry.client) · \(entry.tool)\(entry.meetings.isEmpty ? "" : " · \(entry.meetings.count) meeting\(entry.meetings.count == 1 ? "" : "s")")")
                        Text("\(entry.date.formatted(date: .abbreviated, time: .shortened))\(entry.detail.isEmpty ? "" : " · \(entry.detail)")")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            // Agents write the ledger from their own processes.
            while !Task.isCancelled {
                reload()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @ViewBuilder private func clientRow(_ client: AgentSetup.Client) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(client.title)
                Text(clientDetail(client)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if client.configFile != nil {
                if connected.contains(client) {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
                    Button("Remove") { change(client, connect: false) }
                } else {
                    Button("Connect") { change(client, connect: true) }
                        .disabled(!client.isInstalled)
                }
            } else {
                Button(copied == client ? "Copied" : (client == .claudeCode ? "Copy Command" : "Copy Config")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AgentSetup.snippet(client), forType: .string)
                    copied = client
                }
            }
        }
    }

    private func clientDetail(_ client: AgentSetup.Client) -> String {
        switch client {
        case .claudeDesktop, .cursor:
            if !client.isInstalled { return "Not installed" }
            return connected.contains(client) ? "Restart \(client.title) if Minutes doesn't show up in its tools." : "Adds Minutes to its MCP servers"
        case .claudeCode: return "Paste in Terminal: claude mcp add …"
        case .codex: return "Paste into ~/.codex/config.toml"
        case .other: return "JSON for any app that runs MCP servers (command: Minutes --mcp)"
        }
    }

    private func change(_ client: AgentSetup.Client, connect: Bool) {
        do {
            if connect { try AgentSetup.connect(client) } else { try AgentSetup.disconnect(client) }
            message = nil
            if connect && !access { access = true }
        } catch {
            message = error.localizedDescription
        }
        reload()
    }

    private func reload() {
        let paths = AgentPaths.app
        let loaded = AgentLedger.load(paths)
        ledgerUnreadable = loaded == nil
        ledger = loaded ?? AgentLedger()
        connected = Set(AgentSetup.Client.allCases.filter { $0.configFile != nil && AgentSetup.isConnected($0) })
    }

    private func block(_ name: String, _ blocked: Bool) {
        AgentLedger.update(AgentPaths.app) { $0.clients[name]?.blocked = blocked }
        reload()
    }

    private func forgetSeen(_ name: String) {
        AgentLedger.update(AgentPaths.app) { ledger in
            ledger.clients[name]?.seen = [:]
            ledger.clients[name]?.baseline = nil
        }
        reload()
    }

    private func remove(_ name: String) {
        AgentLedger.update(AgentPaths.app) { $0.clients.removeValue(forKey: name) }
        reload()
    }
}

// MARK: - Agents on the web (the relay)

/// "Reach Minutes from the web": the switch, the connection, the address and
/// the connectors (one token per agent).
struct RelaySettingsSection: View {
    let access: Bool
    @Environment(AppModel.self) private var app
    @AppStorage(RelaySettings.Key.enabled) private var relayOn = false
    @State private var adding = false
    @State private var confirmNewAddress = false
    @State private var copiedAddress = false

    var body: some View {
        let relay = app.relay
        Section {
            Toggle(isOn: $relayOn) {
                Text("Reach Minutes from the web")
                Text("For agents that run in the cloud: Grok Bot, the xAI, OpenAI and Claude APIs, n8n and others. They reach this Mac through Minutes' relay while Minutes is open and the Mac is awake.")
            }
            .disabled(!access)
            if relayOn && access {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle().fill(statusColor(relay.state)).frame(width: 8, height: 8)
                        Text(statusText(relay))
                    }
                }
                if case .refused = relay.state {
                    Button("Get a New Address…") { confirmNewAddress = true }
                }
                if let address = relay.address {
                    LabeledContent("Address") {
                        HStack {
                            Text(address.absoluteString)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button(copiedAddress ? "Copied" : "Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(address.absoluteString, forType: .string)
                                copiedAddress = true
                            }
                        }
                    }
                }
                ForEach(relay.connectors) { connector in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(connector.name)
                            Text("Added \(connector.created.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { relay.removeConnector(connector.id) }
                    }
                }
                HStack {
                    Button("Connect an Agent…") { adding = true }
                    Spacer()
                    Menu {
                        Button("New Address…") { confirmNewAddress = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        } header: {
            Text("Agents on the web")
        } footer: {
            Text("Each agent gets its own key, so you can remove one without the others. The relay passes requests to this Mac and keeps none of them; what agents read goes to their AI service.")
        }
        .sheet(isPresented: $adding) { AddRelayConnectorSheet() }
        .confirmationDialog("Get a new address?", isPresented: $confirmNewAddress) {
            Button("New Address", role: .destructive) { Task { await relay.newAddress() } }
        } message: {
            Text("Agents using the current address and tokens stop working, and you'll need to add them again.")
        }
    }

    private func statusColor(_ state: AgentRelay.State) -> Color {
        switch state {
        case .connected: .green
        case .connecting, .waiting: .orange
        case .refused: .red
        case .off: .secondary
        }
    }

    private func statusText(_ relay: AgentRelay) -> String {
        switch relay.state {
        case .off: return "Off"
        case .connecting: return "Connecting…"
        case .connected:
            if let last = relay.lastRequest { return "Connected · last request \(last.formatted(.relative(presentation: .named)))" }
            return "Connected"
        case .waiting(let reason, let at): return "Not connected (\(reason)) · trying again \(at.formatted(.relative(presentation: .named)))"
        case .refused(let reason): return reason
        }
    }
}

/// The kinds of agent that reach Minutes through the relay, each with how to
/// add Minutes to it. All take the address and the token as a bearer token.
enum WebAgent: String, CaseIterable, Identifiable {
    case grokBot, xai, openAI, claudeAPI, n8n, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .grokBot: return "Grok Bot"
        case .xai: return "xAI API"
        case .openAI: return "OpenAI API"
        case .claudeAPI: return "Claude API"
        case .n8n: return "n8n"
        case .other: return "Other"
        }
    }

    var subtitle: String {
        switch self {
        case .grokBot: return "xAI's agent app"
        case .xai: return "Grok in your own code"
        case .openAI: return "Responses API"
        case .claudeAPI: return "MCP connector"
        case .n8n: return "Workflows"
        case .other: return "Any MCP app"
        }
    }

    var icon: String {
        switch self {
        case .grokBot: return "sparkles"
        case .xai: return "chevron.left.forwardslash.chevron.right"
        case .openAI: return "circle.hexagongrid"
        case .claudeAPI: return "asterisk"
        case .n8n: return "point.3.connected.trianglepath.dotted"
        case .other: return "puzzlepiece.extension"
        }
    }

    /// The steps, in the agent's own words.
    var steps: [String] {
        switch self {
        case .grokBot:
            return ["In the Grok Bot app on your Mac, open Connect apps › Add a custom connector.",
                    "Choose Remote HTTPS, name it Minutes and paste the address as the server URL.",
                    "Under HTTP headers, paste the header. Then click Add plugin."]
        case .xai:
            return ["Add Minutes to the tools of your request to the Responses API, as in the example.",
                    "Ask about your meetings: Grok calls Minutes while it answers."]
        case .openAI:
            return ["Add a tool of type “mcp” to your Responses API request: the address as server_url, server_label “minutes”.",
                    "Send the header with it (headers: Authorization). Calls need approval unless you set require_approval to “never”."]
        case .claudeAPI:
            return ["Add Minutes to mcp_servers in your Messages API request: the address as url, the key as authorization_token.",
                    "Add an mcp_toolset tool for it (see Anthropic's MCP connector docs for the beta header)."]
        case .n8n:
            return ["Add an MCP Client Tool to your AI Agent node.",
                    "Paste the address as the endpoint, choose HTTP Streamable, and Bearer Auth with the key."]
        case .other:
            return ["Add an MCP server that connects over HTTP (“Streamable HTTP”).",
                    "Paste the address as its URL, and the key as a bearer token (the Authorization header)."]
        }
    }

    /// Everything the agent (or the AI helping with the code) needs, as one
    /// message: paste it in and it sets Minutes up. Grok Bot adds the server
    /// from chat and asks to confirm. Kept under 1,000 characters for Grok
    /// Bot's prompt link.
    func setupPrompt(address: String, token: String) -> String {
        let tools = "Its tools are read-only: list_meetings, get_meeting, search, list_action_items, get_new_meetings, list_people and recording_status."
        switch self {
        case .grokBot:
            return "Add a custom MCP server called Minutes at \(address) with the HTTP header Authorization: Bearer \(token). It's my meeting notes app, read-only. Once it's added, list my meetings from the last 7 days to check that it works."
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

    /// Whether the app that opens `appLink` is installed.
    var appInstalled: Bool {
        guard self == .grokBot, let probe = URL(string: "grokbot://app") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: probe) != nil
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

/// Add a connector in two steps: pick the agent, then copy what it needs.
/// The key is shown once.
struct AddRelayConnectorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var agent: WebAgent = .grokBot
    @State private var name = ""
    @State private var token: String?
    @State private var copied: String?
    /// Self-test pictures: the second step with a made-up address and key.
    private let previewAddress: String?

    init(preview: (agent: WebAgent, address: String, token: String)? = nil) {
        previewAddress = preview?.address
        if let preview {
            _agent = State(initialValue: preview.agent)
            _token = State(initialValue: preview.token)
            _name = State(initialValue: preview.agent.title)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let token, let address = previewAddress ?? app.relay.address?.absoluteString {
                added(address, token)
            } else {
                choose
            }
        }
        .padding(22)
        .frame(width: 560)
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect an agent on the web").font(.headline)
                Text("Pick the agent. Minutes makes a private address and key for it, which you paste into the agent.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(WebAgent.allCases) { choice in
                    Button { agent = choice } label: {
                        VStack(spacing: 6) {
                            Image(systemName: choice.icon).font(.system(size: 18, weight: .medium))
                            Text(choice.title).font(.system(size: 13, weight: .semibold))
                            Text(choice.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 78)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(agent == choice ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(agent == choice ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: agent == choice ? 2 : 1))
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue") { add() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func added(_ address: String, _ token: String) -> some View {
        let prompt = agent.setupPrompt(address: address, token: token)
        let link = agent.appLink(prompt: prompt)
        let opensApp = link != nil && (previewAddress != nil || agent.appInstalled)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Add Minutes to \(agent.title)").font(.headline)
            Text(opensApp
                 ? "\(agent.title) opens with the request typed in. Send it, then click Add it when \(agent.title) asks."
                 : agent == .grokBot
                    ? "Copy the request, paste it into a chat with Grok Bot and send it. Then click Add it when it asks."
                    : "Copy the setup prompt and paste it into the AI that helps with your code (Claude Code, Cursor, ChatGPT…), or set it up by hand below.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if opensApp, let link {
                    Button {
                        copy("Prompt", prompt)
                        NSWorkspace.shared.open(link)
                    } label: {
                        Label("Set Up in \(agent.title)", systemImage: "arrow.up.forward.app")
                            .frame(minWidth: 170)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                if opensApp {
                    copyPromptButton(prompt).buttonStyle(.bordered)
                } else {
                    copyPromptButton(prompt).buttonStyle(.borderedProminent)
                }
            }
            DisclosureGroup("Set it up by hand") {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(agent.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(index + 1).").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                Text(step).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    copyRow("Address", address)
                    if agent == .grokBot || agent == .openAI || agent == .other {
                        copyRow("Header", "Authorization: Bearer \(token)")
                    }
                    copyRow("Key", token)
                    if let example = agent.example(address: address, token: token) {
                        copyRow("Example", example, multiline: true)
                    }
                    if opensApp, let settings = agent.settingsLink {
                        Button("Open \(agent.title) Settings") { NSWorkspace.shared.open(settings) }
                    }
                }
                .padding(.top, 8)
            }
            Label("The \(agent == .grokBot ? "request" : "prompt") holds your key, so share it only with \(agent == .grokBot ? "Grok Bot" : "the AI setting this up"). Minutes doesn't keep the key: if it's lost, remove “\(name)” in Settings and add it again.",
                  systemImage: "key.fill")
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Works while Minutes is open and your Mac is awake.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func copyPromptButton(_ prompt: String) -> some View {
        Button {
            copy("Prompt", prompt)
        } label: {
            Label(copied == "Prompt" ? "Copied" : (agent == .grokBot ? "Copy Request" : "Copy Setup Prompt"),
                  systemImage: copied == "Prompt" ? "checkmark" : "doc.on.doc")
                .frame(minWidth: 150)
        }
        .controlSize(.large)
    }

    private func copy(_ label: String, _ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copied = label
    }

    private func add() {
        // Connecting an agent turns on what it needs.
        UserDefaults.standard.set(true, forKey: AgentSettings.Key.access)
        UserDefaults.standard.set(true, forKey: RelaySettings.Key.enabled)
        token = app.relay.addConnector(named: agent.title)
        name = app.relay.connectors.last?.name ?? agent.title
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
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = label
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
