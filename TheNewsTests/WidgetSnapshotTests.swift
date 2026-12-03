import XCTest
@testable import TheNews

final class WidgetSnapshotTests: XCTestCase {

    // MARK: - Lien widget → article

    func testArticleLinkRoundTrip() throws {
        // Les identifiants d'article sont souvent des URL (guid RSS) : caractères réservés inclus.
        let id = "https://www.lemonde.fr/politique/article/2026/12/03/x_123.html?utm=a&b=c#frag"
        let url = try XCTUnwrap(WidgetLink.url(forArticle: id))
        XCTAssertEqual(url.scheme, "thenews")
        XCTAssertEqual(WidgetLink.articleID(from: url), id)
    }

    func testForeignURLsAreIgnored() {
        XCTAssertNil(WidgetLink.articleID(from: URL(string: "https://example.com/article?id=1")!))
        XCTAssertNil(WidgetLink.articleID(from: URL(string: "thenews://section?id=1")!))
        XCTAssertNil(WidgetLink.articleID(from: URL(string: "thenews://article")!))
        XCTAssertNil(WidgetLink.articleID(from: URL(string: "thenews://article?id=")!))
    }

    // MARK: - Choix de la « une »

    private func article(_ id: String, image: Bool) -> WidgetArticle {
        WidgetArticle(id: id, title: id, source: "S", sectionTitle: "", publishedAt: .now,
                      imageURL: image ? URL(string: "https://img.example/\(id).jpg") : nil)
    }

    func testHeroIsFirstArticleWithImage() {
        let items = [article("a", image: false), article("b", image: true), article("c", image: true)]
        XCTAssertEqual(WidgetSnapshot.heroCandidate(in: items)?.id, "b")
    }

    func testNoHeroWithoutImage() {
        XCTAssertNil(WidgetSnapshot.heroCandidate(in: [article("a", image: false)]))
    }

    func testEditorialLayoutPutsHeroFirstThenOthersInOrder() {
        let items = [article("a", image: false), article("b", image: true),
                     article("c", image: false), article("d", image: true)]
        let snap = WidgetSnapshot(articles: items, generatedAt: .now, heroID: "b")
        XCTAssertEqual(snap.hero?.id, "b")
        XCTAssertEqual(snap.others(limit: 4).map(\.id), ["a", "c", "d"])
    }

    func testEditorialLayoutWithoutHeroKeepsOrder() {
        let items = [article("a", image: false), article("b", image: true)]
        let snap = WidgetSnapshot(articles: items, generatedAt: .now)
        XCTAssertNil(snap.hero)
        XCTAssertEqual(snap.others(limit: 4).map(\.id), ["a", "b"])
    }

    func testHeroImageFileNameIsStableAndDistinct() {
        let a = WidgetSnapshotStore.heroImageFileName(for: "https://a.example/1")
        XCTAssertEqual(a, WidgetSnapshotStore.heroImageFileName(for: "https://a.example/1"))
        XCTAssertNotEqual(a, WidgetSnapshotStore.heroImageFileName(for: "https://a.example/2"))
        XCTAssertTrue(a.hasPrefix(WidgetSnapshotStore.heroImagePrefix))
        XCTAssertFalse(a.contains("/"))
    }

    // MARK: - Compatibilité

    /// Un instantané écrit par la 1.6.1 (sans image ni « une ») doit toujours se relire :
    /// le widget mis à jour peut lire le fichier de l'ancienne app avant son premier rafraîchissement.
    func testDecodesSnapshotWrittenByPreviousVersion() throws {
        let json = """
        {"articles":[{"id":"1","title":"T","source":"Le Monde","sectionTitle":"Une",
        "publishedAt":"2026-12-01T08:00:00Z"}],"generatedAt":"2026-12-01T08:00:00Z"}
        """
        let snap = try JSONDecoder.iso.decode(WidgetSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snap.articles.first?.id, "1")
        XCTAssertNil(snap.articles.first?.imageURL)
        XCTAssertNil(snap.heroID)
        XCTAssertNil(snap.hero)
    }
}
