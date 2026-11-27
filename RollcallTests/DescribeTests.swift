import UIKit
import XCTest
@testable import Rollcall

final class DescribeTests: XCTestCase {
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

    private let ramen = PhotoDescription(
        caption: "A bowl of tonkotsu ramen with a soft egg on a wooden counter.", tags: ["ramen", "noodles", "dinner"],
        isFood: true, food: ["tonkotsu ramen", "ajitama egg"], people: 0, setting: "restaurant", venue: "Ippudo",
        text: "")

    func testCaptionQueueSkipsScreenshotsAndCarriesPlace() async throws {
        let db = try makeDB()
        try await db.upsert([
            row("old", "2023-01-01T12:00:00Z", lat: 42.3735, lon: -71.1189),
            row("video", "2024-01-01T12:00:00Z", media: 2),
            row("shot", "2024-06-01T12:00:00Z", screenshot: true),
        ])
        try await db.saveName(PlaceGrid.cell(lat: 42.3735, lon: -71.1189).key,
                              PlaceName(neighborhood: "Harvard Square", city: "Cambridge"))
        let jobs = try await db.photosNeedingCaptions(limit: 10)
        XCTAssertEqual(jobs.map(\.id), ["video", "old"])  // newest first, no screenshots
        XCTAssertTrue(jobs[0].isVideo)
        XCTAssertEqual(jobs[1].place?.title, "Harvard Square")
        XCTAssertTrue(jobs[1].context.contains("at Harvard Square, Cambridge."), jobs[1].context)
        XCTAssertTrue(jobs[0].context.contains("frame from a video"))
        let excluding = try await db.photosNeedingCaptions(limit: 10, excluding: ["video"])
        XCTAssertEqual(excluding.map(\.id), ["old"])
        let screenshots = try await db.screenshotsNeedingText(limit: 10)
        XCTAssertEqual(screenshots, ["shot"])
    }

    func testSavedCaptionsSurviveReindexAndAreSearchable() async throws {
        let db = try makeDB()
        try await db.upsert([
            row("ramen", "2024-03-01T19:00:00Z", lat: 40.7306, lon: -73.9866),
            row("beach", "2024-03-02T12:00:00Z"),
            row("shot", "2024-03-03T12:00:00Z", screenshot: true),
        ])
        try await db.saveName(PlaceGrid.cell(lat: 40.7306, lon: -73.9866).key,
                              PlaceName(neighborhood: "East Village", city: "New York"))
        try await db.saveCaption("ramen", ramen, model: CaptionModel.opus.rawValue,
                                 usage: TokenUsage(input: 1000, output: 400))
        var beach = ramen
        beach.caption = "Waves at sunset, 50% cloud cover."
        beach.food = []
        beach.tags = ["beach", "sunset", "waves"]
        beach.isFood = false
        beach.venue = ""
        try await db.saveCaption("beach", beach, model: CaptionModel.opus.rawValue,
                                 usage: TokenUsage(input: 1200, output: 500))
        try await db.saveScreenshotText("shot", "Your order: 2 tacos al pastor")

        // Re-indexing (a metadata change) must not wipe descriptions.
        try await db.upsert([row("ramen", "2024-03-01T19:00:00Z", lat: 40.7306, lon: -73.9866)])
        let stored = try await db.description(of: "ramen")
        XCTAssertEqual(stored?.caption, ramen.caption)
        XCTAssertEqual(stored?.food, "tonkotsu ramen, ajitama egg")
        XCTAssertEqual(stored?.describedBy, "claude-opus-5-5")

        let ramenHits = try await db.search("Ramen")
        XCTAssertEqual(ramenHits.map(\.id), ["ramen"])
        let byPlaceAndFood = try await db.search("egg east village")  // every word, any field
        XCTAssertEqual(byPlaceAndFood.map(\.id), ["ramen"])
        let tacos = try await db.search("tacos")
        XCTAssertEqual(tacos.map(\.id), ["shot"])  // screenshot text
        let percent = try await db.search("50%")
        XCTAssertEqual(percent.map(\.id), ["beach"])  // % is literal, not a wildcard
        let none = try await db.search("pizza ramen")
        XCTAssertTrue(none.isEmpty)
        let all = try await db.search("   ")
        XCTAssertTrue(all.isEmpty)

        let usage = try await db.usage()["claude-opus-5-5"]
        XCTAssertEqual(usage?.requests, 2)
        XCTAssertEqual(usage?.inputTokens, 2200)
        XCTAssertEqual(usage?.outputTokens, 900)
        XCTAssertEqual(usage?.cost ?? 0, (2200 * 4 + 900 * 20) / 1_000_000, accuracy: 1e-9)

        let stats = try await db.captionStats()
        XCTAssertEqual(stats, CaptionStats(cameraTotal: 2, cameraDone: 2, cameraFailed: 0, screenshotTotal: 1,
                                           screenshotDone: 1, foodWithLocation: 1))
        let recent = try await db.recentCaptions(limit: 5)
        XCTAssertEqual(recent.map(\.0.id), ["beach", "ramen"])
    }

