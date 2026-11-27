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
        if try db.userVersion() < 3 {
            // Nearest restaurant for food photos (MapKit), overnight batches, and cache-token accounting.
            try db.exec("""
                ALTER TABLE photos ADD COLUMN restaurant TEXT;
                ALTER TABLE photos ADD COLUMN restaurant_category TEXT;
                ALTER TABLE photos ADD COLUMN restaurant_checked_at REAL;
                ALTER TABLE photos ADD COLUMN batch_id TEXT;
                CREATE INDEX photos_batch ON photos(batch_id);
                CREATE TABLE nearby(
                    key TEXT PRIMARY KEY,
                    name TEXT,
                    category TEXT,
                    checked_at REAL NOT NULL
                );
                CREATE TABLE batches(
                    id TEXT PRIMARY KEY,
                    model TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    count INTEGER NOT NULL,
                    status TEXT NOT NULL,
                    collected_at REAL
                );
                ALTER TABLE usage ADD COLUMN cache_read_tokens INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE usage ADD COLUMN cache_write_tokens INTEGER NOT NULL DEFAULT 0;
                """)
            try db.setUserVersion(3)
        }
        if try db.userVersion() < 4 {
            try db.exec("""
                CREATE TABLE chats(
                    id INTEGER PRIMARY KEY,
                    title TEXT NOT NULL,
                    model TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    system TEXT,
                    messages TEXT NOT NULL,
                    refs TEXT NOT NULL,
                    turns TEXT NOT NULL
                );
                CREATE INDEX chats_updated ON chats(updated_at);
                """)
            try db.setUserVersion(4)
        }
        if try db.userVersion() < 5 {
            // Stories Claude wrote about a day. `body` keeps the [[p3]] refs; `refs` maps each to a photo id.
            try db.exec("""
                CREATE TABLE stories(
                    id TEXT PRIMARY KEY,
                    day TEXT NOT NULL,
                    title TEXT NOT NULL,
                    body TEXT NOT NULL,
                    refs TEXT NOT NULL,
                    model TEXT NOT NULL,
                    created_at REAL NOT NULL
                );
                """)
            try db.setUserVersion(5)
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
            SELECT ph.id, ph.taken_at, ph.media, \(Self.placeColumns), ph.rowid
            FROM photos ph LEFT JOIN places pl ON pl.key = ph.place_key
            WHERE ph.is_screenshot = 0 AND ph.described_at IS NULL AND ph.describe_attempts < 3
                  AND ph.batch_id IS NULL
            ORDER BY ph.taken_at DESC
            LIMIT ?
            """, [limit + excluding.count]) { r in
            CaptionJob(id: r.text(0), takenAt: r.date(1), isVideo: r.int(2) == 2, place: Self.placeName(r, from: 3),
                       rowid: r.int(10))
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
    func saveCaption(_ id: String, _ d: PhotoDescription, model: String, usage: TokenUsage,
                     usageKey: String? = nil) throws {
        try db.transaction {
            try db.run("""
                UPDATE photos SET caption = ?, tags = ?, food = ?, is_food = ?, people = ?, setting = ?, venue = ?,
                                  photo_text = ?, described_at = ?, described_by = ?, describe_error = NULL,
                                  batch_id = NULL
                WHERE id = ?
                """, [d.caption, d.tags.joined(separator: ", "), d.food.joined(separator: ", "), d.isFood, d.people,
                      d.setting.nilIfBlank, d.venue.nilIfBlank, d.text.nilIfBlank, Date(), model, id])
            try addUsage(key: usageKey ?? model, usage: usage)
        }
    }

    /// Records a photo Claude declined to describe, so it isn't sent again.
    func saveRefusal(_ id: String, model: String, usage: TokenUsage, usageKey: String? = nil) throws {
        try db.transaction {
            try db.run("""
                UPDATE photos SET described_at = ?, described_by = ?, describe_error = 'declined', batch_id = NULL
                WHERE id = ?
                """, [Date(), model, id])
            try addUsage(key: usageKey ?? model, usage: usage)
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
            UPDATE photos SET describe_attempts = describe_attempts + 1, describe_error = ?, batch_id = NULL
            WHERE id = ?
            """, [error, id])
    }

    /// Adds one request's tokens under `key`: a model id for live captions, "batch/<model>" or "chat/<model>".
    func addUsage(key: String, usage: TokenUsage) throws {
        try db.run("""
            INSERT INTO usage(model, requests, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens)
            VALUES(?, 1, ?, ?, ?, ?)
            ON CONFLICT(model) DO UPDATE SET requests = requests + 1,
                input_tokens = input_tokens + excluded.input_tokens,
                output_tokens = output_tokens + excluded.output_tokens,
                cache_read_tokens = cache_read_tokens + excluded.cache_read_tokens,
                cache_write_tokens = cache_write_tokens + excluded.cache_write_tokens
            """, [key, usage.input, usage.output, usage.cacheRead, usage.cacheWrite])
    }

    func usage() throws -> [String: ModelUsage] {
        var out: [String: ModelUsage] = [:]
        for u in try db.query("""
            SELECT model, requests, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens FROM usage
            """, [], {
            ModelUsage(model: $0.text(0), requests: $0.int(1), inputTokens: $0.int(2), outputTokens: $0.int(3),
                       cacheReadTokens: $0.int(4), cacheWriteTokens: $0.int(5))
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
                   SUM(is_screenshot = 1), SUM(is_screenshot = 1 AND described_at IS NOT NULL),
                   SUM(is_screenshot = 0 AND described_at IS NULL AND batch_id IS NOT NULL),
                   SUM(is_food = 1 AND lat IS NOT NULL), SUM(restaurant IS NOT NULL)
            FROM photos
            """) { r in
            s.cameraInBatch = r.int(5)
            s.foodWithLocation = r.int(6)
            s.foodWithRestaurant = r.int(7)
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
            SELECT caption, tags, food, venue, photo_text, ocr, described_by, describe_error, restaurant
            FROM photos WHERE id = ?
            """, [id]) { r in
            StoredDescription(caption: r.optionalText(0), tags: r.optionalText(1), food: r.optionalText(2),
                              venue: r.optionalText(3), photoText: r.optionalText(4), ocr: r.optionalText(5),
                              describedBy: r.optionalText(6), error: r.optionalText(7), restaurant: r.optionalText(8))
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

    private static let describedText = """
        COALESCE(ph.caption, '') || ' ' || COALESCE(ph.tags, '') || ' ' || COALESCE(ph.food, '') || ' ' ||
        COALESCE(ph.setting, '') || ' ' || COALESCE(ph.venue, '') || ' ' || COALESCE(ph.restaurant, '') || ' ' ||
        COALESCE(ph.photo_text, '') || ' ' || COALESCE(ph.ocr, '')
        """
    private static let placeText = """
        COALESCE(pl.name, '') || ' ' || COALESCE(pl.street, '') || ' ' || COALESCE(pl.neighborhood, '') || ' ' ||
        COALESCE(pl.city, '') || ' ' || COALESCE(pl.region, '') || ' ' || COALESCE(pl.country, '') || ' ' ||
        COALESCE(pl.area, '')
        """

    /// SQL and arguments requiring every word to appear (case-insensitively) in `field`.
    private static func allWords(_ text: String?, in field: String) -> (sql: [String], args: [Any?]) {
        let words = (text ?? "").lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return (words.map { _ in "LOWER(\(field)) LIKE ? ESCAPE '\\'" }, words.map { word in
            let escaped = word.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            return "%\(escaped)%"
        })
    }

    /// Photos whose description, tags, food, text or place match every word of `query`, newest first.
    func search(_ query: String, limit: Int = 300) throws -> [DayPhoto] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return try findPhotos(PhotoQuery(anywhere: query), limit: limit).photos.map(\.photo)
    }

    /// The search behind both the search bar and Claude's search tool. Returns the total match count too.
    func findPhotos(_ q: PhotoQuery, limit: Int) throws -> (total: Int, photos: [FoundPhoto]) {
        var conditions: [String] = []
        var args: [Any?] = []
        for (text, field) in [(q.anywhere, "\(Self.describedText) || ' ' || \(Self.placeText)"),
                              (q.described, Self.describedText), (q.place, Self.placeText)] {
            let w = Self.allWords(text, in: field)
            conditions += w.sql
            args += w.args
        }
        if let from = q.from { conditions.append("ph.day >= ?"); args.append(from) }
        if let to = q.to { conditions.append("ph.day <= ?"); args.append(to) }
        if q.foodOnly { conditions.append("ph.is_food = 1") }
        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let from = "FROM photos ph LEFT JOIN places pl ON pl.key = ph.place_key \(whereSQL)"
        let total = try db.query("SELECT COUNT(*) \(from)", args) { $0.int(0) }.first ?? 0
        let photos = try db.query("""
            SELECT \(Self.foundColumns) \(from)
            ORDER BY ph.taken_at \(q.oldestFirst ? "ASC" : "DESC") LIMIT ?
            """, args + [limit], Self.foundPhoto)
        return (total, photos)
    }

    private static let foundColumns = """
        ph.id, ph.taken_at, ph.lat, ph.lon, ph.place_key, ph.media, ph.is_screenshot, ph.caption, ph.food,
        ph.venue, ph.restaurant, COALESCE(ph.ocr, ph.photo_text), \(placeColumns)
        """

    private static func foundPhoto(_ r: Row) -> FoundPhoto {
        FoundPhoto(
            photo: DayPhoto(id: r.text(0), takenAt: r.date(1), lat: r.optionalDouble(2), lon: r.optionalDouble(3),
                            placeKey: r.optionalText(4), media: r.int(5), isScreenshot: r.int(6) != 0),
            caption: r.optionalText(7), food: r.optionalText(8), venue: r.optionalText(9),
            restaurant: r.optionalText(10), text: r.optionalText(11), place: placeName(r, from: 12))
    }

    /// Every photo on a day with its description, in time order.
    func dayDetails(_ day: String) throws -> [FoundPhoto] {
        try db.query("""
            SELECT \(Self.foundColumns) FROM photos ph LEFT JOIN places pl ON pl.key = ph.place_key
            WHERE ph.day = ? ORDER BY ph.taken_at
            """, [day], Self.foundPhoto)
    }

    /// Days with photos at places matching every word of `place`, newest first.
    func placeVisits(_ place: String, from: String?, to: String?, limit: Int) throws -> [PlaceVisit] {
        let w = Self.allWords(place, in: Self.placeText)
        guard !w.sql.isEmpty else { return [] }
        var conditions = w.sql
        var args = w.args
        if let from { conditions.append("ph.day >= ?"); args.append(from) }
        if let to { conditions.append("ph.day <= ?"); args.append(to) }
        return try db.query("""
            SELECT ph.day, COUNT(*), MIN(ph.taken_at), MAX(ph.taken_at),
                   GROUP_CONCAT(DISTINCT COALESCE(pl.area, pl.neighborhood, pl.street, pl.city))
            FROM photos ph JOIN places pl ON pl.key = ph.place_key
            WHERE \(conditions.joined(separator: " AND ")) AND ph.day IS NOT NULL
            GROUP BY ph.day ORDER BY ph.day DESC LIMIT ?
            """, args + [limit]) { r in
            PlaceVisit(day: r.text(0), photos: r.int(1), first: r.date(2), last: r.date(3),
                       places: r.optionalText(4)?.split(separator: ",").map(String.init) ?? [])
        }
    }

    func photos(ids: [String]) throws -> [String: DayPhoto] {
        var out: [String: DayPhoto] = [:]
        for id in ids {
            for p in try db.query("""
                SELECT id, taken_at, lat, lon, place_key, media, is_screenshot FROM photos WHERE id = ?
                """, [id], { r in
                DayPhoto(id: r.text(0), takenAt: r.date(1), lat: r.optionalDouble(2), lon: r.optionalDouble(3),
                         placeKey: r.optionalText(4), media: r.int(5), isScreenshot: r.int(6) != 0)
            }) { out[p.id] = p }
        }
        return out
    }

    // MARK: Restaurants

    /// Food photos with a location whose nearest restaurant hasn't been looked up. Skips food Claude placed at home.
    func foodPhotosNeedingRestaurant(limit: Int) throws -> [(id: String, lat: Double, lon: Double)] {
        try db.query("""
            SELECT id, lat, lon FROM photos
            WHERE is_food = 1 AND lat IS NOT NULL AND restaurant_checked_at IS NULL
                  AND LOWER(COALESCE(setting, '')) NOT LIKE '%home%'
            ORDER BY taken_at DESC LIMIT ?
            """, [limit]) { ($0.text(0), $0.double(1), $0.double(2)) }
    }

    /// A cached lookup for a ~10 m cell: nil if never looked up; .some(nil) if nothing food-related is near.
    func nearby(_ key: String) throws -> NearbyPlace?? {
        try db.query("SELECT name, category FROM nearby WHERE key = ?", [key]) { r -> NearbyPlace? in
            r.isNull(0) ? nil : NearbyPlace(name: r.text(0), category: r.optionalText(1))
        }.first
    }

    func saveNearby(_ key: String, _ place: NearbyPlace?) throws {
        try db.run("""
            INSERT INTO nearby(key, name, category, checked_at) VALUES(?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET name = excluded.name, category = excluded.category,
                                           checked_at = excluded.checked_at
            """, [key, place?.name, place?.category, Date()])
    }

    func setRestaurant(_ id: String, _ place: NearbyPlace?) throws {
        try db.run("""
            UPDATE photos SET restaurant = ?, restaurant_category = ?, restaurant_checked_at = ? WHERE id = ?
            """, [place?.name, place?.category, Date(), id])
    }

    // MARK: Batches

    /// Records a submitted batch and takes its photos out of the live queue until it's collected.
    func saveBatch(id: String, model: String, photoIDs: [String]) throws {
        try db.transaction {
            try db.run("""
                INSERT INTO batches(id, model, created_at, count, status) VALUES(?, ?, ?, ?, 'Waiting')
                """, [id, model, Date(), photoIDs.count])
            let statement = try db.prepare("UPDATE photos SET batch_id = ? WHERE id = ?")
            for photo in photoIDs { try statement.run([id, photo]) }
        }
    }

    func openBatches() throws -> [BatchInfo] {
        try db.query("""
            SELECT id, model, created_at, count, status FROM batches WHERE collected_at IS NULL ORDER BY created_at
            """) { r in
            BatchInfo(id: r.text(0), model: r.text(1), createdAt: r.date(2) ?? Date(), count: r.int(3),
                      status: r.text(4))
        }
    }

    func setBatchStatus(_ id: String, _ status: String) throws {
        try db.run("UPDATE batches SET status = ? WHERE id = ?", [status, id])
    }

    func photoID(rowid: Int, batch: String) throws -> String? {
        try db.query("SELECT id FROM photos WHERE rowid = ? AND batch_id = ?", [rowid, batch]) { $0.text(0) }.first
    }

    /// Marks a batch collected and puts any of its photos without a result back in the queue.
    func finishBatch(_ id: String) throws {
        try db.transaction {
            try db.run("UPDATE photos SET batch_id = NULL WHERE batch_id = ?", [id])
            try db.run("UPDATE batches SET collected_at = ?, status = 'Collected' WHERE id = ?", [Date(), id])
        }
    }

    // MARK: Chats

    /// Inserts the chat, or updates it when it has an id. Returns its id.
    @discardableResult
    func saveChat(_ chat: SavedChat) throws -> Int64 {
        let messages = String(decoding: chat.state.messages, as: UTF8.self)
        let refs = String(decoding: try JSONEncoder().encode(chat.state.refs), as: UTF8.self)
        let turns = String(decoding: try JSONEncoder().encode(chat.turns), as: UTF8.self)
        let now = Date()
        if let id = chat.id {
            try db.run("""
                UPDATE chats SET title = ?, model = ?, updated_at = ?, system = ?, messages = ?, refs = ?, turns = ?
                WHERE id = ?
                """, [chat.title, chat.model, now, chat.state.system, messages, refs, turns, id])
            return id
        }
        return try db.query("""
            INSERT INTO chats(title, model, created_at, updated_at, system, messages, refs, turns)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?) RETURNING id
            """, [chat.title, chat.model, now, now, chat.state.system, messages, refs, turns]) {
            Int64($0.int(0))
        }.first ?? 0
    }

    /// Saved chats, newest first.
    func chats(limit: Int = 200) throws -> [ChatSummary] {
        try db.query("""
            SELECT id, title, updated_at, json_array_length(turns) FROM chats ORDER BY updated_at DESC LIMIT ?
            """, [limit]) { r in
            ChatSummary(id: Int64(r.int(0)), title: r.text(1), updatedAt: r.date(2) ?? Date(), turns: r.int(3))
        }
    }

    func chat(id: Int64) throws -> SavedChat? {
        try db.query("SELECT id, title, model, system, messages, refs, turns FROM chats WHERE id = ?", [id]) { r in
            let refs = (try? JSONDecoder().decode([String: String].self, from: Data(r.text(5).utf8))) ?? [:]
            let turns = (try? JSONDecoder().decode([SavedTurn].self, from: Data(r.text(6).utf8))) ?? []
            return SavedChat(id: Int64(r.int(0)), title: r.text(1), model: r.text(2),
                             state: AskerState(system: r.optionalText(3), messages: Data(r.text(4).utf8), refs: refs),
                             turns: turns)
        }.first
    }

    func deleteChat(id: Int64) throws {
        try db.run("DELETE FROM chats WHERE id = ?", [id])
    }

    // MARK: Stories

    func saveStory(_ story: Story) throws {
        let refs = String(decoding: try JSONEncoder().encode(story.refs), as: UTF8.self)
        try db.run("""
            INSERT OR REPLACE INTO stories(id, day, title, body, refs, model, created_at) VALUES(?, ?, ?, ?, ?, ?, ?)
            """, [story.id, story.day, story.title, story.body, refs, story.model, story.createdAt])
    }

    /// Every story, newest day first.
    func stories() throws -> [Story] {
        try db.query("SELECT id, day, title, body, refs, model, created_at FROM stories ORDER BY day DESC", [],
                     Self.story)
    }

    func story(id: String) throws -> Story? {
        try db.query("SELECT id, day, title, body, refs, model, created_at FROM stories WHERE id = ?", [id],
                     Self.story).first
    }

    func deleteStory(id: String) throws {
        try db.run("DELETE FROM stories WHERE id = ?", [id])
    }

    private static func story(_ r: Row) -> Story {
        Story(id: r.text(0), day: r.text(1), title: r.text(2), body: r.text(3),
              refs: (try? JSONDecoder().decode([String: String].self, from: Data(r.text(4).utf8))) ?? [:],
              model: r.text(5), createdAt: r.date(6) ?? Date())
    }

    // MARK: Places by name

    /// Named places the user has been: restaurants and venues Claude read from signs and menus, the nearest
    /// restaurant to food photos, and landmarks from the geocoder. Grouped by name and city, most visited first.
    /// Every dated, located, named photo (not screenshots), oldest first: the raw material for insights.
    func placeSightings() throws -> [PlaceSighting] {
        try db.query("""
            SELECT ph.id, ph.day, ph.taken_at, \(Self.placeColumns)
            FROM photos ph JOIN places pl ON pl.key = ph.place_key
            WHERE ph.day IS NOT NULL AND ph.is_screenshot = 0 AND pl.geocoded_at IS NOT NULL
            ORDER BY ph.taken_at
            """) { r in
            PlaceSighting(photoID: r.text(0), day: r.text(1), takenAt: r.date(2), place: Self.placeName(r, from: 3))
        }
    }

    func venues() throws -> [Venue] {
        let rows = try db.query("""
            SELECT ph.id, ph.day, ph.taken_at, ph.venue, ph.restaurant, ph.restaurant_category, ph.is_food,
                   ph.is_screenshot, \(Self.placeColumns)
            FROM photos ph LEFT JOIN places pl ON pl.key = ph.place_key
            WHERE ph.day IS NOT NULL AND ph.is_screenshot = 0
              AND (ph.venue IS NOT NULL OR ph.restaurant IS NOT NULL OR pl.area IS NOT NULL)
            ORDER BY ph.taken_at
            """) { r in
            (id: r.text(0), day: r.text(1), takenAt: r.date(2), venue: r.optionalText(3), restaurant: r.optionalText(4),
             category: r.optionalText(5), isFood: r.int(6) != 0, place: Self.placeName(r, from: 8))
        }
        return Venue.group(rows.compactMap { row in
            let city = row.place?.city ?? row.place?.region ?? row.place?.country
            if let venue = row.venue?.nilIfBlank {
                return Venue.Sighting(photoID: row.id, day: row.day, takenAt: row.takenAt, name: venue,
                                      kind: row.isFood ? .food : .venue, city: city)
            }
            if row.isFood, let restaurant = row.restaurant?.nilIfBlank {
                return Venue.Sighting(photoID: row.id, day: row.day, takenAt: row.takenAt, name: restaurant,
                                      kind: .food, city: city, category: row.category)
            }
            if let landmark = row.place?.landmark {
                return Venue.Sighting(photoID: row.id, day: row.day, takenAt: row.takenAt, name: landmark,
                                      kind: .landmark, city: city)
            }
            return nil
        })
    }
}
