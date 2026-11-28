import Foundation

/// Turns a meeting into notes / answers with any model. When the meeting is
/// too long for the model's context window (Apple's on-device model, small
/// local models) it reads the transcript in parts and works from those notes.
enum NotesWriter {
    /// Characters per token in `text`, for turning a token budget into a
    /// character limit. About 4 for English, 1 for Chinese.
    static func charsPerToken(_ text: String, tokens: Int) -> Double {
        guard tokens > 0, !text.isEmpty else { return 3 }
        return min(5, max(0.5, Double(text.count) / Double(tokens)))
    }

    static func enhance(_ meeting: Meeting, client: LLMClient, userName: String,
                        status: @escaping (String?) async -> Void,
                        onText: @escaping (String) async -> Void) async throws {
        let system = Prompts.enhanceSystem(template: meeting.template, userName: userName)
        let budget = await client.contextTokens()
        let outputReserve = budget >= 100_000 ? 8000 : max(400, min(3000, budget / 3))
        // Tokens the user message may take.
        var room = budget - outputReserve - (await client.tokenCount(system)) - 50
        var partNotes: [String]?

        for attempt in 0..<3 {
            var user = Prompts.enhanceUser(meeting)
            if await client.tokenCount(user) > room, !meeting.transcript.isEmpty {
                let fixed = await client.tokenCount(Prompts.enhanceUser(meeting, transcriptNotes: "")) + 50
                if partNotes == nil {
                    partNotes = try await notesForParts(meeting, client: client, userName: userName, budget: budget,
                                                        outputReserve: outputReserve, status: status)
                }
                let notes = try await merge(partNotes ?? [], toFit: max(300, room - fixed), client: client,
                                            userName: userName, budget: budget, outputReserve: outputReserve, status: status)
                user = Prompts.enhanceUser(meeting, transcriptNotes: notes)
            }

            await status(nil)
            do {
                var buffer = ""
                for try await chunk in client.stream(system: system, messages: [LLMMessage(role: "user", content: user)], maxTokens: outputReserve) {
                    buffer += chunk
                    await onText(buffer)
                }
                return
            } catch LLMError.contextExceeded where attempt < 2 && !meeting.transcript.isEmpty {
                // The count was off (an estimate, for most models). Aim lower and go again;
                // notes already made for each part are reused.
                room = room * 6 / 10
                await status("That was too long for the model — shortening and trying again…")
            }
        }
    }

    static func answer(question: String, meeting: Meeting, history: [ChatMessage], client: LLMClient,
                       userName: String, onText: @escaping (String) async -> Void) async throws {
        let system = Prompts.chatSystem(userName: userName)
        let budget = await client.contextTokens()
        let reserve = budget >= 100_000 ? 4000 : max(300, min(1500, budget / 3))
        var room = budget - reserve - (await client.tokenCount(system)) - 100

        for attempt in 0..<3 {
            var turns = history
            var context = Prompts.meetingContext(meeting)
            let contextTokens = await client.tokenCount(context)
            let questionTokens = await client.tokenCount(question)
            var turnsTokens = await client.tokenCount(turns.map(\.text).joined(separator: "\n"))
            if contextTokens + questionTokens + turnsTokens > room {
                turns = Array(turns.suffix(2))
                turnsTokens = await client.tokenCount(turns.map(\.text).joined(separator: "\n"))
                let left = room - questionTokens - turnsTokens
                let maxChars = Int(Double(left) * charsPerToken(context, tokens: contextTokens))
                context = Prompts.meetingContext(meeting, maxChars: max(1000, maxChars))
            }

            var messages: [LLMMessage] = []
            let all = turns + [ChatMessage(role: .user, text: question)]
            for (index, message) in all.enumerated() {
                let content = index == 0 ? context + "\n\nQuestion: " + message.text : message.text
                messages.append(LLMMessage(role: message.role == .user ? "user" : "assistant", content: content))
            }
            do {
                var answer = ""
                for try await chunk in client.stream(system: system, messages: messages, maxTokens: reserve) {
                    answer += chunk
                    await onText(answer)
                }
                return
            } catch LLMError.contextExceeded where attempt < 2 {
                room = room * 6 / 10
            }
        }
    }

    // MARK: Long meetings

