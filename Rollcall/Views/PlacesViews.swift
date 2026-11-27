import SwiftUI

/// Every named place the user has been, by name, with how often they go back. Not a map of GPS pins:
/// restaurants and venues come from signs and menus Claude read, landmarks from the geocoder.
struct PlacesView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [Route] = []
    @State private var filter: Filter = .all
    @State private var covers: [String: DayPhoto] = [:]

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", food = "Food and drink", spots = "Spots"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Every restaurant, café and spot you've been, by name, and how often you go back.")
                        .font(Theme.serif(.body))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.venues.isEmpty {
                        EmptyPage(title: "No places yet",
                                  message: "Places fill in as Rollcall gets to know your photos: restaurants from menus and signs, parks and landmarks from where you were.",
                                  symbol: "fork.knife")
                    } else {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if shown.isEmpty {
                            Text(filter == .food ? "No restaurants or cafés yet." : "No spots yet.")
                                .font(Theme.serif(.body, italic: true))
                                .foregroundStyle(Theme.ink2)
                                .padding(.top, 8)
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, venue in
                                if index > 0 { Hairline().padding(.leading, 86) }
                                NavigationLink(value: Route.venue(venue.id)) {
                                    VenueRow(venue: venue, cover: venue.lastVisit.flatMap { covers[$0.coverID] })
                                }
                                .buttonStyle(PressStyle())
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .strokeBorder(Theme.hair, lineWidth: 1))
                        .animation(Theme.ease, value: filter)
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.bottom, 32)
            }
            .paper()
            .navigationTitle("Places")
            .routes()
        }
        .task(id: model.venues.map(\.id)) {
            let ids = model.venues.compactMap(\.lastVisit?.coverID)
            covers = (try? await model.db?.photos(ids: ids)) ?? [:]
        }
    }

    private var shown: [Venue] {
        switch filter {
        case .all: model.venues
        case .food: model.venues.filter { $0.kind == .food }
        case .spots: model.venues.filter { $0.kind != .food }
        }
    }
}

private struct VenueRow: View {
    let venue: Venue
    let cover: DayPhoto?

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let cover {
                    PrintPhoto(photo: cover, width: 46, height: 46, tilt: -2)
                } else {
                    Image(systemName: venue.kind == .food ? "fork.knife" : "mappin")
                        .foregroundStyle(Theme.clay)
                        .frame(width: 60, height: 60)
                }
            }
            .frame(width: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(venue.name)
                    .font(Theme.serif(.headline, bold: true))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text([venue.label, venue.city].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                if let last = venue.lastVisit, let date = DayKey.date(from: last.day) {
                    Text("Last \(date.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                }
            }
            Spacer(minLength: 8)
            Text(Self.visits(venue.visits.count))
                .font(Theme.serif(.callout, bold: true))
                .foregroundStyle(Theme.clay)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    static func visits(_ n: Int) -> String { n == 1 ? "Once" : "\(n) visits" }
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
                    Button { model.openAsk("What do I usually do at \(venue.name)?") } label: {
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
