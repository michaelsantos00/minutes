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

/// When a line's words were said, from the recognizer's own word timings:
/// character offsets into the line's text, each with a time. Times between
/// two marks are interpolated.
struct WordClock: Sendable, Equatable {
    struct Mark: Sendable, Equatable {
        var offset: Double
        var time: TimeInterval
    }
    let marks: [Mark]

    /// Finds `words` in `text` in order, comparing letters and digits only.
    /// Nil when fewer than half of them can be found.
    init?(text: String, words: [SpokenWord]) {
        guard !words.isEmpty else { return nil }
        var stream: [Character] = []
        var origin: [Int] = []
        for (offset, character) in text.enumerated() {
            for c in Self.fold(character) {
                stream.append(c)
                origin.append(offset)
            }
        }
        var marks: [Mark] = []
        var cursor = 0
        var found = 0
        for word in words {
            let key = word.text.flatMap(Self.fold)
            guard !key.isEmpty, cursor + key.count <= stream.count else { continue }
            // A word the text doesn't have is skipped, not searched for far ahead.
            let limit = min(stream.count - key.count, cursor + 40)
            guard let at = (cursor...limit).first(where: { stream[$0..<($0 + key.count)].elementsEqual(key) }) else { continue }
            let previous = marks.last?.time ?? -.infinity
            let start = max(word.start, previous)
            marks.append(Mark(offset: Double(origin[at]), time: start))
            marks.append(Mark(offset: Double(origin[at + key.count - 1] + 1), time: max(word.end, start)))
            cursor = at + key.count
            found += 1
        }
        guard found * 2 >= words.count, !marks.isEmpty else { return nil }
        self.marks = marks
    }

    /// The time at a character offset into the text.
    func time(at offset: Double) -> TimeInterval {
        guard let first = marks.first, let last = marks.last else { return 0 }
        if offset <= first.offset { return first.time }
        if offset >= last.offset { return last.time }
        var low = 1, high = marks.count - 1
        while low < high {
            let middle = (low + high) / 2
            if marks[middle].offset < offset { low = middle + 1 } else { high = middle }
        }
        let a = marks[low - 1], b = marks[low]
        guard b.offset > a.offset else { return b.time }
        return a.time + (b.time - a.time) * (offset - a.offset) / (b.offset - a.offset)
    }

    private static func fold(_ character: Character) -> [Character] {
        Array(String(character)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber })
    }
}

/// Takes your speakers out of "Me". The mic is read without voice processing
/// (see `MicCapture`), so when you're on speakers it also hears the call, and
/// "Me" lines can repeat what "Them" said at that moment. Those words are
/// removed: runs of 3+ words that repeat "Them" at about the same time
/// (allowing the odd misheard word, "11th" for "eleventh", "time frame" for
/// "timeframe"), a word or two between such runs, and the scraps around them
/// that were heard while "Them" was talking. A line of a word or two that
/// repeats "Them" while it was being said goes too. With headphones there's
/// no echo and nothing matches.
enum EchoFilter {
    /// "Them" lines this close to a "Me" line can be what it echoes.
    static let window: TimeInterval = 2.5
    /// Words in a row that must repeat "Them" to count as echo.
    static let minimumRun = 3
    /// How far apart (seconds) a word and its echo may be when the words are
    /// timed by their share of the line's characters.
    static let tolerance: TimeInterval = 1.5
    /// The same, when both words carry the recognizer's own timing.
    static let timedTolerance: TimeInterval = 0.8
    /// How much later "Me" has a word than "Them" when nothing's been measured.
    static let defaultDelay: TimeInterval = 0
    /// The delays `measureDelay` looks for. Mostly a tenth of a second, but
    /// the two recordings can drift apart: on a real call the mic stream
    /// gained 1.35 s at minute 11, and every echo after that came that late.
    static let delayRange: ClosedRange<TimeInterval> = -1...2.5

    /// A delay measured on a "Me" line that clearly repeats "Them".
    struct Delay: Sendable, Equatable {
        var time: TimeInterval
        var seconds: TimeInterval
    }

