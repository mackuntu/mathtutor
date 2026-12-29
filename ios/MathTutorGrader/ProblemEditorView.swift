import SwiftUI

/// The sheet for one problem: see the handwriting, type what it says or set the mark.
struct ProblemEditorView: View {
    let photo: UIImage?
    @ObservedObject var editor: ResultEditor

    var body: some View {
        NavigationStack {
            if let problem = editor.problem {
                // A new identity per problem resets the typed text and the scroll position.
                ProblemForm(photo: photo, problem: problem, editor: editor)
                    .id(problem.number)
                    .navigationTitle("Problem \(problem.number)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { editor.isOpen = false }
                                .disabled(editor.saving)
                        }
                        ToolbarItem(placement: .primaryAction) {
                            if editor.saving { ProgressView().accessibilityLabel("Saving") }
                        }
                    }
            }
        }
        .interactiveDismissDisabled(editor.saving)
        .onChange(of: editor.problem?.number) {
            AccessibilityNotification.ScreenChanged().post()
        }
        .onChange(of: editor.message) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }
}

private struct ProblemForm: View {
    let photo: UIImage?
    let problem: GradedProblem
    @ObservedObject var editor: ResultEditor

    @State private var answer: String
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(photo: UIImage?, problem: GradedProblem, editor: ResultEditor) {
        self.photo = photo
        self.problem = problem
        self.editor = editor
        _answer = State(initialValue: problem.kidAnswer ?? "")
    }

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                Section {
                    if let photo, let box = problem.box {
                        CloseUp(photo: photo, box: box)
                    }
                    if let text = problem.text, !text.isEmpty {
                        LabeledContent("Problem", value: text)
                    }
                    LabeledContent("Right answer", value: problem.correctAnswer)
                    if problem.corrected == true {
                        LabeledContent("Reader saw", value: problem.readAnswer ?? "blank")
                    }
                }
                // One tap settles most "?" answers, so the marks come before typing.
                Section("Mark") {
                    if let message = editor.message {
                        Label {
                            Text(message)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        .font(.callout)
                    }
                    markButtons
                        .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
                        .id("marks")
                }
                Section("Or edit what the child wrote") {
                    TextField("blank", text: $answer)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($typing)
                        .onSubmit { submit() }
                        .accessibilityLabel("What the child wrote")
                    Button("Mark this answer", action: submit)
                        .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .disabled(editor.saving)
            .onChange(of: editor.message) { _, message in
                if message != nil { withAnimation { scroll.scrollTo("marks", anchor: .bottom) } }
            }
        }
    }

    private var markButtons: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(Mark.allCases, id: \.self) { mark in
                SetMarkButton(mark: mark, isCurrent: mark == problem.mark) {
                    typing = false
                    Task { await editor.setMark(mark) }
                }
            }
        }
    }

    private func submit() {
        typing = false
        Task { await editor.setAnswer(answer) }
    }
}

/// Its own view, so typing doesn't crop the photo again.
private struct CloseUp: View {
    let photo: UIImage
    let box: Box

    var body: some View {
        if let crop = AnswerCrop.image(photo, box: box) {
            Image(uiImage: crop)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 196)
                .accessibilityLabel("Close-up of the child's answer")
        }
    }
}

/// ✓ Right, ✗ Wrong or ? Unsure; the current mark is filled.
private struct SetMarkButton: View {
    let mark: Mark
    let isCurrent: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    private var title: String { mark == .check ? "Unsure" : mark.title }

    var body: some View {
        Button(action: action) {
            Text("\(mark.symbol) \(title)")
                .font(.headline)
                .foregroundStyle(isCurrent ? mark.symbolColor : .primary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                    mark.color.opacity(isCurrent ? 1 : 0.2), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(mark.color, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel("Mark \(title.lowercased())")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
