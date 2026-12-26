import XCTest

@testable import MathTutorGrader

@MainActor
final class LoaderTests: XCTestCase {
    func testAFailedReloadKeepsWhatWasLoadedAndSaysWhy() async {
        var answers: [Result<Int, Error>] = [
            .failure(APIError.offline), .success(1), .failure(APIError.unauthorized), .success(2),
        ]
        let loader = Loader { try answers.removeFirst().get() }

        await loader.load()
        XCTAssertNil(loader.value)
        XCTAssertEqual(loader.error, APIError.offline.errorDescription)

        await loader.load()
        XCTAssertEqual(loader.value, 1)
        XCTAssertNil(loader.error)

        await loader.load()
        XCTAssertEqual(loader.value, 1)
        XCTAssertEqual(loader.error, APIError.unauthorized.errorDescription)

        await loader.load()
        XCTAssertEqual(loader.value, 2)
        XCTAssertNil(loader.error)
    }

    func testASlowOlderLoadDoesNotReplaceANewerOne() async {
        var calls = 0
        var loader: Loader<String>!
        loader = Loader {
            calls += 1
            guard calls == 1 else { return "new" }
            await loader.load()  // starts later, answers first
            return "old"
        }

        await loader.load()

        XCTAssertEqual(calls, 2)
        XCTAssertEqual(loader.value, "new")
    }

    /// Leaving the screen cancels its task; that must not leave "Cancelled" behind.
    func testLoadFinishesWhenItsScreenGoesAway() async {
        let loader = Loader {
            try await Task.sleep(for: .milliseconds(50))
            return 1
        }

        let screen = Task { await loader.load() }
        await Task.yield()
        screen.cancel()
        await screen.value

        XCTAssertEqual(loader.value, 1)
        XCTAssertNil(loader.error)
    }
}
