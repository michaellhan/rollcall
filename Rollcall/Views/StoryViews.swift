import SwiftUI

/// Stories Claude has written, and days worth writing up.
struct StoriesView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Text("Claude writes your days up like pages of a travel journal, from what your photos show: where you went, when, and what you ate.")
                        .font(Theme.serif(.body))
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.stories.isEmpty { written }
                    if !candidates.isEmpty { toWrite }
                    if model.stories.isEmpty && candidates.isEmpty {
                        EmptyPage(title: "Nothing to write up yet",
                                  message: "Once your photos are in, the days with the most going on show up here.")
                    }
                }
                .padding(.horizontal, Theme.pad)
                .padding(.bottom, 32)
            }
            .paper()
            .navigationTitle("Stories")
            .routes()
        }
        .task {
            // Test hook: `-openStory 2012-08-08` opens (and if needed writes) that day's story.
            if let day = UserDefaults.standard.string(forKey: "openStory") { path = [.story(day)] }
        }
    }

    private var written: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Written by Claude")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                      alignment: .leading, spacing: 22) {
                ForEach(model.stories) { story in
                    NavigationLink(value: Route.story(story.day)) { StoryCard(story: story) }
                        .buttonStyle(PressStyle())
                }
            }
        }
    }

    private var toWrite: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Days worth writing up")
            VStack(spacing: 0) {
                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, day in
                    if index > 0 { Hairline().padding(.leading, 16) }
                    NavigationLink(value: Route.story(day.id)) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(DateText.long(day.date))
                                    .font(Theme.serif(.headline, bold: true))
                                    .foregroundStyle(Theme.ink)
                                    .multilineTextAlignment(.leading)
                                Text(day.cities.isEmpty ? "\(day.count) photos" : day.cities.joined(separator: " · "))
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.ink2)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text("Write")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.clay)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hair, lineWidth: 1))
        }
    }

    /// Days without a story yet, the ones with the most places and photos first.
    private var candidates: [DaySummary] {
        let done = Set(model.stories.map(\.day))
        return model.days.filter { !done.contains($0.id) && $0.count >= 2 }
            .sorted { ($0.cities.count, $0.count, $0.id) > ($1.cities.count, $1.count, $1.id) }
            .prefix(8).map { $0 }
    }
}

/// A written story as a cover photo and its title.
private struct StoryCard: View {
    let story: Story
    @Environment(AppModel.self) private var model
    @State private var cover: DayPhoto?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let cover {
                    PhotoImage(photo: cover, pixels: 500)
                } else {
                    Theme.photoWell
                }
            }
            .aspectRatio(1.1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(story.title)
                .font(Theme.serif(.headline, bold: true))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
            if let date = DayKey.date(from: story.day) {
                Text(date.formatted(.dateTime.month(.wide).day().year()))
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
            }
        }
        .task(id: story.id) {
            guard let id = story.photoIDs.first else { return }
            cover = try? await model.db?.photos(ids: [id])[id]
        }
    }
}

