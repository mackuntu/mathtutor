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
}
