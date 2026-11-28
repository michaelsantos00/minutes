#if DEBUG
import SwiftUI
import AppKit

/// Product shots for the README, drawn from the app's own views (notes
/// renderer, transcript bubbles, dictation bar) with made-up data, in a
/// window-like frame. Run: Minutes --selftest-brand-shots docs/images
@MainActor
enum BrandShots {
    static func render(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let meeting = sampleMeeting()
        try save(NotesShot(meeting: meeting), to: directory.appendingPathComponent("notes.png"))
        try save(TranscriptShot(meeting: meeting), to: directory.appendingPathComponent("transcript.png"))
        try save(DictationShot(), to: directory.appendingPathComponent("dictation.png"))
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

/// A light macOS-style window with traffic lights.
private struct WindowFrame<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18),
                         Color(red: 0.16, green: 0.78, blue: 0.25)], id: \.self) { color in
                    Circle().fill(color).frame(width: 12, height: 12)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 38)
            content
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
            WindowFrame(width: 1180, height: 760) {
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
            VStack(alignment: .leading, spacing: 8) {
                Text(meeting.title).font(.system(size: 26, weight: .bold))
                HStack(spacing: 14) {
                    Label(meeting.createdAt.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                    Label(Fmt.duration(meeting.duration), systemImage: "clock")
                    Label(meeting.attendees.joined(separator: ", "), systemImage: "person.2")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            .padding(.top, 14)
            .padding(.bottom, 12)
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
            .padding(.vertical, 12)
            MarkdownView(text: meeting.enhancedNotes ?? "")
                .padding(.horizontal, 40)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
    }
}

private struct TranscriptShot: View {
    let meeting: Meeting

    var body: some View {
        Stage {
            WindowFrame(width: 720, height: 540) {
                VStack(alignment: .leading, spacing: 12) {
                    PeopleStrip(meeting: meeting)
                        .padding(.bottom, 4)
                    ForEach(meeting.transcript) { segment in
                        SegmentBubble(speaker: segment.speaker, label: meeting.label(for: segment),
                                      voice: segment.voice.map { VoiceTag(meeting: meeting, id: $0) },
                                      time: segment.start, text: segment.text, isVolatile: false)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .background(Color.secondary.opacity(0.05))
            }
        }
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
