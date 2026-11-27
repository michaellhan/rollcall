import Foundation

/// The Claude models Rollcall can describe photos with, and what they cost (USD per million tokens).
enum CaptionModel: String, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .opus: return "Claude Opus 5.5"
        case .sonnet: return "Claude Sonnet 5.5"
        case .haiku: return "Claude Haiku 5.5"
        }
    }

    var inputPrice: Double {
        switch self {
        case .opus: return 4
        case .sonnet: return 2
        case .haiku: return 0.10
        }
    }

    var outputPrice: Double {
        switch self {
        case .opus: return 20
        case .sonnet: return 10
        case .haiku: return 0.50
        }
    }

    /// Opus and Sonnet can retry a declined request on a fallback model inside the same call; Haiku can't.
    var hasServerFallback: Bool { self != .haiku }

    /// Cache reads are billed at a fraction of the input price; 5-minute cache writes at 1.25x.
    var cacheReadMultiplier: Double { self == .haiku ? 0.1 : 0.05 }

    func cost(input: Int, output: Int, cacheRead: Int = 0, cacheWrite: Int = 0) -> Double {
        (Double(input) * inputPrice + Double(cacheWrite) * inputPrice * 1.25
            + Double(cacheRead) * inputPrice * cacheReadMultiplier + Double(output) * outputPrice) / 1_000_000
    }

    static var savedChat: CaptionModel {
        get { UserDefaults.standard.string(forKey: "chatModel").flatMap(CaptionModel.init) ?? .opus }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "chatModel") }
    }

    /// Rough tokens per photo before any have been measured: a ~768 px image (~600 tokens) plus the prompt
    /// and schema in; the JSON answer plus a little thinking out.
    static let guessInputPerPhoto = 1_100
    static let guessOutputPerPhoto = 450

    static var saved: CaptionModel {
        get { UserDefaults.standard.string(forKey: "captionModel").flatMap(CaptionModel.init) ?? .haiku }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "captionModel") }
    }
}

/// A photo waiting for a description, with what we already know about it.
struct CaptionJob: Sendable, Equatable {
    var id: String
    var takenAt: Date?
    var isVideo: Bool
    var place: PlaceName?
    var rowid: Int = 0  // batch requests use "p<rowid>" as custom_id (asset ids contain "/")

    /// The date and place line sent with the image.
    var context: String {
        var parts: [String] = []
        if let takenAt {
            parts.append("Taken \(takenAt.formatted(.dateTime.weekday(.wide).month(.wide).day().year().hour().minute()))")
        }
        if let place, let title = place.title {
            parts.append("at \([title, place.subtitle].compactMap { $0 }.joined(separator: ", "))")
        }
        var line = parts.isEmpty ? "No date or place is known." : parts.joined(separator: " ") + "."
        if isVideo { line += " This is a frame from a video." }
        return line
    }
}

/// What Claude says about one photo (the structured-output schema below).
struct PhotoDescription: Codable, Sendable, Equatable {
    var caption: String
    var tags: [String]
    var isFood: Bool
    var food: [String]
    var people: Int
    var setting: String
    var venue: String
    var text: String

    enum CodingKeys: String, CodingKey {
        case caption, tags, food, people, setting, venue, text
        case isFood = "is_food"
    }

    /// JSON schema for `output_config.format`. Every object needs additionalProperties: false.
    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "caption": ["type": "string",
                        "description": "One or two plain sentences saying what the photo shows."],
            "tags": ["type": "array", "items": ["type": "string"],
                     "description": "5 to 15 lowercase search words: objects, activities, kind of place, mood."],
            "is_food": ["type": "boolean", "description": "True when food or drink is the subject."],
            "food": ["type": "array", "items": ["type": "string"],
                     "description": "Each dish or drink, specifically named. Empty when there is none."],
            "people": ["type": "integer", "description": "How many people are clearly visible."],
            "setting": ["type": "string",
                        "description": "The kind of place, e.g. restaurant, beach, home kitchen, office, trail."],
            "venue": ["type": "string",
                      "description": "A business or landmark name only if signage, a menu or packaging shows it, else empty."],
            "text": ["type": "string", "description": "Legible text worth searching for (signs, menus, labels), else empty."],
        ],
        "required": ["caption", "tags", "is_food", "food", "people", "setting", "venue", "text"],
        "additionalProperties": false,
    ]
}

struct TokenUsage: Sendable, Equatable {
    var input: Int
    var output: Int
    var cacheRead = 0
    var cacheWrite = 0

    init(input: Int, output: Int, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    /// The `usage` object of a Messages API response.
    init(json: [String: Any]?) {
        self.init(input: json?["input_tokens"] as? Int ?? 0, output: json?["output_tokens"] as? Int ?? 0,
                  cacheRead: json?["cache_read_input_tokens"] as? Int ?? 0,
                  cacheWrite: json?["cache_creation_input_tokens"] as? Int ?? 0)
    }
}

/// Running token totals under one key: "<model>" (live captions), "batch/<model>" or "chat/<model>".
struct ModelUsage: Sendable, Equatable {
    var model: String
    var requests: Int
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens = 0
    var cacheWriteTokens = 0

    var kind: String? { model.contains("/") ? String(model.split(separator: "/")[0]) : nil }
    var captionModel: CaptionModel? { CaptionModel(rawValue: String(model.split(separator: "/").last ?? "")) }

    var cost: Double {
        guard let m = captionModel else { return 0 }
        let full = m.cost(input: inputTokens, output: outputTokens, cacheRead: cacheReadTokens,
                          cacheWrite: cacheWriteTokens)
        return kind == "batch" ? full / 2 : full  // the Batches API is half price
    }

    var label: String {
        let name = captionModel?.name ?? model
        switch kind {
        case "batch": return "\(name), batch"
        case "chat": return "\(name), questions"
        default: return name
        }
    }
}

struct CaptionStats: Sendable, Equatable {
    var cameraTotal = 0
    var cameraDone = 0
    var cameraFailed = 0
    var screenshotTotal = 0
    var screenshotDone = 0
    var cameraInBatch = 0
    var foodWithLocation = 0
    var foodWithRestaurant = 0

    var cameraRemaining: Int { max(cameraTotal - cameraDone - cameraFailed - cameraInBatch, 0) }
}

struct StoredDescription: Sendable, Equatable {
    var caption: String?
    var tags: String?
    var food: String?
    var venue: String?
    var photoText: String?
    var ocr: String?
    var describedBy: String?
    var error: String?
    var restaurant: String?
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
