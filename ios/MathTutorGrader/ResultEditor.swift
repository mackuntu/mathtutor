import SwiftUI

/// Owns one graded sheet and saves the owner's corrections, one at a time.
/// Marks change only when the server answers: it is the only judge of a typed answer.
@MainActor
final class ResultEditor: ObservableObject {
    @Published private(set) var result: GradeResult
    @Published private(set) var saving = false
    /// Why the problem stays open after an edit: a failed save, or a typed answer still at "?".
    @Published private(set) var message: String?
    /// Shows the editor sheet. `problem` stays set, so the sheet keeps its content while closing.
    @Published var isOpen = false
    @Published private var openNumber: Int?

    private let api: GraderAPI
    private let gradedAt: Int
    private var saves = 0

    init(result: GradeResult, api: GraderAPI) {
        self.result = result
        self.api = api
        gradedAt = result.gradedAt
    }

    /// The sheet was graded again from another photo, on another device for example. The marks no
    /// longer belong on the photo taken here.
    var isFromAnotherPhoto: Bool { result.gradedAt != gradedAt }

    /// The problem in the editor sheet.
    var problem: GradedProblem? { result.problems.first { $0.number == openNumber } }

    var toCheck: [GradedProblem] { result.problems.filter { $0.mark == .check } }

    func open(_ number: Int) {
        openNumber = number
        message = nil
        isOpen = true
    }

    /// The owner decides the open problem's mark.
    func setMark(_ mark: Mark) async {
        guard let problem, await save(GradeEdits(marks: [problem.number: mark])) else { return }
        moveOn(from: problem)
    }

    /// The owner types what the child wrote; the server marks it.
    func setAnswer(_ text: String) async {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let problem, !answer.isEmpty,
            await save(GradeEdits(answers: [problem.number: answer]))
        else { return }
        if self.problem?.mark == .check {
            message =
                "Saved, but still “?”: this is the right value in a different form, "
                + "or it couldn't be judged. Choose ✓ or ✗."
        } else {
            moveOn(from: problem)
        }
    }

    /// Shows edits made to this sheet elsewhere in the app. An edit made here meanwhile is newer.
    func refresh() async {
        let savesBefore = saves
        guard let stored = try? await api.result(worksheetId: result.worksheetId),
            !saving, saves == savesBefore
        else { return }
        result = stored
    }

    /// True when saved; the server's result has then replaced the local one.
    private func save(_ edits: GradeEdits) async -> Bool {
        guard !saving else { return false }
        saving = true
        message = nil
        defer { saving = false }
        do {
            result = try await api.edit(worksheetId: result.worksheetId, edits: edits)
            saves += 1
            return true
        } catch {
            message = "Couldn't save the change. \(error.localizedDescription)"
            return false
        }
    }

    /// A resolved "?" leads to the next one, wrapping to earlier ones; anything else closes.
    private func moveOn(from before: GradedProblem) {
        let left = toCheck
        if before.mark == .check, problem?.mark != .check,
            let next = left.first(where: { $0.number > before.number }) ?? left.first
        {
            open(next.number)
        } else {
            isOpen = false
        }
    }
}
