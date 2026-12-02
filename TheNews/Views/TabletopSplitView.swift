import SwiftUI
import SwiftData

#if os(iOS)
/// Découpe la colonne de détail à la pliure de l'iPhone Duo demi-plié : `upper` sur l'écran du
/// haut (celui qu'on regarde), `lower` sur celui du bas (celui qu'on touche), avec une marge de
/// `creaseGap` de part et d'autre de l'arête.
///
/// Règle d'identité H1 : `upper` est **toujours** le premier enfant, dans toutes les postures —
/// seule sa hauteur change, `lower` n'est qu'ajouté en dessous. Plier / déplier ne recrée donc
/// jamais le pager posé dans `upper` (même article, même page). Hors pliure, `upper` prend toute
/// la hauteur et `lower` n'existe pas.
///
/// `upper` est informé du découpage par `readerInShortPane` (cf. `ArticleDetailView`).
struct TabletopSplit<Upper: View, Lower: View>: View {
    /// Marge de chaque côté de la pliure : rien de lisible ni de touchable sur l'arête.
    static var creaseGap: CGFloat { 14 }

    @Environment(\.tabletopCreaseY) private var creaseY
    /// Bornes verticales globales du conteneur, comparées à la pliure. Volontairement sans
    /// l'abscisse : pendant un swipe du pager, `minX` changerait à chaque image.
    @State private var span = VerticalSpan()

    let upper: Upper
    let lower: Lower

    init(@ViewBuilder upper: () -> Upper, @ViewBuilder lower: () -> Lower) {
        self.upper = upper()
        self.lower = lower()
    }

    /// Hauteurs des volets haut et bas (marges comprises), ou `nil` quand la pliure ne
    /// traverse pas le conteneur.
    private var panes: (top: CGFloat, bottom: CGFloat)? {
        guard let creaseY, span.minY < creaseY, creaseY < span.maxY else { return nil }
        let top = creaseY - span.minY - Self.creaseGap
        let bottom = span.maxY - creaseY - Self.creaseGap
        guard top > 0, bottom > 0 else { return nil }
        return (top, bottom)
    }

    var body: some View {
        let panes = panes
        VStack(spacing: 0) {
            // Toujours en premier, mêmes modificateurs dans toutes les postures : seules les
            // valeurs changent.
            upper
                .environment(\.readerInShortPane, panes != nil)
                .frame(height: panes?.top)
                .frame(maxHeight: .infinity, alignment: .top)
                // Découpe seulement quand le volet est découpé : à plat, le contenu doit pouvoir
                // passer sous la barre de navigation comme avant. Même forme dans tous les cas
                // (seul l'encart change), pour ne pas changer la structure.
                .clipShape(Rectangle().inset(by: panes == nil ? -10_000 : 0))
            if let panes {
                lower
                    .frame(height: panes.bottom)
                    .padding(.top, 2 * Self.creaseGap)
            }
        }
        .onGeometryChange(for: VerticalSpan.self) { proxy in
            let frame = proxy.frame(in: .global)
            return VerticalSpan(minY: frame.minY, maxY: frame.maxY)
        } action: { span = $0 }
    }
}

/// Étendue verticale globale d'une vue (cf. `TabletopSplit.span`).
private struct VerticalSpan: Equatable {
    var minY: CGFloat = 0
    var maxY: CGFloat = 0
}

/// Accueil demi-plié, aucun article ouvert : la « une » de la rubrique sur l'écran du haut
/// (affiche tournante de la tente, toutes les `TentBillboardSession.rotationInterval` s), la
/// liste des titres sur celui du bas. Tout vient de `vm.orderedArticles`, déjà en mémoire :
/// aucun fetch.
struct TabletopHomeView: View {
    @Environment(AppSettings.self) private var settings
    @Bindable var vm: FeedViewModel
    /// Ouvre un article absent de la rubrique affichée (filet de sécurité, cf. `open(_:)`).
    let onOpen: (String) -> Void

    /// Affiches de la « une » : articles avec photo d'abord (`TentBillboardSession.pool`).
    /// Recalculées à l'apparition et quand la liste change, jamais à chaque image.
    @State private var pool: [Article] = []
    /// Article à l'écran sur l'affiche, ouvert au tap.
    @State private var shownID: String?

    var body: some View {
        TabletopSplit {
            // Rubrique vide ou en chargement : le message reste sur l'écran du haut, jamais sur
            // la pliure.
            if vm.articles.isEmpty {
                ContentUnavailableView(
                    settings.t("no_items_title"),
                    systemImage: "newspaper",
                    description: Text(settings.t("no_items_desc"))
                )
            } else {
                billboard
            }
        } lower: {
            if !vm.articles.isEmpty { headlines }
        }
        .onAppear(perform: rebuildPool)
        // Sur les identifiants, pas sur le nombre : un rafraîchissement garde souvent le même
        // nombre d'articles (plafond de « Tous ») avec d'autres titres.
        .onChange(of: vm.orderedArticles.map(\.id)) { rebuildPool() }
    }

    @ViewBuilder
    private var billboard: some View {
        if pool.isEmpty {
            ContentUnavailableView(
                settings.t("no_items_title"),
                systemImage: "newspaper",
                description: Text(settings.t("no_items_desc"))
            )
        } else {
            TentBillboardView(
                articles: pool,
                onCurrentChange: { shownID = $0 },
                onTap: { if let shownID { open(shownID) } }
            )
            // Nouvelle liste d'affiches : on repart de la première, pour que `shownID` désigne
            // toujours l'article réellement à l'écran.
            .id(pool.map(\.id))
        }
    }

    private var headlines: some View {
        List(vm.orderedArticles) { article in
            Button {
                vm.select(article)
            } label: {
                ArticleRowView(article: article)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
    }

    /// L'affiche ne montre que des articles de la rubrique : sélection directe, sans recharger
    /// ni changer de portée. `onOpen` ne sert que si l'article a disparu entretemps.
    private func open(_ id: String) {
        if let article = vm.orderedArticles.first(where: { $0.id == id }) {
            vm.select(article)
        } else {
            onOpen(id)
        }
    }

    private func rebuildPool() {
        let ordered = vm.orderedArticles
        let ids = TentBillboardSession.pool(ordered.map { ($0.id, $0.imageURL != nil) })
        let byID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        pool = ids.compactMap { byID[$0] }
    }
}
#endif
