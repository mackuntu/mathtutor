import SwiftUI

struct SettingsView: View {
    let api: GraderAPI
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var server = ""
    @State private var token = ""
    @State private var status: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("https://mathtutor.mackuntu.com", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    SecureField(settings.hasToken ? "Saved (paste to replace)" : "mt_…", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if settings.hasToken {
                        Button("Remove token", role: .destructive) {
                            settings.setToken("")
                            status = "Token removed."
                        }
                    }
                } header: {
                    Text("Device token")
                } footer: {
                    Text("Create one on the site under Settings → Devices, then paste it here. It is kept in this iPhone's Keychain.")
                }
                Section {
                    Button(testing ? "Testing…" : "Save and test connection") { save() }
                        .disabled(testing)
                    if let status { Text(status).font(.footnote) }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { server = settings.serverURL }
        }
    }

    private func save() {
        guard settings.setServerURL(server) else {
            status = "Enter a valid https:// URL."
            return
        }
        if !token.isEmpty {
            settings.setToken(token)
            token = ""
        }
        testing = true
        status = nil
        Task { @MainActor in
            defer { testing = false }
            do {
                try await api.ping()
                status = "Connected."
            } catch {
                status = error.localizedDescription
            }
        }
    }
}
