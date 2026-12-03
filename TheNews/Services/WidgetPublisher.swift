import Foundation
import ImageIO
import SwiftData
import UniformTypeIdentifiers
import WidgetKit

/// Publie les instantanés consommés par les extensions (App Group) : reprend la
/// sélection du briefing (top sujets récents, dédupliqués cross-source) pour le
/// widget WidgetKit (texte seul, 6 articles) **et** pour l'écran de veille
/// (`TheNewsScreenSaver`, avec image + chapô, jusqu'à 12). Appelé après chaque
/// rafraîchissement.
@MainActor
enum WidgetPublisher {
    static func publish(context: ModelContext, limit: Int = 6) {
        let articles = BriefingEngine.today(context: context, limit: limit)
        let items = articles.map { article in
            WidgetArticle(
                id: article.id,
                title: article.title,
                source: article.feed?.source?.name ?? "TheNews",
                sectionTitle: article.feed?.title ?? "",
                publishedAt: article.publishedAt,
                imageURL: article.imageURL
            )
        }
        publishWidget(items)

        let briefing = BriefingEngine.today(context: context)
        let briefingItems = briefing.map { article in
            BriefingSnapshotArticle(
                id: article.id,
                title: article.title,
                summary: article.summary,
                source: article.feed?.source?.name ?? "TheNews",
                imageURL: article.imageURL,
                publishedAt: article.publishedAt
            )
        }
        BriefingSnapshotStore.write(BriefingSnapshot(articles: briefingItems, generatedAt: Date()))
    }

    /// Écrit l'instantané tout de suite (titres à jour sans attendre le réseau), puis prépare la
    /// photo de la « une » hors du fil principal. La « une » n'est déclarée qu'une fois sa photo
    /// écrite ; si la précédente fait encore partie de la sélection, elle est gardée entretemps.
    private static func publishWidget(_ items: [WidgetArticle]) {
        let generatedAt = Date()
        let previousHero = WidgetSnapshotStore.read().heroID
        let keptHero = items.contains { $0.id == previousHero } ? previousHero : nil
        WidgetSnapshotStore.write(WidgetSnapshot(articles: items, generatedAt: generatedAt, heroID: keptHero))
        WidgetCenter.shared.reloadAllTimelines()

        guard let candidate = WidgetSnapshot.heroCandidate(in: items),
              candidate.id != keptHero,
              let imageURL = candidate.imageURL,
              let destination = WidgetSnapshotStore.heroImageURL(for: candidate.id)
        else { return }

        Task.detached(priority: .utility) {
            guard await WidgetHeroImage.download(from: imageURL, to: destination) else { return }
            await MainActor.run {
                // Une publication plus récente a pu passer entretemps : on ne l'écrase pas.
                var current = WidgetSnapshotStore.read()
                guard current.generatedAt == generatedAt else { return }
                current.heroID = candidate.id
                WidgetSnapshotStore.write(current)
                WidgetSnapshotStore.removeHeroImages(except: candidate.id)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }
}

/// Télécharge et réduit la photo de la « une » (900 px max., JPEG) pour le widget : un widget
/// ne télécharge rien lui-même et dispose de peu de mémoire.
enum WidgetHeroImage {
    static let maxPixelSize = 900

    static func download(from url: URL, to destination: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("TheNews", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let jpeg = downscaledJPEG(from: data)
        else { return false }
        do {
            try jpeg.write(to: destination, options: .atomic)
            // Même raison que `WidgetSnapshotStore.write` : l'écriture atomique restreint les droits.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
            return true
        } catch {
            return false
        }
    }

    static func downscaledJPEG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
