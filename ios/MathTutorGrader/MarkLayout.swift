import CoreGraphics

/// Where marks go on the displayed photo.
enum MarkLayout {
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
        min(max(answerRect(box, in: imageRect).height * 1.1, 18), 44)
    }

    /// Where a tap opens the problem: the answer and its mark, at least 44 pt each way.
    static func tapRect(_ box: Box, in imageRect: CGRect) -> CGRect {
        let size = markSize(box, in: imageRect)
        let center = markCenter(box, in: imageRect, markSize: size)
        let rect = answerRect(box, in: imageRect).union(
            CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size))
        return rect.insetBy(dx: min(rect.width - 44, 0) / 2, dy: min(rect.height - 44, 0) / 2)
    }

    /// The right answer's label: under the mark, in the gutter between this column and the next.
    /// There it covers neither the child's writing nor a printed problem, here or in the next
    /// row. A label wider than the gutter gets the gutter's width (its text then shrinks).
    static func labelRect(
        _ box: Box, labelSize: CGSize, others: [Box], in imageRect: CGRect
    ) -> CGRect {
        let answer = answerRect(box, in: imageRect)
        let size = markSize(box, in: imageRect)
        let mark = markCenter(box, in: imageRect, markSize: size)
        // The answers beside this one; columns are more than 8% of the photo apart.
        let row = others.map { answerRect($0, in: imageRect) }.filter {
            abs($0.midX - answer.midX) > imageRect.width * 0.08
                && abs($0.midY - answer.midY) < imageRect.height * 0.05
        }
        var left = answer.minX
        var right = imageRect.maxX
        if let pitch = row.map({ abs($0.midX - answer.midX) }).min() {
            // A printed problem reaches about 22% of the pitch either side of its answer's center.
            left = answer.midX + pitch * 0.22
            right = min(right, answer.midX + pitch * 0.78)
        }
        // Long writing sticks out of its own column.
        if let next = row.map(\.minX).filter({ $0 > answer.maxX }).min() {
            right = min(right, next)
        }
        let width = min(labelSize.width, max(right - left, 0))
        return CGRect(
            x: max(min(mark.x - width / 2, right - width), left),
            y: max(mark.y + size / 2, answer.maxY), width: width, height: labelSize.height)
    }
}
