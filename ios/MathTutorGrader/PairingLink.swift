import Foundation

/// The payload of a pairing QR or `mathtutor-grader://pair` link.
/// The QR never contains the long-lived device token, only a 5-minute code.
struct PairingLink: Equatable {
    static let scheme = "mathtutor-grader"
    static let codePrefix = "pair_"

    let server: URL
    let code: String

    /// Parse a scanned string or an opened URL. Nil if it isn't a MathTutor pairing code.
    static func parse(_ raw: String) -> PairingLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        return parse(url)
    }

    static func parse(_ url: URL) -> PairingLink? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = (url.host ?? "").lowercased()
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard host == "pair" || path == "pair" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let serverText = items.first(where: { $0.name == "server" })?.value ?? ""
        let code = (items.first(where: { $0.name == "code" })?.value ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let server = AppSettings.validURL(serverText), code.hasPrefix(codePrefix),
            code.count > codePrefix.count
        else { return nil }
        return PairingLink(server: server, code: code)
    }
}

/// Why pairing stopped, with the copy from the design spec.
enum PairingFailure: Equatable, LocalizedError {
    case expired
    case notMathTutor
    case unreachable
    case pingFailed
    case cameraDenied
    case other(String)

    var errorDescription: String? {
        switch self {
        case .expired:
            return "This QR code expired. Show a new one on the Devices page."
        case .notMathTutor:
            return "That isn't a MathTutor pairing code."
        case .unreachable:
            return "Can't reach the server. Check the connection and try again."
        case .pingFailed:
            return "Can't reach the server. Check the connection and try again."
        case .cameraDenied:
            return "Camera access is off."
        case .other(let message):
            return message
        }
    }
}

struct PairClaim: Equatable, Decodable {
    let token: String
    let deviceName: String
    let server: String
}
