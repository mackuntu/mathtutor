import SwiftUI

@main
struct MathTutorGraderApp: App {
    @StateObject private var session = GraderSession()

    var body: some Scene {
        WindowGroup {
            RootView(api: session.api)
                .environmentObject(session.settings)
        }
    }
}
