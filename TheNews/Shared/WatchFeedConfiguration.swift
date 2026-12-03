import Foundation

struct WatchFeedConfiguration: Equatable, Sendable {
    static let storageKey = "watchFeedIDs"
    static let contextKey = "watchFeedIDs"
    static let didChangeNotification = Notification.Name("WatchFeedConfigurationDidChange")

    static let defaultFeedIDs = ["lemonde.une", "lesechos.economie"]

    /// Rubriques que la montre accepte : exactement `Feed.builtInCatalog`, comme le pendant
    /// watchOS de ce type (`availableFeeds`). Les deux `sanitizedFeedIDs` écartent en silence ce
    /// que l'autre côté n'autorise pas ; dériver les deux de la même liste évite qu'un flux
    /// n'arrive jamais sur la montre. Verrouillé par `WatchFeedConfigurationTests`.
    static let allowedFeedIDs: Set<String> = Set(Feed.builtInCatalog.map(\.id))

    static func sanitizedFeedIDs(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        let sanitized = ids.compactMap { id -> String? in
            guard allowedFeedIDs.contains(id), !seen.contains(id) else { return nil }
            seen.insert(id)
            return id
        }
        return sanitized.isEmpty ? defaultFeedIDs : sanitized
    }

    static func load(from defaults: UserDefaults = .standard) -> [String] {
        sanitizedFeedIDs(defaults.stringArray(forKey: storageKey) ?? defaultFeedIDs)
    }

    static func save(_ ids: [String], to defaults: UserDefaults = .standard) {
        defaults.set(sanitizedFeedIDs(ids), forKey: storageKey)
    }
}
