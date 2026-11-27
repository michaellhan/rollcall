import SwiftUI

/// The four tabs, plus the hidden developer menu.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) { HomeView() }
            Tab("Ask", systemImage: "bubble.left", value: AppTab.ask) { NavigationStack { AskView().routes() } }
            Tab("Places", systemImage: "mappin.and.ellipse", value: AppTab.places) { PlacesView() }
            Tab("Stories", systemImage: "book.closed", value: AppTab.stories) { StoriesView() }
        }
        .sheet(isPresented: $model.showingDeveloper) {
            NavigationStack { DeveloperView() }
        }
        .task {
            await model.refreshAll()
            let defaults = UserDefaults.standard
            // Test hooks: `-openDescribe 1` opens the developer menu; `-openAsk 1`, `-ask "…"` and `-openChat 3`
            // open the Ask tab; `-openTab places|stories` picks a tab; `-openStory 2012-08-08` opens a story.
            if defaults.bool(forKey: "openDescribe") { model.showingDeveloper = true }
            if let tab = defaults.string(forKey: "openTab").flatMap(AppTab.init) { model.tab = tab }
            if defaults.string(forKey: "openStory") != nil { model.tab = .stories }
            if defaults.bool(forKey: "openAsk") || defaults.string(forKey: "ask") != nil
                || defaults.integer(forKey: "openChat") > 0 {
                model.tab = .ask
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
            if phase == .active { Task { await model.refreshAll() } }
        }
    }
}

/// Screens any tab can push.
enum Route: Hashable {
    case day(String)
    case story(String)  // a day key
    case venue(String)  // Venue.id
    case search(String)
    case insight(String)  // Insight.id
    case insights
    case ask(String?)  // a question to ask now, or nil to start typing
}

extension View {
    func routes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .day(let day): DayView(day: day)
            case .story(let day): StoryView(day: day)
            case .venue(let id): VenueView(id: id)
            case .search(let query): SearchView(initial: query)
            case .insight(let id): InsightView(id: id)
            case .insights: InsightsListView()
            case .ask(let question): AskPage(question: question)
            }
        }
    }
}
