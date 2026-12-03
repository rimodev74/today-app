import AppKit
import SwiftData
import SwiftUI

struct SidebarView: View {
  @Binding var selection: SidebarSelection?
  @Binding var searchPresented: Bool
  /// Posée à la création d'une liste : sa page y réagit en passant son TITRE en édition.
  /// Cf. `ContentView.pendingTitleFocus`.
  @Binding var pendingTitleFocus: PersistentIdentifier?

  @Environment(\.modelContext) private var modelContext
  /// Supprimer une liste ou un projet emporte ses tâches ; leurs rappels Apple doivent partir avec
  /// elles (cf. `TodoList.delete(from:in:forget:)`).
  @Environment(RemindersService.self) private var remindersService
  @Environment(ProjectCovers.self) private var covers
  /// Le rangement par glisser : la sidebar y publie ses lignes d'accueil et lit celle qu'on
  /// survole. Elle n'écrit RIEN au relâchement — c'est la page qui tire qui conclut son geste
  /// (cf. `dropTaskDrag`), comme c'est elle qui l'a commencé.
  @Environment(SidebarDrop.self) private var filing
  /// Les anneaux et les badges, tenus HORS de ce corps (cf. `SidebarTally`).
  @State private var tally = SidebarTally()
  @Query(sort: [SortDescriptor(\Project.sortIndex), SortDescriptor(\Project.createdAt)])
  private var projects: [Project]
  @Query(sort: [SortDescriptor(\Area.sortIndex), SortDescriptor(\Area.createdAt)])
  private var areas: [Area]

