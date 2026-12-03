import EventKit
import SwiftData
import SwiftUI

/// Page « Aujourd'hui » : ce qu'on a décidé de faire aujourd'hui.
///
/// Seules les tâches datées du JOUR MÊME (`SmartList.today`) apparaissent. Ni la veille ni le
/// lendemain : une tâche d'hier non faite quitte la page au passage de minuit et retourne dans sa
/// liste ou son projet. Pas de repêchage des retards — c'est ce qui empêche la page de devenir une
/// pile.
///
/// Une tâche créée ici est datée d'aujourd'hui d'office (cf. `createTask`) : c'est la raison
/// d'être de la page — noter ce qu'on fait maintenant sans avoir à choisir un projet.
///
/// Les tâches se réordonnent à la main (`TaskItem.smartOrder`) : c'est la raison d'être de la
/// page — on planifie sa journée en glissant, pas en ajustant des priorités jusqu'à ce que le tri
/// automatique tombe juste.
///
/// Le reste (édition, suppression, dates, durée, rappels, sous-tâches) vient de la `TaskRow` de
/// `TaskListView`, la même que les pages de liste.
struct TodayPageView: View {
  @Binding var searchPresented: Bool

  @Environment(RemindersService.self) private var remindersService
  /// Le glisser vers la barre latérale : la page n'en connaît que le nom, tout se joue au
  /// relâchement (cf. `dropTaskDrag`).
  @Environment(SidebarDrop.self) private var filing
  @Environment(\.modelContext) private var modelContext
  @Query private var allTasks: [TaskItem]
  // Destination de la tâche libre créée depuis cette page (cf. `createTask`) : l'Inbox, comme
  // toute tâche sans projet — « Aujourd'hui » ne fait que la filtrer par date, ce n'est pas sa
  // liste propre.
  @Query(filter: #Predicate<TodoList> { $0.isInbox }) private var inboxLists: [TodoList]
  /// Cibles du « Déplacer vers… » : depuis cette page, toutes les listes EN COURS sont des
  /// destinations possibles (les tâches affichées viennent déjà d'un peu partout). Les archivées
  /// sont écartées par la requête, pas par rangée (cf. `TodoList.archivedAt`).
  @Query(filter: #Predicate<TodoList> { $0.archivedAt == nil }) private var activeLists: [TodoList]
  // Les destinations du « Déplacer vers… » partent des projets, rangés comme la sidebar.
  @Query private var moveProjects: [Project]
  @Query private var moveAreas: [Area]
  // Ce que la page appelle « aujourd'hui » ne doit pas être figé à l'ouverture : `startOfToday`
  // en dépend (la date posée à une tâche créée ici), et le rafraîchissement EventKit aussi. Une
  // page laissée ouverte à travers minuit daterait d'hier : `.NSCalendarDayChanged` (cf. `body`)
  // le remet à jour. Tout ce qui en dépend se compte en JOURS — rien dans cette page ne change à la
  // minute — donc un minuteur à 60 s ne ferait que rejouer le corps (et toutes ses rangées) 1 440
  // fois par jour pour rien.
  @State private var now = Date()
  /// Brouillon de la tâche libre (sans liste ni projet) créable depuis cette page.
  @State private var draft = ""
  @FocusState private var draftFocused: Bool
  /// Sélection (clic) et édition (clic sur une ligne déjà sélectionnée) — c'est `TaskRow` qui les
  /// consomme. Même type que les autres pages de tâches (cf. `TaskFocus`) : les transitions y sont
  /// écrites une fois, les courbes restent ici.
  @State private var focus = TaskFocus()
  /// Le glissement en cours, et les positions de repos qui lui servent de repère.
  @State private var reorder = TaskPageReorder()
  /// Ligne dont les sous-tâches sont repliées le temps du geste (cf. `TaskDragCollapse`).
  @State private var dragCollapse = TaskDragCollapse()

  /// La date posée par la page (création et ⊕ de la réserve). Adossée à `now`, rafraîchi au
  /// changement de jour (`NSCalendarDayChanged`) : une fenêtre laissée ouverte toute la nuit date
  /// bien du bon jour au matin.
  private var startOfToday: Date { Calendar.current.startOfDay(for: now) }

  /// Ce que les sections Apple montrent : tout SAUF ce qui est déjà à l'écran sous forme de tâche.
  /// Un rappel lié y était déjà exclu ; un ÉVÉNEMENT créé par l'app (une tâche à durée) l'est
  /// désormais pour la même raison — sinon la même chose apparaît deux fois sur la page.
  ///
  /// Rappels et événements dans UN seul ensemble d'identifiants : ils ne vivent pas dans le même
  /// espace de noms, aucun ne peut être pris pour l'autre, et la table des tâches n'est traversée
  /// qu'une fois. Une FONCTION appelée en tête du `body`, pas des propriétés calculées : chaque
  /// section lit sa liste DEUX fois (`isEmpty`, puis le `ForEach`), ce qui refaisait le balayage
  /// quatre fois par rendu.
  ///
  /// Les listes elles-mêmes sont en cache dans `remindersService` (cf. son commentaire), pas ici :
  /// une `@State` locale repartirait de zéro à chaque réouverture de l'onglet, ce qui rechargeait
  /// visiblement la page à chaque fois.
  private func appleItems() -> (events: [EKEvent], reminders: [EKReminder]) {
    let linked = Set(RemindersService.appleIdentifiers(of: allTasks))
    return (
      remindersService.todayEvents.filter { !linked.contains($0.eventIdentifier ?? "") },
      remindersService.todayReminders.filter { !linked.contains($0.calendarItemIdentifier) }
    )
  }

  var body: some View {
    // Construite UNE fois par rendu, puis distribuée. Avant, chaque lecture de `tasks` refiltrait
    // et retriait toute la base — plusieurs fois par image.
    let page = TodayPage.build(from: allTasks)
    // Même règle que `page` : calculé une fois, distribué ensuite (cf. `appleItems`).
    let apple = appleItems()
    // La séquence VIVANTE, comme sur les autres pages. Elle ne bouge pas d'elle-même pendant un
    // geste (rien n'est écrit avant le relâchement), et c'est ce qui compte : rendre une séquence
    // figée puis rebasculer sur la vivante au lâcher faisait DEUX mouvements en même temps — le
    // `ForEach` réordonnait ses identités pendant que les décalages revenaient à zéro. La rangée
    // partait à l'opposé avant de revenir se poser.
    //
    // Le geste, lui, garde bien sa copie figée pour son calcul (cf. `TaskPageReorder`) : ce qui est
    // rendu et ce qui est calculé n'ont pas les mêmes contraintes.
    let rows = page.tasks
    // Les cibles du « Déplacer vers… », lues UNE fois pour toutes les rangées (cf. `MoveTargetIndex`).
    let moveIndex = MoveTargetIndex(projects: moveProjects, areas: moveAreas, lists: activeLists)
    // Champ de création : journée vide seulement — ou focalisé, pour ne pas se dérober en pleine
    // saisie enchaînée. Cf. `ListPageView.showsNewTaskField`. Lu aussi par le ⊕ de la barre du bas,
    // qui ne peut donc pas viser un champ absent.
    let showsNewTaskField = rows.isEmpty || draftFocused
    // Largeur EXPLICITE et pas `maxWidth: .infinity`, sans quoi le titre d'une tâche en édition
    // disparaît. Le pourquoi est dans `PIEGES.md` § Layout, avec la mesure.
    return GeometryReader { geo in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          header

          Group {
            eventsSection(apple.events)

            ForEach(rows) { task in
              taskRow(for: task, moveIndex: moveIndex, draggable: true, rows: rows)
            }
            if showsNewTaskField { newTaskRow }
            remindersSection(apple.reminders)
          }
        }
        .frame(width: max(geo.size.width - 2 * gutter, 1), alignment: .leading)
        .padding(.horizontal, gutter)
        .padding(.top, 30)
      }
    }
    // Le trou d'insertion, la couche de glissement des rangées, la courbe : tout vient de
    // `TaskPageChrome`. Une page qui glisse ne redécrit rien de ce qui se voit.
    .taskReorderPlaceholder(reorder)
    // Le socle commun des pages de tâches : ⌫ et ↑/↓.
    // Le socle porte AUSSI les cadres des lignes : une seule mesure pour le clic dans le vide et
    // pour le glissement, gelée pendant un geste. Sans ce `reorder:`, la page mesure dans le vide —
    // le socle range les cadres chez lui et le glissement n'en voit aucun.
    .taskPageBase(
      focus: $focus, blocks: { page.blocks }, delete: delete,
      reorder: reorder,
      // Le MÊME geste que le ⊕ de la barre du bas : le champ de saisie prend le focus.
      newTask: MenuAction(id: "newTask.today", run: createTaskInEditMode),
      locatesClicks: true
    )
    .safeAreaInset(edge: .bottom, spacing: 0) {
      BottomToolbar(
        // Sans champ affiché, le ⊕ retombe sur ⌘N plutôt que de rester muet.
        onNewTask: {
          if showsNewTaskField { draftFocused = true } else { createTaskInEditMode() }
        },
        onInsertHeader: nil,
        onSearch: { searchPresented = true })
    }
    // Minuit (ou un changement d'heure, de fuseau, un réveil après minuit) : le seul moment où « le
    // jour même » change. `receive(on:)` parce que rien ne garantit le fil de cette notification, et
    // qu'un `@State` écrit ailleurs qu'en principal est un plantage à retardement. Même réveil que
    // « Tâches » et les pages de liste.
    .onReceive(
      NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)
    ) { _ in now = Date() }
    .task { await refreshAppleItems() }
    // Un rappel/événement peut changer côté Rappels/Calendrier pendant que Today est ouvert ou
    // en arrière-plan — même double déclencheur que `ContentView.syncCompletionsFromReminders`.
    .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
      Task { await refreshAppleItems() }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      Task { await refreshAppleItems() }
    }
  }

  /// Silencieux si l'accès Rappels/Calendrier est refusé : les sections restent vides, le reste
  /// de la page fonctionne normalement (pas d'écran d'erreur pour une section informative).
  private func refreshAppleItems() async {
    await remindersService.refreshToday(now: now)
  }

  private var header: some View {
    HStack(spacing: 10) {
      PageHeaderIcon(systemImage: SmartList.today.systemImage, tint: SmartList.today.color)
      Text(SmartList.today.label)
        .font(.app(.title).bold())
      Spacer(minLength: 0)
    }
    // Colonne des repères de section (cf. `ListPageView.inboxHeader`, même règle) : les lignes
    // décrochent d'un `rowInset` de plus, c'est ce qui creuse la hiérarchie.
    .padding(.leading, taskContentColumn)
    .padding(.bottom, 14)
  }

  // MARK: Lignes de tâche

  /// La MÊME `TaskRow` que dans une page de liste : édition, suppression, dates, durée, rappels et
  /// sous-tâches viennent avec, sans une ligne de plus ici.
  private func taskRow(
    for task: TaskItem, moveIndex: MoveTargetIndex, showsParent: Bool = true,
    draggable: Bool = false, rows: [TaskItem] = []
  ) -> some View {
    // Typés ici : un ternaire entre une closure et `nil` ne s'infère pas au milieu d'une chaîne de
    // modificateurs, et le compilateur n'en dit rien d'utile.
    let onDrag: ((CGSize, CGPoint) -> Void)? =
      draggable
      ? { translation, start in
        // Replier AVANT d'armer, et renoncer à cette image : cf. `TaskDragCollapse`.
        // Testé AVANT de muter : réécrire le `@State` à chaque image invaliderait la page.
        if dragCollapse.shouldCollapse(task, translation: translation) {
          _ = dragCollapse.collapseIfNeeded(task, translation: translation)
          return
        }
        reorder.track(task, by: translation, in: rows)
        filing.arm(
          grabbedAt: start, restingFrame: reorder.frames[.task(task.persistentModelID)])
      }
      : nil
    let onDrop: (() -> Void)? = draggable ? { dropDraggedTask() } : nil
    return TaskRow(
      task: task,
      isSelected: focus.isSelected(task),
      isEditing: focus.isEditing(task),
      moveTargets: moveIndex.excluding(task.list?.persistentModelID),
      showsDate: false,
      parentTag: showsParent ? TaskParentTag(of: task) : nil,
      onBeginEditing: { beginEditing(task) },
      onEndEditing: { endEditing(task) },
      onMove: { move(task, to: $0) },
      onDuplicate: { duplicate(task) },
      onDelete: { delete(task) },
      onCompletionChanged: {},
      collapsedForDrag: dragCollapse.isCollapsed(task)
    )
    // Sans ses fermetures : cf. `TaskRow: Equatable`.
    .equatable()
    // Un geste unique, comme dans `ListPageView` — pas deux `.onTapGesture` : le tap simple aurait
    // attendu la fin de la fenêtre de double-clic avant d'être délivré (cf. `RowPressGesture`,
    // qui documente la demi-seconde que ça coûtait ici).
    .rowPressGesture(
      isSelected: focus.isSelected(task),
      isEditing: focus.isEditing(task),
      onSelect: { select(task) },
      onEdit: { beginEditing(task) },
      onDrag: onDrag,
      onDrop: onDrop
    )
    // Rien n'est capturé en image : c'est la vraie rangée qui se déplace, donc rien ne disparaît
    // ni ne réapparaît au relâchement.
    .taskRowDragLayer(reorder, task: task, airborne: filing.isAirborne)
    // La même entrée que sur une page de liste : créée, ou revenue par ⌘Z.
    .taskRowInsertion()
    // Ce qui permet au socle de savoir qu'un clic est tombé À CÔTÉ des tâches, et au glissement de
    // savoir où la ligne peut se poser.
    .measureTaskRow(task)
  }

  /// Relâchement. La mécanique (lire le plan avant de désarmer, tout écrire en une transaction)
  /// est dans `dropTaskDrag` ; ici il ne reste que ce qui appartient à cette page — le rang.
  private func dropDraggedTask() {
    guard reorder.draggedTask != nil else { return reopenAfterDrag($dragCollapse) }
    dropTaskDrag(
      reorder, onto: filing, lists: activeLists, in: modelContext, collapse: $dragCollapse
    ) { ordered in
      TaskItem.stampSmartOrder(ordered)
      modelContext.saveWhenSettled()
    }
  }

  private func select(_ task: TaskItem) {
    withAnimation(taskSelectFade) { focus.select(task) }
    // Même raison que dans `ListPageView.select` : sans ça le champ « Nouvelle tâche » reste le
    // premier répondeur AppKit et intercepte ⌫ au lieu de la suppression de la sélection.
    draftFocused = false
  }

  private func beginEditing(_ task: TaskItem) {
    withAnimation(taskFlow) { focus.edit(task) }
    draftFocused = false
  }

  private func endEditing(_ task: TaskItem) {
    guard focus.isEditing(task) else { return }
    withAnimation(taskFlow) { focus.endEditing(task) }
  }

  /// Pose la tâche à la fin de sa nouvelle liste, comme `ListPageView.move`.
  private func move(_ task: TaskItem, to target: TaskDestination) {
    focus.forget(task)
    task.file(to: target, in: modelContext)
    modelContext.saveWhenSettled()
  }

  private func duplicate(_ task: TaskItem) {
    guard let list = task.list else { return }
    let clone = task.copy(into: list)
    clone.sortIndex = task.sortIndex + 1
    modelContext.insertAndSave(clone)
  }

  private func delete(_ task: TaskItem) {
    focus.forget(task)
    // Son rappel — ou son événement — part avec elle : laissé derrière, il revient dans la section
    // « Rappels » ou « Calendrier » de cette même page (cf. `RemindersService.forgetAppleItems`).
    withAnimation(taskInsert) {
      _ = modelContext.deleteTasksAndSave([task], forget: remindersService.forgetAppleItems)
    }
  }

  /// Coche le VRAI rappel Apple (`RemindersService.setCompleted`, déjà utilisé pour les tâches
  /// liées à un rappel) — retrait optimiste immédiat de la liste locale, comme `toggle(_:)` pour
  /// une tâche : on ne montre jamais que des rappels non complétés, cocher en fait donc sortir un
  /// tout de suite plutôt que d'attendre le prochain rafraîchissement.
  private func completeReminder(_ reminder: EKReminder) {
    let id = reminder.calendarItemIdentifier
    withAnimation(taskInsert) { remindersService.removeTodayReminder(id) }
    Task { try? await remindersService.setCompleted(true, identifier: id) }
  }

  /// Champ de création d'une tâche libre : ni liste ni projet, seulement datée d'aujourd'hui.
  /// Même retrait que `TodayRow` (case à cocher fantôme) pour rester aligné avec les titres.
  private var newTaskRow: some View {
    HStack(spacing: 10) {
      RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        .strokeBorder(Color(nsColor: .tertiaryLabelColor), lineWidth: 1)
        .overlay {
          Image(systemName: "plus")
            .font(.app(9, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .frame(width: 16, height: 16)
      TextField("Nouvelle tâche…", text: $draft)
        .textFieldStyle(.plain)
        // Même police qu'un titre de tâche (cf. `ListPageView.newTaskRow`) : le `body` natif est
        // 1 pt plus petit que l'échelle `Typo` de l'app.
        .font(.app(.body))
        .focused($draftFocused)
        .onSubmit(createTask)
    }
    // Mêmes paddings qu'une `TaskRow` au repos (vertical 6, `rowInset` horizontal) : la rangée de
    // création garde exactement le rythme des tâches — même règle que `ListPageView.draftRow`.
    .padding(.vertical, 6)
    .padding(.horizontal, rowInset)
    // Même décalage que `TaskRow` : ce ＋ tient la place d'une case, il suit donc `taskRowColumn`.
    .padding(.leading, taskContentColumn)
  }

  /// ⌘N : la tâche est créée VIDE et s'ouvre AUSSITÔT en édition — carte complète, avec notes,
  /// sous-tâches, date et priorité. C'est le geste de `ListPageView.createTaskInEditMode`, et il
  /// vaut désormais sur toutes les pages qui savent créer : le même raccourci ne peut pas donner
  /// deux résultats selon l'onglet.
  ///
  /// À ne pas confondre avec le ⊕ de la barre du bas (et le clic dans le champ « Nouvelle tâche »),
  /// qui posent seulement le focus sur ce champ : là on tape un titre et on valide, sans ouvrir la
  /// carte. Les deux chemins coexistent volontairement — l'un pour noter vite, l'autre pour
  /// détailler tout de suite.
  private func createTaskInEditMode() {
    // Datée d'aujourd'hui d'office, exactement comme une tâche notée dans le champ du bas : c'est
    // ce qui fait la page.
    // ⌘N martelé enchaîne les lignes au lieu de rouvrir la même carte (cf. `nameIfBlank`).
    keepEditedTaskIfBlank(focus, in: modelContext)
    let task = TaskItem(title: "", when: startOfToday, list: inboxLists.first)
    // Juste SOUS la ligne visée, puis édition au tour de boucle suivant : cf. le helper.
    insertTaskUnderSelection(
      task, among: TodayPage.build(from: allTasks).tasks, focus: $focus, in: modelContext)
  }

  private func createTask() {
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    draft = ""
    guard !title.isEmpty else {
      draftFocused = false
      return
    }
    // Datée d'aujourd'hui d'office : c'est ce qui fait la page. Une tâche notée ici est une tâche
    // qu'on fait aujourd'hui — sinon elle se note dans « Tâches », qui ne date rien.
    let task = TaskItem(title: title, when: startOfToday, list: inboxLists.first)
    withAnimation(taskInsert) { modelContext.insertAndSave(task) }
    draftFocused = true
  }

  // MARK: Rappels et événements Apple (lecture seule)

  /// Absente si vide — une page neuve ne montre pas une section sans rien dedans (même
  /// convention que `archiveSection` de `ListPageView`).
  @ViewBuilder private func remindersSection(_ unlinked: [EKReminder]) -> some View {
    if !unlinked.isEmpty {
      AppleItemsSection(title: "Rappels", systemImage: "bell") {
        ForEach(unlinked, id: \.calendarItemIdentifier) { reminder in
          ReminderRow(reminder: reminder, onToggle: { completeReminder(reminder) })
        }
      }
    }
  }

  /// Pas de bandeau ni de `Divider` ici (contrairement à « Rappels ») : à la demande de Ryan,
  /// les événements s'affichent seuls, tout en haut de la page.
  @ViewBuilder private func eventsSection(_ events: [EKEvent]) -> some View {
    if !events.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(events, id: \.eventIdentifier) { EventRow(event: $0) }
      }
      .padding(.top, 10)
      .padding(.bottom, 20)
    }
  }
}

