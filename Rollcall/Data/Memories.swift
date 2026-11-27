import Foundation

/// A short story Claude wrote about one day, with the photos it chose placed between paragraphs.
struct Story: Identifiable, Sendable, Equatable {
    var id: String  // "day:YYYY-MM-DD"
    var day: String
    var title: String
    var body: String  // paragraphs; a line of [[p3]] refs marks where photos go
    var refs: [String: String]  // ref -> photo id
    var model: String
    var createdAt: Date

    static func id(day: String) -> String { "day:\(day)" }

    /// One piece of the story in reading order.
    enum Block: Equatable {
        case text(String)
        case photos([String])  // photo ids
    }

    /// The body as paragraphs and rows of photos. Refs written inside a paragraph go in a row after it.
    var blocks: [Block] {
        var out: [Block] = []
        for paragraph in body.components(separatedBy: "\n\n") {
            let (text, refs) = Asker.extractRefs(paragraph)
            if !text.isEmpty { out.append(.text(text)) }
            let ids = refs.compactMap { self.refs[$0] }
            if !ids.isEmpty { out.append(.photos(ids)) }
        }
        return out
    }

    /// Every photo the story shows, in order.
    var photoIDs: [String] {
        var seen = Set<String>()
        return blocks.flatMap { block -> [String] in
            if case .photos(let ids) = block { return ids }
            return []
        }.filter { seen.insert($0).inserted }
    }

    /// The story as plain text, for sharing.
    var plainText: String {
        let text = blocks.compactMap { block -> String? in
            if case .text(let t) = block { return t.replacingOccurrences(of: "**", with: "") }
            return nil
        }
        return ([title] + text).joined(separator: "\n\n")
    }

    /// Splits Claude's reply into a title (its first line, "# Title") and the body.
    static func parse(_ text: String) -> (title: String, body: String) {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        var title = ""
        if let first = lines.first, first.hasPrefix("#") {
            title = first.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            lines.removeFirst()
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/\n{3,}/#, with: "\n\n")
        return (title.isEmpty ? "A day to remember" : title, body)
    }
}

/// A named place the user has been: a restaurant, café, venue or landmark, with every day they were there.
struct Venue: Identifiable, Sendable, Equatable, Hashable {
    enum Kind: String, Sendable, Hashable { case food, venue, landmark }

    struct Visit: Sendable, Equatable, Hashable, Identifiable {
        var day: String
        var photos: Int
        var first: Date?
        var last: Date?
        var coverID: String
        var id: String { day }
    }

    /// One photo's evidence that the user was at a named place.
    struct Sighting: Sendable {
        var photoID: String
        var day: String
        var takenAt: Date?
        var name: String
        var kind: Kind
        var city: String?
        var category: String?
    }

    var id: String
    var name: String
    var kind: Kind
    var category: String?
    var city: String?
    var visits: [Visit]  // newest first
    var photos: Int

    var lastVisit: Visit? { visits.first }
    var firstVisit: Visit? { visits.last }

    /// "Restaurant", "Café", "Landmark"…
    var label: String {
        if let category = category?.nilIfBlank { return Self.prettyCategory(category) }
        switch kind {
        case .food: return "Food and drink"
        case .venue: return "Venue"
        case .landmark: return "Landmark"
        }
    }

    /// MapKit categories look like "MKPOICategoryRestaurant" or "restaurant".
    static func prettyCategory(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "MKPOICategory", with: "")
        name = name.replacing(#/([a-z])([A-Z])/#) { "\($0.output.1) \($0.output.2)" }
        name = name.replacingOccurrences(of: "_", with: " ")
        return name.prefix(1).uppercased() + name.dropFirst().lowercased()
    }

    /// Groups sightings (oldest first) by name and city into venues, most visited first.
    static func group(_ sightings: [Sighting]) -> [Venue] {
        var byKey: [String: Venue] = [:]
        var order: [String] = []
        for s in sightings {
            let key = "\(s.name.lowercased())|\((s.city ?? "").lowercased())"
            var venue = byKey[key] ?? {
                order.append(key)
                return Venue(id: key, name: s.name, kind: s.kind, category: s.category, city: s.city, visits: [], photos: 0)
            }()
            venue.photos += 1
            if venue.kind == .landmark && s.kind != .landmark { venue.kind = s.kind }
            if venue.category == nil { venue.category = s.category }
            if let i = venue.visits.firstIndex(where: { $0.day == s.day }) {
                venue.visits[i].photos += 1
                venue.visits[i].last = s.takenAt ?? venue.visits[i].last
            } else {
                venue.visits.append(Visit(day: s.day, photos: 1, first: s.takenAt, last: s.takenAt, coverID: s.photoID))
            }
            byKey[key] = venue
        }
        return order.compactMap { byKey[$0] }
            .map { var v = $0; v.visits.reverse(); return v }
            .sorted { ($0.visits.count, $0.lastVisit?.day ?? "") > ($1.visits.count, $1.lastVisit?.day ?? "") }
    }
}
