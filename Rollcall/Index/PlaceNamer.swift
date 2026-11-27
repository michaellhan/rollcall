import CoreLocation

extension PlaceName {
    init(_ p: CLPlacemark) {
        self.init(
            name: p.name, street: p.thoroughfare, neighborhood: p.subLocality, city: p.locality,
            region: p.administrativeArea, country: p.country, area: p.areasOfInterest?.first)
    }
}

/// Names places with Apple's reverse geocoder, newest photos first. Apple rate-limits each app,
/// so it goes one place at a time with a pause between, and backs off when throttled.
actor PlaceNamer {
    private let db: Database
    private let geocoder = CLGeocoder()

    init(db: Database) {
        self.db = db
    }

    /// Runs until every place has a name (or gave up after 3 tries) or the task is cancelled.
    /// Calls `onUpdate` every few names so the screen can refresh.
    func run(onUpdate: @escaping @Sendable @MainActor () -> Void) async {
        var sinceUpdate = 0
        outer: while !Task.isCancelled {
            guard let batch = try? await db.placesNeedingNames(limit: 25), !batch.isEmpty else { break }
            for place in batch {
                if Task.isCancelled { break outer }
                do {
                    let location = CLLocation(latitude: place.lat, longitude: place.lon)
                    let marks = try await geocoder.reverseGeocodeLocation(location)
                    try await db.saveName(place.key, marks.first.map { PlaceName($0) })
                    sinceUpdate += 1
                } catch let error as CLError where error.code == .geocodeFoundNoResult {
                    try? await db.saveName(place.key, nil)
                } catch let error as CLError where error.code == .network {
                    // Throttled or offline: wait a minute; the place stays unnamed and comes back.
                    await onUpdate()
                    try? await Task.sleep(for: .seconds(60))
                    continue
                } catch {
                    try? await db.markFailed(place.key)
                }
                if sinceUpdate >= 10 {
                    sinceUpdate = 0
                    await onUpdate()
                }
                try? await Task.sleep(for: .seconds(1.2))
            }
        }
        await onUpdate()
    }
}
