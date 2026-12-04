import AppKit
import SwiftData
import SwiftUI

/// Le vocabulaire commun des pages de tâches : métriques, icône de bandeau, fondu d'ouverture,
/// courbes d'animation, teinte de sélection, geste de ligne.
///
/// Il vivait dans `TaskListView.swift`, c'est-à-dire dans le fichier d'UNE page, alors que cinq à
/// six autres s'en servent (« Aujourd'hui », « Tâches », « À venir », « Archives », Pomodoro). Une
/// page qui s'ajoute se construit AVEC ces briques ; les trouver ici plutôt que dans la page d'une
/// liste est ce qui rend cette règle évidente au lieu d'être une consigne à retenir.

/// Marge latérale des FONDS du panneau de détail — pilule de sélection, bandeau d'en-tête, cadre
/// de notes. Le CONTENU, lui, tombe `rowInset` plus loin (soit 75 pt du bord), et c'est cette
/// colonne-là qui se voit : case à cocher, ＋ de création, texte « Notes », anneau de progression
/// d'une liste. Séparer les deux est ce qui met l'anneau d'en-tête sur la même verticale que les
/// cases — il était seul posé au bord des fonds, 10 pt à gauche de tout le reste.
/// Interne (pas `private`) : `ArchivePageView` vit dans son propre fichier et doit se caler sur la
/// même marge que les pages de liste.
let gutter: CGFloat = 65

/// Retrait interne d'une ligne de tâche : la respiration du fond de sélection, entre le bord de
/// section et la case à cocher. C'est lui qui définit la colonne des cases — donc celle sur
/// laquelle l'en-tête de page doit se caler (cf. `pageHeader`), sinon le titre de la page flotte
/// 10 pt à gauche de toutes les tâches qu'il coiffe.
let rowInset: CGFloat = 10

/// Le pendant de « une tâche vide s'en va » (cf. `TaskPageBase`), pour le seul geste qui ne l'annule
/// pas : un ⌘N de plus. Écrit UNE fois pour les trois pages qui créent.
///
/// `registeredModel` et pas `model(for:)` : le second FABRIQUE un objet pour un identifiant qu'il ne
/// connaît pas, et le lire planterait si la tâche a disparu entre-temps (⌘Z, synchro Rappels).
@MainActor
func keepEditedTaskIfBlank(_ focus: TaskFocus, in context: ModelContext) {
  guard let editing = focus.editing,
    let task: TaskItem = context.registeredModel(for: editing), !task.isDeleted
  else { return }
  task.nameIfBlank()
}

/// Insère une tâche NEUVE juste sous la ligne sélectionnée et ouvre son édition — la fin commune de
/// ⌘N sur « Aujourd'hui » et « Tâches » (`ListPageView` a son propre chemin, par blocs).
///
/// Ici le rang est l'ordre manuel (`smartOrder`), renuméroté comme au lâcher d'un glisser. SANS ligne
/// sélectionnée on ne stampe RIEN : `smartOrder == 0` laisse `SmartList.sort` placer la neuve, et
/// stamper d'office figerait toute une page en ordre manuel à chaque ⌘N. `ordered` est la séquence
/// AFFICHÉE avant l'insertion.
///
/// Le focus d'édition part au tour de boucle SUIVANT : la rangée doit exister dans l'arbre de vues
/// avant que le focus puisse s'y poser. Même raison, et même remède, que sur une page de liste.
@MainActor
func insertTaskUnderSelection(
  _ task: TaskItem, among ordered: [TaskItem], focus: Binding<TaskFocus>, in context: ModelContext
) {
  var ordered = ordered
  withAnimation(taskInsert) {
    if let index = ordered.firstIndex(where: { focus.wrappedValue.isSelected($0) }) {
      ordered.insert(task, at: index + 1)
      TaskItem.stampSmartOrder(ordered)
    }
    context.insertAndSave(task)
  }
  editOnNextTick(task.persistentModelID, focus: focus)
}

/// Ouvre l'édition d'une ligne qui vient d'être créée — au tour de boucle SUIVANT, quand elle existe
/// dans l'arbre de vues — et seulement si rien n'a touché au focus entre-temps (cf.
/// `TaskFocus.requestEdit`). Le seul chemin pour les trois créations qui ouvrent leur carte.
@MainActor
func editOnNextTick(_ id: PersistentIdentifier, focus: Binding<TaskFocus>) {
  focus.wrappedValue.requestEdit(id: id)
  DispatchQueue.main.async {
    withAnimation(taskFlow) { _ = focus.wrappedValue.applyPendingEdit(id: id) }
  }
}

/// DEUX colonnes, et c'est voulu — le décrochement entre elles est ce qui donne la hiérarchie.
///
/// `taskContentColumn` est celle des repères de SECTION : bandeau de page (icône, anneau), bord
/// gauche d'un encadré TOUJOURS affiché (notes, carte de liste), pilule d'une en-tête, libellé d'un
/// dépliant, en-tête de jour d'« À venir ». `taskRowColumn` est celle du CONTENU d'une ligne : case
/// à cocher (tâche comme rappel), ＋ de création, et encadré d'un événement du Calendrier. Une case
/// se cale donc sur le TEXTE d'une en-tête, pas sur le bord de sa pilule (`rowInset` les sépare :
/// c'est le retrait intérieur de cette pilule).
///
/// La question à se poser n'est PAS « est-ce un encadré ? » mais « est-ce que ça coiffe des lignes,
/// ou est-ce que c'en est une ? ». Un événement est encadré comme `NotesBox`, et pourtant il va sur
/// l'autre colonne : c'est le contenu d'une journée, au même titre qu'une tâche.
///
/// RÈGLE — tout élément qui montre un bord gauche se cale sur l'une des DEUX, jamais sur `rowInset`
/// nu ni sur une valeur recalculée à la main. Cinq endroits l'ont oublié avant d'être corrigés ; ils
/// sont listés dans `PIEGES.md` § Layout.
///
/// SEULE exception : la carte d'édition d'une `TaskRow`, qui déborde délibérément à gauche pour
/// s'ouvrir autour d'un contenu qui, lui, ne bouge pas au clic.
let taskContentColumn: CGFloat = rowInset * 2
let taskRowColumn: CGFloat = taskContentColumn + rowInset