  /// Change de destination SANS animer. Une simple `selection = …` hérite de la transaction
  /// ambiante posée par le geste de clic (`sidebarRow`/`DragGesture`), qui porte une animation
  /// implicite côté AppKit — d'où le fondu des lignes de la page qui apparaissait à chaque clic
  /// alors qu'aucun `withAnimation` ne le demandait.
  private func navigate(to destination: SidebarSelection) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { selection = destination }
  }

  /// Un seul état de renommage pour toute la sidebar : projets et listes ne peuvent
  /// pas être édités en même temps, deux états séparés se désynchroniseraient.
  @State private var editingID: PersistentIdentifier?
  // Brouillon du renommage en cours : jamais écrit dans `list.title`/`project.title` avant la
  // SORTIE du champ (cf. `editableTitle`), pour que la page de la liste/du projet — qui lit la
  // même propriété — ne se mette pas à jour frappe par frappe en même temps que la sidebar.
  @State private var draftTitle: String = ""
  // Écriture du brouillon dans le modèle, posée par le champ actif (cf. `editableTitle`).
  // Indispensable pour que N'IMPORTE QUELLE sortie sauvegarde : `editingID = nil` DÉTRUIT le
  // champ, et son `.onChange(of: renameFocused)` — seul point de sauvegarde côté champ — ne
  // s'exécute alors jamais. Un clic sur une autre ligne jetait donc la saisie.
  @State private var applyDraft: (() -> Void)?
  @FocusState private var renameFocused: Bool
  // Surveillance des clics pendant un renommage (cf. `clickOutsideMonitor` dans le body).
  @State private var clickMonitor: Any?

  // Liste/projet en attente de confirmation de suppression (non-vide) ⇒ alerte affichée.
  @State private var deletionCandidate: DeletionCandidate?
  /// Le projet dont la palette est ouverte. Un identifiant et pas un `Bool` : le popover s'ancre sur
  /// UNE rangée précise, et les rangées sont toutes rendues par la même fonction.
  @State private var palettePickerID: PersistentIdentifier?
  /// Dépliage en attente d'un survol soutenu (cf. `projectsGroup`'s `.onChange(of: filing.hovered)`).
  @State private var pendingExpand: Task<Void, Never>?

  private enum DeletionCandidate: Identifiable {
    case list(TodoList)
    case project(Project)
    var id: PersistentIdentifier {
      switch self {
      case .list(let l): return l.persistentModelID
      case .project(let p): return p.persistentModelID
      }
    }
  }

  // MARK: Réordonnancement (drag) — même moteur que la liste de tâches (mesure des positions de
  // repos, ligne soulevée qui suit le curseur, voisines qui s'écartent, ordre écrit au drop),
  // adapté à la hiérarchie. Un PROJET se réordonne entre projets en emmenant ses listes comme un
  // bloc (jamais dans une liste), et CHANGE de zone s'il se pose sous un autre en-tête de zone ;
  // une LISTE se réordonne et peut CHANGER de projet. Les en-têtes de zone ne s'empoignent pas.
  // `dragID` = ligne empoignée ; `draggedKeys` = son groupe ; `motion` sa translation sous le
  // curseur, les décalages des autres lignes et le trou ; `rowFrames` la position de repos mesurée
  // de chaque ligne (gelée pendant le drag).
  //
  // `motion` change à CHAQUE IMAGE du geste : le corps ne le lit JAMAIS, seuls les modificateurs
  // `SidebarRowDragOffset` et `SidebarReorderPlaceholder` le font (cf. `SidebarDragMotion`). Le lire
  // ici rejouerait toute la sidebar à chaque image.
  @State private var dragID: PersistentIdentifier?
  @State private var dragIsProject = false
  @State private var motion = SidebarDragMotion<RowKey>()
  @State private var draggedKeys: [RowKey] = []
  @State private var rowFrames: [RowKey: CGRect] = [:]

  private static let dragSpace = "sidebarReorder"

  /// Clé de mesure d'une ligne. Un projet et sa rangée « + » partagent le `persistentModelID` du
  /// projet : l'énum les distingue pour que leurs cadres ne s'écrasent pas.
  private enum RowKey: Hashable {
    /// L'en-tête d'une zone : mesuré pour que le glisser d'un projet sache sous quelle zone il tombe,
    /// jamais empoigné lui-même.
    case area(PersistentIdentifier)
    case project(PersistentIdentifier)
    case list(PersistentIdentifier)
    case addList(PersistentIdentifier)
  }

  private struct RowFrameKey: PreferenceKey {
    static let defaultValue: [RowKey: CGRect] = [:]
    static func reduce(value: inout [RowKey: CGRect], nextValue: () -> [RowKey: CGRect]) {
      value.merge(nextValue()) { _, new in new }
    }
  }

  /// Les lignes qui ACCUEILLENT une tâche venue d'une page, mesurées dans le repère GLOBAL.
  ///
  /// Séparée de `RowFrameKey`, qui mesure dans `dragSpace` pour le réordonnancement de la sidebar :
  /// ce sont deux questions distinctes, dans deux repères distincts, et les fondre obligerait à
  /// convertir l'une des deux à chaque lecture. Ce n'est pas non plus un « second stockage des
  /// cadres » au sens du piège documenté — celui-là parle de deux mesures qui nourrissent le MÊME
  /// calcul de décalage, dont une seule gelait. Ici rien n'alimente de décalage.
  private struct DropRowKey: PreferenceKey {
    static let defaultValue: [SidebarDropRow: CGRect] = [:]
    static func reduce(
      value: inout [SidebarDropRow: CGRect], nextValue: () -> [SidebarDropRow: CGRect]
    ) {
      value.merge(nextValue()) { _, new in new }
    }
  }

  private let smartLists: [SmartList] = [.all, .today, .upcoming, .archive]

  var body: some View {
    VStack(spacing: 0) {
      ProfileCard()
        .padding(.horizontal, 10)
        .padding(.top, 12)  // dégage les feux tricolores intégrés à la sidebar

      searchButton
        .padding(.horizontal, 10)
        .padding(.top, 8)

      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          smartListGroup

          Divider()
            .padding(.vertical, 10)
            .padding(.horizontal, 8)

          projectsGroup
        }
        .padding(.horizontal, 10)
        .padding(.top, 24)  // détache la zone de navigation du bloc profil + recherche
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollContentBackground(.hidden)
      // Le clic droit de la barre latérale crée ce qu'elle range. Une ligne qui a son propre menu
      // (projet, liste, zone) le garde : SwiftUI sert le menu le plus proche du clic.
      .contextMenu {
        Button("Nouveau projet", action: addProject)
        Button("Nouvelle zone") { addArea(containing: nil) }
      }
      // `.hidden` laisse macOS réafficher la barre au défilement ; `.never` seul la supprime.
      .scrollIndicators(.never)
      // Fondu en haut du défilement : sans lui, une ligne qui passait sous le champ de recherche
      // était tranchée net au pixel. Un masque dégradé plutôt qu'un calque flou par-dessus — la
      // sidebar est translucide (vibrancy), n'importe quel voile opaque y ferait une bande grise
      // en mode sombre comme en clair.
      // ponytail: masque à opacité, pas de flou variable — plafond : le texte s'efface au lieu de
      // se brouiller. Passer à un CIFilter de flou progressif si ça se voit.
      .mask {
        VStack(spacing: 0) {
          LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
            .frame(height: 16)
          Color.black
        }
      }
    }
    .safeAreaInset(edge: .bottom) { bottomBar }
    .background {
      // Le jour et le réglage de l'anneau entrent dans l'égalité : sans eux, `.equatable()`
      // figeait les compteurs à minuit ou au changement du réglage, jusqu'à la prochaine écriture.
      SidebarTallySource(
        tally: tally, day: Calendar.current.startOfDay(for: Date()),
        resetsDaily: TaskItem.progressResetsDaily
      ).equatable()
    }
    // Ce que le menu *Fichier* atteint ici. Les deux créations n'existaient qu'en bas de la
    // sidebar et au clic droit : rien ne les annonçait, et aucune n'avait de raccourci.
    .focusedSceneValue(\.newProject, MenuAction(id: "newProject", run: addProject))
    .focusedSceneValue(
      \.newList,
      // L'`uuid` du projet visé dans l'id : la cible change avec la sélection, et un id constant
      // aurait figé ⌘⌥N sur le premier projet visité.
      listTarget.map { project in
        MenuAction(id: "newList.\(project.uuid)") { addList(to: project) }
      }
    )
    // Suppression uniquement via le clic droit → « Supprimer » (cf. `contextMenu` de `projectRow`/
    // `listRow`) : pas de raccourci clavier (⌫) sur la sélection de la sidebar.
    // Confirmation seulement si l'élément n'est pas vide ; sinon la suppression est immédiate
    // (cf. `requestDelete`).
    .alert(
      deletionCandidate.map(alertTitle) ?? "",
      isPresented: Binding(
        get: { deletionCandidate != nil },
        set: { if !$0 { deletionCandidate = nil } }
      ),
      presenting: deletionCandidate
    ) { candidate in
      Button("Supprimer", role: .destructive) {
        performDelete(candidate)
        deletionCandidate = nil
      }
      Button("Annuler", role: .cancel) { deletionCandidate = nil }
    } message: { candidate in
      Text(alertMessage(candidate))
    }
    .onChange(of: editingID) { _, id in clickOutsideMonitor(active: id != nil) }
    // Le moniteur ne se démonte QUE sur `editingID` : disparaître pendant un renommage (fermeture
    // de la fenêtre, sidebar repliée) le laissait installé pour la vie du process.
    .onDisappear { clickOutsideMonitor(active: false) }
  }

  /// Sortie du renommage au clic AILLEURS dans la fenêtre. Rien ne le provoque tout seul : cliquer
  /// une zone SwiftUI non focusable (liste de tâches, fond de la sidebar) ne fait PAS démissionner
  /// le first responder AppKit — le champ gardait le focus, donc `renameFocused` ne bougeait pas et
  /// l'édition restait ouverte. Un moniteur d'événements local plutôt qu'un tap catcher : il couvre
  /// toute la fenêtre, y compris la zone de contenu, que la sidebar ne peut pas envelopper.
  private func clickOutsideMonitor(active: Bool) {
    if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    clickMonitor = nil
    guard active else { return }
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
      guard let window = event.window,
        let editor = window.firstResponder as? NSView
      else { return event }
      // Clic DANS le champ (repositionner le curseur, sélectionner un mot) : on ne sort pas.
      // Test sur le CADRE de l'éditeur de champ, pas sur la parenté des vues : SwiftUI rend toute
      // la fenêtre dans une seule NSHostingView, donc `hitTest` renvoie ce même conteneur pour
      // n'importe quel clic — l'éditeur en est toujours un descendant, et le test « clic dedans »
      // était toujours vrai partout dans la sidebar.
      if editor.convert(editor.bounds, to: nil).contains(event.locationInWindow) { return event }
      endRename()
      return event  // le clic poursuit sa route : sélectionner une autre ligne marche toujours
    }
  }

  // MARK: Recherche

  /// Ce n'est plus un champ mais un bouton : la saisie et les résultats vivent dans la recherche
  /// rapide révélée dans la fenêtre (cf. `QuickFindPanel`), pas dans la sidebar. Il garde l'allure d'un champ de
  /// recherche (capsule, loupe, placeholder gris) pour rester lisible comme tel.
  private var searchButton: some View {
    Button {
      searchPresented = true
    } label: {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .font(.system(size: 12))
        Text("Rechercher…")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 6)
      .padding(.horizontal, 12)
      .contentShape(RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
      .background(
        rowHoverFill, in: RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
    }
    .buttonStyle(.plain)
  }

  // MARK: Listes intelligentes

  /// Pomodoro fait partie du groupe (il est au-dessus du séparateur) : il doit partager son
  /// espacement, sinon il se détacherait des listes intelligentes dès qu'on le resserre.
  private var smartListGroup: some View {
    VStack(alignment: .leading, spacing: 2) {
      // En TÊTE : la vue d'ensemble d'abord, puis le détail.
      projectsRow
      ForEach(smartLists, id: \.self) { list in
        sidebarRow(isSelected: { selection == .smartList(list) }) {
          navigate(to: .smartList(list))
        } label: {
          HStack(spacing: 8) {
            Label {
              Text(list.label)
            } icon: {
              Image(systemName: list.systemImage).foregroundStyle(list.color)
            }
            Spacer(minLength: 0)
            if list == .today { TodayBadge(tally: tally) }
          }
          .font(.system(size: 14, weight: .medium))
        }
      }
      pomodoroRow
    }
  }

  private var projectsRow: some View {
    sidebarRow(isSelected: { selection == .projects }) {
      navigate(to: .projects)
    } label: {
      Label {
        Text("Projets")
      } icon: {
        Image(systemName: "square.grid.2x2.fill").foregroundStyle(PageTint.projects)
      }
      .font(.system(size: 14, weight: .medium))
    }
  }

  private var pomodoroRow: some View {
    sidebarRow(isSelected: { selection == .pomodoro }) {
      navigate(to: .pomodoro)
    } label: {
      Label {
        Text("Pomodoro")
      } icon: {
        Image(systemName: "timer").foregroundStyle(.red)
      }
      .font(.system(size: 14, weight: .medium))
    }
  }

  // MARK: Projets et to-do lists

  private var projectsGroup: some View {
    VStack(alignment: .leading, spacing: 6) {
      if projects.isEmpty && areas.isEmpty {
        Text("Aucun projet")
          .font(.callout)
          .foregroundStyle(.tertiary)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
      }
      // D'abord les projets hors zone, puis chaque zone et les siens (cf. `AreaGrouping`). Même
      // parcours que `physicalRows` : les deux DOIVENT dire le même ordre, sinon les trous
      // d'insertion du glisser tombent à côté.
      ForEach(areaGrouping.sections, id: \.area?.persistentModelID) { section in
        if let area = section.area { areaRow(area) }
        if section.area?.isCollapsed != true {
          Group {
            ForEach(section.projects) { project in projectBlock(project) }
          }
          .transition(.opacity)
        }
      }
    }
    // Espace de coordonnées partagé : mesure des positions de repos ET translation du drag.
    .coordinateSpace(name: Self.dragSpace)
    // Placeholder du trou d'insertion, derrière les lignes (visible seulement dans l'écart ouvert).
    // MÊME rectangle que la surbrillance de sélection d'une ligne (`sidebarRow` : même couleur,
    // même rayon, même gabarit mesuré) — juste vide, sans anneau ni titre.
    // Le rectangle se lit DANS le modificateur, jamais ici (cf. `SidebarDragMotion`).
    .modifier(SidebarReorderPlaceholder(motion: motion))
    // Gel des cadres pendant le drag : réinjecter des cadres déjà décalés relancerait la boucle
    // offset→cadre→offset (même piège que côté TaskListView).
    .onPreferenceChange(RowFrameKey.self) { frames in
      guard dragID == nil else { return }
      rowFrames = frames
    }
    // Même garde que `RowFrameKey` : ces cadres suivraient sinon le décalage que le
    // réordonnancement de la SIDEBAR leur applique (`dragID`). Rien à voir avec un dépôt de tâche
    // en vol : `SidebarDrop.measured` ne gèle plus rien pour celui-là, précisément pour laisser
    // passer les lignes qu'un projet révèle en se dépliant sous le curseur (cf. juste en dessous).
    .onPreferenceChange(DropRowKey.self) { rows in
      guard dragID == nil else { return }
      filing.measured(rows)
    }
    // Survoler un projet le déplie, pour révéler ses listes — lâcher sur le projet lui-même le
    // rattache sans liste (`SidebarFiling.dropRow(for: Project)`). Rien à faire si la ligne
    // survolée est déjà une liste (`row.list != nil`) ou si le projet est déjà déplié : réécrire
    // `isCollapsed` à l'identique animerait pour rien.
    //
    // Un DÉLAI, pas un dépliage immédiat : sans lui, chaque projet simplement TRAVERSÉ en visant
    // une liste plus bas s'ouvrait au passage — mesuré le 6 août 2026. `pendingExpand` s'annule à
    // CHAQUE changement de ligne survolée (y compris vers `nil`), donc un survol qui ne s'attarde
    // pas ne déplie jamais rien ; seul celui qui tient jusqu'au bout du délai le fait, à condition
    // qu'on soit toujours dessus une fois le délai écoulé.
    .onChange(of: filing.hovered) { _, row in
      pendingExpand?.cancel()
      guard let row, row.list == nil, let target = project(row.row), target.isCollapsed else {
        return
      }
      pendingExpand = Task {
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, filing.hovered == row else { return }
        withAnimation(disclosureFlow) { expand(target) }
      }
    }
  }

  /// Ce qui fait d'une ligne une destination : elle se mesure, et elle s'allume quand la tâche en
  /// vol la vise.
  ///
  /// Posé sur le contenu NU, avant l'indentation d'une ligne de liste et avant les décalages du
  /// réordonnancement : le cadre publié est donc exactement celui de la pilule de sélection, et le
  /// repère de survol tombe pile dessus.
  ///
  /// Une ligne de projet s'allume comme une liste : lâcher dessus rattache la tâche au projet, sans
  /// liste (cf. `SidebarFiling.dropRow(for:Project)`). Son survol prolongé la déplie en plus (cf.
  /// `projectsGroup`'s `.onChange(of: filing.hovered)`).
  ///
  /// ponytail: chaque ligne lit `filing.hovered`, dont le calcul balaie les cadres — soit N
  /// balayages de N entrées par image de glissement. Plafond : une sidebar à quelques dizaines de
  /// lignes. Le jour où ça se sent, poser UN seul repère sur `projectsGroup` et le placer par le
  /// cadre de la ligne visée, comme le placeholder du réordonnancement juste au-dessus — au prix
  /// d'une conversion de repère, ces cadres-ci étant mesurés en global et pas dans `dragSpace`.
  private func dropTarget(_ content: some View, _ row: SidebarDropRow?) -> some View {
    // Évalué UNE fois : lu deux fois, il balayait deux fois les cadres pour la même réponse.
    let hovered = row != nil && filing.hovered == row
    return
      content
      .background {
        if let row {
          GeometryReader { g in
            Color.clear.preference(key: DropRowKey.self, value: [row: g.frame(in: .global)])
          }
        }
      }
      // Un ANNEAU SEUL, sans fond. Un fond de plus dirait la même chose que la surbrillance de
      // sélection et que celle de survol, qui occupent déjà ce registre : trois teintes empilées et
      // on ne sait plus laquelle veut dire quoi. Le contour, lui, ne ressemble à rien d'autre dans
      // la sidebar — c'est le repère de Things, et celui du Finder sur un dossier.
      //
      // Bascule NETTE, sans `.animation(value:)` : la convention du projet interdit de poser un
      // modificateur d'animation par rangée (une ligne au repos n'a rien à faire traquer), et un
      // fondu serait de toute façon le mauvais choix ici — en passant vite d'une ligne à l'autre on
      // verrait deux anneaux à moitié allumés, donc deux destinations à la fois.
      .overlay {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(Color.accentColor, lineWidth: 2)
          .opacity(hovered ? 1 : 0)
          .allowsHitTesting(false)
      }
  }

  @ViewBuilder
  private func projectBlock(_ project: Project) -> some View {
    projectRow(project)
    if !project.isCollapsed {
      // Petit fondu à l'ouverture, EXPLICITE — cf. convention dans CLAUDE.md : un retrait/insertion
      // réel se fond par défaut, mais laissé au défaut implicite de SwiftUI, un ancêtre qui pose
      // un jour `.transition(.identity)` l'éteindrait sans qu'on le voie. Le `Group` porte la
      // transition pour tout le pan (listes + ligne d'ajout) comme un seul bloc.
      Group {
        ForEach(project.activeLists) { list in
          listRow(list)
        }
        addListRow(project)
      }
      .transition(.opacity)
    }
  }

  /// L'en-tête d'une zone : petites capitales grises, comme une section de barre latérale du
  /// Finder — ce n'est pas une destination, rien ne s'y ouvre. Le clic ne fait rien ; le chevron
  /// replie, le double-clic renomme.
  private func areaRow(_ area: Area) -> some View {
    let id = area.persistentModelID
    let row = sidebarRow(id: id, isSelected: { false }, verticalPadding: 4) {
    } label: {
      HStack(spacing: 6) {
        editableTitle(id: id, text: Bindable(area).title, placeholder: "Nom de la zone") {
          if area.title.trimmingCharacters(in: .whitespaces).isEmpty {
            area.title = "Nouvelle zone"
          }
        }
        .font(.system(size: 11, weight: .semibold))
        .textCase(.uppercase)
        .foregroundStyle(.secondary)

        // Même chevron, même cible élargie que celui d'un projet (cf. `projectRow`).
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(area.isCollapsed ? 0 : 90))
          .frame(width: 24, height: 20, alignment: .trailing)
          .contentShape(Rectangle())
          .highPriorityGesture(
            TapGesture().onEnded {
              withAnimation(disclosureFlow) { area.isCollapsed.toggle() }
              modelContext.saveWhenSettled()  // après le dépliant (cf. `ModelContext+Edits`)
            }
          )
      }
    }
    .contextMenu {
      Button("Renommer") { startRename(id) }
      Button("Nouveau projet dans la zone") { addProject(in: area) }
      Divider()
      // Pas de confirmation : rien ne se perd, ses projets reviennent à la racine (`.nullify`).
      Button("Supprimer la zone", role: .destructive) { delete(area) }
    }
    .padding(.top, 8)
    return measured(row, key: .area(id))
  }

  /// « Zone ▸ » du clic droit d'un projet : le chemin au clavier et à la souris, le glisser
  /// sous un en-tête de zone étant l'autre (cf. `commitProjectMove`).
  @ViewBuilder
  private func areaMenu(_ project: Project) -> some View {
    Menu("Zone") {
      ForEach(areas) { area in
        Toggle(
          area.title,
          isOn: Binding(
            get: { project.area == area },
            set: { if $0 { move(project, to: area) } }))
      }
      if !areas.isEmpty {
        Toggle(
          "Aucune zone",
          isOn: Binding(get: { project.area == nil }, set: { if $0 { move(project, to: nil) } }))
        Divider()
      }
      Button("Nouvelle zone avec ce projet") { addArea(containing: project) }
    }
  }

  private func projectRow(_ project: Project) -> some View {
    let id = project.persistentModelID
    let row = sidebarRow(
      id: id, isSelected: { selection == .project(project) }, verticalPadding: 5
    ) {
      navigate(to: .project(project))
    } label: {
      HStack(spacing: 6) {
        // Icône « dossier » sur le flanc gauche : à l'œil, un projet (dossier) se distingue
        // d'une liste (anneau de progression) au premier regard.
        //
        // TOUJOURS pleine. Elle alternait `folder` / `folder.fill` pour dire replié/déplié — deux
        // défauts : la convention macOS lit le contour comme un état INACTIF, pas comme un état
        // ouvert (donc le sens était à l'envers), et le repli est déjà dit par le chevron, qui
        // tourne. Une seule chose doit porter un état, sinon l'une des deux finit par mentir.
        //
        // Il n'existe PAS de « dossier ouvert » dans SF Symbols — catalogue complet vérifié, aucune
        // variante autre que badges et flèches. C'est aussi le choix du Finder : son dossier ne
        // s'ouvre pas non plus dans la barre latérale, seul le triangle bouge.
        Image(systemName: "folder.fill")
          .font(.system(size: 13))
          .foregroundStyle(
            project.color.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.secondary)
          )
          .frame(width: 20)

        editableTitle(id: id, text: Bindable(project).title, placeholder: "Nom du projet") {
          if project.title.trimmingCharacters(in: .whitespaces).isEmpty {
            project.title = "Nouveau projet"
          }
        }
        .font(.system(size: 14, weight: .medium))

        // Chevron à DROITE : le flanc gauche porte désormais l'icône. Pas un Button : le
        // `.onTapGesture` du `sidebarRow` (posé sur toute la ligne via contentShape) avale le clic
        // d'un Button imbriqué. Un `highPriorityGesture` passe DEVANT le tap de la ligne — il
        // déroule sans aussi sélectionner le projet.
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(project.isCollapsed ? 0 : 90))
          // Cible de clic élargie : la flèche fait 9pt mais sa zone tactile couvre 24×20 (le flanc
          // droit de la rangée), bien plus facile à viser que le glyphe seul. Hauteur 20 (et padding
          // vertical réduit) pour une rangée de projet plus compacte. `alignment: .trailing` cale le
          // glyphe sur le bord DROIT de cette zone (pas son centre) : c'est ce bord qui doit tomber
          // pile sur celui du badge numérique d'une liste (`listRow`), lui sans zone de clic élargie.
          .frame(width: 24, height: 20, alignment: .trailing)
          .contentShape(Rectangle())
          .highPriorityGesture(
            TapGesture().onEnded {
              withAnimation(disclosureFlow) { toggleCollapse(project) }
            }
          )
      }
    }
    .contextMenu {
      Button("Renommer") { startRename(id) }
      Button("Nouvelle to-do list") { addList(to: project) }
      Button("Couleur…") { openPalette(id) }
      areaMenu(project)
      Divider()
      Button("Supprimer le projet", role: .destructive) { requestDelete(project) }
    }

    // La palette se révèle SOUS la rangée, DANS la fenêtre — jamais dans un popover : l'en-tête de
    // `PalettePicker` dit pourquoi (une fenêtre présentée depuis le layout tue le process). Sur sa
    // propre ligne et pas à côté de l'icône : à 200 pt (largeur minimale de la sidebar) les huit
    // pastilles ne tiennent pas en plus d'un nom de projet.
    //
    // Enveloppée AUTOUR de la rangée et non dedans : le fond de sélection et la cible de dépôt
    // restent ceux de la rangée seule. Le cadre publié grandit le temps que la palette est
    // ouverte — sans effet, personne ne glisse et ne choisit une couleur en même temps.
    let rowAndPalette = VStack(alignment: .leading, spacing: 0) {
      row
      if palettePickerID == id {
        PalettePicker(
          // La palette ne voit que SES couleurs : une couleur libre en place n'y coche rien, c'est
          // la pastille « Personnalisée… » qui la montre.
          selection: Binding(
            get: { project.color?.palette },
            set: { project.color = $0.map(ProjectColor.palette) }),
          custom: PalettePicker.CustomSlot(
            current: project.color?.palette == nil ? project.color?.color : nil,
            choose: { ProjectColorPanel.shared.open(for: project, in: modelContext) }),
          dismiss: closePalette
        )
        .transition(.opacity)
      }
    }

    return reorderable(
      dropTarget(rowAndPalette, SidebarFiling.dropRow(for: project)),
      key: .project(id), id: id, isProject: true)
  }

  /// Ouvrir et fermer la palette passent par la MUTATION enveloppée, jamais par un
  /// `.animation(value:)` posé à côté — c'est la règle de tout dépliant de l'app
  /// (cf. `disclosureFlow`). Le même item de menu la referme : sans ça, l'ouvrir par erreur
  /// obligerait à choisir une couleur pour s'en sortir.
  private func openPalette(_ id: PersistentIdentifier) {
    withAnimation(disclosureFlow) { palettePickerID = palettePickerID == id ? nil : id }
  }

  private func closePalette() {
    withAnimation(disclosureFlow) { palettePickerID = nil }
  }

  /// L'anneau, le badge et « Archiver » lisent `tally` dans leurs PROPRES vues, jamais ici : lu
  /// dans cette fonction, le compte abonnerait tout le corps de la sidebar (cf. `SidebarTally`).
  private func listRow(_ list: TodoList) -> some View {
    let id = list.persistentModelID
    let row = sidebarRow(id: id, isSelected: { selection == .list(list) }) {
      navigate(to: .list(list))
    } label: {
      HStack(spacing: 8) {
        // Trait seul (pas de camembert plein) : une liste vide reste un anneau GRIS ; le bleu
        // n'apparaît qu'avec la progression, disque plein bleu quand tout est fait.
        TallyRing(list: list, tally: tally)
        editableTitle(id: id, text: Bindable(list).title, placeholder: "Nom de la liste") {
          if list.title.trimmingCharacters(in: .whitespaces).isEmpty {
            list.title = "Nouvelle liste"
          }
        }
        .font(.system(size: 14, weight: .medium))
        TallyBadge(list: list, tally: tally)
      }
    }
    .contextMenu {
      Button("Renommer") { startRename(id) }
      // Seulement une liste FINIE : c'est la seule qui encombre sans plus rien demander.
      ArchiveListButton(list: list, tally: tally) {
        withAnimation(disclosureFlow) { list.archive(from: $selection, in: modelContext) }
      }
      Divider()
      Button("Supprimer la liste", role: .destructive) { requestDelete(list) }
    }
    // L'indentation de 18 est posée APRÈS le wrapper de mesure : ainsi le cadre mesuré = la zone
    // exacte de la surbrillance de sélection (`sidebarRow`), pas la ligne + son retrait. C'est ce
    // cadre qui dimensionne le placeholder → il coïncide pile avec une liste sélectionnée.
    return reorderable(
      dropTarget(row, SidebarFiling.dropRow(for: list)),
      key: .list(id), id: id, isProject: false
    )
    .padding(.leading, 18)
  }

  private func addListRow(_ project: Project) -> some View {
    let button = Button {
      addList(to: project)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "plus").font(.system(size: 10, weight: .bold)).frame(width: 12)
        Text("Nouvelle liste")
        Spacer(minLength: 0)
      }
      .font(.system(size: 13))
      .foregroundStyle(.tertiary)
      .padding(.vertical, 3)
      .padding(.horizontal, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.leading, 18)
    // Non déplaçable, mais mesurée et décalée comme les autres : elle fait partie du bloc d'un
    // projet tiré, et sa hauteur doit entrer dans les écarts. Pendant N'IMPORTE QUEL drag (liste
    // ou projet), toutes les rangées « + Nouvelle liste » s'effacent — elles encombreraient le
    // déplacement. `opacity` (et pas un retrait) : elles gardent leur place dans le calcul d'écart.
    return measured(button, key: .addList(project.persistentModelID))
      .opacity(dragID != nil ? 0 : 1)
      .animation(.easeInOut(duration: 0.2), value: dragID != nil)
  }

  // MARK: Ligne générique

  /// Fond d'une ligne de sidebar : sélection en priorité, sinon un survol léger.
  ///
  /// Les deux teintes viennent de `rowSelectionFill`/`rowHoverFill`, partagées avec les pages de
  /// tâches : c'est la même notion des deux côtés de la fenêtre. La sidebar avait sa propre paire
  /// opaque (#E5E6E6 / #3A3C3F), et surtout UNE SEULE valeur pour les deux états — survoler une
  /// ligne la faisait donc apparaître exactement comme la ligne sélectionnée, à un endroit où
  /// savoir où l'on est compte. Deux alphas séparent enfin les deux.
  /// État `@State` propre à cette enveloppe — un survol vit et meurt avec la ligne, il n'y a pas
  /// besoin de le remonter à `SidebarView`.
  private struct HoverBackground<Content: View>: View {
    var isSelected: Bool
    /// Reçoit le `clickCount` de l'événement AppKit courant : 1 = sélection, 2 = renommage.
    var onPress: (Int) -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovering = false
    // Un appui ne doit déclencher qu'UNE sélection : `onChanged` est rappelé à chaque mouvement
    // de souris tant que le bouton est enfoncé, pas seulement au mouseDown.
    @State private var pressed = false

    var body: some View {
      content()
        .background(
          isSelected ? rowSelectionFill : (hovering ? rowHoverFill : .clear),
          in: RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
        )
        // Pas de curseur « main » : ces lignes sont de la navigation, pas des liens — le curseur
        // flèche reste celui du reste de l'app.
        .onHover { hovering = $0 }
        // Sélection au mouseDOWN, comme une sidebar AppKit native (Finder, Mail) — et NON un
        // `.onTapGesture`, qui agit au relâchement.
        //
        // Le renommage est décidé ICI, à partir du `clickCount` de l'événement AppKit, et
        // SURTOUT PAS avec un `.onTapGesture(count: 2)` sur le titre. Mesuré : dès qu'un tel
        // geste couvre la zone cliquée, SwiftUI retient TOUT geste concurrent pendant ~351 ms
        // (son délai interne de multi-tap, distinct des 500 ms de `NSEvent.doubleClickInterval`)
        // le temps de voir si un second clic arrive. La navigation partait donc 450 ms après le
        // mouseDown quand le clic tombait sur le texte du titre, et en 1,3 ms quand il tombait à
        // côté — d'où une sidebar « lente sur les listes au nom long, rapide sur les noms
        // courts ». Le rendu de la page, lui, n'a jamais dépassé 0,4 ms.
        //
        // Le premier `onChanged` d'un `DragGesture(minimumDistance: 0)` EST le mouseDown : rien
        // à départager, plus aucune attente. Même mécanique que `TaskListView.dragGesture` et
        // que la poignée de `ContentView`. Un double-clic sélectionne donc au 1er clic puis
        // renomme au 2e, exactement comme un renommage Finder.
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { _ in
              guard !pressed else { return }
              pressed = true
              onPress(NSApp.currentEvent?.clickCount ?? 1)
            }
            .onEnded { _ in pressed = false }
        )
    }
  }

  /// Une ligne = fond + padding identiques en tout temps, seul le contenu change.
  /// La ligne ne fait QUE sélectionner ; le renommage est un double-clic porté par le titre
  /// lui-même (cf. `editableTitle`).
  ///
  /// `id` identifie la ligne pour une seule raison, mais elle est essentielle : le 2e clic d'un
  /// double-clic déclenche AUSSI ce tap simple, sans garantie d'ordre vis-à-vis du double. En
  /// fermant l'édition sans condition, il refermait aussitôt celle que le double venait d'ouvrir
  /// (c'est ce qui avait fait abandonner le double-clic). Ne fermer que si l'édition en cours
  /// concerne une AUTRE ligne rend les deux ordres possibles équivalents.
  private func sidebarRow<L: View>(
    id: PersistentIdentifier? = nil,
    isSelected: @escaping () -> Bool,
    verticalPadding: CGFloat = 6,
    action: @escaping () -> Void,
    @ViewBuilder label: @escaping () -> L
  ) -> some View {
    HoverBackground(
      isSelected: isSelected(),
      onPress: { clickCount in
        if let editingID, editingID != id { endRename() }  // valide le renommage d'une autre ligne
        // 2e clic sur une rangée renommable : on passe en édition (le 1er l'a déjà sélectionnée).
        if clickCount >= 2, let id {
          startRename(id)
        } else {
          action()
        }
      }
    ) {
      label()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, verticalPadding)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
    }
  }

  /// Titre qui bascule en champ de saisie pendant le renommage, sans changer de gabarit.
  /// Édite un BROUILLON local (`draftTitle`), jamais `text` en direct : la sidebar et la page de
  /// la liste/du projet lisent la même propriété (`list.title`/`project.title`) — la modifier à
  /// chaque frappe la ferait apparaître aussi dans le titre de la page, EN MÊME TEMPS que la
  /// sidebar. `text.wrappedValue` n'est réécrit qu'à la SORTIE du champ (Entrée, Échap, clic
  /// ailleurs) : la page ne se met donc à jour qu'une fois le renommage terminé.
  @ViewBuilder
  private func editableTitle(
    id: PersistentIdentifier,
    text: Binding<String>,
    placeholder: String,
    commit: @escaping () -> Void
  ) -> some View {
    if editingID == id {
      TextField(placeholder, text: $draftTitle)
        .textFieldStyle(.plain)
        .focused($renameFocused)
        // Le focus se pose ICI, quand le champ existe. Le poser depuis startRename()
        // le perdait : SwiftUI ignore un @FocusState visant une vue pas encore montée,
        // et `editingID` restait alors bloqué pour toujours. Posé un tour de runloop après le
        // montage : synchrone, il entrait parfois en concurrence avec le relâchement du focus
        // du conteneur sidebar (cf. `startRename`), encore en cours d'application côté AppKit.
        .onAppear {
          draftTitle = text.wrappedValue
          // `draftTitle` est lu à l'APPEL, pas capturé : @State passe par un stockage externe,
          // la copie de `self` figée dans la closure lit donc bien la saisie courante.
          applyDraft = {
            text.wrappedValue = draftTitle
            commit()
          }
          DispatchQueue.main.async { renameFocused = true }
        }
        .onSubmit { endRename() }
        .escapeHandler(.field, isActive: true, perform: endRename)
        .onChange(of: renameFocused) { _, focused in
          if focused {
            // Tout le texte sélectionné à l'entrée en édition — signale que c'est modifiable et
            // qu'une frappe remplace le nom entier (comme un renommage Finder). Pas d'API SwiftUI
            // pour ça avant macOS 15 (`TextField` + `selection:`, hors de portée du minimum .v14
            // du projet) ; on passe par l'éditeur de champ AppKit, posé un tour de runloop après
            // le focus (sinon `firstResponder` pointe encore l'ancien élément).
            DispatchQueue.main.async {
              (NSApp.keyWindow?.firstResponder as? NSText)?.selectAll(nil)
            }
          } else {
            endRename()
          }
        }
    } else {
      Text(text.wrappedValue)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      // AUCUN geste ici. Un `.onTapGesture(count: 2)` sur ce titre gelait ~351 ms tout geste
      // concurrent de la rangée le temps d'attendre un éventuel second clic — c'était TOUTE la
      // lenteur de navigation de la sidebar (cf. le commentaire du geste dans `HoverBackground`,
      // qui porte désormais le double-clic via le `clickCount` de l'événement AppKit).
    }
  }

  // MARK: Barre du bas

  private var bottomBar: some View {
    HStack {
      // `hoverBordered()` DANS le label, jamais sur le bouton : posée dehors, sa marge s'ajoutait
      // autour d'un bouton dont la zone cliquable restait le seul glyphe — la bordure de survol
      // s'allumait bien plus large que ce qui recevait le clic, d'où l'impression de devoir viser
      // (et de cliquer deux fois). `.plain` fait du label la cible : la marge en fait partie.
      Button(action: addProject) {
        Label("Nouveau projet", systemImage: "plus").hoverBordered()
      }
      .buttonStyle(.plain)
      .padding(.leading, 4)

      Spacer()

      SettingsLink {
        // Cible carrée d'au moins 24pt : un glyphe de 14pt seul est trop petit pour être visé.
        Image(systemName: "slider.horizontal.3")
          .frame(minWidth: 24, minHeight: 16)
          .hoverBordered()
      }
      .buttonStyle(.plain)
    }
    .font(.callout)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(.bar)
  }

  /// Bordure discrète au survol, façon bouton « + Nouvelle liste » des réglages.
  fileprivate struct HoverBorder: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
      content
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
          RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.primary.opacity(hovering ? 0.15 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { inside in hovering = inside }
    }
  }

  // MARK: Actions

  private func toggleCollapse(_ project: Project) {
    project.isCollapsed.toggle()
    modelContext.saveWhenSettled()  // après le dépliant (cf. `ModelContext+Edits`)
  }

  /// Déplie un projet — jamais l'inverse : appelée au survol d'un glisser (cf. `projectsGroup`),
  /// où seul DÉPLIER a un sens. Un `toggleCollapse` y aurait refermé un projet déjà ouvert.
  private func expand(_ project: Project) {
    project.isCollapsed = false
    modelContext.saveWhenSettled()
  }

  private func startRename(_ id: PersistentIdentifier) {
    endRename()  // valide un renommage déjà ouvert ailleurs (clic droit → « Renommer »)
    editingID = id  // le focus suit dans .onAppear du champ
  }

  /// SEULE sortie du renommage : écrit le brouillon puis ferme. Toute fermeture doit passer par
  /// ici — un `editingID = nil` direct détruit le champ avant qu'il n'ait pu sauvegarder.
  private func endRename() {
    applyDraft?()
    applyDraft = nil
    editingID = nil
  }

  private func addProject() { addProject(in: nil) }

  private func addProject(in area: Area?) {
    let project = Project(title: "Nouveau projet")
    project.sortIndex = (projects.map(\.sortIndex).max() ?? -1) + 1
    project.area = area
    area?.isCollapsed = false
    modelContext.insertAndSave(project)
    selection = .project(project)
    startRename(project.persistentModelID)
  }

  /// Une zone neuve, EN FIN de sidebar. `project` y entre d'emblée : c'est le geste qui la fait
  /// naître (clic droit d'un projet) — une zone vide n'apparaîtrait que comme un titre orphelin.
  private func addArea(containing project: Project?) {
    let area = Area(title: "Nouvelle zone")
    area.sortIndex = (areas.map(\.sortIndex).max() ?? -1) + 1
    modelContext.insertAndSave(area)
    if let project { move(project, to: area) }
    startRename(area.persistentModelID)
  }

  /// Ranger un projet dans une zone le met EN FIN de celle-ci : `sortIndex` est un ordre global
  /// (cf. `AreaGrouping`), le dépasser suffit.
  private func move(_ project: Project, to area: Area?) {
    withAnimation(disclosureFlow) {
      project.area = area
      project.sortIndex = (projects.map(\.sortIndex).max() ?? -1) + 1
      area?.isCollapsed = false
    }
    modelContext.saveWhenSettled()
  }

  private func delete(_ area: Area) {
    withAnimation(disclosureFlow) { _ = modelContext.deleteCascadeAndSave(area) }
  }

  /// Le projet qu'une nouvelle to-do list rejoindrait : celui qu'on regarde, ou celui de la liste
  /// qu'on regarde. Ailleurs — une vue intelligente, le Pomodoro — il n'y a rien à quoi
  /// l'attacher, et le menu le dit en grisant l'item plutôt qu'en inventant une destination.
  private var listTarget: Project? {
    switch selection {
    case .project(let project): return project
    case .list(let list): return list.project
    default: return nil
    }
  }

  private func addList(to project: Project) {
    let list = project.appendList(titled: "Nouvelle liste", in: modelContext)
    project.isCollapsed = false
    selection = .list(list)
    // Le nom s'édite dans le TITRE de la page (pas la sidebar) : c'est ce qui permet à la validation
    // (Entrée) d'enchaîner sur la 1re tâche sans course de focus inter-vues.
    pendingTitleFocus = list.persistentModelID
  }

  // Enregistrement explicite comme partout ailleurs dans l'app : s'en remettre à l'autosave
  // laissait une fenêtre où une suppression en cascade (un projet emporte ses listes, qui
  // emportent leurs tâches) n'était pas encore sur le disque.
  private func delete(_ project: Project) {
    // La cascade emporte AUSSI les listes du projet : une liste sélectionnée devait être
    // désélectionnée au même titre que le projet lui-même. Sans ça, la page de détail continuait
    // d'afficher une liste qui n'existe plus — un fantôme lisible (SwiftData sert l'ancien
    // instantané au lieu de planter) sur lequel taper créait des tâches dans le vide.
    let doomed = Set(project.lists.map(\.persistentModelID))
    let hitsSelection: Bool =
      switch selection {
      case .project(let p): p.persistentModelID == project.persistentModelID
      case .list(let l): doomed.contains(l.persistentModelID)
      default: false
      }
    if hitsSelection { selection = .smartList(.all) }
    // Rappels, événements et couverture partent avec lui, APRÈS l'enregistrement : cf.
    // `Project.delete(in:forget:removeCover:)`, chemin partagé avec le serveur MCP.
    project.delete(
      in: modelContext, forget: remindersService.forgetAppleItems, removeCover: covers.remove(for:))
  }

  private func delete(_ list: TodoList) {
    list.delete(
      from: $selection, in: modelContext, forget: remindersService.forgetAppleItems)
  }

  /// Suppression directe si l'élément est vide (liste sans tâche, projet sans liste), sinon
  /// confirmation via l'alerte. Point de passage commun à ⌫ et au menu contextuel.
  private func requestDelete(_ list: TodoList) {
    if list.needsDeleteConfirmation { deletionCandidate = .list(list) } else { delete(list) }
  }

  private func requestDelete(_ project: Project) {
    if project.lists.isEmpty { delete(project) } else { deletionCandidate = .project(project) }
  }

  private func performDelete(_ candidate: DeletionCandidate) {
    switch candidate {
    case .list(let list): delete(list)
    case .project(let project): delete(project)
    }
  }

  private func alertTitle(_ candidate: DeletionCandidate) -> String {
    switch candidate {
    case .list: return "Supprimer la liste ?"
    case .project: return "Supprimer le projet ?"
    }
  }

  private func alertMessage(_ candidate: DeletionCandidate) -> String {
    switch candidate {
    case .list(let list):
      return list.deleteConfirmationMessage
    case .project(let project):
      let name = project.title.isEmpty ? "Ce projet" : "« \(project.title) »"
      let n = project.lists.count
      return "\(name) contient \(n) liste\(n > 1 ? "s" : ""). Elles seront aussi supprimées."
    }
  }

  // MARK: Réordonnancement — moteur
  //
  // Réordonnancement « physique » comme dans TaskListView : on ne prend PAS d'instantané
  // (`.onDrag`), la vraie ligne est décalée sous le curseur tandis que les voisines s'écartent.
  // Au drop, l'ordre atteint est écrit dans les `sortIndex` (et le `project` d'une liste qui a
  // changé de parent), puis les décalages retombent à 0 : rien ne saute.

  /// Enveloppe mesure + décalage d'une ligne NON empoignable (la rangée « + »), sans geste.
  private func measured(_ content: some View, key: RowKey) -> some View {
    content
      .background {
        GeometryReader { g in
          Color.clear.preference(
            key: RowFrameKey.self, value: [key: g.frame(in: .named(Self.dragSpace))])
        }
      }
      .opacity(folding(key) ? 0 : 1)
      // Le décalage se lit DANS le modificateur, jamais ici : `draggedKeys` ne change qu'à
      // l'empoignade et au dépôt, `motion` à chaque image (cf. `SidebarDragMotion`).
      .modifier(
        SidebarRowDragOffset(motion: motion, key: key, lifted: draggedKeys.contains(key))
      )
      .zIndex(draggedKeys.contains(key) ? 1 : 0)
      .animation(.easeInOut(duration: 0.2), value: folding(key))
  }

  /// Une liste ou la rangée « + » d'un PROJET tiré : elle se replie (invisible) pendant le transport,
  /// seul l'en-tête voyage — exactement comme les tâches d'une en-tête tirée dans TaskListView.
  private func folding(_ key: RowKey) -> Bool {
    guard dragIsProject, let id = dragID, draggedKeys.contains(key) else { return false }
    if case .project(let pid) = key, pid == id { return false }  // l'en-tête reste visible
    return true
  }

  /// Idem `measured`, plus le soulevé (ombre/échelle de la ligne empoignée) et le geste de drag.
  private func reorderable(
    _ content: some View, key: RowKey, id: PersistentIdentifier, isProject: Bool
  ) -> some View {
    let grabbed = dragID == id
    // `simultaneousGesture` + `minimumDistance` : un simple clic (sélection) et le double-clic
    // (renommage) posés par `sidebarRow` restent prioritaires ; le drag ne s'arme qu'au-delà du
    // seuil de mouvement. Sur macOS, un glisser dans une ScrollView ne la fait pas défiler → aucun
    // conflit avec le scroll.
    return measured(content, key: key)
      .scaleEffect(grabbed ? 1.02 : 1)
      .shadow(
        color: .black.opacity(grabbed ? 0.18 : 0), radius: grabbed ? 8 : 0, y: grabbed ? 4 : 0
      )
      .simultaneousGesture(reorderGesture(id: id, isProject: isProject))
  }

  private func reorderGesture(id: PersistentIdentifier, isProject: Bool) -> some Gesture {
    DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.dragSpace))
      .onChanged { value in
        guard editingID == nil else { return }  // pas de drag pendant un renommage
        if dragID == nil {
          dragID = id
          dragIsProject = isProject
          draggedKeys = groupKeys(id: id, isProject: isProject)
        }
        guard dragID == id else { return }
        // Le plan de l'image se calcule ICI, une fois, et part dans `motion` : c'est ce qui évite de
        // le recalculer dans le corps de la sidebar — donc de le rejouer en entier.
        let layout = dragLayout(translation: value.translation.height)
        motion.update(
          translation: value.translation,
          offsets: layout?.offsets() ?? [:],
          placeholder: layout.flatMap(placeholderRect))
      }
      .onEnded { _ in
        guard dragID == id else { return }
        commitDrag()
      }
  }

  /// Projets triés EN MÉMOIRE par `sortIndex` (comme `TodoList.orderedTasks`). Indispensable pour le
  /// drag : changer un `sortIndex` réordonne ce tableau tout de suite (synchrone), là où le `@Query`
  /// `projects` ne se re-trie qu'au tour de boucle suivant — ce délai décollait le réordonnancement
  /// de la retombée des offsets au drop (trou transitoire).
  private var sortedProjects: [Project] {
    sortedByKey(projects, key: { ($0.sortIndex, $0.createdAt) }, areInIncreasingOrder: <)
  }

  /// Ordre visuel des lignes déplaçables (et de la rangée « + »), de haut en bas. Base de tout le
  /// calcul d'insertion. Stable pendant un drag (ni l'ordre ni le repli ne changent avant le drop).
  private var physicalRows: [RowKey] {
    var rows: [RowKey] = []
    for section in areaGrouping.sections {
      if let area = section.area {
        rows.append(.area(area.persistentModelID))
        if area.isCollapsed { continue }
      }
      for p in section.projects {
        rows.append(.project(p.persistentModelID))
        if !p.isCollapsed {
          for l in p.activeLists { rows.append(.list(l.persistentModelID)) }
          rows.append(.addList(p.persistentModelID))
        }
      }
    }
    return rows
  }

  private var areaGrouping: AreaGrouping {
    AreaGrouping(projects: sortedProjects, areas: areas)
  }

  /// Lignes qu'emporte le drag : un projet emmène son bloc (lui + ses listes + sa rangée « + »),
  /// une liste voyage seule. Figé à l'empoignade dans `draggedKeys`.
  private func groupKeys(id: PersistentIdentifier, isProject: Bool) -> [RowKey] {
    guard isProject, let p = project(id) else { return [.list(id)] }
    var keys: [RowKey] = [.project(id)]
    if !p.isCollapsed {
      keys += p.activeLists.map { .list($0.persistentModelID) }
      keys.append(.addList(id))
    }
    return keys
  }

  private func project(_ id: PersistentIdentifier) -> Project? {
    projects.first { $0.persistentModelID == id }
  }
  private func list(_ id: PersistentIdentifier) -> TodoList? {
    projects.lazy.flatMap(\.lists).first { $0.persistentModelID == id }
  }

  /// Rectangle englobant d'un ensemble de lignes contiguës (positions de repos mesurées).
  private func rect(of keys: [RowKey]) -> CGRect? {
    let frames = keys.compactMap { rowFrames[$0] }
    guard let f0 = frames.first else { return nil }
    let minY = frames.map(\.minY).min() ?? 0
    let maxY = frames.map(\.maxY).max() ?? 0
    return CGRect(x: f0.minX, y: minY, width: f0.width, height: maxY - minY)
  }

  /// La mise en page du drag courant. `nil` hors drag (ou positions pas encore mesurées).
  ///
  /// L'arithmétique (repli, écartement, trou) vit dans `ReorderLayout`, partagée avec la page d'une
  /// liste : ce qui reste ici est ce que la sidebar SEULE sait — quelles lignes forment le groupe
  /// tiré, et où il a le droit de se poser (cf. `projectInsert` / `listInsert`).
  private func dragLayout(translation: CGFloat) -> ReorderLayout<RowKey>? {
    guard dragID != nil, !draggedKeys.isEmpty,
      let groupRect = rect(of: draggedKeys),
      let firstFrame = rowFrames[draggedKeys[0]]
    else { return nil }
    let rows = physicalRows
    let dragged = Set(draggedKeys)
    guard let origin = rows.firstIndex(where: { dragged.contains($0) }) else { return nil }
    let others = rows.filter { !dragged.contains($0) }
    // Le groupe voyage réduit à sa PREMIÈRE ligne : un projet laisse ses listes et sa rangée « + »
    // se replier derrière lui, une liste est déjà seule. Pas de branche à écrire — pour une liste,
    // le groupe se confond avec sa ligne, et le repli vaut donc 0 de lui-même.
    let collapse = groupRect.height - firstFrame.height
    // Centre de ce qui VOYAGE, sous le curseur.
    let center = firstFrame.midY + translation
    let insert =
      dragIsProject
      ? projectInsert(center: center, others: others, collapse: collapse, origin: origin)
      : listInsert(center: center, others: others)
    return ReorderLayout(
      others: others, origin: origin, insert: insert,
      unit: firstFrame.height, collapse: collapse)
  }

  /// Insertion d'une LISTE : TOUJOURS dans la section-listes d'un projet (jamais au-dessus du
  /// premier projet ni dans un inter-projet). On trouve d'abord le projet cible par sa bande
  /// verticale (de son en-tête jusqu'à l'en-tête suivant), puis la place parmi SES listes.
  private func listInsert(center: CGFloat, others: [RowKey]) -> Int {
    // Projet cible = dernier dont l'en-tête est au-dessus du curseur ; au-dessus de tous → le premier.
    var start: Int?
    for (i, k) in others.enumerated() {
      guard case .project(let pid) = k, let hf = rowFrames[.project(pid)] else { continue }
      if center >= hf.minY {
        start = i
      } else {
        break
      }
    }
    let target =
      start ?? others.firstIndex { if case .project = $0 { return true } else { return false } }
    guard let head = target else { return others.count }  // aucun projet : rien à insérer
    // Dans le projet cible : avant la première liste dont le centre passe sous le curseur, sinon en
    // fin de section (avant la rangée « + » ou le projet suivant).
    var insert = head + 1
    var i = head + 1
    while i < others.count {
      switch others[i] {
      case .list(let lid):
        if let lf = rowFrames[.list(lid)], center < lf.midY { return insert }
        insert = i + 1
      case .addList, .project, .area:
        return insert
      }
      i += 1
    }
    return insert
  }

  /// Insertion d'un PROJET : au DÉBUT d'un bloc-projet, jamais au milieu. La politique est celle de
  /// l'en-tête d'une page de liste — d'où `ReorderTarget.byBlockStart`, partagé avec elle. Ce qui
  /// reste ici est l'ÉNUMÉRATION des blocs, que seule la sidebar sait faire (un bloc va d'un projet
  /// au projet suivant, rangée « + » comprise).
  private func projectInsert(center: CGFloat, others: [RowKey], collapse: CGFloat, origin: Int)
    -> Int
  {
    // Un en-tête de zone ouvre aussi un bloc : se poser AVANT lui finit la section du dessus, se
    // poser avant le premier projet qui le suit (ou en fin, s'il est vide) entre dans la zone.
    var starts: [Int] = []
    for (i, k) in others.enumerated() {
      switch k {
      case .project, .area: starts.append(i)
      case .list, .addList: break
      }
    }
    var blocks: [(insert: Int, center: CGFloat)] = []
    for (n, start) in starts.enumerated() {
      let end = n + 1 < starts.count ? starts[n + 1] : others.count
      guard let r = rect(of: Array(others[start..<end])) else { continue }
      // Un bloc situé SOUS le groupe tiré a déjà remonté du repli : comparer son centre de repos
      // viserait un cran trop bas dès qu'on descend.
      blocks.append((insert: start, center: r.midY - (start >= origin ? collapse : 0)))
    }
    return ReorderTarget.byBlockStart(center: center, blocks: blocks, fallback: others.count)
  }

  /// Rectangle du trou d'insertion, dans l'espace de la sidebar. Présent DÈS l'empoignade, à
  /// l'emplacement d'origine : la ligne s'en détache en suivant le curseur, le trou reste visible et
  /// se déplace au fil du drag. Sa hauteur est celle de ce qui voyage, sa largeur celle de la ligne
  /// empoignée — le placement vertical, lui, vient de `ReorderLayout`.
  private func placeholderRect(layout: ReorderLayout<RowKey>) -> CGRect? {
    guard let first = draggedKeys.first, let frame = rowFrames[first],
      let top = layout.placeholderTop(frames: rowFrames, draggedTop: frame.minY)
    else { return nil }
    return CGRect(x: frame.minX, y: top, width: frame.width, height: layout.unit)
  }

  /// Écrit l'ordre atteint (et le nouveau parent d'une liste) puis désarme le drag, le tout dans UNE
  /// transaction animée. Comme `sortedProjects` / `orderedTasks` re-trient en mémoire (synchrone),
  /// le réordonnancement et la retombée des offsets se produisent dans le même pas : les lignes sont
  /// déjà à leur cible, la bascule ordre↔offset ne saute pas (même mécanique que TaskListView).
  private func commitDrag() {
    let layout = dragLayout(translation: motion.translation.height)
    let movedID = dragID
    let isProject = dragIsProject
    withAnimation(.snappy(duration: 0.22)) {
      if let layout, let movedID {
        if isProject {
          commitProjectMove(movedID, layout: layout)
        } else {
          commitListMove(movedID, layout: layout)
        }
      }
      dragID = nil
      motion.clear()
      draggedKeys = []
    }
    modelContext.saveWhenSettled()
  }

  private func commitProjectMove(_ id: PersistentIdentifier, layout: ReorderLayout<RowKey>) {
    guard let moved = project(id) else { return }
    // La zone d'arrivée = le dernier en-tête de zone au-dessus du point d'insertion ; aucun ⇒ la
    // racine. L'ancre = le dernier projet visible au-dessus. On s'insère juste après elle dans
    // l'ordre COMPLET (projets des zones repliées compris, absents de `others`) : seul l'ordre
    // relatif à l'intérieur d'une zone compte, et après l'ancre on est forcément en tête de ce qui
    // suit dans la zone d'arrivée.
    var area: Area?
    var anchor: PersistentIdentifier?
    for k in layout.others[0..<layout.insert] {
      switch k {
      case .area(let aid): area = areas.first { $0.persistentModelID == aid }
      case .project(let pid): anchor = pid
      case .list, .addList: break
      }
    }
    var order = areaGrouping.sections.flatMap(\.projects).filter { $0.persistentModelID != id }
    let at =
      anchor.flatMap { a in order.firstIndex { $0.persistentModelID == a } }.map { $0 + 1 } ?? 0
    order.insert(moved, at: at)
    moved.area = area
    for (i, p) in order.enumerated() { p.sortIndex = i }
  }

  private func commitListMove(_ id: PersistentIdentifier, layout: ReorderLayout<RowKey>) {
    guard let moved = list(id) else { return }
    // Parent cible = dernier projet rencontré au-dessus du point d'insertion ; index = nombre de
    // listes comptées depuis ce projet (remis à zéro à chaque nouveau projet). Sans projet au-dessus
    // (insertion tout en haut), on rattache au premier projet.
    var targetID: PersistentIdentifier?
    var index = 0
    for k in layout.others[0..<layout.insert] {
      switch k {
      case .project(let pid):
        targetID = pid
        index = 0
      case .list: index += 1
      case .addList, .area: break
      }
    }
    guard let target = targetID.flatMap({ project($0) }) ?? projects.first else { return }
    moved.project = target
    var lists = target.activeLists.filter { $0.persistentModelID != id }
    lists.insert(moved, at: min(index, lists.count))
    for (i, l) in lists.enumerated() { l.sortIndex = i }
    target.isCollapsed = false  // déplie le projet cible pour révéler le drop
  }
}