    /// Every `.me` line with its echo removed (dropped when nothing of yours
    /// is left). Other lines, and the `.me` lines in `keep`, come back
    /// unchanged. `clocks` holds word timings by line id.
    static func clean(_ lines: [TranscriptSegment], clocks: [UUID: WordClock] = [:], keep: Set<UUID> = []) -> [TranscriptSegment] {
        let them = lines.filter { $0.speaker == .them }
        guard !them.isEmpty else { return lines }
        let checked = lines.filter { $0.speaker == .me && !keep.contains($0.id) }
        let measured = checked.compactMap { line in measureDelay(line, reference: them, clocks: clocks).map { (line.id, $0) } }
        let delays = Dictionary(measured, uniquingKeysWith: { a, _ in a })
        return lines.compactMap { line in
            guard line.speaker == .me, !keep.contains(line.id) else { return line }
            return strip(line, reference: them, clocks: clocks, delay: delay(for: line, measured: delays))
        }
    }

    /// How much later `line` repeats words of the `.them` lines in
    /// `reference`: the delay that 3+ different words of the line agree on
    /// (within 0.25 s), when the line and those lines carry the recognizer's
    /// word timings. Nil when there's no such echo.
    static func measureDelay(_ line: TranscriptSegment, reference: [TranscriptSegment], clocks: [UUID: WordClock]) -> Delay? {
        guard let clock = clocks[line.id] else { return nil }
        let content = { (word: Word) in word.key.count >= 3 && !fillerWords.contains(word.key) }
        let mine = words(in: line, clock: clock).filter(content)
        let theirs = reference
            .filter { $0.speaker == .them && $0.end >= line.start - delayRange.upperBound && $0.start <= line.end - delayRange.lowerBound }
            .flatMap { them in clocks[them.id].map { words(in: them, clock: $0) } ?? [] }
            .filter(content)
        var pairs: [(source: Int, seconds: TimeInterval)] = []
        for a in mine {
            for b in theirs where a.key == b.key && delayRange.contains(a.time - b.time) {
                pairs.append((a.source, a.time - b.time))
            }
        }
        var best: (words: Int, seconds: [TimeInterval]) = (0, [])
        for pair in pairs {
            let agreeing = pairs.filter { abs($0.seconds - pair.seconds) <= 0.25 }
            let words = Set(agreeing.map(\.source)).count
            if words > best.words { best = (words, agreeing.map(\.seconds).sorted()) }
        }
        guard best.words >= minimumRun else { return nil }
        return Delay(time: line.start, seconds: best.seconds[best.seconds.count / 2])
    }

    /// The delay to check `line` with: the median of the delays measured on
    /// the (up to) 5 other lines nearest in time. Not the line's own, so
    /// someone repeating a few words back a second later isn't taken for
    /// echo; a step in the delay is picked up from the lines around it.
    static func delay(for line: TranscriptSegment, measured: [UUID: Delay]) -> TimeInterval {
        var nearest = measured.filter { $0.key != line.id }.values
            .sorted { abs($0.time - line.start) < abs($1.time - line.start) }
            .prefix(5)
            .map(\.seconds)
        guard !nearest.isEmpty else { return defaultDelay }
        // An odd count, so the median is one of them, not halfway between two.
        if nearest.count.isMultiple(of: 2) { nearest.removeLast() }
        return nearest.sorted()[nearest.count / 2]
    }

