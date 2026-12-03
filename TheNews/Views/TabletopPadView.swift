import SwiftUI
import SwiftData

#if os(iOS)
/// Pavé de commande du volet bas de l'iPhone Duo demi-plié : l'écran du haut sert à lire,
/// celui du bas à toucher. Trois rangées :
/// 1. ◀ / position (points + « 3/12 ») / ▶, puis favori, partage et ouverture dans Safari ;
/// 2. « Aussi couvert par » : puces des autres sources, ouvertes **dans l'app** ;
/// 3. « Ensuite » : les prochains titres de la liste.
///
/// La navigation suit la même séquence que le balayage (`vm.pagerSequence(mode:)` selon le
/// réglage tous / non lus, déjà en mémoire, aucun fetch) via `TabletopNavigator` : en mode
/// « non lus », ◀ / ▶ et « Ensuite » sautent les articles déjà lus, comme le swipe ; sélectionner passe par `vm.select`, que le pager suit. Le pavé vit
/// hors du pager : il ne glisse pas avec les pages.
struct TabletopPadView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.openURL) private var openURL
    @Environment(\.modelContext) private var modelContext
    @Bindable var vm: FeedViewModel
    let article: Article
    /// Ouvre un article quelle que soit la portée affichée (puces « Aussi couvert par »).
    let onOpenAnywhere: (String) -> Void

    /// Articles d'autres sources couvrant le même sujet (calcul en arrière-plan).
    @State private var related: [Article] = []

    /// Nombre maximal de points de position affichés.
    private static let maxDots = 7

    var body: some View {
        let ordered = vm.pagerSequence(mode: settings.swipeMode)
        let nav = TabletopNavigator(ids: ordered.map(\.id), current: article.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                controlsRow(nav: nav, ordered: ordered)
                if !related.isEmpty { relatedRow }
                let upcoming = nav.upcoming.compactMap { id in ordered.first { $0.id == id } }
                if !upcoming.isEmpty { upNextRow(upcoming) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        // Recalcule le regroupement cross-source à chaque changement d'article ; on vide
        // d'abord pour ne jamais proposer les puces de l'article précédent.
        .task(id: article.id) {
            related = []
            related = await RelatedArticlesEngine.related(to: article, context: modelContext)
        }
    }

    // MARK: - Rangée 1 : navigation et actions

    private func controlsRow(nav: TabletopNavigator, ordered: [Article]) -> some View {
        HStack(spacing: 16) {
            navButton(systemImage: "chevron.left", label: "previous_article",
                      target: nav.previous, ordered: ordered)
            positionIndicator(nav: nav)
            navButton(systemImage: "chevron.right", label: "next_article",
                      target: nav.next, ordered: ordered)

            Spacer(minLength: 8)

            Button {
                article.isFavorite.toggle()
            } label: {
                Label(
                    settings.t(article.isFavorite ? "unfavorite" : "favorite"),
                    systemImage: article.isFavorite ? "star.fill" : "star"
                )
            }
            .buttonStyle(.bordered)

            ShareLink(item: article.link) {
                Label(settings.t("share"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)

            Button {
                openURL(article.link)
            } label: {
                Label(settings.t("read_article"), systemImage: "safari")
            }
            .buttonStyle(.borderedProminent)
        }
        .labelStyle(.iconOnly)
        .font(.title3)
    }

    private func navButton(systemImage: String, label: String, target: String?,
                           ordered: [Article]) -> some View {
        Button {
            if let target, let next = ordered.first(where: { $0.id == target }) {
                vm.select(next)
            }
        } label: {
            Label(settings.t(label), systemImage: systemImage)
                .frame(minWidth: 28, minHeight: 28)
        }
        .buttonStyle(.bordered)
        .disabled(target == nil)
    }

    /// Points (au plus `maxDots`, fenêtre glissante autour de l'article courant) et « 3/12 ».
    /// Rien quand l'article ouvert n'est pas dans la liste (ouvert depuis une puce, etc.).
    @ViewBuilder
    private func positionIndicator(nav: TabletopNavigator) -> some View {
        if let position = nav.position {
            let dots = min(nav.count, Self.maxDots)
            let start = min(max(position - 1 - dots / 2, 0), nav.count - dots)
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(0..<dots, id: \.self) { offset in
                        Circle()
                            .fill(start + offset == position - 1
                                  ? Color.accentColor : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                    }
                }
                Text("\(position)/\(nav.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(format: settings.t("article_position"), position, nav.count))
        }
    }

    // MARK: - Rangée 2 : « Aussi couvert par »

    private var relatedRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settings.t("also_covered"))
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(related) { rel in
                        Button {
                            onOpenAnywhere(rel.id)
                        } label: {
                            Label(rel.feed?.source?.name ?? rel.feed?.title ?? rel.title,
                                  systemImage: rel.feed?.symbol ?? "newspaper")
                                .font(.callout)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .accessibilityHint(rel.title)
                    }
                }
            }
        }
    }

    // MARK: - Rangée 3 : « Ensuite »

    private func upNextRow(_ upcoming: [Article]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settings.t("up_next"))
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ForEach(upcoming) { next in
                Button {
                    vm.select(next)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.turn.down.right")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text(next.title)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
#endif
