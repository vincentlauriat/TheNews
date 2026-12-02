# Architecture

Application SwiftUI **à codebase unique partagé** entre les cibles macOS et iOS/iPadOS. Les différences de plateforme sont gérées par des blocs `#if os(macOS)` / `#if os(iOS)`, jamais par duplication de fichiers. TheNews est **multi-sources** : il agrège plusieurs journaux (Le Monde, Les Echos, L'Opinion, Calipia, Numerama) dans une même interface. Deux compagnons **autonomes** (watchOS, tvOS) réutilisent une partie de ce codebase (`Source`/`Feed`/`RSSService`/`RSSParser`) sans SwiftData ni CloudKit — voir leurs sections dédiées plus bas.

## Vue d'ensemble

```
                    ┌─────────────────────────┐
                    │       TheNewsApp        │  @main — Scene(s) + .modelContainer
                    │ (WindowGroup + Settings) │
                    └────────────┬────────────┘
                       .environment(AppSettings)
                       .modelContext (SwiftData)
                    ┌────────────▼────────────┐
                    │       ContentView       │  NavigationSplitView
                    │   sidebar  ┆   detail    │
                    └─────┬──────┴──────┬──────┘
                          │             │
              ┌───────────▼───┐  ┌──────▼──────────────┐
              │ ArticleListV. │  │  ArticleDetailView  │
              │  (sections)   │  │  EmptySelectionV.   │
              └───────┬───────┘  └─────────────────────┘
                      │ @Bindable
              ┌───────▼──────────┐        ┌──────────────────────────┐
              │  FeedViewModel   │───────▶│ RSSService → RSSParser    │  réseau + parsing
              │ @Observable/Main │        │ FeedStore (dédup SwiftData)│
              └───────┬──────────┘        └────────────┬─────────────┘
                      │                                │
              ┌───────▼───────────────┐        ┌───────▼────────┐
              │ Feed / Source          │  catal.│ Article (@Model)│  SwiftData persisté
              │ catalog = ΣΣ sources   │        └────────────────┘
              └────────────────────────┘
```

## Couches

| Couche | Rôle | Fichiers |
|---|---|---|
| **App** | Points d'entrée, scènes, injection de `AppSettings` + `.modelContainer` | `TheNewsApp.swift` |
| **Views** | SwiftUI pur, aucune logique réseau | `Views/Article*.swift` (dont `ArticlePagerView`, swipe iOS), `ContentView.swift`, `FeedsSidebarView.swift` |
| **ViewModels** | État observable `@MainActor`, orchestration fetch/persist | `ViewModels/FeedViewModel.swift` |
| **Models** | Catalogue multi-sources (`Source`, `Feed`) + entité persistée (`Article` SwiftData) | `Models/*.swift` |
| **Services** | Réseau + parsing + persistance RSS, Keychain | `Services/RSS*.swift`, `FeedStore.swift`, `Keychain.swift` |
| **Localization** | Réglages persistés + traduction | `Localization/*.swift` |

## Modèle multi-sources

Le cœur du « mix » tient dans deux fichiers, sans toucher aux services :

- `Source.all = [.leMonde, .lesEchos]` — la liste ordonnée des journaux agrégés.
- `Feed.catalog = leMondeCatalog + lesEchosCatalog` — concaténation des catalogues. Chaque `Feed.id`
  porte le préfixe de sa source (`lemonde.economie`, `lesechos.finance`), ce qui garantit l'unicité
  inter-sources et permet à `Feed.byID` / `SubscriptionStore` de rester agnostiques.
- `Feed.bySource` — le catalogue regroupé par `Source`, consommé par la **sidebar** et l'**écran de
  gestion** qui affichent une section par journal.

Aucun service n'a de connaissance de la source : `RSSService`/`RSSParser`/`FeedStore` opèrent sur un
`Feed` quelconque ; la déduplication `Article` par `id` (guid) reste valable car les guid sont uniques
par flux. Le fetch « Tous les articles » lance en parallèle toutes les rubriques abonnées, quel que
soit leur journal.

### Catalogue dynamique (sources RSS personnalisées)

Le catalogue n'est plus figé : `Feed.catalog = builtInCatalog + customCatalog`.

- `builtInCatalog` — les journaux fournis (Le Monde, Les Echos, L'Opinion, Calipia, Numerama), statiques en code.
- `customCatalog` — cache des flux ajoutés par l'utilisateur, dérivé du modèle SwiftData `CustomFeed`.
  `CustomFeedStore.reloadCatalog()` le reconstruit depuis la base au démarrage (`FeedViewModel.load`,
  `RefreshEngine.run`) et après chaque ajout/suppression. Tous les consommateurs du catalogue étant
  `@MainActor`, ce cache statique est muté sur le seul `MainActor`.
- Les flux perso sont rattachés à la pseudo-source `Source.custom` (« Mes flux »), donc regroupés
  automatiquement par `Feed.bySource` comme n'importe quel journal — sidebar et gestion inchangées.
- À l'ajout, `CustomFeedStore.validate(urlString:)` sonde l'URL (fetch + parse ≥ 1 article) avant
  de persister ; le nouveau flux est abonné aussitôt pour apparaître dans la sidebar.

### Regroupement cross-source (« Aussi couvert par… »)

`RelatedArticlesEngine` (`@MainActor`) détecte les articles de **sources différentes** traitant le
**même sujet**, entièrement on-device :

1. `tokens(_:)` — normalise (via `MatchingEngine.normalize`, insensible casse/accents) puis extrait les
   mots significatifs (≥ 4 lettres, hors liste de mots vides fr/en).
2. `similarity(_:_:)` — similarité de **Jaccard** entre les deux ensembles de mots, avec un plancher de
   2 mots forts en commun pour éviter les faux positifs.
3. `related(to:context:)` — parmi les articles récents (fenêtre de N jours), garde ceux d'une **autre
   source** dont le score dépasse le seuil, triés par pertinence.

Validé sur cas réels : « Crédit Agricole / Banco BPM » (Les Echos ↔ Le Monde) → score 0.27, regroupé ;
« Crédit Agricole ↔ incendies » → 0.0, écarté. Affiché en bas de `ArticleDetailView`.

### Briefing quotidien (« résumé du jour »)

`BriefingEngine.today(context:)` (`@MainActor`) produit une sélection condensée : articles des
dernières 24 h parmi les rubriques suivies, **priorité aux correspondances de veille**, puis
**déduplication cross-source** (réutilise `RelatedArticlesEngine.similarity` avec un seuil élevé pour
ne garder qu'un article par sujet). Exposé comme portée `FeedSelection.briefing` (entrée « Briefing »
en tête de sidebar), rendu par la liste standard. Une **notification quotidienne** répétée est
programmée par `NotificationService.scheduleDailyBriefing(enabled:hour:)`
(`UNCalendarNotificationTrigger`), pilotée par les réglages persistés `briefingEnabled` / `briefingHour`
(reprogrammée au démarrage et à chaque changement de réglage).

### Intelligence artificielle on-device (Foundation Models)

Quatre fonctionnalités s'appuient sur **Apple Intelligence** (`FoundationModels`, iOS 26/macOS 26+),
toutes selon le même patron : `#if canImport(FoundationModels)` + `#available(iOS 26.0, macOS
26.0, *)` + `SystemLanguageModel.default.availability == .available`, avec un **repli sans IA**
systématique si le framework ou le modèle n'est pas disponible (device non compatible, Apple
Intelligence désactivé, région non supportée…) — zéro dépendance dure, l'app reste utilisable
partout.

- **Synthèse de liste** (`ArticleSummarizer.digest`) — dégage les grands thèmes d'une liste
  d'articles affichés (titre + chapô), selon longueur/format/ton/nombre d'articles configurables
  (réglages). Repli sans IA : les premiers titres en puces.
  ⚠️ Le petit modèle on-device suit assez mal les consignes de mise en forme quand elles ne sont
  données qu'en `instructions` (system prompt) — comportement classique des petits modèles
  embarqués. `digest` répète donc la consigne dans le **prompt utilisateur** lui-même, et surtout
  **impose déterministiquement** en Swift (`normalize`) la forme (puces/paragraphe) et le nombre
  de thèmes après génération, plutôt que de dépendre de l'adhérence du modèle. Le **ton**
  (neutre/explicatif/dépêche) reste best-effort — trop subjectif pour un post-traitement fiable.
- **Matching sémantique des sujets de veille** (`SemanticMatchingEngine`) — 2ᵉ passe, en
  complément du matching lexical de `MatchingEngine` (substring), sur les articles **non
  matchés** par mots-clés : capte les paraphrases/synonymes (« réchauffement climatique » pour un
  sujet « écologie »). Sortie structurée (`@Generable`) plutôt que texte libre à parser. Portée à
  `.alerts` uniquement, articles récents (3 j, borné à 40 candidats), **cache mémoire** par id
  d'article (jamais réévalué deux fois dans la session). Réglage `smartAlertsEnabled` (off par
  défaut), visible uniquement si `ArticleSummarizer.aiAvailable`.
