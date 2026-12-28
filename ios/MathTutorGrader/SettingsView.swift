import SwiftUI

struct SettingsView: View {
    let api: GraderAPI
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var pairing: PairingSession
    @Environment(\.dismiss) private var dismiss

    @State private var server = ""
    @State private var initialServer = ""
    @State private var token = ""
    @State private var status: String?
    @State private var testing = false
    @State private var manualOpen = false

    var body: some View {
        NavigationStack {
            Form {
                if settings.hasToken {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Connected").font(.headline)
                                Text(settings.host).foregroundStyle(.secondary)
                            }
                        }
                        Button("Scan new QR code") {
                            if persist() {
                                dismiss()
                                pairing.startScan()
                            }
                        }
                        Button("Disconnect", role: .destructive) {
                            settings.disconnect()
                            pairing.dismissBanner()
                            token = ""
                            server = settings.serverURL
                            initialServer = settings.serverURL
                            status = nil
                        }
                    }
                } else {
                    Section {
                        Button("Scan QR code") {
                            if persist() {
                                dismiss()
                                pairing.startScan()
                            }
                        }
                    }
                }
                Section {
                    DisclosureGroup("Manual setup", isExpanded: $manualOpen) {
                        TextField("https://mathtutor.mackuntu.com", text: $server)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField(settings.hasToken ? "Saved (paste to replace)" : "mt_…", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button(testing ? "Testing…" : "Save and test connection") { save() }
                            .disabled(testing)
                        if let status { Text(status).font(.footnote) }
                    }
                } footer: {
                    Text("For a Raspberry Pi token, or if you need to paste a server URL and token by hand.")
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
            .onAppear {
                server = settings.serverURL
                initialServer = settings.serverURL
                manualOpen = pairing.expandManual
                pairing.expandManual = false
            }
            .onDisappear { persist(allowInvalidURL: true) }
        }
    }

    /// Writes the URL and any pasted token. Done, swipe-to-dismiss, and Save all use this.
    @discardableResult
    private func persist(allowInvalidURL: Bool = false) -> Bool {
        let urlText = server.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep a server changed by QR pairing while this sheet was open unless the user edited the field.
        let urlToSave = (urlText.isEmpty || server == initialServer) ? settings.serverURL : urlText
        if settings.apply(server: urlToSave, token: token) {
            token = ""
            server = settings.serverURL
            initialServer = settings.serverURL
            return true
        }
        if AppSettings.validURL(urlToSave) == nil {
            if allowInvalidURL {
                let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return true }
                guard settings.setToken(trimmed) else {
                    status = "Couldn't save the device token on this iPhone."
                    manualOpen = true
                    return false
                }
                token = ""
                return true
            }
            status = "Enter a valid https:// URL."
            manualOpen = true
            return false
        }
        status = "Couldn't save the device token on this iPhone."
        manualOpen = true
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
