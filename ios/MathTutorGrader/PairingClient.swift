import Foundation

/// Claims a pairing code and checks the new token. Does not use a stored bearer token.
protocol PairingAPI {
    func claim(server: URL, code: String, deviceName: String) async throws -> PairClaim
    func ping(config: ServerConfig) async throws
}

final class PairingClient: PairingAPI {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func claim(server: URL, code: String, deviceName: String) async throws -> PairClaim {
        var request = URLRequest(url: server.appendingPathComponent("api/devices/pair/claim"))
        request.httpMethod = "POST"
        request.timeoutInterval = APIClient.defaultTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(ClaimBody(code: code, deviceName: deviceName))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw PairingFailure.unreachable
        }
        guard let http = response as? HTTPURLResponse else {
            throw PairingFailure.other("Unexpected server response.")
        }
        if http.statusCode == 410 { throw PairingFailure.expired }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw PairingFailure.expired }
            throw PairingFailure.other("Server error (\(http.statusCode)).")
        }
        do {
            return try APIClient.decoder().decode(PairClaim.self, from: data)
        } catch {
            throw PairingFailure.other("Unexpected server response.")
        }
    }

    func ping(config: ServerConfig) async throws {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("api/ping"))
        request.timeoutInterval = APIClient.defaultTimeout
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw APIClient.map(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.server(code: "bad_response", message: "Unexpected server response.")
        }
        if (200..<300).contains(http.statusCode) { return }
        throw APIClient.map(status: http.statusCode, data: data)
    }

    private struct ClaimBody: Encodable {
        let code: String
        let deviceName: String
    }
}
