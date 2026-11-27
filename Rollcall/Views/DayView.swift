import MapKit
import SwiftUI

/// One day: a map of where you went, then each stop in order with its photos.
struct DayView: View {
    let day: String
    @Environment(AppModel.self) private var model
    @State private var photos: [DayPhoto] = []
    @State private var loaded = false
    @State private var selected: DayPhoto?

    private var stops: [Stop] { Stop.group(photos, places: model.places) }

    var body: some View {
        let stops = stops
        List {
            if stops.contains(where: { $0.coordinate != nil }) {
                Section {
                    DayMap(stops: stops)
                        .frame(height: 260)
                        .listRowInsets(EdgeInsets())
                }
            }
            ForEach(stops) { stop in
                Section {
                    PhotoGrid(photos: stop.photos) { selected = $0 }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } header: {
                    StopHeader(stop: stop)
                }
            }
            if loaded && photos.isEmpty {
                ContentUnavailableView("No photos this day", systemImage: "photo.on.rectangle")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: day) {
            photos = (try? await model.db?.photos(on: day)) ?? []
            loaded = true
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
    }

    private var title: String {
        guard let date = DayKey.date(from: day) else { return day }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }
}

private struct StopHeader: View {
    let stop: Stop

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stop.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .textCase(nil)
            Text(details)
                .font(.caption)
                .textCase(nil)
        }
    }

    private var details: String {
        var parts: [String] = []
        if let subtitle = stop.place?.subtitle { parts.append(subtitle) }
        if let start = stop.start {
            let from = start.formatted(date: .omitted, time: .shortened)
            if let end = stop.end, end.timeIntervalSince(start) >= 60 {
                parts.append("\(from) – \(end.formatted(date: .omitted, time: .shortened))")
            } else {
                parts.append(from)
            }
        }
        parts.append(stop.photos.count == 1 ? "1 photo" : "\(stop.photos.count) photos")
        return parts.joined(separator: " · ")
    }
}

private struct DayMap: View {
    let stops: [Stop]

    var body: some View {
        let located = stops.filter { $0.coordinate != nil }
        Map(initialPosition: .automatic) {
            ForEach(Array(located.enumerated()), id: \.element.id) { index, stop in
                Marker(stop.title, monogram: Text("\(index + 1)"), coordinate: stop.coordinate!)
            }
            if located.count > 1 {
                MapPolyline(coordinates: located.compactMap(\.coordinate))
                    .stroke(.blue.opacity(0.6), lineWidth: 3)
            }
        }
    }
}

private struct PhotoGrid: View {
    let photos: [DayPhoto]
    let onSelect: (DayPhoto) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(photos) { photo in
                PhotoThumb(photo: photo)
                    .contentShape(Rectangle())
                    .onTapGesture { onSelect(photo) }
            }
        }
    }
}
