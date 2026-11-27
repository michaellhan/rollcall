import SwiftUI

/// Chat with Claude about the photo library. Claude searches the on-device index with tools and answers in
/// words, with the photos that prove it underneath as prints.
struct AskView: View {
    /// True when pushed onto another screen (`AskPage`) rather than shown as the Ask tab.
    var pushed = false
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var selected: DayPhoto?
    @State private var showingHistory = false
    @FocusState private var typing: Bool

    private let suggestions = [
        "Where was I a year ago today?",
        "What did I eat last weekend?",
        "When was I last at the beach?",
        "Which restaurants do I go back to most?",
    ]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if model.chat.isEmpty { intro }
                    ForEach(model.chat) { turn in
                        TurnView(turn: turn, isLast: turn.id == model.chat.last?.id) { selected = $0 }
                            .id(turn.id)
                            .transition(.opacity.combined(with: .offset(y: 12)))
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .animation(Theme.ease, value: model.chat)
            }
            .scrollDismissesKeyboard(.interactively)
            // Tapping anywhere in the conversation puts the keyboard away.
            .simultaneousGesture(TapGesture().onEnded { typing = false })
            .onChange(of: model.chat) {
                if let last = model.chat.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .paper()
        .safeAreaInset(edge: .bottom) { inputBar }
        .navigationTitle("Ask")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Pushed, the leading side belongs to the back button, so both actions sit on the right.
            ToolbarItemGroup(placement: pushed ? .topBarTrailing : .topBarLeading) {
                if !model.chat.isEmpty {
                    Button("New chat", systemImage: "square.and.pencil") { model.newChat() }
                        .disabled(model.asking)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Past chats", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                    .disabled(model.savedChats.isEmpty)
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
        .onChange(of: model.focusAsk, initial: true) { _, focus in
            // Only the Ask on screen takes the keyboard: a pushed page, or the tab while it's showing.
            if focus, pushed || model.tab == .ask {
                typing = true
                model.focusAsk = false
            }
        }
        .task {
            guard !pushed else { return }
            // Test hooks: `-openChat 3` opens saved chat 3; `-ask "where was I on 2012-08-08?"` asks one.
            let openID = UserDefaults.standard.integer(forKey: "openChat")
            if openID > 0, model.chat.isEmpty { await model.openChat(Int64(openID)) }
            if let question = UserDefaults.standard.string(forKey: "ask"), model.chat.isEmpty { model.ask(question) }
        }
    }

    @ViewBuilder private var intro: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ask your camera roll anything")
                    .font(Theme.serif(.largeTitle, bold: true))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Where you were, what you ate, when you last did something. Claude looks through your photos and answers with them.")
                    .font(Theme.serif(.body))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 12)

            if model.hasAPIKey {
                FlowLayout(spacing: 8) {
                    ForEach(suggestions, id: \.self) { question in
                        Button(question) { model.ask(question) }
                            .buttonStyle(ChipStyle())
                    }
                }
                if let s = model.captionStats, s.cameraTotal > 0, s.cameraDone < s.cameraTotal {
                    Text("Rollcall is still getting to know your photos (\(s.cameraDone.formatted()) of \(s.cameraTotal.formatted())). Until then some answers go by date and place only.")
                        .font(Theme.serif(.footnote, italic: true))
                        .foregroundStyle(Theme.ink2)
                }
            } else {
                Text("Claude isn't connected on this phone yet.")
                    .font(Theme.serif(.body, italic: true))
                    .foregroundStyle(Theme.ink2)
            }

            if !model.savedChats.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(title: "Earlier questions") {
                        if model.savedChats.count > 4 { Button("See all") { showingHistory = true } }
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(model.savedChats.prefix(4).enumerated()), id: \.element.id) { index, saved in
                            if index > 0 { Hairline().padding(.leading, 16) }
                            Button { Task { await model.openChat(saved.id) } } label: {
                                ChatRow(chat: saved).padding(.horizontal, 16)
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                        .strokeBorder(Theme.hair, lineWidth: 1))
                }
                .padding(.top, 10)
            }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("", text: $draft, prompt: Text(model.chat.isEmpty ? "Ask anything…" : "Ask a follow-up…")
                .font(Theme.serif(.body, italic: true)).foregroundStyle(Theme.ink2), axis: .vertical)
                .font(.body)
                .foregroundStyle(Theme.ink)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous)
                    .strokeBorder(typing ? Theme.clay.opacity(0.5) : Theme.hair, lineWidth: 1))
                .animation(.easeOut(duration: 0.2), value: typing)
                .onSubmit(send)
            if model.asking {
                Button { model.stopAsking() } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.paper)
                        .frame(width: 46, height: 46)
                        .background(Theme.ink, in: Circle())
                }
                .accessibilityLabel("Stop")
                .transition(.scale.combined(with: .opacity))
            } else {
                SendButton(size: 46, enabled: !draft.trimmingCharacters(in: .whitespaces).isEmpty && model.hasAPIKey,
                           action: send)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.asking)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Theme.paper.opacity(0.97))
        .overlay(alignment: .top) { Hairline() }
    }

    private func send() {
        guard !model.asking, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.ask(draft)
        draft = ""
        typing = false  // so the answer has the whole screen
    }
}