/// Icône d'un bandeau de page (« Tâches », « Aujourd'hui », « Archives »).
///
/// Ce n'est plus un glyphe nu mais le cartouche teinté de `PageBadge` : une icône posée à côté d'un
/// titre se lit comme une décoration, la même dans un cadre de sa couleur se lit comme l'identité
/// de la page. Le cadrage reste FIXE (le cartouche entier) pour la raison qui l'imposait déjà : sans
/// lui, chaque page décale son titre d'une valeur différente selon la largeur de son symbole.
struct PageHeaderIcon: View {
  let systemImage: String
  let tint: Color

  var body: some View {
    PageBadge(systemImage: systemImage, tint: tint)
  }
}

/// Transitions des états d'une tâche (normal ↔ select ↔ edit). Déclenchées en EXPLICITE
/// (`withAnimation` côté parent), jamais en `.animation(value:)` par ligne : ainsi une ligne
/// au repos ne porte aucun modificateur d'animation à traquer, et le scroll reste fluide.
/// `taskFlow` = la Material standard de l'index.html de référence.
// Internes et non `private` : « Aujourd'hui » pilote les mêmes transitions sur les mêmes
// `TaskRow` — deux courbes distinctes se verraient au passage d'une page à l'autre.
let taskFlow = Animation.timingCurve(0.4, 0, 0.2, 1, duration: taskFlowDuration)
/// Nommée à part parce qu'une `Animation` ne dit pas sa durée : `TaskRow` attend la fin de
/// l'ouverture pour poser le focus, et doit donc la connaître.
let taskFlowDuration: TimeInterval = 0.2
let taskSelectFade = Animation.easeOut(duration: 0.05)
/// Apparition (création) ET disparition (suppression) d'une ligne, dans les deux sens. Le
/// réordonnancement, lui, passe par des offsets et pas des insertions/suppressions — la
/// transition des rangées n'y répond donc jamais.
/// Interne pour la même raison que `gutter` : `ArchivePageView` anime ses sorties de ligne avec.
///
/// C'ÉTAIT `spring(response: 0.32, dampingFraction: 1)`, et c'est toujours lui à l'œil : cette
/// courbe le suit à 1,3 % près sur tout son trajet (ajustée numériquement le 8 octobre 2026). Ce
/// qu'elle n'a plus, c'est sa TRAÎNE. Un ressort critiquement amorti approche sa cible sans jamais
/// l'atteindre, et SwiftUI l'anime jusqu'à un seuil infime : ~950 ms d'images après une coche, dont
/// la seconde moitié à moins d'un pixel du but. Or chaque image d'animation re-rend la fenêtre sur
/// le fil principal (~7 ms ici) : la traîne coûtait 40 % du temps d'une coche, et tout ce qui
/// tombait dedans (enregistrement, synchro) se payait en images perdues. Mesuré : 300 → 185 ms de
/// fil principal par coche, fin d'activité à 455 ms au lieu de 950.
let taskInsert = Animation.timingCurve(0.2, 0.1, 0.15, 1, duration: 0.35)
/// Même ressort, CRITIQUEMENT amorti : le tableau de cartes d'un projet (`ProjectPageView`).
///
/// Le rebond de `taskInsert` est juste sur une RANGÉE — un objet fin, qui parcourt quelques points
/// et dont le dépassement se lit comme de l'élan. Sur une carte de 250 pt qui traverse une grille,
/// le même dépassement devient un ballottement : la carte arrive, repart, revient. La distance
/// parcourue change ce qu'on lit du même ressort, d'où deux amortissements et pas deux courbes
/// inventées séparément. Même raisonnement que `ProgressRing.ringFlow`.
///
/// Aujourd'hui les deux amortissements sont égaux (1), et c'est la même courbe : celle de
/// `taskInsert`, qui rend ce ressort sans sa traîne (cf. son commentaire).
let boardFlow = taskInsert
/// L'entrée des cartes, à chaque ouverture d'un projet. Elle rebondit, ELLE,
/// et ça ne contredit pas `boardFlow` : la carte ne traverse rien, elle grandit de quelques
/// points SUR PLACE — le dépassement se lit comme un « pop », pas comme un ballottement.
let cardEntrance = Animation.spring(response: 0.42, dampingFraction: 0.68)
/// TOUT dépliant de l'app : chevron qui tourne et contenu qui apparaît/disparaît — repli d'un
/// projet dans la sidebar, section d'« Aujourd'hui », archives d'une liste, sous-tâches d'une
/// ligne. Quatre valeurs coexistaient (`.snappy(0.2)`, `.snappy(0.22)`,
/// `.easeInOut(0.2)`, et le défaut de `DisclosureGroup`) : le même geste ne se sentait pas pareil
/// d'un endroit à l'autre. Toujours en `withAnimation(disclosureFlow) { … }` autour de l'écriture
/// de l'état — jamais un `.animation(value:)` posé sur la vue : un `DisclosureGroup` change son
/// binding depuis son propre bouton AppKit, hors de notre code, et `.animation(value:)` n'attrape
/// pas cette transaction-là (testé : résultat instantané et saccadé). Aucun `DisclosureGroup` ne
/// subsiste dans l'app ; le jour où l'un revient, il lui faudra un `Binding` maison dont le `set`
/// fait le `withAnimation` — c'est la seule façon d'attraper une écriture venue de son bouton.
let disclosureFlow = Animation.snappy(duration: 0.2)

/// Le repos d'un réordonnancement : écartement des voisines pendant le geste, et retour des
/// décalages à zéro au relâchement. Une seule valeur pour les deux, et pour toutes les pages —
/// deux courbes différentes se verraient au passage d'un onglet à l'autre.
let taskDrop = Animation.snappy(duration: 0.22)
/// L'empoignade d'une ligne qui se SOULÈVE (page d'une liste) : soulevé, ombre, repli d'un bloc et
/// effacement des champs partent ensemble sur elle. Ils avaient chacun la leur (0,15 s, 0,2 s,
/// 0,15 s), sous trois `.animation(value:)` — et le lâcher en appliquait une quatrième. Au lâcher,
/// tout revient sur `taskDrop`, dans la transaction de `dropTaskDrag`.
let taskLift = Animation.easeOut(duration: 0.15)