- **Résumé auto pour flux sans chapô** (`ArticleSummarizer.oneLiner` + `Article.aiSummary`) — le
  flux RSS ne fournit parfois aucune `<description>` ; génère un résumé court **à partir du titre
  seul** (le RSS n'a pas le corps de l'article), à la demande (`.task` à l'affichage de la carte),
  dans `BriefingEditorialView` (macOS). Stocké dans un champ SwiftData **séparé** de `summary`
  (`Article.displaySummary`/`summaryIsGenerated`) pour ne jamais laisser croire que c'est le chapô
  du journal — affiché avec la mention « Résumé généré par IA ».
- **Recherche en langage naturel** (`SmartSearchEngine.expand`) — soumettre le champ de recherche
  (Entrée) étend la requête en mots-clés (`@Generable`, **pas** de tool-calling : le modèle n'a
  jamais accès à la liste réelle des articles, donc aucun risque d'halluciner un article
  inexistant) ; le filtrage réel reste un test de sous-chaîne classique côté Swift
  (`FeedViewModel.filtered`). La frappe normale garde le comportement substring inchangé.

`MatchingEngine`/`RelatedArticlesEngine` restent volontairement **lexicaux** (Jaccard, aucune
dépendance à `FoundationModels`) : ils sont partagés tels quels avec les cibles Watch/TV/
ScreenSaver, qui n'ont pas ce framework.

⚠️ **Bouton de synthèse cassé sur iPhone (compact width)** — `NavigationSplitView`, en largeur
compacte, décide seule de la colonne visible d'après la sélection (`selectedId`) de la `List` du
triptyque. Le bouton de synthèse désélectionnait l'article courant (`selectedId = nil`) pour
afficher le détail sur la synthèse plutôt que sur l'article — le système interprétait ça comme un
retour arrière plutôt qu'une avancée vers le détail, et le bouton ne « faisait rien » à l'œil. Un
premier essai (`preferredCompactColumn` piloté manuellement) n'a pas suffi : le système semblait
reprendre la main dès que `selectedId` restait `nil`. Fix retenu : sur iOS, la synthèse s'ouvre en
**modale** (`.sheet` sur `vm.showingDigest`), complètement indépendante de l'état des colonnes du
triptyque. Sur macOS (largeur régulière, colonnes toujours visibles), la colonne détail suffit —
`BriefingEditorialView` (écran Briefing plein écran, sans colonne liste séparée) bascule vers
`DigestDetailView` à la place d'elle-même quand une synthèse est active.

### Widget d'écran d'accueil (WidgetKit, iOS)

Cible d'extension `TheNewsWidgetExtension` séparée, reliée à l'app par un **App Group**
(`group.fr.vincentlauriat.thenews`) — pas de SwiftData partagé entre cibles :

- `WidgetSnapshot` (`Codable`, dans `TheNews/Shared/`, compilé dans les deux cibles) : liste réduite
  d'articles + horodatage, lue/écrite via `WidgetSnapshotStore` dans le container de l'App Group.
- Côté app, `WidgetPublisher.publish(context:)` reprend la sélection du briefing, écrit le snapshot et
  appelle `WidgetCenter.reloadAllTimelines()` après chaque rafraîchissement (`FeedViewModel.refresh`,
  `RefreshEngine.run`).
- Côté widget, `TheNewsProvider` (TimelineProvider) lit le snapshot ; `TheNewsWidgetView` s'adapte aux
  tailles small/medium/large.
- Le build **simulateur non signé** n'applique pas l'entitlement App Group (write = no-op) ; le build
  **signé** (device) provisionne l'App Group automatiquement — vérifié sur l'appareil.

### App compagnon Apple TV (tvOS, synchronisé iCloud — E2)

Cible `TheNewsTV`. Depuis la Phase E2 (2026-07-06), **mêmes modèles SwiftData + même sync CloudKit**
que macOS/iOS (`iCloud.fr.vincentlauriat.thenews`) : mêmes abonnements, favoris et flux perso
apparaissent sur la TV. Choix assumé (Vincent) : une version « lite » autonome d'abord (E1, fetch RSS
direct, sans SwiftData), puis cette bascule complète (E2) — voir `PLAN.md` Phase E. Entitlement dédié
`TheNewsTV/TheNewsTV.entitlements` (icloud-services + icloud-container-identifiers ; pas d'App Group,
pas de widget sur TV).

