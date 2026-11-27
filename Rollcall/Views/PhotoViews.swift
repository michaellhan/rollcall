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

struct PhotoThumb: View {
    let photo: DayPhoto
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if photo.isVideo {
                    Image(systemName: "video.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .clipped()
            .task(id: photo.id) {
                image = await ImageLoader.image(
                    id: photo.id, pixels: CGSize(width: 300, height: 300), contentMode: .aspectFill)
            }
    }
}

struct PhotoViewer: View {
    let photo: DayPhoto
    let place: Place?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var details: StoredDescription?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
            }
            .padding()
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                if let title = place?.title { Text(title).font(.headline) }
                if let subtitle = place?.subtitle { Text(subtitle).font(.subheadline) }
                if let takenAt = photo.takenAt {
                    Text(takenAt.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
                }
                if let caption = details?.caption {
                    Text(caption).font(.callout).padding(.top, 6)
                }
                if let extra = extraLine {
                    Text(extra).font(.caption).opacity(0.8)
                }
                if let text = details?.ocr ?? details?.photoText {
                    Text(text).font(.caption.monospaced()).lineLimit(4).opacity(0.8).padding(.top, 4)
                }
            }
            .foregroundStyle(.white)
            .shadow(radius: 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
        .task {
            details = try? await model.db?.description(of: photo.id)
            image = await ImageLoader.image(
                id: photo.id, pixels: CGSize(width: 2400, height: 2400), contentMode: .aspectFit)
        }
    }

    private var extraLine: String? {
        guard let details else { return nil }
        let place = details.venue ?? details.restaurant.map { "Near \($0)" }
        let parts = [place, details.food, details.tags].compactMap { $0?.nilIfBlank }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
