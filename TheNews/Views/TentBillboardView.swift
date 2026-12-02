#if os(iOS)
import SwiftUI
import SwiftData

/// Lot d'articles de l'affiche en tente de l'iPhone Duo : les plus récents des rubriques
/// abonnées, photos d'abord, plafonné à `TentBillboardSession.poolCap`.
///
/// Même schéma que `RelatedArticlesEngine.related` (le blocage de 240 ms corrigé dans `0910e56`
/// ne doit pas revenir) : la requête sur les articles tourne dans un `ModelContext`
/// d'arrière-plan qui ne renvoie que des valeurs `Sendable` (id + présence d'une photo) ; le
/// MainActor ordonne ces ids puis recharge les ≤ 20 articles retenus.
enum TentBillboardPool {
    /// Fenêtre des articles les plus récents examinés en arrière-plan (borne le fetch).
    private static let scanLimit = 200

    /// Contexte d'arrière-plan → ids (photos d'abord, ≤ 20) → petit fetch sur le contexte
    /// principal, ordre conservé.
    @MainActor
    static func load(feedIDs: [String], container: ModelContainer) async -> [Article] {
        guard !feedIDs.isEmpty else { return [] }
        let ids = Set(feedIDs)
        let limit = scanLimit

        let candidates = await Task.detached(priority: .userInitiated) { () -> [(id: String, hasImage: Bool)] in
            let background = ModelContext(container)
            var descriptor = FetchDescriptor<Article>(
                predicate: #Predicate { ids.contains($0.feedID) },
                sortBy: [SortDescriptor(\.publishedAt, order: .reverse)]
            )
            descriptor.fetchLimit = limit
            let rows = (try? background.fetch(descriptor)) ?? []
            // `Article.id` n'est pas unique en base (exigence CloudKit) : un id par entrée.
            var seen = Set<String>()
            return rows.compactMap { row in
                seen.insert(row.id).inserted ? (id: row.id, hasImage: row.imageURL != nil) : nil
            }
        }.value

        let poolIDs = TentBillboardSession.pool(candidates)
        guard !poolIDs.isEmpty, !Task.isCancelled else { return [] }
        let rows = (try? container.mainContext.fetch(FetchDescriptor<Article>(
            predicate: #Predicate { poolIDs.contains($0.id) }
        ))) ?? []
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Même identité que `FeedStore.articles` : un article publié sous deux liens proches
        // (http/https, requête…) ne passe qu'une fois.
        var seenLinks = Set<String>()
        return poolIDs.compactMap { byID[$0] }.filter { article in
            seenLinks.insert(ParsedArticle.canonicalLink(from: article.link) ?? "id:\(article.id)").inserted
        }
    }
}

/// Affiche plein écran de l'iPhone Duo posé en tente (maquette « A · L'affiche ») : photo
/// pleine page, dégradé noir en bas, source · heure relative en petites capitales, titre en gras,
/// points de position. Les titres tournent toutes les `TentBillboardSession.rotationInterval`
/// secondes ; un glissement horizontal passe au suivant / précédent et relance le minuteur.
///
/// Ne marque jamais un article comme lu : seul l'article ouvert (tap ou sortie de tente) passe
/// par `vm.select`, côté `ContentView`.
struct TentBillboardView: View {
    /// Instantané pris à l'entrée en tente, jamais re-requêté pendant l'affichage.
    let articles: [Article]
    /// Signale l'article à l'écran (→ `TentBillboardSession.show`).
    let onCurrentChange: (String?) -> Void
    let onTap: () -> Void

    @State private var index = 0

    private static let maxDots = 7
    private static let swipeThreshold: CGFloat = 40

    private var current: Article? {
        articles.isEmpty ? nil : articles[min(index, articles.count - 1)]
    }

