import SwiftUI

struct SettingsView: View {
    let api: GraderAPI
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var pairing: PairingSession
    @Environment(\.dismiss) private var dismiss

    @State private var server = ""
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
                            dismiss()
                            pairing.startScan()
                        }
                        Button("Disconnect", role: .destructive) {
                            settings.disconnect()
                            pairing.dismissBanner()
                            status = nil
                        }
                    }
                } else {
                    Section {
                        Button("Scan QR code") {
                            dismiss()
                            pairing.startScan()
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
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                server = settings.serverURL
                manualOpen = pairing.expandManual
                pairing.expandManual = false
            }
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
