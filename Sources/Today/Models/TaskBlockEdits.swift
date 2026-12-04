import Foundation
import SwiftData

/// Les opérations sur un BLOC d'une liste (une en-tête et les tâches qui la suivent) et sur une
/// liste entière, sorties de `ListPageView` — une vue orchestre, elle ne calcule pas. Le bloc vient
/// de la page (ses lignes AFFICHÉES) : c'est elle qui sait ce qui fait un bloc.
extension TodoList {
  /// Range le bloc à la FIN de `target`, dans le même ordre. Passe par `TaskItem.move(to:)`, comme
  /// tout rangement : l'ancienne version écrivait `list` à la main et laissait `inboxProject` —
  /// une tâche rangée gardait la pastille d'un projet.
  static func move(_ block: [TaskItem], to target: TodoList) {
    var next = (target.tasks.map(\.sortIndex).max() ?? -1) + 1
    for item in block {
      item.move(to: target)
      item.sortIndex = next
      next += 1
    }
  }

  /// Copie le bloc juste APRÈS sa fin — jamais après l'en-tête seule, sinon les tâches d'origine se
  /// retrouveraient sous la copie. L'en-tête copiée prend « copie » et la couleur suivante de la
  /// palette : deux en-têtes identiques côte à côte se distingueraient mal. Insère sans enregistrer.
  func duplicate(block: [TaskItem], in context: ModelContext) {
    guard let first = block.first, let last = block.last else { return }
    let headerCopy = first.copy(into: self)
    headerCopy.title += " copie"
    let colors = PaletteColor.allCases
    if let current = first.headerColor, let index = colors.firstIndex(of: current) {
      headerCopy.headerColor = colors[(index + 1) % colors.count]
    } else {
      headerCopy.headerColor = colors.first
    }
    var next = last.sortIndex + 1
    for item in tasks where item.sortIndex >= next { item.sortIndex += block.count }
    headerCopy.sortIndex = next
    next += 1
    context.insert(headerCopy)
    for task in block.dropFirst() {
      let copy = task.copy(into: self)
      copy.sortIndex = next
      context.insert(copy)
      next += 1
    }
  }

  /// La liste copiée, juste après l'originale dans son projet. Insère sans enregistrer.
  func duplicate(in context: ModelContext) -> TodoList {
    let copy = TodoList(title: title + " copie", notes: notes, project: project)
    copy.sortIndex = sortIndex + 1
    context.insert(copy)
    for task in orderedTasks { context.insert(task.copy(into: copy)) }
    return copy
  }
}
