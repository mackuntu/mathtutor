import UIKit

/// One problem as drawn on the photo, in view coordinates.
struct PlacedProblem: Identifiable {
    let problem: GradedProblem
    /// What the child wrote.
    let answer: CGRect
    /// The square around the round mark.
    let mark: CGRect
    /// The right answer beside a ✗; nil if there is no room for it.
    var label: AnswerLabel?

    var id: Int { problem.number }

    /// From the edge of the round mark; 0 inside.
    func distanceFromMark(to point: CGPoint) -> CGFloat {
        max(hypot(point.x - mark.midX, point.y - mark.midY) - mark.width / 2, 0)
    }

    /// From the nearest of what is drawn for this problem: answer, mark and label.
    func distance(to point: CGPoint) -> CGFloat {
        [answer, label?.rect].compactMap { $0?.distance(to: point) }
            .reduce(distanceFromMark(to: point), min)
    }
}

extension CGRect {
    fileprivate func distance(to point: CGPoint) -> CGFloat {
        hypot(max(minX - point.x, point.x - maxX, 0), max(minY - point.y, point.y - maxY, 0))
    }
}

struct AnswerLabel {
    let text: String
    let font: UIFont
    let rect: CGRect
}

/// Where marks go on the displayed photo, and which problem a tap there opens.
enum MarkLayout {
    /// The smallest mark, readable on a whole sheet at phone width.
    static let minMarkSize: CGFloat = 18
    /// How far from a problem's mark or answer a tap still opens it: 44 pt across the smallest
    /// mark, when no other problem is nearer.
    static let tapReach = (44 - minMarkSize) / 2
    static let minLabelFontSize: CGFloat = 8

    /// The rect an image of `imageSize` occupies when aspect-fit into `container`.
    static func fittedRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
            width: size.width, height: size.height)
    }

    /// `rect` scaled about the container's center, then moved by `offset`.
    static func zoomed(
        _ rect: CGRect, scale: CGFloat, offset: CGSize, in container: CGSize
    ) -> CGRect {
        CGRect(
            x: container.width / 2 + (rect.minX - container.width / 2) * scale + offset.width,
            y: container.height / 2 + (rect.minY - container.height / 2) * scale + offset.height,
            width: rect.width * scale, height: rect.height * scale)
    }

    /// The answer's box in view coordinates.
    static func answerRect(_ box: Box, in imageRect: CGRect) -> CGRect {
        CGRect(
            x: imageRect.minX + box.x0 * imageRect.width,
            y: imageRect.minY + box.y0 * imageRect.height,
            width: (box.x1 - box.x0) * imageRect.width,
            height: (box.y1 - box.y0) * imageRect.height)
    }

    /// Mark center: just right of the answer, vertically centered, kept on the photo.
    static func markCenter(_ box: Box, in imageRect: CGRect, markSize: CGFloat) -> CGPoint {
        let answer = answerRect(box, in: imageRect)
        let x = min(answer.maxX + markSize * 0.6, imageRect.maxX - markSize / 2)
        return CGPoint(x: x, y: answer.midY)
    }

    /// Marks scale with the answer height, within readable limits.
    static func markSize(_ box: Box, in imageRect: CGRect) -> CGFloat {
        min(max(answerRect(box, in: imageRect).height * 1.1, minMarkSize), 44)
    }

    /// Every located problem: its answer, its mark, and the right answer beside a ✗.
    static func place(
        _ problems: [GradedProblem], columns: SheetColumns, in imageRect: CGRect
    ) -> [PlacedProblem] {
        var placed = problems.compactMap { problem in
            problem.box.map { box in
                let size = markSize(box, in: imageRect)
                let center = markCenter(box, in: imageRect, markSize: size)
                return PlacedProblem(
                    problem: problem, answer: answerRect(box, in: imageRect),
                    mark: CGRect(
                        x: center.x - size / 2, y: center.y - size / 2, width: size, height: size))
            }
        }
        let taken = placed.flatMap { [$0.answer, $0.mark] }
        for index in placed.indices where placed[index].problem.showsRightAnswer {
            let mark = placed[index].mark
            let y = (mark.midY - imageRect.minY) / imageRect.height
            guard let gutterEnd = columns.gutterEnd(after: placed[index].id, at: y)
            else { continue }
            // Long writing and its mark stick out of their own column.
            let beside = taken.filter {
                $0.maxX > mark.maxX && $0.minY < mark.maxY && $0.maxY > mark.minY
            }
            let end = beside.map(\.minX).reduce(imageRect.minX + gutterEnd * imageRect.width, min)
            placed[index].label = label(
                placed[index].problem.correctAnswer, beside: mark, upTo: end)
        }
        return placed
    }

    /// The right answer, level with its mark and no taller, in the largest text that ends
    /// before `end`; nil if even the smallest doesn't.
    private static func label(
        _ text: String, beside mark: CGRect, upTo end: CGFloat
    ) -> AnswerLabel? {
        let gap: CGFloat = 1
        let largest = max((mark.width / 2).rounded(), 10)
        for fontSize in stride(from: largest, through: minLabelFontSize, by: -1) {
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
            let textSize = (text as NSString).size(withAttributes: [.font: font])
            let size = CGSize(
                width: ceil(textSize.width + fontSize * 0.4), height: ceil(textSize.height))
            if mark.maxX + gap + size.width + gap <= end {
                let origin = CGPoint(x: mark.maxX + gap, y: mark.midY - size.height / 2)
                return AnswerLabel(text: text, font: font, rect: CGRect(origin: origin, size: size))
            }
        }
        return nil
    }

    /// The number of the problem a tap opens: the one whose mark is there, else the one drawn
    /// nearest. nil on empty paper, more than `tapReach` from all of them.
    ///
    /// Rows are closer together than a finger is wide, so targets of a fixed size would overlap
    /// and open a neighbor.
    static func problem(at point: CGPoint, among placed: [PlacedProblem]) -> Int? {
        // Where marks overlap, the last one is on top.
        if let tapped = placed.last(where: { $0.distanceFromMark(to: point) == 0 }) {
            return tapped.id
        }
        let nearest = placed.min { $0.distance(to: point) < $1.distance(to: point) }
        return nearest.flatMap { $0.distance(to: point) <= tapReach ? $0.id : nil }
    }
}
