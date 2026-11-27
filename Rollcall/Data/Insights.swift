import Foundation

/// A dated photo with where it was taken, for insights and city tallies.
struct PlaceSighting: Sendable {
    var photoID: String
    var day: String
    var takenAt: Date?
    var place: PlaceName?

    var city: String? { place?.city ?? place?.region ?? place?.country }
}

/// Something Rollcall worked out about the user's life from the index alone: a favorite place, a first,
/// a place they haven't been back to. No API calls; the wording is a template for now (Claude-written
/// prose can replace `story` later and be cached).
struct Insight: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case favorite, fullDay, first, beenAWhile }

    struct Stat: Hashable, Sendable {
        var value: String
        var label: String
    }

    struct Print: Hashable, Sendable {
        var photoID: String
        var caption: String      // short, for the card ("2018")
        var pageCaption: String  // longer, for the page ("Sun, Mar 30, 2018")
    }

    var id: String
    var kind: Kind
    var headline: String  // "Ocean Beach is your place."
    var summary: String   // the facts under the headline on Home
    var title: String     // the page title, "Your Ocean Beach"
    var story: String     // the page's paragraph
    var prints: [Print]
    var stats: [Stat]
    var questions: [String]
    var day: String?
    var venueID: String?

    var label: String {
        switch kind {
        case .favorite, .fullDay: "Rollcall noticed"
        case .first: "A first"
        case .beenAWhile: "It's been a while"
        }
    }

    var shareText: String { "\(title)\n\n\(story)" }
}

/// A city and how many days the user spent there.
struct CityTally: Identifiable, Hashable, Sendable {
    var name: String
    var country: String?
    var days: Int
    var photos: Int
    var lastDay: String
    var coverID: String

    var id: String { "\(name)|\(country ?? "")" }
}

enum Insights {
    /// Every insight worth showing, the lead one first.
    static func build(venues: [Venue], sightings: [PlaceSighting], now: Date = Date(),
                      calendar: Calendar = .current) -> [Insight] {
        let favorite = favorite(venues, calendar: calendar)
        let full = fullDay(sightings, calendar: calendar)
        var out: [Insight] = []
        if let lead = favorite ?? full { out.append(lead) }
        // A first on the same day as the lead would repeat its photos; the oldest photo says something new.
        if var first = firstAway(sightings, calendar: calendar) {
            if first.day != nil, first.day == out.first?.day, let oldest = oldest(sightings, calendar: calendar),
               oldest.day != first.day {
                first = oldest
            }
            out.append(first)
        }
        // Skip places whose last visit is a day the cards above already show.
        let shownDays = Set(out.compactMap(\.day) + out.flatMap { $0.prints.map(\.photoID) })
        let stale = venues.filter { v in
            !(v.lastVisit.map { shownDays.contains($0.day) || shownDays.contains($0.coverID) } ?? false)
        }
        if let stale = beenAWhile(stale, excluding: Set([favorite?.venueID].compactMap { $0 }), now: now,
                                  calendar: calendar) {
            out.append(stale)
        }
        if favorite != nil, let full { out.append(full) }
        return out
    }

    // MARK: Favorite place