/// Le repli des sous-tâches le temps d'un glissement (cf. `TaskRow.collapsedForDrag`).
///
/// Les TROIS moteurs de glissement de l'app en ont besoin — `ListPageView` a le sien, les deux
/// pages intelligentes partagent `TaskPageReorder` — et chacun en portait sa copie : le même
/// `@State`, la même séquence de garde, le même reset au relâchement, écrits trois fois. Ils
/// avaient déjà divergé sur le seuil, que ce type nomme désormais une seule fois.
struct TaskDragCollapse {
  /// Plus bas que le seuil d'EMPOIGNADE de chaque page, et c'est tout l'intérêt. Les cadres se
  /// gèlent à l'empoignade : replier après aurait donné une ligne d'une hauteur et un trou d'une
  /// autre. Entre ce seuil et celui de la page il passe au moins un événement souris, donc au moins
  /// une mise en page — la ligne y republie sa hauteur réduite pendant que les cadres sont encore
  /// vivants. Et un simple clic ne parcourt pas 3 pt : il ne replie rien.
  static let threshold: CGFloat = 3

  private(set) var taskID: PersistentIdentifier?

  func isCollapsed(_ task: TaskItem) -> Bool { taskID == task.persistentModelID }

  /// Vrai quand cette image doit replier la ligne : rien n'est replié, la ligne porte des
  /// sous-tâches et le geste a dépassé le seuil. NON mutant, et c'est son rôle : il se rappelle à
  /// CHAQUE image du glissement, or appeler une méthode `mutating` sur un `@State` le réécrit (donc
  /// invalide sa page) même quand rien ne change. Les pages testent ceci d'abord et ne mutent que
  /// sur `true` — une seule fois par geste.
  func shouldCollapse(_ task: TaskItem, translation: CGSize) -> Bool {
    taskID == nil && !task.subtasks.isEmpty
      && (abs(translation.width) > Self.threshold || abs(translation.height) > Self.threshold)
  }

  /// Replie la ligne si `shouldCollapse` le dit, avant d'armer le moteur de la page.
  ///
  /// Rend `true` quand elle vient de replier : l'appelant doit alors RENONCER à cette image sans
  /// armer quoi que ce soit — c'est ce `return` qui laisse la mise en page se refaire avant le gel.
  /// Une ligne sans sous-tâche, ou déjà repliée, rend `false` : il n'y a rien à attendre. Les pages
  /// gardent l'appel derrière `shouldCollapse` pour ne pas muter leur `@State` à chaque image.
  mutating func collapseIfNeeded(_ task: TaskItem, translation: CGSize) -> Bool {
    guard shouldCollapse(task, translation: translation) else { return false }
    taskID = task.persistentModelID
    return true
  }

  /// Au relâchement, et sans condition : le dépliant se rouvre en partant, y compris quand le geste
  /// s'est arrêté entre le repli et l'empoignade — sinon un quasi-clic laisserait la ligne fermée.
  /// Après un glissement ARMÉ, DANS la transaction qui pose la tâche (cf. `dropTaskDrag`) : la ligne
  /// reprend sa hauteur avec le reste, les voisines s'écartent une seule fois, et les sous-tâches —
  /// restées montées, cf. `TaskRow.mountsSubtasks` — suivent leur parente en se fondant. Rouvertes
  /// APRÈS l'atterrissage, les voisines restaient à la hauteur repliée et se faisaient recouvrir ;
  /// attendre la fin du ressort laissait un temps mort visible.
  mutating func reset() {
    taskID = nil
  }

  var isCollapsing: Bool { taskID != nil }
}

/// Sélection au mouseDOWN + édition au clic sur une ligne DÉJÀ sélectionnée, en UN SEUL geste, avec
/// le glissement en option (`onDrag`/`onDrop`) pour les pages qui se réordonnent. Sans lui — les
/// archives — c'est un simple clic.
///
/// SURTOUT PAS deux gestes séparés (`.onTapGesture(count: 2)` pour l'édition + `.onTapGesture`
/// pour la sélection) : dès qu'une vue porte un tap double, AppKit RETIENT le tap simple le temps
/// de la fenêtre de double-clic avant de le délivrer. La surbrillance n'arrivait donc qu'une
/// demi-seconde après le clic — c'était toute la lenteur d'« Aujourd'hui », que les pages de liste
/// n'ont jamais eue parce qu'elles fusionnent déjà tout dans leur geste de drag (même structure
/// ici, moins le réordonnancement — cf. `ListPageView.dragGesture`).
struct RowPressGesture: ViewModifier {
  let isSelected: Bool
  let isEditing: Bool
  var onSelect: () -> Void
  var onEdit: () -> Void
  /// Glissement en cours, quand la page en accepte un. Reçoit la translation depuis l'empoignade et
  /// le point d'empoignade lui-même (`startLocation`, constant sur tout le geste) — c'est ce
  /// second point qui permet à `SidebarDrop.isAirborne` de suivre le CURSEUR plutôt que le bord de
  /// la ligne empoignée (cf. `SidebarDrop.grabOffsetX`).
  var onDrag: ((CGSize, CGPoint) -> Void)?
  /// Relâchement après un glissement. N'est PAS appelé pour un simple clic.
  var onDrop: (() -> Void)?

  /// Le seuil qui sépare un clic d'un glissement. Il servait déjà à décider si le relâchement
  /// ouvre l'édition ; c'est le même, et c'est ce qui garantit qu'un geste ne peut pas être les
  /// deux à la fois.
  private static let threshold: CGFloat = 4

  /// Appui en cours (le premier `onChanged` est le mouseDown) et état de sélection d'AVANT cet
  /// appui : c'est lui qui décide si le relâchement ouvre l'édition (renommage façon Finder).
  @State private var pressing = false
  @State private var wasSelected = false

  private func moved(_ translation: CGSize) -> Bool {
    abs(translation.width) > Self.threshold || abs(translation.height) > Self.threshold
  }

  func body(content: Content) -> some View {
    content.gesture(
      // Repère `taskPageSpace` et NON le repère local, qui est celui de la rangée — c'est-à-dire
      // celui que le glissement est en train de déplacer. Mesurer un déplacement dans un repère que
      // ce même déplacement bouge, c'est se mordre la queue : la rangée bouge, donc son repère
      // bouge, donc la translation lue change, donc la rangée rebouge. À l'écran, ça tremble et on
      // n'arrive plus à poser la ligne où on veut.
      //
      // `ListPageView` redéclare ce repère sur sa pile intérieure : le même nom, mais fixe au
      // défilement.
      DragGesture(minimumDistance: 0, coordinateSpace: .named(taskPageSpace))
        .onChanged { value in
          if !pressing {
            pressing = true
            wasSelected = isSelected
            // Empoigner sélectionne, comme sur une page de liste : on voit ce qu'on déplace.
            if !isEditing && !isSelected { onSelect() }
          }
          guard !isEditing, moved(value.translation) else { return }
          onDrag?(value.translation, value.startLocation)
        }
        .onEnded { value in
          pressing = false
          guard !moved(value.translation) else {
            onDrop?()
            return
          }
          guard !isEditing, wasSelected else { return }
          onEdit()
        },
      // En édition, les clics et les sélections de texte appartiennent au champ.
      including: isEditing ? .subviews : .all
    )
  }
}

