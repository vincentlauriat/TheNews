/// Navigation du pavé de commande de l'iPhone Duo demi-plié : précédent / suivant, position
/// (« 3/12 ») et les prochains titres (« Ensuite »), calculés sur les identifiants de
/// `vm.orderedArticles` (ordre stable, déjà en mémoire — aucun fetch). Type pur, sans SwiftUI,
/// testable depuis la cible de tests macOS.
///
/// Un article ouvert hors de cette liste (puce « Aussi couvert par », notification d'une autre
/// portée) ne donne ni position ni voisins : les boutons sont désactivés.
struct TabletopNavigator: Equatable {
    /// Nombre de titres proposés sous « Ensuite ».
    static let upcomingCount = 3

    let previous: String?
    let next: String?
    /// Position 1-based de l'article courant, `nil` s'il n'est pas dans la liste.
    let position: Int?
    let count: Int
    /// Jusqu'à `upcomingCount` identifiants après l'article courant.
    let upcoming: [String]

    init(ids: [String], current: String?) {
        count = ids.count
        guard let current, let index = ids.firstIndex(of: current) else {
            previous = nil
            next = nil
            position = nil
            upcoming = []
            return
        }
        previous = index > ids.startIndex ? ids[index - 1] : nil
        next = index + 1 < ids.endIndex ? ids[index + 1] : nil
        position = index + 1
        upcoming = Array(ids[(index + 1)...].prefix(Self.upcomingCount))
    }
}
