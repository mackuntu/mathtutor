import UIKit

/// A close-up of one answer's handwriting for the editor.
enum AnswerCrop {
    /// Room above and below the answer, as a share of its height: enough for a tall stroke,
    /// not enough to pull in the printed lines on the rows above and below.
    static let verticalPadding: CGFloat = 0.18

    /// The answer with some room around it, in the upright photo's points, kept on the photo.
    /// Sideways the room stays generous, so a multi-digit answer is never cut off.
    static func rect(_ box: Box, photoSize: CGSize) -> CGRect {
        let photo = CGRect(origin: .zero, size: photoSize)
        let answer = MarkLayout.answerRect(box, in: photo)
        let horizontal = max(answer.width, answer.height) / 2
        let vertical = answer.height * verticalPadding
        return answer.insetBy(dx: -horizontal, dy: -vertical).intersection(photo)
    }

    /// Boxes are normalized to the upright photo, so draw (which applies the orientation)
    /// instead of cropping the stored pixels.
    static func image(_ photo: UIImage, box: Box) -> UIImage? {
        let crop = rect(box, photoSize: photo.size)
        guard crop.width >= 1, crop.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = photo.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: crop.size, format: format).image { _ in
            photo.draw(at: CGPoint(x: -crop.minX, y: -crop.minY))
        }
    }
}
