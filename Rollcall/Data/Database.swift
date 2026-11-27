import Foundation

/// The on-device index: one SQLite file in Application Support.
actor Database {
    private let db: SQLite

    init(url: URL) throws {
        db = try SQLite(path: url.path)
        try Self.migrate(db)
    }

    static func defaultURL() throws -> URL {
        let dir = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return dir.appendingPathComponent("rollcall.sqlite")
    }

    private static func migrate(_ db: SQLite) throws {
        if try db.userVersion() < 1 {
            try db.exec("""
                CREATE TABLE photos(
                    id TEXT PRIMARY KEY,
                    taken_at REAL,
                    day TEXT,
                    modified_at REAL,
                    lat REAL,
                    lon REAL,
                    place_key TEXT,
                    media INTEGER NOT NULL,
                    subtypes INTEGER NOT NULL DEFAULT 0,
                    is_screenshot INTEGER NOT NULL DEFAULT 0,
                    is_favorite INTEGER NOT NULL DEFAULT 0,
                    width INTEGER NOT NULL DEFAULT 0,
                    height INTEGER NOT NULL DEFAULT 0,
                    duration REAL NOT NULL DEFAULT 0
                );
                CREATE INDEX photos_day ON photos(day, taken_at);
                CREATE INDEX photos_taken ON photos(taken_at);
                CREATE INDEX photos_place ON photos(place_key);
                CREATE TABLE places(
                    key TEXT PRIMARY KEY,
                    lat REAL NOT NULL,
                    lon REAL NOT NULL,
                    name TEXT, street TEXT, neighborhood TEXT, city TEXT, region TEXT, country TEXT, area TEXT,
                    geocoded_at REAL,
                    attempts INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
                """)
            try db.setUserVersion(1)
        }
        if try db.userVersion() < 2 {
            // Descriptions. Claude fills caption..venue for camera photos; Vision fills ocr for screenshots.
            try db.exec("""
                ALTER TABLE photos ADD COLUMN caption TEXT;
                ALTER TABLE photos ADD COLUMN tags TEXT;
                ALTER TABLE photos ADD COLUMN food TEXT;
                ALTER TABLE photos ADD COLUMN is_food INTEGER;
                ALTER TABLE photos ADD COLUMN people INTEGER;
                ALTER TABLE photos ADD COLUMN setting TEXT;
                ALTER TABLE photos ADD COLUMN venue TEXT;
                ALTER TABLE photos ADD COLUMN photo_text TEXT;
                ALTER TABLE photos ADD COLUMN ocr TEXT;
                ALTER TABLE photos ADD COLUMN described_at REAL;
                ALTER TABLE photos ADD COLUMN described_by TEXT;
                ALTER TABLE photos ADD COLUMN describe_error TEXT;
                ALTER TABLE photos ADD COLUMN describe_attempts INTEGER NOT NULL DEFAULT 0;
                CREATE INDEX photos_described ON photos(described_at);
                CREATE TABLE usage(
                    model TEXT PRIMARY KEY,
                    requests INTEGER NOT NULL DEFAULT 0,
                    input_tokens INTEGER NOT NULL DEFAULT 0,
                    output_tokens INTEGER NOT NULL DEFAULT 0
                );
                """)
            try db.setUserVersion(2)
        }
    }

    // MARK: Meta

    func meta(_ key: String) throws -> String? {
        try db.query("SELECT value FROM meta WHERE key = ?", [key]) { $0.optionalText(0) }.first ?? nil
    }

    func setMeta(_ key: String, _ value: String) throws {
        try db.run("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                   [key, value])
    }

    // MARK: Indexing

    /// Every indexed photo's id and modification time (0 when unknown).
    func existingIndex() throws -> [String: Double] {
        var out: [String: Double] = [:]
        for (id, modified) in try db.query("SELECT id, COALESCE(modified_at, 0) FROM photos", [], {
            ($0.text(0), $0.double(1))
        }) {
            out[id] = modified
        }
        return out
    }

    /// Inserts or updates photo metadata. Leaves any other columns (later: captions) alone.
    func upsert(_ rows: [PhotoRow]) throws {
        try db.transaction {
            let photo = try db.prepare("""
                INSERT INTO photos(id, taken_at, day, modified_at, lat, lon, place_key, media, subtypes,
                                   is_screenshot, is_favorite, width, height, duration)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    taken_at = excluded.taken_at, day = excluded.day, modified_at = excluded.modified_at,
                    lat = excluded.lat, lon = excluded.lon, place_key = excluded.place_key,
                    media = excluded.media, subtypes = excluded.subtypes,
                    is_screenshot = excluded.is_screenshot, is_favorite = excluded.is_favorite,
                    width = excluded.width, height = excluded.height, duration = excluded.duration
                """)
            let place = try db.prepare("INSERT OR IGNORE INTO places(key, lat, lon) VALUES(?, ?, ?)")
            for r in rows {
                try photo.run([r.id, r.takenAt, r.day, r.modifiedAt, r.lat, r.lon, r.placeKey, r.media, r.subtypes,
                               r.isScreenshot, r.isFavorite, r.width, r.height, r.duration])
                if let key = r.placeKey, let lat = r.placeLat, let lon = r.placeLon {
                    try place.run([key, lat, lon])
                }
            }
        }
    }

    func delete(ids: [String]) throws {
        try db.transaction {
            let statement = try db.prepare("DELETE FROM photos WHERE id = ?")
            for id in ids { try statement.run([id]) }
        }
    }

    // MARK: Place names

    /// Places without a name yet, those with the newest photos first.
    func placesNeedingNames(limit: Int) throws -> [Place] {
        try db.query("""
            SELECT p.key, p.lat, p.lon FROM places p
            JOIN photos ph ON ph.place_key = p.key
            WHERE p.geocoded_at IS NULL AND p.attempts < 3
            GROUP BY p.key
            ORDER BY MAX(ph.taken_at) DESC
            LIMIT ?
            """, [limit]) { Place(key: $0.text(0), lat: $0.double(1), lon: $0.double(2)) }
    }

    /// Saves a geocoder answer. nil means the geocoder found nothing there; it won't be asked again.
    func saveName(_ key: String, _ name: PlaceName?) throws {
        try db.run("""
            UPDATE places SET name = ?, street = ?, neighborhood = ?, city = ?, region = ?, country = ?, area = ?,
                              geocoded_at = ?
            WHERE key = ?
            """, [name?.name, name?.street, name?.neighborhood, name?.city, name?.region, name?.country, name?.area,
                  Date(), key])
    }

    func markFailed(_ key: String) throws {
        try db.run("UPDATE places SET attempts = attempts + 1 WHERE key = ?", [key])
    }

    // MARK: Reading

    func stats() throws -> LibraryStats {
        var s = LibraryStats()
        _ = try db.query("""
            SELECT SUM(media = 1), SUM(media = 2), SUM(is_screenshot), SUM(lat IS NOT NULL),
                   COUNT(DISTINCT day), MIN(taken_at), MAX(taken_at)
            FROM photos
            """) { r in
            s.photos = r.int(0)
            s.videos = r.int(1)
            s.screenshots = r.int(2)
            s.withLocation = r.int(3)
            s.days = r.int(4)
            s.oldest = r.date(5)
            s.newest = r.date(6)
        }
        _ = try db.query("""
            SELECT COUNT(*), SUM(geocoded_at IS NOT NULL) FROM places
            WHERE key IN (SELECT place_key FROM photos)
            """) { r in
            s.places = r.int(0)
            s.placesNamed = r.int(1)
        }
        return s
    }

    /// Every day with photos, newest first, with its most-photographed cities.
    func days() throws -> [DaySummary] {
        var cities: [String: [String]] = [:]
        for (day, city) in try db.query("""
            SELECT ph.day, COALESCE(pl.city, pl.region, pl.country) AS c, COUNT(*) AS n
            FROM photos ph JOIN places pl ON pl.key = ph.place_key
            WHERE ph.day IS NOT NULL
            GROUP BY ph.day, c
            HAVING c IS NOT NULL
            ORDER BY ph.day, n DESC
            """, [], { ($0.text(0), $0.text(1)) }) {
            cities[day, default: []].append(city)
        }
        return try db.query("""
            SELECT day, COUNT(*) FROM photos WHERE day IS NOT NULL GROUP BY day ORDER BY day DESC
            """) { r -> DaySummary? in
            let key = r.text(0)
            guard let date = DayKey.date(from: key) else { return nil }
            return DaySummary(id: key, date: date, count: r.int(1), cities: Array((cities[key] ?? []).prefix(3)))
        }.compactMap { $0 }
    }

    func photos(on day: String) throws -> [DayPhoto] {
        try db.query("""
            SELECT id, taken_at, lat, lon, place_key, media, is_screenshot
            FROM photos WHERE day = ? ORDER BY taken_at
            """, [day]) { r in
            DayPhoto(id: r.text(0), takenAt: r.date(1), lat: r.optionalDouble(2), lon: r.optionalDouble(3),
                     placeKey: r.optionalText(4), media: r.int(5), isScreenshot: r.int(6) != 0)
        }
    }

    func allPlaces() throws -> [String: Place] {
        var out: [String: Place] = [:]
        for place in try db.query("""
            SELECT key, lat, lon, name, street, neighborhood, city, region, country, area, geocoded_at FROM places
            """, [], { r in
            Place(
                key: r.text(0), lat: r.double(1), lon: r.double(2),
                name: r.isNull(10) ? nil : PlaceName(
                    name: r.optionalText(3), street: r.optionalText(4), neighborhood: r.optionalText(5),
                    city: r.optionalText(6), region: r.optionalText(7), country: r.optionalText(8),
                    area: r.optionalText(9)),
                geocodedAt: r.date(10))
        }) {
            out[place.key] = place
        }
        return out
    }

    // MARK: Descriptions

    private static let placeColumns = "pl.name, pl.street, pl.neighborhood, pl.city, pl.region, pl.country, pl.area"

    private static func placeName(_ r: Row, from i: Int32) -> PlaceName? {
        guard (i..<(i + 7)).contains(where: { !r.isNull($0) }) else { return nil }
        return PlaceName(name: r.optionalText(i), street: r.optionalText(i + 1), neighborhood: r.optionalText(i + 2),
                         city: r.optionalText(i + 3), region: r.optionalText(i + 4), country: r.optionalText(i + 5),
                         area: r.optionalText(i + 6))
    }

    /// Camera photos and videos Claude hasn't described yet, newest first.
    func photosNeedingCaptions(limit: Int, excluding: Set<String> = []) throws -> [CaptionJob] {
        try db.query("""
            SELECT ph.id, ph.taken_at, ph.media, \(Self.placeColumns)
            FROM photos ph LEFT JOIN places pl ON pl.key = ph.place_key
            WHERE ph.is_screenshot = 0 AND ph.described_at IS NULL AND ph.describe_attempts < 3
            ORDER BY ph.taken_at DESC
            LIMIT ?
            """, [limit + excluding.count]) { r in
            CaptionJob(id: r.text(0), takenAt: r.date(1), isVideo: r.int(2) == 2, place: Self.placeName(r, from: 3))
        }.filter { !excluding.contains($0.id) }.prefix(limit).map { $0 }
    }

    /// Screenshots whose text hasn't been read yet, newest first.
    func screenshotsNeedingText(limit: Int) throws -> [String] {
        try db.query("""
            SELECT id FROM photos
            WHERE is_screenshot = 1 AND described_at IS NULL AND describe_attempts < 3
            ORDER BY taken_at DESC LIMIT ?
            """, [limit]) { $0.text(0) }
    }

    /// Saves Claude's description and adds the request's tokens to the running total for that model.
    func saveCaption(_ id: String, _ d: PhotoDescription, model: String, usage: TokenUsage) throws {
        try db.transaction {
            try db.run("""
                UPDATE photos SET caption = ?, tags = ?, food = ?, is_food = ?, people = ?, setting = ?, venue = ?,
                                  photo_text = ?, described_at = ?, described_by = ?, describe_error = NULL
                WHERE id = ?
                """, [d.caption, d.tags.joined(separator: ", "), d.food.joined(separator: ", "), d.isFood, d.people,
                      d.setting.nilIfBlank, d.venue.nilIfBlank, d.text.nilIfBlank, Date(), model, id])
            try addUsage(model: model, usage: usage)
        }
    }

    /// Records a photo Claude declined to describe, so it isn't sent again.
    func saveRefusal(_ id: String, model: String, usage: TokenUsage) throws {
        try db.transaction {
            try db.run("""
                UPDATE photos SET described_at = ?, described_by = ?, describe_error = 'declined' WHERE id = ?
                """, [Date(), model, id])
            try addUsage(model: model, usage: usage)
        }
    }

    func saveScreenshotText(_ id: String, _ text: String) throws {
        try db.run("""
            UPDATE photos SET ocr = ?, described_at = ?, described_by = 'vision', describe_error = NULL WHERE id = ?
            """, [text.nilIfBlank, Date(), id])
    }

    /// A photo that couldn't be loaded or described; given up on after 3 tries.
    func markDescribeFailed(_ id: String, _ error: String) throws {
        try db.run("""
            UPDATE photos SET describe_attempts = describe_attempts + 1, describe_error = ? WHERE id = ?
            """, [error, id])
    }

    private func addUsage(model: String, usage: TokenUsage) throws {
        try db.run("""
            INSERT INTO usage(model, requests, input_tokens, output_tokens) VALUES(?, 1, ?, ?)
            ON CONFLICT(model) DO UPDATE SET requests = requests + 1,
                input_tokens = input_tokens + excluded.input_tokens,
                output_tokens = output_tokens + excluded.output_tokens
            """, [model, usage.input, usage.output])
    }

    func usage() throws -> [String: ModelUsage] {
        var out: [String: ModelUsage] = [:]
        for u in try db.query("SELECT model, requests, input_tokens, output_tokens FROM usage", [], {
            ModelUsage(model: $0.text(0), requests: $0.int(1), inputTokens: $0.int(2), outputTokens: $0.int(3))
        }) {
            out[u.model] = u
        }
        return out
    }

    func captionStats() throws -> CaptionStats {
        var s = CaptionStats()
        _ = try db.query("""
            SELECT SUM(is_screenshot = 0), SUM(is_screenshot = 0 AND described_at IS NOT NULL),
                   SUM(is_screenshot = 0 AND described_at IS NULL AND describe_attempts >= 3),
                   SUM(is_screenshot = 1), SUM(is_screenshot = 1 AND described_at IS NOT NULL)
            FROM photos
            """) { r in
            s.cameraTotal = r.int(0)
            s.cameraDone = r.int(1)
            s.cameraFailed = r.int(2)
            s.screenshotTotal = r.int(3)
            s.screenshotDone = r.int(4)
        }
        return s
    }

    func description(of id: String) throws -> StoredDescription? {
        try db.query("""
            SELECT caption, tags, food, venue, photo_text, ocr, described_by, describe_error
            FROM photos WHERE id = ?
            """, [id]) { r in
            StoredDescription(caption: r.optionalText(0), tags: r.optionalText(1), food: r.optionalText(2),
                              venue: r.optionalText(3), photoText: r.optionalText(4), ocr: r.optionalText(5),
                              describedBy: r.optionalText(6), error: r.optionalText(7))
        }.first
    }

    /// The most recently described photos, to eyeball caption quality.
    func recentCaptions(limit: Int) throws -> [(DayPhoto, String)] {
        try db.query("""
            SELECT id, taken_at, lat, lon, place_key, media, is_screenshot, caption FROM photos
            WHERE caption IS NOT NULL ORDER BY described_at DESC LIMIT ?
            """, [limit]) { r in
            (DayPhoto(id: r.text(0), takenAt: r.date(1), lat: r.optionalDouble(2), lon: r.optionalDouble(3),
                      placeKey: r.optionalText(4), media: r.int(5), isScreenshot: r.int(6) != 0), r.text(7))
        }
    }

    /// Photos whose description, tags, food, text or place match every word of `query`, newest first.
    func search(_ query: String, limit: Int = 300) throws -> [DayPhoto] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        let haystack = """
            LOWER(COALESCE(ph.caption, '') || ' ' || COALESCE(ph.tags, '') || ' ' || COALESCE(ph.food, '') || ' ' ||
                  COALESCE(ph.setting, '') || ' ' || COALESCE(ph.venue, '') || ' ' || COALESCE(ph.photo_text, '') ||
                  ' ' || COALESCE(ph.ocr, '') || ' ' || COALESCE(pl.name, '') || ' ' || COALESCE(pl.street, '') ||
                  ' ' || COALESCE(pl.neighborhood, '') || ' ' || COALESCE(pl.city, '') || ' ' ||
                  COALESCE(pl.region, '') || ' ' || COALESCE(pl.country, '') || ' ' || COALESCE(pl.area, ''))
            """
        let conditions = words.map { _ in "\(haystack) LIKE ? ESCAPE '\\'" }.joined(separator: " AND ")
        let args: [Any?] = words.map { word in
            let escaped = word.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            return "%\(escaped)%"
        } + [limit]
        return try db.query("""
            SELECT ph.id, ph.taken_at, ph.lat, ph.lon, ph.place_key, ph.media, ph.is_screenshot
            FROM photos ph LEFT JOIN places pl ON pl.key = ph.place_key
            WHERE \(conditions)
            ORDER BY ph.taken_at DESC LIMIT ?
            """, args) { r in
            DayPhoto(id: r.text(0), takenAt: r.date(1), lat: r.optionalDouble(2), lon: r.optionalDouble(3),
                     placeKey: r.optionalText(4), media: r.int(5), isScreenshot: r.int(6) != 0)
        }
    }
}
