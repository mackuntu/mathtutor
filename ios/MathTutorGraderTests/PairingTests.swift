import XCTest

@testable import MathTutorGrader

final class PairingLinkTests: XCTestCase {
    let valid =
        "mathtutor-grader://pair?server=https%3A%2F%2Fmathtutor.mackuntu.com&code=pair_abc123"

    func testParsesTheSpecPayload() throws {
        let link = try XCTUnwrap(PairingLink.parse(valid))
        XCTAssertEqual(link.server.absoluteString, "https://mathtutor.mackuntu.com")
        XCTAssertEqual(link.code, "pair_abc123")
    }

    func testParsesAnOpenedURL() throws {
        let url = try XCTUnwrap(URL(string: valid))
        let link = try XCTUnwrap(PairingLink.parse(url))
        XCTAssertEqual(link.code, "pair_abc123")
        XCTAssertEqual(link.server.host, "mathtutor.mackuntu.com")
    }

    func testAcceptsHTTPLocalServer() throws {
        let raw =
            "mathtutor-grader://pair?server=http%3A%2F%2F127.0.0.1%3A8080&code=pair_local"
        let link = try XCTUnwrap(PairingLink.parse(raw))
        XCTAssertEqual(link.server.absoluteString, "http://127.0.0.1:8080")
    }

    func testRejectsForeignAndIncompleteCodes() {
        XCTAssertNil(PairingLink.parse("https://mathtutor.mackuntu.com"))
        XCTAssertNil(PairingLink.parse("mathtutor-grader://pair"))
        XCTAssertNil(
            PairingLink.parse(
                "mathtutor-grader://pair?server=https%3A%2F%2Fmathtutor.mackuntu.com"))
        XCTAssertNil(
            PairingLink.parse(
                "mathtutor-grader://pair?server=https%3A%2F%2Fx.test&code=mt_not_pairing"))
        XCTAssertNil(
            PairingLink.parse("other://pair?server=https%3A%2F%2Fx.test&code=pair_abc"))
        XCTAssertNil(PairingLink.parse("not a url"))
        XCTAssertNil(
            PairingLink.parse(
                "mathtutor-grader://other?server=https%3A%2F%2Fx.test&code=pair_abc"))
    }
}

final class FakePairingAPI: PairingAPI {
    var claimResult: Result<PairClaim, Error> = .success(
        PairClaim(token: "mt_paired", deviceName: "iPhone", server: "https://example.test"))
    var pingResult: Result<Void, Error> = .success(())
    private(set) var claims: [(server: URL, code: String, deviceName: String)] = []
    private(set) var pings: [ServerConfig] = []

    func claim(server: URL, code: String, deviceName: String) async throws -> PairClaim {
        claims.append((server, code, deviceName))
        return try claimResult.get()
    }

    func ping(config: ServerConfig) async throws {
        pings.append(config)
        try pingResult.get()
    }
}

@MainActor
final class PairingSessionTests: XCTestCase {
    var api: FakePairingAPI!
    var pairing: PairingSession!
    var settings: AppSettings!
    var store: TokenStore!
    let link = PairingLink(
        server: URL(string: "https://example.test")!, code: "pair_abc123")

    override func setUp() async throws {
        api = FakePairingAPI()
        pairing = PairingSession(api: api, deviceName: { "iPhone" })
        let defaults = UserDefaults(suiteName: "pair.\(UUID().uuidString)")!
        store = TokenStore(service: "test.\(UUID().uuidString)", account: "t")
        settings = AppSettings(defaults: defaults, tokens: store)
    }

    override func tearDown() async throws {
        store.delete()
    }

    func testSuccessfulPairSavesTokenAndPings() async {
        await pairing.connect(link, settings: settings)

        XCTAssertEqual(pairing.phase, .succeeded(host: "example.test"))
        XCTAssertTrue(settings.hasToken)
        XCTAssertEqual(settings.config?.token, "mt_paired")
        XCTAssertEqual(settings.serverURL, "https://example.test")
        XCTAssertEqual(api.claims.map(\.code), ["pair_abc123"])
        XCTAssertEqual(api.claims.first?.deviceName, "iPhone")
        XCTAssertEqual(api.pings.first?.token, "mt_paired")
        XCTAssertEqual(pairing.connectedBannerHost, "example.test")
        XCTAssertFalse(pairing.showScanner)
    }

