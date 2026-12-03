import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Page d'une to-do list : en-tête (titre, anneau, notes), tâches et en-têtes de section
/// réordonnables, champ « Nouvelle tâche » par bloc, archivées repliées en bas.
///
/// Volontairement bâtie sur `ScrollView` + `VStack`, et PAS sur `List`. `List` sur macOS
/// est adossée à `NSTableView` (AppKit) : elle donne gratuitement reorder/sélection/clavier,
/// mais elle verrouille tout le reste — hauteur de ligne animée, `matchedGeometryEffect`,
/// fonds et hover custom, ressorts. Pour une surface dont l'animation EST le produit (Things),
/// ce plafond ne convient pas. Ici on possède chaque pixel ; reorder/sélection/clavier seront
/// réintroduits à la main, au fur et à mesure des specs.
///
/// **`VStack` et surtout pas `LazyVStack`**, et ce n'est pas un détail : c'était un `LazyVStack`,
/// et c'est ce qui rendait le glisser saccadé sur cette page alors qu'il est fluide sur « Tâches »
/// (qui est en `VStack`). Les décalages du réordonnancement font entrer et sortir les rangées du
/// viewport paresseux, qui les DÉTRUIT et les RECONSTRUIT en boucle — menu contextuel compris.
/// Mesuré le 6 août 2026, même glissement simulé sur 24 lignes, fenêtre de 2 s :
/// **fil principal saturé à 100 % en `LazyVStack` (964 échantillons de travail, dont 134 dans
/// `TaskRow.body` et 38 dans `TaskRow.taskMenu`) contre 9 % en `VStack` (124)**. Le projet avait
/// déjà mesuré et rejeté `LazyVStack` sur « Aujourd'hui » pour cette raison exacte ; la leçon
/// n'avait simplement jamais été appliquée ici.
///
/// ponytail: toutes les rangées sont donc construites. Sans objet aux volumes réels (24 lignes,
/// 50 tâches en base) ; le jour où une liste se compte en centaines, ce sera à remesurer — mais la
/// réponse ne sera pas `LazyVStack` tant que cette page se réordonne au doigt.
struct ListPageView: View {
  @Bindable var list: TodoList
  @Environment(RemindersService.self) private var remindersService
  @Binding var selection: SidebarSelection?
  @Binding var searchPresented: Bool
  @Binding var pendingTitleFocus: PersistentIdentifier?

  /// Le glisser vers la barre latérale, le même partout : la ligne en vol publie son cadre
  /// (`taskRowDragLayer`) et la cible se lit au relâchement (`dropTaskDrag`).
  @Environment(SidebarDrop.self) private var filing
  @Environment(\.modelContext) private var modelContext
  // Toutes les listes, archivées comprises : `#Nom` les vise encore. Le « Déplacer vers… » du menu
  // d'une tâche, lui, en écarte les archivées (cf. `moveTargets` en tête du body).
  @Query private var allLists: [TodoList]
  // Idem pour la saisie rapide `#projet`, qui rattache la tâche au projet sans liste.
  @Query private var allProjects: [Project]
  @Query private var allAreas: [Area]
  // Un brouillon de saisie par bloc (clé = `TaskBlock.id`) : chaque champ « Nouvelle tâche » garde
  // son texte indépendamment des autres.
  @State private var drafts: [String: String] = [:]
  /// Jetons de saisie rapide déjà sortis du texte et affichés en pastilles, par bloc.
  @State private var draftTokens: [String: DraftTokens] = [:]
  @AppStorage(TextShortcut.storageKey) private var shortcutData = Data()
  /// Sélection (clic) et édition (clic sur une ligne déjà sélectionnée) — c'est `TaskRow` qui les
  /// consomme. Même type que « Aujourd'hui » et « Tâches » (cf. `TaskFocus`) : les transitions y sont
  /// écrites une fois, les courbes restent ici.
  @State private var focus = TaskFocus()
  // En-tête en attente de confirmation de suppression (non nil ⇒ alerte affichée). Elle ne passe
  // par l'alerte QUE si elle porte des tâches ; vide, la suppression est immédiate.
  @State private var headerDeletionCandidate: TaskItem?
  /// Le glissement de la page — le MÊME moteur que les pages intelligentes (`TaskPageReorder`), qui
  /// emporte aussi un bloc d'en-tête et écarte les champs « Nouvelle tâche ». Cette page en a tenu
  /// un second, à elle (`ListDragMotion`, `dragState`, `endDrag`) : quatre courbes au lâcher, et les
  /// correctifs « devient fluide » qui revenaient. Ses cadres sont aussi ceux des clics de la page.
  @State private var reorder = TaskPageReorder()
  // Ligne dont les sous-tâches sont repliées le temps du geste (cf. `TaskDragCollapse`). Posée
  // AVANT l'empoignade — c'est elle qui gèle les cadres, et le trou doit se calculer sur la
  // hauteur réduite.
  @State private var dragCollapse = TaskDragCollapse()
  /// Survol de l'en-tête de page. Dans une classe observée et pas dans un `@State` : écrit à chaque
  /// entrée/sortie de la souris, un `@State` ferait rejouer ce corps — donc toutes les rangées de la
  /// page — pour allumer un seul ••• (cf. `HoverFlag`). Seul `HoverRevealed` le lit.
  @State private var headerHover = HoverFlag()
  @State private var pickingListDate = false
  @FocusState private var focusedDraft: String?
  @FocusState private var notesFocused: Bool
  // Archivage des tâches cochées. AUCUNE donnée de plus : « archivée » se DÉDUIT de `completedAt`
  // (déjà stocké) et du réglage `CompletedTaskRetention` — rien n'est supprimé ni déplacé, la tâche
  // sort seulement du flux de la liste et rejoint la section « Archivées » dépliable en bas de page.
  // Une règle par date plutôt qu'un ensemble d'ID de tâches cochées : `persistentModelID` mute à
  // l'autosave (cf. la duplication de sous-tâches), un ensemble se serait vidé tout seul.
  @AppStorage(CompletedTaskRetention.storageKey) private var retentionRaw = CompletedTaskRetention
    .untilNextDay.rawValue
  // `isArchived` dépend de l'heure qu'il est, or SwiftUI ne redessine que sur changement d'état.
  // Deux réveils, un par mode qui a une échéance : le bump programmé par `scheduleArchiveRefresh`
  // (1,5 s après une coche) et le passage de minuit (`.NSCalendarDayChanged`, cf. `body`). Sans eux,
  // la tâche resterait affichée jusqu'au prochain redessin fortuit.
  @State private var tick = Date()
  @State private var archivesExpanded = false

