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
}

/// The owner's corrections, by problem number. A mark wins over an answer for the same problem.
struct GradeEdits: Equatable {
    var marks: [Int: Mark] = [:]
    var answers: [Int: String] = [:]
}

struct RecentWorksheet: Codable, Identifiable, Equatable {
    let id: String
    let serial: String
    let childName: String
    let createdAt: Int
    let problemCount: Int
    let status: String

    var createdDate: Date { Date(timeIntervalSince1970: TimeInterval(createdAt)) }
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