- **Écran d'accueil** (`TVFeedView`) : Briefing + Tous les articles en tête, puis les rubriques
  **abonnées** groupées par source (`@Query` sur `FeedSubscription` + `Feed.bySource`, même pattern
  que `FeedsSidebarView` macOS/iOS). ⚠️ Changement de comportement assumé par rapport à l'E1 : la TV
  n'affiche plus tout `Feed.bySource`/`builtInCatalog` mais uniquement ce qui est réellement abonné
  ailleurs (Mac/iPhone) — reflète l'intention de PLAN.md (« mêmes abonnements »), au prix de ne rien
  montrer tant qu'aucun abonnement n'a synchronisé (message explicite affiché dans ce cas).
- **`TVRefreshEngine`** : version allégée de `RefreshEngine` (macOS/iOS) — ingère les rubriques
  abonnées dans SwiftData via `FeedStore`/`SubscriptionStore`/`CustomFeedStore`, sans notifications
  ni publication widget (non pertinentes sur tvOS). Déclenché au lancement de l'app et à chaque
  `.task`/`.refreshable` d'écran (lecture du cache local immédiate, réseau en tâche de fond).
- **`TVArticleSelection`** navigue par **identifiants** (`[String]` + index), pas par instances
  `Article` SwiftData — reste `Hashable` simple pour la navigation par valeur, et cohérent avec le
  pattern de sélection par id déjà utilisé côté macOS/iOS (`FeedsSidebarView`/`ArticleListView`,
  `selection: $selectedId as String?`) plutôt que par objet.
