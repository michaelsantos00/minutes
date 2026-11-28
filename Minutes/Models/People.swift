import Foundation
import Observation
import os

/// Someone you've named and asked Minutes to remember. Their voiceprints let
/// Minutes label them in later calls; renaming them renames them everywhere.
struct Person: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// Voiceprints from calls where you named them, newest last.
    var voiceprints: [[Float]] = []
    var updatedAt = Date()

    /// How much a voiceprint sounds like this person (best cosine, 0 if unknown).
    func similarity(to print: [Float]) -> Float {
        guard !print.isEmpty else { return 0 }
        return voiceprints.filter { $0.count == print.count }.map { VoiceMatcher.cosine($0, print) }.max() ?? 0
    }
}

/// The people Minutes knows, saved in `People.json` beside the meetings.
@MainActor @Observable
final class PeopleStore {
    private(set) var people: [Person] = []
    let fileURL: URL
    @ObservationIgnored private let log = Logger(subsystem: "com.devenio.Minutes", category: "people")

    /// A new call's voice is labeled as a known person at or above this
    /// similarity, and only if no other person comes close (`margin`).
    static let recognizeAt: Float = 0.6
    static let margin: Float = 0.05
    /// Voiceprints kept per person.
    static let maxVoiceprints = 8

    /// - Parameter fileURL: another file, for self-tests.
    init(fileURL: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.fileURL = fileURL ?? support.appendingPathComponent("Minutes/People.json")
        load()
    }

    func person(_ id: UUID?) -> Person? {
        guard let id else { return nil }
        return people.first { $0.id == id }
    }

    func person(named name: String) -> Person? {
        let key = name.trimmed.lowercased()
        guard !key.isEmpty else { return nil }
        return people.first { $0.name.trimmed.lowercased() == key }
    }

    /// Finds the person with this name, or adds them, and keeps the voiceprint.
    @discardableResult
    func remember(name: String, voiceprint: [Float]) -> Person {
        let name = name.trimmed
        var person = person(named: name) ?? Person(name: name)
        if !voiceprint.isEmpty {
            person.voiceprints.append(voiceprint)
            person.voiceprints = Array(person.voiceprints.suffix(Self.maxVoiceprints))
        }
        person.updatedAt = Date()
        if let index = people.firstIndex(where: { $0.id == person.id }) {
            people[index] = person
        } else {
            people.append(person)
        }
        save()
        return person
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmed
        guard !name.isEmpty, let index = people.firstIndex(where: { $0.id == id }) else { return }
        people[index].name = name
        people[index].updatedAt = Date()
        save()
    }

    func forget(_ id: UUID) {
        people.removeAll { $0.id == id }
        save()
    }

    /// Known people, most likely first for this voiceprint.
    func ranked(for print: [Float]) -> [(person: Person, similarity: Float)] {
        people.map { ($0, $0.similarity(to: print)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
    }

    /// Labels new voices that sound like someone you've named. Each person is
    /// given to at most one voice, best match first; people already linked to
    /// a voice in this meeting are skipped.
    func recognize(_ voices: [Voice], among ids: Set<Int>) -> [Voice] {
        var out = voices
        var taken = Set(voices.compactMap(\.personID))
        var candidates: [(voice: Int, person: Person, score: Float)] = []
        for voice in voices where ids.contains(voice.id) && voice.personID == nil && voice.name.trimmed.isEmpty {
            let ranked = ranked(for: voice.embedding)
            guard let best = ranked.first, best.similarity >= Self.recognizeAt else { continue }
            let runnerUp = ranked.dropFirst().first?.similarity ?? 0
            if best.similarity - runnerUp >= Self.margin {
                candidates.append((voice.id, best.person, best.similarity))
            }
        }
        var named = Set<Int>()
        for candidate in candidates.sorted(by: { $0.score > $1.score })
        where !taken.contains(candidate.person.id) && !named.contains(candidate.voice) {
            guard let index = out.firstIndex(where: { $0.id == candidate.voice }) else { continue }
            out[index].personID = candidate.person.id
            out[index].name = candidate.person.name
            taken.insert(candidate.person.id)
            named.insert(candidate.voice)
        }
        return out
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            people = try decoder.decode([Person].self, from: data)
        } catch {
            // Keep the file; saving over it would lose everyone.
            log.error("Couldn't read People.json: \(error.localizedDescription, privacy: .public)")
            unreadable = true
        }
    }

    @ObservationIgnored private var unreadable = false

    private func save() {
        guard !unreadable else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(people).write(to: fileURL, options: .atomic)
        } catch {
            log.error("Couldn't save People.json: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Naming speakers, for one call or everywhere. Kept apart from `AppModel`
/// so self-tests can run it against throwaway stores.
@MainActor
enum SpeakerNames {
    /// Names a voice in one meeting. With `remember`, the voice is linked to a
    /// known person (found by name, or added) so they're recognized in later
    /// calls; if it was already linked and the name is new, that person is
    /// renamed everywhere. Without it, the name is for this call only.
    static func nameVoice(_ voiceID: Int, in meetingID: UUID, to rawName: String, remember: Bool,
                          store: MeetingStore, people: PeopleStore) {
        let name = rawName.trimmed
        guard let voice = store[meetingID]?.voices.first(where: { $0.id == voiceID }) else { return }
        guard !name.isEmpty else {
            store.setVoice(voiceID, in: meetingID, name: "", personID: nil)
            return
        }
        guard remember else {
            store.setVoice(voiceID, in: meetingID, name: name, personID: nil)
            return
        }
        let existing = people.person(named: name)
        if let linked = people.person(voice.personID), existing == nil || existing?.id == linked.id {
            if linked.name != name { renamePerson(linked.id, to: name, store: store, people: people) }
            return
        }
        let person = people.remember(name: name, voiceprint: voice.embedding)
        store.setVoice(voiceID, in: meetingID, name: person.name, personID: person.id)
    }

    static func renamePerson(_ id: UUID, to name: String, store: MeetingStore, people: PeopleStore) {
        let name = name.trimmed
        guard !name.isEmpty else { return }
        people.rename(id, to: name)
        store.renamePerson(id, to: name)
    }

    static func forgetPerson(_ id: UUID, store: MeetingStore, people: PeopleStore) {
        people.forget(id)
        store.unlinkPerson(id)
    }
}

extension Person {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        voiceprints = try c.decodeIfPresent([[Float]].self, forKey: .voiceprints) ?? []
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}
