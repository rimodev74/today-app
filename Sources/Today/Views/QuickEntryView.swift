import AppKit
import SwiftData
import SwiftUI

struct QuickEntryView: View {
  var channel: QuickEntryChannel
  /// Jeton posé d'entrée par le raccourci clavier qui a ouvert la capsule. Il passe par le même
  /// `consumeTokens` que la frappe : la pastille de date ou le chip apparaissent par le chemin
  /// habituel, la capsule ne montre jamais de « @today » à l'écran.
  var prefill: String = ""
  var onClose: () -> Void

  @Environment(\.modelContext) var modelContext
  @Environment(RemindersService.self) var remindersService
  @Query(sort: [SortDescriptor(\TodoList.sortIndex)]) var lists: [TodoList]
  @Query(sort: [SortDescriptor(\Project.sortIndex)]) var projects: [Project]
  /// Toutes les tâches, chargées À LA DEMANDE — pas par un `@Query`.
  ///
  /// Un `@Query` se matérialise pendant la construction de la vue, donc AVANT que la fenêtre
  /// paraisse : mesuré 7 ms pour les requêtes du panneau, et un fetch complet coûte 2,4 ms à 136
  /// tâches, 35 ms à 2 000. Or la capsule s'ouvre sur une barre VIDE, qui n'a besoin d'aucune
  /// tâche. On paie donc à la première frappe, où la frappe couvre le coût.
  ///
  /// Sans tri : `QuickPalette` pose le sien (l'ordre d'« Aujourd'hui » pour le coup d'œil, la
  /// pertinence pour une recherche), et un `SortDescriptor` de plus ne ferait que trier deux fois.
  @State var allTasks: [TaskItem] = []
  @State var allTasksLoaded = false
  /// Les anneaux des destinations, comptés UNE fois sur `allTasks` (cf. `SidebarCounts`). Stockés et
  /// pas recalculés au rendu : le bloc des destinations se rejoue à chaque survol, et reconstruire
  /// le décompte de toute la base à chacun était le coût quadratique du survol.
  @State var counts = SidebarCounts(tasks: [])

  @State var title = ""
  /// Sous-tâches en brouillon : de simples chaînes, pas des `Subtask`. Le modèle n'existera qu'à
  /// l'enregistrement — en créer avant obligerait à les rattacher à une `TaskItem` fantôme, puis à
  /// la nettoyer si le panneau se ferme sur Échap.
  @State var subtasks: [String] = []
  /// Destination CHOISIE à la main, par son identifiant SwiftData et pas par l'objet : le `Picker`
  /// exige un tag `Hashable` stable, et un `PersistentIdentifier` en est un même si le modèle est
  /// rechargé sous le panneau. Un jeton `#liste` dans le titre l'emporte au moment d'enregistrer.
  @State var targetID: PersistentIdentifier?
  @State var when: Date?
  /// L'heure, à CÔTÉ du jour et pas dedans — même partage que le modèle (cf. `TaskItem.whenMinutes`).
  @State var whenMinutes: Int?
  /// La fournée en attente : ⌘↩ y dépose la tâche en cours et rend le champ vide, ↩ enregistre tout
  /// et ferme. Vider trois idées d'affilée ne demande plus de rouvrir le panneau à chaque fois.
  @State var queued: [PendingTask] = []
  /// La ligne de la palette visée au clavier.
  ///
  /// En RECHERCHE elle est toujours posée sur une ligne (0 au départ) : c'est ce qui rend ↩
  /// prévisible — il fait ce que la ligne surlignée annonce, jamais autre chose. En seconde étape
  /// elle vaut `nil`, la barre redevient le lieu de l'action ; `↓` descend dans le contexte pour y
  /// cocher.
  ///
  /// Un index et pas un `TaskFocus` : la palette mêle des vues, des dossiers, des listes, des
  /// tâches et des commandes, là où `TaskFocus` ne connaît que des tâches et porte en plus une
  /// notion d'édition qui n'a pas de sens ici.
  @State var selection: Int? = 0
  /// Le temps où l'on en est. Voir `Step`.
  @State var step: Step = .search
  @State var expanded = false
  @State var picking = false
  /// Hauteur naturelle de la liste des destinations, mesurée en continu. Nécessaire parce que le
  /// bloc s'ouvre en animant sa hauteur : il faut une valeur cible, `nil` ne s'anime pas.
  @State var destinationHeight: CGFloat = 0
  /// Le contenu du bloc des destinations est-il monté ?
  ///
  /// Le BLOC, lui, l'est toujours — c'est ce qui donne la fusion progressive du verre (cf.
  /// `destinationPane`). Mais son contenu se reconstruisait donc à CHAQUE rendu de la capsule, et
  /// chaque rangée y lisait alors `list.progress()`, qui retraverse les tâches de sa liste. Mesuré :
  /// **19 ms sur les 28 que coûtait encore l'ouverture**, pour une liste que personne ne regarde.
  /// Les anneaux passent depuis par `SidebarCounts` (cf. `destinationList`) ; le montage tardif
  /// reste, il vaut pour tout ce que la liste construit.
  @State var showsDestinations = false
  /// Invalide un démontage en attente quand le bloc se rouvre pendant sa fermeture (même jeton que
  /// `TaskRow.editSession`).
  @State var destinationSession = 0
  @State var hovered: PersistentIdentifier?
  /// Sortie demandée. Il ferme la porte derrière lui : Échap martelé, un ⌘↩ qui arrive après le
  /// dernier ↩, et la capsule sortirait deux fois — ou enregistrerait deux tâches.
  @State var closing = false
  @AppStorage(TextShortcut.storageKey) var shortcutData = Data()
  @FocusState var focus: Field?
  @Namespace var morph

