import Photos
import SwiftUI

enum ImageLoader {
    private static let manager = PHCachingImageManager()

    /// Loads an image for a photo id, downloading from iCloud at the requested size if needed.
    static func image(id: String, pixels: CGSize, contentMode: PHImageContentMode) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat  // exactly one callback
        options.resizeMode = .fast
        return await withCheckedContinuation { continuation in
            manager.requestImage(for: asset, targetSize: pixels, contentMode: contentMode, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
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
    @State private var image: UIImage?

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
            }
            .foregroundStyle(.white)
            .shadow(radius: 3)
            .padding()
        }
        .task {
            image = await ImageLoader.image(
                id: photo.id, pixels: CGSize(width: 2400, height: 2400), contentMode: .aspectFit)
        }
    }
}
