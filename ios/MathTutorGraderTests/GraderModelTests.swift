import UIKit
import XCTest

@testable import MathTutorGrader

final class FakeAPI: GraderAPI {
    var gradeResults: [Result<GradeResult, Error>] = []
    /// Answers for `edit`, in order.
    var editResults: [Result<GradeResult, Error>] = []
    /// Runs before `edit` answers, to look at the state while saving.
    var whileSaving: (() async -> Void)?
    /// Answers for `result`, in order.
    var storedResults: [Result<GradeResult, Error>] = []
    /// Runs before `result` or `recentWorksheets` answers.
    var whileLoading: (() async -> Void)?
    var recent: [RecentWorksheet] = []
    var recentError: APIError?
    /// Runs before `grade` answers.
    var whileGrading: (() async -> Void)?
    private(set) var gradeCalls: [(jpeg: Data, worksheetId: String?)] = []
    private(set) var editCalls: [(worksheetId: String, edits: GradeEdits)] = []

    func ping() async throws {}

    func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult {
        gradeCalls.append((jpeg, worksheetId))
        let result = gradeResults.removeFirst()
        await whileGrading?()
        return try result.get()
    }

    func edit(worksheetId: String, edits: GradeEdits) async throws -> GradeResult {
        editCalls.append((worksheetId, edits))
        await whileSaving?()
        return try editResults.removeFirst().get()
    }

    func recentWorksheets(childId: String?) async throws -> [RecentWorksheet] {
        await whileLoading?()
        if let recentError { throw recentError }
        return recent
    }

    func result(worksheetId: String) async throws -> GradeResult {
        await whileLoading?()
        return try storedResults.removeFirst().get()
    }

    func children() async throws -> [ChildSummary] { [] }
}

@MainActor
final class GraderModelTests: XCTestCase {
    let photo = UIImage()
    var api: FakeAPI!
    var model: GraderModel!

    var sample: GradeResult {
        try! APIClient.decoder().decode(GradeResult.self, from: Data(ModelsTests.gradeJSON.utf8))
    }

    let sheet = RecentWorksheet(
        id: "w-9", serial: "WS-99999999", childName: "Bob", createdAt: 1, problemCount: 50,
        status: "ungraded")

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
        await model.pick(sheet)

