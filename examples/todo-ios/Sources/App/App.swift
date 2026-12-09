import Feedback
import SwiftUI

@main
struct TodoDemoApp: App {
    @State private var store: TodoStore

    init() {
        let store = TodoStore.sample()
        _store = State(initialValue: store)
        Feedback.enable()
        Feedback.pinned = ["ProcrastiMate"]
        // `--procrastimate` compiles with `PROCRASTIMATE_INTEGRATION` so `agent-device open --relaunch` keeps
        // the project/section without launch env vars; env vars can still override them.
        #if PROCRASTIMATE_INTEGRATION
        Feedback.procrastimateProject = "Feedback"
        Feedback.procrastimateSection = "Todo"
        #endif
        let environment = ProcessInfo.processInfo.environment
        if let project = environment["FEEDBACK_PROCRASTIMATE_PROJECT"], !project.isEmpty {
            Feedback.procrastimateProject = project
        }
        if let section = environment["FEEDBACK_PROCRASTIMATE_SECTION"], !section.isEmpty {
            Feedback.procrastimateSection = section
        }
        if let url = environment["FEEDBACK_WEBHOOK_URL"].flatMap(URL.init(string:)) {
            Feedback.webhooks = [
                FeedbackWebhook(
                    name: "GitHub Issue",
                    url: url,
                    image: Feedback.githubIcon,
                    // Closures run when the post is made, as an app that reads its session there needs.
                    headers: { ["Authorization": "Bearer \(environment["FEEDBACK_WEBHOOK_KEY"] ?? "")"] },
                    query: { ["labels": "feedback"] }
                ),
            ]
        }
        Feedback.context("TodoStore") { store }
        Feedback.metadata = { ["Lists": "\(store.lists.count)"] }
        Feedback.files = [FeedbackFile(name: "store.json") { try JSONEncoder().encode(["lists": store.lists]) }]
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Lists", systemImage: "checklist") {
                NavigationStack { ListsScreen() }
            }
            Tab("Settings", systemImage: "gearshape") {
                NavigationStack { SettingsScreen() }
            }
        }
    }
}
