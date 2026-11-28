import SwiftUI

/// Lightweight renderer for the Markdown the notes model writes:
/// headings, bullets, checkboxes, numbered lists, rules and inline styles.
struct MarkdownView: View {
    let text: String

    enum Block {
        case heading(String, Int)
        case bullet(String, Int)
        case task(String, Bool, Int)
        case numbered(String, String, Int)
        case paragraph(String)
        case rule
        case gap
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .font(.system(size: 14))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(for block: Block) -> some View {
        switch block {
        case .heading(let s, let level):
            Text(Self.inline(s))
                .font(level == 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 12 : 6)
        case .bullet(let s, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(indent == 0 ? "•" : "◦").foregroundStyle(.secondary)
                Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18)
        case .task(let s, let done, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Color.accentColor : Color.secondary)
                Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18)
        case .numbered(let n, let s, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(n + ".").monospacedDigit().foregroundStyle(.secondary)
                Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18)
        case .paragraph(let s):
            Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider().padding(.vertical, 6)
        case .gap:
            Color.clear.frame(height: 2)
        }
    }

    /// Bold, italic and code. Links are shown as plain text, never made
    /// clickable: notes and answers come from a model reading a transcript,
    /// which could carry a planted link (a file, or another app's URL scheme).
    static func inline(_ s: String) -> AttributedString {
        var text = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        for run in text.runs where run.link != nil {
            text[run.range].link = nil
        }
        return text
    }

    private static let openTasks = ["- [ ] ", "* [ ] "]
    private static let doneTasks = ["- [x] ", "- [X] ", "* [x] ", "* [X] "]

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        for rawLine in text.components(separatedBy: "\n") {
            let leading = rawLine.prefix(while: { $0 == " " || $0 == "\t" })
                .reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let indent = min(leading / 2, 3)
            let line = rawLine.trimmed

            if line.isEmpty {
                if case .gap = blocks.last {} else if !blocks.isEmpty { blocks.append(.gap) }
                continue
            }
            if line.hasPrefix("#") {
                let hashes = line.prefix(while: { $0 == "#" }).count
                let title = String(line.dropFirst(hashes)).trimmed
                if hashes <= 6, !title.isEmpty {
                    blocks.append(.heading(title, hashes))
                    continue
                }
            }
            if line == "---" || line == "***" || line == "___" {
                blocks.append(.rule)
                continue
            }
            if let marker = openTasks.first(where: { line.hasPrefix($0) }) {
                blocks.append(.task(String(line.dropFirst(marker.count)), false, indent))
                continue
            }
            if let marker = doneTasks.first(where: { line.hasPrefix($0) }) {
                blocks.append(.task(String(line.dropFirst(marker.count)), true, indent))
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                blocks.append(.bullet(String(line.dropFirst(2)), indent))
                continue
            }
            if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }),
               !line[..<dot].isEmpty, line[..<dot].allSatisfy(\.isNumber),
               line[line.index(after: dot)...].hasPrefix(" ") {
                blocks.append(.numbered(String(line[..<dot]), String(line[line.index(after: dot)...]).trimmed, indent))
                continue
            }
            blocks.append(.paragraph(line))
        }
        return blocks
    }
}