- **Briefing** (`TVBriefingView`) réutilise directement `BriefingEngine.today(context:)` — la même
  logique de dédup cross-source par similarité de Jaccard que macOS/iOS, plus de réimplémentation
  locale (existait en E1 faute de SwiftData sur cette cible).
- **Lu/non-lu** : `article.isRead` **persisté** (SwiftData, synchronisé iCloud) — remplace
  `TVReadStore` (en mémoire, supprimé). Mêmes codes visuels (pastille + titre en gras).
  ⚠️ Le piège tvOS reste le même qu'en E1, indépendant de la source des données : marquer un article
  lu **mute un état observé par l'écran-liste encore vivant sous la pile de navigation** ; le faire de
  façon synchrone dans `onAppear`, pendant l'animation de poussée d'écran, fait **rebondir
  immédiatement** vers la liste sur tvOS. Fix inchangé : `.task(id:)` + court délai, pour ne toucher
  l'état partagé qu'une fois la transition terminée.
- **`AppLocale`** : miroir minimal (`TVAppLocale.swift`, un seul `static var identifier`) plutôt que
  d'embarquer tout `Localization/Localization.swift` — requis uniquement parce que `Article.
  dateFormatted` (modèle partagé) le référence, non utilisé par l'UI tvOS qui formate ses dates
  elle-même.
- **Non testé côté agent** : la sync réelle nécessite un compte iCloud connecté (absent du
  simulateur — confirmé sans crash, repli local, `CKAccountStatusNoAccount` dans les logs, exactement
  le comportement documenté pour macOS/iOS sans entitlement actif). Validation sur Apple TV physique
  avec le même compte iCloud que Mac/iPhone : à faire par Vincent.
- **Navigation télécommande** dans le détail (`TVArticleDetailView`) : gauche/droite = article
  suivant/précédent (`onMoveCommand`), haut/bas = défilement du contenu. ⚠️ tvOS pilote le scroll
  **par le focus**, comme une `List` : un unique bloc `.focusable()` pour tout l'écran fait que
  haut/bas n'ont rien « en dessous » vers quoi déplacer le focus, donc tombent (comme gauche/droite)
  dans `onMoveCommand` — sans gestion explicite, ils ne font rien. Fix : **3 blocs focusables**
  distincts (image / texte / pied), focus effect désactivé (`.focusEffectDisabled()`, ce ne sont pas
  des boutons) — le focus engine déplace nativement le focus (et le scroll) entre eux, et
  gauche/droite, qu'aucun bloc ne gère (empilés verticalement), remonte à `onMoveCommand`.
- **Icône layered + Top Shelf** (`App Icon & Top Shelf Image.brandassets`, généré par
  `Scripts/make-thenewstv-icon.swift`, même rosace à 8 pointes facettée que macOS/iOS/watchOS depuis
  le 2026-07-07) : 3 couches
  parallaxe (Back/Middle/Front) pour l'App Icon, bannières Top Shelf + Top Shelf Wide, icône App
  Store à plat (sans alpha). ⚠️ Sur ce toolchain (Xcode 26 beta / SDK tvOS 26), `actool` ignore
  silencieusement un catalogue `.brandassets` classique si le `Contents.json` racine n'a pas de
  tableau `"assets"` déclarant explicitement `role` (`primary-app-icon`, `top-shelf-image`,
  `top-shelf-image-wide`) pour chaque item — sans erreur ni `CFBundleIcons` généré, juste des
  warnings « unassigned item » et une icône absente à l'exécution. `App Icon - App Store.imageset`
  reste signalé "unassigned" (aucun `role` documenté pour lui) — sans conséquence, il n'est utilisé
  qu'à l'export App Store Connect.

### iPhone Duo (pliable) — disposition selon la posture

Deux niveaux, tous deux iOS uniquement, sans aucune incidence sur macOS :

| Niveau | Fichier | Rôle |
|---|---|---|
| Posture | `Views/FoldPosture.swift` | `tracksTabletopPosture(isTabletop:)` (posé sur `ContentView`) lit la charnière via `onHingeChange` (iOS 27.1, garde `#if compiler(>=6.4)`) et publie `tabletopCreaseY` (ordonnée de la pliure) dans l'environnement |
| Colonnes | `Views/ReaderLayout.swift` | Politique pure (testée par `ReaderLayoutTests`) : (classe horizontale, classe verticale, demi-plié) → posture → colonnes visibles de la `NavigationSplitView` |
| Article | `Views/ArticleDetailView.swift` | Colonne (bornée à 680 pt), côte à côte (paysage peu haut) ou haut / bas de part et d'autre de la pliure |

