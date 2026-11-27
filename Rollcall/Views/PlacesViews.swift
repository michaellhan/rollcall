import SwiftUI

/// Every named place the user has been, as a ranked notebook: restaurants, cafés, beaches and cities by how
/// often they go back. Not a map of GPS pins: restaurant and venue names come from signs and menus Claude
/// read and the nearest restaurant on the map; landmarks from the geocoder.
struct PlacesView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [Route] = []
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", restaurants = "Restaurants", cafes = "Cafés", outdoors = "Outdoors", cities = "Cities"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if model.venues.isEmpty && model.cities.isEmpty {
                        EmptyPage(title: "No places yet",
                                  message: "Places fill in as Rollcall gets to know your photos: restaurants from menus and signs, parks and landmarks from where you were.",
                                  symbol: "fork.knife")
                    } else {
                        chips
                        list
                        Text("Names come from signs and receipts in your photos, and the nearest restaurant on the map.")
                            .font(Theme.serif(.callout))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .card(padding: 16, radius: 18)
                            .padding(.top, 6)
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.bottom, 32)
            }
            .paper()
            .toolbar(.hidden, for: .navigationBar)
            .routes()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Places")
                .font(Theme.serif(.largeTitle, bold: true))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(counts)
                .font(.subheadline)
                .foregroundStyle(Theme.ink2)
        }
        .padding(.top, 8)
    }

    /// "128 places · 23 cities · 4 countries"
    private var counts: String {
        let v = model.venues.count, c = model.cities.count, k = model.countryCount
        var parts = [v == 1 ? "1 place" : "\(v.formatted()) places", c == 1 ? "1 city" : "\(c.formatted()) cities"]
        if k > 0 { parts.append(k == 1 ? "1 country" : "\(k) countries") }
        return parts.joined(separator: " · ")
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { f in
                    Button(f.rawValue) { withAnimation(Theme.ease) { filter = f } }
                        .buttonStyle(ToggleChipStyle(selected: filter == f))
                        .accessibilityAddTraits(filter == f ? .isSelected : [])
                }
            }
            .padding(.horizontal, Theme.pad)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -Theme.pad)
    }

    @ViewBuilder private var list: some View {
        if filter == .cities {
            ranked(model.cities) { index, city in
                NavigationLink(value: Route.day(city.lastDay)) {
                    RankedRow(rank: index + 1, name: city.name,
                              detail: [city.country, "last \(Self.month(city.lastDay))"].compactMap { $0 }.joined(separator: " · "),
                              count: city.days, unit: city.days == 1 ? "day" : "days")
                }
            }
        } else {
            let shown = venues
            if shown.isEmpty {
                Text("No \(filter.rawValue.lowercased()) yet. More turn up as Rollcall reads your photos.")
                    .font(Theme.serif(.body, italic: true))
                    .foregroundStyle(Theme.ink2)
                    .padding(.top, 4)
            }
            ranked(shown) { index, venue in
                NavigationLink(value: Route.venue(venue.id)) {
                    RankedRow(rank: index + 1, name: venue.name,
                              detail: [venue.label, venue.city, venue.lastVisit.map { "last \(Self.month($0.day))" }]
                                .compactMap { $0 }.joined(separator: " · "),
                              count: venue.visits.count, unit: venue.visits.count == 1 ? "visit" : "visits")
                }
            }
        }
    }

    private func ranked<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Int, Item) -> Row) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Hairline() }
                row(index, item).buttonStyle(PressStyle())
            }
        }
    }

    private var venues: [Venue] {
        switch filter {
        case .all, .cities: model.venues
        case .restaurants: model.venues.filter { $0.kind == .food && !$0.isCafe }
        case .cafes: model.venues.filter(\.isCafe)
        case .outdoors: model.venues.filter(\.isOutdoors)
        }
    }

    /// "Mar 2018"
    static func month(_ day: String) -> String {
        DayKey.date(from: day)?.formatted(.dateTime.month(.abbreviated).year()) ?? day
    }
}

