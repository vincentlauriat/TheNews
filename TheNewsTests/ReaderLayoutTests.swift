import XCTest
@testable import TheNews

/// Classes et largeurs relevées en H0 (simulateur iPhone Duo, iOS 27.1).
final class ReaderLayoutTests: XCTestCase {
    private typealias L = ReaderLayout

    // MARK: Posture

    func testFoldedPortraitIsCompact() {
        XCTAssertEqual(L.posture(horizontal: .compact, vertical: .regular, isTabletop: false), .compact)
    }

    /// Plié paysage : 678 pt de large, classe horizontale `regular` comme le déplié portrait
    /// (669 pt) — seule la classe verticale compacte le distingue.
    func testFoldedLandscapeIsShortLandscapeNotUnfolded() {
        XCTAssertEqual(L.posture(horizontal: .regular, vertical: .compact, isTabletop: false), .shortLandscape)
    }

    func testUnfoldedIsRegularRegular() {
        XCTAssertEqual(L.posture(horizontal: .regular, vertical: .regular, isTabletop: false), .unfolded)
    }

    func testHalfFoldedWinsOverSizeClasses() {
        XCTAssertEqual(L.posture(horizontal: .regular, vertical: .regular, isTabletop: true), .tabletop)
    }

    // MARK: Colonnes

    func testUnfoldedDuoShowsListAndReaderInBothOrientations() {
        XCTAssertEqual(L.columns(for: .unfolded, windowWidth: 669, hasSelection: true), .listAndReader)
        XCTAssertEqual(L.columns(for: .unfolded, windowWidth: 951, hasSelection: true), .listAndReader)
    }

    func testWideIPadShowsAllColumns() {
        XCTAssertEqual(L.columns(for: .unfolded, windowWidth: 1_210, hasSelection: false), .all)
    }

    /// Le plié paysage garde le comportement système validé le 2026-11-23 (lecteur image à
    /// gauche / texte à droite sur toute la largeur), pas liste + lecteur.
    func testFoldedLandscapeKeepsSystemBehaviour() {
        XCTAssertEqual(L.columns(for: .shortLandscape, windowWidth: 678, hasSelection: true), .system)
    }

    /// Demi-plié avec un article : le lecteur seul, pour que la disposition haut / bas
    /// couvre les deux écrans au lieu d'être coincée à droite d'une liste.
    func testHalfFoldedGivesTheReaderBothScreens() {
        XCTAssertEqual(L.columns(for: .tabletop, windowWidth: 951, hasSelection: true), .readerOnly)
        XCTAssertEqual(L.columns(for: .tabletop, windowWidth: 951, hasSelection: false), .listAndReader)
    }

    // MARK: Transitions

    func testUnfoldingFromFoldedLandscapeImposesListAndReader() {
        XCTAssertEqual(
            L.columnsOnTransition(from: .shortLandscape, to: .unfolded, windowWidth: 951, hasSelection: true),
            .listAndReader
        )
    }

    func testFoldingIntoLandscapeRestoresSystemBehaviour() {
        XCTAssertEqual(
            L.columnsOnTransition(from: .unfolded, to: .shortLandscape, windowWidth: 678, hasSelection: true),
            .system
        )
    }

    func testNoImposedColumnsWithoutPostureChange() {
        XCTAssertNil(L.columnsOnTransition(from: .unfolded, to: .unfolded, windowWidth: 951, hasSelection: true))
    }

    func testFoldingToCompactKeepsTheOpenArticle() {
        XCTAssertEqual(L.compactColumnAfterFolding(from: .unfolded, to: .compact, hasSelection: true), .reader)
        XCTAssertEqual(L.compactColumnAfterFolding(from: .shortLandscape, to: .compact, hasSelection: true), .reader)
    }

    func testFoldingWithoutArticleOrAtLaunchLeavesTheStackAlone() {
        XCTAssertNil(L.compactColumnAfterFolding(from: .unfolded, to: .compact, hasSelection: false))
        XCTAssertNil(L.compactColumnAfterFolding(from: nil, to: .compact, hasSelection: true))
    }
}