    var body: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height
            ZStack(alignment: .bottomLeading) {
                Color.black.ignoresSafeArea()
                if let current {
                    poster(current, landscape: landscape)
                        .id(current.id)
                        .transition(.opacity)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .gesture(
            DragGesture(minimumDistance: 20).onEnded { value in
                let dx = value.translation.width
                guard abs(dx) > Self.swipeThreshold, abs(dx) > abs(value.translation.height) else { return }
                dx < 0 ? step(1) : step(-1)
            }
        )
        // Une boucle `sleep` liée à `index` plutôt qu'un `Timer.publish` : un glissement change
        // l'index, ce qui annule la tâche et relance les 8 s.
        .task(id: index) {
            try? await Task.sleep(for: .seconds(TentBillboardSession.rotationInterval))
            guard !Task.isCancelled else { return }
            step(1)
        }
        .onChange(of: index, initial: true) { onCurrentChange(current?.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    // MARK: - Affiche

    /// Une page : fond (photo ou couleur de la source) en pleine page, texte dans la zone sûre.
    private func poster(_ article: Article, landscape: Bool) -> some View {
        let source = article.feed?.source
        return ZStack(alignment: .bottomLeading) {
            backdrop(article, sourceID: source?.id ?? article.feedID, sourceName: source?.name)
                .ignoresSafeArea()

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.92), location: 0),
                    .init(color: .black.opacity(0.55), location: 0.4),
                    .init(color: .clear, location: 0.75),
                ],
                startPoint: .bottom, endPoint: .top
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    if let name = source?.name {
                        Text(name.uppercased() + " · ").foregroundStyle(.tint)
                    }
                    Text(relative(article.publishedAt).uppercased()).foregroundStyle(.white.opacity(0.75))
                }
                .font(.system(size: 13, weight: .bold))
                .lineLimit(1)

                Text(article.title)
                    .font(.system(size: landscape ? 27 : 24, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.85)

                dots.padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Photo plein cadre ; à défaut (pas d'URL, chargement, échec), aplat de couleur dérivé de la
    /// source avec son nom.
    private func backdrop(_ article: Article, sourceID: String, sourceName: String?) -> some View {
        Color.clear
            .overlay {
                AsyncImage(url: article.imageURL) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        fallback(sourceID: sourceID, sourceName: sourceName)
                    }
                }
            }
            .clipped()
    }

    private func fallback(sourceID: String, sourceName: String?) -> some View {
        Self.color(for: sourceID)
            .overlay(alignment: .top) {
                if let sourceName {
                    Text(sourceName)
                        .font(.system(size: 34, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.22))
                        .padding(.top, 48)
                }
            }
    }

    /// Couleur stable par source (`String.hashValue` change à chaque lancement : hachage djb2).
    static func color(for sourceID: String) -> Color {
        var hash: UInt64 = 5381
        for byte in sourceID.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.55, brightness: 0.38)
    }

    /// Points de position, au plus `maxDots` (fenêtre glissante autour de l'article courant).
    private var dots: some View {
        let count = articles.count
        let visible = min(count, Self.maxDots)
        let start = min(max(index - visible / 2, 0), max(count - visible, 0))
        return HStack(spacing: 7) {
            ForEach(start..<(start + visible), id: \.self) { i in
                Circle()
                    .fill(.white.opacity(i == index ? 0.95 : 0.35))
                    .frame(width: 7, height: 7)
            }
        }
        .opacity(count > 1 ? 1 : 0)
    }

    // MARK: - Navigation

    private func step(_ delta: Int) {
        guard articles.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.5)) {
            index = (index + delta + articles.count) % articles.count
        }
    }

    private var accessibilityText: String {
        guard let current else { return "" }
        return [current.feed?.source?.name, current.title].compactMap { $0 }.joined(separator: ", ")
    }

    private func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: AppLocale.identifier)
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

#Preview("Tent billboard", traits: .landscapeLeft) {
    let now = Date()
    let articles = [
        Article(
            id: "preview-1", feedID: "lemonde.une",
            title: "Le Parlement adopte la réforme des transports après une nuit de débats",
            summary: "", link: URL(string: "https://www.lemonde.fr/1")!,
            imageURL: URL(string: "https://picsum.photos/id/1011/1200/800"),
            publishedAt: now.addingTimeInterval(-1_800), fetchedAt: now
        ),
        Article(
            id: "preview-2", feedID: "lesechos.economie",
            title: "La sécheresse pèse sur les récoltes du Sud-Ouest",
            summary: "", link: URL(string: "https://www.lesechos.fr/2")!,
            imageURL: URL(string: "https://picsum.photos/id/1043/1200/800"),
            publishedAt: now.addingTimeInterval(-5_400), fetchedAt: now
        ),
        Article(
            id: "preview-3", feedID: "lopinion.politique",
            title: "Sans photo : l'affiche passe sur un aplat de couleur dérivé de la source",
            summary: "", link: URL(string: "https://www.lopinion.fr/3")!,
            publishedAt: now.addingTimeInterval(-9_000), fetchedAt: now
        ),
    ]
    TentBillboardView(articles: articles, onCurrentChange: { _ in }, onTap: {})
}
#endif