        XCTAssertEqual(model.phase, .picking(serial: nil))
        XCTAssertEqual(
            model.failure?.message,
            "Couldn't grade the photo. Can't reach the server. Check the connection and try again.")
    }

    func testGradingErrorReturnsHomeWithMessage() async {
        api.gradeResults = [
            .failure(APIError.server(code: "not_a_worksheet", message: "Not a MathTutor sheet."))
        ]

        await model.grade(photo)

        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.failure?.message, "Couldn't grade the photo. Not a MathTutor sheet.")
        XCTAssertEqual(model.failure?.needsScan, false)
    }

    func testUnauthorizedAsksToScanAgain() async {
        api.gradeResults = [.failure(APIError.unauthorized)]

        await model.grade(photo)

        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.failure?.message, "This iPhone was disconnected from MathTutor.")
        XCTAssertEqual(model.failure?.needsScan, true)
    }

    func testFailureIsUnseenUntilShownThenStaysUntilDismissed() async {
        api.gradeResults = [.failure(APIError.offline)]
        await model.grade(photo)
        XCTAssertEqual(model.failure?.seen, false)

        model.failureSeen()
        XCTAssertEqual(model.failure?.seen, true)
        XCTAssertNotNil(model.failure?.message)

        model.dismissFailure()
        XCTAssertNil(model.failure)
    }

    func testNextUploadClearsTheFailureAndANewOneIsUnseenAgain() async {
        api.gradeResults = [
            .failure(APIError.offline), .failure(APIError.offline), .success(sample),
        ]
        await model.grade(photo)
        model.failureSeen()

        await model.grade(photo)
        XCTAssertEqual(model.failure?.seen, false)

        await model.grade(photo)
        XCTAssertEqual(model.phase, .result)
        XCTAssertNil(model.failure)
    }

    func testFailedSheetListIsAFailureUntilItLoads() async {
        api.gradeResults = [.failure(APIError.needsPicker(serial: nil))]
        api.recentError = .offline
        await model.grade(photo)

        XCTAssertEqual(model.phase, .picking(serial: nil))
        XCTAssertFalse(model.loadingRecent)
        XCTAssertEqual(
            model.failure,
            GraderModel.Failure(
                message: "Couldn't load the recent sheets. "
                    + "Can't reach the server. Check the connection and try again."))

        api.recentError = nil
        api.recent = [sheet]
        await model.loadRecent()
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.recent, [sheet])
    }

    func testListThatFailsAfterAPickIsNotAFailure() async {
        api.gradeResults = [.failure(APIError.needsPicker(serial: nil)), .success(sample)]
        await model.grade(photo)
        api.recentError = .offline
        api.whileLoading = { [model, sheet] in await model?.pick(sheet) }

        await model.loadRecent()

        XCTAssertEqual(model.phase, .result)
        XCTAssertNil(model.failure)
    }

    func testAFailedPickIsNotReplacedByTheListFailing() async {
        api.gradeResults = [
            .failure(APIError.needsPicker(serial: nil)), .failure(APIError.offline),
        ]
        await model.grade(photo)
        api.recentError = .offline
        api.whileLoading = { [model, sheet] in await model?.pick(sheet) }

        await model.loadRecent()

        XCTAssertEqual(model.phase, .picking(serial: nil))
        XCTAssertEqual(model.failure?.message.hasPrefix("Couldn't grade the photo."), true)
        XCTAssertFalse(model.loadingRecent)
    }

    func testAPhotoThatArrivesDuringAnUploadIsIgnored() async {
        let late = UIImage()
        api.gradeResults = [.success(sample), .failure(APIError.offline)]
        api.whileGrading = { [api, model, sheet] in
            api?.whileGrading = nil
            await model?.grade(late)
            await model?.pick(sheet)
        }

        await model.grade(photo)

        XCTAssertEqual(api.gradeCalls.count, 1)
        XCTAssertEqual(model.phase, .result)
        XCTAssertTrue(model.photo === photo)
        XCTAssertNil(model.failure)
    }

    func testAPhotoThatArrivesOverAResultOrThePickerIsIgnored() async {
        api.gradeResults = [.failure(APIError.needsPicker(serial: nil)), .success(sample)]
        await model.grade(photo)

        await model.grade(UIImage())
        XCTAssertEqual(model.phase, .picking(serial: nil))
        XCTAssertTrue(model.photo === photo)

        await model.pick(sheet)
        await model.grade(UIImage())
        XCTAssertEqual(model.phase, .result)
        XCTAssertNotNil(model.editor)
        XCTAssertTrue(model.photo === photo)
        XCTAssertEqual(api.gradeCalls.count, 2)
    }

    func testThePickerNeverShowsTheListOfAnEarlierPhoto() async {
        api.gradeResults = Array(repeating: .failure(APIError.needsPicker(serial: nil)), count: 2)
        api.recent = [sheet]
        await model.grade(photo)
        XCTAssertEqual(model.recent, [sheet])
        model.reset()
        api.whileLoading = { [model] in
            let shown = await model?.recent
            XCTAssertEqual(shown, [])
        }

        await model.grade(photo)

        XCTAssertEqual(model.recent, [sheet])
    }

    func testALateListDoesNotReplaceANewerOne() async {
        api.gradeResults = [.failure(APIError.needsPicker(serial: nil))]
        await model.grade(photo)
        for lateError in [APIError.offline, nil] {
            // The first load answers after a second one has finished.
            api.whileLoading = { [api, model, sheet] in
                api?.whileLoading = nil
                api?.recent = [sheet]
                api?.recentError = nil
                await model?.loadRecent()
                api?.recent = []
                api?.recentError = lateError
            }

            await model.loadRecent()

            XCTAssertEqual(model.recent, [sheet])
            XCTAssertNil(model.failure)
            XCTAssertFalse(model.loadingRecent)
        }
    }

    func testResetStopsTheListFromLoading() async {
        api.gradeResults = [.failure(APIError.needsPicker(serial: nil))]
        await model.grade(photo)
        api.recentError = .offline
        api.whileLoading = { [model] in await model?.reset() }

        await model.loadRecent()

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.loadingRecent)
    }

    func testResetClearsSession() async {
        api.gradeResults = [.success(sample)]
        await model.grade(photo)

        model.reset()

        XCTAssertEqual(model.phase, .idle)
        XCTAssertNil(model.editor)
        XCTAssertNil(model.photo)

        api.gradeResults = [
            .failure(APIError.needsPicker(serial: nil)), .failure(APIError.offline),
        ]
        await model.grade(photo)
        await model.pick(sheet)
        XCTAssertNotNil(model.failure)

        model.reset()
        XCTAssertNil(model.failure)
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

    /// Children line up the digits of a column sum, so its answer ends at the right of the box.
    func testLabelsStayOffTheSignOfTheNextSumWhenAnswersAreAtTheRight() {
        // Only the longest sheets are shrunk to fit the page, so shorter ones have wider boxes.
        for (count, boxWidth) in [(50, 0.387), (20, 0.452), (10, 0.452)] {
            let boxHalf = CGFloat(boxWidth / 2 * 71.6)
            let problems = (1...count).map { number in
                let center = Sheet.center(number)
                let width = CGFloat(Sheet.answer(number).width)
                let rect = CGRect(
                    x: center.x + boxHalf - 1 - width, y: center.y - 3.6, width: width, height: 7.2)
                return GradedProblem(
                    number: number, kidAnswer: "0", correctAnswer: Sheet.answer(number).text,
                    mark: .wrong,
                    box: Box(
                        x0: rect.minX / 390, y0: rect.minY / 505, x1: rect.maxX / 390,
                        y1: rect.maxY / 505))
            }
            for zoom in [0.8, 1, 1.25, 1.5, 2, 3] {
                let context = "\(count) problems at \(zoom)x"
                let imageRect = Sheet.photo.applying(CGAffineTransform(scaleX: zoom, y: zoom))
                let placed = place(problems, in: imageRect)
                XCTAssertTrue(placed.contains { $0.label != nil }, context)
                for item in placed where item.id % 5 != 0 {
                    // The + or - is at the left edge of the box; its height varies with the row.
                    let sign = Sheet.shown(
                        CGRect(
                            x: Sheet.center(item.id + 1).x - boxHalf, y: 0, width: 5, height: 505),
                        in: imageRect)
                    if let label = item.label {
                        XCTAssertLessThanOrEqual(
                            label.rect.maxX, sign.minX, "\(item.id) of \(context)")
                    }
                }
            }
        }
    }

    func testASheetThatIsNotUprightHasNoLabels() {
        // Where a point of the sheet is after a quarter turn either way, or half a turn.
        let turns: [(Double, Double) -> (Double, Double)] = [
            { (1 - $1, $0) }, { ($1, 1 - $0) }, { (1 - $0, 1 - $1) },
        ]
        for turn in turns {
            let problems = Sheet.problems().map { problem in
                let box = problem.box!
                let (a, b) = (turn(box.x0, box.y0), turn(box.x1, box.y1))
                return GradedProblem(
                    number: problem.number, kidAnswer: "0", correctAnswer: "7", mark: .wrong,
                    box: Box(
                        x0: min(a.0, b.0), y0: min(a.1, b.1), x1: max(a.0, b.0), y1: max(a.1, b.1)))
            }
            XCTAssertTrue(place(problems, in: Sheet.photo).allSatisfy { $0.label == nil })
            // Without two answers side by side there is no telling which way the rows run.
            let apart = problems.filter { [5, 7, 14].contains($0.number) }
            XCTAssertTrue(place(apart, in: Sheet.photo).allSatisfy { $0.label == nil })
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
        XCTAssertEqual(placed[10].label?.text, "150")
        XCTAssertEqual(placed[10].label?.font.pointSize, 10)
        XCTAssertEqual(placed[15].problem.correctAnswer, "11:15")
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
    private func leaning(
        _ lean: [Double], unlocated: Set<Int> = [], halfWidth: Double = 0.02
    ) -> SheetColumns {
        SheetColumns(
            (1...50).map { number in
                let (column, y) = ((number - 1) % 5, 0.1 + 0.08 * Double((number - 1) / 5))
                let x = 0.14 + 0.18 * Double(column) + lean[column] * y
                return GradedProblem(
                    number: number, kidAnswer: "0", correctAnswer: "1", mark: .wrong,
                    box: unlocated.contains(number)
                        ? nil
                        : Box(x0: x - halfWidth, y0: y - 0.01, x1: x + halfWidth, y1: y + 0.01))
            })
    }

    func testGutterFollowsATiltedPhoto() throws {
        // Fanning out toward the bottom, as when the phone is held at an angle.
        let columns = leaning([-0.06, -0.03, 0, 0.03, 0.06])
        for y in [0.1, 0.5, 0.82] {
            let end = try XCTUnwrap(columns.gutterEnd(after: 12, at: y))
            let (own, next) = (0.14 + 0.18 - 0.03 * y, 0.14 + 0.36)
            XCTAssertEqual(end, next + 0.02 - 0.4 * (next - own), accuracy: 0.0001)
        }
        XCTAssertEqual(columns.gutterEnd(after: 50, at: 0.5), 1)
    }

    func testALoneAnswerTakesItsLeanFromTheOtherColumns() throws {
        // All that was located in the fourth column is its last answer.
        let others = Set(stride(from: 4, to: 49, by: 5))
        let lean = [0.1, 0.1, 0.1, 0.1, 0.1]
        let (all, some) = (leaning(lean), leaning(lean, unlocated: others))
        for y in [0.1, 0.5, 0.82] {
            XCTAssertEqual(
                try XCTUnwrap(some.gutterEnd(after: 3, at: y)),
                try XCTUnwrap(all.gutterEnd(after: 3, at: y)), accuracy: 0.0001)
        }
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
        // Wide answers in the middle of their boxes: the print starts 20% left of the center.
        XCTAssertEqual(
            try XCTUnwrap(leaning(level, halfWidth: 0.04).gutterEnd(after: 13, at: 0.3)),
            0.14 + 0.54 - 0.2 * 0.18, accuracy: 0.0001)
        // One column alone says nothing about the next.
        XCTAssertNil(
            leaning(level, unlocated: Set((1...50).filter { ($0 - 1) % 5 != 2 }))
                .gutterEnd(after: 13, at: 0.3))
    }
}
