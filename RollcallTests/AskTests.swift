import CoreLocation
import XCTest
@testable import Rollcall

final class AskTests: XCTestCase {
    private func makeDB() throws -> Database {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        return try Database(url: url)
    }

    private func row(_ id: String, _ iso: String, lat: Double? = nil, lon: Double? = nil, media: Int = 1,
                     screenshot: Bool = false) -> PhotoRow {
        let taken = ISO8601DateFormatter().date(from: iso)!
        var r = PhotoRow(id: id, takenAt: taken, day: DayKey.key(for: taken), modifiedAt: taken, media: media,
                         subtypes: 0, isScreenshot: screenshot, isFavorite: false, width: 100, height: 100,
                         duration: 0)
        if let lat, let lon {
            let cell = PlaceGrid.cell(lat: lat, lon: lon)
            (r.lat, r.lon, r.placeKey, r.placeLat, r.placeLon) = (lat, lon, cell.key, cell.lat, cell.lon)
        }
        return r
    }

    private func description(_ caption: String, food: [String] = [], setting: String = "restaurant",
                             venue: String = "") -> PhotoDescription {
        PhotoDescription(caption: caption, tags: [], isFood: !food.isEmpty, food: food, people: 0, setting: setting,
                         venue: venue, text: "")
    }

    private func day(_ iso: String) -> String { DayKey.key(for: ISO8601DateFormatter().date(from: iso)!) }

    /// Two dinners in Boston (one photographed twice), lunch at home, and a beach day in Iceland.
    private func sampleLibrary() async throws -> Database {
        let db = try makeDB()
        try await db.upsert([
            row("ramen1", "2024-03-01T23:00:00Z", lat: 42.35100, lon: -71.06400),
            row("ramen2", "2024-03-01T23:05:00Z", lat: 42.35101, lon: -71.06401),
            row("home", "2024-03-02T17:00:00Z", lat: 42.37350, lon: -71.11890),
            row("beach", "2024-06-10T14:00:00Z", lat: 63.40400, lon: -19.04500),
            row("tacos", "2024-07-04T01:00:00Z", lat: 42.36010, lon: -71.05890),
        ])
        for (lat, lon, name) in [(42.35100, -71.06400, PlaceName(neighborhood: "Chinatown", city: "Boston")),
                                 (42.37350, -71.11890, PlaceName(neighborhood: "Harvard Square", city: "Cambridge")),
                                 (63.40400, -19.04500, PlaceName(city: "Vík", country: "Iceland", area: "Reynisfjara")),
                                 (42.36010, -71.05890, PlaceName(neighborhood: "Downtown", city: "Boston"))] {
            try await db.saveName(PlaceGrid.cell(lat: lat, lon: lon).key, name)
        }
        let usage = TokenUsage(input: 1000, output: 300)
        try await db.saveCaption("ramen1", description("Tonkotsu ramen with an egg.", food: ["tonkotsu ramen"]),
                                 model: "claude-opus-5-5", usage: usage)
        try await db.saveCaption("ramen2", description("Gyoza next to a bowl of ramen.", food: ["gyoza"]),
                                 model: "claude-opus-5-5", usage: usage)
        try await db.saveCaption("home", description("A sandwich on a plate.", food: ["sandwich"],
                                                     setting: "home kitchen"), model: "claude-opus-5-5", usage: usage)
        try await db.saveCaption("beach", description("Black sand beach with basalt columns.", setting: "beach"),
                                 model: "claude-opus-5-5", usage: usage)
        try await db.saveCaption("tacos", description("Three tacos al pastor.", food: ["tacos al pastor"],
                                                      venue: "El Pelon"), model: "claude-opus-5-5", usage: usage)
        return db
    }

    // MARK: Restaurants

