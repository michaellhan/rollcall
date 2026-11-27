import SwiftUI

/// Loads the photos behind an insight's prints.
private struct InsightPhotos: ViewModifier {
    let insight: Insight
    @Binding var photos: [String: DayPhoto]
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.task(id: insight.prints.map(\.photoID)) {
            photos = (try? await model.db?.photos(ids: insight.prints.map(\.photoID))) ?? [:]
        }
    }
}

/// Home's lead card: what Rollcall noticed, the facts behind it, two prints and "Read more".
struct InsightCard: View {
    let insight: Insight
    @State private var photos: [String: DayPhoto] = [:]

    var body: some View {
        NavigationLink(value: Route.insight(insight.id)) {
            VStack(alignment: .leading, spacing: 10) {
                Text(insight.headline)
                    .font(Theme.serif(.title2, bold: true))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(insight.summary)
                    .font(.callout)
                    .foregroundStyle(Theme.ink2)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(Array(insight.prints.prefix(2).enumerated()), id: \.element.photoID) { index, print in
                        if let photo = photos[print.photoID] {
                            PrintPhoto(photo: photo, caption: print.caption, width: 78, height: 70,
                                       tilt: index == 0 ? -2.5 : 2)
                                .padding(.top, index == 1 ? 4 : 0)
                        }
                    }
                    Spacer(minLength: 8)
                    Text("Read more →")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.clay)
                        .padding(.bottom, 6)
                }
                .padding(.top, 8)
                .padding(.leading, 2)
            }
            .card(padding: 18, radius: 20)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .modifier(InsightPhotos(insight: insight, photos: $photos))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Read more")
    }
}

/// A small card under the lead: "A first", "It's been a while".
struct InsightMiniCard: View {
    let insight: Insight

    var body: some View {
        NavigationLink(value: Route.insight(insight.id)) {
            VStack(alignment: .leading, spacing: 6) {
                SmallCaps(text: insight.label)
                Text(insight.headline)
                    .font(Theme.serif(.headline, bold: true))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .card(padding: 14, radius: 18)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
    }
}

/// One insight written up: the words, the prints that prove it, three numbers, and questions to carry on with.
struct InsightView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @State private var photos: [String: DayPhoto] = [:]
    @State private var selected: DayPhoto?

    private var insight: Insight? { model.insights.first { $0.id == id } }

    var body: some View {
        ScrollView {
            if let insight {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        SmallCaps(text: insight.label)
                        Text(insight.title)
                            .font(Theme.serif(.largeTitle, bold: true))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(insight.story)
                            .font(Theme.serif(.body))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(5)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                    prints(insight)
                    stats(insight)
                    VStack(alignment: .leading, spacing: 12) {
                        FlowLayout(spacing: 8) {
                            ForEach(insight.questions, id: \.self) { question in
                                NavigationLink(question, value: Route.ask(question))
                                    .buttonStyle(ChipStyle())
                                    .disabled(!model.hasAPIKey)
                            }
                        }
                        if let day = insight.day {
                            NavigationLink(value: Route.day(day)) { link("Open the day →") }
                        } else if let venue = insight.venueID {
                            NavigationLink(value: Route.venue(venue)) { link("See every visit →") }
                        }
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.top, 4)
                .padding(.bottom, 36)
            } else {
                EmptyPage(title: "Nothing here now", message: "This changed when your photos were last read.")
            }
        }
        .paper()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let insight {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: insight.shareText) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share")
                }
            }
        }
        .task(id: id) {
            let ids = insight?.prints.map(\.photoID) ?? []
            photos = (try? await model.db?.photos(ids: ids)) ?? [:]
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
    }

    @ViewBuilder private func prints(_ insight: Insight) -> some View {
        let shown = insight.prints.compactMap { p in photos[p.photoID].map { (print: p, photo: $0) } }
        if !shown.isEmpty {
            HStack(alignment: .top, spacing: 14) {
                ForEach(Array(shown.enumerated()), id: \.element.photo.id) { index, item in
                    Button { selected = item.photo } label: {
                        PrintPhoto(photo: item.photo, caption: item.print.pageCaption,
                                   width: shown.count == 1 ? 250 : 142, height: shown.count == 1 ? 190 : 118,
                                   tilt: index == 0 ? -2 : 1.5, tape: index == 0)
                            .padding(.top, index == 1 ? 12 : 0)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private func stats(_ insight: Insight) -> some View {
        HStack(spacing: 10) {
            ForEach(insight.stats, id: \.label) { stat in
                VStack(alignment: .leading, spacing: 2) {
                    Text(stat.value)
                        .font(Theme.serif(.title, bold: true))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(stat.label)
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .card(padding: 14, radius: 14)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func link(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.clay)
            .padding(.top, 4)
    }
}

/// Everything Rollcall noticed, from Home's "More".
struct InsightsListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Rollcall noticed")
                    .font(Theme.serif(.largeTitle, bold: true))
                    .foregroundStyle(Theme.ink)
                Text("Worked out from where your photos were taken and what's in them. More turn up as Rollcall gets to know your library.")
                    .font(Theme.serif(.body))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
                ForEach(model.insights) { insight in
                    VStack(alignment: .leading, spacing: 8) {
                        SmallCaps(text: insight.label)
                        InsightCard(insight: insight)
                    }
                }
            }
            .padding(.horizontal, Theme.pad)
            .padding(.top, 4)
            .padding(.bottom, 36)
        }
        .paper()
        .navigationBarTitleDisplayMode(.inline)
    }
}
