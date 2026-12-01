import SwiftData
import XCTest

@testable import Today

/// Les cibles du « Déplacer vers… », lues une fois par page puis écartées par rangée. Ces tests
/// tiennent ce que le menu faisait avant (groupement par projet, ordre de première apparition,
/// listes libres en dernier) et l'égalité dont `TaskRow: Equatable` dépend.
final class MoveTargetsTests: XCTestCase {
  private var context: ModelContext!

  override func setUpWithError() throws {
    let schema = Schema([Area.self, Project.self, TodoList.self, TaskItem.self, Subtask.self])
    let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    context = ModelContext(try ModelContainer(for: schema, configurations: config))
  }

  private func project(_ title: String) -> Project {
    let project = Project(title: title)
    context.insert(project)
    return project
  }

  private func list(_ title: String, in project: Project? = nil) -> TodoList {
    let list = TodoList(title: title, project: project)
    context.insert(list)
    return list
  }

  private func area(_ title: String, sortIndex: Int = 0) -> Area {
    let area = Area(title: title)
    area.sortIndex = sortIndex
    context.insert(area)
    return area
  }

  /// Toutes les entités insérées : c'est ce que les pages passent (leurs `@Query`).
  private func index(lists: [TodoList]) throws -> MoveTargetIndex {
    MoveTargetIndex(
      projects: try context.fetch(FetchDescriptor<Project>()),
      areas: try context.fetch(FetchDescriptor<Area>()), lists: lists)
  }

  /// « Zone/Projet:listes », puis « -:listes libres ».
  private func groups(_ targets: MoveTargets) -> [String] {
    targets.areas.flatMap { area in
      area.projects.map {
        "\(area.title.map { "\($0)/" } ?? "")\($0.title):"
          + $0.lists.map(\.title).joined(separator: ",")
      }
    }
      + (targets.looseLists.isEmpty
        ? [] : ["-:" + targets.looseLists.map(\.title).joined(separator: ",")])
  }

  func testGroupeParProjetDansLOrdreManuelListesLibresEnDernier() throws {
    let a = project("A")
    let b = project("B")
    b.sortIndex = 0
    a.sortIndex = 1
    let lists = [list("libre1"), list("a1", in: a), list("b1", in: b), list("a2", in: a)]
    lists[3].sortIndex = 1
    XCTAssertEqual(groups(try index(lists: lists).excluding(nil)), ["B:b1", "A:a1,a2", "-:libre1"])
  }

  /// Le cas du bug : un projet sans aucune liste est une destination (« Sans liste »).
  func testUnProjetSansListeEstPropose() throws {
    _ = project("Vide")
    let targets = try index(lists: []).excluding(nil)
    XCTAssertEqual(groups(targets), ["Vide:"])
    XCTAssertFalse(targets.isEmpty)
  }

  /// Deux projets homonymes dans deux zones restent DEUX destinations, chacun avec ses listes.
  func testDeuxProjetsHomonymesNeFusionnentPas() throws {
    let dv = area("Double Vision", sortIndex: 0)
    let cg = area("Com & Go", sortIndex: 1)
    let first = project("Agence")
    first.area = dv
    let second = project("Agence")
    second.area = cg
    let loose = project("Perso")
    let l = list("clients", in: second)
    let targets = try index(lists: [l]).excluding(nil)
    XCTAssertEqual(groups(targets), ["Perso:", "Double Vision/Agence:", "Com & Go/Agence:clients"])
    XCTAssertTrue(targets.areas[2].projects[0].project === second)
    _ = loose
  }

  func testLaListeDeLaTacheEstEcartee() throws {
    let a = project("A")
    let lists = [list("a1", in: a), list("a2", in: a), list("libre")]
    lists[1].sortIndex = 1
    let targets = try index(lists: lists).excluding(lists[0].persistentModelID)
    XCTAssertEqual(targets.lists.map(\.title), ["a2", "libre"])
    XCTAssertEqual(groups(targets), ["A:a2", "-:libre"])
  }

  /// Le projet reste proposé quand sa seule liste est celle de la tâche : « Sans liste » l'en sort.
  func testUnProjetDontToutesLesListesSontEcarteesResteSansListe() throws {
    let a = project("A")
    let a1 = list("a1", in: a)
    let libre = list("libre")
    XCTAssertEqual(
      groups(try index(lists: [a1, libre]).excluding(a1.persistentModelID)), ["A:", "-:libre"])
  }

  func testIsEmptyQuandIlNeResteQueLaListeDeLaTache() throws {
    let only = list("seule")
    let index = try index(lists: [only])
    XCTAssertTrue(index.excluding(only.persistentModelID).isEmpty)
    XCTAssertFalse(index.excluding(nil).isEmpty)
    XCTAssertTrue(try self.index(lists: []).excluding(nil).isEmpty)
  }

  /// `TaskRow.==` : même index et même liste écartée ⇒ égal ; sinon la rangée doit se rejouer.
  func testEgaliteSuitLesIdentifiantsEtLaListeEcartee() throws {
    let one = list("un")
    let two = list("deux")
    let index = try index(lists: [one, two])
    XCTAssertEqual(index.excluding(one.persistentModelID), index.excluding(one.persistentModelID))
    XCTAssertNotEqual(
      index.excluding(one.persistentModelID), index.excluding(two.persistentModelID))
    XCTAssertEqual(
      try self.index(lists: [one, two]).excluding(nil),
      try self.index(lists: [one, two]).excluding(nil))
    XCTAssertNotEqual(
      try self.index(lists: [one, two]).excluding(nil), try self.index(lists: [one]).excluding(nil))
    // Un projet de plus, ou renommé : les rangées doivent le voir.
    let before = try self.index(lists: [one])
    let p = project("P")
    XCTAssertNotEqual(before, try self.index(lists: [one]))
    let named = try self.index(lists: [one])
    p.title = "Q"
    XCTAssertNotEqual(named, try self.index(lists: [one]))
  }
}
