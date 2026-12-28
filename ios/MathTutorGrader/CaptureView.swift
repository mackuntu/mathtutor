import PhotosUI
import SwiftUI

/// Take a photo with the camera or choose one from the library.
struct CaptureView: View {
    let onImage: (UIImage) -> Void
    @State private var showCamera = false
    /// Set while the chosen photo loads, which takes a while if it is only in iCloud.
    @State private var libraryItem: PhotosPickerItem?
    @State private var loading: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "doc.text.viewfinder")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            Text("Photograph a filled-in worksheet.\nKeep the whole sheet and its serial in view.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    libraryItem = nil
                    showCamera = true
                } label: {
                    Label("Take photo", systemImage: "camera")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            PhotosPicker(selection: $libraryItem, matching: .images) {
                Label(
                    libraryItem == nil ? "Choose from library" : "Loading photo…",
                    systemImage: "photo.on.rectangle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding()
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                showCamera = false
                if let image { onImage(image) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: libraryItem) { _, item in
            // Another choice, or the camera, replaces a photo that is still loading.
            loading?.cancel()
            guard let item else { return }
            loading = Task {
                let data = try? await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled else { return }
                if let data, let image = UIImage(data: data) { onImage(image) }
                libraryItem = nil
            }
        }
    }
}

/// The system camera (one still photo).
struct CameraPicker: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void

        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}
