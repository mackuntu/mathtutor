import SwiftUI

/// Home: take or pick a photo, then show the result (or the worksheet picker).
struct RootView: View {
    let api: GraderAPI
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var model: GraderModel
    @State private var showSettings = false

    init(api: GraderAPI) {
        self.api = api
        _model = StateObject(wrappedValue: GraderModel(api: api))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if model.phase != .idle && model.phase != .grading {
                            Button("New photo") { model.reset() }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
        }
        .sheet(isPresented: $showSettings) { SettingsView(api: api) }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }),
            actions: { Button("OK") { model.errorMessage = nil } },
            message: { Text(model.errorMessage ?? "") }
        )
        .onAppear { if !settings.hasToken { showSettings = true } }
    }

    private var title: String {
        switch model.phase {
        case .result: return model.result?.childName ?? "Result"
        case .picking: return "Pick worksheet"
        default: return "Grader"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            CaptureView { image in Task { await model.grade(image) } }
        case .grading:
            GradingProgressView(photo: model.photo)
        case .result:
            if let result = model.result, let photo = model.photo {
                ResultView(photo: photo, result: result) { number in
                    Task { await model.flip(number) }
                }
            }
        case .picking(let serial):
            PickWorksheetView(
                serial: serial, worksheets: model.recent, loading: model.loadingRecent,
                onRefresh: { await model.loadRecent() },
                onPick: { worksheet in Task { await model.pick(worksheet) } })
        }
    }
}

struct GradingProgressView: View {
    let photo: UIImage?

    var body: some View {
        VStack(spacing: 20) {
            if let photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 320)
                    .opacity(0.5)
            }
            ProgressView()
            Text("Reading the answers… this takes about 15 seconds.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
