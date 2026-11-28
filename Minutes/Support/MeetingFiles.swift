import Foundation
import AppKit

/// What the notes file beside each meeting is saved as.
enum NotesFileFormat: String, CaseIterable, Identifiable {
    case markdown, text, rtf, docx, html, none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .markdown: return "Markdown (.md)"
        case .text: return "Plain text (.txt)"
        case .rtf: return "Rich Text (.rtf)"
        case .docx: return "Word (.docx)"
        case .html: return "Web page (.html)"
        case .none: return "Don't save a file"
        }
    }

    var fileExtension: String? {
        switch self {
        case .markdown: return "md"
        case .text: return "txt"
        case .rtf: return "rtf"
        case .docx: return "docx"
        case .html: return "html"
        case .none: return nil
        }
    }
}

/// What the transcript file beside each meeting is saved as.
enum TranscriptFileFormat: String, CaseIterable, Identifiable {
    case markdown, text, srt, vtt, none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .markdown: return "Markdown (.md)"
        case .text: return "Plain text (.txt)"
        case .srt: return "Subtitles (.srt)"
        case .vtt: return "Web subtitles (.vtt)"
        case .none: return "Don't save a file"
        }
    }

    var fileExtension: String? {
        switch self {
        case .markdown: return "md"
        case .text: return "txt"
        case .srt: return "srt"
        case .vtt: return "vtt"
        case .none: return nil
        }
    }
}

/// Readable copies of a meeting's notes and transcript, written beside
/// meeting.json in the format chosen in Settings. meeting.json stays the
/// source of truth; these are rewritten whenever the meeting changes.
@MainActor
enum MeetingFiles {
    struct Output {
        let name: String
        let data: Data
    }

    /// The files a meeting should have, by name.
    static func outputs(for m: Meeting, notes: NotesFileFormat, transcript: TranscriptFileFormat) -> [Output] {
        var out: [Output] = []
        let base = baseName(m)
        if let ext = notes.fileExtension, let markdown = notesMarkdown(m),
           let data = render(notes: markdown, title: m.displayTitle, as: notes) {
            out.append(Output(name: "\(base).\(ext)", data: data))
        }
        if let ext = transcript.fileExtension, let text = transcriptText(m, as: transcript) {
            out.append(Output(name: "\(base) – Transcript.\(ext)", data: Data(text.utf8)))
        }
        return out
    }

    /// Extensions the readable copies can have.
    static let exportExtensions: Set<String> = Set(NotesFileFormat.allCases.compactMap(\.fileExtension))
        .union(TranscriptFileFormat.allCases.compactMap(\.fileExtension))

    /// The file to remove for a name recorded in `Meeting.exportedFiles`, or
    /// nil unless it is a regular file directly inside `folder` with an
    /// export extension (no "..", hidden files, links or folders).
    static func exportURL(named name: String, in folder: URL) -> URL? {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              name != "meeting.json",
              exportExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
        let url = folder.appendingPathComponent(name, isDirectory: false)
        guard url.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return url
    }

