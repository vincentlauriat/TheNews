import SwiftUI
import SwiftData

/// Première colonne : « Tous » + les rubriques abonnées, avec accès à la gestion
/// des abonnements. La sélection pilote la liste d'articles (2ᵉ colonne).
struct FeedsSidebarView: View {
    @Environment(AppSettings.self) private var settings
    @Query(sort: \FeedSubscription.subscribedAt) private var subscriptions: [FeedSubscription]
    @Query private var topics: [WatchTopic]
    @Environment(\.modelContext) private var modelContext
    @Binding var selection: FeedSelection?
    @Binding var showingManage: Bool

    /// Rubriques abonnées groupées par source (un groupe par journal), pour une
    /// sidebar multi-source lisible. Ne garde que les sources ayant au moins un abonnement.
    private var subscribedBySource: [(source: Source, feeds: [Feed])] {
        let ids = Set(subscriptions.map(\.feedID))
        return Feed.bySource
            .map { (source: $0.source, feeds: $0.feeds.filter { ids.contains($0.id) }) }
            .filter { !$0.feeds.isEmpty }
    }

    /// Total des rubriques abonnées, toutes sources confondues.
    private var hasSubscriptions: Bool { subscriptions.contains { Feed.byID($0.feedID) != nil } }

    /// Nombre d'articles non lus correspondant à un sujet de veille (parmi les rubriques
    /// suivies), recalculé **hors du MainActor** dans un `ModelContext` d'arrière-plan.
    /// Mesuré sur iPhone : un `@Query` sur tous les non-lus, refetché puis filtré par
    /// `MatchingEngine` sur le fil principal à chaque article marqué lu, gelait l'écran
    /// ~240 ms juste après chaque swipe du pager.
    @State private var alertsUnreadCount = 0

    /// Incrémenté à chaque sauvegarde SwiftData (un article marqué lu, un refresh) :
    /// redéclenche le recomptage, qui ne voit que des données sauvegardées.
    @State private var saveTick = 0

    /// Signature bon marché des entrées du recomptage (sujets, rubriques, sauvegardes).
    private var matchSignature: [String] {
        topics.map { "\($0.id)|\($0.isEnabled)|\($0.keywords.joined(separator: ","))" }
            + subscriptions.map(\.feedID) + ["\(saveTick)"]
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                Label(settings.t("briefing"), systemImage: "sun.max")
                    .tag(FeedSelection.briefing)

                Label(settings.t("all_feeds"), systemImage: "square.stack.3d.up")
                    .tag(FeedSelection.all)

                Label {
                    HStack {
                        Text(settings.t("alerts"))
                        Spacer()
                        if alertsUnreadCount > 0 {
                            Text("\(alertsUnreadCount)")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.red))
                        }
                    }
                } icon: {
                    Image(systemName: "bell.badge")
                }
                .tag(FeedSelection.alerts)

                Label(settings.t("favorites"), systemImage: "star")
                    .tag(FeedSelection.favorites)
            }

            ForEach(subscribedBySource, id: \.source.id) { group in
                Section(group.source.name) {
                    ForEach(group.feeds) { feed in
                        Label(feed.title, systemImage: feed.symbol)
                            .tag(FeedSelection.feed(feed.id))
                    }
                }
            }

            if !hasSubscriptions {
                Section(settings.t("sections")) {
                    Text(settings.t("no_subscriptions"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(settings.t("app_name"))
        .task(id: matchSignature) {
            await recomputeAlertsUnreadCount()
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: ModelContext.didSave) {
                saveTick &+= 1
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showingManage = true
                } label: {
                    Label(settings.t("manage_sections"), systemImage: "slider.horizontal.3")
                }
                .help(settings.t("manage_sections"))
            }
        }
    }

    private func recomputeAlertsUnreadCount() async {
        let needles = MatchingEngine.activeNeedles(topics)
        guard !needles.isEmpty else { alertsUnreadCount = 0; return }
        // Regroupe les sauvegardes rapprochées (swipes successifs) en un seul recomptage.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let subs = Set(subscriptions.map(\.feedID))
        let container = modelContext.container
        let count = await Task.detached(priority: .utility) { () -> Int in
            let background = ModelContext(container)
            let rows = (try? background.fetch(FetchDescriptor<Article>(
                predicate: #Predicate { !$0.isRead }
            ))) ?? []
            return rows.filter {
                subs.contains($0.feedID)
                    && MatchingEngine.matches(title: $0.title, summary: $0.summary, needles: needles)
            }.count
        }.value
        guard !Task.isCancelled else { return }
        alertsUnreadCount = count
    }
}
