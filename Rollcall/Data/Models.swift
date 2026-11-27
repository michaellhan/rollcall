import CoreLocation
import Foundation

/// One photo or video's metadata, as the indexer writes it.
struct PhotoRow: Sendable {
    var id: String  // PHAsset.localIdentifier
    var takenAt: Date?
    var day: String?  // DayKey in the device's time zone
    var modifiedAt: Date?
    var lat: Double?
    var lon: Double?
    var placeKey: String?
    var placeLat: Double?
    var placeLon: Double?
    var media: Int  // PHAssetMediaType raw value: 1 image, 2 video
    var subtypes: Int
    var isScreenshot: Bool
    var isFavorite: Bool
    var width: Int
    var height: Int
    var duration: Double
}

/// A photo as the day screen needs it.
struct DayPhoto: Sendable, Identifiable, Hashable {
    var id: String
    var takenAt: Date?
    var lat: Double?
    var lon: Double?
    var placeKey: String?
    var media: Int
    var isScreenshot: Bool

    var isVideo: Bool { media == 2 }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

/// What the reverse geocoder said about a place.
struct PlaceName: Sendable, Hashable {
    var name: String?
    var street: String?
    var neighborhood: String?
    var city: String?
    var region: String?
    var country: String?
    var area: String?  // first area of interest, e.g. "Harvard Yard"

    /// The geocoder sometimes lists a whole country or region as an "area of interest"; skip those.
    var landmark: String? {
        guard let area, area != country, area != region, area != city else { return nil }
        return area
    }

    var title: String? { landmark ?? neighborhood ?? street ?? city ?? region ?? country ?? name }

    var subtitle: String? {
        let title = title
        return [city, region, country].compactMap { $0 }.first { $0 != title }
    }
}

/// A grid cell (about 200 m) that photos were taken in. Named once, shared by every photo in it.
struct Place: Sendable, Hashable {
    var key: String
    var lat: Double
    var lon: Double
    var name: PlaceName?
    var geocodedAt: Date?

    var title: String? { name?.title }
    var subtitle: String? { name?.subtitle }
}

struct DaySummary: Sendable, Identifiable, Hashable {
    var id: String  // DayKey
    var date: Date
    var count: Int
    var cities: [String]
}

struct LibraryStats: Sendable, Equatable {
    var photos = 0
    var videos = 0
    var screenshots = 0
    var withLocation = 0
    var days = 0
    var places = 0
    var placesNamed = 0
    var oldest: Date?
    var newest: Date?
}

/// "yyyy-MM-dd" keys for calendar days.
enum DayKey {
    static func key(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(from key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// Snaps coordinates to a grid so nearby photos share one place (and one geocoder call).
enum PlaceGrid {
    static let cell = 0.002  // degrees: about 220 m north-south

    static func cell(lat: Double, lon: Double) -> (key: String, lat: Double, lon: Double) {
        let la = (lat / cell).rounded() * cell
        let lo = (lon / cell).rounded() * cell
        return (String(format: "%.3f,%.3f", la, lo), la, lo)
    }
}

/// What to look for in the index. Words must all appear; nil fields don't filter.
struct PhotoQuery: Sendable, Equatable {
    var anywhere: String?   // description, food, text or place
    var described: String?  // description, food and text only
    var place: String?      // place names only
    var from: String?       // DayKey, inclusive
    var to: String?
    var foodOnly = false
    var oldestFirst = false
}

/// A photo with its description, as search and Claude's tools see it.
struct FoundPhoto: Sendable, Equatable {
    var photo: DayPhoto
    var caption: String?
    var food: String?
    var venue: String?
    var restaurant: String?
    var text: String?
    var place: PlaceName?
}

struct PlaceVisit: Sendable, Equatable {
    var day: String
    var photos: Int
    var first: Date?
    var last: Date?
    var places: [String]
}