extension View {
  func rowPressGesture(
    isSelected: Bool, isEditing: Bool, onSelect: @escaping () -> Void,
    onEdit: @escaping () -> Void,
    onDrag: ((CGSize, CGPoint) -> Void)? = nil,
    onDrop: (() -> Void)? = nil
  ) -> some View {
    modifier(
      RowPressGesture(
        isSelected: isSelected, isEditing: isEditing, onSelect: onSelect, onEdit: onEdit,
        onDrag: onDrag, onDrop: onDrop))
  }
}

extension View {
  /// Apparition d'une ligne de tâche : fondu seul, sans scale.
  func taskRowInsertion() -> some View {
    transition(.opacity)
  }

  /// La pilule grise d'une ligne sélectionnée, pour les rangées qui ne sont pas des `TaskRow`
  /// (« À venir », « Archives », qui ont leur propre rendu).
  ///
  /// Le double retrait est volontaire : la pilule déborde de `rowInset` de chaque côté, comme dans
  /// une page de liste, mais la géométrie EXTÉRIEURE de la rangée ne bouge pas d'un point — sans
  /// quoi ajouter la sélection décalerait toute la page de 10 pt vers la droite.
  func taskRowSelection(_ isSelected: Bool) -> some View {
    padding(.horizontal, rowInset)
      .background(
        RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
          .fill(rowSelectionFill)
          .opacity(isSelected ? 1 : 0)
      )
      .padding(.horizontal, -rowInset)
  }
}

// MARK: - Où sont les lignes

/// Le repère dans lequel une page de tâches mesure ses lignes, et dans lequel elle convertit les
/// clics de la fenêtre pour les comparer à elles. Un seul nom : deux repères différents rendraient
/// la comparaison silencieusement fausse (des points justes, dans le mauvais système).
let taskPageSpace = "taskPage"

/// Les cadres des lignes, publiés par chacune en se rendant et reçus par la page.
///
/// Aucune valeur en mémoire ne peut y suppléer : savoir si un clic est tombé À CÔTÉ d'une tâche,
/// ou où ouvrir le trou d'insertion d'un glissement, ce sont des questions de position — donc de
/// mesure. C'est le pendant exact de `TaskPageBlock`, qui répond, lui, à « quelles lignes, dans
/// quel ordre ».
struct TaskRowFrameKey: PreferenceKey {
  static let defaultValue: [TaskRowKey: CGRect] = [:]
  static func reduce(
    value: inout [TaskRowKey: CGRect],
    nextValue: () -> [TaskRowKey: CGRect]
  ) {
    value.merge(nextValue()) { _, new in new }
  }
}

/// Le cadre de la ligne EN VOL, remonté jusqu'à la fenêtre (cf. `View.publishTaskDrag`). Une seule
/// à la fois : un glissement empoigne une rangée, jamais deux — d'où « la première l'emporte »
/// plutôt qu'une fusion.
struct DraggedRowFrameKey: PreferenceKey {
  static let defaultValue: CGRect? = nil
  static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
    value = value ?? nextValue()
  }
}

extension View {
  /// À poser sur CHAQUE ligne d'une page qui utilise `taskPageBase`. Sans elle, la page garde son
  /// clavier mais reste aveugle : le clic dans le vide ne peut pas savoir qu'il est dans le vide.
  func measureTaskRow(_ task: TaskItem) -> some View {
    measureTaskRow(key: .task(task.persistentModelID))
  }

  /// La même mesure pour une ligne qui n'est pas une tâche (le champ « Nouvelle tâche » d'un bloc).
  func measureTaskRow(key: TaskRowKey) -> some View {
    background {
      GeometryReader { proxy in
        Color.clear.preference(
          key: TaskRowFrameKey.self,
          value: [key: proxy.frame(in: .named(taskPageSpace))])
      }
    }
  }
}

// MARK: - Le glissement, vu de la page

extension View {
  /// Ce qu'une rangée porte pendant un glissement : elle suit le curseur si c'est elle qu'on tire,
  /// elle s'écarte sinon.
  ///
  /// Écrit ici et pas dans chaque page. Les quatre modificateurs vont ensemble et leur ORDRE
  /// compte : le plan et l'ombre isolent la ligne tirée du reste, et l'animation ne doit surtout
  /// pas s'appliquer à elle — une ligne qui « rattrape » le curseur avec 0,22 s de retard donne
  /// l'impression que le geste patine.
  ///
  /// `airborne` : la ligne a franchi le bord de la page, c'est le calque qui la représente
  /// (`SidebarDrop.isAirborne`) et la rangée s'efface — sans quitter ni le layout ni le calcul, elle
  /// publie toujours son cadre et le trou reste à sa place. **Sans valeur par défaut**, comme
  /// `reorder` et `newTask` du socle : l'oublier montrerait la rangée ET la pilule, sans un mot.
  func taskRowDragLayer(
    _ reorder: TaskPageReorder, task: TaskItem, airborne: Bool
  ) -> some View {
    taskRowDragLayer(
      reorder, key: .task(task.persistentModelID), style: .task, airborne: airborne,
      lifts: false)
  }

  /// La forme complète, pour une page qui intercale des en-têtes et des champs (la page d'une liste).
  /// `style` et `lifts` viennent de la page, une fois par rendu : lus ici, ils traverseraient
  /// SwiftData à chaque image du geste.
  func taskRowDragLayer(
    _ reorder: TaskPageReorder, key: TaskRowKey, style: TaskRowDragStyle, airborne: Bool,
    lifts: Bool
  ) -> some View {
    modifier(
      TaskRowDragLayer(reorder: reorder, key: key, style: style, airborne: airborne, lifts: lifts))
  }
}

