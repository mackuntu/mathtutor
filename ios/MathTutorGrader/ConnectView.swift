import SwiftUI

/// Unpaired Grade: scan a QR from Settings → Devices, or enter a token by hand.
struct ConnectView: View {
    let onScan: () -> Void
    let onManual: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 88, height: 88)
                Image(systemName: "qrcode")
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(.tint)
            }
            Text("Connect to MathTutor")
                .font(.title2.weight(.semibold))
            Text("On your computer, open **Settings → Devices** and tap **Pair iPhone**. Then scan the QR code.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            Spacer()
            Button(action: onScan) {
                Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .clipShape(Capsule())
            Button("Enter manually", action: onManual)
                .font(.body)
        }
        .padding()
    }
}

/// Brief glass pill after a successful pair.
struct ConnectedPill: View {
    let host: String

    var body: some View {
        Label("Connected to \(host)", systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.top, 8)
    }
}
