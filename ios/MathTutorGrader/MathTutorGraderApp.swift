import SwiftUI

@main
struct MathTutorGraderApp: App {
    @StateObject private var session = GraderSession()
    @StateObject private var pairing = PairingSession()

    var body: some Scene {
        WindowGroup {
            RootView(api: session.api)
                .environmentObject(session.settings)
                .environmentObject(pairing)
                .onOpenURL { url in
                    Task { await pairing.handleOpenURL(url, settings: session.settings) }
                }
        }
    }
}