/// Ask, pushed onto whatever screen asked (Home's ask box, a question chip, an insight, a place, search), so
/// swiping back returns there even with the keyboard up. The tab bar steps aside to give the chat the room.
struct AskPage: View {
    let question: String?
    @Environment(AppModel.self) private var model
    @State private var started = false

    var body: some View {
        AskView(pushed: true)
            .toolbar(.hidden, for: .tabBar)
            .onAppear {
                guard !started else { return }  // not again when coming back from a day or a story
                started = true
                model.startAsk(question)
            }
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
                        .listRowBackground(saved.id == model.chatID ? Theme.clay.opacity(0.1) : Theme.card)
                        .listRowSeparatorTint(Theme.hair)
                }
                .onDelete { offsets in
                    let ids = offsets.map { model.savedChats[$0].id }
                    Task { for id in ids { await model.deleteChat(id) } }
                }
            }
            .scrollContentBackground(.hidden)
            .paper()
            .overlay {
                if model.savedChats.isEmpty {
                    EmptyPage(title: "No past chats", message: "Your questions are kept here after each answer.")
                }
            }
            .navigationTitle("Past chats")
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
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.title)
                    .font(Theme.serif(.body))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(chat.updatedAt.formatted(.relative(presentation: .named)))
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.ink2)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

/// One question and Claude's answer: the words first, then the photos as prints, then where to go next.
private struct TurnView: View {
    let turn: ChatTurn
    let isLast: Bool
    let onSelect: (DayPhoto) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Spacer(minLength: 56)
                Text(turn.question)
                    .font(.body)
                    .foregroundStyle(Theme.onClay)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 11)
                    .background(Theme.clayFill, in: UnevenRoundedRectangle(
                        topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20,
                        style: .continuous))
            }
            if let answer = turn.answer {
                Text(answer.text.inlineMarkdown)
                    .font(Theme.serif(.body))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(4)
                    .tint(Theme.clay)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                if !answer.photos.isEmpty {
                    PrintRow(photos: answer.photos, caption: { caption(for: $0, in: answer.photos) }, onSelect: onSelect)
                        .transition(.opacity)
                    footer(for: answer.photos)
                }
            }
            if let status = turn.status {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(Theme.clay)
                    Text(status)
                        .font(Theme.serif(.callout, italic: true))
                        .foregroundStyle(Theme.ink2)
                        .contentTransition(.opacity)
                }
                .animation(.easeOut(duration: 0.2), value: status)
            }
            if let error = turn.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
            }
        }
    }

    /// Times when every photo is from one day, dates otherwise.
    private func caption(for photo: DayPhoto, in photos: [DayPhoto]) -> String? {
        guard let takenAt = photo.takenAt else { return nil }
        return Self.oneDay(photos) != nil ? DateText.time(takenAt)
            : takenAt.formatted(.dateTime.month(.abbreviated).day().year())
    }

    @ViewBuilder private func footer(for photos: [DayPhoto]) -> some View {
        if let day = Self.oneDay(photos), let date = DayKey.date(from: day) {
            VStack(alignment: .leading, spacing: 12) {
                NavigationLink(value: Route.day(day)) {
                    Text("Open \(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) →")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.clay)
                }
                if isLast {
                    NavigationLink(value: Route.story(day)) {
                        Label("Write this day up as a story", systemImage: "book")
                    }
                    .buttonStyle(ChipStyle())
                }
            }
        }
    }

    /// The day every photo is from, if they share one.
    static func oneDay(_ photos: [DayPhoto]) -> String? {
        let days = Set(photos.compactMap { $0.takenAt.map { DayKey.key(for: $0) } })
        return days.count == 1 ? days.first : nil
    }
}