/// Bandeau + contenu partagés par les sections « Rappels » et « Événements » : lecture seule,
/// donc pas de champ de création ni de menu — juste un titre et ses lignes.
private struct AppleItemsSection<Content: View>: View {
  let title: String
  let systemImage: String
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Le TRAIT se range dans la colonne comme le bandeau qu'il annonce. Laissé pleine largeur, il
      // partait 20 pt à gauche de tout le reste de la page — et c'est lui qu'on voit en premier,
      // donc c'est lui qui faisait passer le bloc entier pour désaligné, bandeau juste au pixel près.
      Divider()
        .padding(.vertical, 10)
        .padding(.leading, taskContentColumn)
      HStack(spacing: 6) {
        Image(systemName: systemImage)
          .font(.app(11))
        Text(title)
      }
      .font(.app(.subheadline).weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.leading, taskContentColumn)
      .padding(.bottom, 6)
      // Posé sur le trait et le bandeau, jamais sur le BLOC : `content` est un `ReminderRow`, qui
      // porte déjà le sien (« À venir » l'affiche hors de ce conteneur). Sur le bloc, il s'ajouterait
      // au sien et la case partirait 20 pt trop loin.
      content
    }
    .padding(.top, 8)
  }
}

/// Ligne d'un rappel Apple — MÊME design qu'une tâche (`TaskCheckbox`, titre), pour qu'il se lise
/// comme une tâche du jour parmi les autres, sans repère de provenance.
struct ReminderRow: View {
  let reminder: EKReminder
  var onToggle: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      TaskCheckbox(isCompleted: false, onToggle: onToggle)
      Text((reminder.title?.isEmpty == false ? reminder.title : nil) ?? "Sans titre")
        .font(.app(.body))
      Spacer(minLength: 0)
    }
    .padding(.vertical, 6)
    .padding(.horizontal, rowInset)
    // Même colonne qu'une `TaskRow` : sa case tombe sur `taskRowColumn` (le `rowInset` ci-dessus
    // l'y amène depuis ce bord). Un rappel se lit comme une tâche du jour, il ne peut pas être la
    // seule case de la page à ne pas s'aligner sur les autres.
    .padding(.leading, taskContentColumn)
    .contentShape(Rectangle())
  }
}