    /// "2026-11-28 Launch sync", safe for any file system.
    static func baseName(_ m: Meeting) -> String {
        let date = m.createdAt.formatted(.iso8601.year().month().day())
        var title = m.title.trimmed.isEmpty ? "Meeting" : m.title.trimmed
        title = title.replacingOccurrences(of: #"\s*:\s*"#, with: " – ", options: .regularExpression)
        title = title.components(separatedBy: CharacterSet(charactersIn: "/\\*?\"<>|\n\r\t")).joined(separator: "-")
        title = title.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        title = String(title.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return "\(date) \(title.isEmpty ? "Meeting" : title)"
    }

    // MARK: Notes

    /// Title, details, the written-up notes and your own notes. Nil when
    /// there's nothing yet.
    static func notesMarkdown(_ m: Meeting) -> String? {
        let summary = m.enhancedNotes?.trimmed ?? ""
        let mine = m.notes.trimmed
        guard !summary.isEmpty || !mine.isEmpty else { return nil }
        var out = "# \(m.displayTitle)\n\n" + details(m).joined(separator: "  \n") + "\n\n"
        if !summary.isEmpty { out += summary + "\n\n" }
        if !mine.isEmpty { out += "## My Notes\n\n" + mine + "\n" }
        return out
    }

    static func details(_ m: Meeting) -> [String] {
        var lines = ["**Date:** \(m.createdAt.formatted(date: .long, time: .shortened))"]
        if m.duration > 0 { lines.append("**Duration:** \(Fmt.duration(m.duration))") }
        if !m.attendees.isEmpty { lines.append("**Attendees:** \(m.attendees.joined(separator: ", "))") }
        return lines
    }

    static func render(notes markdown: String, title: String, as format: NotesFileFormat) -> Data? {
        switch format {
        case .markdown: return Data(markdown.utf8)
        case .text: return Data(plainText(fromMarkdown: markdown).utf8)
        case .html: return Data(html(fromMarkdown: markdown, title: title).utf8)
        case .rtf: return attributed(fromMarkdown: markdown, title: title, as: .rtf)
        case .docx: return attributed(fromMarkdown: markdown, title: title, as: .officeOpenXML)
        case .none: return nil
        }
    }

    /// Rich Text and Word, built from the same blocks the notes view shows:
    /// real headings, indented lists and bold/italic, in Helvetica Neue.
    private static func attributed(fromMarkdown markdown: String, title: String,
                                   as type: NSAttributedString.DocumentType) -> Data? {
        let string = attributedNotes(markdown)
        return try? string.data(from: NSRange(location: 0, length: string.length),
                                documentAttributes: [.documentType: type, .title: title])
    }

    static func attributedNotes(_ markdown: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
            let base = NSFont(name: "Helvetica Neue", size: size) ?? .systemFont(ofSize: size)
            return bold ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
        }
        func style(indent: Int = 0, hanging: Bool = false, before: CGFloat = 0, after: CGFloat = 4) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            let left = CGFloat(indent) * 18
            p.firstLineHeadIndent = left
            p.headIndent = hanging ? left + 16 : left
            p.tabStops = [NSTextTab(textAlignment: .left, location: left + 16)]
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineHeightMultiple = 1.15
            return p
        }
        /// Text with **bold**, *italic* and `code` turned into font traits.
        func line(_ prefix: String, _ text: String, size: CGFloat, bold: Bool = false, paragraph: NSParagraphStyle) {
            let body = font(size, bold: bold)
            out.append(NSAttributedString(string: prefix, attributes: [.font: body, .paragraphStyle: paragraph]))
            for run in MarkdownView.inline(text).runs {
                let piece = String(MarkdownView.inline(text)[run.range].characters)
                var f = body
                let intent = run.inlinePresentationIntent ?? []
                if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                if intent.contains(.code) { f = .monospacedSystemFont(ofSize: size - 1, weight: .regular) }
                out.append(NSAttributedString(string: piece, attributes: [.font: f, .paragraphStyle: paragraph]))
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: body, .paragraphStyle: paragraph]))
        }
        for block in MarkdownView.parse(markdown) {
            switch block {
            case .heading(let text, let level):
                let size: CGFloat = level <= 1 ? 22 : level == 2 ? 17 : 14
                line("", text, size: size, bold: true, paragraph: style(before: level <= 1 ? 0 : 12, after: 6))
            case .bullet(let text, let indent):
                line("•\t", text, size: 13, paragraph: style(indent: indent, hanging: true))
            case .task(let text, let done, let indent):
                line(done ? "☑\t" : "☐\t", text, size: 13, paragraph: style(indent: indent, hanging: true))
            case .numbered(let number, let text, let indent):
                line("\(number).\t", text, size: 13, paragraph: style(indent: indent, hanging: true))
            case .paragraph(let text):
                line("", text, size: 13, paragraph: style(after: 8))
            case .rule:
                line("", "———", size: 13, paragraph: style(after: 8))
            case .gap:
                break
            }
        }
        return out
    }

    static func html(fromMarkdown markdown: String, title: String) -> String {
        var body = ""
        var openList: String?
        func closeList() {
            if let tag = openList { body += "</\(tag)>\n" }
            openList = nil
        }
        func item(_ tag: String, _ content: String, indent: Int) {
            if openList != tag {
                closeList()
                body += "<\(tag)>\n"
                openList = tag
            }
            let margin = indent > 0 ? " style=\"margin-left:\(indent * 20)px\"" : ""
            body += "<li\(margin)>\(content)</li>\n"
        }
        for block in MarkdownView.parse(markdown) {
            switch block {
            case .heading(let text, let level):
                closeList()
                let n = min(max(level, 1), 4)
                body += "<h\(n)>\(inlineHTML(text))</h\(n)>\n"
            case .bullet(let text, let indent):
                item("ul", inlineHTML(text), indent: indent)
            case .task(let text, let done, let indent):
                item("ul", "\(done ? "☑" : "☐") \(inlineHTML(text))", indent: indent)
            case .numbered(let number, let text, let indent):
                item("ol", "\(escape(number)). \(inlineHTML(text))", indent: indent)
            case .paragraph(let text):
                closeList()
                body += "<p>\(inlineHTML(text))</p>\n"
            case .rule:
                closeList()
                body += "<hr>\n"
            case .gap:
                closeList()
            }
        }
        closeList()
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>body{font-family:-apple-system,Helvetica,sans-serif;font-size:14px;line-height:1.5;max-width:760px;margin:32px auto;padding:0 16px;color:#1d1d1f}
        h1{font-size:24px}h2{font-size:18px;margin-top:24px}h3{font-size:15px}ol{list-style:none;padding-left:20px}ul{padding-left:20px}</style>
        </head><body>
        \(body)</body></html>
        """
    }

    /// **bold**, *italic* and `code`, after escaping.
    static func inlineHTML(_ text: String) -> String {
        var s = escape(text)
        let rules: [(String, String)] = [
            (#"\*\*(.+?)\*\*"#, "<strong>$1</strong>"),
            (#"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, "<em>$1</em>"),
            (#"`([^`]+)`"#, "<code>$1</code>"),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func plainText(fromMarkdown markdown: String) -> String {
        var lines: [String] = []
        for block in MarkdownView.parse(markdown) {
            switch block {
            case .heading(let text, let level):
                if !lines.isEmpty, lines.last != "" { lines.append("") }
                let title = stripInline(text)
                lines.append(level <= 1 ? title.uppercased() : title)
            case .bullet(let text, let indent):
                lines.append(String(repeating: "  ", count: indent) + "• " + stripInline(text))
            case .task(let text, let done, let indent):
                lines.append(String(repeating: "  ", count: indent) + (done ? "☑ " : "☐ ") + stripInline(text))
            case .numbered(let number, let text, let indent):
                lines.append(String(repeating: "  ", count: indent) + "\(number). " + stripInline(text))
            case .paragraph(let text):
                lines.append(stripInline(text))
            case .rule:
                lines.append("———")
            case .gap:
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmed + "\n"
    }

    private static func stripInline(_ text: String) -> String {
        text.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
    }

    // MARK: Transcript

    static func transcriptText(_ m: Meeting, as format: TranscriptFileFormat) -> String? {
        guard !m.transcript.isEmpty else { return nil }
        switch format {
        case .markdown:
            return "# \(m.displayTitle) — Transcript\n\n"
                + m.transcript.map { "**\(m.label(for: $0))** [\(Fmt.clock($0.start))]: \($0.text)" }.joined(separator: "\n\n") + "\n"
        case .text:
            return m.transcript.map { "[\(Fmt.clock($0.start))] \(m.label(for: $0)): \($0.text)" }.joined(separator: "\n") + "\n"
        case .srt:
            return m.transcript.enumerated().map { index, s in
                "\(index + 1)\n\(cueTime(s.start, comma: true)) --> \(cueTime(max(s.end, s.start + 1), comma: true))\n\(m.label(for: s)): \(s.text)\n"
            }.joined(separator: "\n")
        case .vtt:
            return "WEBVTT\n\n" + m.transcript.map { s in
                "\(cueTime(s.start, comma: false)) --> \(cueTime(max(s.end, s.start + 1), comma: false))\n<v \(escape(m.label(for: s)))>\(s.text)\n"
            }.joined(separator: "\n")
        case .none:
            return nil
        }
    }

    /// 01:02:03,450 (SRT) or 01:02:03.450 (WebVTT).
    static func cueTime(_ t: TimeInterval, comma: Bool) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        let h = ms / 3_600_000, m = (ms / 60_000) % 60, s = (ms / 1000) % 60, f = ms % 1000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, comma ? "," : ".", f)
    }
}
