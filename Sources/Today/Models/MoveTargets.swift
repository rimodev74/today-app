import SwiftData

/// Les destinations du « Déplacer vers… », lues UNE fois par page.
///
/// Chaque rangée filtrait avant `activeLists` en relisant `persistentModelID` de chaque liste (et
/// `==` de `TaskRow` le refaisait pour comparer), puis son menu relisait `project?.title` de chacune
/// pour les grouper : N lectures SwiftData par rangée et par rendu, pour une réponse identique d'une
/// rangée à l'autre. L'index lit tout une seule fois ; chaque rangée n'a plus qu'à écarter sa liste,
/// sur des valeurs ordinaires.
///
/// L'index part des PROJETS, pas des listes : un projet sans liste reste une destination (« Sans
/// liste »), et il disparaissait du menu quand on le dérivait des listes. Il suit la sidebar — mêmes
/// zones, même ordre (cf. `AreaGrouping`) — et groupe par IDENTITÉ : deux projets homonymes dans deux
/// zones fusionnaient leurs listes quand on groupait par titre.
struct MoveTargetIndex: Equatable {
  struct ListEntry {
    let list: TodoList
    let id: PersistentIdentifier
  }

  struct ProjectEntry {
    let project: Project
    let id: PersistentIdentifier
    let title: String
    let lists: [ListEntry]
  }

  struct AreaEntry {
    /// `nil` = les projets hors zone, en tête.
    let id: PersistentIdentifier?
    let title: String?
    let projects: [ProjectEntry]
  }

  let areas: [AreaEntry]
  /// Les listes sans projet (l'Inbox comprise), proposées en dernier.
  let loose: [ListEntry]
  /// Tout ce que `==` compare, à part : un tableau dont le stockage est partagé entre toutes les
  /// rangées d'une page se compare en temps constant.
  private let signature: [PersistentIdentifier]
  /// Les titres entrent dans l'égalité : renommer un projet ou une zone doit rafraîchir le menu des
  /// rangées, qui sont `Equatable` et ne se redessineraient pas sinon.
  private let titles: [String?]

  /// `projects` dans n'importe quel ordre (l'index les range comme la sidebar) ; `lists` = les
  /// listes proposables (non archivées). Une lecture de `project` par liste, une de `area` par projet.
  init(projects: [Project], areas: [Area], lists: [TodoList]) {
    let projects = sortedByKey(
      projects, key: { ($0.sortIndex, $0.createdAt) }, areInIncreasingOrder: <)
    var byProject: [PersistentIdentifier: [ListEntry]] = [:]
    var loose: [ListEntry] = []
    for list in sortedByKey(lists, key: { ($0.sortIndex, $0.createdAt) }, areInIncreasingOrder: <) {
      let entry = ListEntry(list: list, id: list.persistentModelID)
      if let project = list.project {
        byProject[project.persistentModelID, default: []].append(entry)
      } else {
        loose.append(entry)
      }
    }
    self.areas = AreaGrouping(projects: projects, areas: areas).sections.compactMap { section in
      guard !section.projects.isEmpty else { return nil }
      return AreaEntry(
        id: section.area?.persistentModelID, title: section.area?.title,
        projects: section.projects.map {
          let id = $0.persistentModelID
          return ProjectEntry(project: $0, id: id, title: $0.title, lists: byProject[id] ?? [])
        })
    }
    self.loose = loose
    signature =
      self.areas.flatMap { area in
        area.projects.flatMap { [$0.id] + $0.lists.map(\.id) }
      } + loose.map(\.id)
    titles = self.areas.flatMap { [$0.title] + $0.projects.map(\.title) }
  }

  /// Les cibles d'UNE rangée : toutes sauf la liste de la tâche.
  func excluding(_ own: PersistentIdentifier?) -> MoveTargets {
    MoveTargets(index: self, excluded: own)
  }

  static func == (a: MoveTargetIndex, b: MoveTargetIndex) -> Bool {
    a.signature == b.signature && a.titles == b.titles
  }
}

/// Ce qu'une rangée reçoit : l'index de la page, et la liste à écarter (la sienne).
struct MoveTargets: Equatable {
  let index: MoveTargetIndex
  let excluded: PersistentIdentifier?

  struct ProjectGroup: Identifiable {
    let id: PersistentIdentifier
    let title: String
    let project: Project
    /// Peut être vide : le projet reste proposé, « Sans liste » y rattache la tâche (cf.
    /// `TaskItem.inboxProject`).
    let lists: [TodoList]
  }

  struct AreaGroup: Identifiable {
    /// `nil` = hors zone. Une seule section porte `nil`, l'identité reste unique.
    let id: PersistentIdentifier?
    let title: String?
    let projects: [ProjectGroup]
  }

  /// Les projets par zone, dans l'ordre de la sidebar, chacun avec ses listes moins celle de la tâche.
  var areas: [AreaGroup] {
    index.areas.map { area in
      AreaGroup(
        id: area.id, title: area.title,
        projects: area.projects.map { project in
          ProjectGroup(
            id: project.id, title: project.title, project: project.project,
            lists: project.lists.filter { $0.id != excluded }.map(\.list))
        })
    }
  }

  /// Les listes sans projet, moins celle de la tâche.
  var looseLists: [TodoList] {
    index.loose.filter { $0.id != excluded }.map(\.list)
  }

  /// Toutes les listes proposées : projets d'abord, dans l'ordre du menu, puis les libres.
  var lists: [TodoList] {
    areas.flatMap { $0.projects.flatMap(\.lists) } + looseLists
  }

  /// Vide seulement s'il n'y a ni projet ni autre liste libre.
  var isEmpty: Bool { index.areas.isEmpty && looseLists.isEmpty }

  static func == (a: MoveTargets, b: MoveTargets) -> Bool {
    a.excluded == b.excluded && a.index == b.index
  }
}
