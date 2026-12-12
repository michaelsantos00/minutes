import Foundation
import AVFoundation
import SwiftUI
import AppKit
import Network

/// Command-line checks, e.g.
///   Minutes --selftest-file speech.aiff [--engine parakeet-ultra]
///   Minutes --selftest-stream speech.wav [--engine parakeet-ultra]
///   Minutes --selftest-download parakeet-ultra | mlx-community/Qwen3.5-4B-4bit | speakers
///   Minutes --selftest-speakers meeting.wav [--engine parakeet-ultra] [--resume]
///   Minutes --selftest-relabel call.wav [--engine parakeet-ultra]
///   Minutes --selftest-people first.wav second.wav [other.wav…] [--engine parakeet-ultra]
///   Minutes --selftest-files meeting.json [--out dir]  (every notes/transcript format, rename cleanup, moving folders)
///   Minutes --selftest-delete-meeting            (Trash and reopen disposable meeting folders)
///   Minutes --selftest-app-copies               (other installed copies of Minutes; agents pointed at this one)
///   Minutes --selftest-dock                     (when Minutes shows in the Dock, with real windows)
///   Minutes --selftest-popular                  (top 10 on Hugging Face)
///   Minutes --selftest-echo [them.wav me.wav] [--engine parakeet-ultra]  (echo removal; with two
///                                               recordings, a call on speakers where your mic hears them)
///   Minutes --selftest-echo-call them.caf me.caf [--engine parakeet-ultra] [--cache lines.json]  (a real call on
///                                               speakers, from its two recordings, replayed as the lines came in;
///                                               --cache keeps the transcription for the next run)
///   Minutes --selftest-dictation-text           (cleanup rules)
///   Minutes --selftest-dictation speech.wav [--speech apple|parakeet-ultra] [--style exact|clean|polish] [--long]
///   Minutes --selftest-hud out.png              (the floating bar, in a few states)
///   Minutes --selftest-meeting-end [out.png]    (when a meeting counts as over; the popup, drawn)
///   Minutes --selftest-calendar-notes           (what goes into a calendar event, and replacing it)
///   Minutes --selftest-settings out-dir             (each Settings page, light and dark)
///   Minutes --selftest-integrations [meeting.json]  (what's sent; a webhook to a local server, commands, Shortcuts)
///   Minutes --selftest-mcp                      (the MCP server for agents, run as a child process on throwaway meetings)
///   Minutes --selftest-relay http://127.0.0.1:8787  (agents on the web through a running relay, e.g. `wrangler dev`)
///   Minutes --selftest-onboarding out-dir        (every page of the welcome guide, light and dark, Min's poses, Min in the main window)
///   Minutes --selftest-brand-shots docs/images  (README product shots, from the app's views)
///   Minutes --selftest-dictation-pipe speech.wav [--speech …]  (audio before the model is ready isn't lost)
///   Minutes --selftest-enhance mlx speech.aiff --model mlx-community/Qwen3.5-4B-4bit
///   Minutes --selftest-enhance apple speech.aiff [--context 900]
///   Minutes --selftest-enhance apple meeting.json [--context 900]
enum SelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        let engine = SpeechEngine(setting: args.firstIndex(of: "--engine").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "apple")
        if let i = args.firstIndex(of: "--selftest-file"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await fileTest(path, engine: engine) }
        } else if let i = args.firstIndex(of: "--selftest-stream"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await streamTest(path, engine: engine) }
        } else if let i = args.firstIndex(of: "--selftest-files"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await filesTest(path) }
        } else if args.contains("--selftest-delete-meeting") {
            run { try await deleteMeetingTest() }
        } else if args.contains("--selftest-app-copies") {
            run { try await MainActor.run { try appCopiesTest() } }
        } else if args.contains("--selftest-dock") {
            run { try await dockTest() }
        } else if args.contains("--selftest-dictation-text") {
            run { try await dictationTextTest() }
        } else if let i = args.firstIndex(of: "--selftest-dictation"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await dictationTest(path) }
        } else if let i = args.firstIndex(of: "--selftest-dictation-pipe"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await dictationPipeTest(path) }
        } else if let i = args.firstIndex(of: "--selftest-brand-shots"), i + 1 < args.count {
            let path = args[i + 1]
            run {
                #if DEBUG
                try await BrandShots.render(to: URL(fileURLWithPath: path))
                out("wrote notes.png, transcript.png, dictation.png, min.png and welcome.png to \(path)")
                #endif
            }
        } else if let i = args.firstIndex(of: "--selftest-hud"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await hudTest(path) }
        } else if let i = args.firstIndex(of: "--selftest-meeting-end") {
            let path = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : nil
            run { try await meetingEndTest(path) }
        } else if let i = args.firstIndex(of: "--selftest-onboarding"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await onboardingTest(path) }
        } else if let i = args.firstIndex(of: "--selftest-settings"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await settingsRender(path) }
        } else if let i = args.firstIndex(of: "--selftest-integrations") {
            let path = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : nil
            let render = args.firstIndex(of: "--render").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            run {
                try await integrationsTest(path)
                if let render { try await integrationsRender(render) }
            }
        } else if args.contains("--selftest-mcp") {
            run { try await mcpTest() }
        } else if let i = args.firstIndex(of: "--selftest-relay"), i + 1 < args.count, let url = URL(string: args[i + 1]) {
            run { try await relayTest(url) }
        } else if args.contains("--selftest-calendar-notes") {
            run { try await MainActor.run { try calendarNotesTest() } }
        } else if args.contains("--selftest-popular") {
            run { try await popularTest() }
        } else if let i = args.firstIndex(of: "--selftest-people"), i + 2 < args.count {
            let paths = Array(args[(i + 1)...].prefix { !$0.hasPrefix("--") })
            run { try await peopleTest(paths, engine: engine) }
        } else if let i = args.firstIndex(of: "--selftest-relabel"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await relabelTest(path, engine: engine) }
        } else if let i = args.firstIndex(of: "--selftest-speakers"), i + 1 < args.count {
            let path = args[i + 1]
            run { try await speakersTest(path, engine: engine, resume: args.contains("--resume")) }
        } else if let i = args.firstIndex(of: "--selftest-echo-call"), i + 2 < args.count {
            let them = args[i + 1], me = args[i + 2]
            let cache = args.firstIndex(of: "--cache").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            run { try await recordedEchoTest(them: them, me: me, engine: engine, cache: cache) }
        } else if let i = args.firstIndex(of: "--selftest-echo") {
            let paths = Array(args[(i + 1)...].prefix { !$0.hasPrefix("--") })
            run { try await echoTest(paths, engine: engine) }
        } else if let i = args.firstIndex(of: "--selftest-download"), i + 1 < args.count {
            let name = args[i + 1]
            run { try await downloadTest(name) }
        } else if args.contains("--selftest-audio-clients") {
            run {
                for c in AudioProcesses.snapshot() {
                    out("pid \(c.pid) bundle=\(c.bundleID) mic=\(c.input) speakers=\(c.output)")
                }
            }
        } else if let i = args.firstIndex(of: "--selftest-enhance"), i + 2 < args.count {
            let provider = args[i + 1], path = args[i + 2]
            let context = args.firstIndex(of: "--context").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil }
            let model = args.firstIndex(of: "--model").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? ""
            run { try await enhanceTest(provider: provider, model: model, path: path, context: context) }
        }
    }

    private static func run(_ body: @escaping @Sendable () async throws -> Void) {
        Task.detached {
            do {
                try await body()
                out("SELFTEST OK")
                exit(0)
            } catch {
                out("SELFTEST ERROR: \(error.localizedDescription) | \(error)")
                exit(1)
            }
        }
    }

    static func out(_ s: String) {
        FileHandle.standardOutput.write(Data((s + "\n").utf8))
    }

    /// Draws Min in every pose, every page of the welcome guide, and Min in
    /// the main window (home, and the waiting moments), in light and dark, as
    /// the real windows show them (AppKit controls included).
    /// The guide runs in preview mode: nothing is asked for, downloaded,
    /// recorded or saved.
    @MainActor static func onboardingTest(_ dir: String) async throws {
        guard let app = AppModel.shared else { throw LLMError.notConfigured("No app model") }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        func write(_ image: NSImage?, _ name: String) throws {
            guard let tiff = image?.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw LLMError.notConfigured("Couldn't draw \(name)")
            }
            try png.write(to: folder.appendingPathComponent(name))
            out("drew \(name)")
        }

        // Min in each pose, at three moments.
        let sheet = VStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 10) {
                    ForEach(Array(Min.Pose.allCases.enumerated()), id: \.offset) { _, pose in
                        MinFigure(pose: pose, level: 0.4 + Double(row) * 0.25, thought: "text.bubble",
                                  t: 1.3 + Double(row) * 0.41, size: 150)
                            .frame(width: 175, height: 185)
                    }
                }
            }
        }
        .padding(20)
        .background(Brand.paper)
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        try write(renderer.nsImage, "min-poses.png")

        /// Draws a view the way a window shows it (AppKit controls included).
        func draw<V: View>(_ view: V, size: CGSize, dark: Bool, wait: Int = 1000, _ name: String) async throws {
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.environment(app))
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(wait))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw LLMError.notConfigured("Couldn't draw \(name)")
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            let image = NSImage(size: host.bounds.size)
            image.addRepresentation(rep)
            try write(image, name)
            window.orderOut(nil)
        }

        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            for step in Onboarding.Step.allCases {
                let guide = Onboarding(step: step, preview: true)
                if step == .listen || step == .done {
                    guide.micStatus = .authorized
                    guide.micHeard = true
                    guide.macAudio = .heard
                }
                try await draw(OnboardingView(guide: guide), size: OnboardingView.size, dark: dark,
                               wait: step == .done ? 1400 : 1000, "\(step.rawValue)-\(step)\(suffix).png")
            }

            // Min in the main window: home, and the moments it shows up in.
            let paper = Color(nsColor: .windowBackgroundColor)
            try await draw(HomeView().background(paper), size: CGSize(width: 760, height: 560), dark: dark,
                           "main-home\(suffix).png")
            let moments = HStack(alignment: .top, spacing: 0) {
                MinCallout(pose: .listen, level: 0.5, size: 120, title: "Listening…",
                           message: "The transcript appears here as people talk.")
                MinCallout(pose: .write, title: "Writing your notes…", message: "Long meeting — reading part 2 of 4…")
                MinCallout(pose: .think, thought: "waveform", message: "Telling speakers apart…")
                MinCallout(pose: .think, thought: "questionmark", title: "Ask about this meeting",
                           message: "Try “What did we agree on?” or “Draft a follow-up email.”")
            }
            .frame(width: 1240, height: 330)
            .background(paper)
            try await draw(moments, size: CGSize(width: 1240, height: 330), dark: dark, "main-moments\(suffix).png")
        }
    }

    /// The summary and action items picked out of each template's notes, the
    /// block's text, and adding it to event notes twice (it replaces itself
    /// and leaves the call link and anything written after it alone).
    /// Everything an integration sends, and each way of sending it: a webhook
    /// to a server on this Mac, commands (output, failure, stdin, environment),
    /// and the Shortcuts command line. Nothing leaves the Mac.
    static func integrationsTest(_ path: String?) async throws {
        func check(_ ok: Bool, _ what: String) throws {
            out((ok ? "ok    " : "FAIL  ") + what)
            if !ok { throw IntegrationRunner.Failure(what) }
        }
        var meeting = MeetingPayload.sample
        if let path {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            meeting = try decoder.decode(Meeting.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            out("meeting: \(meeting.displayTitle) · \(meeting.transcript.count) lines")
        }
        // Muse takes its key in a separate form. Grok Bot's request fits its
        // prompt link (1,000 characters, a 2,048-character URL) and decodes
        // back to itself.
        let relayAddress = "https://minutes-relay.mike-fad.workers.dev/u/abcdefghijklmnopqrstuvwxyz/mcp"
        let relayKey = "mnt_" + String(repeating: "x", count: 43)
        for agent in WebAgent.allCases {
            let prompt = agent.setupPrompt(address: relayAddress, token: relayKey)
            try check(prompt.contains(relayAddress), "\(agent.title): the setup prompt has the address")
            if agent == .muse {
                try check(!prompt.contains(relayKey) && prompt.contains("Add custom connector") && prompt.contains("Bearer"),
                          "Muse: the setup prompt directs the API key to the connector form")
            } else {
                try check(prompt.contains(relayKey), "\(agent.title): the setup prompt has the key")
            }
        }
        let grokPrompt = WebAgent.grokBot.setupPrompt(address: relayAddress, token: relayKey + " & ?=#+%")
        let grokLink = WebAgent.grokBot.appLink(prompt: grokPrompt)
        try check(grokPrompt.count <= 1000, "Grok Bot: the request fits its link (\(grokPrompt.count) characters)")
        try check(grokLink.map { $0.absoluteString.count <= 2048 && $0.scheme == "grokbot" && $0.path == "/v1/prompt" } == true,
                  "Grok Bot: grokbot://app/v1/prompt link (\(grokLink?.absoluteString.count ?? 0) characters)")
        let grokText = grokLink.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "text" }?.value }
        try check(grokText == grokPrompt && grokLink?.query?.contains("&") == false, "Grok Bot: the request survives the link, & ? = # + % included")
        try check(WebAgent.xai.appLink(prompt: "x") == nil, "only Grok Bot opens an app")
        let all = Integration.Content(notes: true, actionItems: true, transcript: true, myNotes: true)

        // Action items, from the notes' headings.
        let items = MeetingPayload.actionItems(in: """
            ## Summary
            - not an action
            ## Next steps
            - [ ] Sarah: send the draft
            - [x] Book the room
            1. Call Dan
            ### Later
            - Plan the offsite
            ## Decisions
            - Ship on Monday
            """)
        try check(items.map(\.text) == ["Sarah: send the draft", "Book the room", "Call Dan", "Plan the offsite"],
                  "action items: \(items.map(\.text))")
        try check(items.map(\.done) == [false, true, false, false], "checkboxes")

        // JSON: the parts asked for, and nothing else.
        let json = try MeetingPayload.json(meeting, content: all, instructions: "Draft a follow-up", trigger: .test)
        let object = try JSONSerialization.jsonObject(with: json) as? [String: Any] ?? [:]
        let body = object["meeting"] as? [String: Any] ?? [:]
        try check(object["type"] as? String == "minutes.meeting" && object["version"] as? Int == 1, "json type and version")
        try check(object["instructions"] as? String == "Draft a follow-up", "json instructions")
        try check(body["title"] as? String == meeting.displayTitle, "json title")
        try check((body["transcript"] as? [Any])?.count == meeting.transcript.count, "json transcript lines")
        let notesOnly = try MeetingPayload.json(meeting, content: Integration.Content(notes: true, actionItems: false), trigger: .test)
        let notesBody = (try JSONSerialization.jsonObject(with: notesOnly) as? [String: Any])?["meeting"] as? [String: Any] ?? [:]
        try check(notesBody["transcript"] == nil && notesBody["myNotes"] == nil && notesBody["actionItems"] == nil,
                  "json leaves out what isn't included: \(notesBody.keys.sorted())")
        out("json: \(json.count) bytes, keys \(body.keys.sorted().joined(separator: ", "))")

        // Markdown.
        let markdown = MeetingPayload.markdown(meeting, content: Integration.Content(notes: false, actionItems: true),
                                               instructions: "Make tasks")
        try check(markdown.hasPrefix("Make tasks") && markdown.contains(MeetingPayload.notice), "markdown starts with the ask and the notice")
        try check(!markdown.contains("## Transcript"), "markdown without the transcript")
        out("markdown:\n" + markdown.split(separator: "\n", omittingEmptySubsequences: false).prefix(14).map { "    " + $0 }.joined(separator: "\n"))
        try check(!MeetingPayload.hasContent(Meeting(), all), "an empty meeting has nothing to send")

        // Webhook addresses.
        for (url, allowed) in [("https://hooks.zapier.com/x", true), ("http://localhost:5678/webhook", true),
                               ("http://192.168.1.20/hook", true), ("http://n8n.local/hook", true),
                               ("http://example.com/hook", false), ("ftp://example.com", false), ("hooks.zapier.com", false),
                               ("http://172.32.0.1/", false), ("http://10.0.0.5/", true)] {
            try check(((try? IntegrationRunner.webhookURL(url)) != nil) == allowed, "webhook address \(url) \(allowed ? "allowed" : "refused")")
        }

        // A webhook to a server on this Mac.
        let server = try await LocalHTTPServer.start(reply: "{\"received\":true}")
        defer { server.stop() }
        var hook = Integration(kind: .webhook)
        hook.url = "http://127.0.0.1:\(server.port)/minutes"
        hook.content = all
        let sent = await IntegrationRunner.send(meeting, folder: nil, via: hook, trigger: .test)
        try check(sent.ok && sent.detail.contains("received"), "webhook sent: \(sent.detail)")
        let request = server.requests.first ?? ""
        try check(request.hasPrefix("POST /minutes "), "webhook method and path")
        try check(request.lowercased().contains("content-type: application/json"), "webhook content type")
        let posted = request.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        let postedObject = try JSONSerialization.jsonObject(with: Data(posted.utf8)) as? [String: Any]
        try check((postedObject?["meeting"] as? [String: Any])?["title"] as? String == meeting.displayTitle, "webhook body is the meeting")
        let refused = LocalHTTPServer.Status(code: 401)
        server.nextStatus = refused
        let denied = await IntegrationRunner.send(meeting, folder: nil, via: hook, trigger: .test)
        try check(!denied.ok && denied.detail.contains("401"), "webhook error: \(denied.detail)")
        server.nextStatus = LocalHTTPServer.Status(code: 302)
        let before = server.requests.count
        let redirected = await IntegrationRunner.send(meeting, folder: nil, via: hook, trigger: .test)
        try check(!redirected.ok && redirected.detail.contains("redirect") && server.requests.count == before + 1,
                  "a redirect isn't followed: \(redirected.detail)")

        // Commands: stdin, environment, output, failure.
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-integrations-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var command = Integration(kind: .command)
        command.format = .markdown
        command.content = all
        command.command = "cat > got.md; printf 'title=%s folder=%s' \"$MINUTES_MEETING_TITLE\" \"$(basename \"$MINUTES_MEETING_FOLDER\")\""
        let ran = await IntegrationRunner.send(meeting, folder: folder, via: command, trigger: .test)
        try check(ran.ok && ran.detail == "title=\(meeting.displayTitle) folder=\(folder.lastPathComponent)", "command output: \(ran.detail)")
        let got = (try? String(contentsOf: folder.appendingPathComponent("got.md"), encoding: .utf8)) ?? ""
        try check(got == MeetingPayload.markdown(meeting, content: all), "command got the meeting on stdin (\(got.count) chars)")
        command.format = .json
        command.command = "python3 -c 'import json,os,sys; a=json.load(sys.stdin); b=json.load(open(os.environ[\"MINUTES_PAYLOAD_FILE\"])); print(a==b, a[\"type\"])'"
        let parsed = await IntegrationRunner.send(meeting, folder: folder, via: command, trigger: .test)
        try check(parsed.ok && parsed.detail == "True minutes.meeting", "command JSON on stdin and in $MINUTES_PAYLOAD_FILE: \(parsed.detail)")
        command.command = "echo nope >&2; exit 3"
        let failed = await IntegrationRunner.send(meeting, folder: folder, via: command, trigger: .test)
        try check(!failed.ok && failed.detail.contains("code 3") && failed.detail.contains("nope"), "command failure: \(failed.detail)")
        let started = Date()
        let slow = try await IntegrationRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], in: folder, timeout: 1)
        try check(slow.status != 0 && Date().timeIntervalSince(started) < 10, "a command that runs too long is stopped: \(slow.stderr)")
        // ...with whatever it started.
        _ = try await IntegrationRunner.run(URL(fileURLWithPath: "/bin/zsh"), ["-c", "sleep 300 & echo $! > child.pid; wait"],
                                            in: folder, timeout: 1)
        try await Task.sleep(for: .milliseconds(300))
        let childPID = Int32((try? String(contentsOf: folder.appendingPathComponent("child.pid"), encoding: .utf8))?.trimmed ?? "") ?? 0
        try check(childPID > 0 && kill(childPID, 0) != 0, "a stopped command's children are stopped too (pid \(childPID))")

        // Shortcuts: the list, and a missing shortcut.
        let names = await IntegrationRunner.shortcutNames()
        out("shortcuts: \(names.count) found")
        var shortcut = Integration(kind: .shortcut)
        shortcut.shortcut = "Minutes self-test \(UUID().uuidString.prefix(6))"
        let missing = await IntegrationRunner.send(meeting, folder: nil, via: shortcut, trigger: .test)
        try check(!missing.ok, "a missing Shortcut fails: \(missing.detail.prefix(120))")

        // The sent log survives a save.
        var logged = meeting
        logged.sends = [SendRecord(integrationID: hook.id, name: "Zapier", automatic: true, ok: false, detail: "401")]
        logged.keepPrivate = true
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(Meeting.self, from: encoder.encode(logged))
        try check(back.sends.map(\.name) == ["Zapier"] && back.sends.first?.ok == false && back.sends.first?.automatic == true
                  && back.sends.first?.integrationID == hook.id && back.keepPrivate, "sent log and keepPrivate saved")
        let old = try decoder.decode(Meeting.self, from: Data(#"{"title":"Old","sends":[{"name":"x"}]}"#.utf8))
        try check(old.sends.count == 1 && !old.keepPrivate, "old or partial sent logs still load")
        let settings = try JSONDecoder().decode([Integration].self, from: Data(#"[{"kind":"carrier-pigeon","name":"x"},{"kind":"command"}]"#.utf8))
        try check(settings.map(\.kind) == [.webhook, .command], "unknown integration kinds load as webhooks")
    }

    /// The MCP server as agents use it: this binary started with --mcp on a
    /// throwaway meetings folder, spoken to over stdin/stdout, in both the
    /// older (initialize) and stateless (2026-07-28) protocol.
    /// The relay end to end: this app connected to a running relay (a local
    /// `wrangler dev` of minutes-relay), agents asking over HTTP, on
    /// throwaway meetings.
    static func relayTest(_ base: URL) async throws {
        func check(_ ok: Bool, _ what: String) throws {
            out((ok ? "ok    " : "FAIL  ") + what)
            if !ok { throw IntegrationRunner.Failure(what) }
        }
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-relay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appendingPathComponent("Meetings")
        try FileManager.default.createDirectory(at: meetings, withIntermediateDirectories: true)
        var meeting = MeetingPayload.sample
        meeting.id = UUID()
        meeting.title = "Roadmap with Grok"
        meeting.createdAt = Date().addingTimeInterval(-3600)
        let folder = meetings.appendingPathComponent(meeting.id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(meeting).write(to: folder.appendingPathComponent("meeting.json"))

        let identity = RelayIdentity.random(base: base)
        let relay = await AgentRelay(test: .init(identity: identity, environment: ["MINUTES_MCP_TEST": root.path]))
        func waitFor(_ what: String, seconds: Double = 15, _ condition: @MainActor () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(seconds)
            while !(await condition()) {
                guard Date() < deadline else { throw IntegrationRunner.Failure("Timed out waiting for: \(what)") }
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        let session = URLSession(configuration: .ephemeral)
        func post(_ body: Any, token: String?, raw: Data? = nil, method: String = "POST") async throws -> (status: Int, json: [String: Any], headers: [AnyHashable: Any]) {
            var request = URLRequest(url: identity.address)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            if method == "POST" { request.httpBody = try raw ?? JSONSerialization.data(withJSONObject: body) }
            let (data, response) = try await session.data(for: request)
            let http = response as! HTTPURLResponse
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return (http.statusCode, json, http.allHeaderFields)
        }
        let modernMeta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                         "io.modelcontextprotocol/clientInfo": ["name": "selftest-web", "version": "1"]]
        func call(_ tool: String, _ args: [String: Any] = [:], id: Any = 1, token: String) async throws -> (status: Int, result: [String: Any], text: String) {
            let reply = try await post(["jsonrpc": "2.0", "id": id, "method": "tools/call",
                                        "params": ["name": tool, "arguments": args, "_meta": modernMeta]], token: token)
            let result = reply.json["result"] as? [String: Any] ?? [:]
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            return (reply.status, result, text)
        }

        // Connect, add a connector.
        await relay.start()
        try await waitFor("connected") { relay.state == .connected }
        try check(true, "the app connects to the relay")
        let token = await relay.addConnector(named: "Grok Bot")
        try await waitFor("tokens saved") { relay.tokensSaved }
        try check(token.hasPrefix("mnt_") && token.count > 40, "a connector gets a token")

        // Who gets in.
        let anonymous = try await post(["jsonrpc": "2.0", "id": 1, "method": "ping"], token: nil)
        try check(anonymous.status == 401 && (anonymous.headers["Www-Authenticate"] as? String ?? anonymous.headers["WWW-Authenticate"] as? String ?? "").contains("Bearer"),
                  "no token: 401 with WWW-Authenticate (\(anonymous.status))")
        let wrong = try await post(["jsonrpc": "2.0", "id": 1, "method": "ping"], token: "mnt_" + AgentRelay.randomSecret())
        try check(wrong.status == 401, "a wrong token: 401")

        // Both protocol eras through the relay.
        let discover = try await post(["jsonrpc": "2.0", "id": "d1", "method": "server/discover", "params": ["_meta": modernMeta]], token: token)
        try check(discover.status == 200 && discover.json["id"] as? String == "d1"
                  && ((discover.json["result"] as? [String: Any])?["supportedVersions"] as? [String]) == MCPServer.modernVersions,
                  "server/discover, with the agent's own id back")
        let hello = try await post(["jsonrpc": "2.0", "id": 7, "method": "initialize",
                                    "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "legacy-web"]]], token: token)
        try check((hello.json["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18", "initialize (older clients)")
        let note = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], token: token)
        try check(note.status == 202, "a notification: 202 (\(note.status))")

        let list = try await call("list_meetings", token: token)
        let titles = (list.result["structuredContent"] as? [String: Any])?["meetings"] as? [[String: Any]] ?? []
        try check(list.status == 200 && titles.first?["title"] as? String == "Roadmap with Grok", "list_meetings through the relay")
        let full = try await call("get_meeting", ["id": meeting.id.uuidString], token: token)
        try check(full.text.contains("# Roadmap with Grok") && full.text.contains(MeetingPayload.notice), "get_meeting, with the notice")

        // Several at once, each answered with its own id.
        let ids = Array(1...6)
        let answers = try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            for id in ids {
                group.addTask {
                    let r = try await post(["jsonrpc": "2.0", "id": id, "method": "ping", "params": ["_meta": modernMeta]], token: token)
                    return (id, (r.json["id"] as? NSNumber)?.intValue ?? -1)
                }
            }
            var all: [(Int, Int)] = []
            for try await pair in group { all.append(pair) }
            return all
        }
        try check(answers.count == ids.count && answers.allSatisfy { $0.0 == $0.1 }, "6 requests at once, each gets its own answer")

        // Not MCP over GET, nothing too large, no batches.
        let get = try await post([:], token: token, method: "GET")
        try check(get.status == 405, "GET: 405")
        // Refused before it's read: a 413, or the connection closed mid-upload.
        let hugeStatus = (try? await post([:], token: token, raw: Data(count: (1 << 20) + 10)))?.status
        try check(hugeStatus == nil || hugeStatus == 413, "a request over 1 MiB is refused (\(hugeStatus.map(String.init) ?? "connection closed"))")
        let batch = try await post([["jsonrpc": "2.0", "id": 1, "method": "ping"]], token: token)
        try check((batch.json["error"] as? [String: Any])?["code"] as? Int == -32600, "a batch is refused")

        // The access log names the connector, not what the agent calls itself.
        let ledger = AgentLedger.load(AgentPaths(meetings: meetings, data: root))
        try check(ledger?.clients["Grok Bot"] != nil && ledger?.clients["selftest-web"] == nil,
                  "the access log has the connector's name: \(ledger?.clients.keys.sorted() ?? [])")

        // Someone else can't take the address.
        var thief = URLRequest(url: identity.socketURL)
        thief.setValue("Bearer \(AgentRelay.randomSecret())", forHTTPHeaderField: "Authorization")
        let stolen = session.webSocketTask(with: thief)
        stolen.resume()
        let refused: Bool
        do {
            _ = try await stolen.receive()
            refused = false
        } catch {
            refused = (stolen.response as? HTTPURLResponse)?.statusCode == 401
        }
        try check(refused, "another Mac's secret can't connect to the address")
        try check(await relay.state == .connected, "and this Mac stays connected")

        // While the Mac is away.
        await relay.stop()
        try await Task.sleep(for: .milliseconds(500))
        let away = try await call("list_meetings", token: token)
        try check(away.status == 200 && away.result["isError"] as? Bool == true && away.text.contains("isn't reachable"),
                  "Mac away: the tool call says so (\(away.text.prefix(60)))")
        let awayDiscover = try await post(["jsonrpc": "2.0", "id": 2, "method": "server/discover"], token: token)
        try check((awayDiscover.json["error"] as? [String: Any])?["message"] as? String != nil, "Mac away: other requests get an error")
        let awayWrong = try await post(["jsonrpc": "2.0", "id": 1, "method": "ping"], token: "mnt_nope")
        try check(awayWrong.status == 401, "Mac away: a wrong token is still turned away")

        // Back, then a connector removed.
        await relay.start()
        try await waitFor("connected again") { relay.state == .connected }
        let back = try await call("list_meetings", token: token)
        try check(back.result["isError"] as? Bool != true, "reconnected")
        let second = await relay.addConnector(named: "Grok Bot")
        try check(await relay.connectors.last?.name == "Grok Bot 2", "a second connector with the same name is numbered")
        let first = await relay.connectors.first!.id
        await relay.removeConnector(first)
        try await waitFor("tokens saved after removing") { relay.tokensSaved }
        let removed = try await post(["jsonrpc": "2.0", "id": 1, "method": "ping"], token: token)
        try check(removed.status == 401, "a removed connector's token stops working")
        let still = try await post(["jsonrpc": "2.0", "id": 1, "method": "ping", "params": ["_meta": modernMeta]], token: second)
        try check(still.status == 200, "the other connector keeps working")

        // A new address: the old one is forgotten by the relay.
        let oldAddress = identity.address
        await relay.newAddress()
        try await waitFor("connected at the new address") { relay.state == .connected }
        let newAddress = await relay.address
        let leftOver = await relay.connectors
        try check(newAddress != oldAddress && leftOver.isEmpty, "a new address, without connectors")
        var reclaim = URLRequest(url: identity.socketURL)
        reclaim.setValue("Bearer \(AgentRelay.randomSecret())", forHTTPHeaderField: "Authorization")
        let reclaimed = session.webSocketTask(with: reclaim)
        reclaimed.resume()
        reclaimed.sendPing { _ in }
        try await Task.sleep(for: .milliseconds(500))
        try check((reclaimed.response as? HTTPURLResponse)?.statusCode == 101, "the old address was given up")
        reclaimed.cancel(with: .normalClosure, reason: nil)
        await relay.stop()
    }

    static func mcpTest() async throws {
        func check(_ ok: Bool, _ what: String) throws {
            out((ok ? "ok    " : "FAIL  ") + what)
            if !ok { throw IntegrationRunner.Failure(what) }
        }
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-mcp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let meetings = root.appendingPathComponent("Meetings")
        try FileManager.default.createDirectory(at: meetings, withIntermediateDirectories: true)
        let paths = AgentPaths(meetings: meetings, data: root)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func save(_ m: Meeting, modified: Date) throws {
            let folder = meetings.appendingPathComponent(m.id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("meeting.json")
            try encoder.encode(m).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        let day: TimeInterval = 86_400
        var old = MeetingPayload.sample
        old.id = UUID()
        old.title = "Budget review"
        old.createdAt = Date().addingTimeInterval(-30 * day)
        old.attendees = ["Dana Ortiz"]
        old.voices = [Voice(id: 1, name: "Dana Ortiz")]
        old.transcript = [TranscriptSegment(speaker: .them, start: 4, end: 9, text: "The budget for Q3 is tight.", voice: 1),
                          TranscriptSegment(speaker: .me, start: 10, end: 12, text: "Then we cut the offsite.")]
        old.enhancedNotes = "## Summary\n\nWe went over the Q3 budget.\n\n## Action Items\n\n- [ ] Dana: send the budget sheet\n- [x] Me: cancel the offsite"
        var recent = MeetingPayload.sample
        recent.id = UUID()
        recent.title = "Pricing sync"
        recent.createdAt = Date().addingTimeInterval(-1 * day)
        recent.enhancedNotes = "## Summary\n\nPricing goes up in March.\n\n## Next Steps\n\n- [ ] Sarah: draft the pricing page"
        var secret = MeetingPayload.sample
        secret.id = UUID()
        secret.title = "Private one-on-one"
        secret.createdAt = Date().addingTimeInterval(-2 * day)
        secret.keepPrivate = true
        var live = MeetingPayload.sample
        live.id = UUID()
        live.title = "Live standup"
        live.createdAt = Date().addingTimeInterval(-600)
        live.enhancedNotes = nil
        try save(old, modified: old.createdAt)
        try save(recent, modified: recent.createdAt.addingTimeInterval(3600))
        try save(secret, modified: secret.createdAt)
        let liveSaved = Date()
        try save(live, modified: liveSaved)
        // The app is "recording" the live one (our own pid stands in for the app's).
        AgentStatus(recording: live.id).write(paths)

        let client = try MCPTestClient(folder: root)
        defer { client.stop() }

        // Older protocol: initialize first.
        let hello = try client.request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                                      "clientInfo": ["name": "selftest-legacy", "version": "1.0"]])
        let helloResult = hello["result"] as? [String: Any] ?? [:]
        try check(helloResult["protocolVersion"] as? String == "2025-06-18", "initialize agrees on 2025-06-18")
        try check((helloResult["serverInfo"] as? [String: Any])?["name"] as? String == "minutes", "server name")
        try check(helloResult["instructions"] as? String != nil, "instructions")
        client.notify("notifications/initialized")
        let unknownVersion = try client.request("initialize", ["protocolVersion": "1999-01-01", "capabilities": [:], "clientInfo": ["name": "selftest-legacy"]])
        try check((unknownVersion["result"] as? [String: Any])?["protocolVersion"] as? String == MCPServer.legacyVersions[0],
                  "an unknown version gets the newest older one")

        let list = try client.request("tools/list", [:])
        let tools = ((list["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let names = tools.compactMap { $0["name"] as? String }
        try check(names.count == 7, "7 tools: \(names.joined(separator: ", "))")
        try check(tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true }, "every tool is read-only")

        func call(_ tool: String, _ args: [String: Any] = [:], meta: [String: Any]? = nil) throws -> (body: [String: Any], text: String, error: Bool) {
            var params: [String: Any] = ["name": tool, "arguments": args]
            if let meta { params["_meta"] = meta }
            let reply = try client.request("tools/call", params)
            let result = reply["result"] as? [String: Any] ?? [:]
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            return (result["structuredContent"] as? [String: Any] ?? [:], text, result["isError"] as? Bool ?? false)
        }

        let all = try call("list_meetings")
        let listed = (all.body["meetings"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        try check(listed == ["Live standup", "Pricing sync", "Budget review"], "list_meetings, newest first, no private one: \(listed)")
        let states = (all.body["meetings"] as? [[String: Any]] ?? []).compactMap { $0["status"] as? String }
        try check(states == ["recording", "ready", "ready"], "statuses \(states)")
        let budgetRow = (all.body["meetings"] as? [[String: Any]] ?? []).last ?? [:]
        try check(budgetRow["summary"] as? String == "We went over the Q3 budget." && budgetRow["actionItems"] as? Int == 2,
                  "summary line and action item count: \(budgetRow["summary"] ?? "")")
        let byPerson = try call("list_meetings", ["person": "dana"])
        try check((byPerson.body["meetings"] as? [Any])?.count == 1, "list_meetings by person")
        let byWords = try call("list_meetings", ["query": "offsite budget"])
        try check((byWords.body["meetings"] as? [[String: Any]])?.first?["title"] as? String == "Budget review", "list_meetings by words")
        let paged = try call("list_meetings", ["limit": 2])
        try check(paged.body["nextOffset"] as? Int == 2, "paging")
        let badDate = try call("list_meetings", ["since": "last tuesday-ish"])
        try check(badDate.error && badDate.text.contains("ISO 8601"), "a date it can't read is explained")
        let lastWeek = try call("list_meetings", ["since": "7d"])
        try check((lastWeek.body["meetings"] as? [Any])?.count == 2, "since 7d")
        let dayOnly = DateFormatter()
        dayOnly.dateFormat = "yyyy-MM-dd"
        let untilDay = try call("list_meetings", ["until": dayOnly.string(from: recent.createdAt)])
        let untilTitles = (untilDay.body["meetings"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        try check(untilTitles == ["Pricing sync", "Budget review"], "until a day includes that whole day: \(untilTitles)")
        try check(all.body["notice"] as? String == MeetingPayload.notice, "list_meetings carries the notice")

        let meeting = try call("get_meeting", ["id": old.id.uuidString])
        try check(!meeting.error && meeting.text.contains("# Budget review") && meeting.text.contains("The budget for Q3 is tight.")
                  && meeting.text.contains("**Dana Ortiz**") && meeting.text.contains(MeetingPayload.notice),
                  "get_meeting as Markdown with names and the notice")
        let notesOnly = try call("get_meeting", ["id": old.id.uuidString, "parts": ["notes"]])
        try check(!notesOnly.text.contains("The budget for Q3 is tight."), "get_meeting with only the notes")
        let asJSON = try call("get_meeting", ["id": old.id.uuidString, "format": "json"])
        try check(((asJSON.body["meeting"] as? [String: Any])?["actionItems"] as? [Any])?.count == 2 && asJSON.body["trigger"] as? String == "agent",
                  "get_meeting as JSON")
        let livePart = try call("get_meeting", ["id": live.id.uuidString])
        try check(livePart.text.contains("being recorded now"), "get_meeting on the meeting being recorded")
        let hidden = try call("get_meeting", ["id": secret.id.uuidString])
        try check(hidden.error, "a private meeting can't be read")
        let cut = try call("get_meeting", ["id": old.id.uuidString, "max_transcript_chars": 1000, "parts": ["transcript"]])
        try check(!cut.error, "max_transcript_chars")

        let found = try call("search", ["query": "budget"])
        let places = (found.body["hits"] as? [[String: Any]] ?? []).compactMap { $0["in"] as? String }
        try check(places.contains("transcript") && places.contains("notes") && places.contains("title"), "search finds title, notes and transcript: \(places)")
        let line = (found.body["hits"] as? [[String: Any]] ?? []).first { $0["in"] as? String == "transcript" } ?? [:]
        try check(line["speaker"] as? String == "Dana Ortiz" && line["at"] as? String == "00:04", "a transcript hit has speaker and time")
        let nothing = try call("search", ["query": "one-on-one"])
        try check(nothing.body["total"] as? Int == 0, "search never finds a private meeting")

        let actions = try call("list_action_items")
        let open = (actions.body["actionItems"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try check(open == ["Sarah: draft the pricing page", "Dana: send the budget sheet"], "open action items, newest meeting first: \(open)")
        let danas = try call("list_action_items", ["person": "Dana", "include_done": true])
        try check((danas.body["actionItems"] as? [Any])?.count == 1, "action items for a person")

        let people = try call("list_people")
        let peopleNames = (people.body["people"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        try check(peopleNames.contains("Dana Ortiz") && peopleNames.contains("Sarah Chen"), "list_people: \(peopleNames)")
        let status = try call("recording_status")
        try check((status.body["recording"] as? [String: Any])?["title"] as? String == "Live standup", "recording_status")

        // What's new: remembered per agent.
        func titles(_ r: (body: [String: Any], text: String, error: Bool)) -> [String] {
            (r.body["meetings"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        }
        let first = try call("get_new_meetings", ["detail": "notes"])
        try check(titles(first) == ["Pricing sync"], "first get_new_meetings: the last 7 days, ready only: \(titles(first))")
        try check(((first.body["pending"] as? [[String: Any]])?.first?["title"] as? String) == "Live standup", "the recording one is pending")
        try check((first.body["meetings"] as? [[String: Any]])?.first?["notes"] as? String != nil, "detail=notes adds the notes")
        try check(titles(try call("get_new_meetings")).isEmpty, "asking again: nothing new")
        try save(recent, modified: Date())
        try check(titles(try call("get_new_meetings", ["peek": true])).isEmpty,
                  "a save that changes nothing agents see (its readable files, its send log) isn't an update")
        recent.enhancedNotes = (recent.enhancedNotes ?? "") + "\n- [ ] Sam: check the competitors' prices"
        try save(recent, modified: Date())
        let peeked = try call("get_new_meetings", ["peek": true])
        try check(titles(peeked) == ["Pricing sync"] && (peeked.body["meetings"] as? [[String: Any]])?.first?["change"] as? String == "updated",
                  "a changed meeting comes back as updated (peek)")
        try check(titles(try call("get_new_meetings")) == ["Pricing sync"], "peek didn't mark it")
        try check(titles(try call("get_new_meetings")).isEmpty, "now it's marked")
        let mine = try call("get_new_meetings", ["since": AgentLibrary.iso(Date().addingTimeInterval(-60 * day))])
        try check(titles(mine) == ["Budget review", "Pricing sync"] && mine.body["remembered"] as? Bool == false,
                  "since: the agent keeps track itself, oldest change first: \(titles(mine))")
        let cursorDate = AgentLibrary.date(mine.body["cursor"] as? String)
        try check(cursorDate != nil && cursorDate! < liveSaved,
                  "the cursor stays before the meeting still recording: \(mine.body["cursor"] ?? "")")
        let pageOne = try call("get_new_meetings", ["since": AgentLibrary.iso(Date().addingTimeInterval(-60 * day)), "limit": 1])
        let pageTwo = try call("get_new_meetings", ["since": pageOne.body["cursor"] as? String ?? "", "limit": 1])
        try check(titles(pageOne) == ["Budget review"] && pageOne.body["more"] as? Bool == true && titles(pageTwo) == ["Pricing sync"],
                  "since with more: the cursor picks up after the last one given: \(titles(pageOne)) then \(titles(pageTwo))")
        // A pending meeting saved before them doesn't hold the pages back.
        try save(live, modified: old.createdAt.addingTimeInterval(-day))
        let heldOne = try call("get_new_meetings", ["since": AgentLibrary.iso(Date().addingTimeInterval(-60 * day)), "limit": 1])
        let heldTwo = try call("get_new_meetings", ["since": heldOne.body["cursor"] as? String ?? "", "limit": 1])
        let heldCursor = AgentLibrary.date(heldTwo.body["cursor"] as? String)
        try check(titles(heldOne) == ["Budget review"] && titles(heldTwo) == ["Pricing sync"] && heldTwo.body["more"] as? Bool == false
                  && heldCursor != nil && heldCursor! < old.createdAt.addingTimeInterval(-day),
                  "an older pending meeting: pages still move on, the last cursor waits for it: \(titles(heldOne)) then \(titles(heldTwo))")
        try save(live, modified: liveSaved)
        // The recording ends: it turns up.
        AgentStatus(recording: nil).write(paths)
        try save(live, modified: Date())
        try check(titles(try call("get_new_meetings")) == ["Live standup"], "a finished recording turns up")

        // Stateless protocol (2026-07-28) on the same connection.
        let modernMeta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                         "io.modelcontextprotocol/clientInfo": ["name": "selftest-modern", "version": "2"],
                                         "io.modelcontextprotocol/clientCapabilities": [:]]
        let discover = try client.request("server/discover", ["_meta": modernMeta])
        let found2 = discover["result"] as? [String: Any] ?? [:]
        try check((found2["supportedVersions"] as? [String]) == MCPServer.modernVersions && found2["resultType"] as? String == "complete"
                  && found2["ttlMs"] != nil && found2["cacheScope"] as? String == "public", "server/discover")
        let modernList = try client.request("tools/list", ["_meta": modernMeta])
        try check((modernList["result"] as? [String: Any])?["resultType"] as? String == "complete", "tools/list (stateless) has resultType")
        let modernCall = try client.request("tools/call", ["name": "list_meetings", "arguments": ["limit": 1], "_meta": modernMeta])
        let modernResult = modernCall["result"] as? [String: Any] ?? [:]
        try check(modernResult["resultType"] as? String == "complete"
                  && ((modernResult["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any])?["name"] as? String == "minutes",
                  "tools/call (stateless) with serverInfo")
        var badMeta = modernMeta
        badMeta["io.modelcontextprotocol/protocolVersion"] = "1900-01-01"
        let unsupported = try client.request("tools/list", ["_meta": badMeta])
        try check((unsupported["error"] as? [String: Any])?["code"] as? Int == -32022, "an unsupported version: -32022")
        let discoverAnyway = try client.request("server/discover", ["_meta": badMeta])
        try check(((discoverAnyway["result"] as? [String: Any])?["supportedVersions"] as? [String]) == MCPServer.modernVersions,
                  "server/discover answers whatever version is asked, to say which there are")
        let missing = try client.request("nope/nothing", [:])
        try check((missing["error"] as? [String: Any])?["code"] as? Int == -32601, "unknown method: -32601")
        let unknownTool = try client.request("tools/call", ["name": "delete_everything", "arguments": [:]])
        try check((unknownTool["error"] as? [String: Any])?["code"] as? Int == -32602, "unknown tool: -32602")
        let garbage = try client.raw("this is not json")
        try check((garbage["error"] as? [String: Any])?["code"] as? Int == -32700, "garbage: -32700")

        // The ledger: both agents, their requests and the log; blocking.
        let ledger = AgentLedger.read(paths)
        try check(ledger.clients["selftest-legacy"]?.requests ?? 0 > 10 && ledger.clients["selftest-modern"] != nil,
                  "the ledger knows both agents: \(ledger.clients.keys.sorted())")
        try check(ledger.log.contains { $0.tool == "get_meeting" && $0.meetings == [old.id.uuidString] }, "the access log names what was read")
        AgentLedger.update(paths) { $0.clients["selftest-legacy"]?.blocked = true }
        let blocked = try call("list_meetings")
        try check(blocked.error && blocked.text.contains("blocked"), "a blocked agent gets nothing")
        let other = try call("list_meetings", meta: modernMeta)
        try check(!other.error, "other agents still can")
        // A ledger it can't read: nothing shared, and the file left alone.
        let goodLedger = try Data(contentsOf: paths.ledger)
        try Data("{ broken".utf8).write(to: paths.ledger)
        let unreadable = try call("list_meetings", meta: modernMeta)
        try check(unreadable.error && unreadable.text.contains("Agents.json")
                  && (try Data(contentsOf: paths.ledger)) == Data("{ broken".utf8), "an unreadable Agents.json: nothing shared, left as it was")
        try Data(#"{"clients":{"blocked-one":{"name":"blocked-one","blocked":"yes"}}}"#.utf8).write(to: paths.ledger)
        let malformed = try call("list_meetings", meta: modernMeta)
        try check(malformed.error && malformed.text.contains("Agents.json"), "an agent entry that doesn't read back: nothing shared")
        try goodLedger.write(to: paths.ledger)
        let mode = PrivateFile.mode(of: paths.ledger)
        _ = try call("list_meetings", meta: modernMeta)
        try check(PrivateFile.mode(of: paths.ledger) == 0o600, "Agents.json is private (was \(String(mode ?? 0, radix: 8)))")

        // Access off: nothing at all.
        let off = try MCPTestClient(folder: root, environment: ["MINUTES_MCP_TEST_ACCESS": "0"])
        defer { off.stop() }
        _ = try off.request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "x"]])
        let refused = try off.request("tools/call", ["name": "list_meetings", "arguments": [:]])
        let refusedResult = refused["result"] as? [String: Any] ?? [:]
        try check(refusedResult["isError"] as? Bool == true, "with access off, tools refuse")
        // Transcripts off: notes yes, transcript no.
        let noTranscripts = try MCPTestClient(folder: root, environment: ["MINUTES_MCP_TEST_TRANSCRIPTS": "0"])
        defer { noTranscripts.stop() }
        _ = try noTranscripts.request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "y"]])
        let notesNoLines = try noTranscripts.request("tools/call", ["name": "get_meeting", "arguments": ["id": old.id.uuidString]])
        let notesText = (((notesNoLines["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        try check(notesText.contains("Q3 budget") && !notesText.contains("The budget for Q3 is tight."), "with transcripts off, get_meeting has notes only")

        // Connecting agent apps: their other settings are kept.
        let config = root.appendingPathComponent("claude_desktop_config.json")
        try Data(#"{"mcpServers":{"other":{"command":"/bin/echo"}},"theme":"dark"}"#.utf8).write(to: config)
        try AgentSetup.connect(.claudeDesktop, file: config)
        try check(AgentSetup.isConnected(.claudeDesktop, file: config), "connect: Minutes is in the config")
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any] ?? [:]
        try check(written["theme"] as? String == "dark" && (written["mcpServers"] as? [String: Any])?["other"] != nil, "connect keeps the rest")
        try check(FileManager.default.fileExists(atPath: config.path + ".before-minutes"), "connect keeps a copy of the file as it was")
        try AgentSetup.disconnect(.claudeDesktop, file: config)
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any] ?? [:]
        try check(!AgentSetup.isConnected(.claudeDesktop, file: config) && (after["mcpServers"] as? [String: Any])?["other"] != nil,
                  "disconnect removes only Minutes")
        try Data("{ not json".utf8).write(to: config)
        try check((try? AgentSetup.connect(.claudeDesktop, file: config)) == nil
                  && String(decoding: try Data(contentsOf: config), as: UTF8.self) == "{ not json", "a config it can't read is left alone")

        // ChatGPT / Codex TOML config: preserves comments & other tables.
        let toml = root.appendingPathComponent("config.toml")
        let originalTOML = """
        # User settings
        model = "gpt-5"

        [mcp_servers.other]
        command = "/bin/echo"
        args = ["hi"]
        """
        try Data(originalTOML.utf8).write(to: toml)
        try AgentSetup.connect(.chatGPT, file: toml)
        try check(AgentSetup.isConnected(.chatGPT, file: toml), "chatGPT TOML: Minutes is connected")
        let tomlText = String(decoding: try Data(contentsOf: toml), as: UTF8.self)
        try check(tomlText.contains("# User settings") && tomlText.contains("[mcp_servers.other]") && tomlText.contains("[mcp_servers.\(AgentSetup.serverName)]"),
                  "chatGPT TOML: keeps existing settings and comments")
        try check(FileManager.default.fileExists(atPath: toml.path + ".before-minutes"), "chatGPT TOML: keeps .before-minutes backup")
        // Reconnecting replaces cleanly without duplicating the table.
        try AgentSetup.connect(.chatGPT, file: toml)
        let reconnectedTOML = String(decoding: try Data(contentsOf: toml), as: UTF8.self)
        try check(reconnectedTOML.components(separatedBy: "[mcp_servers.\(AgentSetup.serverName)]").count == 2, "chatGPT TOML: reconnect does not duplicate")
        try AgentSetup.disconnect(.chatGPT, file: toml)
        let afterTOML = String(decoding: try Data(contentsOf: toml), as: UTF8.self)
        try check(!AgentSetup.isConnected(.chatGPT, file: toml) && afterTOML.contains("[mcp_servers.other]") && afterTOML.contains("# User settings"),
                  "chatGPT TOML: disconnect removes only Minutes")

        // Muse Code JSON config: keeps schema_version & sets type=stdio.
        let museCfg = root.appendingPathComponent("muse-settings.json")
        try AgentSetup.connect(.museCode, file: museCfg)
        try check(AgentSetup.isConnected(.museCode, file: museCfg), "museCode JSON: Minutes is connected")
        let museWritten = try JSONSerialization.jsonObject(with: Data(contentsOf: museCfg)) as? [String: Any] ?? [:]
        let museEntry = (museWritten["mcpServers"] as? [String: Any])?[AgentSetup.serverName] as? [String: Any]
        try check(museWritten["schema_version"] as? Int == 1 && museEntry?["type"] as? String == "stdio",
                  "museCode JSON: has schema_version=1 and type=stdio")
        try AgentSetup.disconnect(.museCode, file: museCfg)
        try check(!AgentSetup.isConnected(.museCode, file: museCfg), "museCode JSON: disconnect removes Minutes")
        out("claude code: " + AgentSetup.snippet(.claudeCode))
    }

    @MainActor static func settingsRender(_ dir: String) async throws {
        guard let app = AppModel.shared else { throw LLMError.notConfigured("No app model") }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "com.devenio.Minutes.settings-test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw LLMError.notConfigured("Couldn't create temporary settings")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        func sidebar(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = sidebar(in: child) { return table }
            }
            return nil
        }

        func click(_ row: Int, in table: NSTableView, window: NSWindow) throws {
            let bounds = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                    throw LLMError.notConfigured("Couldn't click Settings row \(row)")
                }
                NSApp.postEvent(event, atStart: false)
            }
        }

        let pages = SettingsPage.allCases
        defaults.set(SettingsPage.integrations.rawValue, forKey: SettingsView.tabKey)
        for dark in [false, true] {
            let size = CGSize(width: 900, height: 680)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: SettingsView()
                .defaultAppStorage(defaults)
                .environment(app)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(1200))
            guard let table = sidebar(in: host) else {
                throw LLMError.notConfigured("Missing Settings sidebar")
            }
            let rows = (0..<table.numberOfRows).filter { row in
                table.rowView(atRow: row, makeIfNecessary: true)?.isGroupRowStyle == false
            }
            guard rows.count == pages.count else {
                throw LLMError.notConfigured("Found \(rows.count) Settings pages, expected \(pages.count)")
            }
            guard table.selectedRow == rows.last, window.title == SettingsPage.integrations.title else {
                throw LLMError.notConfigured("Settings didn't open with Send to selected")
            }
            for (row, page) in zip(rows, pages) {
                try click(row, in: table, window: window)
                try await Task.sleep(for: .milliseconds(500))
                let selected = defaults.string(forKey: SettingsView.tabKey)
                guard table.selectedRow == row, selected == page.rawValue, window.title == page.title else {
                    throw LLMError.notConfigured("Clicked \(page.title) but got row \(table.selectedRow), page \(selected ?? "none"), title \(window.title)")
                }
                let name = "settings-\(page.rawValue)\(dark ? "-dark" : "").png"
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw LLMError.notConfigured("Couldn't draw \(name)")
                }
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]) else {
                    throw LLMError.notConfigured("Couldn't draw \(name)")
                }
                try png.write(to: folder.appendingPathComponent(name))
                out("wrote \(name)")
            }
        }
    }

    /// Settings › Integrations and the Send sheet, light and dark, with
    /// made-up integrations (nothing saved).
    @MainActor static func integrationsRender(_ dir: String) async throws {
        guard let app = AppModel.shared else { throw LLMError.notConfigured("No app model") }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var zap = Integration(kind: .webhook)
        zap.name = "Zapier → Slack"
        zap.url = "https://hooks.zapier.com/hooks/catch/123/abc"
        zap.headerName = "Authorization"
        zap.automatic = true
        var claude = Integration(kind: .command)
        claude.name = "Claude follow-up email"
        claude.command = "claude -p \"Draft a follow-up email from these notes\""
        claude.format = .markdown
        claude.content.transcript = true
        claude.instructions = "Draft a follow-up email to everyone who attended."
        var shortcut = Integration(kind: .shortcut)
        shortcut.shortcut = "Ask ChatGPT"
        shortcut.format = .markdown
        let saved = app.integrations
        app.integrations = IntegrationStore(preview: [claude, zap, shortcut])
        defer { app.integrations = saved }

        func draw<V: View>(_ view: V, size: CGSize, dark: Bool, _ name: String) async throws {
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.environment(app).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: size)
            window.contentView = host
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(1200))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw LLMError.notConfigured("Couldn't draw \(name)")
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: folder.appendingPathComponent(name))
            window.orderOut(nil)
            out("wrote \(name)")
        }

        let address = "https://minutes-relay.mike-fad.workers.dev/u/abcdefghijklmnopqrstuvwxyz/mcp"
        let sampleLedger = AgentLedger(
            clients: [
                "claude-ai": AgentLedger.Client(name: "claude-ai", firstSeen: Date().addingTimeInterval(-86400 * 3), lastSeen: Date().addingTimeInterval(-180), requests: 12),
                "Grok Bot": AgentLedger.Client(name: "Grok Bot", firstSeen: Date().addingTimeInterval(-3600), lastSeen: Date().addingTimeInterval(-900), requests: 4),
            ],
            log: [
                AgentLedger.Entry(date: Date().addingTimeInterval(-900), client: "Grok Bot", tool: "list_meetings", detail: "since=7d", meetings: ["1", "2", "3"]),
                AgentLedger.Entry(date: Date().addingTimeInterval(-180), client: "claude-ai", tool: "search", detail: "q=\"pricing\"", meetings: ["1"]),
            ]
        )
        let sampleAgentsState = AgentsSettingsView.PreviewState(
            access: true,
            transcripts: true,
            connectedLocal: [.claudeDesktop],
            installedLocal: [.claudeDesktop, .chatGPT, .cursor, .claudeCode],
            installedWebApps: [.grokBot, .muse],
            relayOn: true,
            relayState: .connected,
            relayAddress: URL(string: address),
            relayConnectors: [RelayConnector(name: "Grok Bot", hash: "0000", created: Date().addingTimeInterval(-3600))],
            ledger: sampleLedger
        )

        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            try await draw(IntegrationsSettingsView(), size: CGSize(width: 760, height: 900), dark: dark, "integrations-settings\(suffix).png")
            try await draw(AgentsSettingsView(preview: AgentsSettingsView.PreviewState(access: false)),
                           size: CGSize(width: 760, height: 320), dark: dark, "agents-settings-off\(suffix).png")
            try await draw(AgentsSettingsView(preview: sampleAgentsState),
                           size: CGSize(width: 760, height: 780), dark: dark, "agents-settings\(suffix).png")
            try await draw(ConnectAgentSheet(previewCustomRemote: false),
                           size: CGSize(width: 540, height: 640), dark: dark, "add-agent\(suffix).png")
            try await draw(ConnectAgentSheet(previewCustomRemote: true),
                           size: CGSize(width: 540, height: 270), dark: dark, "add-agent-custom\(suffix).png")
            for agent in [WebAgent.grokBot, .muse, .claudeDuet, .grokWeb, .xai] {
                let h: CGFloat = agent.prefersDirectFields ? 480 : (agent == .muse ? 420 : 340)
                try await draw(ConnectAgentSheet(preview: (agent, address, "mnt_" + String(repeating: "x", count: 43))),
                               size: CGSize(width: 540, height: h), dark: dark, "add-agent-\(agent.rawValue)\(suffix).png")
            }
            try await draw(MuseSetupOverlayCard(copyRequest: { true }, copyKey: { true }, dismiss: {}),
                           size: MuseSetupOverlay.size, dark: dark, "muse-setup-overlay\(suffix).png")
            try await draw(AgentActivitySheet(entries: Array(sampleLedger.log.reversed()), onClear: {}),
                           size: CGSize(width: 540, height: 420), dark: dark, "agents-activity\(suffix).png")
            try await draw(SendMeetingSheet(meetingID: UUID(), integrationID: claude.id, previewMeeting: MeetingPayload.sample),
                           size: CGSize(width: 520, height: 420), dark: dark, "send-sheet\(suffix).png")
        }
    }

    @MainActor static func calendarNotesTest() throws {
        var failures: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            out("\(ok ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : ": " + detail)")
            if !ok { failures.append(name) }
        }
        let general = """
            ## Summary
            The launch moves to Friday. **Budget** stays as planned.

            ## Key Points
            ### Budget
            - **Ads** — $5k for the first week

            ## Decisions
            - Ship on Friday

            ## Action Items
            - [ ] **Sarah** — send the draft by Friday
            - [ ] **Michael** — book the room

            ## Open Questions
            - Which venue?
            """
        let picked = CalendarNotes.highlights(of: general)
        check("general: summary and action items only",
              picked.contains("launch moves") && picked.contains("send the draft") && picked.contains("book the room")
                && !picked.contains("Ads") && !picked.contains("Ship on Friday") && !picked.contains("venue"))

        let client = """
            ## Summary
            Acme wants the pilot live in March.

            ## Scope & Requirements
            - SSO

            ## Action Items
            ### Us
            - [ ] **Dana** — send the SOW
            ### Client
            - [ ] **Raj** — share the logo files

            ## Next Meeting
            - Tuesday 10am
            """
        let clientPicked = CalendarNotes.highlights(of: client)
        check("client call: both owners' lists, not the next meeting",
              clientPicked.contains("### Us") && clientPicked.contains("### Client") && clientPicked.contains("logo files")
                && !clientPicked.contains("SSO") && !clientPicked.contains("Tuesday"))

        let discovery = "## Summary\nThey need a CRM.\n\n## Pain Points\n- Spreadsheets\n\n## Next Steps\n- Demo on Monday"
        let discoveryPicked = CalendarNotes.highlights(of: discovery)
        check("discovery: next steps", discoveryPicked.contains("Demo on Monday") && !discoveryPicked.contains("Spreadsheets"))

        let plain = "- Talked about the launch\n- Sarah sends the draft"
        check("no headings: all of it", CalendarNotes.highlights(of: plain) == plain)

        var meeting = Meeting(title: "Launch sync")
        meeting.duration = 1_800
        meeting.enhancedNotes = general
        guard let block = CalendarNotes.block(for: meeting) else { throw LLMError.notConfigured("No block for notes") }
        out("---\n\(block)\n---")
        check("block: markers, plain text, checkboxes",
              block.hasPrefix(CalendarNotes.startMarker) && block.hasSuffix(CalendarNotes.endMarker)
                && block.contains("☐ Sarah — send the draft by Friday") && !block.contains("**") && !block.contains("##"))
        check("no notes: no block", CalendarNotes.block(for: Meeting(title: "Empty")) == nil)

        let invitation = "Join Zoom Meeting\nhttps://zoom.us/j/123456\n\nAgenda: launch"
        let once = CalendarNotes.merge(block, into: invitation)
        check("added after the event's notes", once.hasPrefix(invitation + "\n\n" + CalendarNotes.startMarker))
        meeting.enhancedNotes = general.replacingOccurrences(of: "book the room", with: "book the big room")
        let newer = CalendarNotes.block(for: meeting)!
        let twice = CalendarNotes.merge(newer, into: once + "\n\nP.S. from me")
        check("added again: replaced, the rest kept",
              twice.components(separatedBy: CalendarNotes.startMarker).count == 2 && twice.contains("book the big room")
                && !twice.contains("book the room") && twice.hasPrefix(invitation) && twice.hasSuffix("P.S. from me"))
        let cut = String(once.prefix(upTo: once.range(of: CalendarNotes.endMarker)!.lowerBound))
        let mended = CalendarNotes.merge(newer, into: cut)
        check("end marker deleted: replaced to the end", mended == invitation + "\n\n" + newer)
        check("empty event: just the block", CalendarNotes.merge(block, into: nil) == block && CalendarNotes.merge(block, into: "  \n") == block)
        check("found in event notes", CalendarNotes.isIn(once) && !CalendarNotes.isIn(invitation) && !CalendarNotes.isIn(nil))

        guard failures.isEmpty else { throw LLMError.notConfigured("Calendar notes cases failed: \(failures.joined(separator: ", "))") }
    }

    static func fileTest(_ path: String, engine: SpeechEngine) async throws {
        out("engine: \(engine.name)")
        let started = Date()
        let lines = try await Transcription.transcribeFile(url: URL(fileURLWithPath: path), engine: engine, localeIdentifier: "")
        for s in TranscriptMerge.merge(lines, maxGap: 1.5, maxChars: 400) {
            out("[\(String(format: "%.2f", s.start))-\(String(format: "%.2f", s.end))] \(s.text)")
        }
        out("took \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    }

    /// Feeds a file through the live path in small chunks, like a microphone would.
    /// `--realtime` paces it like a real microphone, to see live previews.
    static func streamTest(_ path: String, engine: SpeechEngine) async throws {
        out("engine: \(engine.name)")
        let backend: any SpeechBackend
        switch engine {
        case .apple:
            let locale = await SpeechModel.locale(preferred: nil)
            out("locale: \(locale.identifier)")
            try await SpeechModel.ensureInstalled([SpeechModel.makeTranscriber(locale: locale)])
            backend = try await AppleSpeechBackend(locale: locale)
        case .parakeet(let model):
            backend = ParakeetBackend(runtime: try await Parakeet.runtime(for: model))
        }
        let realtime = CommandLine.arguments.contains("--realtime")
        let cafURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-selftest.caf")
        let transcriber = LiveStreamTranscriber(speaker: .them, backend: backend, audioFileURL: cafURL)
        out("analyzer format: \(transcriber.format)")
        try await transcriber.start { _, text, start, end, isFinal, _ in
            if isFinal {
                out("FINAL [\(String(format: "%.1f", start))-\(String(format: "%.1f", end))] \(text)")
            } else if realtime {
                out("  live: \(text)")
            }
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = file.processingFormat
        out("input format: \(format)")
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800) else { break }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            transcriber.append(buffer)
            if realtime { try await Task.sleep(for: .seconds(Double(buffer.frameLength) / format.sampleRate)) }
        }
        await transcriber.finish()
        out("wrote \(cafURL.path)")
    }

    /// Echo removal: fixed cases first. Given two recordings (what they say,
    /// what you say), it then builds a call on speakers: your mic hears them
    /// through the room, and you answer 0.35 s after they stop, so your
    /// answer and the echo can land in one line. Both streams are transcribed
    /// and "Me" is cleaned; it should keep your words and lose theirs.
    static func echoTest(_ paths: [String], engine: SpeechEngine) async throws {
        func line(_ speaker: Speaker, _ start: Double, _ end: Double, _ text: String) -> TranscriptSegment {
            TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
        }
        let cases: [(name: String, them: [TranscriptSegment], me: TranscriptSegment, expect: String?)] = [
            ("echo only", [line(.them, 10, 13, "We should ship the new build on Friday.")],
             line(.me, 10.05, 13.2, "we should ship the new build on friday"), nil),
            ("echo, then your answer", [line(.them, 20, 23, "Can you send me the slides after the call?")],
             line(.me, 20.05, 25.5, "Can you send me the slides after the call? Yes, I'll send them tonight."),
             "Yes, I'll send them tonight."),
            ("misheard echo", [line(.them, 30, 33, "The budget review moved to next Thursday morning.")],
             line(.me, 30.05, 33.1, "the budget we view moved to next thursday morning"), nil),
            ("a word, while they say it", [line(.them, 40, 40.4, "Okay.")],
             line(.me, 40.05, 40.5, "Okay."), nil),
            ("the same word, after they finish", [line(.them, 50, 50.4, "Right.")],
             line(.me, 51.2, 51.5, "Right."), "Right."),
            ("you repeat their words later", [line(.them, 60, 62, "Let's meet at the coffee shop on Main Street.")],
             line(.me, 63.5, 66, "Wait, the coffee shop on Main Street?"), "Wait, the coffee shop on Main Street?"),
            ("only small words in common", [line(.them, 80, 83, "I think it is going to be fine for the team.")],
             line(.me, 80.5, 83, "And what is the plan for the launch?"), "And what is the plan for the launch?"),
            ("echo in the middle", [line(.them, 90, 93, "We should ship the new build on Friday.")],
             line(.me, 89, 95, "Sure. We should ship the new build on Friday. So that works for me."),
             "Sure. So that works for me."),
            ("echo across two of their lines", [line(.them, 100, 101.5, "We could try the"),
                                                line(.them, 101.5, 103, "other vendor instead.")],
             line(.me, 100.05, 103.1, "We could try the other vendor instead."), nil),
            ("headphones: no echo", [line(.them, 110, 113, "How was your weekend?")],
             line(.me, 113.5, 115, "Great, thanks for asking."), "Great, thanks for asking."),
            ("numbers written differently", [line(.them, 120, 124, "So Monday the 11th works, or else the 23rd.")],
             line(.me, 120.1, 124.1, "so monday the eleventh works or else the twenty third"), nil),
            ("words joined or shortened", [line(.them, 130, 133, "That's the timeframe they're going to want.")],
             line(.me, 130.1, 133.1, "That's the time frame they're gonna want."), nil),
            ("a misheard scrap after the echo",
             [line(.them, 140, 146, "So the way we built this, they're putting a quote unquote soft hold on one to two.")],
             line(.me, 140.1, 144, "So the way we built this, they're putting a quote on the earth"), nil),
            ("a quick yes while they talk", [line(.them, 150, 155, "So we should move the shoot to Tuesday afternoon instead.")],
             line(.me, 152, 152.4, "Yeah."), "Yeah."),
            ("a stray word while they talk", [line(.them, 160, 165, "So we should move the shoot to Tuesday afternoon instead.")],
             line(.me, 162, 162.3, "The"), nil),
            ("a question while they talk", [line(.them, 170, 175, "So we should move the shoot to Tuesday afternoon instead.")],
             line(.me, 172, 172.5, "Why?"), "Why?"),
        ]
        var failures: [String] = []
        for c in cases {
            let cleaned = EchoFilter.clean(c.them + [c.me])
            let got = cleaned.first { $0.speaker == .me }?.text
            let ok = got == c.expect && cleaned.filter { $0.speaker == .them } == c.them
            out("\(ok ? "ok  " : "FAIL") \(c.name): \(got.map { "\"\($0)\"" } ?? "removed")")
            if !ok { failures.append(c.name) }
        }

        // Word timings: your words, a pause, then the echo. Timed by their
        // share of the line's characters, the echoed words would land seconds
        // early; the recognizer's own timings put them where they were said.
        func timed(_ text: String, from start: Double, to end: Double) -> [SpokenWord] {
            let parts = text.split(separator: " ").map(String.init)
            let step = (end - start) / Double(parts.count)
            return parts.enumerated().map { SpokenWord(text: $1, start: start + Double($0) * step, end: start + Double($0 + 1) * step) }
        }
        let echoed = "We should ship the new build on Friday."
        let theirLine = line(.them, 17, 20, echoed)
        let myLine = line(.me, 10, 20, "Hmm, okay, sure, let me think about it. " + echoed)
        var clocks: [UUID: WordClock] = [:]
        clocks[theirLine.id] = WordClock(text: theirLine.text, words: timed(echoed, from: 17, to: 20))
        clocks[myLine.id] = WordClock(text: myLine.text, words: timed("Hmm, okay, sure, let me think about it.", from: 10, to: 12.5)
                                      + timed(echoed, from: 17.1, to: 20))
        let byTimings = EchoFilter.clean([theirLine, myLine], clocks: clocks).first { $0.speaker == .me }?.text
        let byShare = EchoFilter.clean([theirLine, myLine]).first { $0.speaker == .me }?.text
        let timingOK = byTimings == "Hmm, okay, sure, let me think about it."
        out("\(timingOK ? "ok  " : "FAIL") word timings across a pause: \(byTimings.map { "\"\($0)\"" } ?? "removed")"
            + " (by share of characters: \(byShare.map { "\"\($0)\"" } ?? "removed"))")
        if !timingOK { failures.append("word timings") }

        // Live: the echo's line arrives before the line it repeats, and goes
        // once that one comes in.
        var tracker = EchoTracker(enabled: true)
        let early = tracker.add(line(.me, 30.05, 33, "the budget review moved to next thursday"), words: [])
        let late = tracker.add(line(.them, 30, 33.4, "The budget review moved to next Thursday morning."), words: [])
        let liveOK = early.append != nil && late.revised && !tracker.shown.contains { $0.speaker == .me }
        out("\(liveOK ? "ok  " : "FAIL") echo that arrives first is taken out when their line comes in")
        if !liveOK { failures.append("live re-check") }

        // The delay jumps (on a real call the mic stream gained 1.35 s at
        // minute 11): echo a tenth of a second late, then 1.4 s late. Words
        // repeated back 1.9 s later, among lines that echo a tenth of a
        // second late, are yours.
        let sentences = ["We should ship the new build on Friday morning.",
                         "The budget review moved to next Thursday afternoon.",
                         "Marketing wants the final slides before the board meeting.",
                         "Please send the contract to legal for one more review.",
                         "The venue confirmed the booth location near the entrance.",
                         "Executives will answer two questions each during the interview.",
                         "We need extra hands on deck to manage the crowd.",
                         "Shipping labels are printed and the boxes leave tomorrow."]
        var call: [(line: TranscriptSegment, words: [SpokenWord])] = []
        let place = "Let's meet at the coffee shop on Main Street."
        call.append((line(.them, 2, 5, place), timed(place, from: 2, to: 5)))
        let back = "The coffee shop on Main Street?"
        call.append((line(.me, 5.2, 7, back), timed(back, from: 5.2, to: 7)))
        for (k, sentence) in sentences.enumerated() {
            let start = 10 + 8 * Double(k), delay = k < 4 ? 0.1 : 1.4
            call.append((line(.them, start, start + 3.5, sentence), timed(sentence, from: start, to: start + 3.5)))
            call.append((line(.me, start + delay, start + 3.5 + delay, sentence.lowercased()),
                         timed(sentence.lowercased(), from: start + delay, to: start + 3.5 + delay)))
        }
        var stepClocks: [UUID: WordClock] = [:]
        for heard in call { stepClocks[heard.line.id] = WordClock(text: heard.line.text, words: heard.words) }
        let afterStop = EchoFilter.clean(call.map(\.line), clocks: stepClocks).filter { $0.speaker == .me }.map(\.text)
        var stepTracker = EchoTracker(enabled: true)
        for heard in call.sorted(by: { $0.line.end < $1.line.end }) { _ = stepTracker.add(heard.line, words: heard.words) }
        _ = stepTracker.finish()
        let tracked = stepTracker.shown.filter { $0.speaker == .me }.map(\.text)
        let stepOK = afterStop == [back] && tracked == [back]
        out("\(stepOK ? "ok  " : "FAIL") the delay jumps from 0.1 to 1.4 s: \(afterStop) · live \(tracked)")
        if !stepOK { failures.append("delay jump") }

        guard failures.isEmpty else { throw LLMError.notConfigured("Echo cases failed: \(failures.joined(separator: ", "))") }
        guard paths.count >= 2 else { return }

        out("engine: \(engine.name)")
        let rate = 16_000.0
        let theirs = try monoSamples(paths[0], rate: rate)
        let mine = try monoSamples(paths[1], rate: rate)
        let answer = theirs.count + Int(0.35 * rate)
        let total = answer + mine.count + Int(0.5 * rate)
        var remote = [Float](repeating: 0, count: total)
        var mic = [Float](repeating: 0, count: total)
        var alone = [Float](repeating: 0, count: total)
        for (i, s) in theirs.enumerated() { remote[i] = s }
        // Speakers → room → mic: a direct path and two reflections.
        for (delay, gain) in [(0.012, Float(0.35)), (0.045, 0.15), (0.11, 0.07)] {
            let d = Int(delay * rate)
            for (i, s) in theirs.enumerated() where i + d < total { mic[i + d] += s * gain }
        }
        for (i, s) in mine.enumerated() {
            mic[answer + i] += s
            alone[answer + i] = s
        }
        for i in mic.indices { mic[i] += Float.random(in: -0.001...0.001) }

        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-echo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func transcribe(_ samples: [Float], _ name: String, as speaker: Speaker) async throws -> [TranscriptSegment] {
            let url = folder.appendingPathComponent(name + ".caf")
            try writeMono(samples, rate: rate, to: url)
            var lines = try await Transcription.transcribeFile(url: url, engine: engine, localeIdentifier: "")
            for i in lines.indices { lines[i].speaker = speaker }
            return lines
        }
        let them = try await transcribe(remote, "them", as: .them)
        let me = try await transcribe(mic, "mic", as: .me)
        let yours = try await transcribe(alone, "you", as: .me)
        let cleaned = EchoFilter.clean(them + me).filter { $0.speaker == .me }
        func show(_ title: String, _ lines: [TranscriptSegment]) {
            out(title)
            for l in lines { out("  [\(String(format: "%.2f", l.start))-\(String(format: "%.2f", l.end))] \(l.text)") }
        }
        show("them:", them)
        show("me, as the mic heard it:", me)
        show("me, echo removed:", cleaned)
        show("me, without echo (reference):", yours)

        func keys(_ lines: [TranscriptSegment]) -> Set<String> {
            Set(lines.flatMap { EchoFilter.words(in: $0).map(\.key) })
        }
        let onlyTheirs = keys(them).subtracting(keys(yours))
        let yourWords = keys(yours)
        func share(_ part: Set<String>, of whole: Set<String>) -> Double {
            whole.isEmpty ? 0 : Double(part.intersection(whole).count) / Double(whole.count)
        }
        let echoBefore = share(keys(me), of: onlyTheirs)
        let echoAfter = share(keys(cleaned), of: onlyTheirs)
        let kept = share(keys(cleaned), of: yourWords)
        out(String(format: "their words in Me: %.0f%% before, %.0f%% after; your words kept: %.0f%%",
                   echoBefore * 100, echoAfter * 100, kept * 100))
        guard echoBefore >= 0.3 else {
            out("The echo wasn't transcribed in the first place, so this run shows little.")
            return
        }
        guard echoAfter <= 0.15 else { throw LLMError.notConfigured("Echo left in Me") }
        guard kept >= 0.8 else { throw LLMError.notConfigured("Your own words were removed") }
    }

    /// A real call on speakers, from Minutes' two recordings of it (them-….caf
    /// and me-….caf). Both go through the live path, and the lines are
    /// replayed in the order they'd have come in (a line arrives when the
    /// engine notices the pause after it), to show how much of "Me" was echo,
    /// what the live transcript showed, and what's left once recording stops.
    static func recordedEchoTest(them themPath: String, me mePath: String, engine: SpeechEngine, cache: String?) async throws {
        out("engine: \(engine.name)")
        struct Heard: Codable {
            var line: TranscriptSegment
            var words: [SpokenWord]
        }
        final class Lines: @unchecked Sendable {
            let lock = NSLock()
            var items: [(line: TranscriptSegment, words: [SpokenWord])] = []
        }
        func transcribe(_ path: String, as speaker: Speaker) async throws -> [(line: TranscriptSegment, words: [SpokenWord])] {
            let backend: any SpeechBackend
            switch engine {
            case .apple:
                let locale = await SpeechModel.locale(preferred: nil)
                try await SpeechModel.ensureInstalled([SpeechModel.makeTranscriber(locale: locale)])
                backend = try await AppleSpeechBackend(locale: locale)
            case .parakeet(let model):
                backend = ParakeetBackend(runtime: try await Parakeet.runtime(for: model))
            }
            let transcriber = LiveStreamTranscriber(speaker: speaker, backend: backend, audioFileURL: nil)
            let lines = Lines()
            try await transcriber.start { speaker, text, start, end, isFinal, words in
                guard isFinal, !text.isEmpty else { return }
                let line = TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
                lines.lock.withLock { lines.items.append((line, words)) }
            }
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            while file.framePosition < file.length {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000) else { break }
                try file.read(into: buffer)
                if buffer.frameLength == 0 { break }
                transcriber.append(buffer)
            }
            await transcriber.finish()
            return lines.lock.withLock { lines.items }
        }
        let started = Date()
        let them: [(line: TranscriptSegment, words: [SpokenWord])]
        let me: [(line: TranscriptSegment, words: [SpokenWord])]
        if let cache, let data = FileManager.default.contents(atPath: cache),
           let saved = try? JSONDecoder().decode([Heard].self, from: data) {
            them = saved.filter { $0.line.speaker == .them }.map { ($0.line, $0.words) }
            me = saved.filter { $0.line.speaker == .me }.map { ($0.line, $0.words) }
        } else {
            them = try await transcribe(themPath, as: .them)
            me = try await transcribe(mePath, as: .me)
            if let cache {
                try JSONEncoder().encode((them + me).map { Heard(line: $0.line, words: $0.words) })
                    .write(to: URL(fileURLWithPath: cache))
            }
        }
        out("transcribed in \(Int(Date().timeIntervalSince(started))) s: \(them.count) them lines, \(me.count) me lines")

        // How much later "Me" hears a word than "Them" has it, from runs of
        // three words that match exactly.
        var lags: [Double] = []
        var lagsByMinute: [Int: [Double]] = [:]
        let theirWords = them.map { EchoFilter.words(in: $0.line, clock: WordClock(text: $0.line.text, words: $0.words)) }
        for m in me {
            let mine = EchoFilter.words(in: m.line, clock: WordClock(text: m.line.text, words: m.words))
            guard mine.count >= 3, mine.allSatisfy(\.timed) else { continue }
            for (k, t) in them.enumerated() where t.line.end >= m.line.start - 3 && t.line.start <= m.line.end + 3 {
                let theirs = theirWords[k]
                guard theirs.count >= 3, theirs.allSatisfy(\.timed) else { continue }
                for i in 0...(mine.count - 3) {
                    for j in 0...(theirs.count - 3) where (0..<3).allSatisfy({ mine[i + $0].key == theirs[j + $0].key })
                        && abs(mine[i].time - theirs[j].time) < 3 {
                        lags.append(mine[i].time - theirs[j].time)
                        lagsByMinute[Int(mine[i].time / 60), default: []].append(mine[i].time - theirs[j].time)
                    }
                }
            }
        }
        lags.sort()
        if !lags.isEmpty {
            func at(_ q: Double) -> Double { lags[min(lags.count - 1, Int(q * Double(lags.count)))] }
            out(String(format: "echo lag over %d matched words: median %.2f s, 5%% %.2f, 25%% %.2f, 75%% %.2f, 95%% %.2f",
                       lags.count, at(0.5), at(0.05), at(0.25), at(0.75), at(0.95)))
            out("by minute: " + lagsByMinute.keys.sorted().map { minute in
                let values = lagsByMinute[minute]!.sorted()
                return String(format: "%d: %.2f (%d)", minute, values[values.count / 2], values.count)
            }.joined(separator: " · "))
        }

        let arrival: TimeInterval = { if case .apple = engine { return 1.0 }; return 0.75 }()
        var tracker = EchoTracker(enabled: true)
        var onArrival: [UUID: String] = [:]
        for event in (them + me).sorted(by: { $0.line.end + arrival < $1.line.end + arrival }) {
            let added = tracker.add(event.line, words: event.words)
            if event.line.speaker == .me { onArrival[event.line.id] = added.append?.text ?? "" }
        }
        let live = tracker.shown
        _ = tracker.finish()
        let final = tracker.shown
        let byShare = EchoFilter.clean(tracker.heard)

        func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
        func mine(_ lines: [TranscriptSegment]) -> Int { lines.filter { $0.speaker == .me }.reduce(0) { $0 + wordCount($1.text) } }
        out("me words: heard \(mine(me.map(\.line))) · shown on arrival \(onArrival.values.reduce(0) { $0 + wordCount($1) })"
            + " · live, after re-checks \(mine(live)) · after stop \(mine(final))"
            + " · after stop, timed by share of characters \(mine(byShare))")
        for m in (them + me).sorted(by: { $0.line.start < $1.line.start }) {
            guard m.line.speaker == .me else {
                out("[\(String(format: "%6.1f", m.line.start))]  them: \(m.line.text)")
                continue
            }
            let kept = final.first { $0.id == m.line.id }?.text ?? "—"
            let share = byShare.first { $0.id == m.line.id }?.text ?? "—"
            out("[\(String(format: "%6.1f", m.line.start))] heard: \(m.line.text)")
            if kept != m.line.text { out("         kept: \(kept)") }
            if share != kept { out("     by share: \(share)") }
        }
    }

    /// A file's audio as mono samples at `rate`.
    private static func monoSamples(_ path: String, rate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        else { throw TranscriptionError.unreadableFile }
        try file.read(into: input)
        guard let mono = MonoResampler(outputFormat: format).convert(input), let data = mono.floatChannelData?[0] else {
            throw TranscriptionError.unreadableFile
        }
        return Array(UnsafeBufferPointer(start: data, count: Int(mono.frameLength)))
    }

    private static func writeMono(_ samples: [Float], rate: Double, to url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = buffer.floatChannelData?[0]
        else { throw TranscriptionError.unreadableFile }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    /// Transcribes a file as call audio ("Them"), tells the speakers apart and
    /// prints the labeled transcript, the way a finished recording is relabeled.
    /// `--resume` analyzes the file a second time as a resumed recording, to
    /// check that voiceprints carry the same people over.
    static func speakersTest(_ path: String, engine: SpeechEngine, resume: Bool) async throws {
        let url = URL(fileURLWithPath: path)
        var lines = try await Transcription.transcribeFile(url: url, engine: engine, localeIdentifier: "")
        for i in lines.indices { lines[i].speaker = .them }
        if !SpeakerSeparation.isInstalled { try await SpeakerSeparation.download() }
        let started = Date()
        let threshold = CommandLine.arguments.firstIndex(of: "--threshold").flatMap { $0 + 1 < CommandLine.arguments.count ? Double(CommandLine.arguments[$0 + 1]) : nil }
        let analysis = try await SpeakerSeparation.analyze(url, threshold: threshold)
        out("speakers found: \(analysis.speakerCount) · voiceprints: \(analysis.voiceprints.count) · took \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        var meeting = Meeting()
        meeting.transcript = TranscriptMerge.merge(VoiceMatcher.assign(lines, analysis: analysis, offset: 0, voices: &meeting.voices))
        if resume {
            // Same audio again, as if recorded after the first part.
            let offset = (lines.last?.end ?? 0) + 5
            let shifted = lines.map { var l = $0; l.start += offset; l.end += offset; return l }
            let second = VoiceMatcher.assign(shifted, analysis: analysis, offset: offset, voices: &meeting.voices)
            meeting.transcript += TranscriptMerge.merge(second)
            out("voices after resume: \(meeting.voices.map(\.id)) (same people should reuse the same numbers)")
        }
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        // --names "Sam,Dan": name voices 1, 2… as the rename popover would.
        if let names = value("--names") {
            for (i, name) in names.split(separator: ",").enumerated() where i < meeting.voices.count {
                meeting.voices[i].name = String(name)
            }
        }
        meeting.attendees = ["Priya Shah", "Dan Okafor"]
        for s in meeting.transcript {
            out("[\(String(format: "%.1f", s.start))] \(meeting.label(for: s)): \(s.text)")
        }
        if let png = value("--render") {
            try await render(meeting, to: URL(fileURLWithPath: png))
            out("rendered \(png)")
        }
        // --notes mlx --model …: write notes from the labeled transcript.
        if let provider = value("--notes"), let kind = LLMClient.Provider(rawValue: provider) {
            meeting.duration = meeting.transcript.last?.end ?? 0
            let client = LLMClient(provider: kind, model: value("--model") ?? "")
            var last = ""
            try await NotesWriter.enhance(meeting, client: client, userName: "Alex", status: { _ in }, onText: { last = $0 })
            out("----- NOTES -----\n\(last)\n-----------------")
        }
    }

    /// Runs the real after-recording path in a throwaway store: live lines are
    /// appended (and joined) as during a call, then relabeled by voice. Then
    /// the same audio is "resumed" to check earlier lines stay put and the
    /// same people keep their voices.
    @MainActor
    static func relabelTest(_ path: String, engine: SpeechEngine) async throws {
        let url = URL(fileURLWithPath: path)
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MeetingStore(rootURL: folder)
        let people = PeopleStore(fileURL: folder.appendingPathComponent("People.json"))
        let notes = NotesEngine()
        let id = store.create(title: "Relabel test").id
        let raw = try await Transcription.transcribeFile(url: url, engine: engine, localeIdentifier: "")
        let words = raw.map(\.text).joined(separator: " ").split(separator: " ").count

        func record(offset: TimeInterval) async {
            var lines: [TranscriptSegment] = []
            for (i, line) in raw.enumerated() {
                var segment = TranscriptSegment(speaker: .them, start: line.start + offset, end: line.end + offset, text: line.text)
                if i % 4 == 3 {
                    // A "Me" line in between, as when you chime in.
                    segment = TranscriptSegment(speaker: .me, start: line.end + offset + 0.1, end: line.end + offset + 0.6, text: "(me \(i))")
                    lines.append(TranscriptSegment(speaker: .them, start: line.start + offset, end: line.end + offset, text: line.text))
                    store.appendSegment(lines[lines.count - 1], to: id, notBefore: offset)
                }
                lines.append(segment)
                store.appendSegment(segment, to: id, notBefore: offset)
            }
            store.mutate(id) { $0.duration = offset + (raw.last?.end ?? 0) + 2 }
            await notes.separateSpeakers(after: FinishedRecording(meetingID: id, offset: offset, lines: lines,
                                                                  remoteAudio: url, remoteAudioIsTemporary: false), store: store, people: people)
        }

        await record(offset: 0)
        guard let first = store[id] else { throw LLMError.notConfigured("Meeting vanished") }
        let firstLines = first.transcript
        out("after one recording: \(first.transcript.count) lines · voices \(first.voices.map(\.id))")
        for s in first.transcript.prefix(8) { out("  [\(String(format: "%.1f", s.start))] \(first.label(for: s)): \(s.text.prefix(70))") }

        await record(offset: first.duration)
        guard let second = store[id] else { throw LLMError.notConfigured("Meeting vanished") }
        let themWords = second.transcript.filter { $0.speaker == .them }.map(\.text).joined(separator: " ").split(separator: " ").count
        out("after resuming: \(second.transcript.count) lines · voices \(second.voices.map(\.id))")
        out("first recording unchanged: \(Array(second.transcript.prefix(firstLines.count)) == firstLines)")
        out("words: \(words * 2) transcribed, \(themWords) in the transcript (should match)")
        out("sorted by time: \(second.transcript.map(\.start) == second.transcript.map(\.start).sorted())")
    }

    /// Names everyone in the first call ("Person 1"…, remembered), then checks
    /// who is recognized in the other calls and how alike the voices are.
    /// Then renames a person everywhere and forgets them. Throwaway stores.
    @MainActor
    static func peopleTest(_ paths: [String], engine: SpeechEngine) async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MeetingStore(rootURL: folder)
        let people = PeopleStore(fileURL: folder.appendingPathComponent("People.json"))
        let notes = NotesEngine()
        var ids: [UUID] = []
        for (n, path) in paths.enumerated() {
            let url = URL(fileURLWithPath: path)
            let id = store.create(title: url.lastPathComponent).id
            ids.append(id)
            let lines = try await Transcription.transcribeFile(url: url, engine: engine, localeIdentifier: "")
                .map { TranscriptSegment(speaker: .them, start: $0.start, end: $0.end, text: $0.text) }
            for line in lines { store.appendSegment(line, to: id) }
            await notes.separateSpeakers(after: FinishedRecording(meetingID: id, offset: 0, lines: lines, remoteAudio: url,
                                                                  remoteAudioIsTemporary: false), store: store, people: people)
            guard let meeting = store[id] else { continue }
            out("call \(n + 1) (\(url.lastPathComponent)): " + meeting.voicesInTranscript.map {
                "voice \($0.id) → \($0.name.isEmpty ? "unknown" : $0.name)"
            }.joined(separator: ", "))
            for voice in meeting.voicesInTranscript where !people.people.isEmpty {
                let scores = people.ranked(for: voice.embedding).map { "\($0.person.name) \(String(format: "%.2f", $0.similarity))" }
                out("    voice \(voice.id) sounds like: \(scores.joined(separator: ", "))")
            }
            if n == 0 {
                for voice in meeting.voicesInTranscript {
                    SpeakerNames.nameVoice(voice.id, in: id, to: "Person \(voice.id)", remember: true, store: store, people: people)
                }
                out("    named and remembered: \(people.people.map(\.name).sorted())")
            }
        }
        guard let first = people.people.first(where: { $0.name == "Person 1" }) else { return }
        SpeakerNames.renamePerson(first.id, to: "Sarah", store: store, people: people)
        let renamed = ids.compactMap { store[$0] }.map { m in m.voices.filter { $0.personID == first.id }.map(\.name) }
        out("after renaming Person 1 to Sarah, her voices per call: \(renamed)")
        SpeakerNames.forgetPerson(first.id, store: store, people: people)
        let kept = ids.compactMap { store[$0] }.flatMap { $0.voices }.filter { $0.name == "Sarah" }
        out("after forgetting Sarah: \(kept.count) voices keep the name, \(kept.filter { $0.personID != nil }.count) still linked, \(people.people.count) people left")
    }

    /// Writes a saved meeting in every format, checks a rename replaces the
    /// files, then moves the meetings to another folder. Throwaway folders.
    @MainActor
    static func filesTest(_ path: String) async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var meeting = try decoder.decode(Meeting.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        meeting.exportedFiles = []
        let keep = CommandLine.arguments.firstIndex(of: "--out").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
        let folder = keep.map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("minutes-files-\(UUID().uuidString)")
        defer { if keep == nil { try? FileManager.default.removeItem(at: folder) } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for format in NotesFileFormat.allCases where format != .none {
            let started = Date()
            for output in MeetingFiles.outputs(for: meeting, notes: format, transcript: .none) {
                try output.data.write(to: folder.appendingPathComponent(output.name))
                let head = String(output.data.prefix(12).map { (32..<127).contains($0) ? Character(UnicodeScalar($0)) : "." })
                out("notes \(format.rawValue): \(output.name) · \(output.data.count) bytes · starts \"\(head)\" · \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            }
        }
        for format in TranscriptFileFormat.allCases where format != .none {
            for output in MeetingFiles.outputs(for: meeting, notes: .none, transcript: format) {
                let lines = String(decoding: output.data, as: UTF8.self).components(separatedBy: "\n")
                out("transcript \(format.rawValue): \(output.name) · \(output.data.count) bytes · \(lines.prefix(4).joined(separator: " ⏎ ").prefix(110))")
            }
        }

        // Through the store: a rename replaces the files; moving takes them along.
        let rootA = folder.appendingPathComponent("A"), rootB = folder.appendingPathComponent("B")
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        let store = MeetingStore(rootURL: rootA)
        let id = store.create(title: meeting.title).id
        store.mutate(id) { m in
            m.enhancedNotes = meeting.enhancedNotes ?? "## Summary\n\nA test."
            m.transcript = meeting.transcript
            m.voices = meeting.voices
        }
        store.saveNow(id)
        store.exportNow(id)
        let before = (try? FileManager.default.contentsOfDirectory(atPath: store.folder(for: id).path).sorted()) ?? []
        store.mutate(id) { $0.title = "Renamed meeting" }
        store.saveNow(id)
        store.exportNow(id)
        let after = (try? FileManager.default.contentsOfDirectory(atPath: store.folder(for: id).path).sorted()) ?? []
        out("files before rename: \(before)")
        out("files after rename:  \(after)")

        // A meeting.json from elsewhere may list anything as exported: only the
        // app's own kind of file directly in the meeting's folder is removed.
        let meetingFolder = store.folder(for: id)
        let decoy = meetingFolder.appendingPathComponent("keep-me.md")
        try Data("mine".utf8).write(to: decoy)
        store.mutate(id) { $0.exportedFiles += ["..", ".", "", "meeting.json", "../\(id.uuidString)", ".hidden.md", "notes.exe", "Sub:dir.md"] }
        store.saveNow(id)
        store.exportNow(id)
        let survived = FileManager.default.fileExists(atPath: rootA.path)
            && FileManager.default.fileExists(atPath: meetingFolder.appendingPathComponent("meeting.json").path)
            && FileManager.default.fileExists(atPath: decoy.path)
        out("hostile exportedFiles ignored: \(survived)")
        let rendered = MarkdownView.inline("See [the doc](file:///etc/hosts) or <x-apple.systempreferences:x> and **this**")
        let linked = rendered.runs.contains { $0.link != nil }
        let bold = rendered.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        out("links in rendered notes: \(linked) · bold kept: \(bold)")
        guard !linked, bold else { throw LLMError.notConfigured("Notes rendering kept a link or lost bold") }
        guard survived else { throw LLMError.notConfigured("A hostile exportedFiles entry deleted something") }
        try? FileManager.default.removeItem(at: decoy)

        // Moving: A → B takes everything, B → C only the meetings. Other
        // things in the folder: a file, a folder, a hidden file, and one whose
        // name is already taken in B (it stays put). Finder's .DS_Store doesn't count.
        let fm = FileManager.default
        try Data("agenda".utf8).write(to: rootA.appendingPathComponent("Agenda.txt"))
        try fm.createDirectory(at: rootA.appendingPathComponent("Exports"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: rootA.appendingPathComponent("Exports/old notes.md"))
        try Data("h".utf8).write(to: rootA.appendingPathComponent(".hidden"))
        try Data("a".utf8).write(to: rootA.appendingPathComponent("Clash.txt"))
        try Data("finder".utf8).write(to: rootA.appendingPathComponent(".DS_Store"))
        try fm.createDirectory(at: rootB, withIntermediateDirectories: true)
        try Data("b".utf8).write(to: rootB.appendingPathComponent("Clash.txt"))
        let others = MeetingStore.otherItems(in: rootA).map(\.lastPathComponent)
        out("other items in A: \(others)")

        final class Steps: @unchecked Sendable { var list: [String] = [] }
        let steps = Steps()
        let result = try await store.changeFolder(to: rootB, move: .everything) { done, total in steps.list.append("\(done)/\(total)") }
        let listing = { (url: URL) in ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
        let inB = listing(rootB), inA = listing(rootA)
        out("everything: moved \(result.moved), failed \(result.failed) · progress \(steps.list.joined(separator: " ")) · store sees \(store.meetings.count) · root is B: \(store.rootURL.lastPathComponent == "B")")
        out("  B: \(inB)")
        out("  A: \(inA)")
        let clashKept = (try? String(contentsOf: rootB.appendingPathComponent("Clash.txt"), encoding: .utf8)) == "b"
        let everythingOK = Set(others) == [".hidden", "Agenda.txt", "Clash.txt", "Exports"]
            && result.moved == 4 && result.failed == ["Clash.txt"]
            && inA == [".DS_Store", "Clash.txt"] && clashKept
            && fm.fileExists(atPath: rootB.appendingPathComponent("Exports/old notes.md").path)
            && MeetingStore.meetingFolders(in: rootB).count == 1 && store.meetings.count == 1
            && steps.list.first == "0/5" && steps.list.last == "5/5"

        let rootC = folder.appendingPathComponent("C")
        let second = try await store.changeFolder(to: rootC, move: .meetings)
        let inC = listing(rootC)
        out("meetings only: moved \(second.moved), failed \(second.failed) · C: \(inC) · left in B: \(MeetingStore.otherItems(in: rootB).map(\.lastPathComponent))")
        let meetingsOK = second.moved == 1 && second.failed.isEmpty && inC == [id.uuidString]
            && MeetingStore.otherItems(in: rootB).count == 4 && store.meetings.count == 1

        let rootD = folder.appendingPathComponent("D")
        let third = try await store.changeFolder(to: rootD, move: nil)
        let stayOK = third.moved == 0 && listing(rootC) == [id.uuidString] && store.meetings.isEmpty
        out("don't move: C still has the meeting: \(listing(rootC) == [id.uuidString]) · store sees \(store.meetings.count)")
        out("setting untouched: \(UserDefaults.standard.string(forKey: AppSettings.Key.meetingsFolder) ?? "")")
        guard everythingOK else { throw LLMError.notConfigured("Moving everything went wrong") }
        guard meetingsOK else { throw LLMError.notConfigured("Moving only the meetings went wrong") }
        guard stayOK else { throw LLMError.notConfigured("Switching without moving went wrong") }
    }

    @MainActor
    static func deleteMeetingTest() async throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("minutes-delete-\(UUID().uuidString)", isDirectory: true)
        let root = fixture.appendingPathComponent("Meetings", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: fixture) }

        let cloudRoot = fixture.appendingPathComponent("Library/CloudStorage/Synced/Meetings", isDirectory: true)
        let localRoot = fixture.appendingPathComponent("Library/CloudStorageBackup/Meetings", isDirectory: true)
        guard MeetingStore.isInCloudStorage(cloudRoot, home: fixture),
              !MeetingStore.isInCloudStorage(localRoot, home: fixture) else {
            throw LLMError.notConfigured("Couldn't distinguish cloud storage from a regular folder")
        }

        let originalStore = MeetingStore(rootURL: root)
        let meeting = originalStore.create(title: "Meeting to delete")
        let originalFolder = originalStore.folder(for: meeting.id)
        let renamedFolder = root.appendingPathComponent("Renamed meeting \(UUID().uuidString)", isDirectory: true)
        let audio = Data("synthetic audio".utf8)
        try audio.write(to: originalFolder.appendingPathComponent("me-test.caf"))
        try files.moveItem(at: originalFolder, to: renamedFolder)

        let store = MeetingStore(rootURL: root)
        store.selectedID = meeting.id
        store.saveNow(meeting.id)
        store.mutate(meeting.id) { $0.notes = "A pending edit" }
        guard case .trash(let trashed?) = try store.delete(meeting.id) else {
            throw LLMError.notConfigured("The renamed meeting wasn't moved to Trash")
        }
        defer { try? files.removeItem(at: trashed) }
        guard store[meeting.id] == nil, store.selectedID == nil,
              try Data(contentsOf: trashed.appendingPathComponent("me-test.caf")) == audio,
              files.fileExists(atPath: trashed.appendingPathComponent("meeting.json").path) else {
            throw LLMError.notConfigured("Trashing the meeting didn't preserve its files or clear the selection")
        }
        originalStore.saveAll()
        try await Task.sleep(for: .seconds(2.1))
        guard !files.fileExists(atPath: renamedFolder.path), !files.fileExists(atPath: originalFolder.path),
              MeetingStore(rootURL: root)[meeting.id] == nil else {
            throw LLMError.notConfigured("The deleted meeting returned after pending saves or reload")
        }
        out("Renamed meeting and its audio moved to Trash and stayed gone after reload")

        let missing = store.create(title: "Already removed")
        try files.removeItem(at: store.folder(for: missing.id))
        guard try store.delete(missing.id) == nil, store[missing.id] == nil else {
            throw LLMError.notConfigured("An already-removed meeting stayed in the list")
        }

        let unavailable = store.create(title: "On unavailable storage")
        let movedRoot = fixture.appendingPathComponent("Unavailable", isDirectory: true)
        try files.moveItem(at: root, to: movedRoot)
        do {
            try store.delete(unavailable.id)
            throw LLMError.notConfigured("Deletion succeeded while the meetings folder was unavailable")
        } catch MeetingStore.DeletionError.unavailable {
            guard store[unavailable.id] != nil, store.selectedID == unavailable.id else {
                throw LLMError.notConfigured("A failed deletion removed the selected meeting")
            }
        }
        try files.moveItem(at: movedRoot, to: root)
        guard case .trash(let retried?) = try store.delete(unavailable.id), store[unavailable.id] == nil else {
            throw LLMError.notConfigured("Couldn't retry deletion after the meetings folder returned")
        }
        defer { try? files.removeItem(at: retried) }
        out("Unavailable folder kept the meeting selected and deletion succeeded after reconnecting")

        let recoverable = store.create(title: "On storage without Trash")
        let source = store.folder(for: recoverable.id)
        try audio.write(to: source.appendingPathComponent("me-test.caf"))
        let recoveryFolder = root.appendingPathComponent("Recently Deleted", isDirectory: true)
        let occupied = recoveryFolder.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        try files.createDirectory(at: occupied, withIntermediateDirectories: true)
        let earlierCopy = occupied.appendingPathComponent("keep.txt")
        try Data("previous deletion".utf8).write(to: earlierCopy)

        guard case .recentlyDeleted(let recovered) = try store.delete(recoverable.id, trash: { _ in
            throw CocoaError(.fileReadUnknown)
        }) else {
            throw LLMError.notConfigured("Couldn't move the meeting to Recently Deleted")
        }
        guard recovered != occupied, files.fileExists(atPath: earlierCopy.path),
              try Data(contentsOf: recovered.appendingPathComponent("me-test.caf")) == audio,
              !files.fileExists(atPath: source.path), MeetingStore(rootURL: root)[recoverable.id] == nil else {
            throw LLMError.notConfigured("Fallback replaced a previous copy, lost audio, or left a meeting in the list")
        }
        try files.moveItem(at: recovered, to: source)
        guard MeetingStore(rootURL: root)[recoverable.id]?.title == recoverable.title else {
            throw LLMError.notConfigured("The meeting couldn't be restored from Recently Deleted")
        }
        out("Unavailable Trash fell back to Recently Deleted and the meeting was recoverable")
    }

    /// When Minutes shows in the Dock: which windows count, each mode, and the
    /// activation policy switching both ways in this process.
    @MainActor
    static func dockTest() async throws {
        func check(_ ok: Bool, _ what: String) throws {
            out("\(ok ? "ok  " : "FAIL") \(what)")
            if !ok { throw LLMError.notConfigured(what) }
        }
        let frame = NSRect(x: 200, y: 200, width: 320, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        let borderless = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.orderFront(nil)
        borderless.orderFront(nil)
        let others = [panel, borderless]

        try check(DockIcon.policy(.whileOpen, windows: others) == .accessory, "only a panel and a borderless window: menu bar only")
        try check(DockIcon.policy(.always, windows: []) == .regular, "Always: Dock icon with no windows")
        window.makeKeyAndOrderFront(nil)
        try check(DockIcon.policy(.whileOpen, windows: others + [window]) == .regular, "a window open: Dock icon")
        try check(DockIcon.policy(.never, windows: others + [window]) == .accessory, "Never: no Dock icon with a window open")

        window.miniaturize(nil)
        for _ in 0..<50 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(100)) }
        if window.isMiniaturized {
            try check(DockIcon.policy(.whileOpen, windows: [window]) == .regular, "a minimized window keeps the Dock icon")
            // Closing before it's back would let the animation show it again.
            window.deminiaturize(nil)
            for _ in 0..<50 where window.isMiniaturized || !window.isVisible { try await Task.sleep(for: .milliseconds(100)) }
        } else {
            out("skip a minimized window (the window server didn't minimize it here)")
        }
        window.close()
        try await Task.sleep(for: .milliseconds(100))
        try check(DockIcon.policy(.whileOpen, windows: others + [window]) == .accessory, "window closed: menu bar only")
        panel.close()
        borderless.close()

        let before = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.accessory)
        let accessory = NSApp.activationPolicy()
        NSApp.setActivationPolicy(.regular)
        let regular = NSApp.activationPolicy()
        NSApp.setActivationPolicy(before)
        try check(accessory == .accessory && regular == .regular, "this process switches between menu bar only and the Dock")
    }

    /// Other installed copies (fixture bundles): which count, which is newer,
    /// and agent configs that started an old copy pointed at this one.
    @MainActor
    static func appCopiesTest() throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("minutes-copies-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: fixture) }
        let system = fixture.appendingPathComponent("Applications", isDirectory: true)
        let user = fixture.appendingPathComponent("home/Applications", isDirectory: true)
        let folders = [system, user]
        let id = AppFolder.realIdentifier

        func bundle(_ folder: URL, _ name: String = "Minutes.app", id: String = id, version: String, build: String) throws -> URL {
            let app = folder.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: app.appendingPathComponent("Contents/MacOS", isDirectory: true), withIntermediateDirectories: true)
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "Minutes",
                                        "CFBundleShortVersionString": version, "CFBundleVersion": build]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        func copy(_ url: URL) throws -> AppCopies.Copy {
            guard let copy = AppCopies.Copy(at: url, bundleID: id) else {
                throw LLMError.notConfigured("Couldn't read the fixture bundle \(url.lastPathComponent)")
            }
            return copy
        }

        // Which copies count.
        let current = try copy(bundle(system, version: "0.2.1", build: "3"))
        let old = try bundle(user, version: "0.1.0", build: "1")
        let derived = try bundle(fixture.appendingPathComponent("DerivedData/Build/Products/Release"), version: "0.3.0", build: "9")
        let trashed = try bundle(user.appendingPathComponent(".Trash"), version: "0.4.0", build: "10")
        let testCopy = try bundle(user, "Minutes Test.app", id: "com.devenio.Minutes.test", version: "0.5.0", build: "11")
        let link = user.appendingPathComponent("Minutes Link.app")
        try files.createSymbolicLink(at: link, withDestinationURL: current.url)
        let others = AppCopies.others(than: current, folders: folders, known: [derived, trashed, testCopy, link, old])
        out("other copies: \(others.map { "\($0.place)/\($0.url.lastPathComponent) \($0.version)" })")
        guard others.map(\.url.path) == [old.standardizedFileURL.path], others.first?.build == 1,
              AppCopies.isInstalled(current.url, folders: folders), !AppCopies.isInstalled(derived, folders: folders),
              !AppCopies.isInstalled(trashed, folders: folders) else {
            throw LLMError.notConfigured("Only the old copy in ~/Applications should count (not DerivedData, the Trash, the test copy or a link to this one)")
        }

        // Which is newer.
        let versions = fixture.appendingPathComponent("versions", isDirectory: true)
        let a = try copy(bundle(versions, "A.app", version: "0.2.9", build: "3"))
        let b = try copy(bundle(versions, "B.app", version: "0.2.10", build: "3"))
        let c = try copy(bundle(versions, "C.app", version: "0.1.0", build: "4"))
        guard b.isNewer(than: a), !a.isNewer(than: b), c.isNewer(than: b), !a.isNewer(than: a), current.isNewer(than: others[0]) else {
            throw LLMError.notConfigured("Copies are ordered by build, then version")
        }
        out("newer: build first, then version (0.2.10 after 0.2.9)")

        // Agent apps that started the old copy now start this one.
        let oldExecutable = try copy(old).executable.path
        func json(_ object: [String: Any], _ name: String) throws -> URL {
            let url = fixture.appendingPathComponent(name)
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
            return url
        }
        let claude = try json(["theme": "dark", "mcpServers": [
            "minutes": ["command": oldExecutable, "args": ["--mcp"], "env": ["A": "1"]],
            "other": ["command": "/bin/echo"]]], "claude.json")
        let cursor = try json(["mcpServers": ["minutes": ["command": "/elsewhere/Minutes", "args": ["--mcp"]]]], "cursor.json")
        let cursorBefore = try Data(contentsOf: cursor)
        let claudeCode = try json(["mcpServers": ["minutes": ["command": oldExecutable, "args": ["--mcp"]]]], "claude-code.json")
        let codex = fixture.appendingPathComponent("config.toml")
        try "model = \"x\"\n\n[mcp_servers.minutes]\ncommand = \"\(oldExecutable)\"\nargs = [\"--mcp\"]\n\n[other]\nkey = 1\n"
            .write(to: codex, atomically: true, encoding: .utf8)
        let codexOff = fixture.appendingPathComponent("config-off.toml")
        let offText = "[mcp_servers.minutes]\ncommand = \"\(oldExecutable)\"\nenabled = false\n"
        try offText.write(to: codexOff, atomically: true, encoding: .utf8)

        let result = AgentSetup.repoint(from: oldExecutable, files: [
            .claudeDesktop: claude, .cursor: cursor, .claudeCode: claudeCode, .chatGPT: codex])
        out("updated: \(result.updated.map(\.title)) · still the old copy: \(result.manual.map(\.title))")
        let claudeConfig = try JSONSerialization.jsonObject(with: Data(contentsOf: claude)) as? [String: Any]
        let servers = claudeConfig?["mcpServers"] as? [String: Any]
        let minutes = servers?["minutes"] as? [String: Any]
        let codexText = try String(contentsOf: codex, encoding: .utf8)
        guard Set(result.updated) == [.claudeDesktop, .chatGPT], result.manual == [.claudeCode],
              AgentSetup.isConnected(.claudeDesktop, file: claude), (minutes?["env"] as? [String: String]) == ["A": "1"],
              servers?["other"] != nil, claudeConfig?["theme"] as? String == "dark",
              try Data(contentsOf: cursor) == cursorBefore,
              AgentSetup.configuredCommand(.claudeCode, file: claudeCode) == oldExecutable,
              AgentSetup.isConnected(.chatGPT, file: codex), codexText.contains("model = \"x\""), codexText.contains("[other]") else {
            throw LLMError.notConfigured("Agent configs weren't pointed at this copy correctly")
        }
        guard AgentSetup.repoint(from: oldExecutable, files: [.chatGPT: codexOff]).updated.isEmpty,
              try String(contentsOf: codexOff, encoding: .utf8) == offText else {
            throw LLMError.notConfigured("A switched-off server was turned back on")
        }
        out("Claude and Codex now start this copy (the rest of their configs kept); Cursor, elsewhere, and a switched-off entry untouched")
    }

    static func dictationTextTest() async throws {
        let cases: [(String, String)] = [
            ("So um I think we should uh move it to Thursday.", "So I think we should move it to Thursday."),
            ("Send the the notes to Priya.", "Send the notes to Priya."),
            ("I said that that was fine.", "I said that that was fine."),
            ("First point new line second point.", "First point\nSecond point."),
            ("Dear Dan, new paragraph thanks for the update.", "Dear Dan,\n\nThanks for the update."),
            ("Move it to Thursday. Actually Friday. Scratch that. Keep Thursday.", "Move it to Thursday. Keep Thursday."),
            ("Um, okay. Hmm, let's ship it", "Okay. Let's ship it"),
            ("The budget is 12,000 , right ?", "The budget is 12,000, right?"),
            ("Move it to Thursday, new line. Please send them, new paragraph, thanks.", "Move it to Thursday.\nPlease send them.\n\nThanks."),
            ("Hi team, new line we shipped. Best, new line Alex", "Hi team,\nWe shipped. Best,\nAlex"),
        ]
        var failures = 0
        for (input, expected) in cases {
            let got = DictationText.clean(input)
            let ok = got == expected
            if !ok { failures += 1 }
            out("\(ok ? "ok  " : "FAIL") \(input.debugDescription) → \(got.debugDescription)\(ok ? "" : "  (expected \(expected.debugDescription))")")
        }
        await MainActor.run {
            out("paste key for v: \(TextInserter.keyCode(for: "v").map(String.init) ?? "none") · accessibility: \(TextInserter.isTrusted) · secure input: \(TextInserter.secureInputActive)")
            // Only checks that the shortcut watcher can start; nothing is listened to.
            let monitor = HotkeyMonitor()
            let started = monitor.start()
            monitor.stop()
            out("shortcut watcher starts: \(started)")
        }
        if failures > 0 { throw LLMError.notConfigured("\(failures) cleanup case(s) failed") }
    }

    /// Runs a recording through the dictation recognizer as if it were the
    /// microphone, then applies the text style.
    static func dictationTest(_ path: String) async throws {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let speech = SpeechEngine(setting: value("--speech") ?? "apple")
        let style = DictationStyle(rawValue: value("--style") ?? "clean") ?? .clean
        let started = Date()
        let recognizer: any DictationRecognizer
        switch speech {
        case .apple:
            let locale = await AppleDictationRecognizer.locale(preferred: "")
            recognizer = try await AppleDictationRecognizer(locale: locale, long: args.contains("--long"), vocabulary: ["Priya", "Okafor"])
        case .parakeet(let model):
            recognizer = ParakeetDictationRecognizer(runtime: try await Parakeet.runtime(for: model))
        }
        out("speech: \(speech.name) · ready in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        let partials = PartialLog()
        try await recognizer.start { partials.add($0) }
        // --prewarm: start loading the polishing model at "key down", as the app does.
        if args.contains("--prewarm") {
            try await MainActor.run { try LLMClient(settings: .current) }.prewarm()
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let resampler = MonoResampler(outputFormat: recognizer.format)
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4800) else { break }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            if let converted = resampler.convert(buffer) { recognizer.feed(converted) }
            if args.contains("--realtime") {
                try await Task.sleep(for: .seconds(Double(buffer.frameLength) / file.processingFormat.sampleRate))
            }
        }
        let stopped = Date()
        let raw = await recognizer.finish()
        out("live updates: \(partials.count) · last: \(partials.last.prefix(80))")
        out("heard (\(String(format: "%.2f", Date().timeIntervalSince(stopped))) s after stopping): \(raw)")
        var text = raw
        switch style {
        case .exact: break
        case .clean: text = DictationText.clean(raw)
        case .polish:
            // --twice: polish again in the same process, to see the warm time.
            for round in 1...(args.contains("--twice") ? 2 : 1) {
                let polishStarted = Date()
                do {
                    let client = try await MainActor.run { try LLMClient(settings: .current) }
                    text = try await DictationText.polish(raw, appName: "Mail", client: client, timeout: .seconds(60))
                    out("polish \(round) (\(client.provider.rawValue) \(client.model)): \(String(format: "%.2f", Date().timeIntervalSince(polishStarted))) s")
                } catch {
                    out("polish \(round) failed after \(String(format: "%.2f", Date().timeIntervalSince(polishStarted))) s (\(error.localizedDescription)); cleaned up instead")
                    text = DictationText.clean(raw)
                }
            }
        }
        out("\(style.rawValue): \(text.debugDescription)")
    }

    /// The first half of a clip goes in before the speech model is connected
    /// (as when you start talking while it loads); all of it should be heard.
    static func dictationPipeTest(_ path: String) async throws {
        let args = CommandLine.arguments
        let speech = SpeechEngine(setting: args.firstIndex(of: "--speech").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "apple")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        var buffers: [AVAudioPCMBuffer] = []
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else { break }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            buffers.append(buffer)
        }
        let levels = PartialLog()
        let pipe = DictationPipe { levels.add(String($0)) }
        let half = buffers.count / 2
        for buffer in buffers[..<half] { pipe.push(buffer) }
        let recognizer: any DictationRecognizer
        switch speech {
        case .apple:
            recognizer = try await AppleDictationRecognizer(locale: await AppleDictationRecognizer.locale(preferred: ""), long: false, vocabulary: [])
        case .parakeet(let model):
            recognizer = ParakeetDictationRecognizer(runtime: try await Parakeet.runtime(for: model))
        }
        try await recognizer.start { _ in }
        pipe.connect(recognizer)
        for buffer in buffers[half...] { pipe.push(buffer) }
        let heard = await recognizer.finish()
        out("\(speech.name): \(half) of \(buffers.count) buffers arrived before the model was ready")
        out("heard: \(heard.debugDescription)")
    }

    private final class PartialLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ text: String) { lock.withLock { values.append(text) } }
        var count: Int { lock.withLock { values.count } }
        var last: String { lock.withLock { values.last ?? "" } }
    }

    @MainActor
    static func hudTest(_ path: String) async throws {
        #if DEBUG
        let controller = DictationController()
        let states: [(DictationController.Phase, String, Float)] = [
            (.listening, "", 0.002),
            (.listening, "So I think we should move the launch to Thursday and send the notes to Priya", 0.03),
            (.polishing, "", 0),
            (.done("Inserted into Mail"), "", 0),
            (.failed("Copied — allow Minutes in Accessibility to paste it for you."), "", 0),
        ]
        var images: [NSImage] = []
        for (phase, text, level) in states {
            controller.preview(phase, text: text, level: level)
            let renderer = ImageRenderer(content: DictationHUDView(dictation: controller)
                .background(Color(nsColor: .windowBackgroundColor)))
            renderer.scale = 2
            if let image = renderer.nsImage { images.append(image) }
        }
        try stacked(images).write(to: URL(fileURLWithPath: path))
        out("rendered \(images.count) states to \(path)")
        #endif
    }

    /// Pictures stacked top to bottom, as PNG data.
    @MainActor
    private static func stacked(_ images: [NSImage]) throws -> Data {
        let width = images.map(\.size.width).max() ?? 0
        let height = images.reduce(0) { $0 + $1.size.height }
        let sheet = NSImage(size: NSSize(width: width, height: height))
        sheet.lockFocus()
        var y = height
        for image in images {
            y -= image.size.height
            image.draw(at: NSPoint(x: 0, y: y), from: .zero, operation: .sourceOver, fraction: 1)
        }
        sheet.unlockFocus()
        guard let tiff = sheet.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw LLMError.notConfigured("Couldn't render")
        }
        return png
    }

    /// Steps `MeetingEndRules` through made-up time, 1.5 s at a time like
    /// the call detector's poll.
    private final class MeetingTimeline {
        var rules: MeetingEndRules
        var t: TimeInterval = 0
        var lastWords: TimeInterval?
        let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)

        init(_ rules: MeetingEndRules = MeetingEndRules()) { self.rules = rules }

        /// Returns each change of reason, timed from the start of this run.
        @discardableResult
        func run(_ seconds: TimeInterval, apps: [String: MeetingEndRules.App] = [:], talking: Bool = false,
                 quietMinutes: Int = 5) -> [(at: TimeInterval, reason: MeetingEndRules.Reason?)] {
            var changes: [(at: TimeInterval, reason: MeetingEndRules.Reason?)] = []
            let begin = t
            while t < begin + seconds {
                t += 1.5
                if talking { lastWords = t }
                let before = rules.reason
                rules.step(now: origin + t, apps: apps, lastWords: lastWords.map { origin + $0 }, quietMinutes: quietMinutes)
                if rules.reason != before { changes.append((t - begin, rules.reason)) }
            }
            return changes
        }

        func keep() { rules.keep(now: origin + t) }
    }

    /// When a recorded meeting counts as over, on made-up timelines; with a
    /// path, also draws the popup in each state.
    @MainActor
    static func meetingEndTest(_ path: String?) async throws {
        typealias App = MeetingEndRules.App
        let zoom = ["zoom": App(name: "Zoom", inCall: true, busy: true)]
        // Muted yourself: the mic is off, the others still play.
        let zoomMuted = ["zoom": App(name: "Zoom", inCall: false, busy: true)]
        let chrome = ["chrome": App(name: "Google Chrome", inCall: true, busy: true)]
        var failures: [String] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            out((ok ? "ok    " : "FAIL  ") + name + (detail.isEmpty ? "" : " — " + detail))
            if !ok { failures.append(name) }
        }
        func show(_ changes: [(at: TimeInterval, reason: MeetingEndRules.Reason?)]) -> String {
            changes.isEmpty ? "no change" : changes.map { c in
                "\(String(format: "%.1f", c.at)) s: \(c.reason.map(MeetingEndMonitor.describe) ?? "cleared")"
            }.joined(separator: ", ")
        }

        // A Zoom call, then it ends.
        let call = MeetingTimeline()
        var changes = call.run(60, apps: zoom, talking: true)
        check("no question during the call", changes.isEmpty, show(changes))
        changes = call.run(30)
        check("asks about 10 s after the call app goes quiet",
              changes.count == 1 && changes[0].reason == .callEnded(app: "Zoom")
                && (MeetingEndRules.callGrace...MeetingEndRules.callGrace + 3).contains(changes[0].at), show(changes))
        changes = call.run(3, apps: zoom)
        check("the call coming back takes it back", changes.count == 1 && changes[0].reason == nil, show(changes))
        changes = call.run(20)
        check("asks again when it goes quiet again", changes.first?.reason == .callEnded(app: "Zoom"), show(changes))
        call.keep()
        changes = call.run(150)
        check("Keep Recording: doesn't ask about that call again", changes.isEmpty, show(changes))
        changes = call.run(300)
        let quietAt = call.t - 300 + (changes.first?.at ?? 0)
        check("then asks once it's been quiet 5 minutes since the last words",
              changes.count == 1 && changes[0].reason == .quiet(minutes: 5) && quietAt - 60 >= 300 && quietAt - 60 < 303,
              show(changes))
        changes = call.run(3, talking: true)
        check("words take the silence question back", changes.count == 1 && changes[0].reason == nil, show(changes))

        // In a room: Chrome uses the mic for a few seconds.
        let room = MeetingTimeline()
        room.run(60, talking: true)
        room.run(6, apps: chrome, talking: true)
        changes = room.run(60, talking: true)
        check("a few seconds of mic use isn't a call", changes.isEmpty, show(changes))

        // Silence before anyone has spoken (waiting for people to join).
        let waiting = MeetingTimeline()
        changes = waiting.run(900)
        check("silence doesn't count before anyone speaks", changes.isEmpty, show(changes))

        // Muted on a call where no one speaks for a long time.
        let muted = MeetingTimeline()
        muted.run(60, apps: zoom, talking: true)
        changes = muted.run(900, apps: zoomMuted)
        check("a muted, silent call is still going on", changes.isEmpty, show(changes))

        // Call detection started the recording, so Zoom counts at once.
        let detected = MeetingTimeline(MeetingEndRules(callApp: "zoom", name: "Zoom"))
        detected.run(4, apps: zoom, talking: true)
        changes = detected.run(20)
        check("the call that started the recording counts at once", changes.first?.reason == .callEnded(app: "Zoom"), show(changes))

        // Back to back: Zoom ends, a Meet call starts in Chrome.
        let backToBack = MeetingTimeline()
        backToBack.run(60, apps: zoom, talking: true)
        backToBack.run(15)
        changes = backToBack.run(60, apps: chrome, talking: true)
        check("the next call doesn't take back the question about the last one", changes.isEmpty, show(changes))

        // Keep Recording through a silence: wait for words before asking again.
        let silence = MeetingTimeline()
        silence.run(10, talking: true)
        changes = silence.run(310)
        check("asks after 5 quiet minutes", changes.first?.reason == .quiet(minutes: 5), show(changes))
        silence.keep()
        changes = silence.run(1800)
        check("Keep Recording: doesn't ask again in the same silence", changes.isEmpty, show(changes))
        silence.run(3, talking: true)
        changes = silence.run(310)
        check("asks again after new words and another quiet stretch", changes.first?.reason == .quiet(minutes: 5), show(changes))
        let never = MeetingTimeline()
        never.run(10, talking: true)
        changes = never.run(1800, quietMinutes: 0)
        check("\"Never\" turns silence off", changes.isEmpty, show(changes))

        // The Mac sleeps mid-call: that hour isn't time in a call.
        var sleepy = MeetingEndRules()
        let origin = Date(timeIntervalSinceReferenceDate: 800_000_000)
        sleepy.step(now: origin, apps: chrome, lastWords: nil, quietMinutes: 5)
        sleepy.step(now: origin + 3600, apps: chrome, lastWords: nil, quietMinutes: 5)
        sleepy.step(now: origin + 3601, apps: [:], lastWords: nil, quietMinutes: 5)
        sleepy.step(now: origin + 3630, apps: [:], lastWords: nil, quietMinutes: 5)
        check("time asleep doesn't make a blip a call", sleepy.reason == nil)

        let empty = Meeting(duration: 40)
        let cleanupOff = AutomaticRecordingFilter(minimumSeconds: 0, discardWithoutSpeech: false)
        check("automatic recording cleanup is opt-in",
              cleanupOff.discardReason(for: empty, automaticallyStarted: true) == nil)
        let noSpeech = AutomaticRecordingFilter(minimumSeconds: 0, discardWithoutSpeech: true)
        check("an empty automatic recording is discarded",
              noSpeech.discardReason(for: empty, automaticallyStarted: true) == .noTranscript)
        check("an empty recording the user started is kept",
              noSpeech.discardReason(for: empty, automaticallyStarted: false) == nil)
        var withSpeech = empty
        withSpeech.transcript = [TranscriptSegment(speaker: .them, start: 5, end: 7, text: "明日は九時です。")]
        check("speech in any language counts",
              noSpeech.discardReason(for: withSpeech, automaticallyStarted: true) == nil)
        let short = AutomaticRecordingFilter(minimumSeconds: 45, discardWithoutSpeech: false)
        check("an automatic recording below the minimum is discarded even with speech",
              short.discardReason(for: withSpeech, automaticallyStarted: true) == .tooShort)
        withSpeech.duration = 45
        check("an automatic recording at the minimum is kept",
              short.discardReason(for: withSpeech, automaticallyStarted: true) == nil)
        var withNotes = empty
        withNotes.notes = "Send the invoice on Friday."
        check("automatic recordings with personal notes are kept by both rules",
              short.discardReason(for: withNotes, automaticallyStarted: true) == nil
                && noSpeech.discardReason(for: withNotes, automaticallyStarted: true) == nil)

        #if DEBUG
        if let path {
            let monitor = MeetingEndMonitor()
            let states: [(MeetingEndMonitor.Card, Bool)] = [
                (.ending(.callEnded(app: "Zoom"), deadline: nil), false),
                (.ending(.quiet(minutes: 5), deadline: Date().addingTimeInterval(11)), false),
                (.stopped(automatically: true), true),
            ]
            var images: [NSImage] = []
            for (card, notes) in states {
                monitor.preview(card, title: "Weekly design review", recordedFor: 42 * 60, notesComing: notes)
                let renderer = ImageRenderer(content: MeetingEndCard(monitor: monitor)
                    .background(Color(nsColor: .windowBackgroundColor)))
                renderer.scale = 2
                if let image = renderer.nsImage { images.append(image) }
            }
            // The real panel, while another app is active, as it appears in a call.
            for (card, _) in states.prefix(2) {
                if let image = await monitor.snapshotPanel(card) { images.append(image) }
            }
            try stacked(images).write(to: URL(fileURLWithPath: path))
            out("rendered \(images.count) states to \(path) (the last 2 from the panel on screen; app active: \(NSApp.isActive))")
            let clicked = await monitor.clickKeepOnPanel()
            check("a click on Keep Recording works without Minutes being active", clicked && !NSApp.isActive)
        }
        #endif

        guard failures.isEmpty else {
            throw LLMError.notConfigured("\(failures.count) meeting-end check(s) failed: \(failures.joined(separator: "; "))")
        }
    }

    static func popularTest() async throws {
        let started = Date()
        let mlx = try await HubCatalog.popularMLX()
        out("MLX top \(mlx.count) for \(Fmt.bytes(Int64(ProcessInfo.processInfo.physicalMemory))) of memory (\(String(format: "%.1f", Date().timeIntervalSince(started))) s):")
        for m in mlx { out("  \(m.id) · \(HubCatalog.count(m.downloads)) · \(Fmt.bytes(m.bytes)) · \(m.modelType)") }
        let counts = await HubCatalog.downloads(of: ParakeetModel.allCases.map(\.repo))
        out("speech models by downloads:")
        for model in ParakeetModel.allCases.sorted(by: { (counts[$0.repo] ?? -1) > (counts[$1.repo] ?? -1) }) {
            out("  \(model.name) · \(counts[model.repo].map { HubCatalog.count($0) } ?? "?")")
        }
    }

    /// Draws the start of a transcript the way the Transcript tab shows it.
    @MainActor
    private static func render(_ meeting: Meeting, to url: URL) throws {
        guard let app = AppModel.shared else { throw LLMError.notConfigured("No app model to render with") }
        let view = VStack(alignment: .leading, spacing: 12) {
            PeopleStrip(meeting: meeting)
            ForEach(meeting.transcript.prefix(7)) { segment in
                SegmentBubble(speaker: segment.speaker, label: meeting.label(for: segment),
                              voice: segment.voice.map { VoiceTag(meeting: meeting, id: $0) },
                              time: segment.start, text: segment.text, isVolatile: false)
            }
        }
        .padding(16)
        .frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(app)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw LLMError.notConfigured("Couldn't render")
        }
        try png.write(to: url)
    }

    /// Downloads a Parakeet model (by its setting name) or an MLX model (by Hugging Face id).
    static func downloadTest(_ name: String) async throws {
        let started = Date()
        if name == "speakers" {
            try await SpeakerSeparation.download { out("progress \(Int($0 * 100))%") }
            out("installed: \(SpeakerSeparation.isInstalled) · \(Fmt.bytes(SpeakerSeparation.diskSize))")
        } else if let model = ParakeetModel(rawValue: name) {
            try await Parakeet.download(model) { out("progress \(Int($0 * 100))%") }
            out("installed: \(Parakeet.isInstalled(model)) · \(Fmt.bytes(Parakeet.diskSize(model))) at \(Parakeet.directory(for: model).path)")
        } else {
            try await LocalLLM.download(name) { fraction in
                ProgressPrinter.shared.report(fraction)
            }
            out("installed: \(LocalLLM.isInstalled(name)) · \(LocalLLM.installed().map { "\($0.id) \(Fmt.bytes($0.bytes))" })")
        }
        out("took \(String(format: "%.0f", Date().timeIntervalSince(started))) s")
    }

    /// Transcribes a file (or reads a saved meeting.json), then writes notes with the given provider.
    static func enhanceTest(provider: String, model: String, path: String, context: Int?) async throws {
        guard let kind = LLMClient.Provider(rawValue: provider) else { throw LLMError.notConfigured("Unknown provider \(provider)") }
        var meeting = Meeting()
        if path.hasSuffix(".json") {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            meeting = try decoder.decode(Meeting.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            out("decoded: template=\(meeting.template.rawValue) speakers=\(Set(meeting.transcript.map(\.speaker.rawValue)).sorted())")
        } else {
            var segments = TranscriptMerge.merge(try await Transcription.transcribeFile(url: URL(fileURLWithPath: path), engine: .apple, localeIdentifier: ""), maxGap: 1.5, maxChars: 400)
            for i in segments.indices { segments[i].speaker = i % 2 == 0 ? .them : .me }
            meeting.notes = "webinar plan\nlaunch date?"
            meeting.duration = segments.last?.end ?? 0
            meeting.transcript = segments
        }
        out("transcript lines: \(meeting.transcript.count)")

        var client = LLMClient(provider: kind, model: model, baseURL: kind == .ollama ? AppSettings.defaultOllamaURL : "")
        if kind == .mlx, !LocalLLM.isInstalled(model) { throw LLMError.notConfigured("\(model) isn't downloaded. Run --selftest-download \(model) first.") }
        client.contextOverride = context
        out("context tokens: \(await client.contextTokens())")
        var last = ""
        try await NotesWriter.enhance(meeting, client: client, userName: "Alex",
                                      status: { s in if let s { out("STATUS: \(s)") } },
                                      onText: { text in last = text })
        out("----- NOTES -----\n\(last)\n-----------------")
    }
}

