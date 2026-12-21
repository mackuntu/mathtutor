import Foundation

/// Normalized (0-1) box on the uploaded photo, origin top-left.
struct Box: Codable, Equatable {
    let x0, y0, x1, y1: Double
}

enum Mark: String, Codable, CaseIterable {
    case right, wrong, check

    /// Tap order on the result screen: ✓ → ✗ → ? → ✓.
    var next: Mark {
        switch self {
        case .right: return .wrong
        case .wrong: return .check
        case .check: return .right
        }
    }

    var symbol: String {
        switch self {
        case .right: return "✓"
        case .wrong: return "✗"
        case .check: return "?"
        }
    }
}

struct GradedProblem: Codable, Identifiable, Equatable {
    let number: Int
    let kidAnswer: String?
    let correctAnswer: String
    var mark: Mark
    let box: Box?

    var id: Int { number }
}

struct Tally: Codable, Equatable {
    let right, wrong, check: Int

    init(right: Int, wrong: Int, check: Int) {
        self.right = right
        self.wrong = wrong
        self.check = check
    }

    init(_ problems: [GradedProblem]) {
        self.init(
            right: problems.filter { $0.mark == .right }.count,
            wrong: problems.filter { $0.mark == .wrong }.count,
            check: problems.filter { $0.mark == .check }.count
        )
    }

    /// e.g. "46 ✓ · 2 ✗ · 2 ?"
    var summary: String { "\(right) ✓ · \(wrong) ✗ · \(check) ?" }
}

struct GradeResult: Codable, Equatable {
    let worksheetId: String
    let serial: String
    let childName: String?
    let gradedAt: Int
    let tally: Tally
    var problems: [GradedProblem]

    /// Tally from the current marks (reflects local flips before the server answers).
    var currentTally: Tally { Tally(problems) }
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
