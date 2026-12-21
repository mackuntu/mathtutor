import XCTest

@testable import MathTutorGrader

final class ModelsTests: XCTestCase {
    static let gradeJSON = """
        {"worksheet_id": "1a2b3c4d-0000", "serial": "WS-1a2b3c4d", "child_name": "Ada",
         "graded_at": 1766200000, "tally": {"right": 1, "wrong": 1, "check": 1},
         "problems": [
           {"number": 1, "kid_answer": "3:05", "correct_answer": "3:05", "mark": "right",
            "box": {"x0": 0.1, "y0": 0.2, "x1": 0.15, "y1": 0.22}},
           {"number": 2, "kid_answer": "8", "correct_answer": "7", "mark": "wrong", "box": null},
           {"number": 3, "kid_answer": null, "correct_answer": "1/2", "mark": "check",
            "box": {"x0": 0.3, "y0": 0.2, "x1": 0.35, "y1": 0.22}}
         ]}
        """

    func testDecodesGradeResultFromServerShape() throws {
        let result = try APIClient.decoder().decode(
            GradeResult.self, from: Data(Self.gradeJSON.utf8))
        XCTAssertEqual(result.worksheetId, "1a2b3c4d-0000")
        XCTAssertEqual(result.childName, "Ada")
        XCTAssertEqual(result.tally, Tally(right: 1, wrong: 1, check: 1))
        XCTAssertEqual(result.problems[0].box, Box(x0: 0.1, y0: 0.2, x1: 0.15, y1: 0.22))
        XCTAssertNil(result.problems[1].box)
        XCTAssertNil(result.problems[2].kidAnswer)
        XCTAssertEqual(result.problems.map(\.mark), [.right, .wrong, .check])
    }

    func testMarkCyclesRightWrongCheck() {
        XCTAssertEqual(Mark.right.next, .wrong)
        XCTAssertEqual(Mark.wrong.next, .check)
        XCTAssertEqual(Mark.check.next, .right)
    }

    func testCurrentTallyFollowsLocalFlips() throws {
        var result = try APIClient.decoder().decode(
            GradeResult.self, from: Data(Self.gradeJSON.utf8))
        result.problems[2].mark = .right
        XCTAssertEqual(result.currentTally, Tally(right: 2, wrong: 1, check: 0))
        XCTAssertEqual(result.currentTally.summary, "2 ✓ · 1 ✗ · 0 ?")
    }

    func testDecodesRecentWorksheets() throws {
        let json = """
            {"id": "w1", "serial": "WS-aaaaaaaa", "child_name": "Bob", "created_at": 100,
             "problem_count": 50, "status": "needs_review"}
            """
        let recent = try APIClient.decoder().decode(RecentWorksheet.self, from: Data(json.utf8))
        XCTAssertEqual(recent.childName, "Bob")
        XCTAssertEqual(recent.problemCount, 50)
        XCTAssertEqual(recent.createdDate.timeIntervalSince1970, 100)
    }
}
