import SwiftUI

/// Every problem with what the child wrote and the right answer, those needing attention first.
struct AnswersView: View {
    let problems: [GradedProblem]
    /// The worksheet photo, when it is here, for the handwriting thumbnails.
    var photo: UIImage? = nil
    let onOpen: (Int) -> Void

    private static let order: [Mark] = [.wrong, .check, .right]

    var body: some View {
        List {
            ForEach(Self.order, id: \.self) { mark in
                let rows = problems.filter { $0.mark == mark }
                if !rows.isEmpty {
                    Section("\(mark.title) (\(rows.count))") {
                        ForEach(rows) { problem in
                            Button {
                                onOpen(problem.number)
                            } label: {
                                AnswerRow(
                                    problem: problem,
                                    photo: mark == .right ? nil : photo)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(problem.spoken)
                            .accessibilityHint("Opens the editor")
                        }
                    }
                }
            }
        }
    }
}

struct AnswerRow: View {
    let problem: GradedProblem
    /// Shown as a small crop of the handwriting when the photo and the answer's box are known.
    var photo: UIImage? = nil

    var body: some View {
        HStack(spacing: 12) {
            MarkSymbol(mark: problem.mark, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(problem.number).  \(problem.text ?? "")")
                    .font(.body.weight(.medium))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { answers }
                    VStack(alignment: .leading, spacing: 2) { answers }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let photo, let box = problem.box, let crop = AnswerCrop.image(photo, box: box) {
                HandwritingThumbnail(crop: crop)
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var answers: some View {
        Text("Wrote \(Text(verbatim: problem.written).bold())")
        if problem.mark != .right {
            Text("Right answer \(Text(verbatim: problem.correctAnswer).bold())")
        }
    }
}

/// A small close-up of what the child wrote, so a wrong or unsure answer can be checked
/// without going back to the photo.
private struct HandwritingThumbnail: View {
    let crop: UIImage

    var body: some View {
        Image(uiImage: crop)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: 96, maxHeight: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
            )
            .accessibilityHidden(true)  // the row already reads what the child wrote
    }
}
