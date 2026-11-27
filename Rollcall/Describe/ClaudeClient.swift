import Foundation

enum ClaudeError: Error, Equatable, CustomStringConvertible {
    /// 401: the key is wrong or revoked.
    case badKey
    /// 400/403/404/413: the request itself was rejected (low credit balance, no access to the model…).
    case rejected(Int, String)
    /// 429, 5xx, 529 or a network failure: worth retrying after a pause.
    case transient(String, retryAfter: TimeInterval?)
    /// The answer wasn't the JSON we asked for.
    case badAnswer(String)

    var description: String {
        switch self {
        case .badKey: return "Anthropic didn't accept the API key. Check it in Describe settings."
        case let .rejected(code, message): return "Anthropic refused the request (\(code)): \(message)"
        case let .transient(message, _): return message
        case let .badAnswer(message): return "Unexpected answer: \(message)"
        }
    }
}

/// What came back for one photo.
enum CaptionAnswer: Sendable, Equatable {
    case described(PhotoDescription, model: String, usage: TokenUsage)
    /// Claude (and its fallback, where there is one) declined to describe the photo.
    case declined(model: String, usage: TokenUsage)
}

/// The Claude API over plain URLSession (there's no official Swift SDK).
struct ClaudeClient: Sendable {
    let apiKey: String
    var session: URLSession = .shared
    var base = URL(string: "https://api.anthropic.com/v1/")!

    static let system = """
        You describe photos from one person's camera roll so they can find them later by asking things like \
        "what did I eat in Boston last spring?" or "show me sunsets from the beach". Be concrete and specific: \
        name dishes and drinks, landmarks, kinds of places, activities and notable objects. Never guess who a \
        person is. Use the date and place you're given as context, but describe only what the photo shows.
        """

    /// The Messages request for one photo. `forBatch` leaves out `fallbacks`, which the Batches API rejects.
    func requestBody(jpeg: Data, job: CaptionJob, model: CaptionModel, forBatch: Bool = false) -> [String: Any] {
        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": 2048,
            "system": Self.system,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "image",
                     "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]],
                    ["type": "text", "text": "\(job.context) Describe this photo."],
                ],
            ]],
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": PhotoDescription.schema],
            ],
        ]
        if !model.hasServerFallback {
            body["thinking"] = ["type": "disabled"]  // Haiku: a caption doesn't need thinking
        } else if !forBatch {
            body["fallbacks"] = "default"
        }
        return body
    }

    func describe(jpeg: Data, job: CaptionJob, model: CaptionModel) async throws -> CaptionAnswer {
        let data = try await messages(requestBody(jpeg: jpeg, job: job, model: model))
        return try Self.parse(data, requested: model)
    }

    /// POST /v1/messages. Sends the fallback beta header when the body asks for fallbacks.
    func messages(_ body: [String: Any]) async throws -> Data {
        var request = makeRequest("messages", method: "POST")
        if body["fallbacks"] != nil {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(request)
    }

    func makeRequest(_ path: String, method: String = "GET", timeout: TimeInterval = 120) -> URLRequest {
        let url = path.hasPrefix("https://") ? URL(string: path)! : base.appendingPathComponent(path)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        return request
    }

    /// Sends a request (or uploads `file` as its body) and returns the body of a 200, else a ClaudeError.
    func send(_ request: URLRequest, uploading file: URL? = nil) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            if let file {
                (data, response) = try await session.upload(for: request, fromFile: file)
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ClaudeError.transient("Network: \(error.localizedDescription)", retryAfter: nil)
        }
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200 else {
            let retryAfter = http?.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init)
            throw Self.error(status: http?.statusCode ?? 0, body: data, retryAfter: retryAfter)
        }
        return data
    }

    static func error(status: Int, body: Data, retryAfter: TimeInterval?) -> ClaudeError {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let message = (json?["error"] as? [String: Any])?["message"] as? String
            ?? String(data: body.prefix(300), encoding: .utf8) ?? ""
        switch status {
        case 401: return .badKey
        case 429: return .transient("Rate limited by Anthropic; waiting.", retryAfter: retryAfter)
        case 500...599: return .transient("Anthropic is busy (\(status)); waiting.", retryAfter: retryAfter)
        default: return .rejected(status, message)
        }
    }

    static func parse(_ data: Data, requested: CaptionModel) throws -> CaptionAnswer {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ClaudeError.badAnswer("not JSON")
        }
        // Usage is booked under the model we asked for. A rare refusal rescued by the fallback model is
        // billed at that model's rates, which are close enough for a running estimate.
        let model = requested.rawValue
        let usage = TokenUsage(json: json["usage"] as? [String: Any])
        let stop = json["stop_reason"] as? String
        if stop == "refusal" { return .declined(model: model, usage: usage) }
        if stop == "max_tokens" { throw ClaudeError.badAnswer("ran out of tokens") }
        let blocks = json["content"] as? [[String: Any]] ?? []
        guard let text = blocks.last(where: { $0["type"] as? String == "text" })?["text"] as? String else {
            throw ClaudeError.badAnswer("no text block (stop: \(stop ?? "none"))")
        }
        do {
            let description = try JSONDecoder().decode(PhotoDescription.self, from: Data(text.utf8))
            return .described(description, model: model, usage: usage)
        } catch {
            throw ClaudeError.badAnswer("couldn't read the description JSON")
        }
    }
}
