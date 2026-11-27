import Photos
import SwiftUI

enum ImageLoader {
    private static let manager = PHCachingImageManager()

    /// Loads an image for a photo id, downloading from iCloud at the requested size if needed.
    /// `exact` returns the requested size instead of the nearest cached one (for sending or reading text).
    static func image(id: String, pixels: CGSize, contentMode: PHImageContentMode, exact: Bool = false) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat  // exactly one callback
        options.resizeMode = exact ? .exact : .fast
        return await withCheckedContinuation { continuation in
            manager.requestImage(for: asset, targetSize: pixels, contentMode: contentMode, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// A photo shrunk to `longEdge` pixels as JPEG, for sending to Claude. Videos give their poster frame.
    static func jpeg(id: String, longEdge: CGFloat, quality: CGFloat) async -> Data? {
        guard let image = await image(id: id, pixels: CGSize(width: longEdge, height: longEdge),
                                      contentMode: .aspectFit, exact: true) else { return nil }
        return image.jpegData(compressionQuality: quality)
    }
}

/// A photo full screen, with where and when it was taken and what Claude saw in it.
/// Tap to hide the details; drag down to close.
struct PhotoViewer: View {
    let photo: DayPhoto
    let place: Place?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var details: StoredDescription?
    @State private var chrome = true
    @State private var drag: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black
                .opacity(1 - min(abs(drag.height) / 600, 0.6))
                .ignoresSafeArea()
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .transition(.opacity)
                        .accessibilityLabel(details?.caption ?? photo.accessibilityLabel)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .offset(y: drag.height)
            .scaleEffect(1 - min(abs(drag.height) / 2000, 0.15))
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Theme.ease) { chrome.toggle() } }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    if value.translation.height > 0 { drag = value.translation }
                }
                .onEnded { value in
                    if value.translation.height > 140 || value.predictedEndTranslation.height > 400 {
                        dismiss()
                    } else {
                        withAnimation(reduceMotion ? .none : .spring(duration: 0.35)) { drag = .zero }
                    }
                }
        )
        .overlay(alignment: .top) {
            if chrome { topBar.transition(.opacity) }
        }
        .overlay(alignment: .bottom) {
            if chrome { infoPanel.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .statusBarHidden(!chrome)
        .preferredColorScheme(.dark)
        .task {
            details = try? await model.db?.description(of: photo.id)
            let loaded = await ImageLoader.image(
                id: photo.id, pixels: CGSize(width: 2400, height: 2400), contentMode: .aspectFit)
            withAnimation(.easeOut(duration: 0.3)) { image = loaded }
        }
    }

    private var topBar: some View {
        HStack(alignment: .center) {
            if let takenAt = photo.takenAt {
                Text(DateText.short(takenAt) + " · " + DateText.time(takenAt))
                    .font(Theme.serif(.subheadline, italic: true))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.45), in: Capsule())
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, Theme.pad)
        .padding(.top, 8)
    }

    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if place?.title != nil || place?.subtitle != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = place?.title {
                        Text(title)
                            .font(Theme.serif(.title2, bold: true))
                            .foregroundStyle(.white)
                    }
                    if let subtitle = place?.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            if let caption = details?.caption {
                Text(caption)
                    .font(Theme.serif(.body))
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !chips.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(chips, id: \.self) { chip in
                        Text(chip)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .overlay(Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 1))
                    }
                }
            }
            if let text = details?.ocr ?? details?.photoText {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.pad)
        .padding(.top, 48)
        .padding(.bottom, 12)
        .background(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.75), location: 0.35),
                                   .init(color: .black.opacity(0.9), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }

    /// Venue or nearby restaurant, food and tags, each as its own chip.
    private var chips: [String] {
        guard let details else { return [] }
        var out: [String] = []
        if let place = details.venue?.nilIfBlank ?? details.restaurant?.nilIfBlank.map({ "Near \($0)" }) {
            out.append(place)
        }
        if let food = details.food?.nilIfBlank { out.append(food) }
        if let tags = details.tags?.nilIfBlank {
            out += tags.split(separator: ",").compactMap { String($0).nilIfBlank }.prefix(6)
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.lowercased()).inserted }
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width && !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