    /// The venue the user goes back to most, if they've been at least three times.
    static func favorite(_ venues: [Venue], calendar: Calendar = .current) -> Insight? {
        guard let venue = venues.max(by: { ($0.visits.count, $0.lastVisit?.day ?? "") < ($1.visits.count, $1.lastVisit?.day ?? "") }),
              venue.visits.count >= 3,
              let firstVisit = venue.firstVisit, let lastVisit = venue.lastVisit,
              let firstDate = DayKey.date(from: firstVisit.day, calendar: calendar),
              let lastDate = DayKey.date(from: lastVisit.day, calendar: calendar) else { return nil }
        let n = venue.visits.count
        let habit = habit(venue.visits, calendar: calendar)
        let year = calendar.component(.year, from: firstDate)

        var summary = "\(n) visits since \(year)"
        if let phrase = habit.phrase { summary += ", \(phrase)" }
        summary += ". Your last one was \(monthDayYear(lastDate, calendar))."

        var story = "You've been \(spelled(n)) times since \(year)"
        if let phrase = habit.phrase { story += ", \(phrase)" }
        story += ". The first time was \(long(firstDate, calendar)); the most recent was \(long(lastDate, calendar))."
        story += " You've taken \(count(venue.photos, "photo")) there in all."

        var stats = [Insight.Stat(value: "\(n)", label: "visits")]
        if let weekday = habit.weekday { stats.append(.init(value: calendar.shortWeekdaySymbols[weekday - 1], label: "usual day")) }
        if let time = habit.time { stats.append(.init(value: time, label: "usual time")) }

        var questions = ["Show me every visit to \(venue.name)", "What do I usually do at \(venue.name)?"]
        if venue.kind != .food { questions.append("Where did I eat after \(venue.name)?") }

        return Insight(
            id: "favorite|\(venue.id)", kind: .favorite,
            headline: "\(venue.name) is your place.", summary: summary,
            title: "Your \(venue.name)", story: story,
            prints: [visitPrint(lastVisit, calendar), visitPrint(firstVisit, calendar)],
            stats: stats, questions: questions, day: nil, venueID: venue.id)
    }

    /// When the user tends to go: the usual weekday and time, and a phrase for them.
    static func habit(_ visits: [Venue.Visit], calendar: Calendar = .current)
        -> (weekday: Int?, time: String?, phrase: String?)
    {
        let weekdays = visits.compactMap { DayKey.date(from: $0.day, calendar: calendar) }
            .map { calendar.component(.weekday, from: $0) }
        let minutes = visits.compactMap(\.first).map { date -> Int in
            let c = calendar.dateComponents([.hour, .minute], from: date)
            return (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }.sorted()
        let usualDay = mode(weekdays)
        let median = minutes.isEmpty ? nil : minutes[minutes.count / 2]
        let rounded = median.map { ($0 + 5) / 10 * 10 % (24 * 60) }
        let time = rounded.flatMap { m -> String? in
            calendar.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()).map { time($0, calendar) }
        }
        let part = median.map(partOfDay)

        var phrase: String?
        if let usualDay, let part {
            let name = calendar.weekdaySymbols[usualDay.value - 1]
            if usualDay.share >= 0.6 {
                phrase = "almost always on a \(name) \(part)"
            } else if usualDay.share >= 0.4 {
                phrase = "often on a \(name) \(part)"
            } else {
                phrase = "usually in the \(part)"
            }
        }
        let weekday = (usualDay?.share ?? 0) >= 0.4 ? usualDay?.value : nil
        return (weekday, time, phrase)
    }

    static func partOfDay(_ minutes: Int) -> String {
        switch minutes {
        case ..<(5 * 60): "night"
        case ..<(12 * 60): "morning"
        case ..<(17 * 60): "afternoon"
        case ..<(21 * 60): "evening"
        default: "night"
        }
    }

    // MARK: Fullest day

