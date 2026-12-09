#if DEBUG
import SwiftUI
import AppKit

/// Product shots for the README, drawn from the app's own views (notes
/// renderer, transcript bubbles, dictation bar) with made-up data, in a
/// window-like frame. Run: Minutes --selftest-brand-shots docs/images
@MainActor
enum BrandShots {
    static func render(to directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let meeting = sampleMeeting()
        try save(NotesShot(meeting: meeting), to: directory.appendingPathComponent("notes.png"))
        try save(TranscriptShot(meeting: meeting), to: directory.appendingPathComponent("transcript.png"))
        try save(DictationShot(), to: directory.appendingPathComponent("dictation.png"))
        try save(MinShot(), to: directory.appendingPathComponent("min.png"))

        // The welcome guide has AppKit controls, which ImageRenderer can't
        // draw, so it's drawn in an offscreen window first. The real window
        // keeps 32 pt for its hidden title bar; the backgrounds run up behind it.
        let size = CGSize(width: OnboardingView.size.width, height: OnboardingView.size.height + 32)
        // A made-up name rather than this Mac's user.
        let suite = "com.devenio.Minutes.brand-shots"
        let sample = UserDefaults(suiteName: suite) ?? .standard
        sample.set("Alex Rivera", forKey: AppSettings.Key.userName)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let guide = try await capture(
            OnboardingView(guide: Onboarding(step: .welcome, preview: true))
                .safeAreaPadding(.top, 32)
                .defaultAppStorage(sample)
                .environment(\.appearsActive, true),
            size: size)
        try save(Stage { WindowFrame(width: size.width, height: size.height, titleBar: false) { Image(nsImage: guide) } },
                 to: directory.appendingPathComponent("welcome.png"))
    }

    /// Draws a view in an offscreen window, the way a window shows it.
    private static func capture(_ view: some View, size: CGSize) async throws -> NSImage {
        guard let app = AppModel.shared else { throw LLMError.notConfigured("No app model") }
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: view.environment(app))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(1200))
        // At 2x, whatever the screen.
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2,
                                         pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else {
            throw LLMError.notConfigured("Couldn't draw the welcome guide")
        }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private static func save(_ view: some View, to url: URL) throws {
        guard let app = AppModel.shared else { throw LLMError.notConfigured("No app model") }
        let renderer = ImageRenderer(content: view
            .environment(app)
            .environment(\.colorScheme, .light))
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw LLMError.notConfigured("Couldn't render \(url.lastPathComponent)")
        }
        try png.write(to: url)
    }

    static func sampleMeeting() -> Meeting {
        var m = Meeting()
        m.title = "Onboarding launch sync"
        m.createdAt = Calendar.current.date(bySettingHour: 10, minute: 30, second: 0, of: Date()) ?? Date()
        m.duration = 32 * 60
        m.attendees = ["Priya Shah", "Dan Okafor"]
        m.voices = [Voice(id: 1, name: "Priya Shah", personID: UUID()), Voice(id: 2, name: "Dan Okafor")]
        let lines: [(Speaker, Int?, Double, String)] = [
            (.them, 1, 4, "Thanks for joining. Let's go through the launch plan for the new onboarding flow."),
            (.them, 2, 11, "Design is nearly done. We just need sign-off on the empty states by Friday."),
            (.me, nil, 19, "What's still blocking engineering?"),
            (.them, 1, 23, "The payments API. They promised it for next Tuesday, so we'll stub the checkout screen until then."),
            (.them, 2, 34, "I'll chase the sign-off with the design team today."),
            (.me, nil, 39, "Great. Budget stays at twelve thousand unless the sponsor adds more."),
        ]
        m.transcript = lines.map { speaker, voice, start, text in
            TranscriptSegment(speaker: speaker, start: start, end: start + 6, text: text, voice: voice)
        }
        m.enhancedNotes = """
        ## Summary
        The team confirmed the **March 3** launch for the new onboarding flow. Checkout will be stubbed until the payments API lands next Tuesday.

        ## Key Points
        ### Design
        - Empty states need sign-off by **Friday**
        - Everything else is ready for handoff

        ### Engineering
        - Blocked on the payments API, promised for next Tuesday
          - Stubbing checkout keeps the launch date safe

        ## Decisions
        1. Stub the checkout screen instead of waiting
        2. Budget stays at $12,000 unless the sponsor adds more

        ## Action Items
        - [ ] **Priya** — Share the stub plan (by tomorrow)
        - [ ] **Dan** — Chase design sign-off today
        - [x] **Me** — Confirm the launch date with marketing
        """
        return m
    }
}

// MARK: - Frames

/// A light macOS-style window with traffic lights: above the content, or
/// over it for a window whose title bar is hidden.
private struct WindowFrame<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    var titleBar = true
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if titleBar {
                lights.frame(height: 38)
            }
            content
        }
        .overlay(alignment: .topLeading) {
            if !titleBar {
                lights.frame(height: 32)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.black.opacity(0.10)))
        // The shadow belongs to the window's shape, not to everything inside it.
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white)
                .shadow(color: .black.opacity(0.16), radius: 30, y: 14))
    }
}

