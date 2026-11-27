import MapKit
import SwiftUI

/// One day as a journal page: the route on a map, then each stop by name and time with Claude's note and the
/// photos as prints.
struct DayView: View {
    let day: String
    @Environment(AppModel.self) private var model
    @State private var details: [FoundPhoto] = []
    @State private var loaded = false
    @State private var selected: DayPhoto?
    @State private var focusedStop: Int?

    private var photos: [DayPhoto] { details.map(\.photo) }
    private var stops: [Stop] { Stop.group(photos, places: model.places) }

    var body: some View {
        let stops = stops
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header(stops)
                    if stops.contains(where: { $0.coordinate != nil }) {
                        DayMap(stops: stops, focused: focusedStop) { id in
                            withAnimation(Theme.ease) {
                                focusedStop = id
                                proxy.scrollTo(id, anchor: .top)
                            }
                        }
                        .frame(height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .strokeBorder(Theme.hair, lineWidth: 1))
                    }
                    ForEach(stops) { stop in
                        StopSection(stop: stop, note: note(for: stop), venue: venue(for: stop)) { selected = $0 }
                            .id(stop.id)
                    }
                    if loaded && photos.isEmpty {
                        EmptyPage(title: "Nothing from this day",
                                  message: "No photos on this phone are dated \(longDate). They may have been deleted.")
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.top, 4)
                .padding(.bottom, 36)
            }
        }
        .paper()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: day) {
            let found = (try? await model.db?.dayDetails(day)) ?? []
            withAnimation(.easeOut(duration: 0.25)) {
                details = found
                loaded = true
            }
            // Test hook: `-openDay 2012-08-08 -openPhoto 1` opens that day's first photo.
            let open = UserDefaults.standard.integer(forKey: "openPhoto")
            if open > 0, open <= found.count { selected = found[open - 1].photo }
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
    }

    private var longDate: String { DayKey.date(from: day).map(DateText.long) ?? day }

    @ViewBuilder private func header(_ stops: [Stop]) -> some View {
        if let date = DayKey.date(from: day) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title(date, stops))
                    .font(Theme.serif(.largeTitle, bold: true))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle(date, stops))
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                if !photos.isEmpty {
                    let written = model.stories.contains { $0.day == day }
                    NavigationLink(value: Route.story(day)) {
                        Label(written ? "Read the story of this day" : "Write this day up as a story",
                              systemImage: "book")
                    }
                    .buttonStyle(ChipStyle())
                    .padding(.top, 8)
                    .disabled(!written && !model.hasAPIKey)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// "Wednesday in Iceland" when the stops share a country but not a city, "Saturday in San Francisco" when
    /// they share a city, else the weekday and date.
    private func title(_ date: Date, _ stops: [Stop]) -> String {
        let weekday = date.formatted(.dateTime.weekday(.wide))
        let names = stops.compactMap(\.place?.name)
        let cities = Set(names.compactMap(\.city))
        let countries = Set(names.compactMap(\.country))
        if cities.count == 1, let city = cities.first { return "\(weekday) in \(city)" }
        if countries.count == 1, let country = countries.first { return "\(weekday) in \(country)" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    /// "August 8, 2012 · 3 stops · 14 years ago"
    private func subtitle(_ date: Date, _ stops: [Stop]) -> String {
        var parts = [date.formatted(.dateTime.month(.wide).day().year())]
        if !stops.isEmpty { parts.append(stops.count == 1 ? "1 stop" : "\(stops.count) stops") }
        let years = Calendar.current.dateComponents([.year], from: date, to: Date()).year ?? 0
        if years >= 1 { parts.append(years == 1 ? "a year ago" : "\(years) years ago") }
        return parts.joined(separator: " · ")
    }

    /// The first thing Claude wrote about a photo at this stop.
    private func note(for stop: Stop) -> String? {
        let ids = Set(stop.photos.map(\.id))
        return details.first { ids.contains($0.photo.id) && $0.caption?.nilIfBlank != nil }?.caption
    }

    /// A venue read from a sign, or the restaurant next to a food photo, at this stop.
    private func venue(for stop: Stop) -> String? {
        let here = details.filter { d in stop.photos.contains { $0.id == d.photo.id } }
        if let venue = here.compactMap({ $0.venue?.nilIfBlank }).first { return venue }
        if let restaurant = here.compactMap({ $0.restaurant?.nilIfBlank }).first { return "Probably \(restaurant)" }
        return nil
    }
}

/// A stop: its number, where and when, Claude's note, and its photos.
private struct StopSection: View {
    let stop: Stop
    let note: String?
    let venue: String?
    let onSelect: (DayPhoto) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("\(stop.id + 1)")
                    .font(Theme.serif(.title, bold: true))
                    .foregroundStyle(Theme.clay)
                    .frame(minWidth: 22, alignment: .leading)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(venue ?? stop.title)
                        .font(Theme.serif(.title3, bold: true))
                        .foregroundStyle(Theme.ink)
                    Text(details)
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink2)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Stop \(stop.id + 1), \(venue ?? stop.title), \(details)")
            VStack(alignment: .leading, spacing: 4) {
                if let note {
                    Text(note)
                        .font(Theme.serif(.body))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if stop.photos.count == 1, let photo = stop.photos.first {
                    Button { onSelect(photo) } label: {
                        PrintPhoto(photo: photo, caption: photo.takenAt.map(DateText.time), width: 210, height: 150,
                                   tilt: stop.id % 2 == 0 ? -1.5 : 1.5)
                    }
                    .buttonStyle(PressStyle())
                    .padding(.vertical, 12)
                    .padding(.leading, 4)
                } else {
                    PrintRow(photos: stop.photos, width: 120, caption: { $0.takenAt.map(DateText.time) },
                             onSelect: onSelect)
                }
            }
            .padding(.leading, 36)
        }
    }

    private var details: String {
        var parts: [String] = []
        if venue != nil, let title = stop.place?.title { parts.append(title) } else if let subtitle = stop.place?.subtitle {
            parts.append(subtitle)
        }
        if let start = stop.start {
            if let end = stop.end, end.timeIntervalSince(start) >= 60 {
                parts.append("\(DateText.time(start)) – \(DateText.time(end))")
            } else {
                parts.append(DateText.time(start))
            }
        }
        parts.append(stop.photos.count == 1 ? "1 photo" : "\(stop.photos.count) photos")
        return parts.joined(separator: " · ")
    }
}

