import Foundation

/// État d'alimentation transmis à la session, indépendant d'UIKit (`UIDevice.batteryState`,
/// `ProcessInfo.isLowPowerModeEnabled`) pour que le type reste pur et testable depuis macOS.
struct TentPower: Equatable {
    var charging: Bool
    var lowPower: Bool
}

/// Règles de l'affiche en tente de l'iPhone Duo. Type pur : `ContentView` lui signale l'entrée et
/// la sortie de tente (via `TentPostureDetector`), l'alimentation et l'article à l'écran, puis
/// applique ses décisions (overlay, minuterie de veille, `openDeepLink`).
///
/// - `enterTent` affiche l'affiche sauf si le lot d'articles est vide, en mode économie d'énergie,
///   ou en mode « Seulement sur secteur » hors charge.
/// - Une fois masquée (limite batterie, économie d'énergie, débranchement en « Seulement sur
///   secteur », tap), elle le reste jusqu'à `exitTent` puis un nouvel `enterTent` : `update` ne
///   ré-affiche jamais.
/// - Limite batterie (mode par défaut) : masquée après `batteryLimit` d'affichage hors charge.
/// - En sortie de tente, l'article à l'écran est ouvert seulement si l'affiche était visible, non
///   tapée, et affichée depuis au moins `minimumVisible` (évite d'ouvrir un article sur un passage
///   éclair par la tente).
struct TentBillboardSession {
    static let rotationInterval: TimeInterval = 8, minimumVisible: TimeInterval = 3
    static let batteryLimit: TimeInterval = 600, poolCap = 20

    private(set) var isShowing = false
    private(set) var currentArticleID: String?
    private var shownAt: TimeInterval?

    mutating func enterTent(at time: TimeInterval, mode: TentBillboardMode, power: TentPower, poolIsEmpty: Bool) {
        reset()
        guard !poolIsEmpty, !power.lowPower, mode != .chargingOnly || power.charging else { return }
        isShowing = true
        shownAt = time
    }

    /// Applique les limites ; ne ré-affiche jamais une affiche masquée.
    mutating func update(at time: TimeInterval, mode: TentBillboardMode, power: TentPower) {
        guard isShowing, let shownAt else { return }
        if power.lowPower
            || (mode == .chargingOnly && !power.charging)
            || (mode == .batteryLimited && !power.charging && time - shownAt >= Self.batteryLimit) {
            isShowing = false
        }
    }

    /// L'affiche signale l'article qu'elle présente.
    mutating func show(articleID: String?) {
        guard isShowing else { return }
        currentArticleID = articleID
    }

    /// Tap sur l'affiche : renvoie l'article à ouvrir, masque l'affiche jusqu'à la sortie de tente.
    mutating func tap() -> String? {
        guard isShowing else { return nil }
        let id = currentArticleID
        isShowing = false
        currentArticleID = nil
        return id
    }

    /// Sortie de tente : renvoie l'article à ouvrir (ou nil) et réinitialise toujours la session.
    mutating func exitTent(at time: TimeInterval) -> String? {
        defer { reset() }
        guard isShowing, let shownAt, time - shownAt >= Self.minimumVisible else { return nil }
        return currentArticleID
    }

    /// Lot d'articles de l'affiche : ordre d'entrée conservé (plus récents d'abord), articles avec
    /// photo en tête, plafonné à `cap`.
    static func pool(_ candidates: [(id: String, hasImage: Bool)], cap: Int = poolCap) -> [String] {
        let ordered = candidates.filter(\.hasImage) + candidates.filter { !$0.hasImage }
        return ordered.prefix(max(cap, 0)).map(\.id)
    }

    private mutating func reset() {
        isShowing = false
        currentArticleID = nil
        shownAt = nil
    }
}
