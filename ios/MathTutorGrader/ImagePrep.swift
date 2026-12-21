import UIKit

/// Prepares a photo for POST /api/grade.
///
/// Claude 4.7+ models read images up to 2576 px on the long edge and 4784
/// visual tokens (28 px patches). Sending exactly that size means Claude
/// doesn't resize, the server's box math stays exact, and the body stays
/// under Vercel's 4.5 MB limit.
enum ImagePrep {
    static let maxEdge = 2576
    static let maxVisualTokens = 4784
    static let patch = 28
    static let maxBytes = 3_900_000

    /// Same algorithm as the server's `reader.resized_size` (from the Claude docs).
    static func resizedSize(width: Int, height: Int) -> (width: Int, height: Int) {
        func ceilDiv(_ a: Int) -> Int { (a + patch - 1) / patch }
        func fits(_ w: Int, _ h: Int) -> Bool {
            ceilDiv(w) * patch <= maxEdge && ceilDiv(h) * patch <= maxEdge
                && ceilDiv(w) * ceilDiv(h) <= maxVisualTokens
        }
        if fits(width, height) { return (width, height) }
        if height > width {
            let swapped = resizedSize(width: height, height: width)
            return (swapped.height, swapped.width)
        }
        let aspect = Double(width) / Double(height)
        func heightFor(_ w: Int) -> Int {
            max(Int((Double(w) / aspect).rounded(.toNearestOrEven)), 1)
        }
        var lo = 1
        var hi = width
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if fits(mid, heightFor(mid)) { lo = mid } else { hi = mid }
        }
        return (lo, heightFor(lo))
    }

    /// Upright JPEG (orientation baked into the pixels) at the size Claude reads.
    static func jpegForUpload(_ image: UIImage) -> Data {
        let pixelWidth = Int((image.size.width * image.scale).rounded())
        let pixelHeight = Int((image.size.height * image.scale).rounded())
        let target = resizedSize(width: max(pixelWidth, 1), height: max(pixelHeight, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: target.width, height: target.height)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        var data = Data()
        for quality in [0.8, 0.65, 0.5, 0.35] {
            data = rendered.jpegData(compressionQuality: quality) ?? Data()
            if data.count <= maxBytes { break }
        }
        return data
    }
}
