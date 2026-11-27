import SwiftUI

/// Chat with Claude about the photo library. Claude searches the on-device index with tools.
struct AskView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var selected: DayPhoto?
    @State private var showingHistory = false
    @FocusState private var typing: Bool

    private let suggestions = [
        "Where was I a year ago today?",
        "What did I eat last weekend?",
        "When was I last at the beach?",
        "What restaurants did I go to most this year?",
    ]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if model.chat.isEmpty { intro }
                    ForEach(model.chat) { turn in
                        TurnView(turn: turn) { selected = $0 }
                            .id(turn.id)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.chat) {
                if let last = model.chat.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { inputBar }
        .navigationTitle("Ask")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("History", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                    .disabled(model.savedChats.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    @Bindable var model = model
                    Picker("Model", selection: $model.chatModel) {
                        ForEach(CaptionModel.allCases) { Text($0.name).tag($0) }
                    }
                    Button("New chat", systemImage: "square.and.pencil") { model.newChat() }
                        .disabled(model.asking || model.chat.isEmpty)
                } label: {
                    Label("Options", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showingHistory) {
            ChatHistoryView { id in
                showingHistory = false
                Task { await model.openChat(id) }
            }
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
        .task {
            // Test hooks: `-openChat 3` opens saved chat 3; `-ask "where was I on 2012-08-08?"` asks one.
            let openID = UserDefaults.standard.integer(forKey: "openChat")
            if openID > 0, model.chat.isEmpty { await model.openChat(Int64(openID)) }
            if let question = UserDefaults.standard.string(forKey: "ask"), model.chat.isEmpty { model.ask(question) }
        }
    }

    @ViewBuilder private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask anything about your photos: where you were, what you ate, when you last did something.")
                .foregroundStyle(.secondary)
            if model.hasAPIKey {
                ForEach(suggestions, id: \.self) { question in
                    Button {
                        model.ask(question)
                    } label: {
                        Text(question)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color(.secondarySystemBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if let s = model.captionStats, s.cameraDone < s.cameraTotal {
                    Text("\(s.cameraDone.formatted()) of \(s.cameraTotal.formatted()) photos are described so far. The rest can be found by date and place only.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                NavigationLink("Add your Claude API key first", value: "describe")
            }
            if !model.savedChats.isEmpty {
                Text("Recent chats")
                    .font(.headline)
                    .padding(.top, 12)
                ForEach(model.savedChats.prefix(5)) { saved in
                    Button {
                        Task { await model.openChat(saved.id) }
                    } label: {
                        ChatRow(chat: saved)
                    }
                    .buttonStyle(.plain)
                }
                if model.savedChats.count > 5 {
                    Button("All chats") { showingHistory = true }
                }
            }
        }
    }

    private var inputBar: some View {
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about your photos", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($typing)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
                    .onSubmit(send)
                if model.asking {
                    Button { model.stopAsking() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 32))
                    }
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || !model.hasAPIKey)
                }
            }
            if model.chatCost > 0 {
                Text("This chat: \(dollars(model.chatCost)) with \(model.chatModel.name)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        guard !model.asking else { return }
        model.ask(draft)
        draft = ""
    }
}

/// Every saved chat, newest first. Swipe to delete.
private struct ChatHistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onOpen: (Int64) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.savedChats) { saved in
                    Button { onOpen(saved.id) } label: { ChatRow(chat: saved) }
                        .buttonStyle(.plain)
                        .listRowBackground(saved.id == model.chatID ? Color.accentColor.opacity(0.12) : nil)
                }
                .onDelete { offsets in
                    let ids = offsets.map { model.savedChats[$0].id }
                    Task { for id in ids { await model.deleteChat(id) } }
                }
            }
            .overlay {
                if model.savedChats.isEmpty { ContentUnavailableView("No saved chats", systemImage: "bubble.left") }
            }
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct ChatRow: View {
    let chat: ChatSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(chat.title).lineLimit(1)
            Text("\(chat.updatedAt.formatted(.relative(presentation: .named))) · \(chat.turns) \(chat.turns == 1 ? "question" : "questions")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct TurnView: View {
    let turn: ChatTurn
    let onSelect: (DayPhoto) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 48)
                Text(turn.question)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
            }
            if let answer = turn.answer {
                Text(Self.markdown(answer.text))
                    .textSelection(.enabled)
                if !answer.photos.isEmpty {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(answer.photos) { photo in
                            PhotoThumb(photo: photo)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                                .onTapGesture { onSelect(photo) }
                        }
                    }
                }
            }
            if let status = turn.status {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let error = turn.error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text,
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
