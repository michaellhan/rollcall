import Foundation

/// One answer: Claude's text with photo refs taken out, and the photos it pointed to, in order.
struct AskAnswer: Sendable, Equatable {
    var text: String
    var photos: [DayPhoto]
    var cost: Double
    /// Claude's text as written, refs included (stories place photos by where the refs are).
    var raw = ""
}

/// A conversation with Claude about the photo library. Claude calls tools that search the local index;
/// only the question, tool results (descriptions, dates, place names) and answers go to Anthropic, never images.
actor Asker {
    private let db: Database
    private var tools: ToolRunner
    private var system: String?
    /// Added to the end of the system prompt, e.g. how to write a story.
    private let extra: String?
    /// The conversation exactly as sent and received. It's only ever appended to: Claude's thinking blocks are
    /// tied to everything before them, so earlier turns must go back unchanged.
    private var messages: [[String: Any]] = []

    static let maxRounds = 10

    init(db: Database, extra: String? = nil) {
        self.db = db
        self.extra = extra
        tools = ToolRunner(db: db)
    }

    func ask(_ question: String, client: ClaudeClient, model: CaptionModel,
             onStatus: @escaping @Sendable @MainActor (String) -> Void) async throws -> AskAnswer {
        if system == nil {
            system = try await Self.systemPrompt(db: db, now: Date()) + (extra.map { "\n\n" + $0 } ?? "")
        }
        let checkpoint = messages.count
        messages.append(["role": "user", "content": question])
        var cost = 0.0
        do {
            for _ in 0..<Self.maxRounds {
                await onStatus("Thinking…")
                let response = try await send(client: client, model: model)
                let usage = TokenUsage(json: response["usage"] as? [String: Any])
                try await db.addUsage(key: "chat/\(model.rawValue)", usage: usage)
                cost += model.cost(input: usage.input, output: usage.output, cacheRead: usage.cacheRead,
                                   cacheWrite: usage.cacheWrite)
                let content = response["content"] as? [[String: Any]] ?? []
                messages.append(["role": "assistant", "content": content])

                switch response["stop_reason"] as? String {
                case "tool_use":
                    var results: [[String: Any]] = []
                    for block in content where block["type"] as? String == "tool_use" {
                        let name = block["name"] as? String ?? ""
                        let input = block["input"] as? [String: Any] ?? [:]
                        await onStatus(AskTools.status(name: name, input: input))
                        let result = await tools.run(name: name, input: input)
                        var item: [String: Any] = ["type": "tool_result", "tool_use_id": block["id"] as? String ?? "",
                                                   "content": result.content]
                        if result.isError { item["is_error"] = true }
                        results.append(item)
                    }
                    messages.append(["role": "user", "content": results])
                case "refusal":
                    return AskAnswer(text: "Claude declined to answer that one.", photos: [], cost: cost)
                default:  // end_turn, max_tokens
                    let text = content.filter { $0["type"] as? String == "text" }
                        .compactMap { $0["text"] as? String }.joined(separator: "\n\n")
                    return await answer(from: text, cost: cost)
                }
            }
            return AskAnswer(text: "That took too many searches; try asking it more narrowly.", photos: [], cost: cost)
        } catch {
            // Drop the unfinished turn so the conversation stays valid for the next question.
            messages.removeSubrange(checkpoint...)
            throw error
        }
    }

    private func send(client: ClaudeClient, model: CaptionModel) async throws -> [String: Any] {
        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": 8000,
            "system": system ?? "",
            "tools": AskTools.definitions,
            "messages": messages,
            "cache_control": ["type": "ephemeral"],  // each round re-reads the conversation from the cache
        ]
        if model.hasServerFallback { body["fallbacks"] = "default" }
        var delay: TimeInterval = 2
        for attempt in 1...4 {
            do {
                let data = try await client.messages(body)
                guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    throw ClaudeError.badAnswer("not JSON")
                }
                return json
            } catch let ClaudeError.transient(message, retryAfter) where attempt < 4 {
                _ = message
                try await Task.sleep(for: .seconds(retryAfter ?? delay))
                delay *= 2
            }
        }
        throw ClaudeError.transient("Anthropic is busy; try again in a minute.", retryAfter: nil)
    }

    /// Takes the [[p12]] refs out of the text and looks up their photos.
    func answer(from text: String, cost: Double) async -> AskAnswer {
        let (clean, refs) = Self.extractRefs(text)
        var photos: [DayPhoto] = []
        for ref in refs {
            if let photo = await tools.photo(ref: ref), !photos.contains(photo) { photos.append(photo) }
        }
        return AskAnswer(text: clean, photos: photos, cost: cost, raw: text)
    }

    static func extractRefs(_ text: String) -> (text: String, refs: [String]) {
        let pattern = #/\[\[\s*(p\d+)\s*\]\]/#
        let refs = text.matches(of: pattern).map { String($0.output.1) }
        var clean = text.replacing(pattern, with: "")
        clean = clean.replacing(#/[ \t]{2,}/#, with: " ").replacing(#/ +([.,;:!?])/#) { $0.output.1 }
        let lines = clean.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        clean = lines.joined(separator: "\n").replacing(#/\n{3,}/#, with: "\n\n")
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), refs)
    }

    static func systemPrompt(db: Database, now: Date) async throws -> String {
        let stats = try await db.stats()
        let captions = try await db.captionStats()
        let span: String
        if let oldest = stats.oldest, let newest = stats.newest {
            span = "from \(DayKey.key(for: oldest)) to \(DayKey.key(for: newest))"
        } else {
            span = "with no dates"
        }
        let today = now.formatted(.dateTime.weekday(.wide).year().month(.wide).day())
        return """
            You answer questions about the user's own photo library, which works as their memory: where they \
            were, what they ate and what they did. Look things up with the tools before \
            answering; never guess at facts the tools can give you.

            Today is \(today) (\(DayKey.key(for: now))). The phone's time zone is \(TimeZone.current.identifier), and \
            every time you see is in that zone, even for photos taken while traveling.

            The library: \(stats.photos.formatted()) photos and \(stats.videos.formatted()) videos \(span), \
            \(stats.withLocation.formatted()) with a location. Claude has described \
            \(captions.cameraDone.formatted()) of \(captions.cameraTotal.formatted()) camera photos so far, and \
            the text of \(captions.screenshotDone.formatted()) of \(captions.screenshotTotal.formatted()) \
            screenshots has been read. Photos without a description can only be found by date and place, so if \
            a search comes up short, say how much of the library is described.

            About the data: "venue_from_signage" was read from a sign, menu or packaging and is reliable. \
            "nearest_restaurant" is just the closest food place to where the photo was taken, so present it as \
            a likely guess ("probably at…"). Places come from reverse geocoding the photo's GPS.

            How to answer: be brief and warm, like a friend who was there and remembers everything. Give dates as \
            weekday and date, and name places. Talk about the user's life, not about the app: don't mention \
            descriptions, tools, searches, time zones or how reliable the data is unless an answer came up short \
            or two facts truly can't both be right. To show photos, write their refs in double brackets, like [[p3]] [[p8]]; the \
            app turns them into thumbnails under your answer. Show the few that best answer the question (at \
            most 12). Use plain sentences or a short list, no headings or tables.
            """
    }

    /// Everything needed to carry on this conversation later (see `restore`).
    func state() async -> AskerState {
        let data = (try? JSONSerialization.data(withJSONObject: messages)) ?? Data("[]".utf8)
        return AskerState(system: system, messages: data, refs: await tools.savedRefs)
    }

    /// Picks up a saved conversation where it left off. The saved system prompt is kept as it was, since the
    /// conversation that follows it has to go back unchanged.
    func restore(_ state: AskerState) async throws {
        let parsed = (try? JSONSerialization.jsonObject(with: state.messages)) as? [[String: Any]] ?? []
        let photos = try await db.photos(ids: Array(state.refs.values))
        messages = parsed
        system = parsed.isEmpty ? nil : state.system
        tools = ToolRunner(db: db, refs: state.refs, photos: photos)
    }

    func reset() {
        messages = []
        system = nil
        tools = ToolRunner(db: db)
    }
}
