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
}
