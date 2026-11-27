import CoreLocation
import Photos

struct SyncProgress: Sendable, Equatable {
    var phase: String
    var done: Int
    var total: Int
}

struct SyncResult: Sendable, Equatable {
    var total = 0
    var added = 0
    var updated = 0
    var removed = 0
}

/// Mirrors the photo library's metadata into the database: adds new photos, updates edited ones,
/// drops deleted ones. Reads metadata only, never image data, so a full pass takes seconds.
actor Indexer {
    private let db: Database

    init(db: Database) {
        self.db = db
    }

    func sync(progress: @escaping @Sendable @MainActor (SyncProgress) -> Void) async throws -> SyncResult {
        // Days are computed in the device's time zone; recompute them all if it changed.
        let timeZone = TimeZone.current.identifier
        let timeZoneChanged = try await db.meta("timezone") != timeZone
        let known = try await db.existingIndex()

        let assets = PHAsset.fetchAssets(with: PHFetchOptions())
        let total = assets.count
        var result = SyncResult(total: total)
        var seen = Set<String>(minimumCapacity: total)
        var pending: [PhotoRow] = []
        let calendar = Calendar.current

        await progress(SyncProgress(phase: "Reading library", done: 0, total: total))
        for i in 0..<total {
            let asset = assets.object(at: i)
            let id = asset.localIdentifier
            seen.insert(id)
            let modified = asset.modificationDate?.timeIntervalSince1970 ?? 0
            if let previous = known[id] {
                if !timeZoneChanged && abs(previous - modified) < 0.5 { continue }
                result.updated += 1
            } else {
                result.added += 1
            }
            pending.append(Self.row(for: asset, calendar: calendar))
            if pending.count >= 1000 {
                try await db.upsert(pending)
                pending.removeAll(keepingCapacity: true)
                await progress(SyncProgress(phase: "Indexing", done: i + 1, total: total))
            }
        }
        if !pending.isEmpty { try await db.upsert(pending) }

        let gone = known.keys.filter { !seen.contains($0) }
        if !gone.isEmpty { try await db.delete(ids: gone) }
        result.removed = gone.count

        try await db.setMeta("timezone", timeZone)
        try await db.setMeta("lastSync", String(Date().timeIntervalSince1970))
        return result
    }

    private static func row(for asset: PHAsset, calendar: Calendar) -> PhotoRow {
        var row = PhotoRow(
            id: asset.localIdentifier,
            takenAt: asset.creationDate,
            day: asset.creationDate.map { DayKey.key(for: $0, calendar: calendar) },
            modifiedAt: asset.modificationDate,
            media: asset.mediaType.rawValue,
            subtypes: Int(asset.mediaSubtypes.rawValue),
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            isFavorite: asset.isFavorite,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            duration: asset.duration)
        if let c = asset.location?.coordinate, CLLocationCoordinate2DIsValid(c),
           !(c.latitude == 0 && c.longitude == 0) {
            let cell = PlaceGrid.cell(lat: c.latitude, lon: c.longitude)
            row.lat = c.latitude
            row.lon = c.longitude
            row.placeKey = cell.key
            row.placeLat = cell.lat
            row.placeLon = cell.lon
        }
        return row
    }
}
