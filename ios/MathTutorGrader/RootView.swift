import SwiftUI

/// Home screen. Part 6 adds capture and results; for now it shows setup state.
struct RootView: View {
    let api: GraderAPI
    @EnvironmentObject private var settings: AppSettings
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                Text(settings.hasToken ? "Ready to grade" : "Add a device token in Settings")
                    .font(.headline)
            }
            .padding()
            .navigationTitle("Grader")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(api: api)
            }
            .onAppear { if !settings.hasToken { showSettings = true } }
        }
    }
}