    /// `line` without the words that echo the `.them` lines in `reference`,
    /// or nil when it was all echo. `delay`: how much later "Me" has the
    /// words than "Them".
    static func strip(_ line: TranscriptSegment, reference: [TranscriptSegment], clocks: [UUID: WordClock] = [:],
                      delay lag: TimeInterval = defaultDelay) -> TranscriptSegment? {
        let nearby = reference
            .filter { $0.speaker == .them && $0.end >= line.start - lag - window && $0.start <= line.end - lag + window }
            .sorted { $0.start < $1.start }
        guard !nearby.isEmpty else { return line }
        let mine = words(in: line, clock: clocks[line.id])
        let theirs = nearby.flatMap { words(in: $0, clock: clocks[$0.id]) }
        guard !mine.isEmpty, !theirs.isEmpty else { return line }

        // By word of the line; a word can stand for more than one ("23rd").
        let count = mine[mine.count - 1].source + 1
        var ranges = [Range<String.Index>](repeating: line.text.startIndex..<line.text.startIndex, count: count)
        var times = [TimeInterval](repeating: 0, count: count)
        var keys = [[String]](repeating: [], count: count)
        for word in mine.reversed() {
            ranges[word.source] = word.range
            times[word.source] = word.time
        }
        for word in mine { keys[word.source].append(word.key) }

        var echo = [Bool](repeating: false, count: count)
        var usableMine = [Bool](repeating: true, count: mine.count)
        var usableTheirs = [Bool](repeating: true, count: theirs.count)
        while let run = bestRun(mine, theirs, usableMine, usableTheirs, lag: lag) {
            for i in run.mine { echo[mine[i].source] = true; usableMine[i] = false }
            for j in run.theirs { usableTheirs[j] = false }
        }
        if echo.contains(true) {
            // A word or two between two echoed runs is misheard echo too.
            mark(&echo, stretchesUpTo: 2) { first, last in first > 0 && last + 1 < count }
            // So are the scraps at the edge of the echo: stray small words
            // ("and", "it was"), and, in a line that's mostly echo, a few
            // words heard while they were talking ("on the earth" for "soft
            // hold on") — unless they're a quick "yeah".
            let mostlyEcho = Double(echo.filter { $0 }.count) >= 0.6 * Double(count)
            mark(&echo, stretchesUpTo: 3) { first, last in
                let words = (first...last).flatMap { keys[$0] }
                if words.allSatisfy(fillerWords.contains) { return true }
                guard mostlyEcho, !words.allSatisfy(answerWords.contains) else { return false }
                return nearby.contains { $0.start - 0.5 <= times[first] - lag && times[last] - lag <= $0.end + 0.5 }
            }
        } else if mine.count < minimumRun {
            let key = mine.map(\.key)
            // A short line: the same word or two while they were saying it.
            for start in theirs.indices where start + key.count <= theirs.count {
                let stretch = theirs[start..<(start + key.count)]
                if zip(stretch, key).allSatisfy({ $0.key == $1 }),
                   abs(mine[0].time - lag - stretch.first!.time) <= 0.7 {
                    return nil
                }
            }
            // Or a stray small word ("the", "so") in the middle of their sentence.
            if key.allSatisfy(fillerWords.contains),
               nearby.contains(where: { $0.start + 0.3 <= mine[0].time - lag && mine[mine.count - 1].time - lag <= $0.end - 0.3 }) {
                return nil
            }
        }
        guard echo.contains(true) else { return line }
        return rebuild(line, ranges: ranges, echo: echo)
    }

    /// Marks each stretch of unmarked words that touches a marked one, is at
    /// most `limit` words long, and passes `test` (first and last index).
    private static func mark(_ echo: inout [Bool], stretchesUpTo limit: Int, where test: (Int, Int) -> Bool) {
        var i = 0
        while i < echo.count {
            guard !echo[i] else { i += 1; continue }
            var j = i
            while j + 1 < echo.count, !echo[j + 1] { j += 1 }
            let touches = (i > 0 && echo[i - 1]) || (j + 1 < echo.count && echo[j + 1])
            if touches, j - i + 1 <= limit, test(i, j) {
                for k in i...j { echo[k] = true }
            }
            i = j + 1
        }
    }

    struct Word {
        let key: String
        let range: Range<String.Index>
        /// Meeting time: from the recognizer's timing, or else by the word's
        /// share of the line's characters.
        let time: TimeInterval
        /// True when `time` came from the recognizer.
        let timed: Bool
        /// Which word of the line this is, not counting fillers. A number can
        /// stand for several words ("23rd" → "twenty", "third").
        let source: Int
    }

