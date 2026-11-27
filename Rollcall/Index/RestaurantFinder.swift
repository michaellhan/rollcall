import CoreLocation
import MapKit

/// A food place near where a photo was taken.
struct NearbyPlace: Sendable, Equatable {
    var name: String
    var category: String?
}

/// Looks up the nearest restaurant, cafe or bar to each food photo with Apple Maps (free, on the phone).
/// It's a guess: GPS drifts indoors and a photo can be taken next door, so the app labels it "near".
actor RestaurantFinder {
    typealias Lookup = @Sendable (CLLocationCoordinate2D) async throws -> NearbyPlace?

    private let db: Database
    private let lookup: Lookup
    private let pause: Duration

    init(db: Database, pause: Duration = .seconds(1.2), lookup: @escaping Lookup = RestaurantFinder.mapKitLookup) {
        self.db = db
        self.pause = pause
        self.lookup = lookup
    }

    /// Photos within ~10 m share one lookup (a meal is usually several photos from one seat).
    static func cellKey(lat: Double, lon: Double) -> String {
        String(format: "%.4f,%.4f", lat, lon)
    }

    func run(onUpdate: @escaping @Sendable @MainActor () -> Void) async {
        var sinceUpdate = 0
        while !Task.isCancelled {
            guard let photos = try? await db.foodPhotosNeedingRestaurant(limit: 25), !photos.isEmpty else { break }
            for photo in photos {
                if Task.isCancelled { break }
                let key = Self.cellKey(lat: photo.lat, lon: photo.lon)
                let place: NearbyPlace?
                if let cached = try? await db.nearby(key) {
                    place = cached
                } else {
                    do {
                        place = try await lookup(CLLocationCoordinate2D(latitude: photo.lat, longitude: photo.lon))
                        try? await db.saveNearby(key, place)
                        try? await Task.sleep(for: pause)  // Apple throttles MapKit searches
                    } catch {
                        await onUpdate()
                        return  // offline or throttled: try again next launch
                    }
                }
                try? await db.setRestaurant(photo.id, place)
                sinceUpdate += 1
                if sinceUpdate >= 10 {
                    sinceUpdate = 0
                    await onUpdate()
                }
            }
        }
        await onUpdate()
    }

    static let foodCategories: [MKPointOfInterestCategory] = [
        .restaurant, .cafe, .bakery, .brewery, .winery, .nightlife, .foodMarket,
    ]

    /// The nearest food place within 60 m, from Apple Maps.
    static let mapKitLookup: Lookup = { coordinate in
        let request = MKLocalPointsOfInterestRequest(center: coordinate, radius: 60)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: foodCategories)
        let response: MKLocalSearch.Response
        do {
            response = try await MKLocalSearch(request: request).start()
        } catch let error as MKError where error.code == .placemarkNotFound {
            return nil
        }
        let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let nearest = response.mapItems.min {
            here.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude,
                                           longitude: $0.placemark.coordinate.longitude))
                < here.distance(from: CLLocation(latitude: $1.placemark.coordinate.latitude,
                                                 longitude: $1.placemark.coordinate.longitude))
        }
        guard let nearest, let name = nearest.name else { return nil }
        let category = nearest.pointOfInterestCategory?.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
        return NearbyPlace(name: name, category: category)
    }
}
