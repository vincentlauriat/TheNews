import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.modelContext) private var modelContext
    /// Observe les flux perso pour rafraîchir le catalogue en mémoire même quand un
    /// flux arrive par **sync iCloud** (et pas seulement par ajout local).
    @Query private var customFeeds: [CustomFeed]
    @State private var vm = FeedViewModel()
    @State private var router = NotificationRouter.shared
    @State private var feedSelection: FeedSelection? = .all
    @State private var selectedId: String?
    @State private var showingManage = false
    @State private var didStartInitialLoad = false
    #if os(iOS)
    private static let launchRefreshKey = "TheNews.lastLaunchRefreshAt"
    private static let launchRefreshInterval: TimeInterval = 15 * 60

    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isTabletop = false
    @State private var showingSettings = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var windowWidth: CGFloat = 0

    // Affiche en tente (iPhone Duo) : cf. `TentPostureDetector`, `TentBillboardSession`.
    @Environment(\.scenePhase) private var scenePhase
    @State private var tentDetector = TentPostureDetector()
    @State private var tentSession = TentBillboardSession()
    @State private var tentPool: [Article] = []
    /// Réévaluation à `pendingDeadline` quand la charnière ne publie plus rien (angle immobile).
    @State private var tentReevaluation: Task<Void, Never>?
    /// Chargement du lot à l'entrée en tente, annulé si la tente est quittée avant la fin.
    @State private var tentEntry: Task<Void, Never>?
    #endif

    var body: some View {
        splitView
        #if os(iOS)
        // Sur la vue partagée, au-dessus des barres d'outils : l'affiche couvre tout l'écran.
        .overlay {
            if tentSession.isShowing {
                TentBillboardView(
                    articles: tentPool,
                    onCurrentChange: { tentSession.show(articleID: $0) },
                    onTap: { if let id = tentSession.tap() { openArticleAnywhere(id) } }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: tentSession.isShowing)
        #endif
        .task { await loadInitialContentIfNeeded() }
        .task { await requestNotificationsIfNeeded() }
        .onOpenURL(perform: openWidgetLink)
        #if os(iOS)
        .task { await listenForWatchOpenRequests() }
        .tracksTabletopPosture(isTabletop: $isTabletop)   // iPhone Duo demi-plié → cf. ArticleDetailView
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            let previousWidth = windowWidth
            windowWidth = width
            if previousWidth == 0 {
                // Première mesure = lancement : la largeur est enfin connue.
                applyLayout(from: nil, to: layoutState)
            } else if posture == .unfolded,
                      (previousWidth >= ReaderLayout.threeColumnMinWidth) != (width >= ReaderLayout.threeColumnMinWidth) {
                // Redimensionnement iPad qui franchit le seuil des trois colonnes : la classe de
                // taille change avant la largeur, la décision prise alors l'a été sur l'ancienne.
                applyLayout(from: nil, to: layoutState)
            }
        }
        .onChange(of: layoutState) { old, new in applyLayout(from: old, to: new) }
        .modifier(TentHingeObserver(onSample: ingestTentSample))
        // Écran maintenu allumé seulement pendant l'affiche, app au premier plan.
        .onChange(of: tentSession.isShowing && scenePhase == .active, initial: true) { _, keepAwake in
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            // Retour au premier plan : la limite batterie a pu expirer en arrière-plan.
            case .active: updateTentSession()
            // Verrouillé / quitté : la posture peut changer sans qu'on reçoive d'échantillon
            // (refermé pendant le verrouillage). On oublie la tente — seule la charnière
            // pourra la redéclarer — pour ne jamais garder l'affiche ni l'écran allumé à tort.
            case .background: resetTent()
            default: break
            }
        }
        .task(id: tentSession.isShowing) {
            // Limite des 10 min sur batterie : vérifiée périodiquement tant que l'affiche est là.
            guard tentSession.isShowing else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                updateTentSession()
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: UIDevice.batteryStateDidChangeNotification) {
                updateTentSession()
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                updateTentSession()
            }
        }
        #endif
        #if os(macOS)
        .task { await runPeriodicRefresh() }
        #endif
        .onChange(of: feedSelection) { _, sel in
            let target = sel ?? .all
            // Garde-fou : si `vm.selection` correspond déjà à la cible (ex. `openDeepLink`
            // vient de la fixer de façon synchrone), ne relance pas `changeSelection` — ce
            // `Task` async remettrait `selectedArticle` à `nil` juste après la sélection.
            guard vm.selection != target else { return }
            Task { await vm.changeSelection(target, context: modelContext, lang: settings.effectiveLang) }
        }
        .onChange(of: customFeeds.map(\.id)) { _, _ in
            // Un flux perso a été ajouté/supprimé (localement ou par sync iCloud) :
            // recharge le catalogue en mémoire puis rafraîchit pour charger ses articles.
            CustomFeedStore(context: modelContext).reloadCatalog()
            Task { await vm.refresh(context: modelContext, lang: settings.effectiveLang) }
        }
        .onChange(of: selectedId) { _, id in
            // Garde : un swipe du pager a déjà sélectionné l'article (`vm.select`), puis
            // `selectedId` le suit (onChange ci-dessous) — sans ce garde, chaque swipe
            // sélectionnait deux fois et invalidait la vue et la liste une seconde fois.
            guard let id, vm.selectedArticle?.id != id,
                  let article = vm.articles.first(where: { $0.id == id }) else { return }
            vm.select(article)
        }
        .onChange(of: vm.selectedArticle?.id) { _, id in
            // Le swipe (pager iOS) change l'article : garde la liste synchronisée.
            if selectedId != id { selectedId = id }
        }
        .onChange(of: router.pending) { _, destination in
            guard let destination else { return }
            handle(destination)
            router.pending = nil
        }
        .alert(settings.t("error_title"), isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button(settings.t("ok")) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .sheet(isPresented: $showingManage) {
            NavigationStack {
                WatchSettingsView()
                    .environment(settings)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(settings.t("ok")) { showingManage = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 480)
            #endif
        }
        #if os(iOS)
        // Modale plutôt que la colonne détail du triptyque : en largeur compacte (iPhone), la
        // NavigationSplitView décide seule de la colonne visible d'après `selectedId` — le bouton
        // de synthèse remettait `selectedId = nil` pour désélectionner l'article, ce que le
        // système reprenait comme un retour arrière et empêchait d'afficher le détail (bouton IA
        // qui ne « faisait rien » sur iPhone). La modale est indépendante de cet état de colonne.
        .sheet(isPresented: Binding(
            get: { vm.showingDigest },
            set: { if !$0 { vm.showingDigest = false } }
        )) {
            NavigationStack {
                DigestDetailView(vm: vm)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(settings.t("cancel")) { vm.showingDigest = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView()
                    .environment(settings)
                    .navigationTitle(settings.t("settings_title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(settings.t("ok")) { showingSettings = false }
                        }
                    }
            }
        }
        #endif
    }

    // MARK: - Disposition

    /// Sur macOS, le Briefing remplace le panneau liste + détail par un écran
    /// éditorial en pleine largeur (`BriefingEditorialView`) — la sidebar reste
    /// affichée, mais il n'y a plus de sélection d'article à faire, donc plus
    /// de colonne « content » à 3 volets. Les autres rubriques (et iOS, où le
    /// Briefing reste une liste comme les autres) gardent le triptyque habituel.
    @ViewBuilder
    private var splitView: some View {
        #if os(macOS)
        if feedSelection == .briefing {
            NavigationSplitView {
                sidebar
            } detail: {
                if vm.showingDigest {
                    DigestDetailView(vm: vm)
                } else {
                    BriefingEditorialView(vm: vm)
                }
            }
        } else if feedSelection == .alerts {
            // Écran Alertes fusionné (liste + gestion des sujets de veille) : toujours en
            // triptyque, indépendamment du mode carte (cf. `AlertsView`, décision assumée).
            NavigationSplitView {
                sidebar
            } content: {
                AlertsView(vm: vm, selectedId: $selectedId)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
            } detail: {
                if vm.showingDigest {
                    DigestDetailView(vm: vm)
                } else if let article = vm.selectedArticle {
                    ArticleDetailView(article: article)
                } else {
                    EmptySelectionView()
                }
            }
        } else if settings.articleDisplayMode == .card {
            // Mode carte : pas de panneau de lecture séparé — la grille de cartes
            // occupe toute la largeur (comme le Briefing), le tap ouvre l'article
            // directement au lieu de le sélectionner (cf. ArticleListView).
            NavigationSplitView {
                sidebar
            } detail: {
                if vm.showingDigest {
                    DigestDetailView(vm: vm)
                } else {
                    ArticleListView(vm: vm, selectedId: $selectedId)
                }
            }
        } else {
            NavigationSplitView {
                sidebar
            } content: {
                ArticleListView(vm: vm, selectedId: $selectedId)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
            } detail: {
                if vm.showingDigest {
                    DigestDetailView(vm: vm)
                } else if let article = vm.selectedArticle {
                    ArticleDetailView(article: article)
                } else {
                    EmptySelectionView()
                }
            }
        }
        #else
        // Une seule structure quelle que soit la taille (cf. `ReaderLayout`) : plier / déplier
        // l'iPhone Duo ne change que les bindings de visibilité, jamais l'arbre de vues.
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn
        ) {
            sidebar
        } content: {
            if feedSelection == .alerts {
                AlertsView(vm: vm, selectedId: $selectedId)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
            } else {
                ArticleListView(vm: vm, selectedId: $selectedId)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 460)
            }
        } detail: {
            // Le pager en premier et indépendant de la taille : plier / déplier ne doit jamais
            // le recréer (perte de la page en cours). `TabletopSplit` le garde en premier enfant
            // dans toutes les postures (demi-plié : volet haut, pavé de commande dessous ;
            // sinon : toute la hauteur). Seul le contenu « sans article » dépend de la posture :
            // page pleine largeur une fois déplié, accueil demi-plié, sinon l'invite habituelle.
            if let selected = vm.selectedArticle {
                TabletopSplit {
                    ArticlePagerView(vm: vm)   // swipe horizontal entre articles
                        .toolbar {
                            // Demi-plié aussi : seul chemin vers l'accueil (« une » + titres).
                            // Pas en Alertes : fermer n'y mène à aucun accueil (colonnes inchangées).
                            if showsPage || wantsTabletopHome {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button {
                                        closeArticle()
                                    } label: {
                                        Label(vm.title(settings.t), systemImage: "chevron.backward")
                                            .labelStyle(.titleAndIcon)
                                    }
                                }
                            }
                        }
                } lower: {
                    TabletopPadView(vm: vm, article: selected, onOpenAnywhere: openArticleAnywhere)
                }
            } else if showsPage {
                if feedSelection == .briefing {
                    BriefingEditorialView(vm: vm, onOpen: openFromPage)
                } else {
                    ArticleCardPageView(vm: vm, onOpen: openFromPage)
                }
            } else if showsTabletopHome {
                TabletopHomeView(vm: vm, onOpen: openArticleAnywhere)
            } else {
                EmptySelectionView()
            }
        }
        #endif
    }

    #if os(iOS)
    private var posture: ReaderLayout.Posture {
        ReaderLayout.posture(
            horizontal: horizontalSizeClass == .regular ? .regular : .compact,
            vertical: verticalSizeClass == .regular ? .regular : .compact,
            isTabletop: isTabletop
        )
    }

    /// Pliage / dépliage / demi-pliage (iPhone Duo) ou redimensionnement (iPad) : déplié, liste
    /// + lecteur ; plié paysage, comportement système ; demi-plié, lecteur sur les deux écrans ;
    /// plié portrait, on reste sur l'article ouvert au lieu de revenir à la liste.
    /// Le Briefing et le mode carte se lisent en page pleine largeur une fois déplié (comme sur
    /// macOS). Les Alertes gardent leur liste dédiée.
    private var wantsPage: Bool {
        feedSelection == .briefing || (feedSelection != .alerts && settings.articleDisplayMode == .card)
    }

    private var showsPage: Bool { ReaderLayout.showsPage(posture: posture, wantsPage: wantsPage) }

    /// Demi-plié hors Alertes : sans article ouvert, l'accueil (« une » + titres) prend les deux
    /// écrans (lecteur seul). Faux à plat, pour ne rien changer hors demi-pliage.
    private var wantsTabletopHome: Bool { posture == .tabletop && feedSelection != .alerts }

    private var showsTabletopHome: Bool {
        ReaderLayout.showsTabletopHome(
            posture: posture, isAlerts: feedSelection == .alerts, hasSelection: vm.selectedArticle != nil
        )
    }

    private struct LayoutState: Equatable {
        var posture: ReaderLayout.Posture
        var wantsPage: Bool
        var wantsTabletopHome: Bool
    }

    private var layoutState: LayoutState {
        LayoutState(posture: posture, wantsPage: wantsPage, wantsTabletopHome: wantsTabletopHome)
    }

    /// Changement de posture (pliage / dépliage / demi-pliage de l'iPhone Duo, redimensionnement
    /// iPad) ou de mode de lecture (Briefing, mode carte) : déplié, liste + lecteur ou page
    /// pleine largeur ; plié paysage, comportement système ; demi-plié, lecteur sur les deux
    /// écrans ; plié portrait, on reste sur l'article ouvert, sinon sur la liste.
    private func applyLayout(from: LayoutState?, to: LayoutState) {
        guard windowWidth > 0 else { return }   // lancement : attendre la première mesure
        // Changement de rubrique dans la même posture (ex. demi-plié → Alertes) : la sélection
        // ne sera vidée qu'ensuite, de façon asynchrone ; on décide comme si elle l'était déjà.
        let sectionChanged = from != nil && from?.posture == to.posture
            && (from?.wantsTabletopHome != to.wantsTabletopHome)
        let hasSelection = vm.selectedArticle != nil && !sectionChanged
        if let columns = ReaderLayout.columnsOnTransition(
            from: from?.posture, to: to.posture,
            wantedPage: from?.wantsPage ?? false, wantsPage: to.wantsPage,
            wantedTabletopHome: from?.wantsTabletopHome ?? false, wantsTabletopHome: to.wantsTabletopHome,
            windowWidth: windowWidth, hasSelection: hasSelection
        ) {
            switch columns {
            case .all: columnVisibility = .all
            case .listAndReader: columnVisibility = .doubleColumn
            case .readerOnly: columnVisibility = .detailOnly
            case .system: columnVisibility = .automatic
            }
        }
        switch ReaderLayout.compactColumnAfterFolding(from: from?.posture, to: to.posture, hasSelection: hasSelection) {
        case .reader: preferredCompactColumn = .detail
        case .list: preferredCompactColumn = .content
        case .sidebar: preferredCompactColumn = .sidebar
        case nil: break
        }
    }

    /// Tap sur une carte de la page : l'article s'ouvre dans le lecteur (pager), à la place de
    /// la page ; le bouton retour de la barre y ramène.
    private func openFromPage(_ article: Article) {
        selectedId = article.id
        vm.select(article)
    }

    private func closeArticle() {
        vm.selectedArticle = nil
        selectedId = nil
    }

    // MARK: - Affiche en tente (iPhone Duo)

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Échantillon de charnière : alimente le détecteur, applique un éventuel changement de
    /// posture, puis programme la réévaluation (l'angle immobile ne publie plus d'événement).
    private func ingestTentSample(_ hinge: TentHinge, angle: Double) {
        let wasTent = tentDetector.isTent
        _ = tentDetector.ingest(hinge, angle: angle, at: Self.uptime)
        tentPostureChanged(from: wasTent)

        tentReevaluation?.cancel()
        tentReevaluation = nil
        guard !tentDetector.isTent, let deadline = tentDetector.pendingDeadline else { return }
        tentReevaluation = Task {
            try? await Task.sleep(for: .seconds(max(0, deadline - Self.uptime)))
            guard !Task.isCancelled else { return }
            let wasTent = tentDetector.isTent
            _ = tentDetector.reevaluate(at: Self.uptime)
            tentPostureChanged(from: wasTent)
        }
    }

    private func tentPostureChanged(from wasTent: Bool) {
        switch (wasTent, tentDetector.isTent) {
        case (false, true): enterTent()
        case (true, false): exitTent()
        default: break
        }
    }

    /// Entrée en tente : lot d'articles chargé hors du MainActor (cf. `TentBillboardPool`), puis
    /// décision de la session — seulement si la tente n'a pas été quittée pendant le chargement.
    private func enterTent() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        tentEntry?.cancel()
        tentEntry = Task {
            let feedIDs = (try? SubscriptionStore(context: modelContext).subscribedFeedIDs()) ?? []
            let pool = await TentBillboardPool.load(feedIDs: feedIDs, container: modelContext.container)
            guard !Task.isCancelled, tentDetector.isTent else { return }
            tentPool = pool
            tentSession.enterTent(
                at: Self.uptime, mode: settings.tentBillboardMode, power: tentPower, poolIsEmpty: pool.isEmpty
            )
        }
    }

    /// Sortie de tente (refermé en main ou ouvert) : ouvre l'article affiché s'il l'a été assez
    /// longtemps (cf. `TentBillboardSession.exitTent`).
    private func exitTent() {
        tentEntry?.cancel()
        tentEntry = nil
        let id = tentSession.exitTent(at: Self.uptime)
        UIDevice.current.isBatteryMonitoringEnabled = false
        tentPool = []
        if let id { openArticleAnywhere(id) }
    }

    /// Abandon silencieux de la tente (passage en arrière-plan) : aucun article ouvert.
    private func resetTent() {
        tentReevaluation?.cancel()
        tentReevaluation = nil
        tentEntry?.cancel()
        tentEntry = nil
        tentDetector = TentPostureDetector()
        tentSession = TentBillboardSession()
        tentPool = []
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private var tentPower: TentPower {
        let state = UIDevice.current.batteryState
        return TentPower(
            charging: state == .charging || state == .full,
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    private func updateTentSession() {
        tentSession.update(at: Self.uptime, mode: settings.tentBillboardMode, power: tentPower)
    }

    /// Tap ou sortie de tente, puce « Aussi couvert par » du pavé demi-plié : même chemin qu'une
    /// notification (`handle(.article)`), plus le lecteur forcé — refermer en main ne change
    /// pas la posture, `applyLayout` ne passerait pas.
    /// Article purgé entretemps : pas de plantage ni de lecteur vide, mais la portée passe sur
    /// « Tous » (`openDeepLink` recharge avant de constater l'absence).
    private func openArticleAnywhere(_ id: String) {
        vm.openDeepLink(articleID: id, context: modelContext)
        feedSelection = .all
        // Pas de lecteur vide si l'article n'a pas été trouvé.
        if vm.selectedArticle?.id == id { preferredCompactColumn = .detail }
    }
    #endif

    private var sidebar: some View {
        FeedsSidebarView(selection: $feedSelection, showingManage: $showingManage)
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
            #if os(iOS)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(settings.t("settings_title"))
                }
            }
            #endif
    }

    // MARK: - Chargement initial

    /// Affiche d'abord le cache local. Sur iOS, le refresh réseau est différé et limité
    /// aux lancements où les données n'ont pas déjà été rafraîchies récemment.
    private func loadInitialContentIfNeeded() async {
        guard !didStartInitialLoad else { return }
        didStartInitialLoad = true
        vm.loadCached(context: modelContext)
        await Task.yield()
        #if os(iOS)
        guard shouldRefreshOnLaunch() else { return }
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        #endif
        await vm.refresh(context: modelContext, lang: settings.effectiveLang)
        #if os(iOS)
        if vm.errorMessage == nil { Self.recordLaunchRefresh() }
        #endif
    }

    #if os(iOS)
    private func shouldRefreshOnLaunch() -> Bool {
        guard let lastRefresh = UserDefaults.standard.object(forKey: Self.launchRefreshKey) as? Date else {
            return true
        }
        return Date().timeIntervalSince(lastRefresh) >= Self.launchRefreshInterval
    }

    private static func recordLaunchRefresh() {
        UserDefaults.standard.set(Date(), forKey: launchRefreshKey)
    }
    #endif

    // MARK: - Notifications & rafraîchissement

    #if os(iOS)
    private func listenForWatchOpenRequests() async {
        for await notification in NotificationCenter.default.notifications(named: WatchFeedSync.openURLRequestedNotification) {
            guard let url = notification.userInfo?[WatchFeedSync.openURLUserInfoKey] as? URL else { continue }
            openURL(url)
        }
    }
    #endif

    /// Demande l'autorisation de notifier au premier lancement (si indéterminée).
    private func requestNotificationsIfNeeded() async {
        await NotificationService.shared.refreshStatus()
        if NotificationService.shared.status == .notDetermined {
            await NotificationService.shared.requestAuthorization()
        }
        // (Re)programme le briefing quotidien selon les réglages persistés.
        await NotificationService.shared.scheduleDailyBriefing(
            enabled: settings.briefingEnabled,
            hour: settings.briefingHour
        )
    }

    /// Tap sur un titre du widget (`thenews://article?id=…`) : même chemin qu'une notification.
    private func openWidgetLink(_ url: URL) {
        guard let id = WidgetLink.articleID(from: url) else { return }
        #if os(iOS)
        openArticleAnywhere(id)   // force aussi le lecteur en largeur compacte
        #else
        handle(.article(id: id))
        #endif
    }

    /// Route un tap de notification vers sa destination (article précis ou écran Alertes).
    private func handle(_ destination: NotificationDestination) {
        switch destination {
        case .article(let id):
            vm.openDeepLink(articleID: id, context: modelContext)
            // Aligne la sidebar sur la nouvelle portée. Sans risque de course : `vm.selection`
            // est déjà `.all` (fixé de façon synchrone par `openDeepLink`), donc le garde-fou
            // sur `.onChange(of: feedSelection)` empêche `changeSelection` de rejouer et
            // d'écraser `selectedArticle`.
            feedSelection = .all
        case .alerts:
            vm.showingDigest = false
            if feedSelection == .alerts {
                // Déjà sur l'écran Alertes : valeur inchangée, `.onChange` ne se déclenche
                // pas — force explicitement un rechargement pour voir les nouveaux matches.
                Task { await vm.changeSelection(.alerts, context: modelContext, lang: settings.effectiveLang) }
            } else {
                feedSelection = .alerts
            }
        }
    }

    #if os(macOS)
    /// Rafraîchit périodiquement les flux tant que la fenêtre est ouverte (macOS n'a
    /// pas de `BGTaskScheduler` ; l'app tourne, donc une boucle légère suffit).
    private func runPeriodicRefresh() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1800)) // 30 min
            guard !Task.isCancelled else { break }
            await RefreshEngine.run(container: modelContext.container, notify: true)
            await vm.refresh(context: modelContext, lang: settings.effectiveLang)
        }
    }
    #endif
}

#if os(iOS)
/// Transmet chaque échantillon de charnière (statut + angle en radians) à `ContentView`, qui le
/// donne à `TentPostureDetector`. Mêmes gardes que `FoldPosture.observingHinge` : sans le SDK
/// iOS 27.1 (CI, Xcode 26) ou sur un appareil sans charnière, rien n'est observé.
private struct TentHingeObserver: ViewModifier {
    let onSample: (TentHinge, Double) -> Void

    func body(content: Content) -> some View {
        observingTentHinge(content)
    }

    @ViewBuilder
    private func observingTentHinge(_ view: some View) -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            view.onHingeChange { _, context in
                let hinge = context.hinge
                let status: TentHinge = switch hinge?.status {
                case .some(.closed): .closed
                case .some(.partiallyOpen): .partiallyOpen
                case .some(.fullyOpen): .fullyOpen
                default: .unknown
                }
                onSample(status, hinge?.angle.radians ?? 0)
            }
        } else {
            view
        }
        #else
        view
        #endif
    }
}
#endif
