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

    // MARK: A whole sheet

    /// 50 problems, all wrong, as on a photo 390 pt wide. Spacing and sizes are measured from
    /// sheets the site printed.
    private enum Sheet {
        static let photo = CGRect(x: 0, y: 0, width: 390, height: 505)
        static let answers = [("7", 5.0), ("5/8", 12), ("150", 13), ("11:15", 21), ("16962", 24)]

        /// The answer's column and row both change its length.
        static func answer(_ number: Int) -> (text: String, width: Double) {
            let index = number - 1
            return answers[(index % 5 + index / 5) % 5]
        }

        /// Of the printed problem; children don't write exactly in the middle.
        static func center(_ number: Int) -> CGPoint {
            let index = number - 1
            return CGPoint(x: 54.8 + 71.6 * Double(index % 5), y: 92 + 27 * Double(index / 5))
        }

        static func written(_ number: Int) -> CGRect {
            let offset = [0.0, 3, -2, 2, -3, 1, -1][number % 7]
            let width = answer(number).width
            return CGRect(
                x: center(number).x + offset - width / 2, y: center(number).y - 3.6, width: width,
                height: 7.2)
        }

        /// The widest print, above the answer: it sticks out to the right of its column.
        static func printed(_ number: Int) -> CGRect {
            CGRect(x: center(number).x - 13.6, y: center(number).y - 17, width: 45, height: 8)
        }

        static func problems(unlocated: Set<Int> = []) -> [GradedProblem] {
            (1...50).map { number in
                let rect = written(number)
                return GradedProblem(
                    number: number, kidAnswer: "0", correctAnswer: answer(number).text,
                    mark: .wrong,
                    box: unlocated.contains(number)
                        ? nil
                        : Box(
                            x0: rect.minX / 390, y0: rect.minY / 505, x1: rect.maxX / 390,
                            y1: rect.maxY / 505))
            }
        }

        /// `rect` where it is when the photo is shown in `imageRect`.
        static func shown(_ rect: CGRect, in imageRect: CGRect) -> CGRect {
            let scale = imageRect.width / 390
            return CGRect(
                x: imageRect.minX + rect.minX * scale, y: imageRect.minY + rect.minY * scale,
                width: rect.width * scale, height: rect.height * scale)
        }
    }

    private func place(_ problems: [GradedProblem], in imageRect: CGRect) -> [PlacedProblem] {
        MarkLayout.place(problems, columns: SheetColumns(problems), in: imageRect)
    }

    func testEveryPointOfAMarkOpensItsOwnProblem() {
        for rowPitch in [27.0, 20] {
            let scale = rowPitch / 27
            let placed = place(
                Sheet.problems(),
                in: Sheet.photo.applying(CGAffineTransform(scaleX: scale, y: scale)))
            XCTAssertEqual(placed[5].mark.midY - placed[0].mark.midY, rowPitch, accuracy: 0.001)
            for item in placed {
                let mark = item.mark
                var opened: Set<Int?> = []
                for x in stride(from: mark.minX, through: mark.maxX, by: 0.5) {
                    for y in stride(from: mark.minY, through: mark.maxY, by: 0.5)
                    where hypot(x - mark.midX, y - mark.midY) <= mark.width / 2 {
                        opened.insert(MarkLayout.problem(at: CGPoint(x: x, y: y), among: placed))
                    }
                }
                XCTAssertEqual(opened, [item.id], "rows \(rowPitch) pt apart")
            }
        }
    }

    func testATapBesideAMarkOpensTheNearestProblem() throws {
        let placed = place(Sheet.problems(), in: Sheet.photo)
        func opened(_ x: CGFloat, _ y: CGFloat) -> Int? {
            MarkLayout.problem(at: CGPoint(x: x, y: y), among: placed)
        }
        let (above, below) = (placed[10], placed[15])
        XCTAssertEqual(opened(above.answer.midX, above.answer.midY), above.id)
        let middle = (above.mark.maxY + below.mark.minY) / 2
        XCTAssertEqual(opened(above.mark.midX, middle - 1), above.id)
        XCTAssertEqual(opened(below.mark.midX, middle + 1), below.id)
        // A label belongs to its problem up to its far end, which is nearer to the next answer.
        let label = try XCTUnwrap(above.label)
        XCTAssertEqual(opened(label.rect.maxX - 1, label.rect.midY), above.id)
    }

    func testATapOnEmptyPaperOpensNothing() {
        let placed = place(Sheet.problems(), in: Sheet.photo)
        let first = placed[0]
        func opened(above distance: CGFloat) -> Int? {
            MarkLayout.problem(
                at: CGPoint(x: first.mark.midX, y: first.mark.midY - distance), among: placed)
        }
        // Without neighbors a finger has the usual 44 pt.
        XCTAssertEqual(opened(above: 22), first.id)
        XCTAssertNil(opened(above: 23))
        XCTAssertNil(MarkLayout.problem(at: CGPoint(x: 200, y: 450), among: placed))
        XCTAssertNil(MarkLayout.problem(at: .zero, among: []))
    }

    func testOfTwoOverlappingMarksTheTopOneOpens() {
        // Much smaller than any phone shows it: marks keep their size and overlap.
        let placed = place(
            Sheet.problems(), in: Sheet.photo.applying(CGAffineTransform(scaleX: 0.5, y: 0.5)))
        let (under, top) = (placed[0].mark, placed[5].mark)
        XCTAssertLessThan(top.minY, under.maxY)
        XCTAssertEqual(
            MarkLayout.problem(at: CGPoint(x: top.midX, y: top.minY + 1), among: placed), 6)
        XCTAssertEqual(
            MarkLayout.problem(at: CGPoint(x: under.midX, y: under.minY + 1), among: placed), 1)
    }

    func testLabelsCoverNothingAtAnyZoom() {
        // Everything located; a few neighbors missing; most rows; the whole fourth column.
        let fourthColumn = Set(stride(from: 4, through: 50, by: 5))
        for unlocated in [[], [2, 14, 25, 33], Set(3...40), fourthColumn] {
            let problems = Sheet.problems(unlocated: unlocated)
            for zoom in [0.8, 1, 1.5, 2, 3, 6] {
                let imageRect = MarkLayout.zoomed(
                    Sheet.photo, scale: zoom, offset: CGSize(width: 7, height: -11),
                    in: Sheet.photo.size)
                let placed = place(problems, in: imageRect)
                for item in placed {
                    guard let label = item.label?.rect else { continue }
                    let context = "label of \(item.id) at \(zoom)x, without \(unlocated.sorted())"
                    XCTAssertLessThanOrEqual(label.maxX, imageRect.maxX, context)
                    for other in placed {
                        XCTAssertFalse(label.intersects(other.mark), "\(context): mark \(other.id)")
                    }
                    // The unlocated ones are on the paper too.
                    for number in 1...50 {
                        for rect in [Sheet.written(number), Sheet.printed(number)] {
                            XCTAssertFalse(
                                label.intersects(Sheet.shown(rect, in: imageRect)),
                                "\(context): \(number)")
                        }
                    }
                }
                // Zooming makes room for all of them.
                if zoom >= 2 { XCTAssertTrue(placed.allSatisfy { $0.label != nil }, "\(zoom)") }
            }
        }
    }

    func testLabelIsBesideItsMarkInTheLargestTextThatFits() throws {
        let placed = place(Sheet.problems(), in: Sheet.photo)
        for item in placed {
            guard let label = item.label else { continue }
            XCTAssertEqual(label.rect.minX, item.mark.maxX + 1, accuracy: 0.001)
            XCTAssertEqual(label.rect.midY, item.mark.midY, accuracy: 0.001)
            XCTAssertLessThanOrEqual(label.rect.height, item.mark.height)
        }
        // In the first column, from the shortest answer to the longest.
        XCTAssertEqual(placed[0].label?.text, "7")
        XCTAssertEqual(placed[0].label?.font.pointSize, 10)
        XCTAssertEqual(placed[15].label?.text, "11:15")
        XCTAssertEqual(placed[15].label?.font.pointSize, 8)
        XCTAssertEqual(placed[20].problem.correctAnswer, "16962")
        XCTAssertNil(placed[20].label)
        // The last column has the room to the photo's edge.
        XCTAssertEqual(placed[4].problem.correctAnswer, "16962")
        XCTAssertNil(placed[4].label)
        XCTAssertEqual(placed[14].label?.text, "5/8")
    }

    func testLabelStopsAtLongWritingInTheNextColumn() throws {
        var problems = Sheet.problems()
        let next = Sheet.center(2)
        problems[1] = GradedProblem(
            number: 2, kidAnswer: "0", correctAnswer: "5/8", mark: .right,
            box: Box(
                x0: (next.x - 40) / 390, y0: (next.y - 4) / 505, x1: (next.x + 40) / 390,
                y1: (next.y + 4) / 505))
        for (zoom, fits) in [(1.0, false), (4, true)] {
            let placed = place(
                problems, in: Sheet.photo.applying(CGAffineTransform(scaleX: zoom, y: zoom)))
            XCTAssertEqual(placed[0].label != nil, fits)
            if let label = placed[0].label {
                XCTAssertLessThanOrEqual(label.rect.maxX, placed[1].answer.minX)
            }
        }
    }

    func testOnlyAWrongAnswerWithAKeyHasALabel() {
        let sheet = Sheet.problems()
        func label(_ mark: Mark, _ correct: String) -> AnswerLabel? {
            var problems = sheet
            problems[0] = GradedProblem(
                number: 1, kidAnswer: "0", correctAnswer: correct, mark: mark, box: sheet[0].box)
            return place(problems, in: Sheet.photo)[0].label
        }
        XCTAssertNotNil(label(.wrong, "7"))
        XCTAssertNil(label(.wrong, ""))
        XCTAssertNil(label(.right, "7"))
        XCTAssertNil(label(.check, "7"))
    }

    // MARK: Columns

    /// Columns 0.18 apart that lean with the photo: `lean` is how far they move from top to bottom.
    private func leaning(_ lean: [Double], unlocated: Set<Int> = []) -> SheetColumns {
        SheetColumns(
            (1...50).map { number in
                let (column, y) = ((number - 1) % 5, 0.1 + 0.08 * Double((number - 1) / 5))
                let x = 0.14 + 0.18 * Double(column) + lean[column] * y
                return GradedProblem(
                    number: number, kidAnswer: "0", correctAnswer: "1", mark: .wrong,
                    box: unlocated.contains(number)
                        ? nil : Box(x0: x - 0.02, y0: y - 0.01, x1: x + 0.02, y1: y + 0.01))
            })
    }

    func testGutterFollowsATiltedPhoto() throws {
        // Fanning out toward the bottom, as when the phone is held at an angle.
        let columns = leaning([-0.06, -0.03, 0, 0.03, 0.06])
        for y in [0.1, 0.5, 0.82] {
            let end = try XCTUnwrap(columns.gutterEnd(after: 12, at: y))
            let (own, next) = (0.14 + 0.18 - 0.03 * y, 0.14 + 0.36)
            XCTAssertEqual(end, next - 0.22 * (next - own), accuracy: 0.0001)
        }
        XCTAssertEqual(columns.gutterEnd(after: 50, at: 0.5), 1)
    }

    func testGutterIsKnownBesideUnlocatedAnswers() throws {
        let level = [0.0, 0, 0, 0, 0]
        let all = try XCTUnwrap(leaning(level).gutterEnd(after: 13, at: 0.3))
        let secondColumn = Set(stride(from: 2, through: 50, by: 5))
        let lastColumns = Set((1...50).filter { ($0 - 1) % 5 > 2 })
        for unlocated in [[14], secondColumn, lastColumns] {
            let columns = leaning(level, unlocated: unlocated)
            XCTAssertEqual(
                try XCTUnwrap(columns.gutterEnd(after: 13, at: 0.3)), all, accuracy: 0.0001)
        }
        // One column alone says nothing about the next.
        XCTAssertNil(
            leaning(level, unlocated: Set((1...50).filter { ($0 - 1) % 5 != 2 }))
                .gutterEnd(after: 13, at: 0.3))
    }
}