| Posture | Classes h / v | Colonnes |
|---|---|---|
| Plié portrait | compact / regular | pile ; au pliage, l'article ouvert reste affiché |
| Plié paysage | regular / **compact** | `.automatic` (comportement validé le 2026-11-23) |
| Déplié (portrait ou paysage), iPad | regular / regular | liste + lecteur ; les trois colonnes à partir de 1 080 pt |
| Demi-plié | — | lecteur seul (`.detailOnly`) : article ouvert, ou accueil « une » hors Alertes |

Déplié à plat, le Briefing et le mode carte se lisent en **page pleine largeur** : colonne liste
masquée (`.detailOnly`), page (`BriefingEditorialView` ou `ArticleCardPageView`) dans la zone de
lecture, tap sur une carte → pager, bouton retour vers la page. La branche pager reste la
première du `detail` et ne dépend pas de la taille, pour ne jamais être recréée au pliage.

La largeur seule ne distingue pas plié et déplié (plié paysage 678 pt, déplié portrait
669 pt) : c'est la classe verticale qui tranche. Les décisions ne s'appliquent qu'aux
changements de posture (l'utilisateur garde la main sur le bouton des rubriques entre deux) et
ne touchent que la *visibilité* des colonnes, jamais la structure de la split view — sinon
SwiftUI recréerait les vues et la page du pager serait perdue au pliage.


### iPhone Duo — demi-plié (mode « flex »)

Principe : **on regarde en haut, on touche en bas**. La colonne de lecture est découpée à la
pliure (`tabletopCreaseY`), avec une marge de 14 pt de chaque côté de l'arête.

| Rôle | Fichier | Détail |
|---|---|---|
| Découpe | `Views/TabletopSplitView.swift` | `TabletopSplit { upper } lower: { … }` : `upper` toujours premier enfant (règle d'identité H1 — le pager n'est jamais recréé au pliage), `lower` ajouté seulement quand la pliure traverse le conteneur ; découpe (`clipShape`) seulement dans ce cas |
| Haut | `Views/ArticleDetailView.swift` | `readerInShortPane` : article entier en côte à côte (photo à gauche, texte à droite), « Aussi couvert par » masqué |
| Bas | `Views/TabletopPadView.swift` | Pavé : ◀ / ▶, points et position, favori, partage, Safari, « Aussi couvert par » (ouvre dans l'app), « Ensuite » (3 titres) ; hors du pager, ne glisse pas avec lui |
| Navigation | `Views/TabletopNavigator.swift` | Type pur (`TabletopNavigatorTests`) : précédent / suivant / position / à suivre sur `vm.orderedArticles` (en mémoire, aucun fetch) |
| Accueil | `TabletopHomeView` | Sans article : « une » tournante (`TentBillboardView`, 8 s) en haut, liste des titres en bas ; reconstruite quand les identifiants changent |
| Colonnes | `Views/ReaderLayout.swift` | `wantsTabletopHome` ; un changement de rubrique à posture constante décide comme si la sélection était déjà vidée |

### iPhone Duo — affiche en tente

Posé en tente, iOS garde l'app sur l'écran de façade et déclare la charnière `closed` : seul
l'angle (≈ 0,5–0,9 rad) distingue la tente du téléphone fermé en main (mesuré sur l'appareil le
2026-12-02). L'écran de façade devient alors une affiche façon Apple TV.

| Niveau | Fichier | Rôle |
|---|---|---|
| Détection | `Views/TentPostureDetector.swift` | Type pur (`TentPostureDetectorTests`) : `closed` + angle stable (± 0,1 rad) entre 0,35 et 1,4 rad pendant 1 s → tente ; sortie si statut ≠ `closed` ou angle ≤ 0,17 rad |
| Règles | `Views/TentBillboardSession.swift` | Type pur (`TentBillboardSessionTests`) : affichage, limite 10 min sur batterie, économie d'énergie, tap (ouvre l'article puis suspend l'affiche jusqu'à la sortie), article ouvert à la sortie si affiché ≥ 3 s, lot photos d'abord ≤ 20 |
| Vue | `Views/TentBillboardView.swift` | Affiche plein écran (photo, dégradé, source · heure, titre), rotation 8 s, balayage ; lot chargé dans un `ModelContext` d'arrière-plan (`TentBillboardPool`) |
| Branchement | `Views/ContentView.swift` | `TentHingeObserver` (mêmes gardes que `FoldPosture`), overlay, `isIdleTimerDisabled` seulement pendant l'affiche au premier plan, ouverture via `openDeepLink` + lecteur forcé, oubli de la tente en arrière-plan |

