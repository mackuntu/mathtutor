import UIKit
import XCTest

@testable import MathTutorGrader

final class FakeAPI: GraderAPI {
    var gradeResults: [Result<GradeResult, Error>] = []
    /// Answers for `edit`, in order.
    var editResults: [Result<GradeResult, Error>] = []
    /// Runs before `edit` answers, to look at the state while saving.
    var whileSaving: (() async -> Void)?
    var recent: [RecentWorksheet] = []
    private(set) var gradeCalls: [(jpeg: Data, worksheetId: String?)] = []
    private(set) var editCalls: [(worksheetId: String, edits: GradeEdits)] = []

    func ping() async throws {}

    func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult {
        gradeCalls.append((jpeg, worksheetId))
        return try gradeResults.removeFirst().get()
    }

    func edit(worksheetId: String, edits: GradeEdits) async throws -> GradeResult {
        editCalls.append((worksheetId, edits))
        await whileSaving?()
        return try editResults.removeFirst().get()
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
        XCTAssertEqual(model.editor?.result.serial, "WS-1a2b3c4d")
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

    func testResetClearsSession() async {
        api.gradeResults = [.success(sample)]
        await model.grade(photo)

        model.reset()

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.editor)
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

    func testZoomGrowsAboutTheCenterThenMoves() {
        let rect = MarkLayout.zoomed(
            CGRect(x: 50, y: 0, width: 100, height: 100), scale: 2,
            offset: CGSize(width: 5, height: -10), in: CGSize(width: 200, height: 100))
        XCTAssertEqual(rect, CGRect(x: 5, y: -60, width: 200, height: 200))
    }

    // A sheet at phone width: columns 70 pt apart, rows 38 pt apart.
    private let phone = CGRect(x: 0, y: 0, width: 370, height: 490)

    private func answer(column: Int, row: Int, width: Double = 28, height: Double = 11) -> Box {
        let x = 45 + 70 * Double(column)
        let y = 100 + 38 * Double(row)
        return Box(
            x0: (x - width / 2) / 370, y0: (y - height / 2) / 490,
            x1: (x + width / 2) / 370, y1: (y + height / 2) / 490)
    }

    func testTapTargetCoversAnswerAndMarkAndIsAtLeast44() {
        let box = answer(column: 1, row: 1)
        let target = MarkLayout.tapRect(box, in: phone)
        let size = MarkLayout.markSize(box, in: phone)
        let mark = MarkLayout.markCenter(box, in: phone, markSize: size)
        XCTAssertTrue(target.contains(MarkLayout.answerRect(box, in: phone)))
        XCTAssertTrue(target.contains(mark))
        XCTAssertGreaterThanOrEqual(target.width, 43.999)
        XCTAssertGreaterThanOrEqual(target.height, 43.999)
        // Still clear of the next column's answer.
        XCTAssertLessThan(
            target.maxX, MarkLayout.answerRect(answer(column: 2, row: 1), in: phone).minX)
    }

    func testLabelStaysBetweenItsAnswerAndTheNextColumn() {
        let boxes = (0..<10).flatMap { row in (0..<5).map { self.answer(column: $0, row: row) } }
        for box in boxes {
            for width in [12.0, 40, 60] {
                let label = MarkLayout.labelRect(
                    box, labelSize: CGSize(width: width, height: 12), others: boxes, in: phone)
                XCTAssertGreaterThan(label.width, 0)
                XCTAssertLessThanOrEqual(label.maxX, phone.maxX)
                for other in boxes {
                    XCTAssertFalse(
                        label.intersects(MarkLayout.answerRect(other, in: phone)),
                        "\(label) covers \(other)")
                }
            }
        }
    }

    func testLabelIsInTheGutterUnderItsMark() {
        let box = answer(column: 1, row: 0)
        let row = [answer(column: 0, row: 0), box, answer(column: 2, row: 0)]
        let center = 45 + 70.0

        let short = MarkLayout.labelRect(
            box, labelSize: CGSize(width: 16, height: 12), others: row, in: phone)
        let size = MarkLayout.markSize(box, in: phone)
        let mark = MarkLayout.markCenter(box, in: phone, markSize: size)
        XCTAssertEqual(short.midX, mark.x, accuracy: 0.001)
        XCTAssertEqual(short.minY, mark.y + size / 2, accuracy: 0.001)
        XCTAssertEqual(short.width, 16, accuracy: 0.001)

        let long = MarkLayout.labelRect(
            box, labelSize: CGSize(width: 60, height: 12), others: row, in: phone)
        XCTAssertEqual(long.minX, center + 70 * 0.22, accuracy: 0.001)
        XCTAssertEqual(long.maxX, center + 70 * 0.78, accuracy: 0.001)
    }

    func testLabelStopsAtLongWritingInTheNextColumn() {
        let next = answer(column: 1, row: 0, width: 60)
        let label = MarkLayout.labelRect(
            answer(column: 0, row: 0), labelSize: CGSize(width: 60, height: 12), others: [next],
            in: phone)
        XCTAssertEqual(
            label.maxX, MarkLayout.answerRect(next, in: phone).minX, accuracy: 0.001)
    }
}
