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

// MARK: - Echo

/// Takes your speakers out of "Me". The mic is read without voice processing
/// (see `MicCapture`), so when you're on speakers it also hears the call, and
/// "Me" lines can repeat what "Them" said at that moment. Those words are
/// removed: runs of 3+ words that repeat "Them" at about the same time
/// (allowing the odd misheard word), and a word or two that repeat a "Them"
/// line while it was being said. With headphones there's no echo and nothing
/// matches.
enum EchoFilter {
    /// "Them" lines this close to a "Me" line can be what it echoes.
    static let window: TimeInterval = 2.5
    /// Words in a row that must repeat "Them" to count as echo.
    static let minimumRun = 3
    /// How far apart (seconds) a word and its echo may be. Words are timed by
    /// their share of the line's characters, so this allows for that.
    static let tolerance: TimeInterval = 1.5

    /// Every `.me` line with its echo removed (dropped when nothing of yours
    /// is left). Other lines come back unchanged.
    static func clean(_ lines: [TranscriptSegment]) -> [TranscriptSegment] {
        let them = lines.filter { $0.speaker == .them }
        guard !them.isEmpty else { return lines }
        return lines.compactMap { $0.speaker == .me ? strip($0, reference: them) : $0 }
    }

    /// `line` without the words that echo the `.them` lines in `reference`,
    /// or nil when it was all echo.
    static func strip(_ line: TranscriptSegment, reference: [TranscriptSegment]) -> TranscriptSegment? {
        let nearby = reference
            .filter { $0.speaker == .them && $0.end >= line.start - window && $0.start <= line.end + window }
            .sorted { $0.start < $1.start }
        guard !nearby.isEmpty else { return line }
        let mine = words(in: line)
        let theirs = nearby.flatMap { words(in: $0) }
        guard !mine.isEmpty, !theirs.isEmpty else { return line }

        var echo = [Bool](repeating: false, count: mine.count)
        var usableMine = [Bool](repeating: true, count: mine.count)
        var usableTheirs = [Bool](repeating: true, count: theirs.count)
        while let run = bestRun(mine, theirs, usableMine, usableTheirs) {
            for i in run.mine { echo[i] = true; usableMine[i] = false }
            for j in run.theirs { usableTheirs[j] = false }
        }
        // A word or two between two echoed runs is misheard echo too.
        var i = 0
        while i < mine.count {
            guard !echo[i] else { i += 1; continue }
            var j = i
            while j + 1 < mine.count, !echo[j + 1] { j += 1 }
            if i > 0, j + 1 < mine.count, j - i + 1 <= 2 {
                for k in i...j { echo[k] = true }
            }
            i = j + 1
        }

        // A short line: the same word or two while they were saying it.
        if mine.count < minimumRun, !echo.contains(true) {
            let keys = mine.map(\.key)
            for start in theirs.indices where start + keys.count <= theirs.count {
                let stretch = theirs[start..<(start + keys.count)]
                if zip(stretch, keys).allSatisfy({ $0.key == $1 }),
                   abs(stretch.first!.time - mine[0].time) <= 0.7 {
                    return nil
                }
            }
        }
        guard echo.contains(true) else { return line }
        return rebuild(line, words: mine, echo: echo)
    }

    struct Word {
        let key: String
        let range: Range<String.Index>
        /// Meeting time, by the word's share of the line's characters.
        let time: TimeInterval
    }

