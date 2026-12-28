import SwiftUI

/// The photo with ✓/✗/? beside each answer, and the right answer beside each ✗ that has room
/// for it. Tap an answer or a mark to open it, pinch to zoom, drag to pan, double-tap to reset.
struct PhotoMarksView: View {
    let photo: UIImage
    let problems: [GradedProblem]
    let onOpen: (Int) -> Void
    private let columns: SheetColumns

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    init(photo: UIImage, problems: [GradedProblem], onOpen: @escaping (Int) -> Void) {
        self.photo = photo
        self.problems = problems
        self.onOpen = onOpen
        columns = SheetColumns(problems)
    }

    private var unplaced: [GradedProblem] { problems.filter { $0.box == nil } }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                // Laid out at the zoomed size (not scaled), so marks and labels stay sharp
                // and leave more of the handwriting free as the photo grows.
                let imageRect = MarkLayout.zoomed(
                    MarkLayout.fittedRect(imageSize: photo.size, in: geometry.size),
                    scale: scale, offset: offset, in: geometry.size)
                let placed = MarkLayout.place(problems, columns: columns, in: imageRect)
                ZStack {
                    Image(uiImage: photo)
                        .resizable()
                        .accessibilityLabel("Photo of the worksheet")
                        .frame(width: imageRect.width, height: imageRect.height)
                        .position(x: imageRect.midX, y: imageRect.midY)
                    ForEach(placed) { item in
                        PhotoMark(placed: item) { onOpen(item.id) }
                        if let label = item.label { RightAnswerLabel(label: label) }
                    }
                }
                .contentShape(Rectangle())
                .gesture(zoomAndPan)
                .onTapGesture(count: 2) { resetZoom() }
                // One handler for the whole photo: marks are too close together to each have
                // a target large enough for a finger.
                .onTapGesture { point in
                    if let number = MarkLayout.problem(at: point, among: placed) { onOpen(number) }
                }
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

/// The mark. Taps go to the photo; VoiceOver gets a button over the answer and its mark.
private struct PhotoMark: View {
    let placed: PlacedProblem
    let action: () -> Void

    var body: some View {
        let mark = placed.mark
        let frame = placed.answer.union(mark)
        MarkSymbol(mark: placed.problem.mark, size: mark.width)
            .position(x: mark.midX - frame.minX, y: mark.midY - frame.minY)
            .frame(width: frame.width, height: frame.height)
            .contentShape(.accessibility, Rectangle())
            .accessibilityElement()
            .accessibilityLabel(placed.problem.spoken)
            .accessibilityHint("Opens the editor")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
            .position(x: frame.midX, y: frame.midY)
    }
}

/// The right answer beside a ✗. Part of the photo, so it follows the zoom, not the text size.
private struct RightAnswerLabel: View {
    let label: AnswerLabel

    var body: some View {
        Text(verbatim: label.text)
            .font(Font(label.font as CTFont))
            .foregroundStyle(.black)
            .fixedSize()
            .frame(width: label.rect.width, height: label.rect.height)
            .background(.white, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Mark.right.color))
            .position(x: label.rect.midX, y: label.rect.midY)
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
