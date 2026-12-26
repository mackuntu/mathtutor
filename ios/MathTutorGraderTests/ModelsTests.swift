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

    /// The JSON above is what a server without typed corrections sends.
    func testCorrectionFieldsAreOptional() throws {
        let old = try APIClient.decoder().decode(GradeResult.self, from: Data(Self.gradeJSON.utf8))
        XCTAssertNil(old.problems[0].text)
        XCTAssertNil(old.problems[0].readAnswer)
        XCTAssertNil(old.problems[0].corrected)

        let json = """
            {"number": 7, "text": "12 + 5", "kid_answer": "17", "read_answer": "11",
             "corrected": true, "correct_answer": "17", "mark": "right", "box": null}
            """
        let problem = try APIClient.decoder().decode(GradedProblem.self, from: Data(json.utf8))
        XCTAssertEqual(problem.text, "12 + 5")
        XCTAssertEqual(problem.readAnswer, "11")
        XCTAssertEqual(problem.corrected, true)
    }

    func testSpokenDescriptionSaysEverythingTheMarkShows() {
        let wrong = GradedProblem(
            number: 7, kidAnswer: "18", correctAnswer: "17", mark: .wrong, box: nil, text: "12 + 5")
        XCTAssertEqual(
            wrong.spoken, "Problem 7, 12 + 5. Wrote 18. Right answer 17. Marked wrong.")
        let blank = GradedProblem(
            number: 8, kidAnswer: nil, correctAnswer: "4", mark: .check, box: nil, text: "")
        XCTAssertEqual(blank.spoken, "Problem 8. Wrote blank. Right answer 4. Marked to check.")
    }

    /// Same for the running score: a server without totals doesn't send these.
    func testScoreFieldsAreOptional() throws {
        let old = try APIClient.decoder().decode(GradeResult.self, from: Data(Self.gradeJSON.utf8))
        XCTAssertNil(old.childId)
        XCTAssertNil(old.childTotals)
        XCTAssertNil(old.runningTotal)

        let child = try APIClient.decoder().decode(
            ChildSummary.self, from: Data(#"{"id": "c1", "name": "Ada", "age": 8}"#.utf8))
        XCTAssertNil(child.totals)

        let json = Self.gradeJSON.replacingOccurrences(
            of: #""child_name": "Ada","#,
            with: """
                "child_name": "Ada", "child_id": "c1",
                "child_totals": {"sheets": 0, "right": 0, "problems": 0, "percent": null,
                                 "needs_review": 1},
                """)
        let new = try APIClient.decoder().decode(GradeResult.self, from: Data(json.utf8))
        XCTAssertEqual(new.childId, "c1")
        XCTAssertEqual(
            new.childTotals,
            ChildTotals(sheets: 0, right: 0, problems: 0, percent: nil, needsReview: 1))
    }

    func testRunningTotalInWords() {
        func words(_ totals: ChildTotals, name: String? = "Ada") -> String? {
            GradeResult(
                worksheetId: "w", serial: "WS-1", childName: name, gradedAt: 1,
                tally: Tally(right: 0, wrong: 0, check: 0), problems: [], childTotals: totals
            ).runningTotal
        }
        let many = ChildTotals(sheets: 12, right: 540, problems: 600, percent: 90, needsReview: 0)
        XCTAssertEqual(words(many), "Ada in all: 540 of 600 right (90%) · 12 sheets")
        XCTAssertEqual(words(many, name: nil), "In all: 540 of 600 right (90%) · 12 sheets")
        XCTAssertEqual(
            words(ChildTotals(sheets: 1, right: 7, problems: 8, percent: 87.5, needsReview: 0)),
            "Ada in all: 7 of 8 right (87.5%) · 1 sheet")
        XCTAssertEqual(
            words(ChildTotals(sheets: 0, right: 0, problems: 0, percent: nil, needsReview: 1)),
            "Ada in all: no sheets counted yet")
    }

    func testTallySummary() {
        XCTAssertEqual(Tally(right: 2, wrong: 1, check: 0).summary, "2 ✓ · 1 ✗ · 0 ?")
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
        XCTAssertNil(recent.childId)
        XCTAssertNil(recent.right)
        XCTAssertNil(recent.hasMarks)
    }

    func testWorksheetScoreOrWhyThereIsNone() throws {
        func score(_ status: String, right: String) throws -> String {
            let json = """
                {"id": "w1", "serial": "WS-aaaaaaaa", "child_id": "c1", "child_name": "Bob",
                 "created_at": 100, "problem_count": 50, "status": "\(status)", "right": \(right),
                 "has_marks": true}
                """
            return try APIClient.decoder().decode(RecentWorksheet.self, from: Data(json.utf8)).score
        }
        XCTAssertEqual(try score("graded", right: "46"), "46 of 50 right")
        XCTAssertEqual(try score("needs_review", right: "null"), "needs review")
        XCTAssertEqual(try score("ungraded", right: "null"), "not graded")
    }
}
