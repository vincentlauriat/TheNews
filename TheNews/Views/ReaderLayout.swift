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
        /// pliure (article en haut, pavé de commande en bas).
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

    /// Page pleine largeur (Briefing « une », grille de cartes) affichée dans la zone de lecture
    /// à la place du triptyque — uniquement déplié à plat : en demi-plié et en plié paysage, la
    /// disposition H1 validée sur l'appareil reste inchangée.
    static func showsPage(posture: Posture, wantsPage: Bool) -> Bool {
        posture == .unfolded && wantsPage
    }

    /// Accueil demi-plié (« une » de la rubrique en haut, liste des titres en bas) affiché dans
    /// la zone de lecture quand aucun article n'est ouvert — sauf pour les Alertes, qui gardent
    /// la liste + le lecteur.
    static func showsTabletopHome(posture: Posture, isAlerts: Bool, hasSelection: Bool) -> Bool {
        posture == .tabletop && !isAlerts && !hasSelection
    }

    /// Colonnes voulues pour une posture, ou `nil` en largeur compacte (pile gérée par
    /// `compactColumnAfterFolding`). `wantsPage` : la rubrique / le mode se lisent en page
    /// (Briefing, mode carte). `wantsTabletopHome` : l'accueil demi-plié s'applique
    /// (cf. `showsTabletopHome`), le lecteur seul prend alors les deux écrans.
    static func columns(
        for posture: Posture, wantsPage: Bool = false, wantsTabletopHome: Bool = false,
        windowWidth: CGFloat, hasSelection: Bool
    ) -> Columns? {
        if showsPage(posture: posture, wantsPage: wantsPage) { return .readerOnly }
        switch posture {
        case .compact: return nil
        case .shortLandscape: return .system
        case .unfolded: return windowWidth >= threeColumnMinWidth ? .all : .listAndReader
        case .tabletop: return (hasSelection || wantsTabletopHome) ? .readerOnly : .listAndReader
        }
    }

    /// Colonnes à imposer quand la posture ou le mode de lecture (page ou non) change, ou
    /// `nil` pour ne rien imposer. N'agit qu'aux transitions : entre deux, l'utilisateur garde
    /// la main sur le bouton des rubriques. Passer des Alertes à une autre rubrique en restant
    /// demi-plié (`wantedTabletopHome` → `wantsTabletopHome`) compte comme une transition.
    static func columnsOnTransition(
        from: Posture?, to: Posture,
        wantedPage: Bool = false, wantsPage: Bool = false,
        wantedTabletopHome: Bool = false, wantsTabletopHome: Bool = false,
        windowWidth: CGFloat, hasSelection: Bool
    ) -> Columns? {
        guard from != to || wantedPage != wantsPage || wantedTabletopHome != wantsTabletopHome else { return nil }
        return columns(for: to, wantsPage: wantsPage, wantsTabletopHome: wantsTabletopHome,
                       windowWidth: windowWidth, hasSelection: hasSelection)
    }

    /// Colonne à afficher après un pliage vers la largeur compacte : on garde l'article ouvert
    /// plutôt que de revenir à la liste ; sans article, la liste (et non une zone de lecture
    /// vide, où la pile pourrait atterrir en quittant une page pleine largeur).
    static func compactColumnAfterFolding(from: Posture?, to: Posture, hasSelection: Bool) -> CompactColumn? {
        guard to == .compact, let from, from != .compact else { return nil }
        return hasSelection ? .reader : .list
    }
}