  var shortcuts: [TextShortcut] { TextShortcut.decode(shortcutData) }

  /// Les deux gestes que la capsule répète (cocher, valider une frappe) n'ont plus de ressort :
  /// sa traîne sub-pixel garde le fil principal occupé bien après ce qu'on voit (cf. `taskInsert`,
  /// `PIEGES.md` § Animations). Courbes de Bézier ajustées par moindres carrés sur le ressort
  /// qu'elles remplacent (écart quadratique moyen 2,5 % et 3,8 %), dépassement compris.
  ///
  /// La coche : ex-`.bouncy(duration: 0.3)`.
  static let checkFlow = Animation.timingCurve(0.563, 1.213, 0.291, 1.066, duration: 0.32)
  /// Le bouton d'envoi qui s'arme : ex-`.spring(response: 0.3, dampingFraction: 0.55)`.
  static let sendFlow = Animation.timingCurve(0.504, 1.774, 0.34, 0.926, duration: 0.42)

  /// La fournée de tâches, chargée une fois par ouverture. Appelée depuis `onChange` et `begin`,
  /// donc DANS la transaction qui change le titre ou l'étape : le body qui suit voit déjà la
  /// fournée, il n'y a pas d'image intermédiaire sans tâches.
  ///
  /// Elle ne suit pas les écritures faites ailleurs pendant que la capsule est ouverte — une
  /// tâche ajoutée depuis la fenêtre principale n'apparaîtra qu'à la prochaine ouverture. La
  /// capsule est un panneau de passage, la question ne se pose pas dans son usage.
  func loadAllTasks() {
    guard !allTasksLoaded else { return }
    allTasks = (try? modelContext.fetch(FetchDescriptor<TaskItem>())) ?? []
    counts = SidebarCounts(tasks: allTasks)
    allTasksLoaded = true
  }

  enum Field: Hashable {
    case title
    case subtask(Int)
  }

  /// Les DEUX temps de la capsule.
  ///
  /// En recherche, la barre filtre et ↩ actionne la ligne visée. Ensuite, la barre écrit et ↩
  /// enregistre. La transition est explicite (↩ sur une ligne), l'état se VOIT (le chip, le libellé
  /// du champ, les icônes de droite changent) et Échap la défait.
  ///
  /// C'est ce découpage qui répare le défaut de fond : la capsule supposait qu'on composait
  /// TOUJOURS une tâche. Tant qu'elle n'affichait rien c'était vrai ; dès qu'elle a listé des
  /// choses, chaque touche a eu deux lectures possibles — Tab ouvrait « les notes de la tâche en
  /// cours » alors qu'on regardait une autre tâche.
  enum Step {
    case search
    case addTask(QuickPalette.TaskTarget)
    case createList(Project)

    var isSearch: Bool { if case .search = self { return true } else { return false } }
    /// Sous-tâches, date, fournée : tout ça n'a de sens que sur une TÂCHE en train de
    /// s'écrire. Ni la recherche ni le nom d'une liste n'en veulent.
    var composesTask: Bool { if case .addTask = self { return true } else { return false } }
  }

  /// Identités de morphing du verre. Distinctes de `Field` : un bloc n'est pas une cible de focus.
  enum Block: Hashable { case bar, destination, details, queue, results }

