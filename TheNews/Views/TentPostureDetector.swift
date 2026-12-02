import Foundation

/// État de charnière transmis au détecteur, indépendant de l'API iOS 27.1 (`onHingeChange`) pour
/// que le type reste pur et testable depuis la cible de tests macOS.
enum TentHinge: Equatable { case closed, partiallyOpen, fullyOpen, unknown }

/// Détection de la posture « tente » de l'iPhone Duo à partir des échantillons de charnière.
/// Type pur, sans SwiftUI ni API de charnière : `ContentView` lui transmet les échantillons et
/// appelle `reevaluate(at:)` à `pendingDeadline` quand aucun nouvel échantillon n'arrive.
///
/// Mesures de la sonde du 2026-12-02 (iPhone Duo de Vincent, iOS 27.1) :
/// - fermé en main : statut `closed`, angle 0 ;
/// - **tente** (écran externe face à l'utilisateur) : statut **`closed`**, angle ≈ 0,5 – 0,9 rad
///   (30–50°), stable plusieurs secondes — seul l'angle distingue la tente du « fermé en main » ;
/// - ouverture au-delà de ≈ 100° : `partiallyOpen`, angle > ≈ 1,8 rad ; à plat : `fullyOpen`, π.
///
/// Pièges relevés : en refermant, l'angle traverse la plage de la tente en une fraction de
/// seconde (0,63 → 0,19 → 0 en ≈ 0,3 s) ; une ouverture normale aussi (0,71 → 1,84 dans la même
/// seconde). D'où l'entrée seulement si le statut est `closed`, l'angle dans
/// [`enterAngle`, `maxEnterAngle`] et stable à `stabilityTolerance` près pendant `holdDuration`.
/// La sortie est immédiate si le statut n'est plus `closed` ou si l'angle descend à `exitAngle`
/// (≈ 10°) ; entre les deux, la tente est conservée (hystérésis).
struct TentPostureDetector {
    static let enterAngle = 0.35, maxEnterAngle = 1.4
    static let stabilityTolerance = 0.1, exitAngle = 0.17
    static let holdDuration: TimeInterval = 1

    private(set) var isTent = false

    /// Instant auquel appeler `reevaluate` si aucun nouvel échantillon n'arrive (nil = rien en attente).
    var pendingDeadline: TimeInterval? {
        candidate.map { $0.start + Self.holdDuration }
    }

    /// Candidat à l'entrée : premier échantillon valide, ancré sur son angle.
    private var candidate: (start: TimeInterval, anchor: Double)?

    mutating func ingest(_ hinge: TentHinge, angle: Double, at time: TimeInterval) -> Bool {
        // Aucun échantillon depuis l'échéance : l'angle d'ancrage a tenu toute la durée, comme si
        // `reevaluate` avait été appelé à temps. Le nouvel échantillon est traité ensuite.
        _ = reevaluate(at: time)

        if isTent {
            if hinge != .closed || angle <= Self.exitAngle {
                isTent = false
                candidate = nil
            }
            return isTent
        }

        let inRange = hinge == .closed && angle >= Self.enterAngle && angle <= Self.maxEnterAngle
        if let current = candidate, inRange, abs(angle - current.anchor) <= Self.stabilityTolerance {
            // Candidat conservé.
        } else {
            candidate = inRange ? (time, angle) : nil
        }
        return reevaluate(at: time)
    }

    mutating func reevaluate(at time: TimeInterval) -> Bool {
        if !isTent, let current = candidate, time - current.start >= Self.holdDuration {
            isTent = true
            candidate = nil
        }
        return isTent
    }
}
