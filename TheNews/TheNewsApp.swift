import SwiftUI
import SwiftData
import AppIntents
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import BackgroundTasks
#endif

@main
struct TheNewsApp: App {
    @State private var settings = AppSettings()
    @Environment(\.scenePhase) private var scenePhase

    /// Identifiant de la tâche de rafraîchissement en fond (iOS).
    /// Doit être déclaré dans `BGTaskSchedulerPermittedIdentifiers` (Info-iOS.plist).
    static let refreshTaskID = "fr.vincentlauriat.thenews.refresh"

    /// Conteneur SwiftData partagé. `cloudKitDatabase: .automatic` active la **sync
    /// iCloud** dès que l'app dispose de l'entitlement CloudKit (build signé) ; sinon
    /// il reste local (ex. build de dev macOS non signé) — pas de crash.
    let modelContainer: ModelContainer = {
        do {
            let schema = Schema([Article.self, FeedSubscription.self, WatchTopic.self, CustomFeed.self])
            let config = ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
            return try ModelContainer(for: schema, configurations: config)
        } catch {
            fatalError("Impossible d'initialiser SwiftData : \(error)")
        }
    }()

    /// Assigné ici plutôt que dans un `.task` sur `ContentView` pour éliminer la fenêtre de
    /// course au cold-start-via-notification (iOS) : `App.init()` s'exécute sur le main thread
    /// avant la construction de la première scène, alors qu'un `.task` attend le premier rendu
    /// de la vue, donc au moins un tour de run loop de plus.
    init() {
        NotificationService.shared.configureDelegate()
        #if os(iOS)
        WatchFeedSync.shared.activate()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(settings)
                .preferredColorScheme(settings.appearance.colorScheme)
                #if os(macOS)
                .task { _ = SparkleUpdater.shared }
                .task { ScreenSaverInstaller.installOrUpdateIfNeeded() }
                // Lien du widget : ouvert dans la fenêtre existante plutôt qu'une nouvelle.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
        }
        .modelContainer(modelContainer)
        #if os(macOS)
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 960, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appInfo) {
                Button(settings.t("about_app")) { Self.showAboutPanel() }
            }
            CommandGroup(after: .appInfo) {
                Button(settings.t("check_for_updates")) { SparkleUpdater.shared.checkForUpdates() }
            }
        }
        #endif
        #if os(iOS)
        // Tâche de fond iOS : rafraîchit les flux et notifie, puis se replanifie.
        .backgroundTask(.appRefresh(Self.refreshTaskID)) {
            await RefreshEngine.run(container: modelContainer, notify: true)
            await Self.scheduleAppRefresh()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await Self.scheduleAppRefresh() } }
        }
        #endif

        // Réglages via la scène native macOS (⌘,). Sur iOS, les réglages sont
        // présentés en feuille depuis `ContentView` (pas de scène `Settings`).
        #if os(macOS)
        Settings {
            SettingsView()
                .environment(settings)
        }
        #endif
    }

    #if os(macOS)
    /// Panneau « À propos » standard, enrichi d'une signature cliquable.
    ///
    /// `orderFrontStandardAboutPanel` rend l'option `.credits` comme texte attribué :
    /// c'est le seul champ du panneau natif qui accepte un lien actif. La signature
    /// reste en anglais et non traduite — c'est une signature d'auteur, pas du
    /// texte d'interface.
    static func showAboutPanel() {
        let signature = "Made with Love by Vincent Lauriat"
        let credits = NSMutableAttributedString(
            string: signature,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        if let site = URL(string: "https://lauriat.fr") {
            credits.addAttribute(
                .link,
                value: site,
                range: (signature as NSString).range(of: "Vincent Lauriat")
            )
        }
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
    #endif

    #if os(iOS)
    /// Planifie la prochaine exécution en fond (au plus tôt dans ~1 h).
    static func scheduleAppRefresh() async {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
    #endif
}
