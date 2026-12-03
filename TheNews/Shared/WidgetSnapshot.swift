import Foundation

/// Instantané léger partagé entre l'app et l'extension widget via un **App Group**.
/// L'app le publie après chaque rafraîchissement ; le widget le lit pour sa timeline.
/// Volontairement `Codable` et minimal (pas de SwiftData partagé entre cibles).

/// Identifiant de l'App Group partagé (doit figurer dans les entitlements des deux cibles).
enum AppGroup {
    static let id = "group.fr.vincentlauriat.thenews"
}

/// Un article réduit à ce qu'affiche le widget.
struct WidgetArticle: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let source: String
    let sectionTitle: String
    let publishedAt: Date
    /// Image de l'article (optionnelle — absente des instantanés écrits par la 1.6.1 et avant).
    var imageURL: URL? = nil
}

/// Contenu publié pour le widget : quelques articles + l'horodatage de génération.
struct WidgetSnapshot: Codable {
    var articles: [WidgetArticle]
    var generatedAt: Date
    /// Article mis en « une » du grand format. Renseigné **seulement après** que sa photo a été
    /// écrite dans l'App Group (`WidgetSnapshotStore.heroImageURL`) : le widget n'affiche donc
    /// jamais la photo d'un autre article sous ce titre.
    var heroID: String? = nil

    static let empty = WidgetSnapshot(articles: [], generatedAt: .distantPast)

    /// La « une » candidate : le premier article (ordre du briefing) qui a une image.
    static func heroCandidate(in articles: [WidgetArticle]) -> WidgetArticle? {
        articles.first { $0.imageURL != nil }
    }

    var hero: WidgetArticle? {
        guard let heroID else { return nil }
        return articles.first { $0.id == heroID }
    }

    /// Les titres qui suivent la « une », dans l'ordre du briefing.
    func others(limit: Int) -> [WidgetArticle] {
        Array(articles.filter { $0.id != heroID }.prefix(limit))
    }
}

/// Lien profond widget → app : `thenews://article?id=<id>`. L'identifiant (souvent une URL de
/// guid RSS) passe en paramètre de requête pour être correctement échappé.
enum WidgetLink {
    static let scheme = "thenews"

    static func url(forArticle id: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "article"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url
    }

    static func articleID(from url: URL) -> String? {
        guard url.scheme == scheme, url.host == "article",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value,
              !id.isEmpty
        else { return nil }
        return id
    }
}

/// Lecture/écriture de l'instantané dans le container de l'App Group (fichier JSON).
enum WidgetSnapshotStore {
    private static let fileName = "widget-snapshot.json"

    private static var url: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)?
            .appendingPathComponent(fileName)
    }

    static func write(_ snapshot: WidgetSnapshot) {
        guard let url, let data = try? JSONEncoder.iso.encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
        // L'écriture atomique passe par un fichier temporaire créé avec des
        // permissions restrictives (lecture au seul propriétaire) : sans ce
        // chmod explicite, les autres membres de l'App Group (widget, écran de
        // veille) ne peuvent pas relire le fichier malgré l'accès au container.
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }

    static let heroImagePrefix = "widget-hero-"

    /// Photo de la « une » d'un article, réduite par l'app (le widget ne télécharge rien lui-même).
    /// Un fichier par article : changer de « une » n'écrase jamais la photo encore affichée.
    static func heroImageURL(for articleID: String) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)?
            .appendingPathComponent(heroImageFileName(for: articleID))
    }

    /// Nom stable dérivé de l'identifiant (FNV-1a 64 bits) : l'identifiant est souvent une URL.
    static func heroImageFileName(for articleID: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in articleID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return heroImagePrefix + String(hash, radix: 16) + ".jpg"
    }

    /// Supprime les photos des « unes » précédentes.
    static func removeHeroImages(except articleID: String) {
        guard let keep = heroImageURL(for: articleID) else { return }
        let directory = keep.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(heroImagePrefix) && name != keep.lastPathComponent {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    static func read() -> WidgetSnapshot {
        guard let url, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder.iso.decode(WidgetSnapshot.self, from: data)
        else { return .empty }
        return snapshot
    }
}

extension JSONEncoder {
    static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}
extension JSONDecoder {
    static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
