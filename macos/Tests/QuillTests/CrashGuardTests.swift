import XCTest

@testable import quill

final class CrashGuardTests: XCTestCase {
    /// Outside an app bundle, as in these tests or in a terminal, there is
    /// nothing to open again.
    func testNoGuardWithoutAnAppBundle() {
        XCTAssertNil(CrashGuard(watching: URL(fileURLWithPath: "/nowhere"), app: URL(fileURLWithPath: "/usr/bin/true")))
    }

    func testStopEndsTheWatcherWithoutOpeningAnything() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        let guarded = try XCTUnwrap(CrashGuard(watching: URL(fileURLWithPath: "/"), app: app))
        XCTAssertTrue(guarded.isWatching)
        guarded.stop()
        let end = Date().addingTimeInterval(3)
        while guarded.isWatching, Date() < end { usleep(20_000) }
        XCTAssertFalse(guarded.isWatching)
    }
}
