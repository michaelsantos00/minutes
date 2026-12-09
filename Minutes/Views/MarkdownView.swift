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
        let blocks = Self.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, block in
                view(for: block)
                    .padding(.top, i == 0 ? 0 : Self.space(above: block, below: blocks[i - 1]))
            }
        }
        .font(.system(size: Reading.bodySize))
        .lineSpacing(Reading.lineSpacing)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// How much room a block gets above it: sections stand apart, a heading
    /// stays close to what it heads, list items sit closer than paragraphs.
    private static func space(above block: Block, below previous: Block) -> CGFloat {
        let afterHeading: Bool
        if case .heading = previous { afterHeading = true } else { afterHeading = false }
        switch block {
        case .heading(_, let level):
            return level <= 2 ? 36 : 24
        case .rule:
            return 24
        case .gap:
            return 0
        case .paragraph:
            return afterHeading ? 10 : 14
        case .bullet, .task, .numbered:
            switch previous {
            case .bullet, .task, .numbered: return 9
            default: return afterHeading ? 12 : 14
            }
        }
    }

    @ViewBuilder private func view(for block: Block) -> some View {
        switch block {
        case .heading(let s, let level):
            Text(Self.inline(s))
                .font(level == 1 ? .display(27) : level == 2 ? .display(21, weight: .semibold)
                      : .system(size: level == 3 ? 15 : 14, weight: .semibold))
                .foregroundStyle(level >= 4 ? .secondary : .primary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let s, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(indent == 0 ? "•" : "◦").foregroundStyle(.tertiary)
                Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 22 + 2)
        case .task(let s, let done, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Color.accentColor : Color.secondary)
                Text(Self.inline(s))
                    .foregroundStyle(done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 22)
        case .numbered(let n, let s, let indent):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n + ".")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 18, alignment: .trailing)
                Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 22)
        case .paragraph(let s):
            Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider()
        case .gap:
            EmptyView()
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
