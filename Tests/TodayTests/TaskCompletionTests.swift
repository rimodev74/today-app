import SwiftData
import XCTest

@testable import Today

/// `TaskCompletion` : la coche des sept endroits qui cochent. Le cas qui a motivé la commande est
/// le dernier — une tâche liée cochée par la capsule ou le MCP n'envoyait rien à Rappels, et la
/// passe suivante la décochait.
@MainActor
final class TaskCompletionTests: XCTestCase {
  private var pushed: [(completed: Bool, id: String)] = []
  private func push(_ completed: Bool, _ id: String) { pushed.append((completed, id)) }

  override func setUp() {
    pushed = []
    UserDefaults.standard.set(true, forKey: TodoList.autoSortCompletedStorageKey)
  }

  override func tearDown() {
    UserDefaults.standard.removeObject(forKey: TodoList.autoSortCompletedStorageKey)
  }

  private func makeContext() throws -> ModelContext {
    let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    return ModelContext(try ModelContainer(for: schema, configurations: config))
  }

  private let schema = Schema([Project.self, TodoList.self, TaskItem.self, Subtask.self])

  /// a, b, c dans une liste, rangs 0…2.
  private func seed(_ ctx: ModelContext) -> (TodoList, [TaskItem]) {
    let list = TodoList(title: "l")
    ctx.insert(list)
    let tasks = ["a", "b", "c"].enumerated().map { index, title in
      let task = TaskItem(title: title, list: list)
      task.sortIndex = index
      ctx.insert(task)
      return task
    }
    return (list, tasks)
  }

  func testRelocate_laCocheeDescendLaDecocheeRemonte() throws {
    let ctx = try makeContext()
    let (list, tasks) = seed(ctx)

    TaskCompletion.toggle(tasks[0], placement: .relocate, in: ctx, push: push)
    XCTAssertEqual(list.orderedTasks.map(\.title), ["b", "c", "a"])
    XCTAssertTrue(tasks[0].isCompleted)
    XCTAssertNotNil(tasks[0].completedAt)

    TaskCompletion.toggle(tasks[0], placement: .relocate, in: ctx, push: push)
    XCTAssertEqual(list.orderedTasks.map(\.title), ["a", "b", "c"])
    XCTAssertNil(tasks[0].completedAt)
  }

  /// L'archive d'une liste, Archives, « Terminer la liste », la capsule, le MCP : rien ne bouge.
  func testInPlace_leRangNeBougePas() throws {
    let ctx = try makeContext()
    let (list, tasks) = seed(ctx)

    TaskCompletion.toggle(tasks[0], placement: .inPlace, in: ctx, push: push)

    XCTAssertEqual(list.orderedTasks.map(\.title), ["a", "b", "c"])
    XCTAssertTrue(tasks[0].isCompleted)
  }

  /// Recocher une cochée réécrirait `completedAt` (« Terminer la liste » sur une liste à moitié
  /// faite) et repousserait un état que Rappels porte déjà.
  func testSet_neTouchePasCeQuiEstDejaDansLEtatVoulu() throws {
    let ctx = try makeContext()
    let (_, tasks) = seed(ctx)
    tasks[0].reminderIdentifier = "R0"
    tasks[1].reminderIdentifier = "R1"
    TaskCompletion.toggle(tasks[0], placement: .inPlace, in: ctx, push: push)
    let firstCompletion = tasks[0].completedAt
    pushed = []

    TaskCompletion.set(tasks, completed: true, placement: .inPlace, in: ctx, push: push)

    XCTAssertEqual(tasks[0].completedAt, firstCompletion)
    XCTAssertEqual(pushed.map(\.id), ["R1"])
    XCTAssertTrue(tasks.allSatisfy(\.isCompleted))
  }

  /// Le scénario du bug : coche, enregistrement, ET l'état part chez Rappels — après SwiftData.
  /// Une tâche sans rappel n'envoie rien.
  func testLaCocheEnregistrePuisPartVersRappels() throws {
    let ctx = try makeContext()
    let (_, tasks) = seed(ctx)
    tasks[1].reminderIdentifier = "R1"
    try ctx.save()
    var unsavedWhenPushed: Bool?

    TaskCompletion.toggle(tasks[1], placement: .inPlace, in: ctx) { completed, id in
      unsavedWhenPushed = ctx.hasChanges
      self.push(completed, id)
    }
    TaskCompletion.toggle(tasks[0], placement: .inPlace, in: ctx, push: push)

    XCTAssertEqual(pushed.map(\.id), ["R1"])
    XCTAssertEqual(pushed.first?.completed, true)
    XCTAssertEqual(unsavedWhenPushed, false, "SwiftData a fini quand EventKit commence")
    XCTAssertFalse(ctx.hasChanges)
  }

  /// Enregistrement raté : rien ne part chez Rappels tant que le disque dit l'inverse — seulement
  /// au prochain enregistrement réussi.
  func testEnregistrementRate_lEnvoiAttendLeProchain() throws {
    // Un store sur disque relu par un contexte qui REFUSE d'enregistrer (cf. `CascadeDeleteTests`) :
    // un store en mémoire ne s'ouvre pas en lecture seule.
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("TaskCompletion-\(UUID().uuidString).store")
    defer { try? FileManager.default.removeItem(at: url) }
    let seeding = ModelContext(
      try ModelContainer(
        for: schema, configurations: ModelConfiguration(schema: schema, url: url)))
    let (_, seeded) = seed(seeding)
    seeded[0].reminderIdentifier = "R0"
    try seeding.save()
    let ctx = ModelContext(
      try ModelContainer(
        for: schema,
        configurations: ModelConfiguration(schema: schema, url: url, allowsSave: false)))
    let task = try XCTUnwrap(
      try ctx.fetch(FetchDescriptor<TaskItem>()).first { $0.reminderIdentifier == "R0" })

    TaskCompletion.toggle(task, placement: .inPlace, in: ctx, push: push)
    XCTAssertTrue(pushed.isEmpty)
    XCTAssertTrue(task.isCompleted, "rien n'est annulé")

    NotificationCenter.default.post(name: ModelContext.didSave, object: ctx)
    XCTAssertEqual(pushed.map(\.id), ["R0"])
  }
}
