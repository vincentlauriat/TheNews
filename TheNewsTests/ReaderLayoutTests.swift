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
        XCTAssertEqual(L.columns(for: .tabletop, wantsTabletopHome: true, windowWidth: 951, hasSelection: false), .readerOnly)
        XCTAssertEqual(L.columns(for: .tabletop, windowWidth: 951, hasSelection: false), .listAndReader)
    }

    // MARK: Demi-plié « flex » (accueil haut / liste bas)

    /// Alertes en demi-plié sans article : liste + lecteur, comme avant.
    func testTabletopAlertsKeepsListAndReader() {
        XCTAssertFalse(L.showsTabletopHome(posture: .tabletop, isAlerts: true, hasSelection: false))
        XCTAssertEqual(L.columns(for: .tabletop, wantsTabletopHome: false, windowWidth: 951, hasSelection: false), .listAndReader)
    }

    func testTabletopHomeOnlyHalfFoldedWithoutSelection() {
        XCTAssertTrue(L.showsTabletopHome(posture: .tabletop, isAlerts: false, hasSelection: false))
        XCTAssertFalse(L.showsTabletopHome(posture: .tabletop, isAlerts: false, hasSelection: true))
        XCTAssertFalse(L.showsTabletopHome(posture: .unfolded, isAlerts: false, hasSelection: false))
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

    /// Replier depuis une page pleine largeur sans article : la liste, pas une zone vide.
    func testFoldingWithoutArticleShowsTheList() {
        XCTAssertEqual(L.compactColumnAfterFolding(from: .unfolded, to: .compact, hasSelection: false), .list)
    }

    func testLaunchingFoldedLeavesTheStackAlone() {
        XCTAssertNil(L.compactColumnAfterFolding(from: nil, to: .compact, hasSelection: true))
    }

    // MARK: Pages pleine largeur (H2)

    func testPageOnlyWhenUnfolded() {
        XCTAssertTrue(L.showsPage(posture: .unfolded, wantsPage: true))
        XCTAssertFalse(L.showsPage(posture: .unfolded, wantsPage: false))
        XCTAssertFalse(L.showsPage(posture: .tabletop, wantsPage: true))
        XCTAssertFalse(L.showsPage(posture: .shortLandscape, wantsPage: true))
        XCTAssertFalse(L.showsPage(posture: .compact, wantsPage: true))
    }

    func testUnfoldedPageHidesListColumn() {
        XCTAssertEqual(L.columns(for: .unfolded, wantsPage: true, windowWidth: 669, hasSelection: false), .readerOnly)
        XCTAssertEqual(L.columns(for: .unfolded, wantsPage: true, windowWidth: 1_210, hasSelection: true), .readerOnly)
    }

    /// Passer au Briefing ou au mode carte en restant déplié change les colonnes, même si la
    /// posture ne bouge pas.
    func testEnteringAndLeavingPageModeWhileUnfolded() {
        XCTAssertEqual(
            L.columnsOnTransition(from: .unfolded, to: .unfolded, wantedPage: false, wantsPage: true,
                                  windowWidth: 951, hasSelection: false),
            .readerOnly
        )
        XCTAssertEqual(
            L.columnsOnTransition(from: .unfolded, to: .unfolded, wantedPage: true, wantsPage: false,
                                  windowWidth: 951, hasSelection: false),
            .listAndReader
        )
    }

    func testHalfFoldedAndFoldedLandscapeIgnorePageMode() {
        XCTAssertEqual(L.columns(for: .tabletop, wantsPage: true, windowWidth: 951, hasSelection: true), .readerOnly)
        XCTAssertEqual(L.columns(for: .tabletop, wantsPage: true, windowWidth: 951, hasSelection: false), .listAndReader)
        XCTAssertEqual(L.columns(for: .tabletop, wantsPage: true, wantsTabletopHome: true, windowWidth: 951, hasSelection: false), .readerOnly)
        XCTAssertEqual(L.columns(for: .shortLandscape, wantsPage: true, windowWidth: 678, hasSelection: false), .system)
    }

    /// Entrer en demi-plié sans article ouvert : l'accueil prend les deux écrans.
    func testEnteringTabletopWithHomeHidesList() {
        XCTAssertEqual(
            L.columnsOnTransition(from: .unfolded, to: .tabletop, wantsTabletopHome: true,
                                  windowWidth: 951, hasSelection: false),
            .readerOnly
        )
    }

    /// Passer des Alertes à une autre rubrique (ou l'inverse) en restant demi-plié change les
    /// colonnes, même si la posture ne bouge pas.
    func testSwitchingTabletopHomeWhileHalfFolded() {
        XCTAssertEqual(
            L.columnsOnTransition(from: .tabletop, to: .tabletop, wantedTabletopHome: false, wantsTabletopHome: true,
                                  windowWidth: 951, hasSelection: false),
            .readerOnly
        )
        XCTAssertEqual(
            L.columnsOnTransition(from: .tabletop, to: .tabletop, wantedTabletopHome: true, wantsTabletopHome: false,
                                  windowWidth: 951, hasSelection: false),
            .listAndReader
        )
        XCTAssertNil(
            L.columnsOnTransition(from: .tabletop, to: .tabletop, wantedTabletopHome: true, wantsTabletopHome: true,
                                  windowWidth: 951, hasSelection: false)
        )
    }
}
