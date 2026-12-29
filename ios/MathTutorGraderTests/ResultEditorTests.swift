import XCTest

@testable import MathTutorGrader

@MainActor
final class ResultEditorTests: XCTestCase {
    var api: FakeAPI!

    override func setUp() async throws {
        api = FakeAPI()
    }

    /// A sheet with these marks; problem 1 comes first.
    func sheet(
        _ marks: Mark..., answers: [Int: String] = [:], gradedAt: Int = 1
    ) -> GradeResult {
        GradeResult(
            worksheetId: "w-1", serial: "WS-1a2b3c4d", childName: "Ada", gradedAt: gradedAt,
            tally: Tally(
                right: marks.filter { $0 == .right }.count,
                wrong: marks.filter { $0 == .wrong }.count,
                check: marks.filter { $0 == .check }.count),
            problems: marks.enumerated().map { index, mark in
                GradedProblem(
                    number: index + 1, kidAnswer: answers[index + 1] ?? "8", correctAnswer: "7",
                    mark: mark, box: nil)
            })
    }

    func makeEditor(
        _ result: GradeResult, savesTo results: Result<GradeResult, Error>...
    ) -> ResultEditor {
        api.editResults = results
        return ResultEditor(result: result, api: api)
    }

    func testMarkIsSavedAndTheServersResultReplacesTheLocalOne() async {
        // The server answers with more than the edit: its version is the one shown.
        let saved = sheet(.wrong, .wrong, .right)
        let editor = makeEditor(sheet(.right, .right, .right), savesTo: .success(saved))
        editor.open(1)
        XCTAssertTrue(editor.isOpen)

        await editor.setMark(.wrong)

        XCTAssertEqual(api.editCalls.count, 1)
        XCTAssertEqual(api.editCalls.first?.worksheetId, "w-1")
        XCTAssertEqual(api.editCalls.first?.edits, GradeEdits(marks: [1: .wrong]))
        XCTAssertEqual(editor.result, saved)
        XCTAssertFalse(editor.isOpen)
    }

    func testTypedAnswerIsTrimmedAndSentAsAnAnswer() async {
        let editor = makeEditor(
            sheet(.right, .wrong), savesTo: .success(sheet(.right, .right, answers: [2: "7"])))
        editor.open(2)

        await editor.setAnswer(" 7 \n")

        XCTAssertEqual(api.editCalls.first?.edits, GradeEdits(answers: [2: "7"]))
        XCTAssertEqual(editor.problem?.kidAnswer, "7")
        XCTAssertFalse(editor.isOpen)
    }

    func testEmptyAnswerIsNotSent() async {
        let editor = makeEditor(sheet(.check))
        editor.open(1)

        await editor.setAnswer("  ")

        XCTAssertTrue(api.editCalls.isEmpty)
        XCTAssertTrue(editor.isOpen)
    }

    func testNothingChangesUntilSavedAndASecondEditWaits() async {
        let before = sheet(.wrong, .right)
        let editor = makeEditor(before, savesTo: .success(sheet(.right, .right)))
        editor.open(1)
        api.whileSaving = {
            XCTAssertTrue(editor.saving)
            XCTAssertEqual(editor.result, before)
            await editor.setMark(.check)  // ignored: one edit at a time
        }

        await editor.setMark(.right)

        XCTAssertEqual(api.editCalls.map(\.edits), [GradeEdits(marks: [1: .right])])
        XCTAssertFalse(editor.saving)
        XCTAssertEqual(editor.problem?.mark, .right)
    }

    func testFailedSaveChangesNothingAndSaysSoInTheEditor() async {
        let before = sheet(.check, .check)
        let editor = makeEditor(before, savesTo: .failure(APIError.offline))
        editor.open(1)

        await editor.setMark(.right)

        XCTAssertEqual(editor.result, before)
        XCTAssertEqual(editor.problem?.number, 1)
        XCTAssertTrue(editor.isOpen)
        XCTAssertFalse(editor.saving)
        XCTAssertEqual(
            editor.message,
            "Couldn't save the change. Can't reach the server. Check the connection and try again.")

        editor.open(2)
        XCTAssertNil(editor.message)
    }

    func testResolvingACheckMovesToTheNextOneIncludingEarlierOnes() async {
        let editor = makeEditor(
            sheet(.check, .right, .check, .check),
            savesTo: .success(sheet(.check, .right, .right, .check)),
            .success(sheet(.check, .right, .right, .wrong)),
            .success(sheet(.right, .right, .right, .wrong)))
        editor.open(3)

        await editor.setMark(.right)
        XCTAssertEqual(editor.problem?.number, 4)
        XCTAssertTrue(editor.isOpen)

        await editor.setAnswer("9")
        XCTAssertEqual(editor.problem?.number, 1)
        XCTAssertTrue(editor.isOpen)

        await editor.setMark(.right)
        XCTAssertFalse(editor.isOpen)
    }

    func testEditingAResolvedProblemClosesEvenWithChecksLeft() async {
        let editor = makeEditor(
            sheet(.wrong, .check), savesTo: .success(sheet(.right, .check)),
            .success(sheet(.check, .check)))
        editor.open(1)
        await editor.setMark(.right)
        XCTAssertFalse(editor.isOpen)

        editor.open(1)
        await editor.setMark(.check)
        XCTAssertFalse(editor.isOpen)
    }

