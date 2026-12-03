import Foundation
import SwiftData

/// LA coche — le seul chemin par lequel un geste coche ou décoche une tâche : bascule, règle de rang,
/// enregistrement, puis l'état part vers Rappels.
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

  /// Écrit l'état d'une complétion chez Apple, par IDENTIFIANT de rappel : une chaîne survit à ce
  /// que SwiftData pourrait effacer entre l'enregistrement raté et le suivant.
  typealias Push = (_ completed: Bool, _ reminderIdentifier: String) -> Void

  static func toggle(
    _ task: TaskItem, placement: Placement, in context: ModelContext, push: @escaping Push
  ) {
    set([task], completed: !task.isCompleted, placement: placement, in: context, push: push)
  }

  /// Ne touche que les tâches qui changent d'état : recocher une cochée réécrirait `completedAt`.
  ///
  /// EventKit APRÈS SwiftData, et seulement si l'enregistrement a réussi — sinon au prochain qui
  /// réussit (`runAfterNextSave`) : la règle de CLAUDE.md § Les données, la même que pour une
  /// suppression.
  static func set(
    _ tasks: [TaskItem], completed: Bool, placement: Placement, in context: ModelContext,
    push: @escaping Push
  ) {
    let changing = tasks.filter { $0.isCompleted != completed }
    guard !changing.isEmpty else { return }
    for task in changing {
      task.toggleCompletion()
      guard placement == .relocate, let list = task.list else { continue }
      if completed { list.moveToEndOfSection(task) } else { list.moveAboveCompleted(task) }
    }
    let linked = changing.compactMap(\.reminderIdentifier)
    let send = { for id in linked { push(completed, id) } }
    if context.saveReportingSuccess() { send() } else { context.runAfterNextSave(send) }
  }
}
