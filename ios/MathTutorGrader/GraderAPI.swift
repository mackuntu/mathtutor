import Foundation

protocol GraderAPI {
    func ping() async throws
    func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult
    func edit(worksheetId: String, edits: GradeEdits) async throws -> GradeResult
    func recentWorksheets() async throws -> [RecentWorksheet]
}

struct ServerConfig: Equatable {
    let baseURL: URL
    let token: String
}

/// Talks to the MathTutor site's /api with a device bearer token.
final class APIClient: GraderAPI {
    /// The server reads the photo with Claude (~15-30 s, up to two tries).
    static let gradeTimeout: TimeInterval = 180
    static let defaultTimeout: TimeInterval = 30

    private let configProvider: () -> ServerConfig?
    private let session: URLSession

    init(config: @escaping () -> ServerConfig?, session: URLSession = .shared) {
        self.configProvider = config
        self.session = session
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    func ping() async throws {
        _ = try await send(try request("api/ping"))
    }

    func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult {
        var request = try request("api/grade", method: "POST", timeout: Self.gradeTimeout)
        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue(
            "multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(
            boundary: boundary, jpeg: jpeg, worksheetId: worksheetId)
        return try await decode(GradeResult.self, from: send(request))
    }

    func edit(worksheetId: String, edits: GradeEdits) async throws -> GradeResult {
        let path = "api/grade/\(worksheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? worksheetId)"
        var request = try request(path, method: "PATCH")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        func keyed(_ values: [Int: String]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: values.map { (String($0.key), $0.value) })
        }
        let body = [
            "marks": keyed(edits.marks.mapValues(\.rawValue)), "answers": keyed(edits.answers),
        ].filter { !$0.value.isEmpty }
        request.httpBody = try JSONEncoder().encode(body)
        return try await decode(GradeResult.self, from: send(request))
    }

    func recentWorksheets() async throws -> [RecentWorksheet] {
        struct Response: Decodable { let worksheets: [RecentWorksheet] }
        return try await decode(Response.self, from: send(request("api/worksheets/recent"))).worksheets
    }

    // MARK: - Plumbing

    static func multipartBody(boundary: String, jpeg: Data, worksheetId: String?) -> Data {
        var body = Data()
        func line(_ text: String) { body.append(Data((text + "\r\n").utf8)) }
        if let worksheetId {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"worksheet_id\"")
            line("")
            line(worksheetId)
        }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"photo\"; filename=\"sheet.jpg\"")
        line("Content-Type: image/jpeg")
        line("")
        body.append(jpeg)
        line("")
        line("--\(boundary)--")
        return body
    }

    private func request(
        _ path: String, method: String = "GET", timeout: TimeInterval = defaultTimeout
    ) throws -> URLRequest {
        guard let config = configProvider(), !config.token.isEmpty else {
            throw APIError.notConfigured
        }
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw Self.map(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.server(code: "bad_response", message: "Unexpected server response.")
        }
        if (200..<300).contains(http.statusCode) { return data }
        throw Self.map(status: http.statusCode, data: data)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try Self.decoder().decode(type, from: data)
        } catch {
            throw APIError.server(code: "bad_response", message: "Unexpected server response.")
        }
    }

    static func map(_ error: URLError) -> APIError {
        switch error.code {
        case .timedOut:
            return .server(code: "timeout", message: "The server took too long. Try again.")
        case .cancelled:
            return .server(code: "cancelled", message: "Cancelled.")
        default:
            return .offline
        }
    }

    static func map(status: Int, data: Data) -> APIError {
        let body = try? decoder().decode(APIErrorBody.self, from: data)
        if status == 401 { return .unauthorized }
        if let body, body.error == "serial_unreadable" || body.error == "unknown_serial" {
            return .needsPicker(serial: body.serial)
        }
        if let body {
            return .server(code: body.error, message: body.message ?? "Server error (\(status)).")
        }
        return .server(code: "http_\(status)", message: "Server error (\(status)).")
    }
}