/// Ce qu'est une ligne pour le glissement.
/// - `.task` : suit le curseur, porte une ombre, se range dans la sidebar ;
/// - `.header` : emmène son bloc (ses passagères s'effacent), sans ombre globale — sa pile en porte
///   (`HeaderRow`) — et ne se range pas dans la sidebar : *Déplacer vers…* est son chemin ;
/// - `.field` : le champ « Nouvelle tâche » d'un bloc, masqué pendant tout glissement, mais monté
///   et décalé comme une ligne — retiré, sa hauteur fausserait le trou.
enum TaskRowDragStyle { case task, header, field }

/// Cf. `View.taskRowDragLayer(_:key:style:airborne:lifts:)`.
struct TaskRowDragLayer: ViewModifier {
  let reorder: TaskPageReorder
  let key: TaskRowKey
  let style: TaskRowDragStyle
  let airborne: Bool
  /// La ligne tirée se soulève (1,03×), autour du point empoigné. Seule la page d'une liste le fait.
  let lifts: Bool

  /// Le décalage se lit ICI, dans le corps du modificateur — **jamais dans celui de la page**.
  /// C'est toute la différence entre un glisser à 23 Hz et un glisser fluide : le corps d'une page
  /// construit ses 22 rangées, celui-ci n'applique qu'un `.offset`. `content` est un jeton opaque,
  /// donc `TaskRow.body` n'est pas rejoué (cf. l'en-tête de `TaskPageReorder`).
  func body(content: Content) -> some View {
    let grabbed = reorder.isGrabbed(key)
    let carried = reorder.carries(key)
    // Une passagère d'un bloc tiré : elle se replie dans son en-tête (cf. `BlockTargeting`).
    let folding = carried && !grabbed
    let hidden = (grabbed && airborne) || folding || (style == .field && reorder.isDragging)
    let offset = reorder.offsets()[key] ?? .zero
    // Une ligne qui ATTERRIT (cf. `TaskPageReorder.land`) reste au-dessus des autres et garde son
    // ombre jusqu'à sa place : les perdre au relâchement la ferait glisser sous ses voisines.
    let landing = reorder.landing
    let lifted = grabbed || landing?.lifted == key
    let shadowed = lifted && style == .task
    let anchor = (lifts && grabbed ? reorder.grabFraction : nil).map { UnitPoint(x: $0.x, y: $0.y) }
    return
      content
      // AVANT le décalage, et c'est tout le sujet : voir `publishTaskDrag`.
      .publishTaskDrag(lifted: grabbed && style == .task)
      // `opacity` et pas un retrait de l'arbre : une rangée démontée ne publierait plus son cadre,
      // donc le calque perdrait sa position à l'instant même où il en prend la relève.
      .opacity(hidden ? 0 : 1)
      .offset(offset)
      .scaleEffect(lifts && grabbed ? 1.03 : 1, anchor: anchor ?? .center)
      .zIndex(carried || landing?.offsets[key] != nil ? 1 : 0)
      .shadow(
        color: .black.opacity(shadowed ? 0.22 : 0), radius: shadowed ? 10 : 0, y: shadowed ? 5 : 0
      )
      .animation(grabbed ? nil : taskDrop, value: offset)
  }
}

extension View {
  /// Dire à la FENÊTRE où en est la ligne qu'on tire : c'est ce qui permet de la ranger dans la
  /// barre latérale, et de l'y voir pendant qu'on l'y emmène.
  ///
  /// **À poser AVANT le `.offset`, jamais après**, et l'inverse ne se voit pas à la compilation.
  /// Posée après, la mesure devient le FRÈRE de la ligne décalée au lieu d'en être un descendant ;
  /// or `.offset` est un effet de RENDU, qui ne déplace pas la position de layout — le frère reste
  /// donc calé sur la place de repos et publie un cadre parfaitement immobile. Essayé : le calque
  /// n'apparaissait jamais et aucune ligne ne s'allumait, sans un mot nulle part. Sous l'offset,
  /// `frame(in:)` inclut le décalage : c'est le gel des cadres de `TaskPageReorder` vu de l'autre
  /// côté — là c'est le piège, ici c'est le mécanisme.
  ///
  /// En `.global` : c'est le seul repère qu'une page et la sidebar partagent, chacune mesurant dans
  /// le sien. Et par une préférence plutôt qu'une écriture directe, parce que la valeur doit
  /// remonter jusqu'à `ContentView`, seul ancêtre commun des deux colonnes.
  ///
  /// Interne, pas privée : `ListPageView` a son propre moteur de glissement mais range dans la
  /// sidebar comme les autres — c'est le MÊME calque, pas un second.
  func publishTaskDrag(lifted: Bool) -> some View {
    background {
      if lifted {
        GeometryReader { proxy in
          Color.clear.preference(key: DraggedRowFrameKey.self, value: proxy.frame(in: .global))
        }
      }
    }
  }

  /// Le trou d'insertion, DERRIÈRE la page : il n'est donc visible que dans le vide ouvert par
  /// l'écartement des voisines. Sans lui, aucun repère de dépôt — et l'écartement silencieux se
  /// lit comme une saccade.
  /// Même règle que `TaskRowDragLayer`, d'où le passage par un `ViewModifier` : le rectangle du
  /// trou se lit dans le corps de CELUI-CI, pas dans celui de la page — sinon la page se rejoue à
  /// chaque image du geste et tout le bénéfice tombe.
  func taskReorderPlaceholder(_ reorder: TaskPageReorder) -> some View {
    modifier(TaskReorderPlaceholder(reorder: reorder))
  }

  /// La même chose à partir d'un rectangle déjà calculé — `ListPageView` a son propre moteur de
  /// glissement et son propre calcul du trou, mais il n'y a aucune raison qu'il le DESSINE
  /// autrement. Le trou avait déjà divergé une fois par ce chemin-là.
  ///
  /// **Le trou se dessine à la PILULE, pas au CADRE de la rangée.** Une rangée porte son retrait
  /// gauche HORS de son fond : le cadre mesuré déborde donc à gauche de ce qu'on voit d'elle. Tâche
  /// comme en-tête, cette pilule commence sur `taskContentColumn`. À droite il n'y a rien à retirer :
  /// elle va jusqu'au bord.
  func taskReorderPlaceholder(_ hole: CGRect?) -> some View {
    background(alignment: .topLeading) {
      if let hole {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color.primary.opacity(0.06))
          .frame(width: max(hole.width - taskContentColumn, 0), height: hole.height)
          .offset(x: hole.minX + taskContentColumn, y: hole.minY)
          .allowsHitTesting(false)
      }
    }
  }
}

