import XCTest
@testable import Rollcall

final class IndexTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func makeDB() throws -> Database {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        return try Database(url: url)
    }

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func row(_ id: String, _ iso: String, lat: Double? = nil, lon: Double? = nil, media: Int = 1,
                     screenshot: Bool = false) -> PhotoRow {
        let taken = date(iso)
        var r = PhotoRow(id: id, takenAt: taken, day: DayKey.key(for: taken), modifiedAt: taken, media: media,
                         subtypes: 0, isScreenshot: screenshot, isFavorite: false, width: 100, height: 100,
                         duration: 0)
        if let lat, let lon {
            let cell = PlaceGrid.cell(lat: lat, lon: lon)
            r.lat = lat
            r.lon = lon
            r.placeKey = cell.key
            r.placeLat = cell.lat
            r.placeLon = cell.lon
        }
        return r
    }

    func testDayKeyRoundTrip() {
        let d = date("2024-03-05T23:30:00Z")
        XCTAssertEqual(DayKey.key(for: d, calendar: utc), "2024-03-05")
        let back = DayKey.date(from: "2024-03-05", calendar: utc)!
        XCTAssertEqual(DayKey.key(for: back, calendar: utc), "2024-03-05")
        XCTAssertNil(DayKey.date(from: "nope"))
    }

    func testPlaceGridSharesNearbyPoints() {
        let a = PlaceGrid.cell(lat: 42.37350, lon: -71.11890)
        let b = PlaceGrid.cell(lat: 42.37390, lon: -71.11850)  // ~50 m away
        let far = PlaceGrid.cell(lat: 42.36010, lon: -71.05890)  // downtown Boston
        XCTAssertEqual(a.key, b.key)
        XCTAssertNotEqual(a.key, far.key)
        XCTAssertEqual(a.lat, 42.374, accuracy: 1e-9)
    }

    func testUpsertStatsAndDays() async throws {
        let db = try makeDB()
        try await db.upsert([
            row("a", "2024-05-01T13:00:00Z", lat: 42.3735, lon: -71.1189),
            row("b", "2024-05-01T15:00:00Z", lat: 42.3736, lon: -71.1188),
            row("c", "2024-05-02T12:00:00Z", media: 2),
            row("d", "2024-05-03T12:00:00Z", screenshot: true),
        ])
        let s = try await db.stats()
        XCTAssertEqual(s.photos, 3)
        XCTAssertEqual(s.videos, 1)
        XCTAssertEqual(s.screenshots, 1)
        XCTAssertEqual(s.withLocation, 2)
        XCTAssertEqual(s.places, 1)
        XCTAssertEqual(s.placesNamed, 0)
        XCTAssertEqual(s.oldest, date("2024-05-01T13:00:00Z"))

        let days = try await db.days()
        XCTAssertEqual(days.map(\.count).reduce(0, +), 4)
        XCTAssertEqual(days.first?.id, DayKey.key(for: date("2024-05-03T12:00:00Z")))  // newest first
    }

    func testUpsertUpdatesInPlaceAndDeleteRemoves() async throws {
        let db = try makeDB()
        try await db.upsert([row("a", "2024-05-01T13:00:00Z"), row("b", "2024-05-01T14:00:00Z")])
        var moved = row("a", "2024-05-01T13:00:00Z", lat: 40.7580, lon: -73.9855)
        moved.modifiedAt = date("2024-06-01T00:00:00Z")
        try await db.upsert([moved])

        let index = try await db.existingIndex()
        XCTAssertEqual(index.count, 2)
        XCTAssertEqual(index["a"], date("2024-06-01T00:00:00Z").timeIntervalSince1970)
        let withLocation = try await db.stats().withLocation
        XCTAssertEqual(withLocation, 1)

        try await db.delete(ids: ["b"])
        let remaining = try await db.existingIndex().keys.sorted()
        XCTAssertEqual(remaining, ["a"])
    }

    func testPlaceNamingQueueAndCities() async throws {
        let db = try makeDB()
        try await db.upsert([
            row("old", "2020-01-01T12:00:00Z", lat: 42.3601, lon: -71.0589),
            row("new", "2024-01-01T12:00:00Z", lat: 42.3735, lon: -71.1189),
        ])
        let queue = try await db.placesNeedingNames(limit: 10)
        XCTAssertEqual(queue.count, 2)
        let newKey = PlaceGrid.cell(lat: 42.3735, lon: -71.1189).key
        XCTAssertEqual(queue.first?.key, newKey)  // newest photos first

        try await db.saveName(newKey, PlaceName(neighborhood: "Harvard Square", city: "Cambridge", region: "MA"))
        let oldKey = queue[1].key
        try await db.markFailed(oldKey)
        try await db.markFailed(oldKey)
        try await db.markFailed(oldKey)
        let remainingQueue = try await db.placesNeedingNames(limit: 10)
        XCTAssertTrue(remainingQueue.isEmpty)  // named, or gave up after 3 tries

        let places = try await db.allPlaces()
        XCTAssertEqual(places[newKey]?.title, "Harvard Square")
        XCTAssertEqual(places[newKey]?.subtitle, "Cambridge")
        XCTAssertNil(places[oldKey]?.name)

        let days = try await db.days()
        let newDay = days.first { $0.id == DayKey.key(for: date("2024-01-01T12:00:00Z")) }
        XCTAssertEqual(newDay?.cities, ["Cambridge"])
        let stats = try await db.stats()
        XCTAssertEqual(stats.placesNamed, 1)
    }

    func testMetaRoundTrip() async throws {
        let db = try makeDB()
        let missing = try await db.meta("timezone")
        XCTAssertNil(missing)
        try await db.setMeta("timezone", "America/New_York")
        try await db.setMeta("timezone", "Europe/Paris")
        let value = try await db.meta("timezone")
        XCTAssertEqual(value, "Europe/Paris")
    }

    func testPlaceTitleSkipsCountryWideAreas() {
        let fossholl = PlaceName(name: "645", city: "Fosshóll", region: "Northeastern Region", country: "Iceland",
                                 area: "Iceland")
        XCTAssertEqual(fossholl.title, "Fosshóll")
        XCTAssertEqual(fossholl.subtitle, "Northeastern Region")
        let skogafoss = PlaceName(street: "Fimmvörðuháls Trail", city: "Hvolsvöllur", country: "Iceland",
                                  area: "Skógafoss")
        XCTAssertEqual(skogafoss.title, "Skógafoss")
        XCTAssertEqual(skogafoss.subtitle, "Hvolsvöllur")
    }

    func testStopsGroupByPlaceName() {
        func photo(_ id: String, _ minute: Int, key: String?) -> DayPhoto {
            DayPhoto(id: id, takenAt: Date(timeIntervalSince1970: Double(minute * 60)),
                     lat: key == nil ? nil : 1, lon: key == nil ? nil : 1, placeKey: key, media: 1,
                     isScreenshot: false)
        }
        let named = PlaceName(neighborhood: "Harvard Square", city: "Cambridge")
        let places = [
            "h1": Place(key: "h1", lat: 1, lon: 1, name: named),
            "h2": Place(key: "h2", lat: 1, lon: 1, name: named),  // next cell over, same name
            "b": Place(key: "b", lat: 2, lon: 2, name: PlaceName(neighborhood: "Back Bay", city: "Boston")),
        ]
        let stops = Stop.group([
            photo("1", 0, key: nil),     // no location yet: joins the first located stop
            photo("2", 5, key: "h1"),
            photo("3", 10, key: "h2"),   // same name: same stop
            photo("4", 12, key: nil),    // no location: stays in the current stop
            photo("5", 60, key: "b"),
            photo("6", 90, key: "unnamed"),
        ], places: places)

        XCTAssertEqual(stops.map(\.title), ["Harvard Square", "Back Bay", "Finding the place…"])
        XCTAssertEqual(stops.map { $0.photos.map(\.id) }, [["1", "2", "3", "4"], ["5"], ["6"]])
        XCTAssertEqual(stops[0].end, Date(timeIntervalSince1970: 12 * 60))
    }
}
