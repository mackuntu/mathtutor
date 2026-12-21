import SwiftUI

@main
struct MathTutorGraderApp: App {
    @StateObject private var settings = AppSettings()

    var body: some Scene {
        WindowGroup {
            RootView(api: APIClient(config: { [settings] in settings.config }))
                .environmentObject(settings)
        }
    }
}
