import Foundation

enum Prompts {
    static func speakerGuide(_ userName: String) -> String {
        """
        In the transcript, "Me" is \(userName), captured from their microphone. "Them" is everyone else on the call, captured from the computer's audio, so several people can be mixed together under that label. "Speaker" means the speaker is unknown (an imported recording). When other people have been told apart by voice, each appears as "Speaker 1", "Speaker 2" and so on, or under the name \(userName) gave them; treat each label as one person, though the automatic split can occasionally be wrong. Use real names whenever the labels, the conversation or the attendee list make it clear who said something.
        """
    }

    static func transcript(_ m: Meeting) -> String {
        m.transcript
            .map { "[\(Fmt.clock($0.start))] \(m.label(for: $0)): \($0.text)" }
            .joined(separator: "\n")
    }

    private static func header(_ m: Meeting) -> [String] {
        var lines = [
            "Meeting title: \(m.title.trimmed.isEmpty ? "(untitled)" : m.title)",
            "Date: \(m.createdAt.formatted(date: .complete, time: .shortened))",
        ]
        if m.duration > 0 { lines.append("Duration: \(Fmt.duration(m.duration))") }
        if !m.attendees.isEmpty { lines.append("Calendar attendees: \(m.attendees.joined(separator: ", "))") }
        lines.append("")
        lines.append("<my_notes>\n\(m.notes.trimmed.isEmpty ? "(none)" : m.notes.trimmed)\n</my_notes>")
        lines.append("")
        return lines
    }

    /// Full context for questions. With `maxChars`, long transcripts are
    /// trimmed in the middle and the written notes are included instead.
    static func meetingContext(_ m: Meeting, maxChars: Int? = nil) -> String {
        var lines = header(m)
        let fullTranscript = m.transcript.isEmpty ? "(no transcript)" : transcript(m)
        let full = (lines + ["<transcript>\n\(fullTranscript)\n</transcript>"]).joined(separator: "\n")
        guard let maxChars, full.count > maxChars else { return full }

        if let summary = m.enhancedNotes, !summary.trimmed.isEmpty {
            lines.append("<meeting_summary>\n\(summary.trimmed)\n</meeting_summary>")
            lines.append("")
        }
        let used = lines.joined(separator: "\n").count
        let remaining = maxChars - used - 120
        if remaining > 400 {
            let half = remaining / 2
            let excerpt = String(fullTranscript.prefix(half)) + "\n[… middle of the transcript omitted …]\n" + String(fullTranscript.suffix(half))
            lines.append("<transcript_excerpt>\n\(excerpt)\n</transcript_excerpt>")
        }
        return lines.joined(separator: "\n")
    }

    static func enhanceSystem(template: NoteTemplate, userName: String) -> String {
        """
        You are an exceptional executive assistant who writes meeting notes for \(userName). You receive \(userName)'s own rough notes and an automatic transcript, and you produce clean, skimmable notes they can act on and forward.

        \(speakerGuide(userName))

        How to write the notes:
        - \(userName)'s own notes are the backbone. Every point they wrote must appear, expanded with the specifics from the transcript (names, numbers, dates, reasons). Keep their wording where it's clear.
        - Include only what was actually said. Never invent owners, dates, numbers or decisions. If something is unclear, say so briefly.
        - The transcript comes from speech recognition and has errors. Quietly fix obvious mis-hearings of names and terms using context.
        - Write tight bullets, not paragraphs. Start a bullet with a **bolded key phrase** when it helps scanning. Nest sub-bullets with two spaces.
        - Action items are Markdown checkboxes: `- [ ] **Owner** — task (due date if one was stated)`. Use \(userName) as the owner for things \(userName) committed to.
        - Leave out any section that would be empty. No filler, no preamble, no closing remarks.

        Sections for this meeting (\(template.title)):
        \(template.sections)

        Output format: the very first line is `TITLE: ` followed by a specific 3–7 word title for the meeting (for example "Acme Q3 Campaign Kickoff"). Then a blank line. Then the notes in Markdown, starting with `## Summary`, which is 2–4 sentences.
        """
    }

    static func enhanceUser(_ m: Meeting, transcriptNotes: String? = nil) -> String {
        var lines = header(m)
        if let transcriptNotes {
            lines.append("<transcript_notes>\n(The full transcript was too long to include, so these are detailed notes taken from it, in order.)\n\(transcriptNotes)\n</transcript_notes>")
        } else {
            lines.append("<transcript>\n\(m.transcript.isEmpty ? "(no transcript)" : transcript(m))\n</transcript>")
        }
        return lines.joined(separator: "\n") + "\n\nWrite the meeting notes now."
    }

    static func chunkSystem(userName: String) -> String {
        """
        You take detailed notes on one part of a meeting transcript for \(userName). \(speakerGuide(userName))

        Write bullet points that capture every topic, fact, number, name, date, decision, commitment (and who made it), concern and open question in this part, in order. Be specific and keep attribution. Don't add an introduction or a conclusion, and don't invent anything.
        """
    }

    static func mergeSystem(userName: String) -> String {
        """
        You combine consecutive sets of meeting notes for \(userName) into one shorter set of bullet points. Keep every decision, commitment (with its owner), number, date and open question; merge repeated points and drop small talk. Don't add an introduction or a conclusion, and don't invent anything.
        """
    }

    static func chatSystem(userName: String) -> String {
        """
        You answer questions about one meeting for \(userName), using only its transcript and notes. \(speakerGuide(userName))

        Be direct and specific. Quote short phrases from the transcript with their timestamp when it helps. If the meeting doesn't cover the question, say so. When asked to draft something (a follow-up email, a recap, a Slack message), write it ready to send, in \(userName)'s voice. Use Markdown.
        """
    }

    /// Splits the leading `TITLE: …` line from streamed notes.
    static func splitTitle(_ raw: String) -> (title: String?, body: String) {
        let text = raw.drop(while: { $0.isWhitespace })
        let upper = text.uppercased()
        guard upper.hasPrefix("TITLE:") else {
            if "TITLE:".hasPrefix(upper) { return (nil, "") } // still streaming the prefix
            // Some models put the title on its own bold line instead.
            if text.hasPrefix("**"), let nl = text.firstIndex(of: "\n") {
                let line = text[..<nl].trimmingCharacters(in: .whitespaces)
                if line.hasSuffix("**"), line.count < 90 {
                    var title = line.trimmingCharacters(in: CharacterSet(charactersIn: "* "))
                    // "**TITLE: Weekly sync**"
                    if title.uppercased().hasPrefix("TITLE:") {
                        title = String(title.dropFirst(6)).trimmingCharacters(in: CharacterSet(charactersIn: "\"* "))
                    }
                    let body = text[nl...].drop(while: { $0.isWhitespace || $0.isNewline })
                    return (title.isEmpty ? nil : title, String(body))
                }
            }
            return (nil, String(text))
        }
        guard let newline = text.firstIndex(of: "\n") else { return (nil, "") }
        let title = text[text.index(text.startIndex, offsetBy: 6)..<newline]
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"*#"))
        let body = text[newline...].drop(while: { $0.isWhitespace || $0.isNewline })
        return (title.isEmpty ? nil : title, String(body))
    }
}
