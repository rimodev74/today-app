import Foundation

/// Échap dans la fenêtre principale : UN arbitre, un ordre écrit.
///
/// Quatre mécanismes se le disputaient — un moniteur pour les panneaux de page, deux boutons cachés
/// `.cancelAction` (la recherche, l'édition d'une liste), des `onExitCommand` qui n'agissaient que
/// champ focalisé — plus une notification (`closeRequest`) pour corriger l'ordre à la main. Deux
/// boutons `.cancelAction` montés ensemble laissaient AppKit choisir lequel partait.
///
/// Désormais chaque élément qui se ferme à Échap s'INSCRIT à son niveau (`View.escapeHandler`), et
/// un seul moniteur (`ContentView`) demande à l'arbitre. Le premier niveau actif ferme, et lui
/// seul ; personne d'actif, la touche continue son chemin.
@MainActor
final class EscapeRouter {
  /// Du plus proche au plus lointain : ce qui est par-dessus se ferme d'abord.
  enum Level: Int, Comparable {
    /// Un panneau de page (« Quand », rappel).
    case panel
    /// La recherche (⌘K).
    case search
    /// Un champ ponctuel : renommage dans la sidebar, palette de couleur d'une en-tête.
    case field
    /// La carte d'édition d'une tâche ou d'une en-tête.
    case editing

    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
  }

  /// Une inscription. Classe, pour que sa vue mette à jour `isActive` et `action` à chaque rendu
  /// sans se réinscrire.
  final class Handler {
    let level: Level
    var isActive: Bool
    var action: () -> Void
    fileprivate var order = 0

    init(level: Level, isActive: Bool, action: @escaping () -> Void) {
      self.level = level
      self.isActive = isActive
      self.action = action
    }
  }

  private var handlers: [Handler] = []
  private var nextOrder = 0

  init() {}

  func register(_ handler: Handler) {
    nextOrder += 1
    handler.order = nextOrder
    handlers.append(handler)
  }

  func unregister(_ handler: Handler) {
    handlers.removeAll { $0 === handler }
  }

  /// Rend `true` si quelque chose s'est fermé — la touche est alors consommée. À niveau égal, le
  /// dernier inscrit l'emporte : c'est le plus récemment paru.
  @discardableResult
  func handle() -> Bool {
    let winner = handlers.filter(\.isActive).min {
      ($0.level, -$0.order) < ($1.level, -$1.order)
    }
    winner?.action()
    return winner != nil
  }
}
