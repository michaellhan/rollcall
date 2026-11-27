import Photos
import SwiftUI

/// Home: ask first, then what Rollcall noticed about your life (a favorite place, a first, a place you
/// haven't been back to), questions to try, and every day as a line in the book. Not "On this day".
/// Long-press the "Rollcall" title to open the developer menu.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [Route] = []
    @State private var jumpDate = Date()
    @State private var showingDatePicker = false
    @State private var showingLibrary = false
    @State private var openedInsightHook = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if model.access == .authorized {
                        askBox.padding(.top, 14)
                        if let line = statusLine {
                            Text(line)
                                .font(Theme.serif(.footnote, italic: true))
                                .foregroundStyle(Theme.ink2)
                                .padding(.top, 10)
                                .padding(.horizontal, 4)
                                .contentTransition(.opacity)
                        }
                        noticed.padding(.top, 30)
                        askIt.padding(.top, 30)
                        days.padding(.top, 30)
                    } else {
                        accessPage
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.bottom, 32)
                .animation(Theme.ease, value: statusLine)
            }
            .paper()
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { await model.sync() }
            .routes()
            .sheet(isPresented: $showingLibrary) { LibrarySheet() }
            .sheet(isPresented: $showingDatePicker) {
                DateJumpSheet(date: $jumpDate) {
                    if let day = model.nearestDay(to: jumpDate) { path = [.day(day)] }
                }
            }
        }
        .task {
            // Test hooks: `-openDay 2018-03-30` opens that day; `-search ramen` runs a search.
            if let day = UserDefaults.standard.string(forKey: "openDay") { path = [.day(day)] }
            if let search = UserDefaults.standard.string(forKey: "search") { path = [.search(search)] }
            // `-pushAsk 1` pushes Ask from Home ready to type; `-pushAsk "QUESTION"` pushes it and asks.
            if let ask = UserDefaults.standard.string(forKey: "pushAsk") { path = [.ask(ask == "1" ? nil : ask)] }
        }
        .onChange(of: model.insights.count, initial: true) { _, count in
            // Test hook: `-openInsight 1` opens the first insight once they're computed.
            let n = UserDefaults.standard.integer(forKey: "openInsight")
            guard !openedInsightHook, n > 0, n <= count else { return }
            openedInsightHook = true
            path = [.insight(model.insights[n - 1].id)]
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            SmallCaps(text: Date().formatted(.dateTime.weekday(.wide).month(.wide).day()), color: Theme.ink2)
            HStack(alignment: .center, spacing: 4) {
                Text("Rollcall")
                    .font(Theme.serif(.largeTitle, bold: true))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                    .onLongPressGesture(minimumDuration: 1.2) { model.showingDeveloper = true }
                Spacer()
                Button { showingLibrary = true } label: { CircleIcon(symbol: "person") }
                    .accessibilityLabel("Your library")
            }
        }
        .padding(.top, 8)
    }

    private var askBox: some View {
        NavigationLink(value: Route.ask(nil)) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Theme.clay)
                    .accessibilityHidden(true)
                Text("Ask your camera roll anything…")
                    .font(Theme.serif(.body, italic: true))
                    .foregroundStyle(Theme.ink2)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.onClay)
                    .frame(width: 40, height: 40)
                    .background(Theme.clayFill, in: Circle())
                    .accessibilityHidden(true)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .frame(minHeight: 56)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hair, lineWidth: 1))
            .shadow(color: Color(hex: 0x502E10).opacity(0.12), radius: 10, y: 6)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Ask your camera roll anything")
    }

    /// One quiet line about what's happening in the background, if anything.
    private var statusLine: String? {
        if let p = model.syncProgress {
            return "Reading your library… \(p.done.formatted()) of \(p.total.formatted())"
        }
        if model.describing, let s = model.captionStats {
            return "Getting to know your photos… \(s.cameraDone.formatted()) of \(s.cameraTotal.formatted())"
        }
        if let error = model.lastError { return error }
        return nil
    }

    // MARK: Noticed

    @ViewBuilder private var noticed: some View {
        if let lead = model.insights.first {
            let minis = Array(model.insights.dropFirst().filter { $0.kind == .first || $0.kind == .beenAWhile }.prefix(2))
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Rollcall noticed") {
                    if model.insights.count > 1 { NavigationLink("More", value: Route.insights) }
                }
                InsightCard(insight: lead)
                if !minis.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(minis) { InsightMiniCard(insight: $0) }
                        if minis.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var askIt: some View {
        if model.hasAPIKey, !model.askSuggestions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Ask it")
                FlowLayout(spacing: 8) {
                    ForEach(model.askSuggestions, id: \.self) { question in
                        NavigationLink(question, value: Route.ask(question))
                            .buttonStyle(ChipStyle())
                    }
                }
            }
        }
    }

    // MARK: Days

    @ViewBuilder private var days: some View {
        if model.days.isEmpty {
            if model.stats != nil && model.syncProgress == nil {
                EmptyPage(title: "No photos yet",
                          message: "Your days will fill this book once there are photos with a date on this phone.")
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 20) {
                SectionTitle(title: "Your days") {
                    HStack(spacing: 8) {
                        Button { path = [.search("")] } label: { CircleIcon(symbol: "magnifyingglass") }
                            .accessibilityLabel("Search")
                        Button { showingDatePicker = true } label: { CircleIcon(symbol: "calendar") }
                            .accessibilityLabel("Go to a day")
                    }
                }
                ForEach(yearGroups, id: \.year) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        SmallCaps(text: String(group.year), color: Theme.ink2)
                            .padding(.leading, 4)
                        VStack(spacing: 0) {
                            ForEach(Array(group.days.enumerated()), id: \.element.id) { index, day in
                                if index > 0 { Hairline().padding(.leading, 16) }
                                NavigationLink(value: Route.day(day.id)) { DayLine(day: day) }
                                    .buttonStyle(PressStyle())
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .strokeBorder(Theme.hair, lineWidth: 1))
                    }
                }
            }
        }
    }

    private var yearGroups: [(year: Int, days: [DaySummary])] {
        var groups: [(year: Int, days: [DaySummary])] = []
        for day in model.days {  // newest first
            let year = Calendar.current.component(.year, from: day.date)
            if groups.last?.year == year {
                groups[groups.count - 1].days.append(day)
            } else {
                groups.append((year, [day]))
            }
        }
        return groups
    }

    // MARK: Access

    private var accessPage: some View {
        EmptyPage(title: "Your photos, remembered", message: accessText, symbol: "photo.on.rectangle.angled") {
            if model.access == .notDetermined {
                Button("Allow photo access") { Task { await model.requestAccess() } }
                    .buttonStyle(ClayButtonStyle())
            } else if model.access != .restricted {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(ClayButtonStyle())
            }
        }
        .padding(.top, 40)
    }

    private var accessText: String {
        switch model.access {
        case .notDetermined: "Rollcall reads every photo on this phone so you can ask about where you've been and what you did."
        case .limited: "Only some photos are shared with Rollcall. Choose Full Access so it can remember everything."
        case .denied: "Photo access is off. Turn on Full Access in Settings to start."
        default: "Photo access is restricted on this phone."
        }
    }
}