Réglage « Affiche en tente » (`AppSettings.tentBillboardMode`) : toujours sur secteur et 10 min
sur batterie (défaut), sans limite, ou seulement sur secteur. Les articles de l'affiche ne sont
pas marqués lus.
### Sync iCloud (SwiftData + CloudKit)

Le `ModelContainer` est configuré avec `ModelConfiguration(cloudKitDatabase: .automatic)` : la sync
CloudKit s'active dès que l'entitlement iCloud est présent (build signé), sinon le store reste local
(dev macOS non signé) — sans crash.

Contraintes CloudKit prises en compte dans les modèles (`Article`, `FeedSubscription`, `WatchTopic`,
`CustomFeed`) :

- **Aucun `@Attribute(.unique)`** (CloudKit ne les supporte pas) — l'unicité reste garantie par la
  **déduplication applicative** : `FeedStore.ingest` (fetch par `id` avant insertion),
  `SubscriptionStore` (vérif avant abonnement), `id` en UUID pour `CustomFeed`/`WatchTopic`.
- **Valeur par défaut sur chaque propriété stockée** (exigence CloudKit).

Entitlements iOS : `icloud-container-identifiers` (`iCloud.fr.vincentlauriat.thenews`),
`icloud-services: CloudKit`, `aps-environment`, + background mode `remote-notification` (push de sync).

Sur **macOS**, CloudKit exige l'**App Sandbox** : la cible macOS l'active (`app-sandbox`), rouvre
l'accès réseau sortant (`network.client`, pour les flux/images) et porte les mêmes entitlements iCloud.
La cible macOS est donc **signée** (dev, team KFLACS69T9) — build via `-allowProvisioningUpdates
-allowProvisioningDeviceRegistration` (plus de `CODE_SIGNING_ALLOWED=NO`). Les deux plateformes
partagent le même conteneur CloudKit → sync des données SwiftData (abonnements, favoris, sujets, flux
perso). Les réglages d'interface (`UserDefaults`) ne sont pas synchronisés.

## Flux RSS (couche métier)

- `RSSService.fetch(Feed)` télécharge le flux (`URLSession`, hors `MainActor`).
- `RSSParser.parse(Data)` — délégué `XMLParser` natif : mappe chaque `<item>` en `ParsedArticle`
  (`Sendable`), gère `media:content`/`enclosure`, décode le HTML du chapô, parse les dates RFC 822.
  Ordre de résolution de l'illustration : `enclosure`/`media:content`, puis `media:thumbnail`, puis
  le premier `<img src>` de `content:encoded` ou de `description` (`firstImageSource`) — dernier
  recours pour les flux WordPress qui ne déclarent aucune image en attribut (Numerama : 75/75
  articles illustrés uniquement ainsi, mesuré le 2026-09-21).
- `FeedStore.ingest(...)` insère dans SwiftData en **dédupliquant par `id`** (guid, ou lien à défaut)
  et renvoie uniquement les **nouveaux** articles — base de déclenchement des alertes.
- Le corps complet n'est **pas** dans le flux : `ArticleDetailView` ouvre le lien dans le navigateur.

> ⚠️ **Accès Les Echos** : `services.lesechos.fr` renvoie **403 à `curl`** (Akamai fait du
> TLS-fingerprinting) mais **200 à `URLSession`** (pile réseau Apple). Validé à l'exécution dans le
> projet LesEchos d'origine. Le Monde n'a pas cette restriction.

## Décisions clés

