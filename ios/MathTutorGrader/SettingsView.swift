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
                            token = ""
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if persist() { dismiss() }
                    }
                }
            }
            .onAppear { if server.isEmpty { server = settings.serverURL } }
            .onDisappear { persist(allowInvalidURL: true) }
        }
    }

    /// Writes the URL and any pasted token. Done, swipe-to-dismiss, and Save all use this.
    @discardableResult
    private func persist(allowInvalidURL: Bool = false) -> Bool {
        let urlText = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlToSave = urlText.isEmpty ? settings.serverURL : urlText
        if settings.apply(server: urlToSave, token: token) {
            token = ""
            return true
        }
        if AppSettings.validURL(urlToSave) == nil {
            if allowInvalidURL {
                let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return true }
                guard settings.setToken(trimmed) else {
                    status = "Couldn't save the device token on this iPhone."
                    return false
                }
                token = ""
                return true
            }
            status = "Enter a valid https:// URL."
            return false
        }
        status = "Couldn't save the device token on this iPhone."
        return false
    }

    private func save() {
        guard persist() else { return }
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
