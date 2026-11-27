import Photos
import SwiftUI

/// First screen: asks for full photo access and shows what the library holds.
/// The indexer, captions and chat come later (see README).
struct ContentView: View {
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var summary: LibrarySummary?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                Section("Photo access") {
                    Text(statusText)
                    switch status {
                    case .notDetermined:
                        Button("Allow access") { Task { await requestAccess() } }
                    case .limited, .denied, .restricted:
                        Button("Open Settings") { openSettings() }
                    default:
                        EmptyView()
                    }
                }

                if loading {
                    Section { ProgressView("Reading library…") }
                } else if let s = summary {
                    Section("Library") {
                        LabeledContent("Photos", value: s.photos.formatted())
                        LabeledContent("Videos", value: s.videos.formatted())
                        LabeledContent("Screenshots", value: s.screenshots.formatted())
                        LabeledContent("With a location", value: s.withLocation.formatted())
                        if let oldest = s.oldest {
                            LabeledContent("Oldest", value: oldest.formatted(date: .abbreviated, time: .omitted))
                        }
                        if let newest = s.newest {
                            LabeledContent("Newest", value: newest.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                }
            }
            .navigationTitle("Rollcall")
            .task { await loadIfAllowed() }
        }
    }

    private var statusText: String {
        switch status {
        case .authorized: return "Full access"
        case .limited: return "Only some photos. Rollcall needs Full Access."
        case .denied: return "Denied. Turn on Full Access in Settings."
        case .restricted: return "Restricted on this device."
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private func requestAccess() async {
        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        await loadIfAllowed()
    }

    private func loadIfAllowed() async {
        guard status == .authorized, summary == nil else { return }
        loading = true
        summary = await LibrarySummary.load()
        loading = false
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

struct LibrarySummary: Sendable {
    var photos = 0
    var videos = 0
    var screenshots = 0
    var withLocation = 0
    var oldest: Date?
    var newest: Date?

    /// Walks every asset's metadata (no image data), off the main thread.
    static func load() async -> LibrarySummary {
        await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let assets = PHAsset.fetchAssets(with: options)

            final class Counts {
                var photos = 0, videos = 0, screenshots = 0, withLocation = 0
            }
            let c = Counts()
            assets.enumerateObjects { asset, _, _ in
                switch asset.mediaType {
                case .image: c.photos += 1
                case .video: c.videos += 1
                default: break
                }
                if asset.mediaSubtypes.contains(.photoScreenshot) { c.screenshots += 1 }
                if asset.location != nil { c.withLocation += 1 }
            }

            return LibrarySummary(
                photos: c.photos,
                videos: c.videos,
                screenshots: c.screenshots,
                withLocation: c.withLocation,
                oldest: assets.firstObject?.creationDate,
                newest: assets.lastObject?.creationDate
            )
        }.value
    }
}

#Preview {
    ContentView()
}