    func testRefusalsAndRepeatedFailuresLeaveTheQueue() async throws {
        let db = try makeDB()
        try await db.upsert([row("a", "2024-01-01T12:00:00Z"), row("b", "2024-01-02T12:00:00Z")])
        try await db.saveRefusal("a", model: CaptionModel.sonnet.rawValue, usage: TokenUsage(input: 900, output: 5))
        for _ in 0..<3 { try await db.markDescribeFailed("b", "Couldn't load the photo") }
        let queue = try await db.photosNeedingCaptions(limit: 10)
        XCTAssertTrue(queue.isEmpty)
        let stats = try await db.captionStats()
        XCTAssertEqual(stats.cameraDone, 1)
        XCTAssertEqual(stats.cameraFailed, 1)
        XCTAssertEqual(stats.cameraRemaining, 0)
        let a = try await db.description(of: "a")
        XCTAssertEqual(a?.error, "declined")
        let usage = try await db.usage()
        XCTAssertEqual(usage["claude-sonnet-5-5"]?.requests, 1)
    }

    @MainActor func testCaptionerGivesUpOnPhotosItCantLoad() async throws {
        // No PhotoKit asset exists for these ids, so each fails to load; the run must still finish.
        let db = try makeDB()
        try await db.upsert([row("x", "2024-01-01T12:00:00Z"), row("y", "2024-01-02T12:00:00Z")])
        let progress = ProgressBox()
        try await Captioner(db: db).run(client: ClaudeClient(apiKey: "unused"), model: .haiku) { p in
            progress.value = p
        } onWaiting: { _ in }
        let final = progress.value
        XCTAssertEqual(final.failed, 2)
        XCTAssertEqual(final.described, 0)
        let queue = try await db.photosNeedingCaptions(limit: 10)
        XCTAssertEqual(queue.count, 2)  // tried once each this run; retried on a later run
    }