    func testTypedAnswerStillUnsureStaysOpenAndAsksForAMark() async throws {
        let editor = makeEditor(
            sheet(.check, .check), savesTo: .success(sheet(.check, .check, answers: [1: "2/4"])),
            .success(sheet(.right, .check, answers: [1: "2/4"])))
        editor.open(1)

        await editor.setAnswer("2/4")

        XCTAssertTrue(editor.isOpen)
        XCTAssertEqual(editor.problem?.number, 1)
        XCTAssertEqual(editor.problem?.kidAnswer, "2/4")
        XCTAssertTrue(try XCTUnwrap(editor.message).contains("Choose ✓ or ✗"))

        await editor.setMark(.right)
        XCTAssertEqual(editor.problem?.number, 2)
        XCTAssertNil(editor.message)
    }

    func testRefreshShowsWhatWasSavedElsewhere() async {
        let editor = makeEditor(sheet(.check, .right))
        api.storedResults = [.success(sheet(.wrong, .right)), .failure(APIError.offline)]

        await editor.refresh()
        XCTAssertEqual(editor.result, sheet(.wrong, .right))

        // Nothing was asked for, so a failure is not worth a message.
        await editor.refresh()
        XCTAssertEqual(editor.result, sheet(.wrong, .right))
        XCTAssertNil(editor.message)
    }

    func testRefreshNeverReplacesANewerEdit() async {
        let edited = sheet(.right, .right)
        let editor = makeEditor(sheet(.check, .right), savesTo: .success(edited))
        editor.open(1)
        api.storedResults = [.success(sheet(.check, .right))]
        api.whileLoading = { await editor.setMark(.right) }

        await editor.refresh()

        XCTAssertEqual(editor.result, edited)
    }

    func testRefreshReadBetweenTwoEditsIsIgnored() async {
        // The second edit takes back the first, so the marks are as before the refresh.
        let right = sheet(.right, .right)
        let wrong = sheet(.wrong, .right)
        let editor = makeEditor(right, savesTo: .success(wrong), .success(right))
        api.storedResults = [.success(wrong)]
        api.whileLoading = {
            editor.open(1)
            await editor.setMark(.wrong)
            editor.open(1)
            await editor.setMark(.right)
        }

        await editor.refresh()

        XCTAssertEqual(editor.result, right)
    }

    func testMarksFromAnotherPhotoAreNotForThePhotoTakenHere() async {
        let editor = makeEditor(sheet(.wrong), savesTo: .success(sheet(.right)))
        editor.open(1)
        await editor.setMark(.right)
        XCTAssertFalse(editor.isFromAnotherPhoto)

        api.storedResults = [.success(sheet(.wrong, gradedAt: 2))]
        await editor.refresh()

        XCTAssertEqual(editor.result.tally.wrong, 1)
        XCTAssertTrue(editor.isFromAnotherPhoto)
    }

    func testResolvingTheLastCheckShowsSheetCountedUntilItFades() async throws {
        let editor = makeEditor(
            sheet(.check, .right, .check),
            savesTo: .success(sheet(.check, .right, .right)),
            .success(sheet(.right, .right, .right)))
        editor.open(3)

        await editor.setMark(.right)
        XCTAssertTrue(editor.isOpen)  // problem 1 is still to check
        XCTAssertFalse(editor.sheetCounted)

        await editor.setMark(.right)
        XCTAssertFalse(editor.isOpen)
        XCTAssertTrue(editor.sheetCounted)
        XCTAssertTrue(editor.toCheck.isEmpty)

        try await Task.sleep(for: ResultEditor.sheetCountedDuration + .milliseconds(700))
        XCTAssertFalse(editor.sheetCounted)
    }

    func testTypedAnswerThatResolvesTheLastCheckShowsSheetCounted() async {
        let editor = makeEditor(
            sheet(.right, .check), savesTo: .success(sheet(.right, .right, answers: [2: "7"])))
        editor.open(2)

        await editor.setAnswer("7")

        XCTAssertFalse(editor.isOpen)
        XCTAssertTrue(editor.sheetCounted)
    }

    func testSheetThatStartedWithNoChecksNeverShowsSheetCounted() async {
        let editor = makeEditor(
            sheet(.right, .wrong), savesTo: .success(sheet(.right, .right)),
            .success(sheet(.right, .check)), .success(sheet(.right, .right)))
        editor.open(2)
        await editor.setMark(.right)
        XCTAssertFalse(editor.isOpen)
        XCTAssertFalse(editor.sheetCounted)

        // Even when the owner marks one "?" and then settles it.
        editor.open(2)
        await editor.setMark(.check)
        XCTAssertFalse(editor.sheetCounted)
        editor.open(2)
        await editor.setMark(.right)
        XCTAssertFalse(editor.isOpen)
        XCTAssertFalse(editor.sheetCounted)
    }

    func testClosingWithChecksLeftOrAFailedSaveDoesNotShowSheetCounted() async {
        let editor = makeEditor(
            sheet(.wrong, .check), savesTo: .success(sheet(.right, .check)),
            .failure(APIError.offline))
        editor.open(1)
        await editor.setMark(.right)
        XCTAssertFalse(editor.isOpen)
        XCTAssertFalse(editor.sheetCounted)  // problem 2 is still to check

        editor.open(2)
        await editor.setMark(.right)
        XCTAssertTrue(editor.isOpen)
        XCTAssertFalse(editor.sheetCounted)
    }
}