/// Cf. `View.taskReorderPlaceholder(_:)`.
struct TaskReorderPlaceholder: ViewModifier {
  let reorder: TaskPageReorder

  func body(content: Content) -> some View {
    content.taskReorderPlaceholder(reorder.placeholder())
  }
}

/// Le relâchement, écrit une fois pour toutes les pages. Deux règles y sont enfermées, et chacune
/// s'est déjà payée à l'écran :
///
/// - **lire le plan AVANT de désarmer** — il se déduit de l'état du geste, qui n'existe plus après ;
/// - **l'ordre écrit et les décalages ne s'animent jamais l'un contre l'autre.** Une ligne
///   atterrit en deux temps (`TaskPageReorder.land`) : la pile change SANS animation sous des
///   décalages qui compensent exactement, puis seuls ces décalages s'animent vers zéro. Faire
///   glisser la pile pendant que le décalage revient — la version d'avant, en une transaction —
///   rebondissait au vrai geste : la rangée repartait vers son ancienne place avant de revenir.
///   Un BLOC garde la transaction unique : il se redéplie en atterrissant.
///
/// `write` reçoit l'ordre obtenu ; ce qu'on en persiste appartient à la page (renuméroter un rang,
/// et sur « Tâches » rattacher la tâche à la liste où elle a atterri).
///
/// **Un dépôt sur la barre latérale l'emporte sur le réordonnancement**, et les deux s'excluent :
/// une tâche lâchée sur une liste part dans cette liste, point — écrire aussi son rang dans la page
/// qu'elle quitte ne veut rien dire. Le geste est le même des deux côtés (cf. `SidebarDrop`), c'est
/// donc ici, à l'endroit unique où il se termine, que la question se tranche — et pas dans chacune
/// des trois pages qui glissent.
///
/// Les sous-tâches repliées pour le geste se rouvrent DANS la transaction (cf.
/// `TaskDragCollapse.reset`).
@MainActor
func dropTaskDrag(
  _ reorder: TaskPageReorder, onto filing: SidebarDrop, lists: [TodoList],
  in context: ModelContext, collapse: Binding<TaskDragCollapse>, write: ([TaskItem]) -> Void
) {
  let ordered = reorder.dropped()
  let dragged = reorder.draggedTask
  // Lue AVANT de désarmer, comme l'ordre, et pour la même raison.
  let filed = filing.drop(in: lists, context: context)
  // Le cas courant — une ligne reposée dans la page — atterrit en deux temps (cf.
  // `TaskPageReorder.land`) : l'ordre s'écrit SANS animation, sous des décalages qui ne laissent
  // rien bouger à l'écran, puis ces seuls décalages glissent à zéro au tour suivant, une fois la
  // nouvelle pile rendue. Fait dans la même passe, le glissement partirait de l'ancienne pile.
  if filed == nil, let ordered {
    var instant = Transaction()
    instant.disablesAnimations = true
    let landed = withTransaction(instant) {
      guard reorder.land() else { return false }
      write(ordered)
      return true
    }
    if landed {
      DispatchQueue.main.async {
        withAnimation(taskDrop) {
          reorder.settle()
          collapse.wrappedValue.reset()
        }
      }
      return
    }
  }
  withAnimation(taskDrop) {
    if let filed, let dragged {
      dragged.file(to: filed, in: context)
      context.saveWhenSettled()
    } else if let ordered {
      write(ordered)
    }
    reorder.end()
    collapse.wrappedValue.reset()
  }
}

/// Rouvre les sous-tâches repliées quand le geste s'est arrêté entre le repli et l'empoignade :
/// aucun glissement armé, donc pas de transaction de dépôt pour les rouvrir (cf.
/// `TaskDragCollapse.reset`).
@MainActor
func reopenAfterDrag(_ collapse: Binding<TaskDragCollapse>) {
  guard collapse.wrappedValue.isCollapsing else { return }
  withAnimation(disclosureFlow) { collapse.wrappedValue.reset() }
}

// MARK: - Le socle commun d'une page de tâches

/// Ce que TOUTE page de tâches doit savoir faire, posé une fois.
///
/// Historiquement, chaque page recevait ses gestes au coup par coup : la page d'une liste avait ⌫,
/// le glisser et le clic dans le vide ; « Aujourd'hui » et « Tâches » n'avaient rien. La même
/// touche donnait donc des résultats différents d'un onglet à l'autre, sans qu'aucune règle ne le
/// justifie.
///
/// La règle est désormais l'inverse : **une base unique, puis des contraintes ajoutées au cas par
/// cas**. Une page qui ne sait pas supprimer passe une action qui ne fait rien — elle ne fait pas
/// DISPARAÎTRE le geste.
///
/// ## Le clic dans le vide
///
/// Un fond transparent posé derrière la page NE MARCHE PAS, et c'est écrit noir sur blanc dans
/// l'en-tête de `LeftClickOutsideObserver` : le ScrollView capte les clics de toute sa surface, et
/// un fond de contenu ne couvre de toute façon ni les marges (`gutter`) ni le vide sous la dernière
/// ligne. Essayé deux fois, rejeté deux fois.
///
/// La réponse qui marche est celle de la page d'une liste : un moniteur qui voit TOUS les clics de
/// la fenêtre, et les cadres des lignes pour trancher. Ici les cadres arrivent d'eux-mêmes
/// (`TaskRowFrameKey`), et une page qui ne les publie pas garde simplement son clavier — le socle
/// reste inerte plutôt que de relâcher la sélection au moindre clic, faute de savoir où sont les
/// lignes.
struct TaskPageBase: ViewModifier {
  @Environment(\.modelContext) private var modelContext
  @Binding var focus: TaskFocus
  /// Les pans que la page AFFICHE, dans l'ordre où elle les rend — pas un ordre de lignes recopié
  /// à la main (cf. `TaskPageBlock`, qui dit pourquoi la nuance a coûté cher). L'aplatissement est
  /// à nous : une page ne peut plus oublier de sauter une section repliée.
  let blocks: () -> [TaskPageBlock]
  let delete: (TaskItem) -> Void

