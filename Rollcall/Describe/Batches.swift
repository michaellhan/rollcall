import Foundation

struct BatchInfo: Sendable, Identifiable, Equatable {
    var id: String
    var model: String
    var createdAt: Date
    var count: Int
    var status: String
}

/// Overnight mode: sends photos through the Message Batches API at half price. Anthropic answers within
/// 24 hours (usually under one); the app collects the results whenever it next opens.
actor BatchRunner {
    private let db: Database

    init(db: Database) {
        self.db = db
    }

    /// Prepares and uploads batches of `perBatch` photos until none are left, `limit` are sent, or the task is
    /// cancelled. Each photo is about 100 KB, so 400 keeps an upload near 40 MB (the API allows 256 MB).
    /// Returns how many photos were sent.
    func submit(client: ClaudeClient, model: CaptionModel, limit: Int? = nil, perBatch: Int = 400,
                onProgress: @escaping @Sendable @MainActor (String) -> Void) async throws -> Int {
        var sent = 0
        var skip = Set<String>()
        let limit = limit ?? .max
        while sent < limit {
            try Task.checkCancellation()
            let jobs = try await db.photosNeedingCaptions(limit: min(perBatch, limit - sent), excluding: skip)
            if jobs.isEmpty { break }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("batch-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data(#"{"requests":["#.utf8))
            var included: [String] = []
            for job in jobs {
                try Task.checkCancellation()
                skip.insert(job.id)
                await onProgress("Preparing photo \((sent + included.count + 1).formatted())…")
                guard let jpeg = await ImageLoader.jpeg(id: job.id, longEdge: 768, quality: 0.7) else {
                    try await db.markDescribeFailed(job.id, "Couldn't load the photo")
                    continue
                }
                let item: [String: Any] = [
                    "custom_id": "p\(job.rowid)",
                    "params": client.requestBody(jpeg: jpeg, job: job, model: model, forBatch: true),
                ]
                if !included.isEmpty { try handle.write(contentsOf: Data(",".utf8)) }
                try handle.write(contentsOf: JSONSerialization.data(withJSONObject: item))
                included.append(job.id)
            }
            try handle.write(contentsOf: Data("]}".utf8))
            try handle.close()
            if included.isEmpty { continue }

            await onProgress("Uploading \(included.count.formatted()) photos…")
            let request = client.makeRequest("messages/batches", method: "POST", timeout: 900)
            let data = try await client.send(request, uploading: file)
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let id = json["id"] as? String else {
                throw ClaudeError.badAnswer("no batch id")
            }
            try await db.saveBatch(id: id, model: model.rawValue, photoIDs: included)
            sent += included.count
        }
        return sent
    }

    /// Checks each open batch and saves the results of finished ones. Returns photos described.
    func collect(client: ClaudeClient, onProgress: @escaping @Sendable @MainActor (String) -> Void) async throws -> Int {
        var described = 0
        for batch in try await db.openBatches() {
            let data = try await client.send(client.makeRequest("messages/batches/\(batch.id)"))
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw ClaudeError.badAnswer("unreadable batch status")
            }
            let counts = json["request_counts"] as? [String: Any] ?? [:]
            let done = ["succeeded", "errored", "canceled", "expired"].reduce(0) { $0 + (counts[$1] as? Int ?? 0) }
            guard json["processing_status"] as? String == "ended", let resultsURL = json["results_url"] as? String
            else {
                try await db.setBatchStatus(batch.id, "\(done.formatted()) of \(batch.count.formatted()) done")
                continue
            }
            await onProgress("Saving results…")
            let model = CaptionModel(rawValue: batch.model) ?? .opus
            let (bytes, response) = try await client.session.bytes(for: client.makeRequest(resultsURL, timeout: 600))
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw ClaudeClient.error(status: http.statusCode, body: Data(), retryAfter: nil)
            }
            for try await line in bytes.lines {
                if try await saveResult(line, batch: batch.id, model: model) { described += 1 }
            }
            try await db.finishBatch(batch.id)
        }
        return described
    }

    /// Saves one line of a batch's results (JSONL). Returns true when a photo got a description.
    func saveResult(_ line: String, batch: String, model: CaptionModel) async throws -> Bool {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              let customID = json["custom_id"] as? String, let rowid = Int(customID.dropFirst()),
              let photo = try await db.photoID(rowid: rowid, batch: batch),
              let result = json["result"] as? [String: Any] else { return false }
        let usageKey = "batch/\(model.rawValue)"
        switch result["type"] as? String {
        case "succeeded":
            guard let message = result["message"] else { return false }
            do {
                switch try ClaudeClient.parse(JSONSerialization.data(withJSONObject: message), requested: model) {
                case let .described(description, modelID, usage):
                    try await db.saveCaption(photo, description, model: modelID, usage: usage, usageKey: usageKey)
                    return true
                case let .declined(modelID, usage):
                    try await db.saveRefusal(photo, model: modelID, usage: usage, usageKey: usageKey)
                }
            } catch let ClaudeError.badAnswer(message) {
                try await db.markDescribeFailed(photo, message)
            }
        case "errored":
            // A malformed request won't succeed on a retry; anything else goes back in the queue.
            if "\(result["error"] ?? "")".contains("invalid_request") {
                try await db.markDescribeFailed(photo, "Anthropic rejected the request")
            }
        default:
            break  // canceled or expired: back in the queue when the batch is finished
        }
        return false
    }
}
