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
    /// True when the key came from the app (pasted or typed), not the built-in test key.
    var hasSavedKey = Keychain.savedKey() != nil
    var describing = false
    var describeProgress = DescribeProgress()
    var describeWaiting: String?
    var describeError: String?
    var readingScreenshots = false
    var findingRestaurants = false

    // Overnight batches
    var batches: [BatchInfo] = []
    var batchStatus: String?  // while preparing, uploading or collecting
    var batchError: String?
    var batchWorking: Bool { batchTask != nil }

    // Ask
    var chatModel = CaptionModel.savedChat {
        didSet { CaptionModel.savedChat = chatModel }
    }
    var chat: [ChatTurn] = []
    var asking: Bool { askTask != nil }
    /// The saved chat on screen (nil until its first answer is saved).
    var chatID: Int64?
    var savedChats: [ChatSummary] = []

    let db: Database?
    private let indexer: Indexer?
    private let namer: PlaceNamer?
    private var namingTask: Task<Void, Never>?
    private let captioner: Captioner?
    private let screenshotReader: ScreenshotReader?
    private var describeTask: Task<Void, Never>?
    private var screenshotTask: Task<Void, Never>?
    private var resumeDescribingOnActive = false
    private let restaurantFinder: RestaurantFinder?
    private var restaurantTask: Task<Void, Never>?
    private let batchRunner: BatchRunner?
    private var batchTask: Task<Void, Never>?
    private let asker: Asker?
    private var askTask: Task<Void, Never>?

    init() {
        do {
            let db = try Database(url: Database.defaultURL())
            self.db = db
            indexer = Indexer(db: db)
            namer = PlaceNamer(db: db)
            captioner = Captioner(db: db)
            screenshotReader = ScreenshotReader(db: db)
            restaurantFinder = RestaurantFinder(db: db)
            batchRunner = BatchRunner(db: db)
            asker = Asker(db: db)
        } catch {
            db = nil
            indexer = nil
            namer = nil
            captioner = nil
            screenshotReader = nil
            restaurantFinder = nil
            batchRunner = nil
            asker = nil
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
            startFindingRestaurants()
            if !batches.isEmpty { collectBatches() }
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
            batches = try await db.openBatches()
            savedChats = try await db.chats()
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
        hasSavedKey = Keychain.savedKey() != nil
        if hasAPIKey { describeError = nil }
    }

    /// Starts sending photos to Claude. `limit` describes just that many (the "try a few" button).
    func startDescribing(limit: Int? = nil) {
        guard describeTask == nil, batchTask == nil, let captioner, let key = Keychain.apiKey() else { return }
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
        Task {
            await reload()
            startFindingRestaurants()
        }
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

    /// Average cost of one live photo with `model`: measured once a few have been described, else a guess.
    func costPerPhoto(_ model: CaptionModel) -> (cost: Double, measured: Bool) {
        if let u = usage[model.rawValue], u.requests >= 3 {
            return (u.cost / Double(u.requests), true)
        }
        if let u = usage["batch/\(model.rawValue)"], u.requests >= 3 {
            return (u.cost * 2 / Double(u.requests), true)  // batch prices are half
        }
        return (model.cost(input: CaptionModel.guessInputPerPhoto, output: CaptionModel.guessOutputPerPhoto), false)
    }

    var totalSpent: Double { usage.values.reduce(0) { $0 + $1.cost } }

    // MARK: Restaurants

    private func startFindingRestaurants() {
        guard restaurantTask == nil, let restaurantFinder else { return }
        findingRestaurants = true
        restaurantTask = Task { [weak self] in
            await restaurantFinder.run { Task { await self?.reload() } }
            self?.findingRestaurants = false
            self?.restaurantTask = nil
        }
    }

    // MARK: Overnight batches

    /// Prepares and uploads every remaining photo as half-price batches. The app must stay open until
    /// the upload finishes; results are collected the next time it opens.
    func submitBatches(limit: Int? = nil) {
        guard batchTask == nil, !describing, let batchRunner, let key = Keychain.apiKey() else { return }
        batchError = nil
        UIApplication.shared.isIdleTimerDisabled = true
        let model = captionModel
        batchTask = Task { [weak self] in
            do {
                let sent = try await batchRunner.submit(client: ClaudeClient(apiKey: key), model: model, limit: limit) {
                    self?.batchStatus = $0
                }
                self?.batchStatus = sent == 0 ? nil : "Sent \(sent.formatted()) photos"
            } catch is CancellationError {
                self?.batchStatus = nil
            } catch {
                self?.batchError = "\(error)"
            }
            self?.finishBatchTask()
        }
    }

    /// Checks open batches and saves the results of finished ones.
    func collectBatches() {
        guard batchTask == nil, let batchRunner, let key = Keychain.apiKey() else { return }
        batchError = nil
        batchTask = Task { [weak self] in
            do {
                let described = try await batchRunner.collect(client: ClaudeClient(apiKey: key)) {
                    self?.batchStatus = $0
                }
                self?.batchStatus = described > 0 ? "Saved \(described.formatted()) descriptions" : nil
            } catch is CancellationError {
            } catch {
                self?.batchError = "\(error)"
            }
            self?.finishBatchTask()
            self?.startFindingRestaurants()
        }
    }

    func cancelBatchUpload() {
        batchTask?.cancel()
    }

    private func finishBatchTask() {
        batchTask = nil
        UIApplication.shared.isIdleTimerDisabled = describing
        Task { await reload() }
    }

    // MARK: Ask

    func ask(_ question: String) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, askTask == nil, let asker, let key = Keychain.apiKey() else { return }
        let turn = ChatTurn(question: question)
        chat.append(turn)
        let model = chatModel
        askTask = Task { [weak self] in
            do {
                let answer = try await asker.ask(question, client: ClaudeClient(apiKey: key), model: model) { status in
                    self?.updateTurn(turn.id) { $0.status = status }
                }
                self?.updateTurn(turn.id) {
                    $0.answer = answer
                    $0.status = nil
                }
            } catch is CancellationError {
                self?.updateTurn(turn.id) {
                    $0.error = "Stopped."
                    $0.status = nil
                }
            } catch {
                self?.updateTurn(turn.id) {
                    $0.error = "\(error)"
                    $0.status = nil
                }
            }
            await self?.saveChat()
            self?.askTask = nil
            Task { await self?.reload() }
        }
    }

    /// Saves the chat on screen after each answer. A chat is only stored once something was answered, so a
    /// first question that failed (say, a bad key) doesn't fill the history.
    private func saveChat() async {
        guard let db, let asker, let first = chat.first else { return }
        let turns = chat.filter { $0.answer != nil || $0.error != nil }.map { turn in
            SavedTurn(question: turn.question, answer: turn.answer?.text,
                      photoIDs: turn.answer?.photos.map(\.id) ?? [], cost: turn.answer?.cost ?? 0, error: turn.error)
        }
        guard chatID != nil || turns.contains(where: { $0.answer != nil }) else { return }
        let saved = SavedChat(id: chatID, title: SavedChat.title(for: first.question), model: chatModel.rawValue,
                              state: await asker.state(), turns: turns)
        do {
            chatID = try await db.saveChat(saved)
            savedChats = try await db.chats()
        } catch {
            lastError = "Couldn't save the chat: \(error)"
        }
    }

    /// Opens a saved chat so it can be read and carried on.
    func openChat(_ id: Int64) async {
        guard askTask == nil, let db, let asker else { return }
        do {
            guard let saved = try await db.chat(id: id) else { return }
            let photos = try await db.photos(ids: saved.turns.flatMap(\.photoIDs))
            try await asker.restore(saved.state)
            chat = saved.turns.map { turn in
                var t = ChatTurn(question: turn.question)
                if let text = turn.answer {
                    t.answer = AskAnswer(text: text, photos: turn.photoIDs.compactMap { photos[$0] }, cost: turn.cost)
                }
                t.error = turn.error
                return t
            }
            chatID = id
            if let model = CaptionModel(rawValue: saved.model) { chatModel = model }
        } catch {
            lastError = "Couldn't open the chat: \(error)"
        }
    }

    func deleteChat(_ id: Int64) async {
        guard let db else { return }
        if chatID == id {
            guard askTask == nil else { return }
            newChat()
        }
        try? await db.deleteChat(id: id)
        savedChats = (try? await db.chats()) ?? savedChats.filter { $0.id != id }
    }

    func stopAsking() {
        askTask?.cancel()
    }

    func newChat() {
        guard askTask == nil else { return }
        chat = []
        chatID = nil
        Task { await asker?.reset() }
    }

    private func updateTurn(_ id: UUID, _ change: (inout ChatTurn) -> Void) {
        guard let i = chat.firstIndex(where: { $0.id == id }) else { return }
        change(&chat[i])
    }

    var chatCost: Double { chat.compactMap(\.answer?.cost).reduce(0, +) }
}

struct ChatTurn: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var answer: AskAnswer?
    var status: String?
    var error: String?
}
