import CoreGraphics

/// Politique de disposition du lecteur iOS selon la posture de l'appareil (iPhone Duo plié /
/// déplié / demi-plié, iPad). Type pur, sans SwiftUI, pour être testable depuis la cible de
/// tests macOS : `ContentView` traduit ses décisions en `NavigationSplitViewVisibility` et
/// `NavigationSplitViewColumn`.
///
/// Mesures H0 (simulateur iPhone Duo, iOS 27.1), classes horizontale / verticale :
/// - plié portrait 466 × 678 pt → compact / regular ;
/// - plié paysage 678 × 466 pt → **regular / compact** (même largeur qu'un déplié portrait :
///   la largeur seule ne distingue pas plié et déplié, la classe verticale si) ;
/// - déplié portrait 669 × 951 et paysage 951 × 669 → regular / regular.
///
/// Règle d'identité : ces décisions ne changent que la *visibilité* des colonnes, jamais la
/// structure de la `NavigationSplitView` — sinon SwiftUI recrée les vues et on perd la page du
/// pager et le défilement de la liste au pliage.
enum ReaderLayout {
    enum SizeClass: Equatable { case compact, regular }

    enum Posture: Equatable {
        /// Largeur compacte (plié portrait) : la split view se réduit à une pile.
        case compact
        /// Large mais peu haut (plié paysage, grand iPhone en paysage) : le lecteur a besoin
        /// de toute la largeur pour sa disposition image à gauche / texte à droite.
        case shortLandscape
        /// Déplié à plat (ou iPad) : place pour la liste et le lecteur.
        case unfolded
        /// Demi-plié en paysage : le lecteur occupe les deux écrans de part et d'autre de la
        /// pliure (cf. `ArticleDetailView`, disposition `tabletop`).
        case tabletop
    }

    /// Colonnes visibles hors largeur compacte.
    enum Columns: Equatable {
        /// Rubriques + liste + lecteur.
        case all
        /// Liste + lecteur, rubriques repliées (accessibles par le bouton de la barre).
        case listAndReader
        /// Lecteur seul.
        case readerOnly
        /// Choix du système (`.automatic`) — comportement d'avant H1, validé en plié paysage.
        case system
    }

    /// Colonne affichée en largeur compacte.
    enum CompactColumn: Equatable { case sidebar, list, reader }

    /// Largeur de fenêtre à partir de laquelle les trois colonnes tiennent sans écraser le
    /// lecteur (≈ 230 rubriques + 340 liste + 500 lecteur). L'iPhone Duo déplié (669 / 951 pt)
    /// reste en dessous : liste + lecteur ; un iPad en pleine largeur passe au-dessus.
    static let threeColumnMinWidth: CGFloat = 1_080

    /// Longueur de ligne lisible : au-delà, la colonne de lecture est centrée.
    static let readingWidth: CGFloat = 680

    static func posture(horizontal: SizeClass, vertical: SizeClass, isTabletop: Bool) -> Posture {
        if isTabletop { return .tabletop }
        if horizontal == .compact { return .compact }
        return vertical == .compact ? .shortLandscape : .unfolded
    }

    /// Colonnes voulues pour une posture, ou `nil` en largeur compacte (pile gérée par
    /// `compactColumnAfterFolding`).
    static func columns(for posture: Posture, windowWidth: CGFloat, hasSelection: Bool) -> Columns? {
        switch posture {
        case .compact: nil
        case .shortLandscape: .system
        case .unfolded: windowWidth >= threeColumnMinWidth ? .all : .listAndReader
        case .tabletop: hasSelection ? .readerOnly : .listAndReader
        }
    }

    /// Colonnes à imposer quand la posture change, ou `nil` pour ne rien imposer. N'agit
    /// qu'aux transitions : entre deux, l'utilisateur garde la main sur le bouton des rubriques.
    static func columnsOnTransition(from: Posture?, to: Posture, windowWidth: CGFloat, hasSelection: Bool) -> Columns? {
        guard from != to else { return nil }
        return columns(for: to, windowWidth: windowWidth, hasSelection: hasSelection)
    }

    /// Colonne à afficher après un pliage vers la largeur compacte : on garde l'article ouvert
    /// plutôt que de revenir à la liste. Sans article, on laisse la pile où elle est (`nil`).
    static func compactColumnAfterFolding(from: Posture?, to: Posture, hasSelection: Bool) -> CompactColumn? {
        guard to == .compact, let from, from != .compact, hasSelection else { return nil }
        return .reader
    }
}