extension View {
  fileprivate func hoverBordered() -> some View {
    modifier(SidebarView.HoverBorder())
  }
}

/// Le décalage d'une ligne de la sidebar pendant un glissement, lu DANS le modificateur.
///
/// La différence avec un `.offset(…)` écrit dans le corps de la sidebar est tout le sujet : ici
/// `content` est un jeton opaque, donc le contenu de la rangée n'est pas reconstruit quand le
/// décalage change (cf. `SidebarDragMotion`, et `ListRowDragOffset` pour la page d'une liste).
private struct SidebarRowDragOffset<Key: Hashable>: ViewModifier {
  let motion: SidebarDragMotion<Key>
  let key: Key
  /// La ligne fait partie du groupe tiré : elle colle au curseur, sans animation — une ligne qui le
  /// « rattrape » avec 0,22 s de retard donne l'impression que le geste patine.
  let lifted: Bool

  func body(content: Content) -> some View {
    let offset = motion.offset(of: key, lifted: lifted)
    return
      content
      .offset(offset)
      .animation(lifted ? nil : .snappy(duration: 0.22), value: offset)
  }
}

/// Le trou d'insertion du glissement, derrière les lignes (visible seulement dans l'écart ouvert).
/// Même règle que `SidebarRowDragOffset` : le rectangle se lit ici, pas dans le corps.
///
/// MÊME rectangle que la surbrillance de sélection d'une ligne (`sidebarRow` : même couleur, même
/// rayon, même gabarit mesuré) — juste vide, sans anneau ni titre.
private struct SidebarReorderPlaceholder<Key: Hashable>: ViewModifier {
  let motion: SidebarDragMotion<Key>