    /// The day with the most stops, when no place has been visited often enough to call a favorite.
    static func fullDay(_ sightings: [PlaceSighting], calendar: Calendar = .current) -> Insight? {
        struct DayRun {
            var day: String
            var stops: [String] = []
            var photos: [PlaceSighting] = []
            var cities: Set<String> = []
            var countries: Set<String> = []
        }
        var runs: [String: DayRun] = [:]
        for s in sightings {
            var run = runs[s.day] ?? DayRun(day: s.day)
            if let title = s.place?.title, run.stops.last != title { run.stops.append(title) }
            run.photos.append(s)
            if let city = s.place?.city { run.cities.insert(city) }
            if let country = s.place?.country { run.countries.insert(country) }
            runs[s.day] = run
        }
        guard let best = runs.values.max(by: { ($0.stops.count, $0.photos.count, $0.day) < ($1.stops.count, $1.photos.count, $1.day) }),
              best.stops.count >= 2, let date = DayKey.date(from: best.day, calendar: calendar),
              let firstPhoto = best.photos.first, let lastPhoto = best.photos.last else { return nil }

        let weekday = calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
        let region = best.cities.count == 1 ? best.cities.first : best.countries.count == 1 ? best.countries.first : nil
        let stops = best.stops

        var story = "On \(long(date, calendar)) you made \(spelled(stops.count)) stops: \(list(stops))."
        var span: String?
        if let start = firstPhoto.takenAt, let end = lastPhoto.takenAt, end > start {
            let minutes = Int(end.timeIntervalSince(start) / 60)
            span = minutes >= 60 ? "\(Int((Double(minutes) / 60).rounded()))h" : "\(minutes)m"
            story += " Your first photo was at \(time(start, calendar)) and your last at \(time(end, calendar)), \(duration(minutes)) later."
        }
        var stats = [Insight.Stat(value: "\(stops.count)", label: "stops"),
                     Insight.Stat(value: "\(best.photos.count)", label: "photos")]
        if let span { stats.append(.init(value: span, label: "first to last")) }

        var questions = ["What did I do on \(long(date, calendar))?"]
        if let region { questions.append("When was I last in \(region)?") }

        return Insight(
            id: "day|\(best.day)", kind: .fullDay,
            headline: region.map { "Your fullest day: a \(weekday) in \($0)." } ?? "Your fullest day: \(long(date, calendar)).",
            summary: "\(stops.count) stops in one day, from \(stops.first!) to \(stops.last!), and \(count(best.photos.count, "photo")). That was \(monthDayYear(date, calendar)).",
            title: region.map { "A \(weekday) in \($0)" } ?? long(date, calendar),
            story: story,
            prints: [sightingPrint(firstPhoto, caption: stops.first!, calendar),
                     sightingPrint(lastPhoto, caption: stops.last!, calendar)].uniqued(),
            stats: stats, questions: questions, day: best.day, venueID: nil)
    }

    // MARK: Firsts

    /// The first photo in the country the user has spent the most days in, other than home. With only one
    /// country, the oldest photo with a place.
    static func firstAway(_ sightings: [PlaceSighting], calendar: Calendar = .current) -> Insight? {
        struct Tally { var first: PlaceSighting; var last: PlaceSighting; var photos = 0; var days: Set<String> = [] }
        var byCountry: [String: Tally] = [:]
        for s in sightings {
            guard let country = s.place?.country else { continue }
            var t = byCountry[country] ?? Tally(first: s, last: s)
            t.last = s
            t.photos += 1
            t.days.insert(s.day)
            byCountry[country] = t
        }
        let ranked = byCountry.sorted { ($0.value.days.count, $0.value.photos) > ($1.value.days.count, $1.value.photos) }
        guard ranked.count >= 2 else { return oldest(sightings, calendar: calendar) }
        let (country, t) = ranked.dropFirst().max { ($0.value.days.count, $0.value.photos) < ($1.value.days.count, $1.value.photos) }!
        guard let date = DayKey.date(from: t.first.day, calendar: calendar) else { return nil }
        let place = t.first.place?.title ?? country
        let year = calendar.component(.year, from: date)

        var story = "Your first photo in \(country) was taken at \(place) on \(long(date, calendar))"
        if let at = t.first.takenAt { story += ", at \(time(at, calendar))" }
        story += "."
        if t.days.count == 1 {
            story += " That day you took \(count(t.photos, "photo")) there."
        } else {
            story += " Since then you've taken \(count(t.photos, "photo")) there over \(t.days.count) days."
        }

        var prints = [sightingPrint(t.first, caption: String(year), calendar)]
        if t.last.photoID != t.first.photoID { prints.append(sightingPrint(t.last, caption: t.last.place?.title ?? "", calendar)) }

        return Insight(
            id: "first|\(country)", kind: .first,
            headline: "Your first photo in \(country): \(place), \(year)",
            summary: "Your first photo in \(country): \(place), \(year)",
            title: "Your first time in \(country)", story: story, prints: prints,
            stats: [.init(value: "\(t.photos)", label: t.photos == 1 ? "photo" : "photos"),
                    .init(value: "\(t.days.count)", label: t.days.count == 1 ? "day" : "days"),
                    .init(value: String(year), label: "first visit")],
            questions: ["What did I do in \(country)?", "Where did I eat in \(country)?"],
            day: t.first.day, venueID: nil)
    }

