import Foundation
import SwiftData

/// LA coche — le seul chemin par lequel un geste coche ou décoche une tâche : bascule, règle de rang,
/// envoi vers Rappels, enregistrement.
///
/// Sept endroits l'écrivaient chacun à sa façon, avec trois comportements. Les deux qui
/// n'envoyaient rien à Rappels (la capsule, le MCP) avaient un bug réel : une tâche liée, cochée
/// là, se DÉCOCHAIT une seconde plus tard. L'enregistrement réveille la passe
/// (`RemindersSyncPass.syncCompletionsFromReminders`), qui lit Rappels « non coché » ; aucune
/// écriture d'ici n'étant notée (`completionWrittenAt == nil`), `acceptsAppleCompletion` disait
/// oui, et Rappels l'emportait. Rien ne poussait jamais la complétion app → Rappels.
///
/// `push` n'a PAS de valeur par défaut, comme le `forget` de `TodoList.delete` : `Models/` ne
/// connaît pas `RemindersService`, et un appelant qui l'oublierait recréerait ce bug en silence.
/// La page enveloppe l'appel dans SA transaction animée (cf. CLAUDE.md § Animations).
@MainActor
enum TaskCompletion {
  /// Ce que la coche fait du rang. `.relocate` : la cochée descend en fin de section, la décochée
  /// remonte en tête (`TodoList.moveToEndOfSection` / `moveAboveCompleted`, réglage compris).
  /// `.inPlace` : rien ne bouge — c'est le comportement d'aujourd'hui sur l'archive d'une liste,
  /// la page Archives, « Terminer la liste », la capsule et le MCP.
  enum Placement { case relocate, inPlace }

  /// Écrit l'état d'une complétion chez Apple, par identifiant de rappel.
  typealias Push = (_ completed: Bool, _ reminderIdentifier: String) -> Void

  static func toggle(
    _ task: TaskItem, placement: Placement, in context: ModelContext, push: Push
  ) {
    set([task], completed: !task.isCompleted, placement: placement, in: context, push: push)
  }

  /// Ne touche que les tâches qui changent d'état : recocher une cochée réécrirait `completedAt`.
  ///
  /// L'envoi vers Rappels part TOUT DE SUITE, l'enregistrement à la fin du geste
  /// (`saveWhenSettled`, après l'animation) — l'exception assumée à « EventKit après SwiftData ».
  /// Attendre l'enregistrement rouvrait le bug ci-dessus : une passe tombée entre la coche et lui
  /// lisait Rappels « non coché » sans écriture notée, et défaisait la coche — deux coches à moins
  /// d'une seconde d'écart y suffiraient. Et une complétion n'a pas le risque d'une suppression :
  /// aucun identifiant ne meurt. Si l'enregistrement rate, Rappels porte l'état que l'utilisateur a
  /// choisi, la tâche aussi en mémoire, et au lancement suivant Apple fait foi : les deux côtés
  /// convergent sur son geste.
  static func set(
    _ tasks: [TaskItem], completed: Bool, placement: Placement, in context: ModelContext,
    push: Push
  ) {
    let changing = tasks.filter { $0.isCompleted != completed }
    guard !changing.isEmpty else { return }
    for task in changing {
      task.toggleCompletion()
      guard placement == .relocate, let list = task.list else { continue }
      if completed { list.moveToEndOfSection(task) } else { list.moveAboveCompleted(task) }
    }
    for id in changing.compactMap(\.reminderIdentifier) { push(completed, id) }
    context.saveWhenSettled()
  }
}