- **Observation** (`@Observable`, Swift 5.9) plutôt que `ObservableObject`. Les ViewModels sont `@MainActor`.
- **Multi-sources par concaténation de catalogues** : le mix Le Monde + Les Echos + L'Opinion +
  Calipia + Numerama ne demande aucun refactor des services — seuls `Source`/`Feed` et deux vues (sidebar,
  gestion) connaissent la notion de source. Extensible à un N-ième journal sans refonte.
  ⚠️ Le catalogue intégré est répété dans **quatre** fichiers (`Feed.builtInCatalog`, les deux
  `WatchFeedConfiguration` — partagée et watchOS —, et `watchFeedGroups` dans `SettingsView` /
  `WatchSettingsView`). Les deux `WatchFeedConfiguration` écartent *en silence* ce que l'autre
  autorise : une divergence ne lève aucune erreur, elle produit un flux qui n'arrive jamais sur la
  montre. Verrouillé par `WatchFeedConfigurationTests.testAllowedFeedIDsMirrorBuiltInCatalog`.
- **Identité d'un article = lien canonique**, pas le `guid` : schéma normalisé en `https`, hôte en
  minuscules, requête et fragment retirés, barre oblique finale supprimée (`ParsedArticle.canonicalLink`).
  Les trois couches de déduplication — `FeedStore.ingest`, `dedupedByIdentity`, `pruneDuplicates` —
  doivent partager cette même clé : quand `ingest` rapprochait encore sur le `guid` brut, un flux
  publiant le même billet sous deux `guid` (`http` et `https`) faisait insérer une ligne corrigée que
  `pruneDuplicates`, qui conserve la plus ancienne, supprimait aussitôt.
- **`ingest` réaligne, il ne se contente pas d'insérer** : `title`, `summary` et `imageURL` sont
  réécrits depuis le flux, `isRead`/`isFavorite`/`link` sont préservés. Sans cette passe, un article
  garde à jamais la forme de son premier téléchargement et tout correctif du parseur reste invisible
  sur les lignes déjà en base.
- **Un article n'appartient qu'à une rubrique** (`Article.feedID` est scalaire) : celle qui l'ingère
  la première. Or `RefreshEngine` ingère dans l'**ordre d'arrivée réseau** (`withTaskGroup`), pas
  dans l'ordre du catalogue. Conséquence : ne jamais mettre au catalogue un flux « tout le site » à
  côté de ses propres sous-ensembles — le contenu des rubriques deviendrait non déterministe d'un
  rafraîchissement à l'autre. C'est la raison pour laquelle `index.rss` de L'Opinion, les
  catégories « Actualité »/« Divers » de Calipia, et pour Numerama le flux racine `/feed/` ainsi que
  les sections « Société » (`/politique/`) et « Business » sont écartés : ces deux dernières
  republient surtout des articles des autres sections (respectivement 4/15 et 2/15 articles propres,
  contre 12 à 15/15 pour Tech, Sciences, Pop culture, Vroom et Cyberguerre).
- **Réglages** : `AppSettings` centralise apparence, langue et secrets (`UserDefaults` + **Keychain**). Injecté dans l'environnement SwiftUI.
- **Localisation maison** : dictionnaire `[lang: [clé: valeur]]` (`Strings.swift`) avec repli `en`, résolu par `settings.t("clé")`.
- **Build** : projet Xcode **généré** par XcodeGen (`project.yml`) — le `.xcodeproj` n'est pas versionné. Régénérer avec `xcodegen generate`.
- **Signature/notarisation** : gérées manuellement dans `release.sh` (Developer ID + Hardened Runtime + timestamp avec retry).
- **Auto-update macOS (Sparkle)** : seule dépendance externe du projet (package SPM, cible `TheNews`
  macOS uniquement — jamais liée sur iOS/watchOS/tvOS). `SparkleUpdater` (`Services/`) enveloppe
  `SPUStandardUpdaterController`, instancié au lancement (`.task` dans `TheNewsApp`) pour démarrer
  la vérification automatique quotidienne (`SUScheduledCheckInterval`), plus un item de menu
  « Rechercher les mises à jour… » pour une vérification manuelle. `SUAutomaticallyUpdate: false` —
  notifie mais n'installe jamais silencieusement. Fonctionne dans le **sandbox** de l'app (requis
  pour CloudKit) sans entitlement supplémentaire : les XPC Services de Sparkle 2 (`Downloader.xpc`,
  `Installer.xpc`) sont embarqués dans le bundle et conçus pour ça nativement. Clé de signature
  EdDSA dans le trousseau de connexion sous le compte « TheNews » (voir l'avertissement en tête de
  `Scripts/release.sh` — ne jamais la régénérer, ça casserait l'auto-update pour tous les
  utilisateurs déjà installés). Le flux (`appcast.xml`, à la racine du repo, servi via
  `raw.githubusercontent.com`) est régénéré et signé à chaque release par `release.sh`.

