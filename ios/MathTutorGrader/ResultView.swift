import SwiftUI

/// The photo with ✓/✗/? beside each answer, a tally, pinch-to-zoom and tap-to-flip.
struct ResultView: View {
    let photo: UIImage
    let result: GradeResult
    let onFlip: (Int) -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private var unplaced: [GradedProblem] { result.problems.filter { $0.box == nil } }

    var body: some View {
        VStack(spacing: 0) {
            Text(result.currentTally.summary)
                .font(.title2.monospacedDigit().bold())
                .padding(.vertical, 8)
                .accessibilityLabel(
                    "\(result.currentTally.right) right, \(result.currentTally.wrong) wrong, "
                        + "\(result.currentTally.check) to check")
            Text("\(result.serial) · tap a mark to change it")
                .font(.caption)
                .foregroundStyle(.secondary)
            GeometryReader { geometry in
                let imageRect = MarkLayout.fittedRect(imageSize: photo.size, in: geometry.size)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    ForEach(result.problems.filter { $0.box != nil }) { problem in
                        MarkButton(problem: problem, imageRect: imageRect) { onFlip(problem.number) }
                    }
                }
                .scaleEffect(scale)
                .offset(offset)
                .gesture(zoomAndPan)
                .onTapGesture(count: 2) { resetZoom() }
            }
            .clipped()
            if !unplaced.isEmpty {
                UnplacedMarks(problems: unplaced, onFlip: onFlip)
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

extension Mark {
    var color: Color {
        switch self {
        case .right: return .green
        case .wrong: return .red
        case .check: return .yellow
        }
    }
}

struct MarkButton: View {
    let problem: GradedProblem
    let imageRect: CGRect
    let action: () -> Void

    var body: some View {
        if let box = problem.box {
            let size = MarkLayout.markSize(box, in: imageRect)
            Button(action: action) {
                Text(problem.mark.symbol)
                    .font(.system(size: size * 0.7, weight: .heavy))
                    .foregroundStyle(problem.mark == .check ? .black : .white)
                    .frame(width: size, height: size)
                    .background(problem.mark.color.opacity(0.9), in: Circle())
            }
            .buttonStyle(.plain)
            .position(MarkLayout.markCenter(box, in: imageRect, markSize: size))
            .accessibilityLabel(
                "Problem \(problem.number): \(problem.kidAnswer ?? "blank"), "
                    + "expected \(problem.correctAnswer), marked \(problem.mark.rawValue)")
        }
    }
}

/// Problems the reader couldn't locate on the photo, still tappable.
struct UnplacedMarks: View {
    let problems: [GradedProblem]
    let onFlip: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Not found on the photo")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(problems) { problem in
                        Button {
                            onFlip(problem.number)
                        } label: {
                            Text("#\(problem.number) \(problem.mark.symbol)")
                                .font(.callout.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(problem.mark.color.opacity(0.85), in: Capsule())
                                .foregroundStyle(problem.mark == .check ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