/// A line in the notebook: the rank in terracotta, the name in serif, what and where, and how often.
private struct RankedRow: View {
    let rank: Int
    let name: String
    let detail: String
    let count: Int
    let unit: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(rank)")
                .font(Theme.serif(.title2, bold: true))
                .foregroundStyle(Theme.clay)
                .frame(minWidth: 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(Theme.serif(.headline, bold: true))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(count)")
                    .font(Theme.serif(.headline, bold: true))
                    .foregroundStyle(Theme.ink)
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(Theme.ink2)
            }
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(rank). \(name), \(detail), \(count) \(unit)")
    }
}

extension Venue {
    /// Cafés, bakeries, coffee and tea places.
    var isCafe: Bool {
        let text = "\(category ?? "") \(name)".lowercased()
        return ["cafe", "café", "bakery", "coffee", "tea house", "teahouse"].contains { text.contains($0) }
    }

    /// Beaches, parks, trails, waterfalls and other places outside. Landmarks from the geocoder count too.
    var isOutdoors: Bool {
        if kind == .landmark { return true }
        let text = "\(category ?? "") \(name)".lowercased()
        return ["beach", "park", "trail", "falls", "foss", "lake", "mount", "peak", "seashore", "garden", "bay",
                "river", "canyon", "forest", "glacier", "campground", "marina", "hiking"].contains { text.contains($0) }
    }
}

/// One place: how often and when, with each visit leading to its day.
struct VenueView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @State private var covers: [String: DayPhoto] = [:]

    private var venue: Venue? { model.venues.first { $0.id == id } }

    var body: some View {
        ScrollView {
            if let venue {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(venue.name)
                            .font(Theme.serif(.largeTitle, bold: true))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text([venue.label, venue.city].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink2)
                        Text(summary(venue))
                            .font(Theme.serif(.body))
                            .foregroundStyle(Theme.ink)
                            .padding(.top, 6)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    NavigationLink(value: Route.ask("What do I usually do at \(venue.name)?")) {
                        Label("Ask about \(venue.name)", systemImage: "sparkles")
                    }
                    .buttonStyle(ChipStyle())
                    .disabled(!model.hasAPIKey)

                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(venue.visits.count == 1 ? "Your visit" : "Every visit")
                        VStack(spacing: 0) {
                            ForEach(Array(venue.visits.enumerated()), id: \.element.id) { index, visit in
                                if index > 0 { Hairline().padding(.leading, 86) }
                                NavigationLink(value: Route.day(visit.day)) {
                                    VisitRow(visit: visit, cover: covers[visit.coverID])
                                }
                                .buttonStyle(PressStyle())
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .strokeBorder(Theme.hair, lineWidth: 1))
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.top, 8)
                .padding(.bottom, 32)
            } else {
                EmptyPage(title: "Place not found", message: "It may have been renamed since your photos were last read.")
            }
        }
        .paper()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) {
            let ids = venue?.visits.map(\.coverID) ?? []
            covers = (try? await model.db?.photos(ids: ids)) ?? [:]
        }
    }

    /// "You've been 3 times, first in March 2011 and most recently in August 2012."
    private func summary(_ venue: Venue) -> String {
        let month = Date.FormatStyle.dateTime.month(.wide).year()
        guard let first = venue.firstVisit.flatMap({ DayKey.date(from: $0.day) }),
              let last = venue.lastVisit.flatMap({ DayKey.date(from: $0.day) }) else { return "" }
        if venue.visits.count == 1 {
            return "You were here once, on \(DateText.long(first))."
        }
        return "You've been \(venue.visits.count) times, first in \(first.formatted(month)) and most recently in \(last.formatted(month))."
    }
}

private struct VisitRow: View {
    let visit: Venue.Visit
    let cover: DayPhoto?

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let cover { PrintPhoto(photo: cover, width: 46, height: 46, tilt: 1.5) } else { Color.clear }
            }
            .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                if let date = DayKey.date(from: visit.day) {
                    Text(DateText.long(date))
                        .font(Theme.serif(.headline, bold: true))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                }
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.ink2)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if let first = visit.first {
            if let last = visit.last, last.timeIntervalSince(first) >= 60 {
                parts.append("\(DateText.time(first)) – \(DateText.time(last))")
            } else {
                parts.append(DateText.time(first))
            }
        }
        parts.append(visit.photos == 1 ? "1 photo" : "\(visit.photos) photos")
        return parts.joined(separator: " · ")
    }
}