/// One day written up by Claude: a taped-in print, the title, then paragraphs with photos between them.
struct StoryView: View {
    let day: String
    @Environment(AppModel.self) private var model
    @State private var story: Story?
    @State private var photos: [String: DayPhoto] = [:]
    @State private var dayPhotos: [DayPhoto] = []
    @State private var writing = false
    @State private var status = "Looking through the day…"
    @State private var error: String?
    @State private var selected: DayPhoto?
    @State private var confirmingDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                    .frame(maxWidth: .infinity)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                if let story {
                    page(story)
                } else if writing {
                    writingState
                } else if let error {
                    EmptyPage(title: "Couldn't write this one", message: error) {
                        Button("Try again") { Task { await write() } }
                            .buttonStyle(ClayButtonStyle())
                    }
                } else if !model.hasAPIKey {
                    EmptyPage(title: "Claude isn't connected yet",
                              message: "Stories are written by Claude. Connect it on this phone to write this day up.")
                }
            }
            .padding(.horizontal, Theme.pad)
            .padding(.bottom, 40)
            .animation(Theme.ease, value: story)
        }
        .paper()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let story {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: story.plainText, subject: Text(story.title)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Write it again", systemImage: "arrow.clockwise") { Task { await write() } }
                            .disabled(writing || !model.hasAPIKey)
                        Button("Delete story", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .confirmationDialog("Delete this story?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete story", role: .destructive) {
                Task {
                    await model.deleteStory(Story.id(day: day))
                    story = nil
                }
            }
        } message: {
            Text("Your photos stay as they are. You can have Claude write it again any time.")
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
        .task(id: day) {
            dayPhotos = (try? await model.db?.photos(on: day)) ?? []
            if let saved = try? await model.db?.story(id: Story.id(day: day)) {
                await show(saved)
            } else if model.hasAPIKey {
                await write()
            }
        }
    }

    // MARK: Parts

    @ViewBuilder private var hero: some View {
        if let photo = heroPhoto {
            Button { selected = photo } label: {
                PrintPhoto(photo: photo, caption: heroCaption, width: 300, height: 220, tilt: -1.5, tape: true)
            }
            .buttonStyle(PressStyle())
        }
    }

    private var heroPhoto: DayPhoto? {
        if let first = story?.photoIDs.first, let photo = photos[first] { return photo }
        return dayPhotos.first { !$0.isScreenshot } ?? dayPhotos.first
    }

    private var heroCaption: String? {
        guard let photo = heroPhoto else { return nil }
        let place = photo.placeKey.flatMap { model.places[$0]?.title }
        let year = photo.takenAt.map { "’" + $0.formatted(.dateTime.year(.twoDigits)) }
        return [place, year].compactMap { $0 }.joined(separator: ", ")
    }

    private func page(_ story: Story) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(story.title)
                    .font(Theme.serif(.largeTitle, bold: true))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(metaLine)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
            }
            ForEach(Array(story.blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .text(let text):
                    paragraph(text, first: index == 0)
                case .photos(let ids):
                    // The first photo is already the print at the top of the page.
                    photoBlock(ids.compactMap { photos[$0] }.filter { $0.id != heroPhoto?.id }, index: index)
                }
            }
            Hairline().padding(.top, 8)
            HStack {
                Text("Written by Claude from your photos")
                    .font(Theme.serif(.footnote, italic: true))
                    .foregroundStyle(Theme.ink2)
                Spacer()
                NavigationLink(value: Route.day(day)) {
                    Text("Open the day →")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.clay)
                }
            }
        }
        .transition(.opacity.combined(with: .offset(y: 10)))
    }

    /// "Wednesday, August 8, 2012 · Fosshóll → Djúpivogur → Hvolsvöllur"
    private var metaLine: String {
        var parts: [String] = []
        if let date = DayKey.date(from: day) { parts.append(DateText.long(date)) }
        var route: [String] = []
        for photo in dayPhotos {
            if let title = photo.placeKey.flatMap({ model.places[$0]?.title }), route.last != title { route.append(title) }
        }
        if !route.isEmpty { parts.append(route.prefix(4).joined(separator: " → ")) }
        return parts.joined(separator: " · ")
    }

    private func paragraph(_ text: String, first: Bool) -> some View {
        let body = Text(text.inlineMarkdown)
        let styled: Text
        if first, let initial = text.first, initial.isLetter {
            styled = Text(String(initial)).font(Theme.serif(.largeTitle, bold: true)).foregroundColor(Theme.clay)
                + Text(String(text.dropFirst()).inlineMarkdown)
        } else {
            styled = body
        }
        return styled
            .font(Theme.serif(.body))
            .foregroundStyle(Theme.ink)
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    @ViewBuilder private func photoBlock(_ shown: [DayPhoto], index: Int) -> some View {
        switch shown.count {
        case 0: EmptyView()
        case 1:
            Button { selected = shown[0] } label: {
                PrintPhoto(photo: shown[0], caption: caption(shown[0]), width: 250, height: 180,
                           tilt: index % 2 == 0 ? 1.5 : -1.5)
            }
            .buttonStyle(PressStyle())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        case 2:
            HStack(spacing: 14) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, photo in
                    Button { selected = photo } label: {
                        PrintPhoto(photo: photo, caption: caption(photo), width: 140, height: 110, tilt: i == 0 ? -2 : 2.5)
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        default:
            PrintRow(photos: shown, caption: caption) { selected = $0 }
        }
    }

    private func caption(_ photo: DayPhoto) -> String? {
        photo.placeKey.flatMap { model.places[$0]?.title } ?? photo.takenAt.map(DateText.time)
    }

    private var writingState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Writing your day…")
                .font(Theme.serif(.title, italic: true))
                .foregroundStyle(Theme.ink)
            HStack(spacing: 10) {
                ProgressView().tint(Theme.clay)
                Text(status)
                    .font(Theme.serif(.callout, italic: true))
                    .foregroundStyle(Theme.ink2)
                    .contentTransition(.opacity)
            }
            .animation(.easeOut(duration: 0.2), value: status)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    // MARK: Loading

    private func show(_ saved: Story) async {
        let found = (try? await model.db?.photos(ids: saved.photoIDs)) ?? [:]
        photos = found
        story = saved
    }

    private func write() async {
        guard !writing else { return }
        writing = true
        error = nil
        story = nil
        do {
            let written = try await model.writeStory(day: day) { line in status = line }
            await show(written)
        } catch is CancellationError {
        } catch let e as ToolError {
            error = e.message
        } catch {
            self.error = "\(error)"
        }
        writing = false
    }
}
