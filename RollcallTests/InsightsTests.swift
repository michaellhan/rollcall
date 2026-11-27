import XCTest
@testable import Rollcall

final class InsightsTests: XCTestCase {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_US")
        return c
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func visit(_ iso: String, photos: Int = 1) -> Venue.Visit {
        let d = date(iso)
        return Venue.Visit(day: DayKey.key(for: d, calendar: utc), photos: photos, first: d, last: d, coverID: "c-\(iso)")
    }

    /// Visits are newest first, as `Venue.group` leaves them.
    private func venue(_ name: String, _ visits: [String], kind: Venue.Kind = .landmark, city: String? = "San Francisco") -> Venue {
        let v = visits.map { visit($0) }.sorted { $0.day > $1.day }
        return Venue(id: "\(name.lowercased())|", name: name, kind: kind, category: nil, city: city, visits: v,
                     photos: v.count)
    }

    private func sighting(_ id: String, _ iso: String, title: String, city: String?, country: String) -> PlaceSighting {
        let d = date(iso)
        return PlaceSighting(photoID: id, day: DayKey.key(for: d, calendar: utc), takenAt: d,
                             place: PlaceName(neighborhood: title, city: city, country: country))
    }

    func testFavoriteFindsTheHabit() throws {
        let beach = venue("Ocean Beach", ["2016-05-01T18:20:00Z", "2017-06-04T18:40:00Z", "2017-09-10T19:00:00Z",
                                          "2018-03-25T18:30:00Z"])
        let insight = try XCTUnwrap(Insights.favorite([beach], calendar: utc))
        XCTAssertEqual(insight.headline, "Ocean Beach is your place.")
        XCTAssertTrue(insight.summary.hasPrefix("4 visits since 2016, almost always on a Sunday evening."), insight.summary)
        XCTAssertTrue(insight.story.contains("You've been four times since 2016"), insight.story)
        XCTAssertEqual(insight.stats.map(\.label), ["visits", "usual day", "usual time"])
        XCTAssertEqual(insight.stats[1].value, "Sun")
        XCTAssertEqual(insight.prints.first?.caption, "2018")
        XCTAssertEqual(insight.venueID, beach.id)
    }

    func testNoFavoriteUnderThreeVisits() {
        XCTAssertNil(Insights.favorite([venue("Tartine", ["2018-01-01T09:00:00Z", "2018-02-01T09:00:00Z"])], calendar: utc))
    }

    func testBeenAWhilePicksTheMostVisitedStalePlace() throws {
        let now = date("2026-11-27T12:00:00Z")
        let venues = [
            venue("Recent Cafe", ["2026-10-01T09:00:00Z", "2026-01-01T09:00:00Z", "2025-01-01T09:00:00Z"]),
            venue("Point Reyes", ["2011-03-12T15:00:00Z"]),
            venue("Hog Island", ["2012-03-01T13:00:00Z", "2013-03-01T13:00:00Z"]),
        ]
        let insight = try XCTUnwrap(Insights.beenAWhile(venues, now: now, calendar: utc))
        XCTAssertEqual(insight.headline, "No Hog Island since March 2013")
        XCTAssertEqual(insight.stats.last?.value, "13")
        XCTAssertEqual(insight.stats.last?.label, "years ago")

        let onlyOnce = try XCTUnwrap(Insights.beenAWhile(Array(venues.prefix(2)), now: now, calendar: utc))
        XCTAssertTrue(onlyOnce.story.hasPrefix("You were at Point Reyes once"), onlyOnce.story)
    }

    func testFirstAwayIsTheTripCountry() throws {
        let sightings = [
            sighting("a", "2009-10-09T17:00:00Z", title: "Mission", city: "San Francisco", country: "United States"),
            sighting("b", "2011-03-12T15:00:00Z", title: "Point Reyes", city: "Inverness", country: "United States"),
            sighting("c", "2012-08-08T14:52:00Z", title: "Fosshóll", city: nil, country: "Iceland"),
            sighting("d", "2012-08-08T17:55:00Z", title: "Skógafoss", city: nil, country: "Iceland"),
        ]
        let insight = try XCTUnwrap(Insights.firstAway(sightings, calendar: utc))
        XCTAssertEqual(insight.headline, "Your first photo in Iceland: Fosshóll, 2012")
        XCTAssertEqual(insight.prints.map(\.photoID), ["c", "d"])
        XCTAssertEqual(insight.day, "2012-08-08")
    }

    func testFullDayCountsStopsAndAvoidsRepeatingItself() throws {
        let sightings = [
            sighting("a", "2009-10-09T17:00:00Z", title: "Mission", city: "San Francisco", country: "United States"),
            sighting("b", "2011-03-12T15:00:00Z", title: "Point Reyes", city: "Inverness", country: "United States"),
            sighting("c", "2012-08-08T14:52:00Z", title: "Fosshóll", city: nil, country: "Iceland"),
            sighting("d", "2012-08-08T15:10:00Z", title: "Fosshóll", city: nil, country: "Iceland"),
            sighting("e", "2012-08-08T17:29:00Z", title: "Djúpivogur", city: nil, country: "Iceland"),
            sighting("f", "2012-08-08T17:55:00Z", title: "Skógafoss", city: nil, country: "Iceland"),
        ]
        let full = try XCTUnwrap(Insights.fullDay(sightings, calendar: utc))
        XCTAssertEqual(full.headline, "Your fullest day: a Wednesday in Iceland.")
        XCTAssertTrue(full.story.contains("three stops: Fosshóll, Djúpivogur and Skógafoss"), full.story)
        XCTAssertEqual(full.stats.map(\.value), ["3", "4", "3h"])

        // The Iceland first would show the same day's photos again, so the oldest photo takes its place.
        // "It's been a while" skips Mission, which the oldest-photo card already shows.
        let venues = [venue("Mission", ["2009-10-09T17:00:00Z"]), venue("Point Reyes", ["2011-03-12T15:00:00Z"])]
        let all = Insights.build(venues: venues, sightings: sightings, now: date("2026-11-27T12:00:00Z"), calendar: utc)
        XCTAssertEqual(all.map(\.kind), [.fullDay, .first, .beenAWhile])
        XCTAssertEqual(all[1].headline, "Your oldest photo: Mission, 2009")
        XCTAssertEqual(all[2].headline, "No Point Reyes since March 2011")
    }

    func testCitiesRankByDays() {
        let sightings = [
            sighting("a", "2018-01-01T10:00:00Z", title: "Mission", city: "San Francisco", country: "United States"),
            sighting("b", "2018-01-02T10:00:00Z", title: "Mission", city: "San Francisco", country: "United States"),
            sighting("c", "2012-08-08T10:00:00Z", title: "Centre", city: "Akureyri", country: "Iceland"),
            sighting("d", "2012-08-08T11:00:00Z", title: "Centre", city: "Akureyri", country: "Iceland"),
            sighting("e", "2012-08-08T12:00:00Z", title: "Centre", city: "Akureyri", country: "Iceland"),
        ]
        let cities = Insights.cities(sightings)
        XCTAssertEqual(cities.map(\.name), ["San Francisco", "Akureyri"])
        XCTAssertEqual(cities[0].days, 2)
        XCTAssertEqual(cities[0].coverID, "b")
        XCTAssertEqual(cities[1].photos, 3)
    }
}
