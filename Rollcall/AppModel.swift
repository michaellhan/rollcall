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

    // Describing
    var captionStats: CaptionStats?
    var usage: [String: ModelUsage] = [:]
    var captionModel = CaptionModel.saved {
        didSet { CaptionModel.saved = captionModel }
    }
    var hasAPIKey = Keychain.apiKey() != nil
    var describing = false
    var describeProgress = DescribeProgress()
    var describeWaiting: String?
    var describeError: String?
    var readingScreenshots = false

    let db: Database?
    private let indexer: Indexer?
    private let namer: PlaceNamer?
    private var namingTask: Task<Void, Never>?
    private let captioner: Captioner?
    private let screenshotReader: ScreenshotReader?
    private var describeTask: Task<Void, Never>?
    private var screenshotTask: Task<Void, Never>?
    private var resumeDescribingOnActive = false

    init() {
        do {
            let db = try Database(url: Database.defaultURL())
            self.db = db
            indexer = Indexer(db: db)
            namer = PlaceNamer(db: db)
            captioner = Captioner(db: db)
            screenshotReader = ScreenshotReader(db: db)
        } catch {
            db = nil
            indexer = nil
            namer = nil
            captioner = nil
            screenshotReader = nil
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
            startReadingScreenshots()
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
            captionStats = try await db.captionStats()
            usage = try await db.usage()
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

    // MARK: Describing

    func saveAPIKey(_ key: String?) {
        Keychain.setAPIKey(key)
        hasAPIKey = Keychain.apiKey() != nil
        if hasAPIKey { describeError = nil }
    }

    /// Starts sending photos to Claude. `limit` describes just that many (the "try a few" button).
    func startDescribing(limit: Int? = nil) {
        guard describeTask == nil, let captioner, let key = Keychain.apiKey() else { return }
        describing = true
        describeError = nil
        describeWaiting = nil
        describeProgress = DescribeProgress()
        UIApplication.shared.isIdleTimerDisabled = true  // the first pass runs with the app open
        let model = captionModel
        describeTask = Task { [weak self] in
            do {
                try await captioner.run(client: ClaudeClient(apiKey: key), model: model, limit: limit) { p in
                    self?.describeProgress = p
                    self?.describeWaiting = nil
                    if (p.described + p.declined + p.failed) % 5 == 0 { Task { await self?.reload() } }
                } onWaiting: { message in
                    self?.describeWaiting = message
                }
            } catch is CancellationError {
            } catch {
                self?.describeError = "\(error)"
            }
            self?.finishDescribing()
        }
    }

    func pauseDescribing() {
        describeTask?.cancel()
    }

    private func finishDescribing() {
        describing = false
        describeWaiting = nil
        describeTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        Task { await reload() }
    }

    /// iOS suspends the app soon after it leaves the screen, so pause and pick up again on return.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            resumeDescribingOnActive = describing
            pauseDescribing()
        case .active:
            if resumeDescribingOnActive {
                resumeDescribingOnActive = false
                Task {
                    while describeTask != nil { try? await Task.sleep(for: .milliseconds(100)) }
                    startDescribing()
                }
            }
        default: break
        }
    }

    private func startReadingScreenshots() {
        guard screenshotTask == nil, let screenshotReader else { return }
        readingScreenshots = true
        screenshotTask = Task { [weak self] in
            await screenshotReader.run { Task { await self?.reload() } }
            self?.readingScreenshots = false
            self?.screenshotTask = nil
        }
    }

    /// Average cost of one photo with `model`: measured once a few have been described, else a guess.
    func costPerPhoto(_ model: CaptionModel) -> (cost: Double, measured: Bool) {
        if let u = usage[model.rawValue], u.requests >= 3 {
            return (u.cost / Double(u.requests), true)
        }
        return (model.cost(input: CaptionModel.guessInputPerPhoto, output: CaptionModel.guessOutputPerPhoto), false)
    }

    var totalSpent: Double { usage.values.reduce(0) { $0 + $1.cost } }
}
