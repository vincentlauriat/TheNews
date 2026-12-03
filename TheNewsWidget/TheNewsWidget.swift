import WidgetKit
import SwiftUI
import ImageIO

// MARK: - Bundle (@main)

@main
struct TheNewsWidgetBundle: WidgetBundle {
    var body: some Widget {
        TheNewsWidget()
    }
}

// MARK: - Timeline

struct TheNewsEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct TheNewsProvider: TimelineProvider {
    func placeholder(in context: Context) -> TheNewsEntry {
        TheNewsEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (TheNewsEntry) -> Void) {
        let snap = context.isPreview ? .sample : WidgetSnapshotStore.read()
        completion(TheNewsEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TheNewsEntry>) -> Void) {
        let entry = TheNewsEntry(date: Date(), snapshot: WidgetSnapshotStore.read())
        // Rafraîchit régulièrement ; l'app force aussi un reload après chaque fetch.
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - Widget

struct TheNewsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TheNewsWidget", provider: TheNewsProvider()) { entry in
            TheNewsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("TheNews")
        .description("Les derniers sujets suivis, tous journaux confondus.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Vue

struct TheNewsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TheNewsEntry

    private var maxItems: Int {
        switch family {
        case .systemSmall:  return 2
        case .systemMedium: return 3
        default:            return 6
        }
    }

    var body: some View {
        Group {
            if family == .systemLarge, let hero = entry.snapshot.hero {
                EditorialLargeView(snapshot: entry.snapshot, hero: hero)
            } else {
                headlineList
            }
        }
        // Petit format (un seul lien possible) et zones hors lien : ouvre le premier article.
        .widgetURL(entry.snapshot.articles.first.flatMap { WidgetLink.url(forArticle: $0.id) })
    }

    private var headlineList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "newspaper.fill")
                Text("TheNews").fontWeight(.bold)
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if entry.snapshot.articles.isEmpty {
                Spacer()
                Text("Ouvre l'app pour charger l'actualité.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(entry.snapshot.articles.prefix(maxItems)) { article in
                    ArticleLink(article: article) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(article.source.uppercased())
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.tint)
                            Text(article.title)
                                .font(.caption2)
                                .fontWeight(.medium)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if article.id != entry.snapshot.articles.prefix(maxItems).last?.id {
                        Divider()
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Grand format éditorial

/// Grand format : la « une » (photo plein cadre, titre en surimpression) puis quatre titres,
/// comme l'écran Briefing. Utilisé seulement quand la photo de la « une » est disponible.
struct EditorialLargeView: View {
    let snapshot: WidgetSnapshot
    let hero: WidgetArticle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ArticleLink(article: hero) { heroCard }
            VStack(alignment: .leading, spacing: 6) {
                let others = snapshot.others(limit: 4)
                ForEach(others) { article in
                    ArticleLink(article: article) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(article.source.uppercased())
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.tint)
                                .frame(width: 58, alignment: .leading)
                                .lineLimit(1)
                            Text(article.title)
                                .font(.caption)
                                .fontWeight(.medium)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if article.id != others.last?.id { Divider() }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var heroCard: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image = HeroImageLoader.image(for: hero.id) {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.tint.opacity(0.35))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 3) {
                Text("\(hero.source.uppercased()) · \(hero.publishedAt, style: .relative)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Text(hero.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(3)
            }
            .padding(10)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 140)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Lien vers l'article dans l'app (moyen et grand formats ; le petit format n'accepte que
/// `widgetURL`, posé sur la vue entière).
struct ArticleLink<Label: View>: View {
    let article: WidgetArticle
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let url = WidgetLink.url(forArticle: article.id) {
            Link(destination: url) { label() }
        } else {
            label()
        }
    }
}

/// Charge la photo de la « une » déposée par l'app dans l'App Group.
enum HeroImageLoader {
    static func image(for articleID: String) -> Image? {
        guard let url = WidgetSnapshotStore.heroImageURL(for: articleID),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
}

// MARK: - Échantillon (previews / placeholder)

extension WidgetSnapshot {
    static let sample = WidgetSnapshot(
        articles: [
            WidgetArticle(id: "1", title: "Crédit Agricole monte à 29,3 % dans Banco BPM",
                          source: "Les Echos", sectionTitle: "Finance & Marchés", publishedAt: Date()),
            WidgetArticle(id: "2", title: "Incendies : près de 1 000 hectares brûlés",
                          source: "Le Monde", sectionTitle: "À la une", publishedAt: Date()),
            WidgetArticle(id: "3", title: "Retraites : ce que prévoit la nouvelle réforme",
                          source: "Le Monde", sectionTitle: "Politique", publishedAt: Date()),
        ],
        generatedAt: Date()
    )
}
