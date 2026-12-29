import UIKit
import XCTest

@testable import MathTutorGrader

final class ImagePrepTests: XCTestCase {
    /// Same cases as the server's tests/test_reader.py.
    func testResizedSizeMatchesServer() {
        XCTAssertTrue(ImagePrep.resizedSize(width: 1652, height: 2208) == (1652, 2208))
        XCTAssertTrue(ImagePrep.resizedSize(width: 1000, height: 1000) == (1000, 1000))
        XCTAssertTrue(ImagePrep.resizedSize(width: 3024, height: 4032) == (1659, 2212))
        XCTAssertTrue(ImagePrep.resizedSize(width: 4032, height: 3024) == (2212, 1659))
        XCTAssertTrue(ImagePrep.resizedSize(width: 5000, height: 1000) == (2576, 515))
    }

    func testJpegForUploadIsUprightAtClaudeSizeAndSmall() throws {
        // A landscape bitmap tagged "right" orientation displays as portrait.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bitmap = UIGraphicsImageRenderer(
            size: CGSize(width: 4032, height: 3024), format: format
        ).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4032, height: 3024))
            UIColor.black.setFill()
            context.fill(CGRect(x: 100, y: 100, width: 800, height: 400))
        }
        let photo = UIImage(cgImage: bitmap.cgImage!, scale: 1, orientation: .right)

        let data = ImagePrep.jpegForUpload(photo)

        XCTAssertLessThanOrEqual(data.count, ImagePrep.maxBytes)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8])
        let decoded = try XCTUnwrap(UIImage(data: data)?.cgImage)
        XCTAssertEqual(decoded.width, 1659)
        XCTAssertEqual(decoded.height, 2212)
    }
}

final class AnswerCropTests: XCTestCase {
    func testRectAddsRoomAroundTheAnswerButStaysOnThePhoto() {
        let size = CGSize(width: 1000, height: 2000)
        let middle = AnswerCrop.rect(Box(x0: 0.4, y0: 0.5, x1: 0.5, y1: 0.52), photoSize: size)
        XCTAssertEqual(middle.minX, 350, accuracy: 0.001)
        // Above and below, only 18% of the answer's height (40), so the rows around stay out.
        XCTAssertEqual(middle.minY, 992.8, accuracy: 0.001)
        XCTAssertEqual(middle.width, 200, accuracy: 0.001)
        XCTAssertEqual(middle.height, 54.4, accuracy: 0.001)

        let corner = AnswerCrop.rect(Box(x0: 0.95, y0: 0.99, x1: 1, y1: 1), photoSize: size)
        XCTAssertEqual(corner.maxX, 1000, accuracy: 0.001)
        XCTAssertEqual(corner.maxY, 2000, accuracy: 0.001)
    }

    func testVerticalRoomIsTighterThanTheRoomAtTheSides() {
        let size = CGSize(width: 1000, height: 1000)
        // A wide answer, 200 x 50: the old crop took 100 above and below, a whole row each way.
        let box = Box(x0: 0.3, y0: 0.4, x1: 0.5, y1: 0.45)
        let crop = AnswerCrop.rect(box, photoSize: size)
        let answer = MarkLayout.answerRect(box, in: CGRect(origin: .zero, size: size))

        XCTAssertLessThanOrEqual(AnswerCrop.verticalPadding, 0.2)
        XCTAssertGreaterThanOrEqual(AnswerCrop.verticalPadding, 0.15)
        XCTAssertEqual(answer.minY - crop.minY, answer.height * 0.18, accuracy: 0.001)
        XCTAssertEqual(crop.maxY - answer.maxY, answer.height * 0.18, accuracy: 0.001)
        // Sideways the room stays generous for multi-digit answers.
        XCTAssertEqual(answer.minX - crop.minX, 100, accuracy: 0.001)
        XCTAssertEqual(crop.maxX - answer.maxX, 100, accuracy: 0.001)
    }

    func testCropFollowsThePhotoOrientation() throws {
        // Stored landscape with the answer at the bottom left; shown rotated right, it is top left.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: format)
            .image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
                UIColor.black.setFill()
                context.fill(CGRect(x: 0, y: 200, width: 100, height: 100))
            }
        let photo = UIImage(cgImage: bitmap.cgImage!, scale: 1, orientation: .right)

        let crop = try XCTUnwrap(
            AnswerCrop.image(photo, box: Box(x0: 0, y0: 0, x1: 1.0 / 3, y1: 0.25)))

