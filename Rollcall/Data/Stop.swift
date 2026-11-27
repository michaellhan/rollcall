import CoreLocation
import Foundation

/// A run of consecutive photos in one place during a day.
struct Stop: Identifiable {
    var id: Int
    var label: String?  // place title, or its grid key until it has a name
    var place: Place?
    var start: Date?
    var end: Date?
    var photos: [DayPhoto]
    var coordinate: CLLocationCoordinate2D?

    var title: String {
        if let title = place?.title { return title }
        return coordinate == nil ? "No location" : "Finding the place…"
    }

    /// Groups a day's photos (sorted by time) into stops. Neighboring grid cells with the same name merge,
    /// and photos without a location stay with the stop they were taken during.
    static func group(_ photos: [DayPhoto], places: [String: Place]) -> [Stop] {
        var stops: [Stop] = []
        for photo in photos {
            let place = photo.placeKey.flatMap { places[$0] }
            let label = photo.placeKey.map { place?.title ?? $0 }
            if var last = stops.last, label == nil || last.label == nil || label == last.label {
                last.photos.append(photo)
                if last.label == nil, let label {
                    last.label = label
                    last.place = place
                    last.coordinate = photo.coordinate
                }
                last.end = photo.takenAt ?? last.end
                stops[stops.count - 1] = last
            } else {
                stops.append(Stop(
                    id: stops.count, label: label, place: place, start: photo.takenAt, end: photo.takenAt,
                    photos: [photo], coordinate: photo.coordinate))
            }
        }
        return stops
    }
}