/// The day's route: numbered stops joined by a dashed terracotta line. Tapping a stop scrolls to it.
private struct DayMap: View {
    let stops: [Stop]
    let focused: Int?
    let onSelect: (Int) -> Void

    var body: some View {
        let located = stops.filter { $0.coordinate != nil }
        Map(initialPosition: Self.fit(located.compactMap(\.coordinate))) {
            if located.count > 1 {
                MapPolyline(coordinates: located.compactMap(\.coordinate))
                    .stroke(Theme.clayFill, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [6, 6]))
            }
            ForEach(located) { stop in
                Annotation(stop.title, coordinate: stop.coordinate!, anchor: .center) {
                    Button { onSelect(stop.id) } label: {
                        StopMark(number: stop.id + 1, size: 28)
                            .padding(2)
                            .background(Circle().fill(Theme.mat))
                            .scaleEffect(focused == stop.id ? 1.25 : 1)
                            .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop \(stop.id + 1), \(stop.title)")
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
    }

    /// A region that frames every stop with some room around the edges.
    static func fit(_ points: [CLLocationCoordinate2D]) -> MapCameraPosition {
        guard let first = points.first else { return .automatic }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for p in points {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max((maxLat - minLat) * 1.6, 0.01),
                                    longitudeDelta: max((maxLon - minLon) * 1.6, 0.01))
        return .region(MKCoordinateRegion(center: center, span: span))
    }
}
