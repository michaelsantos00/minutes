import Foundation

/// A stretch of audio the diarizer gave to one speaker, in seconds from the
/// start of the audio it analyzed.
struct SpeakerTurn: Sendable {
    let speaker: String
    let start: TimeInterval
    let end: TimeInterval
}

/// Who spoke when in one audio file, plus a voiceprint for each speaker.
struct SpeakerAnalysis: Sendable {
    var turns: [SpeakerTurn]
    var voiceprints: [String: [Float]]

    var speakerCount: Int { Set(turns.map(\.speaker)).count }
}

/// Gives transcript lines a voice from a speaker analysis of their audio.
enum VoiceMatcher {
    /// Voiceprints at least this similar (cosine) are taken to be the same
    /// person, so a resumed recording reuses the names from before.
    static let sameVoice: Float = 0.6
    /// Speakers with less talk time than this are usually noise or crosstalk.
    static let minimumTalk: TimeInterval = 2

    /// Returns `lines` with `voice` set on every remote line (`.them` or
    /// `.recording`), adding new voices to `voices` as needed. A line that
    /// spans a change of speaker (people answering quickly end up in one line)
    /// is split at sentence ends first.
    /// - Parameter offset: meeting time at the start of the analyzed audio.
    static func assign(_ input: [TranscriptSegment], analysis: SpeakerAnalysis, offset: TimeInterval,
                       voices: inout [Voice]) -> [TranscriptSegment] {
        let all = analysis.turns.map { SpeakerTurn(speaker: $0.speaker, start: $0.start + offset, end: $0.end + offset) }
        var talk: [String: TimeInterval] = [:]
        for turn in all { talk[turn.speaker, default: 0] += turn.end - turn.start }
        let kept = all.filter { (talk[$0.speaker] ?? 0) >= minimumTalk }
        let turns = kept.isEmpty ? all : kept
        guard !turns.isEmpty else { return input }
        let lines = input.flatMap { line in line.speaker == .me ? [line] : splitAtTurns(line, turns: turns) }

        // Each line goes to whoever spoke most during it, or the nearest turn
        // if the diarizer heard no speech there.
        var speakerOf: [Int: String] = [:]
        for (index, line) in lines.enumerated() where line.speaker != .me {
            var overlap: [String: TimeInterval] = [:]
            for turn in turns {
                let shared = min(line.end, turn.end) - max(line.start, turn.start)
                if shared > 0 { overlap[turn.speaker, default: 0] += shared }
            }
            if let best = overlap.max(by: { $0.value < $1.value })?.key {
                speakerOf[index] = best
            } else if let nearest = turns.min(by: { distance($0, line) < distance($1, line) }) {
                speakerOf[index] = nearest.speaker
            }
        }

        // Number speakers in the order they first speak, reusing a voice from
        // an earlier recording of this meeting when the voiceprint matches.
        var order: [String] = []
        for index in lines.indices {
            if let speaker = speakerOf[index], !order.contains(speaker) { order.append(speaker) }
        }
        var voiceFor: [String: Int] = [:]
        var claimed = Set<Int>()
        for speaker in order {
            let print = analysis.voiceprints[speaker] ?? []
            let match = voices
                .filter { !claimed.contains($0.id) && !print.isEmpty && $0.embedding.count == print.count }
                .map { ($0.id, cosine($0.embedding, print)) }
                .max { $0.1 < $1.1 }
            if let match, match.1 >= sameVoice {
                voiceFor[speaker] = match.0
                claimed.insert(match.0)
            } else {
                let id = (voices.map(\.id).max() ?? 0) + 1
                voices.append(Voice(id: id, embedding: print))
                voiceFor[speaker] = id
                claimed.insert(id)
            }
        }

        var out = lines
        for (index, speaker) in speakerOf { out[index].voice = voiceFor[speaker] }
        return out
    }

    /// Splits a line into runs of sentences by who was speaking, timing each
    /// sentence by its share of the line's characters. Lines with one speaker
    /// come back whole.
    static func splitAtTurns(_ line: TranscriptSegment, turns: [SpeakerTurn]) -> [TranscriptSegment] {
        let speakers = Set(turns.filter { min(line.end, $0.end) - max(line.start, $0.start) > 0.3 }.map(\.speaker))
        guard speakers.count > 1 else { return [line] }
        let sentences = Self.sentences(in: line.text)
        guard sentences.count > 1 else { return [line] }

        let total = Double(sentences.reduce(0) { $0 + $1.count })
        let duration = max(line.end - line.start, 0.01)
        var cursor = line.start
        var pieces: [(text: String, start: TimeInterval, end: TimeInterval, speaker: String?)] = []
        for sentence in sentences {
            let end = cursor + duration * Double(sentence.count) / max(total, 1)
            var overlap: [String: TimeInterval] = [:]
            for turn in turns {
                let shared = min(end, turn.end) - max(cursor, turn.start)
                if shared > 0 { overlap[turn.speaker, default: 0] += shared }
            }
            pieces.append((sentence, cursor, end, overlap.max { $0.value < $1.value }?.key))
            cursor = end
        }
        // Sentences nobody overlapped stay with the sentence before them.
        for i in pieces.indices where pieces[i].speaker == nil {
            pieces[i].speaker = i > 0 ? pieces[i - 1].speaker : pieces.first { $0.speaker != nil }?.speaker
        }
        var out: [TranscriptSegment] = []
        var runSpeaker: String??
        for piece in pieces {
            if runSpeaker == .some(piece.speaker), var last = out.last {
                last.text += " " + piece.text
                last.end = piece.end
                out[out.count - 1] = last
            } else {
                var segment = line
                segment.id = UUID()
                segment.text = piece.text
                segment.start = piece.start
                segment.end = piece.end
                out.append(segment)
                runSpeaker = .some(piece.speaker)
            }
        }
        return out
    }

    /// Sentences, keeping their punctuation. Splits after . ! ? followed by a
    /// space, and after Chinese/Japanese full stops.
    static func sentences(in text: String) -> [String] {
        var out: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            current.append(c)
            let next = i + 1 < chars.count ? chars[i + 1] : " "
            if "。！？".contains(c) || (".!?".contains(c) && next.isWhitespace) {
                let sentence = current.trimmed
                if !sentence.isEmpty { out.append(sentence) }
                current = ""
            }
        }
        if !current.trimmed.isEmpty { out.append(current.trimmed) }
        return out
    }

    private static func distance(_ turn: SpeakerTurn, _ line: TranscriptSegment) -> TimeInterval {
        max(0, max(turn.start - line.end, line.start - turn.end))
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<min(a.count, b.count) {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let norm = (na * nb).squareRoot()
        return norm > 0 ? dot / norm : 0
    }
}