    /// The line's words, compared without case, accents or punctuation.
    static func words(in line: TranscriptSegment) -> [Word] {
        let text = line.text
        let total = Double(max(text.count, 1))
        let duration = max(line.end - line.start, 0)
        var out: [Word] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
            guard let word else { return }
            let key = String(word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber })
            guard !key.isEmpty else { return }
            let middle = Double(text.distance(from: text.startIndex, to: range.lowerBound)) + Double(word.count) / 2
            out.append(Word(key: key, range: range, time: line.start + duration * middle / total))
        }
        return out
    }

    private struct Run {
        var mine: [Int] = []
        var theirs: [Int] = []
    }

    /// The best stretch of `mine` that repeats a stretch of `theirs` at about
    /// the same time (a local alignment that allows a misheard, missing or
    /// extra word), if it has at least `minimumRun` matching words.
    private static func bestRun(_ mine: [Word], _ theirs: [Word], _ usableMine: [Bool], _ usableTheirs: [Bool]) -> Run? {
        let m = mine.count, n = theirs.count, width = n + 1
        let gap = 0.7
        var score = [Double](repeating: 0, count: (m + 1) * width)
        // 0 = start here, 1 = both words, 2 = skip a word of mine, 3 = skip one of theirs.
        var move = [UInt8](repeating: 0, count: (m + 1) * width)
        var best = (score: 0.0, i: 0, j: 0)
        for i in 1...m {
            for j in 1...n {
                let pair = usableMine[i - 1] && usableTheirs[j - 1] ? similarity(mine[i - 1], theirs[j - 1]) : -100
                let diagonal = score[(i - 1) * width + j - 1] + pair
                let up = score[(i - 1) * width + j] - gap
                let left = score[i * width + j - 1] - gap
                var s = 0.0, step: UInt8 = 0
                if diagonal > s { s = diagonal; step = 1 }
                if up > s { s = up; step = 2 }
                if left > s { s = left; step = 3 }
                score[i * width + j] = s
                move[i * width + j] = step
                if s > best.score { best = (s, i, j) }
            }
        }
        var run = Run()
        var matches = 0
        var i = best.i, j = best.j
        while i > 0, j > 0 {
            switch move[i * width + j] {
            case 1:
                run.mine.append(i - 1)
                run.theirs.append(j - 1)
                if similarity(mine[i - 1], theirs[j - 1]) > 0 { matches += 1 }
                i -= 1; j -= 1
            case 2:
                run.mine.append(i - 1)
                i -= 1
            case 3:
                run.theirs.append(j - 1)
                j -= 1
            default:
                i = 0
            }
        }
        guard matches >= minimumRun, best.score >= Double(minimumRun) - 0.5 else { return nil }
        return run
    }

    /// 1 for the same word, 0.6 for a word one letter off (misheard), -1
    /// otherwise or when they weren't said at about the same time.
    private static func similarity(_ a: Word, _ b: Word) -> Double {
        guard abs(a.time - b.time) <= tolerance else { return -1 }
        if a.key == b.key { return 1 }
        if min(a.key.count, b.key.count) >= 4, oneEditApart(a.key, b.key) { return 0.6 }
        return -1
    }

    private static func oneEditApart(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < x.count, j < y.count {
            if x[i] == y[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if x.count > y.count { i += 1 } else if y.count > x.count { j += 1 } else { i += 1; j += 1 }
        }
        return edits + (x.count - i) + (y.count - j) <= 1
    }

    /// The line with the echoed words cut out, timed by the share of the
    /// line's characters that's left.
    private static func rebuild(_ line: TranscriptSegment, words: [Word], echo: [Bool]) -> TranscriptSegment? {
        let text = line.text
        var pieces: [Range<String.Index>] = []
        var i = 0
        while i < words.count {
            guard !echo[i] else { i += 1; continue }
            var j = i
            while j + 1 < words.count, !echo[j + 1] { j += 1 }
            // A kept stretch runs from its first word to the next word,
            // keeping its own punctuation.
            let lower = i == 0 ? text.startIndex : words[i].range.lowerBound
            let upper = j + 1 < words.count ? words[j + 1].range.lowerBound : text.endIndex
            pieces.append(lower..<upper)
            i = j + 1
        }
        guard let first = pieces.first, let last = pieces.last else { return nil }
        var kept = pieces.map { String(text[$0]).trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
        guard kept.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        if let initial = kept.first, initial.isLowercase {
            kept = initial.uppercased() + kept.dropFirst()
        }
        let total = Double(max(text.count, 1))
        let duration = line.end - line.start
        var out = line
        out.text = kept
        out.start = line.start + duration * Double(text.distance(from: text.startIndex, to: first.lowerBound)) / total
        out.end = line.start + duration * Double(text.distance(from: text.startIndex, to: last.upperBound)) / total
        return out
    }
}