/// A day as a line in the book: the date, then where it was.
private struct DayLine: View {
    let day: DaySummary

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(day.date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(Theme.serif(.headline, bold: true))
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.ink2)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        let count = day.count == 1 ? "1 photo" : "\(day.count.formatted()) photos"
        return day.cities.isEmpty ? count : day.cities.joined(separator: " · ") + " · " + count
    }
}

private struct DateJumpSheet: View {
    @Binding var date: Date
    let go: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack {
                DatePicker("Day", selection: $date, in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .card(padding: 8)
                    .padding(Theme.pad)
                Spacer()
            }
            .paper()
            .navigationTitle("Go to a day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Go") {
                        dismiss()
                        go()
                    }
                }
            }
        }
        .presentationDetents([.large])
    }
}

/// The profile button: what Rollcall knows about the library, in plain numbers.
private struct LibrarySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(summary)
                        .font(Theme.serif(.body))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Hairline() }
                            HStack {
                                Text(row.0).foregroundStyle(Theme.ink)
                                Spacer()
                                Text(row.1).font(Theme.serif(.body, bold: true)).foregroundStyle(Theme.ink)
                            }
                            .padding(.vertical, 12)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.horizontal, 16)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                        .strokeBorder(Theme.hair, lineWidth: 1))
                    if let s = model.captionStats, s.cameraTotal > 0, s.cameraDone < s.cameraTotal {
                        Text("Rollcall is still getting to know your photos: \(s.cameraDone.formatted()) of \(s.cameraTotal.formatted()) so far.")
                            .font(Theme.serif(.footnote, italic: true))
                            .foregroundStyle(Theme.ink2)
                    }
                }
                .padding(Theme.pad)
            }
            .paper()
            .navigationTitle("Your library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var summary: String {
        guard let s = model.stats, let oldest = s.oldest else { return "Rollcall hasn't read your library yet." }
        return "Your photos go back to \(oldest.formatted(.dateTime.month(.wide).year()))."
    }

    private var rows: [(String, String)] {
        let s = model.stats ?? LibraryStats()
        return [("Photos", (s.photos + s.videos).formatted()),
                ("Days", s.days.formatted()),
                ("Places by name", model.venues.count.formatted()),
                ("Cities", model.cities.count.formatted()),
                ("Countries", model.countryCount.formatted()),
                ("Stories", model.stories.count.formatted())]
    }
}
