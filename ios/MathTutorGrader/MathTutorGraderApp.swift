import SwiftUI

@main
struct MathTutorGraderApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var pairing = PairingSession()

    var body: some Scene {
        WindowGroup {
            RootView(api: APIClient(config: { [settings] in settings.config }))
                .environmentObject(settings)
                .environmentObject(pairing)
                .onOpenURL { url in
                    Task { await pairing.handleOpenURL(url, settings: settings) }
                }
        }
    }
}