  /// Le glissement de la page, quand elle en accepte un. Il porte AUSSI les cadres des lignes :
  /// une seule mesure pour les deux usages (savoir si un clic est tombé à côté, savoir où une ligne
  /// tirée peut se poser).
  ///
  /// Deux stockages séparés ont coûté cher : celui-ci gèle ses cadres pendant un geste, l'autre non.
  /// Or `frame(in:)` inclut le `.offset` des lignes tirées — le second se réécrivait donc à chaque
  /// image, ce qui relançait un rendu, qui redéplaçait les lignes, qui réécrivait les cadres. La
  /// boucle exacte que `ListPageView` documente depuis toujours, et le glisser saccadé qu'on a mis
  /// deux fois sur le dos du reste.
  /// `nil` = cette page ne se réordonne pas. **Sans valeur par défaut, et c'est délibéré** :
  /// l'oubli de ce branchement compilait sans un mot et le glissement ne recevait aucun cadre. Une
  /// page doit se prononcer — c'est la même règle que la closure `rows` d'avant, dont l'oubli
  /// silencieux est à l'origine de tout ce chantier.
  var reorder: TaskPageReorder?

  /// ⌘N sur cette page, ou `nil` si elle ne sait pas créer de tâche (« À venir », « Archives »).
  ///
  /// **Sans valeur par défaut, pour la même raison que `reorder`** : l'omission compilerait sans un
  /// mot et rendrait la touche muette sur une page qui, elle, sait créer. Les pages se prononcent.
  ///
  /// `nil` ne veut pas dire « laisse passer la touche » : ⌘N ne doit RIEN faire là où il n'y a rien
  /// à créer. Ce qu'il faisait avant — ouvrir un onglet — venait du *Nouvelle fenêtre* d'office de
  /// `WindowGroup`, retiré dans `TodayApp.commands`. Une page sans création n'a donc rien à porter.
  ///
  /// Une `MenuAction` et pas une fermeture nue : c'est la PAGE qui doit nommer son action, le socle
  /// ne sait pas laquelle il coiffe. Un `id` fabriqué ici serait le même pour toutes les pages, et
  /// c'est exactement le bug que `MenuAction` documente — la première page publiée gardait ⌘N.
  let newTask: MenuAction?

  /// Le socle installe-t-il SES moniteurs de clic (dans le vide, clic droit) ? Faux pour une page qui
  /// installe les siens : la page d'une liste mesure ses lignes dans son propre repère
  /// (`RowFrameKey`) et ne publie jamais `TaskRowFrameKey` — les cadres du socle y restent vides, ses
  /// deux moniteurs ne feraient donc RIEN, mais verraient chaque clic de la fenêtre pour rien.
  ///
  /// **Sans valeur par défaut, pour la même raison que `reorder` et `newTask`** : activer par oubli
  /// double les moniteurs, désactiver par oubli rend le clic dans le vide muet.
  let locatesClicks: Bool

  /// Le repli de secours pour une page SANS glissement (« À venir », « Archives », une liste) : elle
  /// n'a pas de `TaskPageReorder` à elle, mais elle a droit au clic dans le vide.
  @State private var ownFrames: [TaskRowKey: CGRect] = [:]

  private var rowFrames: [TaskRowKey: CGRect] {
    reorder?.frames ?? ownFrames
  }

  private var rows: [TaskItem] { blocks().displayedRows }

  /// Clic droit sur une tâche → la sélectionne.
  private func selectAtRightClick(_ point: CGPoint) {
    guard
      let task = rows.first(where: {
        rowFrames[.task($0.persistentModelID)]?.contains(point) == true
      })
    else { return }
    withAnimation(taskSelectFade) { focus.select(task) }
  }

  /// Un clic quelque part dans la fenêtre : hors de toute ligne, il relâche la sélection.
  ///
  /// La garde `isIdle` n'est pas une optimisation. Ce moniteur voit TOUS les `mouseDown` de la
  /// fenêtre — sidebar, barre du bas, bouton des réglages compris. Sans elle, chaque appui rejouait
  /// une transaction animée, donc une résignation de premier répondeur ENTRE le mouseDown et le
  /// mouseUp du contrôle visé : le contrôle perdait le suivi de son propre clic et il fallait
  /// cliquer deux fois (cf. la même garde dans `ListPageView.dismissSelectionIfOutside`).
  private func releaseSelectionIfOutside(_ point: CGPoint) {
    guard !focus.isIdle, !rowFrames.isEmpty else { return }
    guard !rowFrames.values.contains(where: { $0.contains(point) }) else { return }
    withAnimation(taskFlow) { focus.dismiss() }
  }

