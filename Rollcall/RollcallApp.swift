import SwiftUI

@main
struct RollcallApp: App {
    @State private var model = AppModel()

    init() { Theme.configureAppearance() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.clay)
        }
    }
}
