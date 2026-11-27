import Foundation

/// The tools Claude uses to look things up in the on-device index, and how each runs.
enum AskTools {
    static let definitions: [[String: Any]] = [
        [
            "name": "search_photos",
            "description": """
                Search the photo library. Every word in `text` must appear in a photo's description, food, \
                visible text or place name; `place` matches place names only. Combine with a date range. \
                Returns the total number of matches and up to `limit` photos with a ref, time, place and \
                description. Only described photos can match `text`; any photo can match place and dates.
                """,
            "input_schema": [
                "type": "object",
                "properties": [
                    "text": ["type": "string",
                             "description": "Words to look for, e.g. \"ramen\", \"sunset beach\", \"birthday cake\"."],
                    "place": ["type": "string",
                              "description": "A city, neighborhood, landmark or country, e.g. \"Boston\", \"Iceland\"."],
                    "from": ["type": "string", "description": "First day to include, YYYY-MM-DD."],
                    "to": ["type": "string", "description": "Last day to include, YYYY-MM-DD."],
                    "food_only": ["type": "boolean", "description": "Only photos where food or drink is the subject."],
                    "oldest_first": ["type": "boolean", "description": "Chronological order instead of newest first."],
                    "limit": ["type": "integer", "description": "How many photos to return, 1 to 100. Default 30."],
                ],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "day_summary",
            "description": """
                Everything from one day in order: each stop (place and time range) with its photos' descriptions. \
                Use it for "where was I on…" and "what did I do on…".
                """,
            "input_schema": [
                "type": "object",
                "properties": ["date": ["type": "string", "description": "The day, YYYY-MM-DD."]],
                "required": ["date"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "place_visits",
            "description": """
                The days the user took photos at a place, newest first, with photo counts and times. Use it for \
                "when was I last in…" and "how often do I go to…".
                """,
            "input_schema": [
                "type": "object",
                "properties": [
                    "place": ["type": "string", "description": "Place name words, e.g. \"Harvard Square\", \"Japan\"."],
                    "from": ["type": "string", "description": "First day to include, YYYY-MM-DD."],
                    "to": ["type": "string", "description": "Last day to include, YYYY-MM-DD."],
                ],
                "required": ["place"],
                "additionalProperties": false,
            ],
        ],
    ]

    /// A short line for the UI while a tool runs.
    static func status(name: String, input: [String: Any]) -> String {
        switch name {
        case "search_photos":
            var parts: [String] = []
            if let text = input["text"] as? String { parts.append("for \u{201C}\(text)\u{201D}") }
            if let place = input["place"] as? String { parts.append("in \(place)") }
            if let from = input["from"] as? String { parts.append("from \(from)") }
            if let to = input["to"] as? String { parts.append("to \(to)") }
            return (["Searching photos"] + parts).joined(separator: " ")
        case "day_summary": return "Looking at \(input["date"] as? String ?? "a day")"
        case "place_visits": return "Finding visits to \(input["place"] as? String ?? "a place")"
        default: return "Looking"
        }
    }
}

/// Runs tools against the index and hands photos short refs ("p1", "p2"…) that Claude writes back as [[p1]].
actor ToolRunner {
    private let db: Database
    private var refs: [String: String] = [:]  // photo id -> ref
    private(set) var photosByRef: [String: DayPhoto] = [:]

    init(db: Database) {
        self.db = db
    }

    /// Picks up a saved conversation's refs. `photos` holds the ones still in the library; refs to deleted
    /// photos keep their number so new refs don't reuse it.
    init(db: Database, refs saved: [String: String], photos: [String: DayPhoto]) {
        self.db = db
        for (ref, id) in saved {
            refs[id] = ref
            if let photo = photos[id] { photosByRef[ref] = photo }
        }
    }

    /// ref -> photo id, for saving.
    var savedRefs: [String: String] {
        Dictionary(uniqueKeysWithValues: refs.map { ($0.value, $0.key) })
    }

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE yyyy-MM-dd HH:mm"
        return f
    }()

    func photo(ref: String) -> DayPhoto? { photosByRef[ref] }

    private func ref(for photo: DayPhoto) -> String {
        if let existing = refs[photo.id] { return existing }
        let ref = "p\(refs.count + 1)"
        refs[photo.id] = ref
        photosByRef[ref] = photo
        return ref
    }

    private func placeLine(_ place: PlaceName?) -> String? {
        guard let place, let title = place.title else { return nil }
        return [title, place.subtitle].compactMap { $0 }.joined(separator: ", ")
    }

    private func describe(_ f: FoundPhoto, includePlace: Bool = true) -> [String: Any] {
        var out: [String: Any] = ["ref": ref(for: f.photo)]
        if let t = f.photo.takenAt { out["when"] = Self.timeFormat.string(from: t) }
        if includePlace, let place = placeLine(f.place) { out["place"] = place }
        if f.photo.isVideo { out["video"] = true }
        if f.photo.isScreenshot { out["screenshot"] = true }
        if let v = f.caption { out["description"] = v }
        if let v = f.food?.nilIfBlank { out["food"] = v }
        if let v = f.venue { out["venue_from_signage"] = v }
        if let v = f.restaurant { out["nearest_restaurant"] = v }
        if let v = f.text?.nilIfBlank { out["text"] = String(v.prefix(200)) }
        return out
    }

    /// Runs one tool call. Bad input comes back as an error string for Claude to correct, never a throw.
    func run(name: String, input: [String: Any]) async -> (content: String, isError: Bool) {
        do {
            let result: Any
            switch name {
            case "search_photos":
                let limit = min(max(input["limit"] as? Int ?? 30, 1), 100)
                let query = PhotoQuery(described: input["text"] as? String, place: input["place"] as? String,
                                       from: try day(input["from"]), to: try day(input["to"]),
                                       foodOnly: input["food_only"] as? Bool ?? false,
                                       oldestFirst: input["oldest_first"] as? Bool ?? false)
                let found = try await db.findPhotos(query, limit: limit)
                result = ["total_matches": found.total, "shown": found.photos.count,
                          "photos": found.photos.map { describe($0) }]
            case "day_summary":
                guard let date = try day(input["date"]) else { throw ToolError("date is required") }
                result = try await daySummary(date)
            case "place_visits":
                guard let place = (input["place"] as? String)?.nilIfBlank else { throw ToolError("place is required") }
                let visits = try await db.placeVisits(place, from: try day(input["from"]), to: try day(input["to"]),
                                                      limit: 200)
                result = ["days": visits.count, "visits": visits.map { v -> [String: Any] in
                    var out: [String: Any] = ["date": v.day, "photos": v.photos, "places": v.places]
                    if let first = v.first, let last = v.last {
                        out["from"] = first.formatted(date: .omitted, time: .shortened)
                        out["to"] = last.formatted(date: .omitted, time: .shortened)
                    }
                    return out
                }]
            default:
                throw ToolError("unknown tool \(name)")
            }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            return (String(decoding: data, as: UTF8.self), false)
        } catch let error as ToolError {
            return (error.message, true)
        } catch {
            return ("The index couldn't answer: \(error)", true)
        }
    }

    private func day(_ value: Any?) throws -> String? {
        guard let text = (value as? String)?.nilIfBlank else { return nil }
        guard DayKey.date(from: text) != nil, text.count == 10 else {
            throw ToolError("Dates must be YYYY-MM-DD, got \(text)")
        }
        return text
    }

    private func daySummary(_ date: String) async throws -> [String: Any] {
        let photos = try await db.dayDetails(date)
        guard !photos.isEmpty else { return ["date": date, "photos": 0, "stops": []] }
        let places = try await db.allPlaces()
        let byID = Dictionary(photos.map { ($0.photo.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stops = Stop.group(photos.map(\.photo), places: places).map { stop -> [String: Any] in
            var out: [String: Any] = ["place": [stop.title, stop.place?.subtitle].compactMap { $0 }.joined(separator: ", "),
                                      "photo_count": stop.photos.count]
            if let start = stop.start { out["from"] = start.formatted(date: .omitted, time: .shortened) }
            if let end = stop.end { out["to"] = end.formatted(date: .omitted, time: .shortened) }
            // Described photos first, at most 12 per stop.
            let found = stop.photos.compactMap { byID[$0.id] }
            let chosen = (found.filter { $0.caption != nil } + found.filter { $0.caption == nil }).prefix(12)
            out["photos"] = chosen.sorted { ($0.photo.takenAt ?? .distantPast) < ($1.photo.takenAt ?? .distantPast) }
                .map { describe($0, includePlace: false) }
            return out
        }
        return ["date": date, "photos": photos.count, "stops": stops]
    }
}

struct ToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