  var body: some View {
    // Construite UNE fois par rendu, puis distribuée — jamais en propriété calculée relue par
    // chaque sous-vue : une propriété calculée d'une `View` repart de zéro à chaque lecture, et
    // celle-ci filtre et trie toute la base.
    let palette = currentPalette
    return glassStack(palette)
      .frame(width: QuickEntryWindow.capsuleWidth)
      // L'entrée et la sortie de la capsule ne sont PAS ici : `QuickEntryWindow` les joue sur le
      // calque, en CoreAnimation. Un `.scaleEffect` animé fait re-rendre tout cet arbre à chaque
      // image (mesuré : la moitié du CPU de l'ouverture). Ce qui reste dans SwiftUI, ce sont les
      // mouvements INTERNES — un pan qui s'ouvre, la fournée qui grandit.
      .padding(.top, QuickEntryWindow.capsuleTopInset)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .onChange(of: channel.isRequested) { _, requested in
        guard requested else { return }
        // Seul Échap recule d'un cran (cf. `QuickEntryClose`) : un clic ailleurs ou la perte de la clé
        // arrivent ici par le même canal, et les traiter comme Échap laissait un panneau fantôme
        // (bloc refermé, capsule toujours là mais sans clé) ou vidait le brouillon.
        switch QuickEntryClose.outcome(
          discardDraft: channel.discardDraft, blockOpen: picking, onSecondStep: !step.isSearch)
        {
        case .collapseBlock:
          // Échap referme d'abord ce qui est ouvert PAR-DESSUS la capsule, comme un menu système :
          // emporter tout le panneau ferait perdre une saisie en cours pour un simple clic de trop.
          channel.isRequested = false
          withAnimation(.bouncy(duration: 0.4)) { picking = false }
          focus = .title
        case .stepBack:
          // Même règle un cran plus bas : Échap DÉFAIT la dernière étape avant de fermer. On est
          // entré dans une liste par erreur, on en ressort — sans perdre la capsule.
          channel.isRequested = false
          backToSearch()
        case .closeDiscardingDraft:
          // Échap est la SEULE annulation volontaire : elle jette le brouillon.
          QuickEntryDraftStore.shared.draft = nil
          dismiss()
        case .closeKeepingDraft:
          // Clic ailleurs, perte de la clé, raccourci global rejoué : accidentels, ils gardent le
          // brouillon — jusqu'à la prochaine ouverture ou un vrai enregistrement (cf. `persistDraft`).
          persistDraft()
          dismiss()
        }
      }
      // Le focus se pose ICI et pas dans `onAppear` : à ce moment-là le panneau n'est pas encore
      // clé (`makeKeyAndOrderFront` est en cours), et AppKit rend son premier répondeur à la
      // fenêtre juste après — le champ perdait le focus aussitôt reçu. Un tour de boucle suffit à
      // passer après.
      .task {
        try? await Task.sleep(for: .milliseconds(50))
        // Après le sommeil, donc après le premier tour de boucle : la `@Query` a livré les listes,
        // et un `#Courses` de prefill trouve sa destination. Avant, elle serait tombée à côté.
        restoreDraft()
        applyToken(prefill)
        focus = .title
      }
      // Raccourci clavier frappé alors que la capsule est déjà ouverte : le jeton rejoint la tâche
      // en cours d'écriture.
      // Le contenu des destinations suit l'ouverture du bloc, avec un temps de retard à la
      // fermeture pour ne pas se vider avant d'avoir fini de se replier.
      .onChange(of: picking) { _, open in
        destinationSession += 1
        guard !open else {
          showsDestinations = true
          return
        }
        let token = destinationSession
        // Un poil au-delà du ressort qui referme le bloc (`.bouncy(duration: 0.4)`).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
          if token == destinationSession { showsDestinations = false }
        }
      }
      .onChange(of: channel.token) { _, token in
        guard let token else { return }
        applyToken(token)
        channel.token = nil
      }
      // La destination par défaut doit être COCHÉE, pas seulement sous-entendue par le chip. Sur
      // `inbox` et pas dans `onAppear` : la `@Query` peut n'avoir encore rien livré au premier
      // rendu, et le menu s'ouvrirait sans coche.
      .onChange(of: inbox?.persistentModelID, initial: true) { _, id in
        if targetID == nil { targetID = id }
      }
  }

  /// Les blocs de verre dans un `GlassEffectContainer` : c'est lui qui produit l'étirement élastique
  /// entre eux quand l'un apparaît — les formes fusionnent en se pinçant au milieu tant qu'elles
  /// sont à moins de `spacing` l'une de l'autre. Rien de tout ça n'existe sous macOS 26
  /// (Package.swift cible .v14, donc le `#available` est obligatoire) : le repli est un material,
  /// sans morphing.
  @ViewBuilder
  func glassStack(_ palette: QuickPalette) -> some View {
    if #available(macOS 26, *) {
      GlassEffectContainer(spacing: 26) { stack(palette) }
        // Posée ICI, HORS du conteneur — pas dans `pane` : une ombre posée par bloc, À
        // L'INTÉRIEUR du conteneur, ne sortait pas du tout (mesuré : aucune amélioration malgré
        // des densités doublées). `GlassEffectContainer` compose son rendu Liquid Glass dans un
        // calque à la mesure des FORMES, pas de leur débord — l'ombre, elle, en a besoin. Posée
        // sur le conteneur lui-même, elle en épouse quand même le CONTOUR réel (`.shadow` suit
        // l'alpha du rendu, pas une boîte) : au repos, seule la capsule est visible, l'ombre en
        // épouse donc exactement son contour.
        .paneShadow()
    } else {
      stack(palette)
    }
  }

  /// `spacing: 0` et un écart porté par chaque bloc : celui des destinations est TOUJOURS monté
  /// (cf. `destinationPane`), il doit donc pouvoir replier son écart en même temps que sa hauteur,
  /// sinon un trou de 10pt resterait sous la barre quand il est fermé.
  func stack(_ palette: QuickPalette) -> some View {
    VStack(spacing: 0) {
      pane(.bar, shape: Capsule()) { bar(palette) }
        .gesture(windowDrag)
      destinationPane
      if expanded {
        pane(.details, shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) {
          detailsBox
        }
        .padding(.top, 10)
        .padding(.horizontal, 26)
      }
      if !queued.isEmpty {
        pane(.queue, shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) {
          queueBox
        }
        .padding(.top, 10)
        .padding(.horizontal, 14)
      }
      if !palette.isEmpty {
        pane(.results, shape: RoundedRectangle(cornerRadius: 22, style: .continuous)) {
          QuickEntryResultsBox(rows: palette.rows, selection: selection, onActivate: activate)
        }
        .padding(.top, 10)
        .padding(.horizontal, 14)
      }
    }
  }

  /// La barre s'attrape comme une barre de titre : c'est le seul moyen de déplacer une fenêtre sans
  /// chrome. Le geste ne sert qu'à dire « le bouton est enfoncé et ça bouge » — le calcul est chez
  /// `QuickEntryWindow`, seul à savoir où en est le panneau.
  ///
  /// Parti du champ de texte, un glissement SÉLECTIONNE : AppKit y traite l'événement avant SwiftUI,
  /// et c'est exactement ce que fait Spotlight. On attrape la barre par ses bords.
  var windowDrag: some Gesture {
    DragGesture(minimumDistance: 3)
      .onChanged { _ in QuickEntryWindow.shared.dragMoved() }
      .onEnded { _ in QuickEntryWindow.shared.dragEnded() }
  }

  // MARK: Palette

  /// Ce que la capsule montre sous sa barre, ou rien.
  ///
  /// Un SEUL bloc de liste à la fois : le panneau a une hauteur FIXE (cf.
  /// `QuickEntryWindow.makePanel`) et deux listes empilées en sortiraient. D'où les trois retraits :
  /// - **un dépliant ouvert** (sous-tâches, destinations) — on compose une tâche, on n'en cherche
  ///   pas ;
  /// - **une fournée en cours** — même raison, et c'est elle qui doit rester visible : elle est la
  ///   seule preuve de ce qui est déjà déposé ;
  /// - sinon la palette, avec le coup d'œil sur la journée pour état vide.
  var currentPalette: QuickPalette {
    guard !expanded, !picking, queued.isEmpty else { return QuickPalette(rows: []) }
    switch step {
    case .search:
      return QuickPalette.search(
        title, lists: reachable, projects: projects, tasks: allTasks, pomodoro: pomodoroSnapshot,
        shortcuts: shortcuts)
    case .addTask(let target):
      return QuickPalette.inside(target, lists: reachable, tasks: allTasks)
    case .createList(let project):
      return QuickPalette.inside(project: project)
    }
  }

  /// L'état du minuteur, lu UNE fois pour la palette. `PomodoroTimer.shared` et pas l'environnement :
  /// la capsule vit dans sa propre fenêtre AppKit, hors de l'arbre de vues.
  ///
  /// **L'ordre des lectures compte.** Le minuteur est `@Observable` : ce qu'on lit ici devient une
  /// dépendance du corps de la capsule. `formattedRemaining` change CHAQUE SECONDE pendant qu'un
  /// pomodoro tourne — mesuré 7 recalculs de palette en 6 secondes, chacun parcourant toutes les
  /// tâches. En sortant AVANT de le lire quand ça tourne, la seule chose observée est un booléen
  /// qui, lui, ne bouge qu'à l'arrêt. Même piège que `MenuBarTimerLabel` sur la scène entière.
  var pomodoroSnapshot: QuickPalette.PomodoroSnapshot? {
    let timer = PomodoroTimer.shared
    guard timer.hasStarted, !timer.isRunning else { return nil }
    return QuickPalette.PomodoroSnapshot(
      phaseLabel: timer.phase.label, remaining: timer.formattedRemaining, isWaiting: true)
  }

  /// ↓ descend dans la liste, ↑ y remonte.
  ///
  /// La borne haute n'est pas la même selon le temps où l'on est, et c'est délibéré : en RECHERCHE
  /// la sélection ne quitte jamais la liste (une barre sans ligne visée n'aurait aucune action à
  /// offrir) ; en seconde étape, ↑ depuis la première ligne rend la main à la barre, puisque c'est
  /// là qu'on écrit.
  func moveSelection(_ press: KeyPress, count: Int) -> KeyPress.Result {
    guard count > 0 else { return .ignored }
    switch press.key {
    case .downArrow:
      selection = selection.map { min($0 + 1, count - 1) } ?? 0
      return .handled
    case .upArrow:
      guard let current = selection else { return .ignored }
      if current == 0 {
        selection = step.isSearch ? 0 : nil
      } else {
        selection = current - 1
      }
      return .handled
    default:
      return .ignored
    }
  }

  /// ⌘↩ : ouvrir l'app SUR la ligne visée, au lieu d'y faire quelque chose. Le pendant « aller
  /// voir » de ↩, qui, lui, « fait ici ».
  ///
  /// Il vaut aux DEUX temps : les listes d'un dossier s'ouvrent comme les lignes d'une recherche.
  /// Borné à la première étape, ⌘↩ sur l'une d'elles finissait en bip système.
  ///
  /// Une tâche ouvre la LISTE qui la porte (cf. `QuickPalette.taskRow`) ; sans ligne visée, c'est
  /// l'endroit de l'ÉTAPE — sauf quand une tâche s'écrit, où ⌘↩ appartient à l'empilement.
  func openSelected(_ press: KeyPress) -> KeyPress.Result {
    guard press.key == .return, press.modifiers.contains(.command) else { return .ignored }
    let rows = currentPalette.rows
    // Une ligne VISÉE nous appartient, même sans endroit où aller (une commande) : la touche est
    // consommée quand même, sans quoi AppKit la refuse en bip. Sans ligne visée, on laisse passer —
    // c'est `enqueueShortcut`, juste derrière, qui a le dernier mot.
    if let index = selection, rows.indices.contains(index) {
      guard let destination = rows[index].destination else { return .handled }
      return reveal(destination)
    }
    guard let destination = stepDestination else { return .ignored }
    return reveal(destination)
  }

  /// `dismiss()` AVANT d'ouvrir, comme pour une commande : la capsule ne doit pas rester devant la
  /// fenêtre qu'elle vient de ramener.
  func reveal(_ destination: SidebarSelection) -> KeyPress.Result {
    dismiss()
    AppCommand.reveal(destination)
    return .handled
  }

  /// L'endroit de l'étape en cours, quand aucune ligne n'est visée. En recherche il n'y en a aucun,
  /// et sur une tâche en écriture ⌘↩ appartient à l'empilement.
  var stepDestination: SidebarSelection? {
    if case .createList(let project) = step { return .project(project) }
    return nil
  }

  /// Ce que ↩ (ou un clic) fait d'une ligne : exactement ce qu'elle annonçait.
  func activate(_ row: QuickPalette.Row) {
    switch row.action {
    case .addTask(let target): begin(.addTask(target), landingOn: target)
    case .createList(let project): begin(.createList(project), landingOn: nil)
    case .complete(let task): toggle(task)
    case .run(let command): run(command)
    case .startPomodoro: resumePomodoro()
    }
  }

  /// Lance la phase en attente. Comme les commandes du minuteur, ça ne ramène PAS l'app : la
  /// pastille rend compte, on reste dans ce qu'on faisait.
  func resumePomodoro() {
    dismiss()
    let timer = PomodoroTimer.shared
    timer.start()
    HUDWindow.showPomodoro(timer.phase, duration: timer.formattedRemaining)
  }

  /// Le passage à la seconde étape. La destination choisie est posée dans l'état QUE LA CAPSULE
  /// AVAIT DÉJÀ (`targetID`, `when`) : tout le chemin d'écriture existant — jetons, fournée,
  /// `insert` — continue de marcher sans rien savoir des étapes.
  ///
  /// `title` est vidé : la frappe qui a servi à TROUVER l'endroit n'est pas le titre de ce qu'on
  /// va y écrire. C'est la confusion que le découpage en deux temps existe pour éviter.
  func begin(_ next: Step, landingOn target: QuickPalette.TaskTarget?) {
    // La seconde étape liste ce que le contenant porte déjà : « Aujourd'hui » se construit à
    // partir de la fournée, qui peut ne pas encore avoir été chargée si l'on est arrivé ici sans
    // taper une lettre (un prefill, un brouillon repris).
    loadAllTasks()
    if let target {
      let resolved = target.resolve(in: reachable)
      targetID = resolved.list?.persistentModelID
      when = resolved.when
    }
    withAnimation(.bouncy(duration: 0.35)) {
      step = next
      title = ""
      selection = nil
    }
    focus = .title
  }

  /// Le retour en arrière d'Échap : on jette ce qu'on écrivait pour CETTE étape, pas la capsule.
  func backToSearch() {
    withAnimation(.bouncy(duration: 0.35)) {
      step = .search
      title = ""
      subtasks = []
      when = nil
      whenMinutes = nil
      expanded = false
      selection = 0
    }
    focus = .title
  }

  /// L'action d'un DOSSIER. Le rang se prend à la suite de ses listes, comme partout ailleurs.
  func createList(in project: Project) {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    // Le point de passage commun (cf. `Project.appendList`) : le rang compte TOUTES les listes du
    // projet, archivées comprises — pas seulement celles qu'on voit.
    project.appendList(titled: name, in: modelContext)
    // La capsule s'utilise depuis une AUTRE app : la sidebar où la liste vient d'apparaître n'est
    // pas à l'écran. Même raison que pour une tâche déposée.
    HUDWindow.show("Liste « \(name) » créée", systemImage: "checkmark", tint: .green)
    dismiss()
  }

  /// Cocher depuis la capsule. Elle RESTE ouverte : on en coche souvent deux ou trois d'affilée, et
  /// Échap la referme.
  func toggle(_ task: TaskItem) {
    // Rang inchangé, comme avant : la capsule ne montre pas la liste où la tâche descendrait.
    // `TaskCompletion` ENVOIE la coche à Rappels — l'enregistrement seul réveillait la passe, qui
    // relisait Rappels « non coché » et défaisait la coche une seconde plus tard. Son
    // enregistrement différé vit sur le contexte, pas sur le panneau : il survit à sa fermeture.
    withAnimation(Self.checkFlow) {
      TaskCompletion.toggle(
        task, placement: .inPlace, in: modelContext, push: remindersService.pushCompletion)
    }
    // La coche déplace l'anneau de la liste de cette tâche : le décompte stocké doit la suivre.
    counts = SidebarCounts(tasks: allTasks)
  }

  /// Une commande n'écrit rien : elle emmène ailleurs, et la capsule s'efface derrière elle — même
  /// ordre que dans `save`, pour que le panneau ne reste pas devant la fenêtre qu'il vient de
  /// ramener.
  func run(_ command: AppCommand) {
    dismiss()
    command.run()
  }

  // MARK: Brouillon

  /// Réapplique le brouillon laissé par une fermeture accidentelle. Consommé une fois : la suite
  /// des frappes reconstitue l'état courant, que `persistDraft` regardera si la capsule se referme
  /// encore sans validation.
  func restoreDraft() {
    guard let saved = QuickEntryDraftStore.shared.draft else { return }
    QuickEntryDraftStore.shared.draft = nil
    title = saved.title
    subtasks = saved.subtasks
    when = saved.when
    whenMinutes = saved.minutes
    if let savedTarget = saved.targetID { targetID = savedTarget }
    queued = saved.queued
    step = resumedStep(saved.place)
    if !step.isSearch {
      loadAllTasks()
      selection = nil  // en seconde étape la barre est le lieu de l'action (cf. `selection`)
    }
    if !saved.subtasks.isEmpty { expanded = true }
  }

  /// Range l'état courant avant une fermeture qui n'est PAS une validation. Vide, il efface un
  /// brouillon devenu obsolète plutôt que d'en garder un fantôme.
  func persistDraft() {
    let saved = QuickEntryDraftStore.Draft(
      title: title, subtasks: subtasks, when: when, minutes: whenMinutes, targetID: targetID,
      queued: queued, place: draftPlace)
    QuickEntryDraftStore.shared.draft = saved.isEmpty ? nil : saved
  }

  var draftPlace: QuickEntryDraftStore.Draft.Place {
    switch step {
    case .search: return .search
    case .addTask(.inbox): return .addTask(.inbox)
    case .addTask(.today): return .addTask(.today)
    // La date survit dans `when`, que le brouillon garde à part : seul le libellé du chip se perd.
    case .addTask(.dated): return .addTask(.inbox)
    case .addTask(.list(let list)): return .addTask(.list(list.persistentModelID))
    case .createList(let project): return .createList(project.persistentModelID)
    }
  }

  /// L'étape d'un brouillon repris. Une liste ou un dossier disparus entre-temps ramènent à la
  /// boîte de réception ou à la recherche : mieux vaut perdre l'endroit que la frappe.
  func resumedStep(_ place: QuickEntryDraftStore.Draft.Place) -> Step {
    switch place {
    case .search: return .search
    case .addTask(.inbox): return .addTask(.inbox)
    case .addTask(.today): return .addTask(.today)
    case .addTask(.list(let id)):
      return .addTask(reachable.first { $0.persistentModelID == id }.map { .list($0) } ?? .inbox)
    case .createList(let id):
      return projects.first { $0.persistentModelID == id }.map { .createList($0) } ?? .search
    }
  }

  // MARK: Enregistrement

  /// Les listes que l'app sait ROUVRIR : l'inbox et celles rangées dans un projet. Une liste sans
  /// projet n'apparaît nulle part dans la sidebar (cf. `projectsGroup`) — il en traîne d'anciennes
  /// en base, et le panneau était le seul endroit à les rendre visibles, donc atteignables au
  /// `#jeton` comme au chip. Une tâche qui y tombait devenait introuvable.
  var reachable: [TodoList] { lists.filter { $0.isInbox || $0.project != nil } }
  var inbox: TodoList? { reachable.first(where: \.isInbox) }
  func list(for id: PersistentIdentifier?) -> TodoList? {
    id.flatMap { wanted in reachable.first { $0.persistentModelID == wanted } } ?? inbox
      ?? reachable.first
  }
  var destination: TodoList? { list(for: targetID) }
  var canSave: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// L'état de saisie, figé tel quel : ce que ⌘↩ dépose dans la fournée et ce que ↩ emporte avec
  /// elle. `nil` si le titre est vide — une tâche sans titre n'existe pas.
  var draft: PendingTask? {
    // Le raccourci resté en fin de frappe est résolu ICI, donc pour TOUS les chemins qui valident
    // (Entrée, ⌘↩, le bouton d'envoi) et pas seulement pour ⇥ : sans ça « ajd » seul deviendrait
    // une tâche nommée « ajd ». Un déclencheur de commande ne laisse rien derrière lui, la tâche
    // disparaît alors d'elle-même — c'est `save` qui exécute la commande.
    let text = QuickEntry.resolving(title, shortcuts: shortcuts)?.text ?? title
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return PendingTask(
      title: text, subtasks: subtasks, when: when, minutes: whenMinutes, targetID: targetID)
  }

  /// ⌘↩ depuis n'importe quel champ : dépose et rend le champ vide. Partagé plutôt que réécrit sur
  /// chacun — trois copies auraient divergé à la première retouche.
  func enqueueShortcut(_ press: KeyPress) -> KeyPress.Result {
    guard press.key == .return, press.modifiers.contains(.command) else { return .ignored }
    // `composesTask` et pas seulement « il y a un titre » : en RECHERCHE, la frappe désigne une
    // ligne, elle n'écrit pas une tâche. Sans cette garde, ⌘↩ sur une ligne sans destination
    // déposait le texte de la recherche dans la fournée.
    guard step.composesTask else { return .ignored }
    enqueue()
    return .handled
  }

  func enqueue() {
    guard let draft else { return }
    withAnimation(.bouncy(duration: 0.4)) {
      queued.append(draft)
      title = ""
      subtasks = []
      when = nil
      whenMinutes = nil
      expanded = false  // les sous-tâches sont parties avec la tâche déposée
    }
    // `targetID` survit exprès : trois tâches lancées d'affilée vont le plus souvent au même
    // endroit, et le chip reste modifiable entre deux dépôts.
    focus = .title
  }

  func save() {
    // Entrée maintenue pendant la sortie : une tâche, pas deux. `dismiss()` a déjà posé `closing`
    // quand il repasse ici.
    guard !closing else { return }
    // ↩ ne veut pas dire la même chose aux deux temps, et c'est TOUT le principe. Le branchement
    // est posé ICI, au point de passage unique de toutes les validations (Entrée, le bouton
    // d'envoi, la dernière sous-tâche) plutôt que sur chacune — trois copies auraient divergé.
    //
    // Bornes vérifiées à chaque fois : la palette est rebâtie à chaque rendu, et une ligne peut
    // avoir disparu sous la sélection (tâche supprimée ailleurs, date qui la sort du contexte)
    // entre le ↓ et le ↩.
    let rows = currentPalette.rows
    if step.isSearch {
      // En recherche, ↩ n'écrit JAMAIS rien de lui-même : il fait ce que la ligne annonce.
      if let index = selection, rows.indices.contains(index) { activate(rows[index]) }
      return
    }
    // Seconde étape, une ligne de contexte visée : c'est ELLE qui agit — cocher une tâche, entrer
    // dans une liste du dossier. Testé AVANT l'action de la barre, sinon nommer une liste
    // l'emporterait sur la ligne qu'on vient de viser au clavier.
    if let index = selection, rows.indices.contains(index) {
      activate(rows[index])
      return
    }
    if case .createList(let project) = step {
      createList(in: project)
      return
    }
    // Une commande d'app laissée en fin de frappe (« op ↩ ») : elle part APRÈS la fermeture, pour
    // que la capsule ne reste pas devant la fenêtre qu'elle vient de ramener.
    let command = QuickEntry.resolving(title, shortcuts: shortcuts)?.command
    // La tâche en cours de frappe part avec la fournée : ↩ enregistre TOUT, sans quoi la dernière
    // resterait à l'écran au moment où la fenêtre se ferme.
    let batch = queued + [draft].compactMap { $0 }
    // Une validation, même sans rien à écrire (une commande seule) : le brouillon qu'elle
    // remplace n'a plus lieu d'être repêché à la prochaine ouverture.
    QuickEntryDraftStore.shared.draft = nil
    // Rien à enregistrer : on sort par la même porte que Échap, pas en escamotant la fenêtre.
    guard !batch.isEmpty else {
      dismiss()
      command?.run()
      return
    }
    batch.forEach(insert)
    // La capsule s'utilise depuis une AUTRE app : la liste où la tâche vient d'atterrir n'est pas à
    // l'écran, et rien ne dirait que le dépôt a eu lieu. La pastille est le seul retour possible.
    HUDWindow.show(
      batch.count == 1 ? "Tâche ajoutée" : "\(batch.count) tâches ajoutées",
      systemImage: "checkmark", tint: .green)
    dismiss()
    command?.run()
  }

  func insert(_ pending: PendingTask) {
    // Mêmes jetons que partout ailleurs (`@demain`, `#Courses`) : le panneau n'invente pas sa
    // propre syntaxe, il rejoue `applyQuickEntry`.
    let entry = QuickEntry(parsing: pending.title, names: quickEntryNames)
    let text = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let targetID = entry.target.flatMap(resolve) ?? pending.targetID
    guard !text.isEmpty, let list = list(for: targetID) else { return }
    // Ancre lue AVANT la création : `task.list` rattacherait sinon la neuve à `list.tasks` avant
    // qu'on ait lu son ancre. À la fin de ce qui reste à faire, avant les cochées — sans quoi une
    // tâche notée depuis la capsule atterrirait sous des tâches déjà terminées.
    let anchor = TodoList.appendAnchor(among: list.orderedTasks)?.sortIndex ?? -1
    let rank = TodoList.makeRoom(after: anchor, in: list.tasks)
    // Le jeton resté dans le titre l'emporte sur la pastille, pour l'heure comme pour la date ; une
    // heure sans jour se complète par aujourd'hui (cf. `QuickEntry.day`).
    let minutes = entry.minutes ?? pending.minutes
    let task = TaskItem(
      title: text, when: QuickEntry.day(entry.when ?? pending.when, minutes: minutes),
      whenMinutes: minutes, list: list)
    task.sortIndex = rank
    // `#Projet` : la tâche part dans l'Inbox, rattachée au projet (cf. `TaskItem.inboxProject`).
    if list.isInbox { task.inboxProject = project(for: targetID) }
    // Avant l'insertion : SwiftData propage la relation, les sous-tâches entrent avec la tâche.
    for line in pending.subtasks {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }  // lignes ouvertes puis laissées vides
      task.addSubtask().title = trimmed
    }
    modelContext.insertAndSave(task)
  }

  /// La sortie. Échap, le raccourci global et la fin de l'accusé de réception y passent tous ; le
  /// ressort de sortie et le démontage appartiennent à `QuickEntryWindow.close`.
  ///
  /// Le focus est rendu AVANT : un champ encore premier répondeur pendant que sa fenêtre s'escamote
  /// est le chemin exact des plantages ViewBridge d'août 2026 (→ `PIEGES.md` § Fenêtres).
  func dismiss() {
    guard !closing else { return }  // sortie déjà en cours (Échap martelé)
    closing = true
    focus = nil
    onClose()
  }

  /// Sort du texte les jetons validés par un espace (cf. `QuickEntry.consuming`) et les range dans
  /// l'état du panneau, que le chip de destination et la pastille de date affichent déjà ; renvoie
  /// le texte à réafficher. Le jeton tapé sans espace final reste dans le titre : `insert` le
  /// rattrapera au moment d'écrire.
  /// Colle un jeton en fin de titre et le laisse consommer : l'espace final est ce qui déclenche
  /// `consuming` (cf. `QuickEntry`), donc la date et la destination se rangent dans l'état du
  /// panneau au lieu de rester écrites dans le champ.
  func applyToken(_ token: String) {
    let token = token.trimmingCharacters(in: .whitespaces)
    guard !token.isEmpty else { return }
    let base = title.trimmingCharacters(in: .whitespaces)
    withAnimation(.bouncy(duration: 0.35)) {
      title = consumeTokens(base.isEmpty ? token + " " : base + " " + token + " ")
    }
  }

  func consumeTokens(_ text: String) -> String {
    guard let (remaining, entry) = QuickEntry.consuming(text, names: quickEntryNames) else {
      return text
    }
    if let date = entry.when { when = date }
    if let minutes = entry.minutes { whenMinutes = minutes }
    if let id = entry.target.flatMap(resolve) { targetID = id }
    // Une heure seule vise aujourd'hui, sinon la pastille n'aurait aucun jour à afficher. Après le
    // jeton de date, jamais avant : « @14h @demain » doit garder demain.
    when = QuickEntry.day(when, minutes: whenMinutes)
    return remaining
  }

  var quickEntryNames: [String] { reachable.map(\.title) + projects.map(\.title) }

  /// Une liste d'abord ; sinon le PROJET lui-même — la tâche y sera rattachée sans liste (cf.
  /// `TaskItem.inboxProject`). L'identifiant d'un projet se résout en Inbox par `list(for:)`.
  func resolve(_ name: String) -> PersistentIdentifier? {
    reachable.first { $0.title == name }?.persistentModelID
      ?? projects.first { $0.title == name }?.persistentModelID
  }

  func project(for id: PersistentIdentifier?) -> Project? {
    id.flatMap { wanted in projects.first { $0.persistentModelID == wanted } }
  }

}