    /// The line's words, compared without case, accents or punctuation, with
    /// numbers spelled out, casual forms expanded ("gonna" → "going to"),
    /// words that sound the same made the same ("know"/"no") and fillers
    /// ("um", "uh") left out.
    static func words(in line: TranscriptSegment, clock: WordClock? = nil) -> [Word] {
        let text = line.text
        let total = Double(max(text.count, 1))
        let duration = max(line.end - line.start, 0)
        var out: [Word] = []
        var source = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
            guard let word else { return }
            let keys = Self.keys(for: word)
            guard !keys.isEmpty else { return }
            let middle = Double(text.distance(from: text.startIndex, to: range.lowerBound)) + Double(word.count) / 2
            let time = clock?.time(at: middle) ?? line.start + duration * middle / total
            for key in keys {
                out.append(Word(key: key, range: range, time: time, timed: clock != nil, source: source))
            }
            source += 1
        }
        return out
    }

    /// What a word is compared as; empty for fillers.
    static func keys(for word: String) -> [String] {
        let key = String(word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber })
        guard !key.isEmpty, !fillers.contains(key) else { return [] }
        if let spelled = spelledNumber(key) { return spelled }
        if let expanded = casual[key] { return expanded }
        return [soundsLike[key] ?? key]
    }

    /// "11" → ["eleven"], "23rd" → ["twenty", "third"]; nil for anything
    /// else (numbers from 0 to 99, with or without an ordinal ending).
    static func spelledNumber(_ key: String) -> [String]? {
        let digits = key.prefix { $0.isASCII && $0.isNumber }
        let suffix = key.dropFirst(digits.count)
        guard !digits.isEmpty, digits.count <= 2, let n = Int(digits),
              suffix.isEmpty || ["st", "nd", "rd", "th"].contains(suffix) else { return nil }
        let ordinal = !suffix.isEmpty
        let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                    "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
        let tens = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
        func ordinalWord(_ w: String) -> String {
            let special = ["one": "first", "two": "second", "three": "third", "five": "fifth", "eight": "eighth",
                           "nine": "ninth", "twelve": "twelfth"]
            if let s = special[w] { return s }
            if w.hasSuffix("y") { return String(w.dropLast()) + "ieth" }
            return w + "th"
        }
        var parts = n < 20 ? [ones[n]] : (n % 10 == 0 ? [tens[n / 10]] : [tens[n / 10], ones[n % 10]])
        if ordinal { parts[parts.count - 1] = ordinalWord(parts[parts.count - 1]) }
        return parts.map { soundsLike[$0] ?? $0 }
    }

    static let fillers: Set<String> = ["um", "uh", "uhm", "umm", "uhh", "er", "erm", "ah", "hmm", "mm", "mmm"]
    static let casual: [String: [String]] = [
        "gonna": ["going", "to"], "gotta": ["got", "to"], "wanna": ["want", "to"], "kinda": ["kind", "of"],
        "sorta": ["sort", "of"], "lemme": ["let", "me"], "gimme": ["give", "me"], "dunno": ["dont", "know"],
        "cause": ["because"], "cuz": ["because"], "ok": ["okay"], "yeah": ["yes"], "yep": ["yes"], "yup": ["yes"],
    ].mapValues { $0.map { soundsLike[$0] ?? $0 } }
    /// Words a recognizer easily writes one for another; each maps to one spelling.
    static let soundsLike: [String: String] = [
        "too": "to", "two": "to", "their": "there", "theyre": "there", "no": "know", "write": "right",
        "hear": "here", "four": "for", "buy": "by", "bye": "by", "youre": "your", "than": "then",
        "whether": "weather", "wear": "where", "knew": "new", "won": "one", "hour": "our", "were": "where",
        "weve": "we", "ate": "eight", "wood": "would", "its": "it", "thats": "that",
    ]
    /// Small words that mean nothing on their own (after `keys(for:)`).
    static let fillerWords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "so", "if", "of", "to", "in", "on", "at", "for", "with", "from",
        "as", "it", "is", "was", "are", "be", "this", "that", "there", "then", "i", "we", "you", "he", "she",
        "they", "me", "us", "him", "her", "them", "my", "our", "your", "his", "do", "did", "have", "has", "had",
        "will", "would", "can", "could", "just", "like", "because", "by", "where", "these", "those", "been",
    ]
    /// Quick answers that are worth keeping even mid-sentence of theirs.
    static let answerWords: Set<String> = [
        "yes", "know", "nope", "right", "okay", "sure", "exactly", "totally", "cool", "great", "nice", "perfect",
        "gotcha", "absolutely", "definitely", "true", "correct", "agreed", "awesome", "mhm", "wow", "oh",
        "alright", "interesting", "good", "fine", "thanks", "thank", "you", "got", "it", "makes", "sense", "sounds",
    ]

    private struct Run {
        var mine: [Int] = []
        var theirs: [Int] = []
    }

    /// The best stretch of `mine` that repeats a stretch of `theirs` at about
    /// the same time (a local alignment that allows a misheard, missing or
    /// extra word, and two words written as one), if it has at least
    /// `minimumRun` matching words.
    private static func bestRun(_ mine: [Word], _ theirs: [Word], _ usableMine: [Bool], _ usableTheirs: [Bool], lag: TimeInterval) -> Run? {
        let m = mine.count, n = theirs.count, width = n + 1
        let gap = 0.7
        var score = [Double](repeating: 0, count: (m + 1) * width)
        // 0 = start here, 1 = both words, 2 = skip a word of mine, 3 = skip one
        // of theirs, 4 = two of mine are one of theirs, 5 = the other way round.
        var move = [UInt8](repeating: 0, count: (m + 1) * width)
        var best = (score: 0.0, i: 0, j: 0)
        func usable(_ i: Int, _ j: Int) -> Bool { usableMine[i] && usableTheirs[j] }
        for i in 1...m {
            for j in 1...n {
                let pair = usable(i - 1, j - 1) ? similarity(mine[i - 1], theirs[j - 1], lag: lag) : -100
                var s = 0.0, step: UInt8 = 0
                let diagonal = score[(i - 1) * width + j - 1] + pair
                if diagonal > s { s = diagonal; step = 1 }
                let up = score[(i - 1) * width + j] - gap
                if up > s { s = up; step = 2 }
                let left = score[i * width + j - 1] - gap
                if left > s { s = left; step = 3 }
                if i >= 2, usable(i - 2, j - 1), usable(i - 1, j - 1), joined(mine[i - 2], mine[i - 1], theirs[j - 1], lag: lag) {
                    let value = score[(i - 2) * width + j - 1] + 1
                    if value > s { s = value; step = 4 }
                }
                if j >= 2, usable(i - 1, j - 2), usable(i - 1, j - 1), joined(theirs[j - 2], theirs[j - 1], mine[i - 1], lag: -lag) {
                    let value = score[(i - 1) * width + j - 2] + 1
                    if value > s { s = value; step = 5 }
                }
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
                if similarity(mine[i - 1], theirs[j - 1], lag: lag) > 0 { matches += 1 }
                i -= 1; j -= 1
            case 2:
                run.mine.append(i - 1)
                i -= 1
            case 3:
                run.theirs.append(j - 1)
                j -= 1
            case 4:
                run.mine += [i - 1, i - 2]
                run.theirs.append(j - 1)
                matches += 1
                i -= 2; j -= 1
            case 5:
                run.mine.append(i - 1)
                run.theirs += [j - 1, j - 2]
                matches += 1
                i -= 1; j -= 2
            default:
                i = 0
            }
        }
        guard matches >= minimumRun, best.score >= Double(minimumRun) - 0.5 else { return nil }
        return run
    }

    /// 1 for the same word, 0.6 for a word one letter off (misheard), -1
    /// otherwise or when they weren't said at about the same time.
    private static func similarity(_ a: Word, _ b: Word, lag: TimeInterval) -> Double {
        guard close(a, b, lag: lag) else { return -1 }
        if a.key == b.key { return 1 }
        if min(a.key.count, b.key.count) >= 4, oneEditApart(a.key, b.key) { return 0.6 }
        return -1
    }

    /// Whether a word in "Me" and one in "Them" were said at about the same
    /// time, allowing for the echo's delay.
    private static func close(_ mine: Word, _ theirs: Word, lag: TimeInterval) -> Bool {
        abs(mine.time - lag - theirs.time) <= (mine.timed && theirs.timed ? timedTolerance : tolerance)
    }

    /// Two words written as one ("time frame" / "timeframe", "all right" /
    /// "alright"), said at about the same time. `first` and `second` are on
    /// one side, `whole` on the other, which has them `lag` earlier.
    private static func joined(_ first: Word, _ second: Word, _ whole: Word, lag: TimeInterval) -> Bool {
        whole.key.count == first.key.count + second.key.count && whole.key == first.key + second.key
            && abs(first.time - lag - whole.time) <= (first.timed && whole.timed ? timedTolerance : tolerance)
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
    private static func rebuild(_ line: TranscriptSegment, ranges: [Range<String.Index>], echo: [Bool]) -> TranscriptSegment? {
        let text = line.text
        var pieces: [Range<String.Index>] = []
        var i = 0
        while i < ranges.count {
            guard !echo[i] else { i += 1; continue }
            var j = i
            while j + 1 < ranges.count, !echo[j + 1] { j += 1 }
            // A kept stretch runs from its first word to the next word,
            // keeping its own punctuation.
            let lower = i == 0 ? text.startIndex : ranges[i].lowerBound
            let upper = j + 1 < ranges.count ? ranges[j + 1].lowerBound : text.endIndex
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

/// `EchoFilter` during a recording. A "Them" line usually arrives after its
/// echo in "Me" did (each stream ends a line after a pause, and the echo's
/// line often ends first), so every "Me" line is checked when it arrives and
/// again whenever a "Them" line lands near it, against everything heard.
struct EchoTracker {
    /// Every final line of the recording, as it was heard.
    private(set) var heard: [TranscriptSegment] = []
    /// What's shown and kept: "Them" as heard, "Me" with the echo taken out.
    private(set) var shown: [TranscriptSegment] = []
    private var clocks: [UUID: WordClock] = [:]
    /// Echo delays measured on "Me" lines, by line id.
    private var delays: [UUID: EchoFilter.Delay] = [:]
    /// "Me" lines heard while on headphones: no echo to take out.
    private var kept: Set<UUID> = []
    let enabled: Bool

    init(enabled: Bool) {
        self.enabled = enabled
    }

    /// Adds a final line. Returns the line to add to what's shown (nil when it
    /// was all echo), or `revised` when earlier lines changed as well; then
    /// `shown` replaces all of this recording's lines.
    mutating func add(_ line: TranscriptSegment, words: [SpokenWord], onHeadphones: Bool = false) -> (append: TranscriptSegment?, revised: Bool) {
        heard.append(line)
        if let clock = WordClock(text: line.text, words: words) { clocks[line.id] = clock }
        guard enabled else {
            shown.append(line)
            return (line, false)
        }
        if line.speaker == .me {
            if onHeadphones { kept.insert(line.id) }
            guard let stripped = onHeadphones ? line : check(line) else { return (nil, false) }
            shown.append(stripped)
            return (stripped, false)
        }
        shown.append(line)
        guard line.speaker == .them else { return (line, false) }
        let window = EchoFilter.window
        let revised = recheck(heard.filter { $0.end >= line.start - window && $0.start <= line.end + window })
        return revised ? (nil, true) : (line, false)
    }

    /// Checks every "Me" line once more. True when what's shown changed.
    mutating func finish() -> Bool {
        enabled && recheck(heard)
    }

    /// What to show of an unfinished "Me" line: without the words that repeat
    /// "Them" (finished lines, or the one in progress). Nil when it's all echo.
    func preview(_ line: TranscriptSegment, words: [SpokenWord], theirs: TranscriptSegment?, theirWords: [SpokenWord], onHeadphones: Bool) -> String? {
        guard enabled, !onHeadphones else { return line.text }
        var clocks = self.clocks
        var reference = heard
        clocks[line.id] = WordClock(text: line.text, words: words)
        if let theirs {
            reference.append(theirs)
            clocks[theirs.id] = WordClock(text: theirs.text, words: theirWords)
        }
        let delay = EchoFilter.delay(for: line, measured: delays)
        return EchoFilter.strip(line, reference: reference, clocks: clocks, delay: delay)?.text
    }

    /// Measures the line's echo delay, then strips it with the delay of the
    /// lines around it.
    private mutating func check(_ line: TranscriptSegment) -> TranscriptSegment? {
        delays[line.id] = EchoFilter.measureDelay(line, reference: heard, clocks: clocks)
        return EchoFilter.strip(line, reference: heard, clocks: clocks, delay: EchoFilter.delay(for: line, measured: delays))
    }

    private mutating func recheck(_ lines: [TranscriptSegment]) -> Bool {
        var changed = false
        let mine = lines.filter { $0.speaker == .me && !kept.contains($0.id) }
        // Measure them all first: each is checked with its neighbours' delays.
        for line in mine {
            delays[line.id] = EchoFilter.measureDelay(line, reference: heard, clocks: clocks)
        }
        for line in mine {
            let now = EchoFilter.strip(line, reference: heard, clocks: clocks, delay: EchoFilter.delay(for: line, measured: delays))
            let index = shown.firstIndex { $0.id == line.id }
            guard now != index.map({ shown[$0] }) else { continue }
            changed = true
            switch (index, now) {
            case let (index?, now?): shown[index] = now
            case let (index?, nil): shown.remove(at: index)
            case let (nil, now?): shown.append(now)
            case (nil, nil): break
            }
        }
        return changed
    }
}
