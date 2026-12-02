import XCTest
@testable import TheNews

/// Règles de l'affiche en tente : affichage, limite sur batterie, tap, article ouvert en sortie.
final class TentBillboardSessionTests: XCTestCase {
    private let battery = TentPower(charging: false, lowPower: false)
    private let plugged = TentPower(charging: true, lowPower: false)

    func testPoolPutsPhotosFirstKeepsOrderAndCaps() {
        let c = [("a", false), ("b", true), ("c", true), ("d", false)].map { (id: $0.0, hasImage: $0.1) }
        XCTAssertEqual(TentBillboardSession.pool(c), ["b", "c", "a", "d"])
        XCTAssertEqual(TentBillboardSession.pool(c, cap: 2), ["b", "c"])
    }

    func testEmptyPoolNeverShowsAndExitOpensNothing() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: plugged, poolIsEmpty: true)
        XCTAssertFalse(s.isShowing); XCTAssertNil(s.exitTent(at: 10))
    }

    func testExitOpensShownArticleAfterThreeSeconds() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: battery, poolIsEmpty: false)
        s.show(articleID: "x"); XCTAssertEqual(s.exitTent(at: 3), "x")
    }

    func testBriefVisitOpensNothing() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: battery, poolIsEmpty: false)
        s.show(articleID: "x"); XCTAssertNil(s.exitTent(at: 2.9))
    }

    func testTapOpensOnceAndSuppressesUntilExit() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: battery, poolIsEmpty: false)
        s.show(articleID: "x"); XCTAssertEqual(s.tap(), "x"); XCTAssertFalse(s.isShowing)
        s.update(at: 20, mode: .unlimited, power: battery); XCTAssertFalse(s.isShowing)
        XCTAssertNil(s.exitTent(at: 30))
        s.enterTent(at: 40, mode: .unlimited, power: battery, poolIsEmpty: false); XCTAssertTrue(s.isShowing)
    }

    func testBatteryLimitInDefaultMode() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: battery, poolIsEmpty: false)
        s.update(at: 599, mode: .batteryLimited, power: battery); XCTAssertTrue(s.isShowing)
        s.update(at: 600, mode: .batteryLimited, power: battery); XCTAssertFalse(s.isShowing)
    }

    func testChargingHasNoLimitInDefaultMode() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: plugged, poolIsEmpty: false)
        s.update(at: 7200, mode: .batteryLimited, power: plugged); XCTAssertTrue(s.isShowing)
    }

    func testUnplugAfterLimitDismissesAndStaysDismissed() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .batteryLimited, power: plugged, poolIsEmpty: false)
        s.update(at: 900, mode: .batteryLimited, power: battery); XCTAssertFalse(s.isShowing)
        s.update(at: 901, mode: .batteryLimited, power: plugged); XCTAssertFalse(s.isShowing)
    }

    func testUnlimitedIgnoresBattery() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: battery, poolIsEmpty: false)
        s.update(at: 7200, mode: .unlimited, power: battery); XCTAssertTrue(s.isShowing)
    }

    func testChargingOnlyOnBattery() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .chargingOnly, power: battery, poolIsEmpty: false)
        XCTAssertFalse(s.isShowing)
        s.enterTent(at: 0, mode: .chargingOnly, power: plugged, poolIsEmpty: false)
        s.update(at: 5, mode: .chargingOnly, power: battery); XCTAssertFalse(s.isShowing)
    }

    func testLowPowerStopsBillboard() {
        var s = TentBillboardSession(); s.enterTent(at: 0, mode: .unlimited, power: plugged, poolIsEmpty: false)
        s.update(at: 5, mode: .unlimited, power: TentPower(charging: true, lowPower: true)); XCTAssertFalse(s.isShowing)
    }
}
