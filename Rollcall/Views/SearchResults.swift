import SwiftUI

/// Search: Claude can answer it, and underneath, the days where those words turn up, each with what matched
/// and its photos as evidence. Not a grid of matches.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query: String
    @State private var groups: [DayMatches] = []
    @State private var total = 0
    @State private var searched = false
    @State private var selected: DayPhoto?

    init(initial: String) { _query = State(initialValue: initial) }

    struct DayMatches: Identifiable, Equatable {
        var id: String  // day
        var matches: [FoundPhoto]
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if trimmed.isEmpty {
                    Text("Search what Claude saw in your photos, the restaurants you went to, and the words in your screenshots, receipts and signs.")
                        .font(Theme.serif(.body))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if model.hasAPIKey { askCard }
                    if searched && groups.isEmpty {
                        Text("No photos mention “\(trimmed)”. Photos Rollcall hasn't got to know yet can only be found by place.")
                            .font(Theme.serif(.body, italic: true))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !groups.isEmpty {
                        SectionTitle(groups.count == 1 ? "On one day" : "On \(groups.count) days")
                        ForEach(groups) { group in
                            DayMatchesView(group: group, places: model.places) { selected = $0 }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.pad)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .animation(Theme.ease, value: groups)
        }
        .paper()
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Ramen, a receipt, a street name…")
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(250))  // wait for typing to pause
            guard !Task.isCancelled else { return }
            guard !trimmed.isEmpty else {
                groups = []
                searched = false
                return
            }
            let found = (try? await model.db?.findPhotos(PhotoQuery(anywhere: trimmed), limit: 300))
            var byDay: [DayMatches] = []
            for match in found?.photos ?? [] {
                let day = match.photo.takenAt.map { DayKey.key(for: $0) } ?? "?"
                if byDay.last?.id == day {
                    byDay[byDay.count - 1].matches.append(match)
                } else {
                    byDay.append(DayMatches(id: day, matches: [match]))
                }
            }
            groups = Array(byDay.prefix(40))
            total = found?.total ?? 0
            searched = true
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
    }

    private var askCard: some View {
        NavigationLink(value: Route.ask(trimmed)) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title3)
                    .foregroundStyle(Theme.clay)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask Claude about “\(trimmed)”")
                        .font(Theme.serif(.headline, bold: true))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                    Text("Get an answer with the photos that prove it")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Theme.clay)
                    .accessibilityHidden(true)
            }
            .card()
        }
        .buttonStyle(PressStyle())
    }
}

/// One day's matches: the date, what matched in words, then the photos.
private struct DayMatchesView: View {
    let group: SearchView.DayMatches
    let places: [String: Place]
    let onSelect: (DayPhoto) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink(value: Route.day(group.id)) {
                HStack(alignment: .firstTextBaseline) {
                    Text(DayKey.date(from: group.id).map(DateText.long) ?? group.id)
                        .font(Theme.serif(.headline, bold: true))
                        .foregroundStyle(Theme.ink)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.ink2)
                }
            }
            .buttonStyle(PressStyle())
            if let line = whereLine {
                Text(line).font(.subheadline).foregroundStyle(Theme.ink2)
            }
            if let snippet {
                Text(snippet)
                    .font(Theme.serif(.callout))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(3)
                    .padding(.top, 2)
            }
            PrintRow(photos: Array(group.matches.prefix(8).map(\.photo)), width: 84,
                     caption: { $0.takenAt.map(DateText.time) }, onSelect: onSelect)
        }
    }

    private var whereLine: String? {
        var names: [String] = []
        for m in group.matches {
            if let name = m.venue?.nilIfBlank ?? m.place?.title, !names.contains(name) { names.append(name) }
        }
        return names.isEmpty ? nil : names.prefix(3).joined(separator: " · ")
    }

    /// What Claude saw or read in the first match that has words.
    private var snippet: String? {
        group.matches.lazy.compactMap { $0.caption?.nilIfBlank ?? $0.text?.nilIfBlank }.first
    }
}
