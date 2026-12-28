import AVFoundation
import SwiftUI
import VisionKit

/// Full-screen QR scanner: VisionKit when available, otherwise AVFoundation.
struct QRScannerView: View {
    @ObservedObject var pairing: PairingSession
    @EnvironmentObject private var settings: AppSettings
    let onManual: () -> Void

    @State private var cameraDenied = false
    @State private var torchOn = false
    @State private var locked = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if cameraDenied {
                denied
            } else {
                scanner
                overlay
            }
        }
        .task { await prepareCamera() }
        .onChange(of: pairing.phase) { _, phase in
            if case .connecting = phase { locked = true }
            if case .scanning = phase { locked = false }
            if case .failed = phase { locked = true }
        }
    }

    @ViewBuilder
    private var scanner: some View {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            DataScannerRepresentable(isPaused: locked) { code in
                handle(code)
            }
            .ignoresSafeArea()
        } else {
            MetadataScannerRepresentable(isPaused: locked) { code in
                handle(code)
            }
            .ignoresSafeArea()
        }
    }

    private var overlay: some View {
        VStack {
            HStack {
                Button {
                    pairing.closeScanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .accessibilityLabel("Close")
                Spacer()
                Button {
                    torchOn.toggle()
                    setTorch(torchOn)
                } label: {
                    Image(systemName: torchOn ? "bolt.fill" : "bolt.slash")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .accessibilityLabel("Torch")
            }
            .padding()

            Spacer()
            brackets
            statusCopy
            Spacer()

            if case .failed(let failure) = pairing.phase {
                failureActions(failure)
            }

            Button("Enter manually") {
                pairing.closeScanner()
                onManual()
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.white.opacity(0.18), in: Capsule())
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
    }

    private var brackets: some View {
        let color: Color = {
            if case .connecting = pairing.phase { return .green }
            if case .succeeded = pairing.phase { return .green }
            return .white
        }()
        return ZStack {
            ScannerBrackets(color: color)
                .frame(width: 240, height: 240)
            if case .connecting = pairing.phase {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.green)
            }
            if case .succeeded = pairing.phase {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.green)
            }
        }
    }

    @ViewBuilder
    private var statusCopy: some View {
        VStack(spacing: 8) {
            switch pairing.phase {
            case .connecting, .succeeded:
                Text("Connecting…")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            case .failed(let failure):
                Text(failure.errorDescription ?? "")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            default:
                Text("Point at the QR code")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                Text("It's on your computer under Settings → Devices.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                if let hint = pairing.scanHint {
                    Text(hint)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.yellow)
                        .padding(.top, 4)
                }
            }
        }
        .padding(.top, 20)
    }

    @ViewBuilder
    private func failureActions(_ failure: PairingFailure) -> some View {
        HStack(spacing: 12) {
            if failure == .expired || failure == .notMathTutor {
                Button("Scan again") {
                    locked = false
                    pairing.startScan()
                }
                .buttonStyle(.borderedProminent)
            }
            if failure == .unreachable || failure == .pingFailed {
                Button("Try again") {
                    Task { await pairing.retry(settings: settings) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.bottom, 12)
    }

    private var denied: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("Camera access is off.")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Turn the camera on in Settings, or open the pairing link from this iPhone's browser.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            Button("Enter manually") {
                pairing.closeScanner()
                onManual()
            }
            .foregroundStyle(.white)
            Button("Close") { pairing.closeScanner() }
                .foregroundStyle(.white.opacity(0.8))
            Spacer()
        }
        .padding()
    }

    private func handle(_ code: String) {
        guard !locked else { return }
        locked = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Task {
            await pairing.handleScanned(code, settings: settings)
            if pairing.scanHint != nil { locked = false }
        }
    }

    private func prepareCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraDenied = false
        case .notDetermined:
            cameraDenied = !(await AVCaptureDevice.requestAccess(for: .video))
        default:
            cameraDenied = true
        }
    }

    private func setTorch(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        try? device.lockForConfiguration()
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }
}

/// White (or green) corner brackets around the viewfinder.
struct ScannerBrackets: View {
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let length: CGFloat = 28
            let line: CGFloat = 4
            Path { path in
                let w = geo.size.width
                let h = geo.size.height
                // top-left
                path.move(to: CGPoint(x: 0, y: length))
                path.addLine(to: .zero)
                path.addLine(to: CGPoint(x: length, y: 0))
                // top-right
                path.move(to: CGPoint(x: w - length, y: 0))
                path.addLine(to: CGPoint(x: w, y: 0))
                path.addLine(to: CGPoint(x: w, y: length))
                // bottom-left
                path.move(to: CGPoint(x: 0, y: h - length))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.addLine(to: CGPoint(x: length, y: h))
                // bottom-right
                path.move(to: CGPoint(x: w - length, y: h))
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: w, y: h - length))
            }
            .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        }
    }
}

struct DataScannerRepresentable: UIViewControllerRepresentable {
    var isPaused: Bool
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if isPaused {
            scanner.stopScanning()
        } else if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(
            _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    onCode(value)
                    return
                }
            }
        }
    }
}

/// AVFoundation fallback when DataScanner isn't available (some simulators).
struct MetadataScannerRepresentable: UIViewControllerRepresentable {
    var isPaused: Bool
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> MetadataScannerController {
        let controller = MetadataScannerController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: MetadataScannerController, context: Context) {
        controller.onCode = onCode
        controller.paused = isPaused
    }

    final class MetadataScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        var paused = false
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                let input = try? AVCaptureDeviceInput(device: device),
                session.canAddInput(input)
            else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
            self.preview = preview
            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            session.stopRunning()
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !paused else { return }
            guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                object.type == .qr, let value = object.stringValue
            else { return }
            onCode?(value)
        }
    }
}
