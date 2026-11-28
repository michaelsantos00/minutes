import SwiftUI
import AppKit
import Observation
import os

struct DictationEntry: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var date = Date()
    /// What was inserted.
    var text: String
    /// What the recognizer heard, before cleanup.
    var raw: String
    /// The app it went into.
    var app: String?
    var seconds: Double = 0
}

/// Past dictations, newest first, in `Dictation.json` beside the meetings.
@MainActor @Observable
final class DictationHistory {
    private(set) var entries: [DictationEntry] = []
    let fileURL: URL
    static let limit = 1000
    @ObservationIgnored private let log = Logger(subsystem: "com.devenio.Minutes", category: "dictation")

    init(fileURL: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.fileURL = fileURL ?? support.appendingPathComponent("Minutes/Dictation.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: self.fileURL),
           let saved = try? decoder.decode([DictationEntry].self, from: data) {
            entries = saved
        }
    }

    func add(_ entry: DictationEntry) {
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        save()
    }

    func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            log.error("Couldn't save dictation history: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Window

struct DictationHistoryView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var confirmClear = false

    private var history: DictationHistory { app.dictation.history }

    private var groups: [(String, [DictationEntry])] {
        let query = search.trimmed
        let shown = query.isEmpty ? history.entries
            : history.entries.filter { $0.text.localizedCaseInsensitiveContains(query) || ($0.app ?? "").localizedCaseInsensitiveContains(query) }
        var out: [(String, [DictationEntry])] = []
        for entry in shown {
            let calendar = Calendar.current
            let key = calendar.isDateInToday(entry.date) ? "Today"
                : calendar.isDateInYesterday(entry.date) ? "Yesterday"
                : entry.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            if out.last?.0 == key { out[out.count - 1].1.append(entry) } else { out.append((key, [entry])) }
        }
        return out
    }

    var body: some View {
        List {
            ForEach(groups, id: \.0) { title, entries in
                Section(title) {
                    ForEach(entries) { entry in
                        DictationRow(entry: entry)
                    }
                }
            }
        }
        .overlay {
            if history.entries.isEmpty {
                ContentUnavailableView("No dictations yet", systemImage: "mic",
                                       description: Text(app.dictation.hint))
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, prompt: "Search dictations")
        .toolbar {
            ToolbarItem {
                Button("Clear History", role: .destructive) { confirmClear = true }
                    .disabled(history.entries.isEmpty)
            }
        }
        .confirmationDialog("Clear all dictations?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { history.clear() }
        } message: {
            Text("This deletes every dictation saved on this Mac.")
        }
        .frame(minWidth: 460, minHeight: 360)
    }
}

struct DictationRow: View {
    @Environment(AppModel.self) private var app
    let entry: DictationEntry
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.text)
                    .textSelection(.enabled)
                    .lineLimit(6)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                DictationHistory.copy(entry.text)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
            Button(role: .destructive) { app.dictation.history.delete(entry.id) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete")
        }
        .padding(.vertical, 3)
    }

    private var detail: String {
        var parts = [entry.date.formatted(date: .omitted, time: .shortened)]
        if let app = entry.app { parts.append(app) }
        if entry.seconds > 0 { parts.append("\(Int(entry.seconds.rounded())) s") }
        if entry.raw != entry.text { parts.append("cleaned up") }
        return parts.joined(separator: " · ")
    }
}