    static func oldest(_ sightings: [PlaceSighting], calendar: Calendar) -> Insight? {
        guard let s = sightings.first, let date = DayKey.date(from: s.day, calendar: calendar) else { return nil }
        let place = s.place?.title ?? s.city ?? "somewhere"
        let year = calendar.component(.year, from: date)
        return Insight(
            id: "first|oldest", kind: .first,
            headline: "Your oldest photo: \(place), \(year)",
            summary: "Your oldest photo: \(place), \(year)",
            title: "Where it starts", story: "The oldest photo on this phone with a place was taken at \(place) on \(long(date, calendar)).",
            prints: [sightingPrint(s, caption: String(year), calendar)],
            stats: [.init(value: String(year), label: "year"),
                    .init(value: "\(sightings.filter { $0.day == s.day }.count)",
                          label: sightings.filter { $0.day == s.day }.count == 1 ? "photo that day" : "photos that day")],
            questions: ["What was I doing in \(year)?"], day: s.day, venueID: nil)
    }

    // MARK: Been a while

    /// A place the user hasn't been back to in over a year: the one they went to most, then the longest ago.
    static func beenAWhile(_ venues: [Venue], excluding: Set<String> = [], now: Date = Date(),
                           calendar: Calendar = .current) -> Insight? {
        let cutoff = DayKey.key(for: calendar.date(byAdding: .year, value: -1, to: now) ?? now, calendar: calendar)
        let stale = venues.filter { !excluding.contains($0.id) && ($0.lastVisit?.day ?? "9") < cutoff }
        guard let venue = stale.max(by: { ($0.visits.count, $1.lastVisit?.day ?? "") < ($1.visits.count, $0.lastVisit?.day ?? "") }),
              let lastVisit = venue.lastVisit, let firstVisit = venue.firstVisit,
              let lastDate = DayKey.date(from: lastVisit.day, calendar: calendar),
              let firstDate = DayKey.date(from: firstVisit.day, calendar: calendar) else { return nil }
        let n = venue.visits.count
        let ago = ago(from: lastDate, to: now, calendar: calendar)
        let month = monthYear(lastDate, calendar)

        var story: String
        if n == 1 {
            story = "You were at \(venue.name) once, on \(long(lastDate, calendar)), \(ago.text)."
        } else {
            story = "You were last at \(venue.name) on \(long(lastDate, calendar)), \(ago.text). You'd been \(spelled(n)) times in all, the first in \(monthYear(firstDate, calendar))."
        }
        var prints = [visitPrint(lastVisit, calendar)]
        if n > 1 { prints.append(visitPrint(firstVisit, calendar)) }
        var questions = ["What did I do at \(venue.name)?"]
        if let city = venue.city { questions.append("What else did I do in \(city)?") }

        return Insight(
            id: "while|\(venue.id)", kind: .beenAWhile,
            headline: "No \(venue.name) since \(month)",
            summary: "No \(venue.name) since \(month)",
            title: venue.name, story: story, prints: prints,
            stats: [.init(value: "\(n)", label: n == 1 ? "visit" : "visits"),
                    .init(value: String(calendar.component(.year, from: lastDate)), label: "last visit"),
                    .init(value: "\(ago.value)", label: ago.label)],
            questions: questions, day: nil, venueID: venue.id)
    }

    // MARK: Cities and suggestions

    /// Cities by how many days the user spent in them.
    static func cities(_ sightings: [PlaceSighting]) -> [CityTally] {
        var byKey: [String: (tally: CityTally, days: Set<String>)] = [:]
        for s in sightings {
            guard let city = s.city else { continue }
            let key = "\(city)|\(s.place?.country ?? "")"
            var entry = byKey[key] ?? (CityTally(name: city, country: s.place?.country, days: 0, photos: 0,
                                                 lastDay: s.day, coverID: s.photoID), [])
            entry.tally.photos += 1
            entry.days.insert(s.day)
            entry.tally.days = entry.days.count
            if s.day >= entry.tally.lastDay {
                entry.tally.lastDay = s.day
                entry.tally.coverID = s.photoID
            }
            byKey[key] = entry
        }
        return byKey.values.map(\.tally).sorted { ($0.days, $0.photos, $0.lastDay) > ($1.days, $1.photos, $1.lastDay) }
    }