        // 100 + 50 at the right; 100 + 18 below, clipped at the top.
        XCTAssertEqual(crop.size, CGSize(width: 150, height: 118))
        XCTAssertLessThan(try brightness(crop, x: 50, y: 50), 0.1)
        XCTAssertGreaterThan(try brightness(crop, x: 130, y: 50), 0.9)
        XCTAssertGreaterThan(try brightness(crop, x: 50, y: 110), 0.9)
    }

    func testEmptyBoxHasNoCrop() {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in }
        XCTAssertNil(AnswerCrop.image(photo, box: Box(x0: 0.5, y0: 0.5, x1: 0.5, y1: 0.5)))
    }

    private func brightness(_ image: UIImage, x: CGFloat, y: CGFloat) throws -> CGFloat {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(
            CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let cgImage = try XCTUnwrap(image.cgImage)
        context.draw(
            cgImage,
            in: CGRect(
                x: -x, y: y - CGFloat(cgImage.height) + 1, width: CGFloat(cgImage.width),
                height: CGFloat(cgImage.height)))
        return CGFloat(pixel[0]) / 255
    }
}

final class SettingsTests: XCTestCase {
    func testValidURL() {
        XCTAssertNotNil(AppSettings.validURL(" https://mathtutor.mackuntu.com "))
        XCTAssertNotNil(AppSettings.validURL("https://mathtutor.mackuntu.com/"))
        XCTAssertNotNil(AppSettings.validURL("http://192.168.1.5:8080"))
        XCTAssertNil(AppSettings.validURL("mathtutor.mackuntu.com"))
        XCTAssertNil(AppSettings.validURL("ftp://x.y"))
        XCTAssertNil(AppSettings.validURL(""))
    }

    func testTokenStoreRoundTrip() {
        let store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        defer { store.delete() }
        XCTAssertNil(store.load())
        XCTAssertTrue(store.save("mt_one"))
        XCTAssertTrue(store.save("mt_two"))
        XCTAssertEqual(store.load(), "mt_two")
        store.delete()
        XCTAssertNil(store.load())
    }

    func testSettingsConfigNeedsTokenAndDefaultsServer() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        defer { store.delete() }
        let settings = AppSettings(defaults: defaults, tokens: store)

        XCTAssertEqual(settings.serverURL, "https://mathtutor.mackuntu.com")
        XCTAssertNil(settings.config)
        settings.setToken("  mt_abc \n")
        XCTAssertEqual(settings.config?.token, "mt_abc")
        XCTAssertFalse(settings.setServerURL("nope"))
        XCTAssertTrue(settings.setServerURL("http://localhost:8080"))
        XCTAssertEqual(settings.config?.baseURL.absoluteString, "http://localhost:8080")
        settings.setToken("")
        XCTAssertNil(settings.config)
        XCTAssertFalse(settings.hasToken)
    }

    func testApplyPairingSavesServerAndTokenTogether() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        defer { store.delete() }
        let settings = AppSettings(defaults: defaults, tokens: store)

        XCTAssertTrue(settings.applyPairing(server: "https://example.test", token: "mt_pair"))
        XCTAssertTrue(settings.hasToken)
        XCTAssertEqual(settings.host, "example.test")
        XCTAssertEqual(settings.config?.token, "mt_pair")
        settings.disconnect()
        XCTAssertFalse(settings.hasToken)
    }
    func testApplyFormSavesTrimmedURLAndToken() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        defer { store.delete() }
        let settings = AppSettings(defaults: defaults, tokens: store)

        XCTAssertTrue(
            settings.apply(
                server: " https://mathtutor.mackuntu.com/\n", token: "  mt_abc \n"))
        XCTAssertEqual(settings.serverURL, "https://mathtutor.mackuntu.com")
        XCTAssertEqual(settings.config?.token, "mt_abc")
        XCTAssertEqual(
            settings.config?.baseURL.absoluteString, "https://mathtutor.mackuntu.com")
        XCTAssertTrue(settings.hasToken)

        // Closing Settings with an empty token field keeps the saved token.
        XCTAssertTrue(settings.apply(server: settings.serverURL, token: ""))
        XCTAssertEqual(settings.config?.token, "mt_abc")
    }

    func testApplyRejectsInvalidURLWithoutDroppingTheSavedToken() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        let store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        defer { store.delete() }
        let settings = AppSettings(defaults: defaults, tokens: store)
        XCTAssertTrue(settings.apply(server: AppSettings.defaultServer, token: "mt_abc"))

        XCTAssertFalse(settings.apply(server: "not a url", token: "mt_other"))
        XCTAssertEqual(settings.serverURL, AppSettings.defaultServer)
        XCTAssertEqual(settings.config?.token, "mt_abc")
    }

    func testReloadedSettingsReadTheSavedURLAndToken() {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        defer { store.delete() }
        let first = AppSettings(defaults: defaults, tokens: store)
        XCTAssertTrue(first.apply(server: "https://mathtutor.mackuntu.com/", token: "mt_abc"))

        let reloaded = AppSettings(defaults: defaults, tokens: store)
        XCTAssertEqual(reloaded.serverURL, "https://mathtutor.mackuntu.com")
        XCTAssertEqual(reloaded.config?.token, "mt_abc")
        XCTAssertTrue(reloaded.hasToken)
    }
}