  func body(content: Content) -> some View {
    content.background(alignment: .topLeading) {
      if let r = motion.placeholder {
        RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
          .fill(rowSelectionFill)
          .frame(width: r.width, height: r.height)
          .offset(x: r.minX, y: r.minY)
          .allowsHitTesting(false)
      }
    }
  }
}

/// Les compteurs de la barre latérale — anneaux, badges, « Aujourd'hui » —, tenus HORS de son corps.
///
/// Ce corps construit TOUTES les rangées, et il lisait `allTasks` : chaque écriture sur n'importe
/// quelle tâche — une coche, un ajout, un dépôt, un `sortIndex` renuméroté — le rejouait en entier,
/// refetch du `@Query` compris. Mesuré au `sample` le 8 octobre 2026 : le premier poste de l'app
/// à chaque geste, ~15 ms, pile sur la première image de son animation. Le `@Query` vit désormais
/// dans `SidebarTallySource`, invisible, qui ne publie qu'un compte qui a CHANGÉ ; et seules les
/// petites vues qui l'affichent le lisent.
@Observable
@MainActor
private final class SidebarTally {
  var counts = SidebarCounts(tasks: [])
  var today = 0
}

/// Le seul lecteur de `allTasks` de la barre latérale. Son corps se rejoue à chaque écriture, comme
/// avant celui de toute la sidebar — mais il ne construit rien, et `onChange` n'écrit dans `tally`
/// que ce qui a bougé.
///
/// Un `@Query` et pas les tâches de chaque liste par la relation : essayé et mesuré le 8 octobre
/// 2026, la relation coûte huit fois le refetch (801 échantillons contre 94 sur le même banc).
///
/// `Equatable` par l'IDENTITÉ de `tally` : sans ça, chaque rendu de la sidebar (un survol, une
/// sélection) le rejouait et recomptait toute la table — ~7 ms par passe mesuré le 29 octobre
/// 2026. Son `@Query`, lui, l'invalide toujours quand une tâche change.
private struct SidebarTallySource: View, Equatable {
  let tally: SidebarTally
  let day: Date
  let resetsDaily: Bool

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.tally === rhs.tally && lhs.day == rhs.day && lhs.resetsDaily == rhs.resetsDaily
  }
  @Query private var allTasks: [TaskItem]

  var body: some View {
    let counts = SidebarCounts(tasks: allTasks)
    // Compteur seulement là où il aide à décider quoi faire maintenant.
    let today = SmartList.today.filter(allTasks).count
    return Color.clear
      .onChange(of: counts, initial: true) { _, new in tally.counts = new }
      .onChange(of: today, initial: true) { _, new in tally.today = new }
  }
}

private struct TallyRing: View {
  let list: TodoList
  let tally: SidebarTally

  var body: some View {
    // Trait seul (pas de camembert plein) : une liste vide reste un anneau GRIS ; le bleu
    // n'apparaît qu'avec la progression, disque plein bleu quand tout est fait.
    ProgressRing(progress: tally.counts[list].progress)
      .tint(list.project?.color?.color)
  }
}

private struct TallyBadge: View {
  let list: TodoList
  let tally: SidebarTally

  var body: some View {
    let remaining = tally.counts[list].remaining
    if remaining > 0 {
      Text("\(remaining)")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary)
    }
  }
}

private struct TodayBadge: View {
  let tally: SidebarTally

  var body: some View {
    if tally.today > 0 {
      Text("\(tally.today)").foregroundStyle(.secondary)
    }
  }
}

private struct ArchiveListButton: View {
  let list: TodoList
  let tally: SidebarTally
  let action: () -> Void

  var body: some View {
    if tally.counts[list].isFinished {
      Button("Archiver la liste", action: action)
    }
  }
}