    /// Questions to try on Home, from what's in the library.
    static func suggestions(venues: [Venue], insights: [Insight]) -> [String] {
        var out: [String] = []
        out.append(venues.contains { $0.kind == .food } ? "Where did I eat most this year?" : "Where was I a year ago today?")
        if let first = insights.first(where: { $0.kind == .first && $0.id != "first|oldest" }) {
            let country = first.id.replacingOccurrences(of: "first|", with: "")
            out.append("What was the best day of my trip to \(country)?")
        }
        if let venue = venues.first { out.append("When was I last at \(venue.name)?") }
        out.append("What did I do last weekend?")
        return Array(out.prefix(3))
    }

    // MARK: Helpers

    static func mode(_ values: [Int]) -> (value: Int, share: Double)? {
        guard !values.isEmpty else { return nil }
        var counts: [Int: Int] = [:]
        for v in values { counts[v, default: 0] += 1 }
        let best = counts.max { ($0.value, -$0.key) < ($1.value, -$1.key) }!
        return (best.key, Double(best.value) / Double(values.count))
    }

    static func spelled(_ n: Int) -> String {
        guard n <= 20 else { return n.formatted() }
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: "en")
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n.formatted()) \(noun)s" }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        case 2: "\(items[0]) and \(items[1])"
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }

    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return minutes == 1 ? "a minute" : "\(minutes) minutes" }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours == 1 ? "about an hour" : "about \(hours) hours"
    }

    static func ago(from date: Date, to now: Date, calendar: Calendar) -> (value: Int, label: String, text: String) {
        let c = calendar.dateComponents([.year, .month], from: date, to: now)
        if let years = c.year, years >= 1 {
            return (years, years == 1 ? "year ago" : "years ago", years == 1 ? "a year ago" : "\(years) years ago")
        }
        let months = max(c.month ?? 0, 1)
        return (months, months == 1 ? "month ago" : "months ago", months == 1 ? "a month ago" : "\(months) months ago")
    }

    // Dates in the wording use the calendar's zone, so they agree with the day keys they came from.
    private static func style(_ calendar: Calendar) -> Date.FormatStyle {
        var style = Date.FormatStyle.dateTime
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return style
    }

    static func monthDayYear(_ date: Date, _ calendar: Calendar) -> String {
        date.formatted(style(calendar).month(.wide).day().year())
    }
    static func monthYear(_ date: Date, _ calendar: Calendar) -> String { date.formatted(style(calendar).month(.wide).year()) }
    static func long(_ date: Date, _ calendar: Calendar) -> String {
        date.formatted(style(calendar).weekday(.wide).month(.wide).day().year())
    }
    static func short(_ date: Date, _ calendar: Calendar) -> String {
        date.formatted(style(calendar).weekday(.abbreviated).month(.abbreviated).day().year())
    }
    static func time(_ date: Date, _ calendar: Calendar) -> String {
        var s = Date.FormatStyle(date: .omitted, time: .shortened)
        s.calendar = calendar
        s.timeZone = calendar.timeZone
        return date.formatted(s)
    }

    private static func visitPrint(_ visit: Venue.Visit, _ calendar: Calendar) -> Insight.Print {
        let date = DayKey.date(from: visit.day, calendar: calendar)
        return Insight.Print(photoID: visit.coverID,
                             caption: date.map { String(calendar.component(.year, from: $0)) } ?? "",
                             pageCaption: date.map { short($0, calendar) } ?? "")
    }

    private static func sightingPrint(_ s: PlaceSighting, caption: String, _ calendar: Calendar) -> Insight.Print {
        let page = s.takenAt.map { short($0, calendar) } ?? DayKey.date(from: s.day, calendar: calendar).map { short($0, calendar) } ?? ""
        return Insight.Print(photoID: s.photoID, caption: caption, pageCaption: page)
    }
}

private extension Array where Element == Insight.Print {
    func uniqued() -> [Insight.Print] {
        var seen = Set<String>()
        return filter { seen.insert($0.photoID).inserted }
    }
}
