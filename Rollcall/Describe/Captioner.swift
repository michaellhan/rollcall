import Foundation
import UIKit

struct DescribeProgress: Sendable, Equatable {
    var described = 0
    var declined = 0
    var failed = 0
    var lastCaption: String?
}

/// Sends camera photos to Claude, a few at a time, and saves what comes back.
actor Captioner {
    private let db: Database

    init(db: Database) {
        self.db = db
    }

    private enum Outcome: Sendable {
        case described(String)
        case declined
        case failed
    }

    /// Describes photos newest first until none are left, `limit` photos have been sent, or the task is
    /// cancelled. Throws on problems that would fail every photo (bad key, no credit, network down for minutes).
    func run(client: ClaudeClient, model: CaptionModel, limit: Int? = nil, concurrency: Int = 4,
             onUpdate: @escaping @Sendable @MainActor (DescribeProgress) -> Void,
             onWaiting: @escaping @Sendable @MainActor (String?) -> Void) async throws {
        var progress = DescribeProgress()
        let db = db
        try await withThrowingTaskGroup(of: (String, Outcome).self) { group in
            var buffer: [CaptionJob] = []
            var skip = Set<String>()  // in flight, or already failed once this run
            var inFlight = 0
            var launched = 0
            var exhausted = false
            while true {
                while inFlight < concurrency, !exhausted, launched < (limit ?? .max) {
                    if buffer.isEmpty {
                        buffer = try await db.photosNeedingCaptions(limit: 40, excluding: skip)
                        if buffer.isEmpty {
                            exhausted = true
                            break
                        }
                    }
                    let job = buffer.removeFirst()
                    guard !skip.contains(job.id) else { continue }
                    skip.insert(job.id)
                    inFlight += 1
                    launched += 1
                    group.addTask {
                        let outcome = try await Self.process(job, client: client, model: model, db: db) { message in
                            Task { @MainActor in onWaiting(message) }
                        }
                        return (job.id, outcome)
                    }
                }
                guard let (_, outcome) = try await group.next() else { break }
                inFlight -= 1
                switch outcome {
                case let .described(caption):
                    progress.described += 1
                    progress.lastCaption = caption
                case .declined: progress.declined += 1
                case .failed: progress.failed += 1
                }
                let snapshot = progress
                await onUpdate(snapshot)
            }
        }
    }

    private static func process(_ job: CaptionJob, client: ClaudeClient, model: CaptionModel, db: Database,
                                waiting: @escaping @Sendable (String?) -> Void) async throws -> Outcome {
        guard let jpeg = await ImageLoader.jpeg(id: job.id, longEdge: 768, quality: 0.7) else {
            try await db.markDescribeFailed(job.id, "Couldn't load the photo")
            return .failed
        }
        var delay: TimeInterval = 2
        for attempt in 1...6 {
            try Task.checkCancellation()
            do {
                switch try await client.describe(jpeg: jpeg, job: job, model: model) {
                case let .described(description, model, usage):
                    try await db.saveCaption(job.id, description, model: model, usage: usage)
                    if attempt > 1 { waiting(nil) }
                    return .described(description.caption)
                case let .declined(model, usage):
                    try await db.saveRefusal(job.id, model: model, usage: usage)
                    return .declined
                }
            } catch let ClaudeError.transient(message, retryAfter) {
                if attempt == 6 { throw ClaudeError.transient(message, retryAfter: retryAfter) }
                waiting(message)
                try await Task.sleep(for: .seconds(retryAfter ?? delay))
                delay = min(delay * 2, 60)
            } catch let ClaudeError.badAnswer(message) {
                try await db.markDescribeFailed(job.id, message)
                return .failed
            }
        }
        return .failed
    }
}

/// Reads the text in screenshots on the phone with Vision. Free, so it runs on its own after each sync.
actor ScreenshotReader {
    private let db: Database

    init(db: Database) {
        self.db = db
    }

    func run(onUpdate: @escaping @Sendable @MainActor () -> Void) async {
        var sinceUpdate = 0
        while !Task.isCancelled {
            guard let ids = try? await db.screenshotsNeedingText(limit: 20), !ids.isEmpty else { break }
            for id in ids {
                if Task.isCancelled { break }
                if let image = await ImageLoader.image(id: id, pixels: CGSize(width: 2400, height: 2400),
                                                       contentMode: .aspectFit, exact: true)?.cgImage,
                   let text = try? await TextReader.read(image) {
                    try? await db.saveScreenshotText(id, text)
                } else {
                    try? await db.markDescribeFailed(id, "Couldn't read the screenshot")
                }
                sinceUpdate += 1
                if sinceUpdate >= 10 {
                    sinceUpdate = 0
                    await onUpdate()
                }
            }
        }
        await onUpdate()
    }
}