    func testExpiredClaimDoesNotSaveAToken() async {
        api.claimResult = .failure(PairingFailure.expired)

        await pairing.handleScanned(
            "mathtutor-grader://pair?server=https%3A%2F%2Fexample.test&code=pair_abc123",
            settings: settings)

        XCTAssertEqual(pairing.phase, .failed(.expired))
        XCTAssertFalse(settings.hasToken)
        XCTAssertTrue(api.pings.isEmpty)
    }

    func testForeignScanKeepsScanning() async {
        pairing.startScan()
        await pairing.handleScanned("https://example.com/not-a-pair", settings: settings)

        XCTAssertEqual(pairing.phase, .scanning)
        XCTAssertEqual(pairing.scanHint, "That isn't a MathTutor pairing code.")
        XCTAssertTrue(api.claims.isEmpty)
        XCTAssertFalse(settings.hasToken)
    }

    func testUnreachableClaimLeavesThePhoneUnpaired() async {
        api.claimResult = .failure(PairingFailure.unreachable)

        await pairing.connect(link, settings: settings)

        XCTAssertEqual(pairing.phase, .failed(.unreachable))
        XCTAssertFalse(settings.hasToken)
    }

    func testPingFailureClearsTheSavedToken() async {
        api.pingResult = .failure(APIError.offline)

        await pairing.connect(link, settings: settings)

        XCTAssertEqual(pairing.phase, .failed(.unreachable))
        XCTAssertFalse(settings.hasToken)
        XCTAssertNil(settings.config)
        XCTAssertEqual(api.pings.count, 1)
    }

    func testPingUnauthorizedClearsTheSavedToken() async {
        api.pingResult = .failure(APIError.unauthorized)

        await pairing.connect(link, settings: settings)

        XCTAssertEqual(pairing.phase, .failed(.pingFailed))
        XCTAssertFalse(settings.hasToken)
    }

    func testOpenURLPairsWithoutTheScanner() async {
        let url = URL(
            string:
                "mathtutor-grader://pair?server=https%3A%2F%2Fexample.test&code=pair_fromlink")!

        await pairing.handleOpenURL(url, settings: settings)

        XCTAssertEqual(api.claims.first?.code, "pair_fromlink")
        XCTAssertTrue(settings.hasToken)
        XCTAssertEqual(pairing.phase, .succeeded(host: "example.test"))
    }

    func testRetryRepeatsTheLastLink() async {
        api.claimResult = .failure(PairingFailure.unreachable)
        await pairing.connect(link, settings: settings)
        api.claimResult = .success(
            PairClaim(token: "mt_retry", deviceName: "iPhone", server: "https://example.test"))

        await pairing.retry(settings: settings)

        XCTAssertEqual(api.claims.count, 2)
        XCTAssertEqual(settings.config?.token, "mt_retry")
        XCTAssertEqual(pairing.phase, .succeeded(host: "example.test"))
    }

    func testDisconnectClearsLocalToken() async {
        await pairing.connect(link, settings: settings)
        settings.disconnect()
        XCTAssertFalse(settings.hasToken)
        XCTAssertNil(settings.config)
    }
}

final class PairingClientTests: XCTestCase {
    var client: PairingClient!

    override func setUp() {
        StubProtocol.requests = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        client = PairingClient(session: URLSession(configuration: configuration))
    }

    func testClaimPostsCodeWithoutBearer() async throws {
        StubProtocol.handler = { _ in
            (
                200,
                Data(
                    #"{"token":"mt_new","device_name":"iPhone","server":"https://example.test"}"#
                        .utf8)
            )
        }

        let claimed = try await client.claim(
            server: URL(string: "https://example.test")!, code: "pair_abc", deviceName: "iPhone")

        XCTAssertEqual(claimed.token, "mt_new")
        XCTAssertEqual(claimed.deviceName, "iPhone")
        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/devices/pair/claim")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
        XCTAssertEqual(body?["code"], "pair_abc")
        XCTAssertEqual(body?["device_name"], "iPhone")
    }

    func testClaim410IsExpired() async {
        StubProtocol.handler = { _ in (410, Data(#"{"error":"pairing_expired"}"#.utf8)) }
        await assertPairingThrows(.expired) {
            _ = try await self.client.claim(
                server: URL(string: "https://example.test")!, code: "pair_old",
                deviceName: "iPhone")
        }
    }

    func testClaimOfflineIsUnreachable() async {
        StubProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await assertPairingThrows(.unreachable) {
            _ = try await self.client.claim(
                server: URL(string: "https://example.test")!, code: "pair_abc",
                deviceName: "iPhone")
        }
    }

    private func assertPairingThrows(
        _ expected: PairingFailure, file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as PairingFailure {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }
}
