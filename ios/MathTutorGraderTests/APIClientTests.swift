import XCTest

@testable import MathTutorGrader

/// Answers every request with a canned response and records what was sent.
final class StubProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let stream = request.httpBodyStream {
            recorded.httpBody = Self.read(stream)
        }
        Self.requests.append(recorded)
        do {
            let (status, data) = try Self.handler!(recorded)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

final class APIClientTests: XCTestCase {
    var client: APIClient!
    var config: ServerConfig? = ServerConfig(
        baseURL: URL(string: "https://example.test")!, token: "mt_secret")

    override func setUp() {
        StubProtocol.requests = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        client = APIClient(config: { [unowned self] in self.config }, session: session)
    }

    func respond(_ status: Int, _ body: String) {
        StubProtocol.handler = { _ in (status, Data(body.utf8)) }
    }

    func testGradeSendsMultipartPhotoAndWorksheetIdWithBearer() async throws {
        respond(200, ModelsTests.gradeJSON)

        let result = try await client.grade(jpeg: Data([0xFF, 0xD8, 0x01]), worksheetId: "w-1")

        XCTAssertEqual(result.serial, "WS-1a2b3c4d")
        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://example.test/api/grade")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mt_secret")
        XCTAssertEqual(request.timeoutInterval, APIClient.gradeTimeout)
        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="))
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"worksheet_id\"\r\n\r\nw-1\r\n"))
        XCTAssertTrue(body.contains("name=\"photo\"; filename=\"sheet.jpg\""))
        XCTAssertTrue(body.contains("Content-Type: image/jpeg"))
    }

    func testGradeJoinsABaseURLThatHasATrailingSlash() async throws {
        config = ServerConfig(baseURL: URL(string: "https://example.test/")!, token: "mt_secret")
        respond(200, ModelsTests.gradeJSON)

        _ = try await client.grade(jpeg: Data([0xFF, 0xD8, 0x01]), worksheetId: nil)

        XCTAssertEqual(
            StubProtocol.requests.first?.url?.absoluteString, "https://example.test/api/grade")
        XCTAssertEqual(
            APIClient.endpoint(URL(string: "https://example.test/")!, path: "api/grade")
                .absoluteString,
            "https://example.test/api/grade")
    }

    func testGradeWithoutWorksheetIdOmitsField() {
        let body = APIClient.multipartBody(boundary: "B", jpeg: Data([1]), worksheetId: nil)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("worksheet_id"))
        XCTAssertTrue(String(decoding: body, as: UTF8.self).hasSuffix("--B--\r\n"))
    }

    func testEditSendsPatchWithStringKeys() async throws {
        respond(200, ModelsTests.gradeJSON)

        _ = try await client.edit(
            worksheetId: "w-1", edits: GradeEdits(marks: [7: .wrong], answers: [9: "10:30"]))

        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/grade/w-1")
        XCTAssertEqual(
            try sentJSON(), ["marks": ["7": "wrong"], "answers": ["9": "10:30"]])
    }

    func testEditSendsOnlyNonEmptyKeys() async throws {
        respond(200, ModelsTests.gradeJSON)

        _ = try await client.edit(worksheetId: "w-1", edits: GradeEdits(marks: [7: .right]))
        XCTAssertEqual(try sentJSON(), ["marks": ["7": "right"]])

        _ = try await client.edit(worksheetId: "w-1", edits: GradeEdits(answers: [9: "4"]))
        XCTAssertEqual(try sentJSON(), ["answers": ["9": "4"]])
    }

    private func sentJSON() throws -> [String: [String: String]]? {
        let body = StubProtocol.requests.last?.httpBody ?? Data()
        return try JSONSerialization.jsonObject(with: body) as? [String: [String: String]]
    }

    func testRecentWorksheets() async throws {
        respond(200, """
            {"worksheets": [{"id": "w1", "serial": "WS-aaaaaaaa", "child_name": "Bob",
              "created_at": 100, "problem_count": 50, "status": "ungraded"}]}
            """)
        let recent = try await client.recentWorksheets(childId: nil)
        XCTAssertEqual(recent.map(\.id), ["w1"])
        XCTAssertEqual(
            StubProtocol.requests.first?.url?.absoluteString,
            "https://example.test/api/worksheets/recent")
    }

    func testAChildsWorksheetsAreFilteredByTheServer() async throws {
        respond(200, #"{"worksheets": []}"#)

        _ = try await client.recentWorksheets(childId: "c-1")

        XCTAssertEqual(
            StubProtocol.requests.first?.url?.absoluteString,
            "https://example.test/api/worksheets/recent?child_id=c-1&limit=50")
    }

    func testChildren() async throws {
        respond(200, """
            {"children": [{"id": "c-1", "name": "Ada", "age": 8, "grade": 3,
              "totals": {"sheets": 12, "right": 540, "problems": 600, "percent": 90.0,
                         "needs_review": 1}}]}
            """)

        let children = try await client.children()

        XCTAssertEqual(StubProtocol.requests.first?.url?.path, "/api/children")
        XCTAssertEqual(
            children,
            [
                ChildSummary(
                    id: "c-1", name: "Ada",
                    totals: ChildTotals(
                        sheets: 12, right: 540, problems: 600, percent: 90, needsReview: 1))
            ])
    }

    func testStoredResult() async throws {
        respond(200, ModelsTests.gradeJSON)

        let result = try await client.result(worksheetId: "w-1")

        XCTAssertEqual(result.serial, "WS-1a2b3c4d")
        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/grade/w-1")
    }

    func testNotConfiguredWithoutToken() async {
        config = nil
        await assertThrows(.notConfigured) { try await self.client.ping() }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testUnauthorizedIsNotReportedAsMissingSettings() {
        XCTAssertEqual(
            APIError.unauthorized.localizedDescription,
            "The device token was rejected. Paste a new one in Settings.")
        XCTAssertEqual(
            APIError.notConfigured.localizedDescription,
            "Add the server URL and device token in Settings.")
        XCTAssertNotEqual(
            APIError.unauthorized.localizedDescription, APIError.notConfigured.localizedDescription)
    }

    func test401IsUnauthorized() async {
        respond(401, #"{"error": "unauthorized"}"#)
        await assertThrows(.unauthorized) { try await self.client.ping() }
    }

    func testUnknownSerialAsksForPicker() async {
        respond(422, #"{"error": "unknown_serial", "message": "m", "serial": "WS-12345678"}"#)
        await assertThrows(.needsPicker(serial: "WS-12345678")) {
            _ = try await self.client.grade(jpeg: Data(), worksheetId: nil)
        }
    }

    func testUnreadableSerialAsksForPicker() async {
        respond(422, #"{"error": "serial_unreadable", "message": "m"}"#)
        await assertThrows(.needsPicker(serial: nil)) {
            _ = try await self.client.grade(jpeg: Data(), worksheetId: nil)
        }
    }

    func testServerErrorCarriesMessage() async {
        respond(422, #"{"error": "not_a_worksheet", "message": "Not a MathTutor sheet."}"#)
        await assertThrows(.server(code: "not_a_worksheet", message: "Not a MathTutor sheet.")) {
            _ = try await self.client.grade(jpeg: Data(), worksheetId: nil)
        }
    }

    func testNonJSONErrorIsGeneric() async {
        respond(500, "<html>oops</html>")
        await assertThrows(.server(code: "http_500", message: "Server error (500).")) {
            try await self.client.ping()
        }
    }

    func testOffline() async {
        StubProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await assertThrows(.offline) { try await self.client.ping() }
    }

    func testBadSuccessBodyIsServerError() async {
        respond(200, "{}")
        await assertThrows(.server(code: "bad_response", message: "Unexpected server response.")) {
            _ = try await self.client.recentWorksheets(childId: nil)
        }
    }

    private func assertThrows(
        _ expected: APIError, file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as APIError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }
}