    func testRequestBodyPerModel() throws {
        let job = CaptionJob(id: "a", takenAt: nil, isVideo: false, place: nil)
        let opus = ClaudeClient(apiKey: "k").requestBody(jpeg: Data([1, 2, 3]), job: job, model: .opus)
        XCTAssertEqual(opus["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(opus["fallbacks"] as? String, "default")
        XCTAssertNil(opus["thinking"])
        let config = opus["output_config"] as? [String: Any]
        XCTAssertEqual(config?["effort"] as? String, "low")
        XCTAssertEqual((config?["format"] as? [String: Any])?["type"] as? String, "json_schema")
        let content = ((opus["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []
        XCTAssertEqual(content.first?["type"] as? String, "image")
        XCTAssertEqual((content.first?["source"] as? [String: Any])?["data"] as? String, "AQID")
        XCTAssertTrue((content.last?["text"] as? String)?.contains("No date or place is known.") ?? false)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: opus))

        let haiku = ClaudeClient(apiKey: "k").requestBody(jpeg: Data(), job: job, model: .haiku)
        XCTAssertNil(haiku["fallbacks"])  // Haiku 5.5 has no server-side fallback
        XCTAssertEqual((haiku["thinking"] as? [String: Any])?["type"] as? String, "disabled")
    }

    func testParsesAnswersRefusalsAndErrors() throws {
        let answer = """
            {"model":"claude-opus-5-5","stop_reason":"end_turn",
             "usage":{"input_tokens":1034,"output_tokens":212},
             "content":[{"type":"thinking","thinking":"","signature":"x"},
                        {"type":"text","text":"{\\"caption\\":\\"A bowl of tonkotsu ramen with a soft egg on a wooden counter.\\",\\"tags\\":[\\"ramen\\",\\"noodles\\",\\"dinner\\"],\\"is_food\\":true,\\"food\\":[\\"tonkotsu ramen\\",\\"ajitama egg\\"],\\"people\\":0,\\"setting\\":\\"restaurant\\",\\"venue\\":\\"Ippudo\\",\\"text\\":\\"\\"}"}]}
            """
        XCTAssertEqual(try ClaudeClient.parse(Data(answer.utf8), requested: .opus),
                       .described(ramen, model: "claude-opus-5-5", usage: TokenUsage(input: 1034, output: 212)))

        let refusal = #"{"stop_reason":"refusal","usage":{"input_tokens":900,"output_tokens":3},"content":[]}"#
        XCTAssertEqual(try ClaudeClient.parse(Data(refusal.utf8), requested: .sonnet),
                       .declined(model: "claude-sonnet-5-5", usage: TokenUsage(input: 900, output: 3)))

        let cutOff = #"{"stop_reason":"max_tokens","usage":{},"content":[{"type":"text","text":"{\"cap"}]}"#
        XCTAssertThrowsError(try ClaudeClient.parse(Data(cutOff.utf8), requested: .opus)) {
            XCTAssertEqual($0 as? ClaudeError, .badAnswer("ran out of tokens"))
        }

        let body = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low"}}"#.utf8)
        XCTAssertEqual(ClaudeClient.error(status: 401, body: body, retryAfter: nil), .badKey)
        XCTAssertEqual(ClaudeClient.error(status: 400, body: body, retryAfter: nil),
                       .rejected(400, "Your credit balance is too low"))
        guard case let .transient(_, retryAfter) = ClaudeClient.error(status: 429, body: body, retryAfter: 7) else {
            return XCTFail("429 should be retried")
        }
        XCTAssertEqual(retryAfter, 7)
        guard case .transient = ClaudeClient.error(status: 529, body: Data(), retryAfter: nil) else {
            return XCTFail("529 should be retried")
        }
    }

    func testSchemaIsStrict() throws {
        let schema = PhotoDescription.schema
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let properties = (schema["properties"] as? [String: Any])?.keys.sorted()
        XCTAssertEqual(properties, (schema["required"] as? [String])?.sorted())
    }

    func testModelPrices() {
        XCTAssertEqual(CaptionModel.opus.cost(input: 1_000_000, output: 1_000_000), 24)
        XCTAssertEqual(CaptionModel.sonnet.cost(input: 1_000_000, output: 1_000_000), 12)
        XCTAssertEqual(CaptionModel.haiku.cost(input: 1_000_000, output: 1_000_000), 0.6, accuracy: 1e-9)
    }

    func testReadsTextInAnImage() async throws {
        let size = CGSize(width: 1000, height: 300)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ("Table for two at 7:30" as NSString).draw(
                at: CGPoint(x: 40, y: 110),
                withAttributes: [.font: UIFont.systemFont(ofSize: 64), .foregroundColor: UIColor.black])
        }
        let text = try await TextReader.read(XCTUnwrap(image.cgImage))
        XCTAssertTrue(text.lowercased().contains("table for two"), text)
    }
}

@MainActor private final class ProgressBox {
    var value = DescribeProgress()
}