/// Prints download progress in 10% steps.
@MainActor
private final class ProgressPrinter {
    static let shared = ProgressPrinter()
    private var last = -1

    func report(_ fraction: Double) {
        let step = Int(fraction * 10)
        guard step != last else { return }
        last = step
        SelfTest.out("progress \(step * 10)%")
    }
}


// MARK: - A tiny HTTP server for the integrations test

/// Accepts POSTs on 127.0.0.1 and answers each with `reply`.
final class LocalHTTPServer: @unchecked Sendable {
    struct Status { var code: Int }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "selftest.http")
    private let reply: String
    private let lock = NSLock()
    private var received: [String] = []
    private var status = Status(code: 200)
    private(set) var port: UInt16 = 0

    var requests: [String] { lock.withLock { received } }
    var nextStatus: Status {
        get { lock.withLock { status } }
        set { lock.withLock { status = newValue } }
    }

    private init(reply: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.reply = reply
    }

    static func start(reply: String) async throws -> LocalHTTPServer {
        let server = try LocalHTTPServer(reply: reply)
        server.listener.newConnectionHandler = { [server] connection in
            connection.start(queue: server.queue)
            server.read(connection, Data())
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // Called on the server's queue, one state at a time.
            server.listener.stateUpdateHandler = { [server] state in
                guard server.port == 0 else { return }
                switch state {
                case .ready:
                    server.port = server.listener.port?.rawValue ?? 1
                    continuation.resume()
                case .failed(let error):
                    server.port = 1
                    continuation.resume(throwing: error)
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, done, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            let text = String(decoding: buffer, as: UTF8.self)
            if let headerEnd = text.range(of: "\r\n\r\n") {
                let headers = text[..<headerEnd.lowerBound].lowercased()
                let length = headers.components(separatedBy: "\r\n")
                    .first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                let headerBytes = text[..<headerEnd.upperBound].utf8.count
                if buffer.count >= headerBytes + length {
                    lock.withLock { received.append(text) }
                    let code = nextStatus.code
                    let location = (300..<400).contains(code) ? "Location: /elsewhere\r\n" : ""
                    let response = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\n\(location)Content-Type: application/json\r\nContent-Length: \(reply.utf8.count)\r\nConnection: close\r\n\r\n\(reply)"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
            }
            if done || error != nil {
                connection.cancel()
                return
            }
            read(connection, buffer)
        }
    }
}


// MARK: - An MCP client for the MCP test

/// Starts this binary with --mcp on a throwaway folder and talks to it a line
/// at a time.
final class MCPTestClient: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let lock = NSCondition()
    private var lines: [String] = []
    private var buffer = Data()
    private var nextID = 1

    init(folder: URL, environment extra: [String: String] = [:]) throws {
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--mcp"]
        var env = ProcessInfo.processInfo.environment
        env["MINUTES_MCP_TEST"] = folder.path
        for (k, v) in extra { env[k] = v }
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            self.lock.lock()
            self.buffer.append(data)
            while let newline = self.buffer.firstIndex(of: 0x0A) {
                self.lines.append(String(decoding: self.buffer[self.buffer.startIndex..<newline], as: UTF8.self))
                self.buffer.removeSubrange(self.buffer.startIndex...newline)
            }
            self.lock.signal()
            self.lock.unlock()
        }
        try process.run()
    }

    func request(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        let id = nextID
        nextID += 1
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: message)
        return try raw(String(decoding: data, as: UTF8.self))
    }

    func notify(_ method: String) {
        input.fileHandleForWriting.write(Data("{\"jsonrpc\":\"2.0\",\"method\":\"\(method)\"}\n".utf8))
    }

    /// Sends a line and waits for the next reply.
    func raw(_ line: String) throws -> [String: Any] {
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
        lock.lock()
        defer { lock.unlock() }
        let deadline = Date().addingTimeInterval(15)
        while lines.isEmpty {
            guard lock.wait(until: deadline) else { throw IntegrationRunner.Failure("No answer from the MCP server to: \(line.prefix(80))") }
        }
        let reply = lines.removeFirst()
        guard let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else {
            throw IntegrationRunner.Failure("Not JSON: \(reply.prefix(200))")
        }
        return object
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        output.fileHandleForReading.readabilityHandler = nil
    }
}