  func body(content: Content) -> some View {
    content
      // Le repère de `measureTaskRow` et celui du moniteur, posés au MÊME endroit : c'est la seule
      // façon que les points comparés soient dans le même monde. Ici le socle coiffe le ScrollView,
      // donc le repère est celui de la FENÊTRE de défilement — et c'est bien celui qu'il faut : la
      // vue AppKit du moniteur est un fond de ce même ScrollView, ses clics arrivent déjà là-dedans.
      //
      // ponytail: les cadres suivent donc le défilement et sont republiés en défilant. Coût réel
      // mesurable seulement si une page devient longue ; le jour où ça se sent, mesurer dans le
      // repère du CONTENU (invariant au défilement, comme le fait `ListPageView`) et convertir le
      // point du clic.
      .coordinateSpace(name: taskPageSpace)
      .onPreferenceChange(TaskRowFrameKey.self) { frames in
        guard let reorder else {
          // Test d'égalité, pour la raison que la ligne du dessous énonce déjà : réécrire une
          // valeur identique invalide la vue quand même. Le repli sans glissement n'avait pas ce
          // garde-fou — donc les pages qui l'utilisent (une liste, « À venir », « Archives ») se
          // réinvalidaient à chaque mise en page, en continu, sans que rien ne bouge à l'écran.
          guard ownFrames != frames else { return }
          ownFrames = frames
          return
        }
        // GEL. Pas seulement « on ignore la valeur » : on n'ÉCRIT pas. Une écriture, même d'une
        // valeur identique, invalide les lecteurs de l'état observé — et c'est l'invalidation qui
        // boucle (cf. `TaskPageReorder.measured`, qui porte la même garde).
        guard !reorder.isDragging else { return }
        reorder.measured(frames)
      }
      .background {
        if locatesClicks {
          LeftClickOutsideObserver(onClick: releaseSelectionIfOutside)
        }
      }
      .background {
        if locatesClicks {
          RightClickObserver(onRightClick: selectAtRightClick)
        }
      }
      // Une tâche restée VIDE quand son édition se referme s'en va (cf. `TaskItem.isBlank`).
      //
      // Posé sur la SORTIE d'édition, et pas dans les `endEditing` des pages : elles ne sont qu'un
      // des chemins. Échap et le clic dans le vide appellent `focus.dismiss()` directement, et
      // cliquer une autre ligne bascule l'édition sans passer par elles non plus. Trois façons de
      // laisser un déchet, dont deux qu'un correctif posé sur `endEditing` aurait manquées.
      //
      // On regarde ce qui n'est PLUS édité (`previous`) : la tâche existe encore à cet instant,
      // c'est justement ce qui permet de la lire avant de trancher.
      //
      // Et toute AUTRE fin d'édition enregistre, au même endroit et pour la même raison : c'est la
      // fin du geste « éditer » (titre, notes, sous-tâches), et la laisser à l'autosave le faisait
      // tomber 0 à 20 s plus tard, au milieu du geste suivant (cf. `ModelContext+Edits`).
      .onChange(of: focus.editing) { previous, _ in
        guard let previous else { return }
        if let abandoned = rows.first(where: { $0.persistentModelID == previous }),
          abandoned.isBlank
        {
          delete(abandoned)
        } else {
          modelContext.saveWhenSettled()
        }
      }
      // ⌘N appartient au menu *Fichier* (cf. `MainMenuCommands`), qui le porte pour les cinq pages
      // d'un coup — c'est ce socle qui publie l'action. Un moniteur `NSEvent` vivait ici : il
      // marchait, mais aucun menu ne disait que la touche existait, et une page sans création
      // avalait la frappe en silence au lieu de la GRISER. `nil` se lit maintenant à l'écran.
      .focusedSceneValue(\.newTask, newTask)
      // Échap referme la carte d'édition depuis N'IMPORTE OÙ — plus seulement titre focalisé, et
      // sur les cinq pages comme sur celle d'une liste. L'ordre face aux panneaux et à la
      // recherche est celui d'`EscapeRouter`.
      .escapeHandler(.editing, isActive: focus.editing != nil) {
        withAnimation(taskFlow) { focus.dismiss() }
      }
      // Une ligne qui apparaît ou disparaît SANS que ce soit nous qui l'ayons décidé. C'est le cas
      // de ⌘Z : l'annulation part du menu *Édition*, traverse la chaîne des répondeurs et arrive
      // dans SwiftData sans passer par une seule de nos méthodes — donc sans le `withAnimation`
      // que chacune d'elles ouvre. La tâche ressuscitée apparaissait d'un coup, sèche.
      //
      // Le nombre de lignes PORTÉES suffit à repérer ces cas : il ne bouge que si une tâche entre
      // ou sort. Pas le nombre de lignes affichées — celui-là tombe aussi quand on replie une
      // section, ce qui aurait mis un ressort sur chaque dépliant. Un glisser ou une frappe n'y
      // touchent pas ; et quand un geste à NOUS le fait bouger (créer, supprimer, cocher sur une
      // page qui masque les cochées), son propre `withAnimation` ouvre déjà la même courbe.
      .animation(taskInsert, value: blocks().carriedRowCount)
      .background(
        TaskKeyMonitor(
          isActive: { focus.editing == nil },
          onDelete: {
            guard let target = rows.first(where: { focus.isSelected($0) }) else { return false }
            delete(target)
            return true
          },
          onMove: { offset in
            // Le déplacement se calcule sur une COPIE, et on n'écrit que si elle a bougé. Écrire
            // puis relire le `@Binding` pour savoir si ça a marché — ce que faisait la version
            // précédente — dépendait du moment où SwiftUI applique l'écriture ; depuis un moniteur
            // NSEvent, elle n'est pas forcément visible à la relecture qui suit. Résultat : la
            // touche était rendue à la fenêtre au lieu d'agir, et il fallait insister.
            var moved = focus
            moved.moveSelection(by: offset, in: rows)
            if moved != focus { withAnimation(taskSelectFade) { focus = moved } }

            // Consommée dès qu'il y a des lignes à parcourir, MÊME si la sélection n'a pas bougé :
            // au bord de la liste, ↑/↓ ne font rien et ne doivent rien faire d'autre — ni défiler,
            // ni déplacer le focus AppKit. C'est le comportement du Finder et de Mail. Sans lignes,
            // la touche repart intacte : la page n'a rien à en faire.
            return !rows.isEmpty
          }
        )
      )
      // EN DERNIER, et l'ordre compte : l'hôte pose sa présence dans l'environnement de tout ce qui
      // précède — les moniteurs ci-dessus et ceux d'une page qui a les siens — pour qu'ils se
      // taisent tant qu'un panneau est ouvert, et dessine le panneau par-dessus la page entière,
      // hors du `ScrollView` qui le rognerait (cf. `PagePanel.swift`).
      .modifier(PagePanelHost())
  }
}

extension View {
  func taskPageBase(
    focus: Binding<TaskFocus>,
    blocks: @escaping () -> [TaskPageBlock],
    delete: @escaping (TaskItem) -> Void,
    reorder: TaskPageReorder?,
    newTask: MenuAction?,
    locatesClicks: Bool
  ) -> some View {
    modifier(
      TaskPageBase(
        focus: focus, blocks: blocks, delete: delete, reorder: reorder, newTask: newTask,
        locatesClicks: locatesClicks))
  }
}

extension Binding where Value: Equatable & Sendable {
  /// N'écrit que ce qui CHANGE. Un champ qui prend le focus réécrit sa valeur à l'identique, et le
  /// setter d'un `@Model` ne compare rien : l'objet devient « modifié », l'autosave part 0 à 20 s
  /// plus tard — souvent en plein geste suivant — et relance tous les `@Query`, la sidebar et la
  /// synchro. Mesuré le 29 octobre 2026 : ouverture d'une carte 28,8 → 15,1 ms, enregistrements
  /// fantômes 3 → 1 sur 20 gestes. Toute liaison d'un champ à un `@Model` passe par ici.
  var changesOnly: Binding<Value> {
    Binding(
      get: { wrappedValue },
      set: { newValue, transaction in
        guard newValue != wrappedValue else { return }
        self.transaction(transaction).wrappedValue = newValue
      })
  }
}
