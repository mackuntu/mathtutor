import SwiftUI

/// One graded sheet: the tally, then the marked photo or the list of answers.
/// Tapping a mark or an answer opens the editor. Without a photo only the list is shown.
struct ResultView: View {
    private enum Pane { case photo, answers }

    private let takenPhoto: UIImage?
    @ObservedObject private var editor: ResultEditor

    @State private var pane = Pane.photo

    init(photo: UIImage?, editor: ResultEditor) {
        takenPhoto = photo
        self.editor = editor
    }

    private var photo: UIImage? { editor.isFromAnotherPhoto ? nil : takenPhoto }

    var body: some View {
        VStack(spacing: 0) {
            header
            if photo != nil {
                Picker("Show", selection: $pane) {
                    Text("Photo").tag(Pane.photo)
                    Text("Answers").tag(Pane.answers)
                }
                .pickerStyle(.segmented)
                .padding([.horizontal, .bottom])
            }
            if let photo, pane == .photo {
                PhotoMarksView(photo: photo, problems: editor.result.problems) { editor.open($0) }
            } else {
                AnswersView(problems: editor.result.problems, photo: photo) { editor.open($0) }
            }
        }
        .sheet(isPresented: $editor.isOpen) { ProblemEditorView(photo: photo, editor: editor) }
        .overlay(alignment: .bottom) {
            if editor.sheetCounted {
                SheetCountedPill()
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: editor.sheetCounted)
    }

    /// On the photo, also say that it can be pinched larger, which a 50-problem sheet needs.
    private var subtitle: String {
        let base = "\(editor.result.serial) · tap an answer to correct it"
        return photo != nil && pane == .photo ? base + " · Pinch to zoom" : base
    }

    private var header: some View {
        let tally = editor.result.tally
        return VStack(spacing: 8) {
            Text(tally.summary)
                .font(.title2.monospacedDigit().bold())
                .accessibilityLabel(
                    "\(tally.right) right, \(tally.wrong) wrong, \(tally.check) to check")
            if let runningTotal = editor.result.runningTotal {
                Text(runningTotal)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            }
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let first = editor.toCheck.first {
                CheckBanner(count: editor.toCheck.count) { editor.open(first.number) }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal)
        // Leaves room for the photo; the answers and the editor follow the full text size.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// Says why the sheet isn't counted yet, and leads to the first "?".
private struct CheckBanner: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                MarkSymbol(mark: .check, size: 24)
                Text("\(count) to check before this sheet counts")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text("Tap to review")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(Mark.check.color.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) to check before this sheet counts")
        .accessibilityHint("Tap to review. Opens the first one")
    }
}

extension Mark {
    var color: Color {
        switch self {
        // Darker than the system green and red, on which a small white symbol is hard to see.
        case .right: return Color(red: 0.12, green: 0.55, blue: 0.27)
        case .wrong: return Color(red: 0.8, green: 0.16, blue: 0.16)
        case .check: return .yellow
        }
    }

    /// Readable on `color`.
    var symbolColor: Color { self == .check ? .black : .white }
}

/// ✓ / ✗ / ? in its colored circle.
struct MarkSymbol: View {
    let mark: Mark
    let size: CGFloat

    var body: some View {
        Text(mark.symbol)
            .font(.system(size: size * 0.7, weight: .heavy))
            .foregroundStyle(mark.symbolColor)
            .frame(width: size, height: size)
            .background(mark.color.opacity(0.9), in: Circle())
    }
}

/// Shown briefly once the last "?" is resolved and the sheet counts.
private struct SheetCountedPill: View {
    var body: some View {
        Label("Sheet counted", systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Mark.right.color.opacity(0.6), lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isStaticText)
    }
}
