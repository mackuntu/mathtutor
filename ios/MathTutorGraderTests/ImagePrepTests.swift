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

final class SettingsTests: XCTestCase {
    func testValidURL() {
        XCTAssertNotNil(AppSettings.validURL(" https://mathtutor.mackuntu.com "))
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
}