    func testRestaurantFinderSharesLookupsAndSkipsHomeCooking() async throws {
        let db = try await sampleLibrary()
        let calls = Counter()
        let finder = RestaurantFinder(db: db, pause: .zero) { coordinate in
            await calls.add()
            return coordinate.latitude > 42.355 ? NearbyPlace(name: "Taqueria", category: "Restaurant")
                : NearbyPlace(name: "Ippudo", category: "Restaurant")
        }
        await finder.run {}
        let lookups = await calls.value
        XCTAssertEqual(lookups, 2)  // the two ramen photos share a ~10 m cell; home and beach aren't looked up
        let ramen2 = try await db.description(of: "ramen2")
        XCTAssertEqual(ramen2?.restaurant, "Ippudo")
        let home = try await db.description(of: "home")
        XCTAssertNil(home?.restaurant)
        let hits = try await db.search("ippudo")
        XCTAssertEqual(Set(hits.map(\.id)), ["ramen1", "ramen2"])
        let stats = try await db.captionStats()
        XCTAssertEqual(stats.foodWithLocation, 4)
        XCTAssertEqual(stats.foodWithRestaurant, 3)
        let remaining = try await db.foodPhotosNeedingRestaurant(limit: 10)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testRestaurantFinderStopsWhenOffline() async throws {
        let db = try await sampleLibrary()
        let finder = RestaurantFinder(db: db, pause: .zero) { _ in throw URLError(.notConnectedToInternet) }
        await finder.run {}
        let remaining = try await db.foodPhotosNeedingRestaurant(limit: 10)
        XCTAssertEqual(remaining.count, 3)  // left for the next launch
    }

    func testMapKitFindsARestaurantInChinatown() async throws {
        // Live Apple Maps call; skipped when the simulator can't reach it.
        let place: NearbyPlace?
        do {
            place = try await RestaurantFinder.mapKitLookup(CLLocationCoordinate2D(latitude: 42.3513, longitude: -71.0625))
        } catch {
            throw XCTSkip("MapKit unavailable: \(error)")
        }
        XCTAssertNotNil(place?.name)
    }

    // MARK: Batches

    func testBatchResultsSaveAtHalfPriceAndReleaseTheRest() async throws {
        let db = try makeDB()
        try await db.upsert([row("a", "2024-01-01T12:00:00Z"), row("b", "2024-01-02T12:00:00Z"),
                             row("c", "2024-01-03T12:00:00Z"), row("d", "2024-01-04T12:00:00Z")])
        let jobs = try await db.photosNeedingCaptions(limit: 10)
        let rowids = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.rowid) })
        try await db.saveBatch(id: "msgbatch_1", model: "claude-sonnet-5-5", photoIDs: ["a", "b", "c"])
        let queue = try await db.photosNeedingCaptions(limit: 10)
        XCTAssertEqual(queue.map(\.id), ["d"])
        var stats = try await db.captionStats()
        XCTAssertEqual(stats.cameraInBatch, 3)
        XCTAssertEqual(stats.cameraRemaining, 1)
        let open = try await db.openBatches()
        XCTAssertEqual(open.map(\.count), [3])

        let message = """
            {"model":"claude-sonnet-5-5","stop_reason":"end_turn","usage":{"input_tokens":1000,"output_tokens":200},
             "content":[{"type":"text","text":"{\\"caption\\":\\"A dog on a couch.\\",\\"tags\\":[\\"dog\\"],\\"is_food\\":false,\\"food\\":[],\\"people\\":0,\\"setting\\":\\"living room\\",\\"venue\\":\\"\\",\\"text\\":\\"\\"}"}]}
            """.replacingOccurrences(of: "\n", with: "")
        let runner = BatchRunner(db: db)
        let ok = try await runner.saveResult(
            #"{"custom_id":"p\#(rowids["a"]!)","result":{"type":"succeeded","message":\#(message)}}"#,
            batch: "msgbatch_1", model: .sonnet)
        XCTAssertTrue(ok)
        _ = try await runner.saveResult(
            #"{"custom_id":"p\#(rowids["b"]!)","result":{"type":"errored","error":{"type":"error","error":{"type":"invalid_request_error","message":"bad image"}}}}"#,
            batch: "msgbatch_1", model: .sonnet)
        _ = try await runner.saveResult(#"{"custom_id":"p\#(rowids["c"]!)","result":{"type":"expired"}}"#,
                                        batch: "msgbatch_1", model: .sonnet)
        let unknown = try await runner.saveResult(#"{"custom_id":"p999999","result":{"type":"expired"}}"#,
                                                  batch: "msgbatch_1", model: .sonnet)
        XCTAssertFalse(unknown)
        try await db.finishBatch("msgbatch_1")

        let a = try await db.description(of: "a")
        XCTAssertEqual(a?.caption, "A dog on a couch.")
        let requeued = try await db.photosNeedingCaptions(limit: 10).map(\.id)
        XCTAssertEqual(requeued, ["d", "c", "b"])  // expired and errored go back (b with one failed attempt)
        stats = try await db.captionStats()
        XCTAssertEqual(stats.cameraInBatch, 0)
        let batches = try await db.openBatches()
        XCTAssertTrue(batches.isEmpty)
        let usage = try await db.usage()["batch/claude-sonnet-5-5"]
        XCTAssertEqual(usage?.cost ?? 0, (1000 * 2.0 + 200 * 10.0) / 1_000_000 / 2, accuracy: 1e-12)
        XCTAssertEqual(usage?.label, "Claude Sonnet 5.5, batch")
    }

    func testBatchRequestsLeaveOutFallbacks() {
        let job = CaptionJob(id: "a", takenAt: nil, isVideo: false, place: nil, rowid: 7)
        let body = ClaudeClient(apiKey: "k").requestBody(jpeg: Data(), job: job, model: .opus, forBatch: true)
        XCTAssertNil(body["fallbacks"])
        XCTAssertNil(body["thinking"])
    }

    func testCacheTokensAreBilledAtTheirRates() {
        let u = ModelUsage(model: "chat/claude-opus-5-5", requests: 1, inputTokens: 1_000_000, outputTokens: 0,
                           cacheReadTokens: 1_000_000, cacheWriteTokens: 1_000_000)
        XCTAssertEqual(u.cost, 4 + 0.2 + 5, accuracy: 1e-9)
        XCTAssertEqual(u.label, "Claude Opus 5.5, questions")
        let parsed = TokenUsage(json: ["input_tokens": 10, "output_tokens": 5, "cache_read_input_tokens": 100,
                                       "cache_creation_input_tokens": 50])
        XCTAssertEqual(parsed, TokenUsage(input: 10, output: 5, cacheRead: 100, cacheWrite: 50))
    }

    // MARK: Tools

    func testFindPhotosFiltersByWordsPlaceDatesAndFood() async throws {
        let db = try await sampleLibrary()
        let boston = try await db.findPhotos(PhotoQuery(place: "boston"), limit: 10)
        XCTAssertEqual(boston.total, 3)
        let food = try await db.findPhotos(PhotoQuery(from: day("2024-03-01T23:00:00Z"), to: day("2024-03-02T17:00:00Z"),
                                                      foodOnly: true, oldestFirst: true), limit: 2)
        XCTAssertEqual(food.total, 3)
        XCTAssertEqual(food.photos.map(\.photo.id), ["ramen1", "ramen2"])  // limit 2, oldest first
        let ramenInIceland = try await db.findPhotos(PhotoQuery(described: "ramen", place: "iceland"), limit: 10)
        XCTAssertEqual(ramenInIceland.total, 0)
        let beach = try await db.findPhotos(PhotoQuery(described: "beach"), limit: 10)
        XCTAssertEqual(beach.photos.first?.place?.title, "Reynisfjara")
        let visits = try await db.placeVisits("boston", from: nil, to: nil, limit: 10)
        XCTAssertEqual(visits.map(\.photos), [1, 2])
        XCTAssertEqual(visits.last?.places, ["Chinatown"])
    }

    func testToolRunnerReturnsRefsAndRejectsBadInput() async throws {
        let db = try await sampleLibrary()
        let tools = ToolRunner(db: db)
        let result = await tools.run(name: "search_photos", input: ["text": "ramen", "oldest_first": true])
        XCTAssertFalse(result.isError)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.content.utf8)) as? [String: Any])
        XCTAssertEqual(json["total_matches"] as? Int, 2)
        let photos = try XCTUnwrap(json["photos"] as? [[String: Any]])
        XCTAssertEqual(photos.map { $0["ref"] as? String }, ["p1", "p2"])
        XCTAssertEqual(photos.first?["place"] as? String, "Chinatown, Boston")
        let p1 = await tools.photo(ref: "p1")
        XCTAssertEqual(p1?.id, "ramen1")

        // The same photo keeps its ref in later results.
        let again = await tools.run(name: "search_photos", input: ["text": "tonkotsu"])
        XCTAssertTrue(again.content.contains("\"ref\":\"p1\""), again.content)

        let tacos = await tools.run(name: "search_photos", input: ["text": "pelon"])
        XCTAssertTrue(tacos.content.contains("venue_from_signage"), tacos.content)

        let summary = await tools.run(name: "day_summary", input: ["date": day("2024-03-01T23:00:00Z")])
        XCTAssertTrue(summary.content.contains("Chinatown, Boston"), summary.content)
        XCTAssertTrue(summary.content.contains("Gyoza"), summary.content)

        let bad = await tools.run(name: "day_summary", input: ["date": "March 1"])
        XCTAssertTrue(bad.isError)
        let missing = await tools.run(name: "place_visits", input: [:])
        XCTAssertTrue(missing.isError)
        let visits = await tools.run(name: "place_visits", input: ["place": "Vík"])
        XCTAssertTrue(visits.content.contains("\"days\":1"), visits.content)
    }

    func testRefsAreTakenOutOfAnswers() {
        let (text, refs) = Asker.extractRefs("You had ramen in Chinatown [[p1]] [[p2]]. Then tacos [[ p5 ]] .\n\n\n\nDone")
        XCTAssertEqual(refs, ["p1", "p2", "p5"])
        XCTAssertEqual(text, "You had ramen in Chinatown. Then tacos.\n\nDone")
    }

    func testSystemPromptDescribesTheLibrary() async throws {
        let db = try await sampleLibrary()
        let prompt = try await Asker.systemPrompt(db: db, now: ISO8601DateFormatter().date(from: "2026-11-26T12:00:00Z")!)
        XCTAssertTrue(prompt.contains("5 photos and 0 videos"), prompt)
        XCTAssertTrue(prompt.contains("described 5 of 5"), prompt)
        XCTAssertTrue(prompt.contains("[[p3]]"))
    }

    // MARK: The conversation loop, against a stubbed API

    @MainActor func testAskerRunsToolsAndKeepsTheConversationAppendOnly() async throws {
        let db = try await sampleLibrary()
        let toolUse = """
            {"id":"msg_1","model":"claude-opus-5-5","stop_reason":"tool_use",
             "usage":{"input_tokens":2000,"output_tokens":100,"cache_creation_input_tokens":1500},
             "content":[{"type":"thinking","thinking":"","signature":"sig1"},
                        {"type":"tool_use","id":"toolu_1","name":"search_photos","input":{"text":"ramen","limit":5}}]}
            """
        let final = """
            {"id":"msg_2","model":"claude-opus-5-5","stop_reason":"end_turn",
             "usage":{"input_tokens":50,"output_tokens":60,"cache_read_input_tokens":3000},
             "content":[{"type":"text","text":"Ramen in Chinatown on Friday, March 1 [[p1]] [[p2]]."}]}
            """
        StubProtocol.responses = [toolUse, final].map { Data($0.utf8) }
        StubProtocol.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let client = ClaudeClient(apiKey: "test", session: URLSession(configuration: config))

        let asker = Asker(db: db)
        let statuses = StatusLog()
        let answer = try await asker.ask("When did I last have ramen?", client: client, model: .opus) { status in
            statuses.lines.append(status)
        }
        XCTAssertEqual(answer.text, "Ramen in Chinatown on Friday, March 1.")
        XCTAssertEqual(answer.photos.map(\.id), ["ramen2", "ramen1"])  // newest first from the search
        XCTAssertGreaterThan(answer.cost, 0)
        let lines = statuses.lines
        XCTAssertTrue(lines.contains("Searching photos for \u{201C}ramen\u{201D}"), "\(lines)")

        let requests = StubProtocol.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].header("anthropic-beta"), "server-side-fallback-2026-07-01")
        let second = try XCTUnwrap(requests[1].json)
        XCTAssertEqual(second["fallbacks"] as? String, "default")
        XCTAssertEqual((second["cache_control"] as? [String: Any])?["type"] as? String, "ephemeral")
        let messages = try XCTUnwrap(second["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        // Claude's turn goes back exactly as it came, thinking block and all.
        let echoed = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(echoed.first?["signature"] as? String, "sig1")
        XCTAssertEqual((echoed.last?["input"] as? [String: Any])?["limit"] as? Int, 5)
        let results = try XCTUnwrap(messages[2]["content"] as? [[String: Any]])
        XCTAssertEqual(results.first?["tool_use_id"] as? String, "toolu_1")
        XCTAssertTrue((results.first?["content"] as? String)?.contains("Tonkotsu") ?? false)

        let usage = try await db.usage()["chat/claude-opus-5-5"]
        XCTAssertEqual(usage?.requests, 2)
        XCTAssertEqual(usage?.cacheReadTokens, 3000)
        XCTAssertEqual(usage?.cacheWriteTokens, 1500)

        // A failed follow-up leaves the conversation as it was.
        StubProtocol.responses = [Data(#"{"type":"error","error":{"type":"authentication_error","message":"bad"}}"#.utf8)]
        StubProtocol.status = 401
        defer { StubProtocol.status = 200 }
        do {
            _ = try await asker.ask("And sushi?", client: client, model: .opus) { _ in }
            XCTFail("expected a bad key error")
        } catch {
            XCTAssertEqual(error as? ClaudeError, .badKey)
        }
        StubProtocol.status = 200
        StubProtocol.responses = [Data(final.utf8)]
        StubProtocol.requests = []
        _ = try await asker.ask("And sushi?", client: client, model: .opus) { _ in }
        let third = try XCTUnwrap(StubProtocol.requests.first?.json?["messages"] as? [[String: Any]])
        XCTAssertEqual(third.map { $0["role"] as? String }, ["user", "assistant", "user", "assistant", "user"])
        XCTAssertEqual(third.last?["content"] as? String, "And sushi?")
    }

    @MainActor func testSavedChatsPickUpWhereTheyLeftOff() async throws {
        let db = try await sampleLibrary()
        let toolUse = """
            {"stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":10},
             "content":[{"type":"thinking","thinking":"","signature":"sig1"},
                        {"type":"tool_use","id":"toolu_1","name":"search_photos","input":{"text":"ramen"}}]}
            """
        let final = """
            {"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":10},
             "content":[{"type":"text","text":"Here [[p1]]."}]}
            """
        StubProtocol.responses = [toolUse, final].map { Data($0.utf8) }
        StubProtocol.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let client = ClaudeClient(apiKey: "test", session: URLSession(configuration: config))

        let first = Asker(db: db)
        let answer = try await first.ask("When did I last have ramen?", client: client, model: .opus) { _ in }
        let system = StubProtocol.requests.first?.json?["system"] as? String
        let turn = SavedTurn(question: "When did I last have ramen?", answer: answer.text,
                             photoIDs: answer.photos.map(\.id), cost: answer.cost, error: nil)
        let id = try await db.saveChat(SavedChat(id: nil, title: SavedChat.title(for: turn.question),
                                                 model: "claude-opus-5-5", state: await first.state(), turns: [turn]))
        let list = try await db.chats()
        XCTAssertEqual(list.map(\.title), ["When did I last have ramen?"])
        XCTAssertEqual(list.first?.turns, 1)

        // A fresh Asker (as after relaunching the app) carries on the same conversation.
        let loaded = try await db.chat(id: id)
        let saved = try XCTUnwrap(loaded)
        XCTAssertEqual(saved.turns, [turn])
        let second = Asker(db: db)
        try await second.restore(saved.state)
        StubProtocol.responses = [Data(final.utf8)]
        StubProtocol.requests = []
        let again = try await second.ask("And before that?", client: client, model: .opus) { _ in }
        XCTAssertEqual(again.photos.map(\.id), answer.photos.prefix(1).map(\.id))  // p1 still means the same photo
        let body = try XCTUnwrap(StubProtocol.requests.first?.json)
        XCTAssertEqual(body["system"] as? String, system)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user", "assistant", "user"])
        let echoed = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(echoed.first?["signature"] as? String, "sig1")

        // Updating keeps one row; deleting removes it.
        var updated = saved
        updated.turns.append(SavedTurn(question: "And before that?", answer: again.text, photoIDs: [], cost: 0))
        updated.state = await second.state()
        try await db.saveChat(updated)
        let afterUpdate = try await db.chats()
        XCTAssertEqual(afterUpdate.map(\.turns), [2])
        try await db.deleteChat(id: id)
        let afterDelete = try await db.chats()
        XCTAssertEqual(afterDelete.count, 0)
        XCTAssertEqual(SavedChat.title(for: String(repeating: "a", count: 80)).count, 58)
    }
}

private actor Counter {
    var value = 0
    func add() { value += 1 }
}

@MainActor private final class StatusLog {
    var lines: [String] = []
}

/// Answers each request with the next canned response and records what was sent.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Sent {
        let request: URLRequest
        let body: Data
        func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }

    nonisolated(unsafe) static var responses: [Data] = []
    nonisolated(unsafe) static var requests: [Sent] = []
    nonisolated(unsafe) static var status = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        Self.requests.append(Sent(request: request, body: body))
        let data = Self.responses.isEmpty ? Data() : Self.responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

