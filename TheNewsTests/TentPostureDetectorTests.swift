import XCTest
@testable import TheNews

/// Séquences relevées par la sonde du 2026-12-02 (iPhone Duo, iOS 27.1).
final class TentPostureDetectorTests: XCTestCase {
    private func run(_ s: [(TentHinge, Double, TimeInterval)]) -> TentPostureDetector {
        var d = TentPostureDetector(); for x in s { _ = d.ingest(x.0, angle: x.1, at: x.2) }; return d
    }

    func testClosingInHandNeverEntersTent() {          // 0.63 → 0.19 → 0 within 0.3 s
        XCTAssertFalse(run([(.closed, 0.63, 0), (.closed, 0.19, 0.15), (.closed, 0, 0.3)]).isTent)
    }

    func testHeldTentEntersAfterOneSecond() {
        XCTAssertFalse(run([(.closed, 0.62, 0), (.closed, 0.65, 0.5)]).isTent)
        XCTAssertTrue(run([(.closed, 0.62, 0), (.closed, 0.65, 0.5), (.closed, 0.64, 1.05)]).isTent)
    }

    func testStillAngleBecomesTentOnReevaluate() {
        var d = run([(.closed, 0.7, 0)])
        XCTAssertEqual(d.pendingDeadline, 1)
        XCTAssertTrue(d.reevaluate(at: 1.0))
    }

    func testFastOpeningNeverEntersTent() {           // 0.71 → 1.84 same second
        XCTAssertFalse(run([(.closed, 0.71, 0), (.closed, 1.2, 0.4), (.partiallyOpen, 1.84, 0.8)]).isTent)
    }

    func testSlowDriftingOpeningIsNotStable() {        // lingers > 1 s but keeps moving
        XCTAssertFalse(run([(.closed, 0.5, 0), (.closed, 0.65, 0.5), (.closed, 0.8, 1.0), (.closed, 0.95, 1.5)]).isTent)
    }

    func testAngleAboveUpperBoundNeverEnters() {
        XCTAssertFalse(run([(.closed, 1.5, 0), (.closed, 1.5, 2)]).isTent)
    }

    func testOpeningFromTentExits() {
        XCTAssertFalse(run([(.closed, 0.6, 0), (.closed, 0.6, 1.1), (.partiallyOpen, 1.9, 2)]).isTent)
    }

    func testClosingFromTentExitsBelowTenDegrees() {
        let held: [(TentHinge, Double, TimeInterval)] = [(.closed, 0.6, 0), (.closed, 0.6, 1.1)]
        XCTAssertTrue(run(held + [(.closed, 0.25, 2)]).isTent)     // hysteresis
        XCTAssertFalse(run(held + [(.closed, 0.1, 2)]).isTent)
    }

    func testUnknownHingeNeverEnters() {
        XCTAssertFalse(run([(.unknown, 0.6, 0), (.unknown, 0.6, 2)]).isTent)
    }
}
