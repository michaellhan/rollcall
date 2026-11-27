import Foundation

/// One finished question and answer as saved in the `chats` table. Photos are kept as ids and looked up again
/// when the chat is opened, so a photo deleted from the library just drops out.
struct SavedTurn: Codable, Sendable, Equatable {
    var question: String
    var answer: String?
    var photoIDs: [String]
    var cost: Double
    var error: String?
}

/// What an Asker needs to carry on a conversation: the exact messages sent and received (append-only, see
/// Asker), the system prompt they were sent with, and which photo each ref (p1, p2…) stands for.
struct AskerState: Sendable, Equatable {
    var system: String?
    var messages: Data  // JSON array of API messages
    var refs: [String: String]  // ref -> photo id
}

/// A whole saved chat.
struct SavedChat: Sendable, Equatable {
    var id: Int64?
    var title: String
    var model: String
    var state: AskerState
    var turns: [SavedTurn]
}

/// A row in the chat history list.
struct ChatSummary: Identifiable, Sendable, Equatable {
    var id: Int64
    var title: String
    var updatedAt: Date
    var turns: Int
}

extension SavedChat {
    /// The title is the first question, shortened.
    static func title(for question: String) -> String {
        let line = question.split(whereSeparator: \.isNewline).first.map(String.init) ?? question
        return line.count > 60 ? String(line.prefix(57)).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}
