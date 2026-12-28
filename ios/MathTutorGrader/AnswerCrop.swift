import UIKit

/// A close-up of one answer's handwriting for the editor.
enum AnswerCrop {
    /// The answer with some room around it, in the upright photo's points, kept on the photo.
    static func rect(_ box: Box, photoSize: CGSize) -> CGRect {
        let photo = CGRect(origin: .zero, size: photoSize)
        let answer = MarkLayout.answerRect(box, in: photo)
        let padding = max(answer.width, answer.height) / 2
        return answer.insetBy(dx: -padding, dy: -padding).intersection(photo)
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