/// Ligne d'un événement du Calendrier Apple — encadré teinté de la couleur du calendrier
/// d'origine, plutôt qu'une simple pastille : c'est le repère visuel le plus direct pour
/// distinguer un rendez-vous fixe d'une tâche ou d'un rappel.
struct EventRow: View {
  let event: EKEvent

  // `calendar` et `cgColor` sont tous deux `null_unspecified` côté EventKit (donc implicitement
  // déballés) : un calendrier d'abonnement peut n'avoir aucune couleur, et l'`init` de `Color` la
  // veut non optionnelle — la teinte système sert alors de repli plutôt que de planter.
  private var tint: Color {
    (event.calendar?.cgColor).map(Color.init(cgColor:)) ?? .accentColor
  }

  var body: some View {
    HStack(spacing: 8) {
      Text(timeLabel)
        .foregroundStyle(tint)
        .monospacedDigit()
      Text(event.title ?? "Sans titre")
      Spacer(minLength: 0)
    }
    .font(.app(.callout))
    .padding(.horizontal, rowInset)
    .padding(.vertical, 6)
    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(tint.opacity(0.4))
    )
    // Le CADRE se cale sur `taskRowColumn`, la colonne des CASES — pas sur celle des repères de
    // section. Un événement est le contenu d'une journée, au même titre qu'une tâche : il décroche
    // donc comme elle. Posé un `rowInset` plus à gauche (sur `taskContentColumn`), il se lisait au
    // même niveau que le titre de la section qui le coiffe, et la hiérarchie disparaissait.
    // Porté ICI et pas par les pages : les trois qui l'affichent (« Aujourd'hui », « Tâches »,
    // « À venir ») le posent sans retrait à elles, une seule valeur les tient toutes.
    .padding(.leading, taskRowColumn)
  }

  private var timeLabel: String {
    event.isAllDay
      ? "Toute la journée" : event.startDate.formatted(date: .omitted, time: .shortened)
  }
}

// `TodayRow`, `UndatedRow` et `EstimateTag` ont été retirés : la page rend désormais la `TaskRow`
// de `TaskListView`, qui apporte édition, suppression, dates, durée, rappels et sous-tâches.
// Une ligne propre à cette page aurait redivergé au premier changement de l'autre.
