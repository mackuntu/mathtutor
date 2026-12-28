import SwiftUI

/// Every problem with what the child wrote and the right answer, those needing attention first.
struct AnswersView: View {
    let problems: [GradedProblem]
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
                                AnswerRow(problem: problem)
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