  var body: some View {
    // Les décalages et le trou ne se calculent PLUS ici : ils sont produits par le geste, une fois
    // par image, et lus par les seuls modificateurs qui les appliquent (cf. `TaskPageReorder`). Les
    // lire ici ferait rejouer ce corps — et toutes ses rangées — à chaque image du glissement.
    //
    // Le « Déplacer vers… » de TOUTES les rangées, lui, se filtre bien une fois par rendu. Les
    // archivées en sortent ici et pas dans la requête : `allLists` sert aussi à `#Nom`, qui les
    // garde.
    // Une seule lecture des identifiants et des projets pour toutes les rangées (cf.
    // `MoveTargetIndex`) ; la liste affichée s'écarte à part.
    let moveTargets = MoveTargetIndex(
      projects: allProjects, areas: allAreas, lists: allLists.filter { !$0.isArchived }
    )
    .excluding(list.persistentModelID)
    // UNE traversée de `list.tasks` par rendu, distribuée ensuite. Il y en avait cinq — les blocs
    // du `ForEach`, ceux du socle (`taskPageBase`), les archivées, l'anneau
    // de l'en-tête —, et cette relation est le poste le plus cher de la page : chaque lecture
    // reconstruit le tableau à travers SwiftData. Mesuré au `sample` le 8 octobre 2026.
    let ordered = list.orderedTasks
    let blocks = blocks(of: ordered)
    return GeometryReader { geo in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          pageHeader(progress: TodoList.progress(of: ordered))
            // Calé sur le bord de section (`gutter`), comme les bandeaux d'en-tête et les fonds de
            // sélection des lignes — et comme les en-têtes d'« Aujourd'hui » et « Archives ». Le
            // `rowInset` des lignes est un retrait INTÉRIEUR à leur fond : le reprendre ici
            // décalait tout l'en-tête de 10 pt à droite de chaque bord visible en dessous.
            .padding(.bottom, 14)

          // Une en-tête ouvre un BLOC : elle et les tâches qui la suivent, jusqu'à la prochaine
          // en-tête. Un bloc VIDE porte un champ « Nouvelle tâche » (cf. `showsNewTaskField`) —
          // créer y insère la tâche à la fin de CE bloc, pas tout en bas de la liste.
          ForEach(blocks) { block in
            if let header = block.header {
              draggableRow(for: header, moveTargets: moveTargets)
            }
            ForEach(block.tasks) { task in
              draggableRow(for: task, moveTargets: moveTargets)
            }
            if showsNewTaskField(block) {
              draggableNewTaskRow(for: block)
            }
          }

          // Masquée pendant un glissement, mais MONTÉE : retirée puis réinsérée, elle entrait DANS
          // la transaction du lâcher (interdit, CLAUDE.md § 3) et la page défilée en bas sautait.
          archiveSection(ordered)
            .modifier(HiddenWhileDragging(reorder: reorder))
        }
        // Largeur EXPLICITE et pas `maxWidth: .infinity`. Un `LazyVStack` impose d'office la
        // largeur proposée à ses rangées ; un `VStack`, non — il leur propose une largeur
        // INDÉTERMINÉE, et chacune se réduit à sa taille idéale. Invisible sur une ligne au repos
        // (son texte a une largeur intrinsèque), fatal sur la ligne en ÉDITION : son `TextField`
        // focalisé délègue son rendu au field editor d'AppKit, dont la largeur idéale est nulle —
        // le titre disparaissait purement et simplement (mesuré à la capture d'écran, 6 août 2026).
        .frame(width: max(geo.size.width - 2 * gutter, 1), alignment: .leading)
        .padding(.horizontal, gutter)
        .padding(.top, 30)
        // Espace de référence partagé : mesure des positions de repos ET translation du drag.
        // Le repère du socle, redéclaré SUR la pile intérieure : les cadres restent ceux du contenu,
        // stables quand la page défile (celui du socle est posé hors du `ScrollView`).
        .coordinateSpace(name: taskPageSpace)
        // Placeholder du trou d'insertion, DERRIÈRE les lignes (il n'est donc visible que dans
        // le vide ouvert par l'écartement). Le DESSIN est partagé avec les pages intelligentes
        // (`taskReorderPlaceholder`) : seul le calcul du rectangle appartient à cette page.
        .taskReorderPlaceholder(reorder)
        // Même repère que le placeholder ci-dessus (posé au même point d'ancrage) : ses points
        // sont donc directement comparables à `reorder.frames`, mesurés dans le même `taskPageSpace`.
        .background(RightClickObserver(onRightClick: selectAtRightClick))
        .background(LeftClickOutsideObserver(onClick: dismissSelectionIfOutside))
        .frame(minHeight: geo.size.height, alignment: .top)
      }
      // Barre d'outils en bas de la fenêtre : nouvelle tâche, en-tête, recherche.
      .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    }
    // Toute fin d'édition applique la saisie rapide — Échap compris, que le socle referme pour
    // les cinq pages (cf. `EscapeRouter`). Idempotent : Entrée l'a déjà appliquée.
    .onChange(of: focus.editing) { previous, _ in
      guard let previous,
        let task = list.tasks.first(where: { $0.persistentModelID == previous }),
        !task.isDeleted
      else { return }
      applyQuickEntry(to: task)
    }
    // ⌘⇧N, dans le menu *Fichier* comme ⌘N (cf. `MainMenuCommands`). Les en-têtes de section
    // n'existent que sur cette page : elle est la seule à publier l'action, l'item se grise
    // ailleurs. Un moniteur `NSEvent` la portait, parce que deux `.keyboardShortcut` sur la même
    // lettre se marchent dessus sous SwiftUI — un MENU, lui, distingue ⌘N de ⌘⇧N sans effort :
    // c'est AppKit qui compare les modificateurs, comme dans toutes les apps du système.
    .focusedSceneValue(
      \.newHeader, MenuAction(id: "newHeader.\(list.uuid)", run: insertHeader)
    )
    // Le socle commun des pages de tâches : ⌫ sur la sélection, ↑/↓ pour la déplacer. Un seul pan,
    // toujours visible : cette page n'a pas de section repliable, mais elle passe par les mêmes
    // `TaskPageBlock` que les autres — une page ne choisit pas sa façon de déclarer ses lignes.
    // `blocks` est déjà ce que le `body` parcourt, en-têtes de section comprises (`items`), donc
    // l'ordre AFFICHÉ (les archivées n'y sont pas) et non celui du modèle.
    .taskPageBase(
      focus: $focus,
      blocks: { [.visible(blocks.flatMap(\.items))] },
      delete: requestDelete,
      // Le socle porte les cadres (gelés pendant un geste) ; la page ne fait que viser.
      reorder: reorder,
      // L'`uuid` de la liste dans l'id : la vue est RÉUTILISÉE d'une liste à l'autre (pas de
      // `.id(...)`, cf. plus haut), et deux ids identiques feraient créer la tâche dans la liste
      // précédente.
      newTask: MenuAction(id: "newTask.\(list.uuid)", run: createTaskInEditMode),
      // Ses propres moniteurs de clic (`RightClickObserver`, `LeftClickOutsideObserver` plus haut) :
      // ils en font plus que ceux du socle (saisie rapide, notes, brouillons), sur les MÊMES
      // cadres (`reorder.frames`). Ceux du socle les doubleraient.
      locatesClicks: false
    )
    // Confirmation seulement si l'en-tête porte des tâches ; sinon `requestDeleteSelectedHeader`
    // supprime directement. Les tâches, elles, ne sont PAS supprimées — l'en-tête retirée, elles
    // rejoignent la section précédente.
    .alert(
      "Supprimer l’en-tête ?",
      isPresented: Binding(
        get: { headerDeletionCandidate != nil },
        set: { if !$0 { headerDeletionCandidate = nil } }
      ),
      presenting: headerDeletionCandidate
    ) { header in
      Button("Supprimer", role: .destructive) {
        delete(header)
        headerDeletionCandidate = nil
      }
      Button("Annuler", role: .cancel) { headerDeletionCandidate = nil }
    } message: { header in
      let name = header.title.isEmpty ? "Cette en-tête" : "« \(header.title) »"
      Text("\(name) contient des tâches. Elles ne seront pas supprimées, seule l’en-tête le sera.")
    }
    // La vue n'est plus recréée à chaque liste (cf. absence de `.id` côté TaskListView) : on
    // remet donc à la main l'état transitoire propre à une liste, sinon la sélection, l'édition
    // ou un brouillon (le bloc « top » partage sa clé entre listes) déborderaient sur la suivante.
    .onChange(of: list.persistentModelID) {
      drafts = [:]
      focus.dismiss()
      notesFocused = false
      focusedDraft = nil
      archivesExpanded = false
      // Le panneau de date visait la liste QUITTÉE : laissé ouvert, il daterait la suivante.
      pickingListDate = false
    }
    // Minuit : ce qui a été coché hier quitte le flux (mode « jusqu'au lendemain »). Le seul moment
    // où `isArchived` change sans qu'on ait rien touché — et l'app peut très bien être restée
    // ouverte. `onReceive` se démonte tout seul avec la vue ; `receive(on:)` parce que rien ne
    // garantit le fil de cette notification-là, et qu'un `@State` écrit ailleurs qu'en principal
    // est un plantage à retardement.
    .onReceive(
      NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)
    ) { _ in
      withAnimation(taskInsert) { tick = Date() }
    }
    // Création de liste (sidebar) : on passe le TITRE de la page en édition. `.task(id:)` et pas
    // `.onChange` — à la 1re création, cette page vient d'être montée, un `.onChange` ne verrait pas
    // la valeur déjà posée. Le titre partage `focusedDraft` avec les champs « Nouvelle tâche », si
    // bien que la validation (Entrée, cf. son `onSubmit`) enchaîne sur la 1re tâche sans quitter la
    // vue — plus de course avec la key-view chain d'AppKit.
    .task(id: pendingTitleFocus) {
      guard pendingTitleFocus == list.persistentModelID else { return }
      pendingTitleFocus = nil
      focusedDraft = Self.titleFocusKey
    }
  }

  /// L'en-tête actuellement sélectionnée (et non en cours d'édition), ou nil.
  private var selectedHeader: TaskItem? {
    guard let id = focus.selected else { return nil }
    return list.tasks.first { $0.persistentModelID == id && $0.isHeader }
  }

  /// Bloc contenant la sélection courante (tâche ou en-tête), ou nil hors sélection. Cible du
  /// « + » de la toolbar : insérer dans le bloc qu'on regarde, pas systématiquement le dernier.
  private var selectedBlockID: String? {
    guard let id = focus.selected else { return nil }
    return blocks.first { block in
      block.header?.persistentModelID == id || block.tasks.contains { $0.persistentModelID == id }
    }?.id
  }

  /// Tâches rattachées à une en-tête = celles de son bloc (l'en-tête exclue).
  private func attachedTasks(of header: TaskItem) -> [TaskItem] {
    blocks.first { $0.header?.persistentModelID == header.persistentModelID }?.tasks ?? []
  }

  /// ⌫ sur l'en-tête sélectionnée : suppression directe si elle est vide, sinon on demande
  /// confirmation via l'alerte.
  private func requestDeleteSelectedHeader() {
    guard let header = selectedHeader else { return }
    if attachedTasks(of: header).isEmpty {
      delete(header)
    } else {
      headerDeletionCandidate = header
    }
  }

  /// ⌫ sur une ligne : délègue à la confirmation d'en-tête si elle en est une, sinon supprime la
  /// tâche directement (pas de tâches rattachées à protéger, contrairement à l'en-tête).
  ///
  /// Prend sa cible en paramètre plutôt que de la chercher : c'est le socle commun
  /// (`TaskPageBase`) qui la désigne, à partir de l'ordre AFFICHÉ de la page.
  private func requestDelete(_ task: TaskItem) {
    guard task.isHeader else {
      delete(task)
      return
    }
    if attachedTasks(of: task).isEmpty { delete(task) } else { headerDeletionCandidate = task }
  }

  /// Le champ n'apparaît que sur un bloc vide — sur un bloc rempli, ce n'était qu'une ligne fixe à
  /// enjamber au glissement. « Ou focalisé » garde la saisie enchaînée : Entrée remplit le bloc, le
  /// champ doit survivre.
  ///
  /// Lu par le `body` ET par `physicalRows` : une ligne physique de plus d'un côté que de l'autre
  /// décale tous les trous d'insertion.
  private func showsNewTaskField(_ block: TaskBlock) -> Bool {
    block.tasks.isEmpty || focusedDraft == block.id
  }

  /// Découpe les lignes en blocs : une en-tête et les tâches qui la suivent jusqu'à la prochaine.
  /// Les tâches AVANT toute en-tête forment un bloc sans en-tête ; une liste vide reste un bloc
  /// (avec son champ de création). `id` stable (id de l'en-tête, ou "top") pour l'identité SwiftUI,
  /// le focus et le brouillon de saisie de chaque bloc.
  /// Clé d'un bloc : celle de son en-tête, ou `"top"` pour le bloc sans en-tête. Point d'entrée
  /// UNIQUE (`blocks` et `blockKey(of:in:)` s'appuient dessus) : deux calculs séparés auraient pu
  /// diverger silencieusement.
  private func blockKey(_ header: TaskItem?) -> String {
    header.map { String(describing: $0.persistentModelID) } ?? "top"
  }

  /// Clé du bloc contenant `task` dans `ordered` : celle de la dernière en-tête qui la précède
  /// (ou `"top"`). Même règle que `blocks`, mais sans reconstruire tout le tableau — sert à
  /// `endDrag` à repérer les DEUX blocs dont la composition change lors d'un drag (cf.
  /// `fieldRefresh`), sans attendre que `blocks` (calculé après l'écriture des `sortIndex`)
  /// reflète déjà le nouvel état.
  private func blockKey(of task: TaskItem, in ordered: [TaskItem]) -> String {
    guard let i = ordered.firstIndex(where: { $0.persistentModelID == task.persistentModelID })
    else { return blockKey(nil) }
    return blockKey(ordered[..<i].last(where: \.isHeader))
  }

  // MARK: Archivage des tâches cochées

  private var retention: CompletedTaskRetention {
    CompletedTaskRetention(rawValue: retentionRaw) ?? .untilNextDay
  }

  /// Une tâche cochée quitte le flux de la liste — jamais la base. La règle est commune (cf.
  /// `CompletedTaskRetention.hasLeftTheFlow`) ; ce que la page ajoute, c'est `tick`, l'instant
  /// auquel elle l'évalue.
  private func isArchived(_ task: TaskItem) -> Bool {
    task.hasLeftTheFlow(retention, now: tick)
  }

  /// Les archivées de CETTE liste, la plus récemment cochée en tête — même tri que la vue
  /// « Archives » globale, qui les montre toutes listes confondues.
  private func archivedTasks(_ ordered: [TaskItem]) -> [TaskItem] {
    sortedByKey(
      ordered.filter(isArchived),
      key: { $0.completedAt ?? .distantPast },
      areInIncreasingOrder: >)
  }

  /// Cocher en mode « après 1,5 s » : programme le redessin qui fera sortir la ligne. Ailleurs, le
  /// seuil ne dépend pas de l'heure — rien à réveiller.
  private func scheduleArchiveRefresh() {
    guard retention == .timer else { return }
    Task {
      try? await Task.sleep(for: .seconds(CompletedTaskRetention.timerDelay))
      withAnimation(taskInsert) { tick = Date() }
    }
  }

  /// Section « Archivées », repliée par défaut, en bas de la page : ce que cette liste a déjà
  /// terminé, sans quitter la page ni aller dans la vue « Archives » globale. Absente tant que rien
  /// n'est archivé — une page neuve ne montre pas une section vide.
  @ViewBuilder private func archiveSection(_ ordered: [TaskItem]) -> some View {
    let archived = archivedTasks(ordered)
    let plural = archived.count > 1 ? "s" : ""
    if !archived.isEmpty {
      // `taskContentColumn` sur tout le bloc : ce dépliant est un repère de SECTION, comme une
      // en-tête ou le cadre de notes. Son divider et ses `ArchiveRow` n'ont pas de retrait à eux
      // (cf. `ArchiveRow`) et suivent donc le bloc.
      VStack(alignment: .leading, spacing: 0) {
        Divider().padding(.vertical, 10)

        Button {
          withAnimation(disclosureFlow) { archivesExpanded.toggle() }
        } label: {
          HStack(spacing: 6) {
            Text("\(archived.count) tâche\(plural) archivée\(plural)")
              .font(.app(.subheadline).weight(.semibold))
            Spacer(minLength: 0)
            // À droite du libellé : le chevron d'un dépliant est une cible, il ne bouge pas avec le
            // texte.
            Image(systemName: "chevron.right")
              .font(.app(10, weight: .semibold))
              .rotationEffect(.degrees(archivesExpanded ? 90 : 0))
          }
          .foregroundStyle(.secondary)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        // Même rendu QUE la page « Archives » (`ArchiveMonthSection`) : case, date, titre et son
        // rattachement, groupés par mois. Le contenu est identique, seul le périmètre change —
        // deux rendus auraient divergé au premier ajustement.
        if archivesExpanded {
          ForEach(ArchiveMonth.group(archived)) { month in
            ArchiveMonthSection(
              month: month,
              onToggle: { restoreFromArchive($0) },
              onDelete: { delete($0) }
            )
          }
          // Petit fondu à l'ouverture, EXPLICITE : ce bloc est un vrai retrait/insertion (contrairement
          // au contenu d'un `DisclosureGroup`, qui reste monté), donc `.transition` s'applique — mais
          // en toutes lettres, pas laissé au défaut implicite de SwiftUI. Cf. convention dans CLAUDE.md.
          .transition(.opacity)
        }
      }
      .padding(.leading, taskContentColumn)
      .transition(.opacity)
    }
  }

  /// Décocher depuis l'archive : la tâche revient dans le flux, à sa place — l'archivage ne l'avait
  /// jamais déplacée.
  private func restoreFromArchive(_ task: TaskItem) {
    withAnimation(taskInsert) {
      TaskCompletion.toggle(
        task, placement: .inPlace, in: modelContext, push: remindersService.pushCompletion)
    }
  }

  /// Hors du `body` (gestes, menus, clavier) : une lecture ponctuelle, la relation peut se relire.
  private var blocks: [TaskBlock] { blocks(of: list.orderedTasks) }

  private func blocks(of ordered: [TaskItem]) -> [TaskBlock] {
    var result: [TaskBlock] = []
    var header: TaskItem?
    var tasks: [TaskItem] = []
    // Les archivées sortent ICI : `blocks` est la seule source du flux affiché (lignes, drag,
    // champs de création), donc le seul endroit à filtrer.
    for item in ordered where !isArchived(item) {
      if item.isHeader {
        if header != nil || !tasks.isEmpty {
          result.append(TaskBlock(id: blockKey(header), header: header, tasks: tasks))
        }
        header = item
        tasks = []
      } else {
        tasks.append(item)
      }
    }
    result.append(TaskBlock(id: blockKey(header), header: header, tasks: tasks))
    return result
  }

  /// Le champ « Nouvelle tâche » d'un bloc, participant au glissement comme une ligne ordinaire.
  ///
  /// Il s'efface pendant un drag, mais reste MONTÉ : `rowFrames` est gelé à l'empoignade, le
  /// retirer effondrerait sa hauteur et fausserait le trou d'insertion. Il se décale par le MÊME
  /// modificateur qu'une tâche — aucun traitement séparé, donc rien ne saute au drop.
  private func draggableNewTaskRow(for block: TaskBlock) -> some View {
    newTaskRow(for: block)
      .measureTaskRow(key: .field(block.id))
      .taskRowDragLayer(
        reorder, key: .field(block.id), style: .field, airborne: false, lifts: false)
  }

  /// Enveloppe drag/drop d'une ligne (en-tête ou tâche), mutualisée entre les deux : mesure de la
  /// position de repos, décalage/soulevé pendant le drag, et le geste unique de la page.
  private func draggableRow(for task: TaskItem, moveTargets: MoveTargets) -> some View {
    row(for: task, moveTargets: moveTargets)
      // Carte éditée : marge basse pour ne pas coller la ligne suivante (ou « Nouvelle tâche »).
      // Pas pour une en-tête : elle n'a pas de carte de notes qui s'étend, la marge ne ferait
      // qu'ajouter un vide sous sa pilule.
      .padding(.bottom, focus.isEditing(task) && !task.isHeader ? 12 : 0)
      // Position de repos, SOUS le décalage (cf. `publishTaskDrag`).
      .measureTaskRow(task)
      // Soulevé, écartement, repli d'un bloc, ombre : la brique partagée. Le soulevé (1,03×) est
      // propre à cette page.
      .taskRowDragLayer(
        reorder, key: .task(task.persistentModelID), style: task.isHeader ? .header : .task,
        airborne: filing.isAirborne, lifts: true
      )
      // Rebond à la création (déclenché par le withAnimation de `createTask`), et au retour d'un
      // ⌘Z (par celui du socle).
      .taskRowInsertion()
      // Le geste unique des pages de tâches : sélection au mouseDown, édition au clic sur une ligne
      // déjà sélectionnée, glissement au-delà du seuil.
      .rowPressGesture(
        isSelected: focus.isSelected(task),
        isEditing: focus.isEditing(task),
        onSelect: { select(task) },
        onEdit: { beginEditing(task) },
        onDrag: { translation, start in drag(task, by: translation, grabbedAt: start) },
        onDrop: dropDraggedTask)
  }

  /// En-tête de section ou tâche : deux rendus distincts, même enveloppe drag/drop (posée par
  /// l'appelant). L'en-tête a désormais, comme la tâche, un état repos (titre en lecture) et un état
  /// édition (double-clic), pilotés par `focus`.
  @ViewBuilder
  private func row(for task: TaskItem, moveTargets: MoveTargets) -> some View {
    if task.isHeader {
      HeaderRow(
        task: task,
        isSelected: focus.isSelected(task),
        isEditing: focus.isEditing(task),
        reorder: reorder,
        moveTargets: moveTargets.lists,
        onEndEditing: { endEditingHeader(task) },
        onMove: { moveHeader(task, to: $0) },
        onCopy: { copyHeaderToClipboard(task) },
        onDuplicate: { duplicateHeader(task) },
        onDelete: { delete(task) }
      )
    } else {
      TaskRow(
        task: task,
        isSelected: focus.isSelected(task),
        isEditing: focus.isEditing(task),
        moveTargets: moveTargets,
        onBeginEditing: { beginEditing(task) },
        onEndEditing: { endEditing(task) },
        onMove: { move(task, to: $0) },
        onDuplicate: { duplicate(task) },
        onDelete: { delete(task) },
        onCompletionChanged: scheduleArchiveRefresh,
        collapsedForDrag: dragCollapse.isCollapsed(task)
      )
      // Sans ses fermetures : cf. `TaskRow: Equatable`.
      .equatable()
    }
  }

  // MARK: États d'une tâche

  /// Sélectionne, avec le fondu de surbrillance. Le fondu N'ÉTAIT PAS le problème de latence : il
  /// démarre désormais dès le mouseDOWN (cf. `selectGesture` dans TaskRow), pas au relâchement — la
  /// surbrillance réagit donc au contact, comme une sélection native, tout en gardant son fondu.
  private func select(_ task: TaskItem) {
    withAnimation(taskSelectFade) {
      focus.select(task)
    }
    // Quitte tout focus texte en cours (« Nouvelle tâche », titre de page, notes) : sinon ce champ
    // reste le VRAI premier répondeur AppKit même une fois la tâche sélectionnée, et ⌫ lui est
    // alors livré (il "focus" au lieu de supprimer) plutôt qu'à la suppression de la sélection.
    // Même règle que le rattrapeur de clic sur le vide, plus haut : cliquer AILLEURS — ici sur une
    // tâche — doit toujours faire sortir d'un champ de saisie, peu importe lequel.
    focusedDraft = nil
    notesFocused = false
  }

  /// Double-clic : passe en édition.
  private func beginEditing(_ task: TaskItem) {
    withAnimation(taskFlow) {
      focus.edit(task)
    }
    // Cf. `select()` : au cas où la tâche était déjà sélectionnée AVANT ce clic (ce geste n'entre
    // alors jamais dans `select()`, cf. `dragGesture`), on quitte quand même tout focus texte
    // resté ouvert ailleurs.
    focusedDraft = nil
    notesFocused = false
  }

  /// Cf. `RightClickObserver` : retrouve, par géométrie, la tâche sous le clic droit (jamais une
  /// en-tête) et la sélectionne — le clic droit sélectionne, il n'ouvre pas l'édition.
  private func selectAtRightClick(_ point: CGPoint) {
    guard
      let task = blocks.flatMap(\.tasks).first(where: {
        reorder.frames[.task($0.persistentModelID)]?.contains(point) == true
      })
    else { return }
    select(task)
  }

  /// Fin d'édition (Entrée / Échap / clic à l'extérieur) : repasse en état « normal ».
  private func endEditing(_ task: TaskItem) {
    guard focus.isEditing(task) else { return }
    applyQuickEntry(to: task)
    withAnimation(taskFlow) { focus.endEditing(task) }
  }

  /// Applique la saisie rapide (`@demain`, `#Courses`) au titre d'une tâche qu'on vient d'éditer.
  /// Le champ « Nouvelle tâche » n'est PAS le seul chemin de création — ⌘N, le clic droit et le
  /// double-clic écrivent directement dans le titre de la ligne : les jetons doivent y être
  /// reconnus aussi, sinon « @today » reste dans le texte selon la façon dont la tâche a été créée.
  private func applyQuickEntry(to task: TaskItem) {
    guard !task.isHeader else { return }
    let entry = QuickEntry(parsing: task.title, names: quickEntryNames)
    // Titre vide après retrait des jetons : la ligne ne dirait plus rien, on n'y touche pas.
    guard !entry.title.isEmpty, entry.when != nil || entry.target != nil else { return }
    task.title = entry.title
    if let when = entry.when { task.when = when }
    if let destination = entry.target.flatMap(resolveQuickEntryTarget) {
      if case .list(let target) = destination,
        target.persistentModelID == task.list?.persistentModelID
      {
        // Déjà là : rien à ranger.
      } else {
        // La tâche quitte la page affichée : purge sélection/édition qui pointeraient dessus
        // (même précaution que `moveHeader`).
        focus.forget(task)
        move(task, to: destination)
      }
    }
    modelContext.saveWhenSettled()
  }

  /// Entrée sur le titre d'une en-tête : ferme son édition ET enchaîne sur le champ « Nouvelle
  /// tâche » de SON bloc — même logique que le titre de la liste (cf. `header`, plus bas), pour
  /// écrire directement la 1re tâche de la section qu'on vient de nommer. Une section déjà remplie n'a
  /// plus de champ : Entrée y referme, sans rien viser.
  private func endEditingHeader(_ header: TaskItem) {
    endEditing(header)
    let block = blocks.first { $0.header?.persistentModelID == header.persistentModelID }
    focusedDraft = block.map(showsNewTaskField) == true ? block?.id : nil
  }

  /// Ferme l'édition en cours, quelle que soit la tâche (Échap au niveau fenêtre, clic dehors).
  private func dismissEditing() {
    if let editing = list.tasks.first(where: { $0.persistentModelID == focus.editing }) {
      applyQuickEntry(to: editing)
    }
    withAnimation(taskFlow) {
      focus.dismiss()
    }
  }

  /// Cf. `LeftClickOutsideObserver` : `point` (repère `taskPageSpace`) hors de toute ligne (tâche
  /// OU en-tête) → referme édition/sélection et retire le focus des notes / du champ « Nouvelle
  /// tâche » resté ouvert. Un clic SUR une ligne ne fait rien ici : son propre geste (sélection,
  /// édition) s'en charge déjà.
  private func dismissSelectionIfOutside(_ point: CGPoint) {
    // Rien d'ouvert : on ne touche à RIEN. Ce moniteur voit TOUS les mouseDown de la fenêtre
    // (sidebar, barre du bas, bouton Réglages compris). Sans cette garde il rejouait, à chaque
    // appui, une transaction animée (`dismissEditing`) et deux résignations de focus — donc une
    // résignation de premier répondeur AppKit ENTRE le mouseDown et le mouseUp du contrôle visé.
    // Le contrôle perdait le suivi de son appui : son action ne partait pas, et il fallait
    // cliquer une seconde fois (là où l'état, déjà vide, ne provoquait plus rien).
    guard !focus.isIdle || focusedDraft != nil || notesFocused
    else { return }
    let insideRow = blocks.contains { block in
      if let header = block.header,
        reorder.frames[.task(header.persistentModelID)]?.contains(point) == true
      {
        return true
      }
      return block.tasks.contains {
        reorder.frames[.task($0.persistentModelID)]?.contains(point) == true
      }
    }
    guard !insideRow else { return }
    dismissEditing()
    notesFocused = false
    focusedDraft = nil
  }

  // MARK: Réordonnancement
  //
  // Réordonnancement « physique » : on ne prend PAS d'instantané (`.onDrag`/`NSItemProvider`, qui
  // masque la ligne et en fait voler une copie bitmap — d'où la disparition/réapparition au drop).
  // Ici la vraie ligne est décalée sous le curseur (`.offset`) tandis que les voisines s'écartent
  // pour ouvrir le trou. Au relâchement, l'ordre est écrit et les décalages retombent à 0 : la
  // ligne est déjà à sa place, rien ne saute. Une seule et même vue, du début à la fin.
  //
  // Sur macOS, un cliquer-glisser dans une ScrollView NE la fait PAS défiler (le défilement passe
  // par la molette/trackpad) : un `DragGesture` sur la ligne n'entre donc pas en conflit avec le
  // scroll, contrairement à iOS. C'est ce qui rend le geste natif inutile ici.

  /// Clé de focus réservée au TextField du titre de la liste (header). Il partage le `@FocusState`
  /// `focusedDraft` des champs « Nouvelle tâche » pour que SwiftUI arbitre le premier répondeur de
  /// façon déterministe : sinon, le titre pris comme répondeur par AppKit reste hors du contrôle de
  /// SwiftUI et un `focusedDraft = <bloc>` ne le déloge pas. Préfixe non imprimable → jamais un `id`.
  private static let titleFocusKey = "\u{1}listTitle"

  /// Séquence physique complète, dans l'ordre d'affichage : chaque bloc = son en-tête (s'il y en a
  /// une), ses tâches, puis son champ « Nouvelle tâche ». Un champ n'est jamais un cas à part, juste
  /// une ligne non déplaçable de plus — c'est ce qui lui donne une continuité exacte au lâcher
  /// (cf. `TaskPageReorder.rowLayout`).
  private func physicalRows(of blocks: [TaskBlock]) -> [TaskRowKey] {
    var rows: [TaskRowKey] = []
    for block in blocks {
      if let header = block.header { rows.append(.task(header.persistentModelID)) }
      for task in block.tasks { rows.append(.task(task.persistentModelID)) }
      if showsNewTaskField(block) { rows.append(.field(block.id)) }
    }
    return rows
  }

  /// Lignes qu'emporte le geste si on empoigne `task` : son bloc entier (lignes AFFICHÉES) pour une
  /// en-tête, sinon elle seule. Aussi ce que déplacent, copient et dupliquent les actions d'en-tête.
  private func dragGroup(for task: TaskItem) -> [TaskItem] {
    guard task.isHeader else { return [task] }
    return blocks.first { $0.header?.persistentModelID == task.persistentModelID }?.items ?? [task]
  }

  /// Une image du glissement. L'empoignade (premier appel) arme le moteur avec tout ce qui ne bouge
  /// pas d'un geste — séquences, visée d'un bloc, trou d'une en-tête — sous `taskLift` : soulevé,
  /// repli et effacement des champs partent ensemble. Les images suivantes ne font que suivre.
  private func drag(_ task: TaskItem, by translation: CGSize, grabbedAt start: CGPoint) {
    // Replier AVANT d'armer, et renoncer à cette image : cf. `TaskDragCollapse`. Testé AVANT de
    // muter : réécrire le `@State` à chaque image invaliderait la page.
    if dragCollapse.shouldCollapse(task, translation: translation) {
      _ = dragCollapse.collapseIfNeeded(task, translation: translation)
      return
    }
    if !reorder.isDragging {
      let blocks = self.blocks
      let group = dragGroup(for: task)
      // TOUTES les tâches, archivées comprises (sans cadre, donc sans centre) : l'ordre écrit au
      // lâcher doit les garder à leur rang.
      let ordered = list.orderedTasks
      var targeting: TaskPageReorder.BlockTargeting?
      var hole = TaskPageReorder.HoleInset()
      if task.isHeader,
        let index = blocks.firstIndex(where: {
          $0.header?.persistentModelID == task.persistentModelID
        })
      {
        let carried = Set(group.map(\.persistentModelID))
        targeting = .make(
          blocks: blocks.map { $0.items.map(\.persistentModelID) }, dragged: index,
          others: ordered.map(\.persistentModelID).filter { !carried.contains($0) },
          frames: reorder.frames,
          fieldHeight: reorder.frames[.field(blocks[index].id)]?.height ?? 0)
        hole = .init(top: HeaderRow.topInset, bottom: HeaderRow.bottomInset)
      }
      withAnimation(taskLift) {
        reorder.begin(
          group, in: ordered, physical: physicalRows(of: blocks), blocks: targeting, hole: hole,
          grabbedAt: start)
      }
    }
    reorder.drag(translation)
    // Cadre de repos gelé dès l'empoignade : posé une fois, il vaut pour tout le geste.
    filing.arm(grabbedAt: start, restingFrame: reorder.frames[.task(task.persistentModelID)])
  }

  /// Relâchement : la mécanique (plan lu avant de désarmer, une seule transaction sur `taskDrop`)
  /// est dans `dropTaskDrag` ; ici, seulement ce que cette page écrit — le rang.
  private func dropDraggedTask() {
    guard reorder.draggedTask != nil else { return reopenAfterDrag($dragCollapse) }
    dropTaskDrag(
      reorder, onto: filing, lists: allLists, in: modelContext, collapse: $dragCollapse
    ) { ordered in
      TodoList.renumber(ordered)
      modelContext.saveWhenSettled()
    }
  }

  /// Rangée de création à la fin d'un bloc. Entrée crée la tâche dans CE bloc et garde le focus :
  /// saisir plusieurs tâches d'affilée est le cas courant.
  private func newTaskRow(for block: TaskBlock) -> some View {
    HStack(spacing: 10) {
      // Même carré arrondi que TaskCheckbox, avec un + à l'intérieur, pour que la rangée de
      // création s'aligne visuellement sur les cases des tâches.
      RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        .strokeBorder(Color(nsColor: .tertiaryLabelColor), lineWidth: 1)
        .overlay {
          Image(systemName: "plus")
            .font(.app(9, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .frame(width: 16, height: 16)
      // Jetons déjà validés (par un espace) : ils quittent le texte et deviennent des pastilles,
      // exactement celles qu'affichera la tâche une fois créée (cf. `dateTag`). Clic = retrait.
      if let tokens = draftTokens[block.id] {
        if let when = tokens.when {
          // Jour et heure dans UNE pastille, comme sur la ligne au repos : deux pastilles
          // demanderaient une règle de plus à comprendre pour retirer six caractères à retaper.
          TokenPill(text: TokenPill.schedule(when, minutes: tokens.minutes))
            .onTapGesture {
              draftTokens[block.id]?.when = nil
              draftTokens[block.id]?.minutes = nil
            }
            .help("Retirer la date")
        }
        if let target = tokens.target {
          TokenPill(text: target)
            .onTapGesture { draftTokens[block.id]?.target = nil }
            .help("Retirer la destination")
        }
      }
      TextField(
        "Nouvelle tâche…",
        text: Binding(get: { drafts[block.id] ?? "" }, set: { drafts[block.id] = $0 }),
        axis: .vertical
      )
      .textFieldStyle(.plain)
      // Sans ça le champ retombe sur le `body` natif (13 pt) là où un titre de tâche est mis à
      // l'échelle par `Typo` (14 pt) : la rangée de création se lisait plus petite que ses voisines.
      .font(.app(.body))
      .focused($focusedDraft, equals: block.id)
      .onSubmit { createTask(in: block) }
      // Raccourci texte : « ajd » + Tab devient « @today », que l'`onChange` ci-dessous change
      // aussitôt en pastille. Sans déclencheur reconnu, Tab reste le Tab du système (champ
      // suivant) — on n'avale pas une touche de navigation pour rien.
      .onKeyPress(.tab) {
        guard let resolved = QuickEntry.resolving(drafts[block.id] ?? "", shortcuts: shortcuts)
        else { return .ignored }
        // Une commande d'app change de page : `createTask` la reconnaît par le même chemin
        // qu'Entrée, et emmène d'abord la tâche commencée dans sa liste — sinon elle
        // disparaîtrait avec la vue qu'on quitte.
        if resolved.command == nil {
          drafts[block.id] = resolved.text
        } else {
          createTask(in: block, refocus: false)
        }
        return .handled
      }
      // Le retrait du jeton se fait ICI et pas dans le `set:` du Binding : réécrire la valeur
      // depuis le setter ne repousse rien vers le field editor AppKit en cours d'édition (la
      // pastille apparaissait, mais « @today » restait affiché). Un `onChange` referme le cycle
      // par un vrai changement d'état, que SwiftUI, lui, redescend dans le champ.
      .onChange(of: drafts[block.id] ?? "") { _, new in
        let cleaned = consumeTokens(in: block, text: new)
        if cleaned != new { drafts[block.id] = cleaned }
      }
      // Clic à l'extérieur (le focus quitte CE champ) avec du texte déjà tapé : la tâche se crée
      // aussi, pas seulement sur Entrée. Sans `refocus`, sinon on volerait le focus au clic qui
      // vient justement de partir ailleurs (autre champ, autre ligne).
      .onChange(of: focusedDraft) { old, new in
        guard old == block.id, new != block.id else { return }
        createTask(in: block, refocus: false)
      }
    }
    // Mêmes paddings qu'une TaskRow au repos (vertical 6, `rowInset` horizontal) : la rangée de
    // création garde exactement le rythme des tâches, sans détachement visuel.
    .padding(.vertical, 6)
    .padding(.horizontal, rowInset)
    // Même décalage que `TaskRow` : ce ＋ tient la place d'une case, il suit donc `taskRowColumn`.
    .padding(.leading, taskContentColumn)
    .contentShape(Rectangle())
    .onTapGesture { focusedDraft = block.id }
  }

  /// `refocus` : garde le focus sur CE champ pour enchaîner la saisie (Entrée). `false` quand la
  /// création est déclenchée par une PERTE de focus (clic à l'extérieur, cf. `newTaskRow`) —
  /// reposer le focus ferait la course avec l'endroit où l'utilisateur vient justement de cliquer.
  private func createTask(in block: TaskBlock, refocus: Bool = true) {
    let tokens = draftTokens[block.id]
    // Le raccourci texte resté en fin de champ est validé ici aussi, pas seulement par ⇥ : sans ça
    // « ajd ↩ » créerait une tâche nommée « ajd ». La commande d'app, elle, part en `defer` — après
    // que la tâche commencée soit posée dans SA liste, avant de quitter la page.
    let resolved = QuickEntry.resolving(drafts[block.id] ?? "", shortcuts: shortcuts)
    defer { resolved?.command?.run() }
    // Un jeton peut aussi être encore dans le texte (Entrée sans espace final) : le parseur repasse.
    let entry = QuickEntry(
      parsing: resolved?.text ?? drafts[block.id] ?? "", names: quickEntryNames)
    draftTokens[block.id] = nil
    guard !entry.title.isEmpty else {
      drafts[block.id] = ""
      if refocus { focusedDraft = nil }
      return
    }
    let target = (entry.target ?? tokens?.target).flatMap(resolveQuickEntryTarget)
    // `#Projet` : la tâche part dans l'Inbox, rattachée au projet (cf. `TaskItem.inboxProject`).
    var attached: Project?
    let destination: TodoList
    switch target {
    case .list(let found): destination = found
    case .project(let project):
      attached = project
      destination = modelContext.inboxList ?? list
    case nil: destination = list
    }
    // Le jeton encore dans le texte l'emporte sur la pastille déjà posée, comme pour la date. Une
    // heure sans jour se complète par aujourd'hui (cf. `QuickEntry.day`).
    let minutes = entry.minutes ?? tokens?.minutes
    let when = QuickEntry.day(entry.when ?? tokens?.when, minutes: minutes)

    if destination.persistentModelID != list.persistentModelID {
      // Autre liste : on la range à la fin de ce qui reste à faire, avant les cochées — pas de
      // bloc courant là-bas, donc sur toute la liste. Calculée AVANT la création : `task.list`
      // rattacherait sinon la neuve à `destination.tasks` avant qu'on ait lu son ancre.
      let anchor = TodoList.appendAnchor(among: destination.orderedTasks)?.sortIndex ?? -1
      let rank = TodoList.makeRoom(after: anchor, in: destination.tasks)
      let task = TaskItem(
        title: entry.title, when: when, whenMinutes: minutes, list: destination)
      task.sortIndex = rank
      if destination.isInbox { task.inboxProject = attached }
      modelContext.insertAndSave(task)
    } else {
      // Insère à la fin des tâches non cochées du bloc — avant ses cochées, avant le bloc suivant.
      // La place se fait AVANT de créer la tâche : `list:` la rattache aussitôt à `list.tasks`,
      // elle serait sinon comptée et renumérotée avec les autres.
      let anchor =
        TodoList.appendAnchor(among: block.tasks)?.sortIndex ?? block.header?.sortIndex ?? -1
      withAnimation(taskInsert) {
        let rank = TodoList.makeRoom(after: anchor, in: list.tasks)
        let task = TaskItem(
          title: entry.title, when: when, whenMinutes: minutes, list: destination)
        task.sortIndex = rank
        if destination.isInbox { task.inboxProject = attached }
        modelContext.insertAndSave(task)
      }
    }
    drafts[block.id] = ""
    if refocus { focusedDraft = block.id }
  }

  /// Sort du texte les jetons validés par un espace et les range en pastilles (cf.
  /// `QuickEntry.consuming`) ; renvoie le texte à réafficher.
  private func consumeTokens(in block: TaskBlock, text: String) -> String {
    guard let (remaining, entry) = QuickEntry.consuming(text, names: quickEntryNames) else {
      return text
    }
    var tokens = draftTokens[block.id] ?? DraftTokens()
    if let when = entry.when { tokens.when = when }
    if let minutes = entry.minutes { tokens.minutes = minutes }
    if let target = entry.target { tokens.target = target }
    // Une heure seule vise aujourd'hui : sans jour, la pastille n'aurait rien à afficher.
    tokens.when = QuickEntry.day(tokens.when, minutes: tokens.minutes)
    draftTokens[block.id] = tokens
    return remaining
  }

  private var shortcuts: [TextShortcut] { TextShortcut.decode(shortcutData) }

  /// Destinations reconnues après `#`, listes d'abord. `#projet` rattache la tâche au projet SANS
  /// liste : elle part dans l'Inbox (cf. `TaskItem.inboxProject`).
  private var quickEntryNames: [String] {
    allLists.map(\.title) + allProjects.map(\.title)
  }

  private func resolveQuickEntryTarget(_ name: String) -> TaskDestination? {
    if let list = allLists.first(where: { $0.title == name }) { return .list(list) }
    return allProjects.first { $0.title == name }.map { .project($0) }
  }

  // MARK: En-tête de liste

  /// La liste Inbox (« Tâches ») a un bandeau fixe, comme les autres pages intelligentes
  /// (`TodayPageView`) — pas de titre éditable, pas de menu ni de notes, comme le « À classer »
  /// de Things : elle n'a pas ces réglages.
  @ViewBuilder private func pageHeader(progress: Double) -> some View {
    if list.isInbox {
      inboxHeader
    } else {
      header(progress: progress)
    }
  }

  private var inboxHeader: some View {
    // Même construction que les bandeaux d'« Aujourd'hui » et « Archives » : les trois pages à
    // titre fixe doivent se lire comme une seule (cf. `PageHeaderIcon` pour le cadrage).
    HStack(spacing: 10) {
      PageHeaderIcon(systemImage: SmartList.all.systemImage, tint: SmartList.all.color)
      Text(SmartList.all.label)
        .font(.app(.title).bold())
      Spacer(minLength: 0)
    }
    // Colonne des repères de section, comme les bandeaux d'« Aujourd'hui » et « Archives » — les
    // lignes, elles, décrochent d'un `rowInset` de plus (cf. `taskRowColumn`).
    .padding(.leading, taskContentColumn)
  }

  private func header(progress: Double) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        ProgressRing(progress: progress, size: 26, lineWidth: 3, showsFill: true)
          .tint(list.project?.color?.color)
        TextField("Nom de la liste", text: $list.title.changesOnly)
          .textFieldStyle(.plain)
          .font(.app(.title).bold())
          .fixedSize(horizontal: false, vertical: true)
          .focused($focusedDraft, equals: Self.titleFocusKey)
          // Même enchaînement que `pendingTaskFocus` (venant de la sidebar) : titre validé sur une
          // page sans tâche, Entrée enchaîne directement sur le champ « Nouvelle tâche ».
          .onSubmit {
            guard list.countableTasks.isEmpty else { return }
            focusedDraft = blocks.first?.id
          }
        // Le menu ••• n'apparaît qu'au survol du titre (comme Things).
        HoverRevealed(flag: headerHover) { listMenu }
        Spacer(minLength: 0)
      }
      // L'anneau est du contenu : il se cale sur `taskContentColumn`, comme l'icône des bandeaux
      // d'« Aujourd'hui » et « Tâches ». `notesBox` se cale sur la MÊME colonne par son propre bord
      // (cf. son commentaire) — les deux tombent d'aplomb sans rien partager de plus.
      .padding(.leading, taskContentColumn)

      notesBox
    }
    // Aucun retrait sur le VStack : les fonds (notesBox) partent du bord de section, à l'aplomb
    // des bandeaux d'en-tête et des pilules de ligne (cf. `pageHeader` en tête de la pile).
    // contentShape pour que le survol couvre toute la bande, pas seulement le texte.
    .contentShape(Rectangle())
    .onHover { headerHover.isOn = $0 }
  }

  private var listMenu: some View {
    Menu {
      Button("Terminer la liste") { completeAllTasks() }
      Button("Définir une date…") { withAnimation(pagePanelFade) { pickingListDate = true } }
      Menu("Définir une priorité") {
        ForEach(Priority.allCases) { priority in
          Button {
            list.priority = priority
          } label: {
            Label(priority.label, systemImage: priority.systemImage)
          }
        }
      }
      Button("Dupliquer") { duplicateList() }
      Divider()
      Button("Supprimer", role: .destructive) { deleteList() }
    } label: {
      Image(systemName: "ellipsis")
        .font(.app(16, weight: .semibold))
        .foregroundStyle(.secondary)
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    // Révélé DANS la fenêtre, sous le ••• et calé sur son bord droit (le titre, glouton, le pousse
    // au bord de la page), et plus en popover : un popover présenté depuis un item
    // de menu est la famille des plantages d'août 2026 (`PIEGES.md` § Fenêtres, `PagePanel`).
    .pagePanel(id: "listDate.\(list.uuid)", isPresented: $pickingListDate, alignment: .trailing) {
      VStack(spacing: 10) {
        // La MÊME grille que le panneau « Quand » : deux calendriers de deux allures pour le même
        // geste, c'était le défaut d'avant.
        CalendarGrid(selection: list.scheduledWhen) { day in
          list.scheduledWhen = day
          closeListDate()
        }

        if list.scheduledWhen != nil {
          Divider()
          Button("Retirer la date") {
            list.scheduledWhen = nil
            closeListDate()
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
        }
      }
      .padding(12)
    }
  }

  private func closeListDate() {
    withAnimation(pagePanelFade) { pickingListDate = false }
  }

  /// Notes de la liste : même encadré que celui du projet (cf. `NotesBox`, partagé pour un design
  /// identique). Entrée y ferme le focus au lieu d'insérer une ligne : sur une page sans tâche,
  /// elle enchaîne plutôt sur le champ « Nouvelle tâche » — sinon elle referme simplement, comme
  /// pour le projet. Un retour à la ligne reste possible via Maj+Entrée.
  private var notesBox: some View {
    NotesBox(
      notes: $list.notes.changesOnly,
      font: .app(),
      textColor: .labelColor,
      focused: $notesFocused
    ) {
      if list.countableTasks.isEmpty {
        focusedDraft = blocks.first?.id
      } else {
        notesFocused = false
      }
    }
  }

  // MARK: Barre d'outils du bas

  private var bottomBar: some View {
    BottomToolbar(
      onNewTask: { focusNewTaskField() },
      onInsertHeader: { insertHeader() },
      onSearch: { searchPresented = true }
    )
  }

  /// Cible le bloc de la sélection courante (pas systématiquement le dernier) ; la sélection est
  /// ensuite retirée pour que la surbrillance de sélection ne reste pas affichée pendant qu'on tape
  /// dans « Nouvelle tâche » — sinon les deux se lisent comme un focus ambigu. Utilisé par le
  /// bouton « + » de la barre d'outils (saisie rapide, sans ouvrir la carte d'édition complète).
  ///
  /// Sans champ à focaliser (bloc non vide, cf. `showsNewTaskField`), le ⊕ retombe sur ⌘N plutôt que
  /// de rester muet.
  private func focusNewTaskField() {
    let target = blocks.first { $0.id == selectedBlockID } ?? blocks.last
    guard let target, showsNewTaskField(target) else {
      createTaskInEditMode()
      return
    }
    withAnimation(taskSelectFade) { focus.deselect() }
    focusedDraft = target.id
  }

  /// ⌘N : crée une tâche VIDE directement dans le bloc de la sélection courante (ou le dernier) et
  /// ouvre sa carte d'édition complète — même geste qu'`insertHeader` pour une en-tête, plutôt que
  /// de se contenter de focaliser le champ « Nouvelle tâche » (cf. `focusNewTaskField`).
  private func createTaskInEditMode() {
    guard let block = blocks.first(where: { $0.id == selectedBlockID }) ?? blocks.last else {
      return
    }
    // ⌘N martelé enchaîne les lignes au lieu de rouvrir la même carte (cf. `nameIfBlank`).
    keepEditedTaskIfBlank(focus, in: modelContext)
    // Juste SOUS la ligne visée — en-tête comprise : la neuve se pose là où l'œil est déjà. Sans
    // sélection, la fin du bloc, avant les cochées.
    let aimed = ([block.header].compactMap { $0 } + block.tasks).first { focus.isSelected($0) }
    let anchor =
      aimed?.sortIndex ?? TodoList.appendAnchor(among: block.tasks)?.sortIndex
      ?? block.header?.sortIndex ?? -1
    // La place AVANT la tâche, pour la même raison que dans `createTask`.
    let task = withAnimation(taskInsert) {
      let rank = TodoList.makeRoom(after: anchor, in: list.tasks)
      let task = TaskItem(title: "", list: list)
      task.sortIndex = rank
      modelContext.insertAndSave(task)
      return task
    }
    editOnNextTick(task.persistentModelID, focus: $focus)
  }

  // MARK: Actions de liste

  private func completeAllTasks() {
    TaskCompletion.set(
      list.countableTasks, completed: true, placement: .inPlace, in: modelContext,
      push: remindersService.pushCompletion)
    // Même sort qu'une case cochée à la main : sans ça, « Terminer la liste » laisserait tout
    // affiché jusqu'au prochain redessin en mode « après 1,5 s ».
    scheduleArchiveRefresh()
  }

  private func duplicateList() {
    let copy = list.duplicate(in: modelContext)
    try? modelContext.save()
    selection = .list(copy)
  }

  private func deleteList() {
    list.delete(
      from: $selection, in: modelContext, forget: remindersService.forgetAppleItems)
  }

  private func delete(_ task: TaskItem) {
    focus.forget(task)
    withAnimation(taskInsert) {
      _ = modelContext.deleteTasksAndSave([task], forget: remindersService.forgetAppleItems)
    }
  }

  /// Déplace une tâche vers une autre liste, en la posant à la fin de sa nouvelle liste.
  private func move(_ task: TaskItem, to target: TaskDestination) {
    // Comme les autres pages : la tâche quitte celle-ci, sélection/édition ne doivent plus la viser.
    focus.forget(task)
    task.file(to: target, in: modelContext)
    modelContext.saveWhenSettled()
  }

  /// Déplace une en-tête ET son bloc (les tâches rattachées) vers une autre liste, à la fin,
  /// dans le même ordre. Une en-tête déplacée seule laisserait ses tâches orphelines — le bloc
  /// voyage donc comme dans le drag de réordonnancement (cf. `dragGroup`).
  private func moveHeader(_ header: TaskItem, to target: TodoList) {
    let block = dragGroup(for: header)
    TodoList.move(block, to: target)
    // Le bloc quitte la liste affichée : purge sélection/édition qui pointeraient dedans.
    for item in block { focus.forget(item) }
    modelContext.saveWhenSettled()
  }

  private func duplicateHeader(_ header: TaskItem) {
    list.duplicate(block: dragGroup(for: header), in: modelContext)
    // Synchrone : des insertions, dont la vue va lire les identifiants (cf. `ModelContext+Edits`).
    try? modelContext.save()
  }

  /// Duplique une tâche juste sous l'originale (les suivantes glissent d'un cran).
  private func duplicate(_ task: TaskItem) {
    let rank = TodoList.makeRoom(after: task.sortIndex, in: list.tasks)
    let clone = task.copy(into: list)
    clone.sortIndex = rank  // écrase celui repris par `copy(into:)`
    modelContext.insertAndSave(clone)
  }

  /// Copie l'en-tête et ses tâches rattachées en texte brut dans le presse-papiers (titre de
  /// l'en-tête, puis chaque tâche en puce) — collable dans une note, un mail, etc. Même bloc que
  /// `dragGroup` (en-tête d'abord, puis ses tâches dans l'ordre).
  private func copyHeaderToClipboard(_ header: TaskItem) {
    let block = dragGroup(for: header)
    guard let first = block.first else { return }
    let lines = [first.title] + block.dropFirst().map { "- \($0.title)" }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
  }

  private func insertHeader() {
    let header = TaskItem(title: "", isHeader: true, list: list)
    header.headerColor = randomUnusedHeaderColor()
    withAnimation(taskInsert) {
      header.sortIndex = (list.tasks.map(\.sortIndex).max() ?? -1) + 1
      modelContext.insertAndSave(header)
    }
    // Une en-tête ne s'édite plus qu'au double-clic : une en-tête fraîchement créée serait donc
    // vide et en lecture. On ouvre son édition au tour de boucle suivant (la ligne existe alors,
    // `onChange(of: isEditing)` peut y poser le focus).
    editOnNextTick(header.persistentModelID, focus: $focus)
  }

  /// Une couleur pas déjà portée par une en-tête de CETTE liste, pour que les en-têtes se
  /// distinguent d'un coup d'œil par défaut. Palette épuisée (7 en-têtes déjà toutes teintées) :
  /// on retombe sur la palette complète — l'utilisateur reste libre de changer la couleur à la main.
  private func randomUnusedHeaderColor() -> PaletteColor {
    let used = Set(list.tasks.filter(\.isHeader).compactMap(\.headerColor))
    let available = PaletteColor.allCases.filter { !used.contains($0) }
    return (available.isEmpty ? PaletteColor.allCases : available).randomElement()!
  }
}

/// Un survol qui ne fait rejouer que ce qui le LIT. Voir `HoverRevealed`.
@MainActor @Observable
final class HoverFlag {
  var isOn = false
  init() {}
}

/// Montre son contenu tant que `flag` est allumé (opacité, pas retrait : le ••• est un menu AppKit
/// dont la place doit rester réservée, et une apparition changerait la largeur de la bande).
///
/// Ce corps est le SEUL lecteur de `flag.isOn` : le survol de l'en-tête n'invalide donc que lui, pas
/// la page d'une liste et ses rangées. `content` est évalué par la page, une fois par rendu de page.
private struct HoverRevealed<Content: View>: View {
  let flag: HoverFlag
  @ViewBuilder var content: Content

  var body: some View {
    content.opacity(flag.isOn ? 1 : 0)
  }
}

/// Notes de tâche/liste/projet : encadré au fond légèrement plus foncé que la page, gros rayon,
/// même retrait pour le placeholder et le texte tapé. Partagé par `ListPageView` et
/// `ProjectPageView` (auparavant deux visuels distincts : ce cadre est le SEUL, plus de raison de
/// diverger).
struct NotesBox: View {
  @Binding var notes: Data
  var font: NSFont
  var textColor: NSColor
  var focused: FocusState<Bool>.Binding
  /// Entrée SANS Maj : ferme le focus des notes plutôt que d'insérer un retour à la ligne — sinon
  /// une ligne vide traînante grandit le cadre d'une hauteur de ligne sans raison visible. Maj+Entrée
  /// garde le retour à la ligne natif. `onEnter` permet à l'appelant d'enchaîner sur autre chose
  /// (ex. le champ « Nouvelle tâche » d'une liste vide) au lieu du simple retrait de focus par défaut.
  var onEnter: (() -> Void)? = nil

  /// Retrait du texte dans l'encadré, porté par la vue texte elle-même (cf. `body`).
  private static let inset = NSSize(width: 10, height: 8)

  var body: some View {
    ZStack(alignment: .topLeading) {
      // Le retrait est INTÉRIEUR à la vue texte (cf. `RichTextEditor.insets`), pas posé autour
      // d'elle : sinon la marge du cadre n'est pas cliquable et l'encart, haut d'une seule ligne
      // quand il est vide, ne prend le focus que si on vise le texte. Le placeholder reprend donc
      // le même retrait à la main pour partir du même x et du même y que le texte tapé.
      if notes.isEmpty {
        Text("Notes")
          .font(.app(.body))
          .foregroundStyle(.tertiary)
          .padding(.horizontal, Self.inset.width)
          .padding(.vertical, Self.inset.height)
          .allowsHitTesting(false)
      }
      RichTextEditor(
        data: $notes, font: font, textColor: textColor,
        handleReturn: { shiftHeld in
          guard !shiftHeld else { return false }
          if let onEnter { onEnter() } else { focused.wrappedValue = false }
          return true
        },
        insets: Self.inset
      )
      .fixedSize(horizontal: false, vertical: true)
      .focused(focused)
    }
    .background(
      Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    // APRÈS le fond, donc c'est le CADRE qui se cale sur `taskContentColumn` (anneau, pilule
    // d'en-tête), pas le texte qu'il contient — un encart visible s'aligne par son bord. Son retrait
    // intérieur pose ensuite « Notes » sur `taskRowColumn`, là où tombent les cases.
    .padding(.leading, taskContentColumn)
    .padding(.top, 4)
    .padding(.bottom, 10)
  }
}

/// Position de repos de chaque ligne (par `persistentModelID`), collectée par préférence pendant le
/// layout et lue pour calculer où ouvrir le trou pendant un réordonnancement (cf. `dragState`).
/// Un bloc = une en-tête (optionnelle) et les tâches qui la suivent jusqu'à la prochaine en-tête.
/// Le bloc « top » (en-tête nil) réunit les tâches d'avant la première en-tête, ou toute la liste
/// s'il n'y a aucune en-tête.
private struct TaskBlock: Identifiable {
  let id: String
  let header: TaskItem?
  let tasks: [TaskItem]

  /// Les lignes du bloc dans l'ordre (en-tête d'abord si présente), pour le drag d'un bloc entier.
  var items: [TaskItem] { (header.map { [$0] } ?? []) + tasks }
}

@MainActor

/// Pastille d'un jeton : même gabarit pour le quand d'une ligne au repos (`dateTag`) et pour les
/// jetons en attente du champ « Nouvelle tâche » — ce qu'on voit en tapant est exactement ce que
/// la tâche portera.
///
/// `tint` change ce que la pastille DIT. Teintée, c'est un attribut posé sur une tâche qui
/// existe : elle prend la couleur de la page et se lit à distance, comme l'heure d'une ligne.
/// Grise (le défaut), c'est un jeton en cours de saisie — rien n'est encore enregistré, rien ne
/// doit encore attirer l'œil.
struct TokenPill: View {
  let text: String
  var tint: Color? = nil

  var body: some View {
    Text(text)
      // Chiffres tabulaires : une colonne d'heures alignée à droite danse d'une ligne à l'autre
      // dès que les glyphes n'ont pas la même chasse.
      .monospacedDigit()
      // 12 = la taille native de `.callout`, mise à l'échelle par `Font.app` comme partout.
      .font(.app(12, weight: tint == nil ? .regular : .medium))
      .foregroundStyle(
        tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(HierarchicalShapeStyle.secondary)
      )
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(tint?.opacity(0.15) ?? Color.primary.opacity(0.06), in: Capsule())
      .fixedSize()
  }

  /// « 31 juil. », « 31 juil. 14:30 » : le libellé d'un jour planifié et de son heure éventuelle.
  /// Écrit ici, en un seul endroit, parce que trois surfaces l'affichent — la ligne au repos, la
  /// capsule et le champ « Nouvelle tâche » — et qu'elles doivent se lire pareil.
  static func schedule(_ when: Date, minutes: Int?) -> String {
    let day = when.formatted(.dateTime.day().month(.abbreviated))
    guard let minutes else { return day }
    return day + " " + time(minutes)
  }

  /// L'heure seule, « 14:30 » — ce qu'affiche une page où le jour est implicite (« Aujourd'hui »).
  static func time(_ minutes: Int) -> String {
    String(format: "%02d:%02d", minutes / 60, minutes % 60)
  }
}

/// Jetons de saisie rapide validés dans un champ « Nouvelle tâche », en attente de la création.
struct DraftTokens {
  var when: Date?
  /// Heure planifiée, en minutes depuis minuit (cf. `TaskItem.whenMinutes`).
  var minutes: Int?
  var target: String?
}

/// Masque son contenu le temps d'un glissement, SANS le retirer de l'arbre. Le booléen se lit dans
/// le modificateur : lu dans le corps de la page, il l'abonnerait au moteur (cf. `TaskPageReorder`).
private struct HiddenWhileDragging: ViewModifier {
  let reorder: TaskPageReorder

  func body(content: Content) -> some View {
    content
      .opacity(reorder.isDragging ? 0 : 1)
      .allowsHitTesting(!reorder.isDragging)
  }
}
