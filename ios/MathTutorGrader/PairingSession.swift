import Foundation
import UIKit

/// Drives scan → claim → ping → save. Grade and Settings observe the same session.
@MainActor
final class PairingSession: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning
        case connecting
        case succeeded(host: String)
        case failed(PairingFailure)
    }

    @Published private(set) var phase: Phase = .idle
    @Published var showScanner = false
    /// Settings opens with Manual setup expanded after "Enter manually".
    @Published var expandManual = false
    /// Host shown in the brief Grade pill after a successful pair.
    @Published var connectedBannerHost: String?
    /// Non-blocking hint while the scanner stays open (not a MathTutor code).
    @Published var scanHint: String?

    private let api: PairingAPI
    private let deviceName: () -> String
    private var lastLink: PairingLink?
    private var bannerTask: Task<Void, Never>?

    init(
        api: PairingAPI = PairingClient(),
        deviceName: @escaping () -> String = { UIDevice.current.name }
    ) {
        self.api = api
        self.deviceName = deviceName
    }

    func startScan() {
        scanHint = nil
        phase = .scanning
        showScanner = true
    }

    func closeScanner() {
        showScanner = false
        if case .scanning = phase { phase = .idle }
        if case .failed = phase { phase = .idle }
        scanHint = nil
    }

    /// A scanned QR. Unknown payloads keep the camera open.
    func handleScanned(_ raw: String, settings: AppSettings) async {
        guard phase != .connecting else { return }
        guard let link = PairingLink.parse(raw) else {
            scanHint = PairingFailure.notMathTutor.errorDescription
            return
        }
        scanHint = nil
        await connect(link, settings: settings)
    }

    /// Same-device `mathtutor-grader://pair?...` link from the Devices page.
    func handleOpenURL(_ url: URL, settings: AppSettings) async {
        guard let link = PairingLink.parse(url) else { return }
        showScanner = false
        await connect(link, settings: settings)
    }

    func retry(settings: AppSettings) async {
        guard let lastLink else {
            startScan()
            return
        }
        await connect(lastLink, settings: settings)
    }

    func connect(_ link: PairingLink, settings: AppSettings) async {
        lastLink = link
        phase = .connecting
        do {
            let claimed = try await api.claim(
                server: link.server, code: link.code, deviceName: deviceName())
            let server = claimed.server.isEmpty ? link.server.absoluteString : claimed.server
            guard settings.applyPairing(server: server, token: claimed.token) else {
                settings.disconnect()
                phase = .failed(.other("Couldn't save the connection."))
                return
            }
            guard let config = settings.config else {
                settings.disconnect()
                phase = .failed(.pingFailed)
                return
            }
            do {
                try await api.ping(config: config)
            } catch {
                settings.disconnect()
                phase = .failed(Self.mapPing(error))
                return
            }
            let host = settings.host
            phase = .succeeded(host: host)
            showScanner = false
            showBanner(host: host)
        } catch let failure as PairingFailure {
            phase = .failed(failure)
        } catch APIError.offline {
            phase = .failed(.unreachable)
        } catch {
            phase = .failed(.unreachable)
        }
    }

    func dismissBanner() {
        bannerTask?.cancel()
        connectedBannerHost = nil
    }

    private func showBanner(host: String) {
        bannerTask?.cancel()
        connectedBannerHost = host
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if self?.connectedBannerHost == host { self?.connectedBannerHost = nil }
        }
    }

    private static func mapPing(_ error: Error) -> PairingFailure {
        if let failure = error as? PairingFailure { return failure }
        if let api = error as? APIError, api == .offline { return .unreachable }
        return .pingFailed
    }
}