extension WindowFrame {
    private var lights: some View {
        HStack(spacing: 8) {
            ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                     Color(red: 0.16, green: 0.78, blue: 0.25)], id: \.self) { color in
                Circle().fill(color).frame(width: 12, height: 12)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }
}

/// The brand's paper field around a shot.
private struct Stage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(56)
            .background(Color(red: 0.984, green: 0.965, blue: 0.945))
    }
}

// MARK: - Shots

private struct NotesShot: View {
    let meeting: Meeting

    var body: some View {
        Stage {
            WindowFrame(width: 1180, height: 900) {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    detail
                }
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Search meetings").foregroundStyle(.tertiary)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(7)
            .background(.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            .padding(.bottom, 10)
            sectionTitle("Today")
            row(meeting.title, "10:30 AM · 32 min · 2 people", selected: true)
            row("Design review", "9:00 AM · 45 min · 5 people")
            sectionTitle("Yesterday")
            row("1:1 with Priya", "4:00 PM · 28 min · Priya Shah")
            row("Hiring sync", "11:00 AM · 50 min · 4 people")
            row("Q2 planning", "9:30 AM · 1h 5m · 6 people")
            Spacer()
        }
        .padding(14)
        .frame(width: 270)
        .background(Color(red: 0.955, green: 0.95, blue: 0.95))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
            .padding(.leading, 8)
    }

    private func row(_ title: String, _ subtitle: String, selected: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(subtitle).font(.system(size: 11)).foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(meeting.title).font(.display(30))
                HStack(spacing: 18) {
                    Label(meeting.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                    Label(Fmt.duration(meeting.duration), systemImage: "clock")
                    Label(meeting.attendees.joined(separator: ", "), systemImage: "person.2")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Reading.margin)
            .padding(.top, 18)
            .padding(.bottom, 20)
            Divider()
            HStack(spacing: 0) {
                ForEach(["Notes", "My Notes", "Transcript"], id: \.self) { tab in
                    Text(tab)
                        .font(.system(size: 12, weight: tab == "Notes" ? .semibold : .regular))
                        .padding(.vertical, 4)
                        .frame(width: 110)
                        .background(tab == "Notes" ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(tab == "Notes" ? 0.12 : 0), radius: 1, y: 0.5)
                }
            }
            .padding(2)
            .background(.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: .infinity)
            .padding(.top, 18)
            .padding(.bottom, 24)
            MarkdownView(text: meeting.enhancedNotes ?? "")
                .padding(.horizontal, Reading.margin)
                .frame(maxWidth: Reading.width, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
    }
}

private struct TranscriptShot: View {
    let meeting: Meeting

    var body: some View {
        Stage {
            WindowFrame(width: 720, height: 580) {
                VStack(alignment: .leading, spacing: 18) {
                    PeopleStrip(meeting: meeting)
                        .padding(.bottom, 4)
                    ForEach(meeting.transcript) { segment in
                        SegmentBubble(speaker: segment.speaker, label: meeting.label(for: segment),
                                      voice: segment.voice.map { VoiceTag(meeting: meeting, id: $0) },
                                      time: segment.start, text: segment.text, isVolatile: false)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .background(Color.secondary.opacity(0.05))
            }
        }
    }
}

/// Min through a meeting, for the README.
private struct MinShot: View {
    private let moments: [(Min.Pose, String, Double)] = [
        (.wave, "Hello", 1.3), (.listen, "Listening", 1.71), (.think, "Thinking", 1.3),
        (.write, "Writing", 2.1), (.celebrate, "Done!", 1.55),
    ]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(moments, id: \.1) { pose, caption, t in
                VStack(spacing: 4) {
                    MinFigure(pose: pose, level: 0.55, thought: "text.bubble", t: t, size: 150)
                        .frame(width: 170, height: 180)
                    Text(caption)
                        .font(.display(17, weight: .semibold))
                        .foregroundStyle(Brand.ink)
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 32)
        .background(Brand.paper)
    }
}

private struct DictationShot: View {
    let dictation: DictationController = {
        let controller = DictationController()
        controller.preview(.listening, text: "Running five minutes late, start without me", level: 0.03)
        return controller
    }()

    var body: some View {
        Stage {
            ZStack(alignment: .bottom) {
                WindowFrame(width: 900, height: 420) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("To: Design team").foregroundStyle(.secondary)
                        Divider()
                        Text("Subject: Today's review").foregroundStyle(.secondary)
                        Divider()
                        HStack(spacing: 1) {
                            Text("Hi all,")
                            Rectangle().fill(Color.accentColor).frame(width: 2, height: 18)
                        }
                        Spacer()
                    }
                    .font(.system(size: 15))
                    .padding(28)
                }
                DictationHUDView(dictation: dictation)
                    .offset(y: 30)
            }
            .frame(width: 900, height: 500, alignment: .top)
        }
    }
}
#endif
