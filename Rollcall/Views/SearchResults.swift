import SwiftUI

/// Photos whose description, food, text or place match every word typed.
struct SearchResults: View {
    let query: String
    @Environment(AppModel.self) private var model
    @State private var results: [DayPhoto] = []
    @State private var searched = false
    @State private var selected: DayPhoto?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 4)

    var body: some View {
        ScrollView {
            if searched && results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                Text(results.count >= 300 ? "Newest 300 matches" : "\(results.count) matches")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(results) { photo in
                        PhotoThumb(photo: photo)
                            .contentShape(Rectangle())
                            .onTapGesture { selected = photo }
                    }
                }
            }
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(250))  // wait for typing to pause
            guard !Task.isCancelled else { return }
            results = (try? await model.db?.search(query)) ?? []
            searched = true
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
    }
}
