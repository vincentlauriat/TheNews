import Foundation

/// Détermine si un article correspond à des sujets de veille. La comparaison est
/// insensible à la casse **et aux accents** (« ecologie » matche « Écologie »), sur
/// le titre + le chapô. Sans état : réutilisable pour l'affichage comme pour les
/// alertes en tâche de fond (phase 4).
enum MatchingEngine {
    /// Normalise une chaîne pour la comparaison (minuscules, sans diacritiques).
    nonisolated static func normalize(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr"))
    }

    /// Sujets (actifs) auxquels l'article correspond.
    static func matchingTopics<S: Sequence>(_ article: Article, topics: S) -> [WatchTopic]
    where S.Element == WatchTopic {
        let haystack = normalize(article.title + " " + article.summary)
        return topics.filter { topic in
            topic.isEnabled && topic.keywords.contains { keyword in
                let needle = normalize(keyword).trimmingCharacters(in: .whitespacesAndNewlines)
                return !needle.isEmpty && haystack.contains(needle)
            }
        }
    }

    /// Mots-clés normalisés (minuscules, sans accents, sans espaces de bord) des sujets
    /// actifs, sous forme de valeurs `Sendable` pour un calcul hors du MainActor.
    static func activeNeedles<S: Sequence>(_ topics: S) -> [String] where S.Element == WatchTopic {
        topics.filter(\.isEnabled).flatMap(\.keywords)
            .map { normalize($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Variante sans modèle SwiftData de `isMatch`, utilisable en tâche de fond :
    /// `needles` vient de `activeNeedles`.
    nonisolated static func matches(title: String, summary: String, needles: [String]) -> Bool {
        let haystack = normalize(title + " " + summary)
        return needles.contains { haystack.contains($0) }
    }

    /// L'article correspond-il à au moins un des sujets actifs ?
    static func isMatch<S: Sequence>(_ article: Article, topics: S) -> Bool
    where S.Element == WatchTopic {
        !matchingTopics(article, topics: topics).isEmpty
    }
}
