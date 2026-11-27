import Observation
import Photos
import SwiftUI

@MainActor @Observable
final class AppModel {
    var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    var stats: LibraryStats?
    var days: [DaySummary] = []
    var places: [String: Place] = [:]
    var syncing = false
    var syncProgress: SyncProgress?
    var lastSync: SyncResult?
    var naming = false
    var lastError: String?

    let db: Database?
    private let indexer: Indexer?
    private let namer: PlaceNamer?
    private var namingTask: Task<Void, Never>?

    init() {
        do {
            let db = try Database(url: Database.defaultURL())
            self.db = db
            indexer = Indexer(db: db)
            namer = PlaceNamer(db: db)
        } catch {
            db = nil
            indexer = nil
            namer = nil
            lastError = "Couldn't open the index: \(error)"
        }
    }

    func requestAccess() async {
        access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await refreshAll()
    }

    /// Shows the saved index right away, then catches it up with the library and keeps naming places.
    func refreshAll() async {
        access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        await reload()
        guard access == .authorized else { return }
        await sync()
    }

    func sync() async {
        guard let indexer, !syncing else { return }
        syncing = true
        defer {
            syncing = false
            syncProgress = nil
        }
        do {
            lastSync = try await indexer.sync { [weak self] p in self?.syncProgress = p }
            await reload()
            startNaming()
        } catch {
            lastError = "Indexing failed: \(error)"
        }
    }

    private func startNaming() {
        guard namingTask == nil, let namer else { return }
        naming = true
        namingTask = Task { [weak self] in
            await namer.run { [weak self] in
                Task { await self?.reload() }
            }
            self?.naming = false
            self?.namingTask = nil
        }
    }

    func reload() async {
        guard let db else { return }
        do {
            stats = try await db.stats()
            days = try await db.days()
            places = try await db.allPlaces()
        } catch {
            lastError = "Couldn't read the index: \(error)"
        }
    }

    /// The day with photos closest to `date`.
    func nearestDay(to date: Date) -> String? {
        let key = DayKey.key(for: date)
        if days.contains(where: { $0.id == key }) { return key }
        return days.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.id
    }
}