    /// Reads the transcript in parts that each fit the model, and writes notes on each.
    private static func notesForParts(_ meeting: Meeting, client: LLMClient, userName: String, budget: Int,
                                      outputReserve: Int,
                                      status: @escaping (String?) async -> Void) async throws -> [String] {
        let chunkSystem = Prompts.chunkSystem(userName: userName)
        let perChunkTokens = max(500, budget - outputReserve - (await client.tokenCount(chunkSystem)) - 200)
        let lines = meeting.transcript.map { "[\(Fmt.clock($0.start))] \(meeting.label(for: $0)): \($0.text)" }
        let all = lines.joined(separator: "\n")
        let ratio = charsPerToken(all, tokens: await client.tokenCount(all))
        // 10% spare: some parts pack denser than the average.
        let chunks = pack(lines, maxChars: Int(Double(perChunkTokens) * ratio * 0.9))

        var parts: [String] = []
        for (i, chunk) in chunks.enumerated() {
            await status("Long meeting — reading part \(i + 1) of \(chunks.count)…")
            parts.append(try await completeSplitting(system: chunkSystem, text: chunk, client: client, maxTokens: outputReserve) {
                "Part \(i + 1) of \(chunks.count) of the transcript:\n<transcript_part>\n\($0)\n</transcript_part>"
            })
        }
        return parts
    }

    /// Combines per-part notes until they fit in `room` tokens.
    private static func merge(_ parts: [String], toFit room: Int, client: LLMClient, userName: String, budget: Int,
                              outputReserve: Int,
                              status: @escaping (String?) async -> Void) async throws -> String {
        let mergeSystem = Prompts.mergeSystem(userName: userName)
        let perGroupTokens = max(500, budget - outputReserve - (await client.tokenCount(mergeSystem)) - 200)
        var parts = parts
        var round = 0
        while parts.count > 1, round < 4 {
            let joined = parts.joined(separator: "\n\n")
            let tokens = await client.tokenCount(joined)
            if tokens <= room { break }
            round += 1
            let groups = pack(parts, maxChars: Int(Double(perGroupTokens) * charsPerToken(joined, tokens: tokens) * 0.9))
            if groups.count >= parts.count { break }
            var merged: [String] = []
            for (i, group) in groups.enumerated() {
                await status("Combining notes (\(i + 1) of \(groups.count))…")
                merged.append(try await completeSplitting(system: mergeSystem, text: group, client: client,
                                                          maxTokens: outputReserve) { $0 })
            }
            parts = merged
        }

        var result = parts.joined(separator: "\n\n")
        let tokens = await client.tokenCount(result)
        if tokens > room {
            result = String(result.prefix(Int(Double(room) * charsPerToken(result, tokens: tokens))))
        }
        return result
    }

    /// One model call. If the model says it's too long, does each half separately.
    private static func completeSplitting(system: String, text: String, client: LLMClient, maxTokens: Int,
                                          depth: Int = 0, wrap: (String) -> String) async throws -> String {
        do {
            return try await client.complete(system: system, user: wrap(text), maxTokens: maxTokens).trimmed
        } catch LLMError.contextExceeded where depth < 3 && text.count > 400 {
            let (first, second) = halves(text)
            let a = try await completeSplitting(system: system, text: first, client: client, maxTokens: maxTokens,
                                                depth: depth + 1, wrap: wrap)
            let b = try await completeSplitting(system: system, text: second, client: client, maxTokens: maxTokens,
                                                depth: depth + 1, wrap: wrap)
            return a + "\n\n" + b
        }
    }

    /// Splits at the middle line, or the middle character if it's one line.
    static func halves(_ text: String) -> (String, String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 1 {
            let mid = lines.count / 2
            return (lines[..<mid].joined(separator: "\n"), lines[mid...].joined(separator: "\n"))
        }
        let mid = text.index(text.startIndex, offsetBy: text.count / 2)
        return (String(text[..<mid]), String(text[mid...]))
    }

    /// Greedily packs items into strings no longer than maxChars, splitting oversized items.
    static func pack(_ items: [String], maxChars: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for item in items {
            var piece = item
            while piece.count > maxChars {
                if !current.isEmpty { out.append(current); current = "" }
                out.append(String(piece.prefix(maxChars)))
                piece = String(piece.dropFirst(maxChars))
            }
            if current.count + piece.count + 1 > maxChars, !current.isEmpty {
                out.append(current)
                current = ""
            }
            current += current.isEmpty ? piece : "\n" + piece
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}
