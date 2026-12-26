import SwiftUI

/// The two tabs. It owns the grading session, so an upload or a result outlives a tab switch.
/// A failed upload puts a badge on Grade and says why there. It never opens an alert: that would
/// close an editor or Settings, open over either tab, and lose what is typed in it.
struct RootView: View {
    private enum Screen { case grade, scores }

    let api: GraderAPI
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var model: GraderModel
    @State private var screen = Screen.grade
    @State private var showSettings = false

    init(api: GraderAPI) {
        self.api = api
        _model = StateObject(wrappedValue: GraderModel(api: api))
    }

    var body: some View {
        TabView(selection: $screen) {
            GradeView(model: model, showSettings: $showSettings)
                .tabItem { Label("Grade", systemImage: "doc.text.viewfinder") }
                .tag(Screen.grade)
                .badge(hasUnseenFailure ? Text("!") : nil)
            ScoresView(api: api, showSettings: $showSettings)
                .tabItem { Label("Scores", systemImage: "chart.bar.fill") }
                .tag(Screen.scores)
        }
        .sheet(isPresented: $showSettings) { SettingsView(api: api) }
        .onChange(of: hasUnseenFailure && screen == .grade && !showSettings) { _, inFront in
            if inFront { model.failureSeen() }
        }
        .onChange(of: model.failure?.message) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onAppear { if !settings.hasToken { showSettings = true } }
    }

    private var hasUnseenFailure: Bool { model.failure?.seen == false }
}

struct SettingsButton: View {
    @Binding var showSettings: Bool

    var body: some View {
        Button {
            showSettings = true
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("Settings")
    }
}

/// Take or pick a photo, then show the result (or the worksheet picker).
struct GradeView: View {
    @ObservedObject var model: GraderModel
    @Binding var showSettings: Bool

    var body: some View {
        NavigationStack {
            content
                .safeAreaInset(edge: .top) {
                    if let failure = model.failure {
                        ErrorNotice(text: failure.message, onDismiss: model.dismissFailure)
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if model.phase != .idle && model.phase != .grading {
                            Button("New photo") { model.reset() }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        SettingsButton(showSettings: $showSettings)
                    }
                }
        }
        // Back on this tab: the sheet may have been corrected from Scores.
        .task { await model.editor?.refresh() }
    }

    private var title: String {
        switch model.phase {
        case .result: return model.editor?.result.childName ?? "Result"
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
            if let editor = model.editor {
                ResultView(photo: model.photo, editor: editor)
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
