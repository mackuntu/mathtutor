import UIKit
import XCTest

@testable import MathTutorGrader

final class FakeAPI: GraderAPI {
    var gradeResults: [Result<GradeResult, Error>] = []
    var setMarksError: Error?
    var recent: [RecentWorksheet] = []
    private(set) var gradeCalls: [(jpeg: Data, worksheetId: String?)] = []
    private(set) var markCalls: [(String, [Int: Mark])] = []

    func ping() async throws {}

    func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult {
        gradeCalls.append((jpeg, worksheetId))
        return try gradeResults.removeFirst().get()
    }

    func setMarks(worksheetId: String, marks: [Int: Mark]) async throws -> GradeResult {
        markCalls.append((worksheetId, marks))
        if let setMarksError { throw setMarksError }
        return try APIClient.decoder().decode(GradeResult.self, from: Data(ModelsTests.gradeJSON.utf8))
    }

    func recentWorksheets() async throws -> [RecentWorksheet] { recent }
}

@MainActor
final class GraderModelTests: XCTestCase {
    let photo = UIImage()
    var api: FakeAPI!
    var model: GraderModel!

    var sample: GradeResult {
        try! APIClient.decoder().decode(GradeResult.self, from: Data(ModelsTests.gradeJSON.utf8))
    }

    override func setUp() async throws {
        api = FakeAPI()
        model = GraderModel(api: api, prepare: { _ in Data([0xFF, 0xD8]) })
    }

    func testPhotoGradedShowsResult() async {
        api.gradeResults = [.success(sample)]

        await model.grade(photo)

        XCTAssertEqual(model.phase, .result)
        XCTAssertEqual(model.result?.serial, "WS-1a2b3c4d")
        XCTAssertEqual(api.gradeCalls.first?.jpeg, Data([0xFF, 0xD8]))
        XCTAssertNil(api.gradeCalls.first?.worksheetId)
    }

    func testUnknownSerialOpensPickerThenRegradesSamePhotoWithId() async {
        let sheet = RecentWorksheet(
            id: "w-9", serial: "WS-99999999", childName: "Bob", createdAt: 1, problemCount: 50,
            status: "ungraded")
        api.recent = [sheet]
        api.gradeResults = [.failure(APIError.needsPicker(serial: "WS-12345678")), .success(sample)]

        await model.grade(photo)
        XCTAssertEqual(model.phase, .picking(serial: "WS-12345678"))
        XCTAssertEqual(model.recent, [sheet])

        await model.pick(sheet)
        XCTAssertEqual(model.phase, .result)
        XCTAssertEqual(api.gradeCalls.map(\.worksheetId), [nil, "w-9"])
        XCTAssertEqual(api.gradeCalls[1].jpeg, api.gradeCalls[0].jpeg)
    }

    func testFailedPickKeepsPickerOpen() async {
        api.gradeResults = [
            .failure(APIError.needsPicker(serial: nil)), .failure(APIError.offline),
        ]
        await model.grade(photo)
        await model.pick(
            RecentWorksheet(
                id: "w", serial: "WS-1", childName: "A", createdAt: 1, problemCount: 1,
                status: "ungraded"))

        XCTAssertEqual(model.phase, .picking(serial: nil))
        XCTAssertEqual(model.errorMessage, APIError.offline.errorDescription)
    }

    func testGradingErrorReturnsHomeWithMessage() async {
        api.gradeResults = [
            .failure(APIError.server(code: "not_a_worksheet", message: "Not a MathTutor sheet."))
        ]

        await model.grade(photo)

        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.errorMessage, "Not a MathTutor sheet.")
    }

    func testFlipCyclesAndSaves() async {
        api.gradeResults = [.success(sample)]
        await model.grade(photo)

        await model.flip(3)  // check -> right

        XCTAssertEqual(model.result?.problems[2].mark, .right)
        XCTAssertEqual(model.result?.currentTally, Tally(right: 2, wrong: 1, check: 0))
        XCTAssertEqual(api.markCalls.first?.0, "1a2b3c4d-0000")
        XCTAssertEqual(api.markCalls.first?.1, [3: .right])
    }

    func testFlipRevertsWhenSaveFails() async {
        api.gradeResults = [.success(sample)]
        api.setMarksError = APIError.offline
        await model.grade(photo)

        await model.flip(1)  // right -> wrong, then fails

        XCTAssertEqual(model.result?.problems[0].mark, .right)
        XCTAssertNotNil(model.errorMessage)
    }

    func testResetClearsSession() async {
        api.gradeResults = [.success(sample)]
        await model.grade(photo)

        model.reset()

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.result)
        XCTAssertNil(model.photo)
    }
}

final class MarkLayoutTests: XCTestCase {
    func testFittedRectCentersPortraitPhotoInWideContainer() {
        let rect = MarkLayout.fittedRect(
            imageSize: CGSize(width: 300, height: 400), in: CGSize(width: 600, height: 400))
        XCTAssertEqual(rect, CGRect(x: 150, y: 0, width: 300, height: 400))
    }

    func testAnswerRectAndMarkSitRightOfAnswer() {
        let imageRect = CGRect(x: 150, y: 0, width: 300, height: 400)
        let box = Box(x0: 0.1, y0: 0.5, x1: 0.2, y1: 0.55)

        let answer = MarkLayout.answerRect(box, in: imageRect)
        XCTAssertEqual(answer.minX, 180, accuracy: 0.001)
        XCTAssertEqual(answer.minY, 200, accuracy: 0.001)
        XCTAssertEqual(answer.width, 30, accuracy: 0.001)
        XCTAssertEqual(answer.height, 20, accuracy: 0.001)

        let size = MarkLayout.markSize(box, in: imageRect)
        XCTAssertEqual(size, 22, accuracy: 0.001)
        let center = MarkLayout.markCenter(box, in: imageRect, markSize: size)
        XCTAssertGreaterThan(center.x, answer.maxX)
        XCTAssertEqual(center.y, answer.midY, accuracy: 0.001)
    }

    func testMarkStaysOnPhotoAtRightEdge() {
        let imageRect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let box = Box(x0: 0.9, y0: 0.1, x1: 1.0, y1: 0.2)
        let size = MarkLayout.markSize(box, in: imageRect)
        let center = MarkLayout.markCenter(box, in: imageRect, markSize: size)
        XCTAssertLessThanOrEqual(center.x + size / 2, 100.001)
    }

    func testMarkSizeIsClamped() {
        let imageRect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        XCTAssertEqual(MarkLayout.markSize(Box(x0: 0, y0: 0, x1: 0.1, y1: 0.001), in: imageRect), 18)
        XCTAssertEqual(MarkLayout.markSize(Box(x0: 0, y0: 0, x1: 0.1, y1: 0.5), in: imageRect), 44)
    }
}
