import SwiftUI

/// The photo with ✓/✗/? beside each answer and the right answer under each ✗.
/// Pinch to zoom, drag to pan, double-tap to reset.
struct PhotoMarksView: View {
    let photo: UIImage
    let problems: [GradedProblem]
    let onOpen: (Int) -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private var unplaced: [GradedProblem] { problems.filter { $0.box == nil } }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                // Laid out at the zoomed size (not scaled), so marks and labels stay sharp
                // and leave more of the handwriting free as the photo grows.
                let imageRect = MarkLayout.zoomed(
                    MarkLayout.fittedRect(imageSize: photo.size, in: geometry.size),
                    scale: scale, offset: offset, in: geometry.size)
                ZStack {
                    Image(uiImage: photo)
                        .resizable()
                        .accessibilityLabel("Photo of the worksheet")
                        .frame(width: imageRect.width, height: imageRect.height)
                        .position(x: imageRect.midX, y: imageRect.midY)
                    ForEach(problems) { problem in
                        if let box = problem.box {
                            PhotoMark(problem: problem, box: box, imageRect: imageRect) {
                                onOpen(problem.number)
                            }
                        }
                    }
                    // After all marks, so none covers a label.
                    ForEach(problems) { problem in
                        if let box = problem.box, problem.showsRightAnswer {
                            RightAnswerLabel(
                                text: problem.correctAnswer, box: box,
                                others: problems.compactMap(\.box), imageRect: imageRect)
                        }
                    }
                }
                .contentShape(Rectangle())
                .gesture(zoomAndPan)
                .onTapGesture(count: 2) { resetZoom() }
            }
            .clipped()
            .contentShape(Rectangle())
            if !unplaced.isEmpty {
                UnplacedMarks(problems: unplaced, onOpen: onOpen)
            }
        }
    }

    private var zoomAndPan: some Gesture {
        SimultaneousGesture(
            MagnifyGesture()
                .onChanged { value in scale = min(max(lastScale * value.magnification, 1), 6) }
                .onEnded { _ in
                    lastScale = scale
                    if scale == 1 { resetZoom() }
                },
            DragGesture()
                .onChanged { value in
                    guard scale > 1 else { return }
                    offset = CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height)
                }
                .onEnded { _ in lastOffset = offset }
        )
    }

    private func resetZoom() {
        withAnimation {
            scale = 1
            lastScale = 1
            offset = .zero
            lastOffset = .zero
        }
    }
}

private extension GradedProblem {
    /// Old sheets may have no answer key.
    var showsRightAnswer: Bool { mark == .wrong && !correctAnswer.isEmpty }
}

struct PhotoMark: View {
    let problem: GradedProblem
    let box: Box
    let imageRect: CGRect
    let action: () -> Void

    var body: some View {
        let size = MarkLayout.markSize(box, in: imageRect)
        let center = MarkLayout.markCenter(box, in: imageRect, markSize: size)
        let target = MarkLayout.tapRect(box, in: imageRect)
        // Not a Button: that would take drags that start on it, and the marks fill the photo.
        MarkSymbol(mark: problem.mark, size: size)
            .position(x: center.x - target.minX, y: center.y - target.minY)
            .frame(width: target.width, height: target.height)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityElement()
            .accessibilityLabel(problem.spoken)
            .accessibilityHint("Opens the editor")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
            .position(x: target.midX, y: target.midY)
    }
}

/// The right answer under a ✗. Part of the photo, so it follows the zoom, not the text size.
private struct RightAnswerLabel: View {
    let text: String
    let box: Box
    let others: [Box]
    let imageRect: CGRect

    var body: some View {
        let fontSize = max(MarkLayout.markSize(box, in: imageRect) / 2, 10)
        let textSize = (text as NSString).size(
            withAttributes: [.font: UIFont.systemFont(ofSize: fontSize, weight: .bold)])
        let rect = MarkLayout.labelRect(
            box, labelSize: CGSize(width: ceil(textSize.width) + 6, height: ceil(textSize.height)),
            others: others, in: imageRect)
        Text(verbatim: text)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(.black)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .padding(.horizontal, 2)
            .frame(width: rect.width, height: rect.height)
            .background(.white, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Mark.right.color))
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)  // the mark's own label says it
    }
}

/// Problems the reader couldn't locate on the photo, still tappable.
struct UnplacedMarks: View {
    let problems: [GradedProblem]
    let onOpen: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Not found on the photo")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(problems) { problem in
                        Button {
                            onOpen(problem.number)
                        } label: {
                            HStack {
                                Text("#\(problem.number) \(problem.mark.symbol)")
                                if problem.showsRightAnswer {
                                    Text(verbatim: problem.correctAnswer)
                                        .padding(.horizontal, 6)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 4))
                                        .foregroundStyle(.black)
                                }
                            }
                            .font(.callout.bold())
                            .padding(.horizontal, 12)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(problem.mark.color.opacity(0.85), in: Capsule())
                            .foregroundStyle(problem.mark.symbolColor)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(problem.spoken)
                        .accessibilityHint("Opens the editor")
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
