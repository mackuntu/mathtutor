import Foundation

/// Normalized (0-1) box on the uploaded photo, origin top-left.
struct Box: Codable, Equatable {
    let x0, y0, x1, y1: Double
}

enum Mark: String, Codable, CaseIterable {
    case right, wrong, check

    var symbol: String {
        switch self {
        case .right: return "✓"
        case .wrong: return "✗"
        case .check: return "?"
        }
    }

    var title: String {
        switch self {
        case .right: return "Right"
        case .wrong: return "Wrong"
        case .check: return "To check"
        }
    }
}

struct GradedProblem: Codable, Identifiable, Equatable {
    let number: Int
    let kidAnswer: String?
    let correctAnswer: String
    let mark: Mark
    let box: Box?
    // Added with typed corrections: nil from an older server.
    /// The problem as printed, or "".
    var text: String?
    /// What the reader read, before the owner typed an answer.
    var readAnswer: String?
    var corrected: Bool?

    var id: Int { number }

    var written: String { kidAnswer ?? "blank" }

    /// Old sheets may have no answer key.
    var showsRightAnswer: Bool { mark == .wrong && !correctAnswer.isEmpty }

    /// For VoiceOver, e.g. "Problem 7, 12 + 5. Wrote 18. Right answer 17. Marked wrong."
    var spoken: String {
        let printed = (text ?? "").isEmpty ? "" : ", \(text ?? "")"
        return "Problem \(number)\(printed). Wrote \(written). "
            + "Right answer \(correctAnswer). Marked \(mark.title.lowercased())."
    }
}

struct Tally: Codable, Equatable {
    let right, wrong, check: Int

    /// e.g. "46 ✓ · 2 ✗ · 2 ?"
    var summary: String { "\(right) ✓ · \(wrong) ✗ · \(check) ?" }
}

struct GradeResult: Codable, Equatable {
    let worksheetId: String
    let serial: String
    let childName: String?
    let gradedAt: Int
    let tally: Tally
    let problems: [GradedProblem]
    // Added with running scores: nil from an older server.
    var childId: String?
    /// The child's running score after this result.
    var childTotals: ChildTotals?

    /// e.g. "Ada in all: 540 of 600 right (90%) · 12 sheets"
    var runningTotal: String? {
        guard let childTotals else { return nil }
        let who = childName.map { "\($0) in all" } ?? "In all"
        guard let percent = childTotals.percentText else { return "\(who): no sheets counted yet" }
        return "\(who): \(childTotals.rightText) (\(percent)) · \(childTotals.sheetsText)"
    }
}

/// A child's running score. Only sheets without a "?" count.
struct ChildTotals: Codable, Hashable {
    let sheets, right, problems: Int
    /// nil until a sheet counts.
    let percent: Double?
    /// Sheets that don't count yet because of a "?".
    let needsReview: Int

    /// e.g. "90%" or "87.5%"
    var percentText: String? {
        percent.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" }
    }

    var rightText: String { "\(right) of \(problems) right" }
    var sheetsText: String { sheets == 1 ? "1 sheet" : "\(sheets) sheets" }
}

struct ChildSummary: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    /// nil from an older server.
    var totals: ChildTotals?
}

/// The owner's corrections, by problem number. A mark wins over an answer for the same problem.
struct GradeEdits: Equatable {
    var marks: [Int: Mark] = [:]
    var answers: [Int: String] = [:]
}

struct RecentWorksheet: Codable, Identifiable, Hashable {
    let id: String
    let serial: String
    let childName: String
    let createdAt: Int
    let problemCount: Int
    let status: String
    // Added with running scores: nil from an older server.
    var childId: String?
    /// nil unless graded.
    var right: Int?
    /// Graded from a photo, so its marks can be opened.
    var hasMarks: Bool?

    var createdDate: Date { Date(timeIntervalSince1970: TimeInterval(createdAt)) }

    var statusText: String {
        switch status {
        case "graded": return "graded"
        case "needs_review": return "needs review"
        default: return "not graded"
        }
    }

    /// e.g. "46 of 50 right", or why there is no score.
    var score: String { right.map { "\($0) of \(problemCount) right" } ?? statusText }
}

struct APIErrorBody: Codable, Equatable {
    let error: String
    let message: String?
    let serial: String?
}

enum APIError: Error, Equatable, LocalizedError {
    case notConfigured
    case offline
    case unauthorized
    /// The serial was unreadable or unknown: let the owner pick the worksheet.
    case needsPicker(serial: String?)
    case server(code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Add the server URL and device token in Settings."
        case .offline:
            return "Can't reach the server. Check the connection and try again."
        case .unauthorized:
            return "The device token was rejected. Paste a new one in Settings."
        case .needsPicker(let serial):
            if let serial { return "No worksheet matches \(serial). Pick it from the list." }
            return "Couldn't read the serial. Pick the worksheet from the list."
        case .server(_, let message):
            return message
        }
    }
}
