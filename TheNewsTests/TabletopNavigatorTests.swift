import XCTest
@testable import TheNews

/// Navigation du pavé de commande en demi-plié (iPhone Duo).
final class TabletopNavigatorTests: XCTestCase {
    private let ids = ["a", "b", "c", "d", "e"]

    func testMiddle() {
        let nav = TabletopNavigator(ids: ids, current: "c")
        XCTAssertEqual(nav.previous, "b")
        XCTAssertEqual(nav.next, "d")
        XCTAssertEqual(nav.position, 3)
        XCTAssertEqual(nav.count, 5)
        XCTAssertEqual(nav.upcoming, ["d", "e"])
    }

    func testFirstHasNoPrevious() {
        let nav = TabletopNavigator(ids: ids, current: "a")
        XCTAssertNil(nav.previous)
        XCTAssertEqual(nav.next, "b")
        XCTAssertEqual(nav.position, 1)
        XCTAssertEqual(nav.upcoming, ["b", "c", "d"])
    }

    func testLastHasNoNext() {
        let nav = TabletopNavigator(ids: ids, current: "e")
        XCTAssertEqual(nav.previous, "d")
        XCTAssertNil(nav.next)
        XCTAssertEqual(nav.position, 5)
        XCTAssertEqual(nav.upcoming, [])
    }

    /// Article ouvert hors de la liste (puce « Aussi couvert par », notification) : pas de
    /// position, précédent / suivant désactivés.
    func testUnknownCurrentGivesEmptyNavigation() {
        for current in ["z", nil] as [String?] {
            let nav = TabletopNavigator(ids: ids, current: current)
            XCTAssertNil(nav.previous)
            XCTAssertNil(nav.next)
            XCTAssertNil(nav.position)
            XCTAssertEqual(nav.upcoming, [])
            XCTAssertEqual(nav.count, 5)
        }
    }
}
