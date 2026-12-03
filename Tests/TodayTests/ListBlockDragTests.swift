import SwiftData
import XCTest

@testable import Today

/// Ce que la page d'une liste a rendu à `Models/` en quittant son propre moteur de glissement : la
/// visée d'un bloc, le trou d'une en-tête, l'édition différée, les opérations de bloc.
@MainActor
final class ListBlockDragTests: XCTestCase {
  private func frame(_ y: CGFloat, _ h: CGFloat = 20) -> CGRect {
    CGRect(x: 0, y: y, width: 100, height: h)
  }

  /// Deux blocs : hA (0–20), a1 (20–40) | hB (40–60), b1 (60–80).
  private func twoBlocks() -> ([TaskItem], [TaskRowKey: CGRect]) {
    let items = ["hA", "a1", "hB", "b1"].map { TaskItem(title: $0) }
    var frames: [TaskRowKey: CGRect] = [:]
    for (i, t) in items.enumerated() { frames[.task(t.persistentModelID)] = frame(CGFloat(i) * 20) }
    return (items, frames)
  }

  /// Le repli = le bloc moins son en-tête, PLUS son champ « Nouvelle tâche ». Le bloc du dessous
  /// voit son centre remonter d'autant.
  func testBlockTargetingFoldsTheFieldAndLiftsTheBlocksBelow() throws {
    let (items, frames) = twoBlocks()
    let ids = items.map(\.persistentModelID)
    let targeting = try XCTUnwrap(
      TaskPageReorder.BlockTargeting.make(
        blocks: [[ids[0], ids[1]], [ids[2], ids[3]]], dragged: 0, others: [ids[2], ids[3]],
        frames: frames, fieldHeight: 10))

    XCTAssertEqual(targeting.collapse, 30)
    XCTAssertEqual(targeting.candidates.map(\.insert), [0])
    XCTAssertEqual(targeting.candidates.first?.center ?? 0, 60 - 30, accuracy: 0.001)
  }

  /// Le rang d'un bloc se lit par IDENTITÉ dans `others`, cochées masquées comprises : les cumuler
  /// à partir des lignes visibles posait l'en-tête trop haut.
  func testABlockRankCountsHiddenArchivedTasks() throws {
    let (items, frames) = twoBlocks()
    let ids = items.map(\.persistentModelID)
    let archived = TaskItem(title: "cochée").persistentModelID
    let targeting = try XCTUnwrap(
      TaskPageReorder.BlockTargeting.make(
        blocks: [[ids[0], ids[1]], [ids[2], ids[3]]], dragged: 1,
        others: [ids[0], ids[1], archived], frames: frames, fieldHeight: 0))

    XCTAssertEqual(targeting.candidates.map(\.insert), [0])
    XCTAssertEqual(targeting.candidates.first?.center ?? 0, 20, accuracy: 0.001)
  }

  /// Le trou d'une en-tête épouse sa pilule : ses marges, hors de son fond, en sont retirées.
  func testTheHoleOfAHeaderDropsItsMargins() throws {
    let (items, frames) = twoBlocks()
    let reorder = TaskPageReorder()
    reorder.measured(frames)
    reorder.begin([items[3]], in: items, hole: .init(top: 5, bottom: 3))
    let hole = try XCTUnwrap(reorder.placeholder())

    XCTAssertEqual(hole.height, 12)
    XCTAssertEqual(hole.minY, 65)
    reorder.end()
    XCTAssertEqual(reorder.holeInset, .init())
  }

  // MARK: Édition différée d'une ligne créée

  func testARequestedEditOpensOnTheNextTick() {
    let task = TaskItem(title: "neuve")
    var focus = TaskFocus()
    focus.requestEdit(id: task.persistentModelID)

    XCTAssertTrue(focus.applyPendingEdit(id: task.persistentModelID))
    XCTAssertTrue(focus.isEditing(task))
  }

  /// Un clic ailleurs, une fermeture, ou une demande plus récente entre-temps : la carte ne se
  /// rouvre PAS sous la main de l'utilisateur.
  func testARequestOverriddenInBetweenIsDropped() {
    let first = TaskItem(title: "1")
    let other = TaskItem(title: "2")
    var focus = TaskFocus()

    focus.requestEdit(id: first.persistentModelID)
    focus.select(other)
    XCTAssertFalse(focus.applyPendingEdit(id: first.persistentModelID))
    XCTAssertTrue(focus.isSelected(other))

    focus.requestEdit(id: first.persistentModelID)
    focus.dismiss()
    XCTAssertFalse(focus.applyPendingEdit(id: first.persistentModelID))

    focus.requestEdit(id: first.persistentModelID)
    focus.requestEdit(id: other.persistentModelID)
    XCTAssertFalse(focus.applyPendingEdit(id: first.persistentModelID))
  }

  // MARK: Opérations de bloc

  private func context() throws -> ModelContext {
    let schema = Schema([Project.self, TodoList.self, TaskItem.self, Subtask.self])
    let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    return ModelContext(try ModelContainer(for: schema, configurations: config))
  }

  /// Le bug de `moveHeader` : il écrivait `list` à la main et laissait `inboxProject`. Le bloc
  /// passe désormais par `TaskItem.move(to:)`, et se pose à la FIN de la cible, dans son ordre.
  func testMovingABlockFilesItAtTheEndAndDropsTheInboxProject() throws {
    let ctx = try context()
    let project = Project(title: "P")
    let source = TodoList(title: "source")
    let target = TodoList(title: "cible")
    for m in [project, source, target] as [any PersistentModel] { ctx.insert(m) }
    let existing = TaskItem(title: "déjà là", list: target)
    existing.sortIndex = 4
    let header = TaskItem(title: "h", isHeader: true, list: source)
    let task = TaskItem(title: "t", list: source)
    task.inboxProject = project
    for t in [existing, header, task] { ctx.insert(t) }

    TodoList.move([header, task], to: target)

    XCTAssertEqual(target.orderedTasks.map(\.title), ["déjà là", "h", "t"])
    XCTAssertNil(task.inboxProject)
  }

  /// La copie se pose APRÈS la fin du bloc : les tâches d'origine restent sous leur en-tête.
  func testDuplicatingABlockPutsTheCopyAfterIt() throws {
    let ctx = try context()
    let list = TodoList(title: "l")
    ctx.insert(list)
    let titles = ["h", "t", "h2"]
    let items = titles.enumerated().map { i, title in
      let item = TaskItem(title: title, isHeader: title.hasPrefix("h"), list: list)
      item.sortIndex = i
      ctx.insert(item)
      return item
    }

    list.duplicate(block: [items[0], items[1]], in: ctx)

    XCTAssertEqual(list.orderedTasks.map(\.title), ["h", "t", "h copie", "t", "h2"])
  }
}