- **Écran de veille macOS (`TheNewsScreenSaver`, bundle `.saver`) — autonome, comme watchOS/tvOS
  E1** : fetch RSS direct (`AutonomousBriefing.swift`, réimplémente en local une version allégée de
  `BriefingEngine`/`RelatedArticlesEngine` sans SwiftData), affiche un hero éditorial plein écran en
  rotation (même principe que `TVBriefingHeroView` côté tvOS). **Pas d'App Group avec l'app
  principale** — contrairement au widget, volontairement : cf. gotcha ci-dessous.

- **Distribution + auto-update du screensaver — embarqués dans `TheNews.app`** (2026-07-12) : le
  `.saver` voyage avec l'app plutôt que d'avoir son propre canal de release/Sparkle. `project.yml`
  déclare `TheNewsScreenSaver` comme dépendance de build de `TheNews` (`embed: false, link: false`,
  juste pour l'ordre de build) + un `postbuildScripts` qui copie le `.saver` construit dans
  `TheNews.app/Contents/Resources/`. Au lancement, `ScreenSaverInstaller.installOrUpdateIfNeeded()`
  (appelé depuis `TheNewsApp.swift`, à côté de `SparkleUpdater.shared`) compare
  `CFBundleShortVersionString` de l'embarqué à celui installé dans `~/Library/Screen Savers/` et
  remplace si plus récent. Sparkle **rejeté** pour ce composant après recherche : tout install de
  type `sparkle:installationType="package"` exige une authentification admin (root), y compris pour
  un `.pkg` payload-free ciblant un dossier utilisateur — et les mainteneurs Sparkle déconseillent
  un second `SPUStandardUpdaterController` dans le même process que l'app hôte (collision
  `UserDefaults` sur `SULastCheckTime`/`SUEnableAutomaticChecks`, identifiés par bundle ID du host).
  > ⚠️ **`homeDirectoryForCurrentUser` et sandbox — piège rencontré le 2026-07-12.**
  > `FileManager.default.homeDirectoryForCurrentUser` renvoie le home **virtualisé du conteneur
  > sandbox** (`~/Library/Containers/fr.vincentlauriat.thenews/Data/`), pas le vrai `~/` — même
  > avec l'entitlement `com.apple.security.temporary-exception.files.home-relative-path.read-write`
  > déclaré (`/Library/Screen Savers/`). Premier test : copie silencieusement « réussie » mais dans
  > le conteneur, invisible et inutile. Fix : passer par l'appel POSIX `getpwuid(getuid()).pw_dir`
  > pour obtenir le vrai chemin home, seul point d'entrée que l'exception sandbox rend effectivement
  > accessible hors du conteneur. Vérifié en conditions réelles (remplacement d'un `.saver` 1.2.1
  > déjà installé par la version 1.3.1 embarquée, au lancement de l'app).

> ⚠️ **`legacyScreenSaver` et App Group — mur découvert le 2026-07-07.** Depuis macOS Sequoia,
> les `.saver` tiers sont hébergés dans `legacyScreenSaver.appex` (ExtensionKit/PlugInKit), un
> process Apple dont le profil sandbox est **fixe** et ignore les entitlements du bundle chargé.
> `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` résout le chemin sans erreur,
> mais la lecture du fichier échoue systématiquement (`NSFileReadNoPermissionError`, 257) : la
> nouvelle « App Group Container Protection » de Sequoia exigerait un prompt système que ce host
> non interactif ne peut pas afficher/valider. Le réseau (`URLSession`), lui, fonctionne bien
> depuis ce host (confirmé par l'écran de veille tiers Aerial). Conclusion : un `.saver` legacy ne
> peut **pas** lire un App Group partagé avec l'app principale, mais peut faire ses propres
> requêtes réseau — d'où le choix autonome ci-dessus plutôt qu'un partage via App Group comme le
> widget. Diagnostic fait via logs unifiés (`log show --predicate 'subsystem == "..."'`), pas de
> prompt caché observé. Piste non testée : renommer l'App Group au format `<TeamID>.xxx` (parfois
> cité comme contournement Sequoia pour des paires app+extension classiques, non vérifié pour ce
> host précis).

## Ajouter une source de presse

1. Ajoute une instance dans `Source.all` (`Models/Source.swift`).
2. Décris ses rubriques (id préfixé, titre, symbole, URL du flux) dans un catalogue `Feed` dédié
   (`Models/Feed.swift`), sur le modèle de `leMondeCatalog` / `lesEchosCatalog`, puis ajoute-le à
   `Feed.catalog`.
3. Rien à changer côté services ni côté vues : la sidebar et la gestion se regroupent automatiquement
   par `Feed.bySource`.
4. Ajoute les clés d'affichage éventuelles dans `Strings.swift`.
