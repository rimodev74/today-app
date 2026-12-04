import Foundation
import Observation
import SwiftData

/// Le glissement en cours sur une page de tâches : où sont les lignes, laquelle est empoignée, de
/// combien elle a bougé — et tout ce qui s'en déduit.
///
/// Un état de vue qui vit dans le `@State` de la page. C'est le pendant de `TaskFocus` pour le
/// geste de la souris, et la même raison d'être — trois pages tenaient sinon les mêmes quatre
/// `@State` nus, avec les mêmes cinq transitions recopiées.
///
/// ## Pourquoi une CLASSE observée, et pas une valeur comme `TaskFocus`
///
/// Parce que sa translation change à chaque image, et qu'une valeur dans un `@State` invalide le
/// corps de sa page à chaque écriture. Or ce corps construit TOUTES les rangées : à chaque image
/// du geste, les 22 `TaskRow` d'« Aujourd'hui » étaient reconstruites — menu contextuel compris —
/// puis remises en page. **43,7 ms par image, soit 23 Hz** (mesuré le 19 septembre 2026, banc de
/// glissement rejoué sans souris). Et c'est ce qui faisait REVENIR le défaut à chaque
/// fonctionnalité : tout ce qu'on ajoutait à la page ou à la rangée tombait dans le chemin de
/// l'image.
///
/// Observée, elle n'invalide que ce qui la LIT — c'est-à-dire le seul modificateur qui applique le
/// décalage d'une rangée (`taskRowDragLayer`) et celui qui dessine le trou
/// (`taskReorderPlaceholder`). Le corps de la page ne la lit plus du tout, donc il ne se rejoue
/// plus pendant un geste, donc `TaskRow.body` non plus. **Règle à tenir : aucune page ne lit une
/// propriété de ce type depuis son `body`** — elle passe la référence, et les modificateurs lisent.
///
/// `TaskFocus`, lui, reste une valeur : il change une fois par clic, pas 120 fois par seconde.
///
/// ## Ce qu'il ne calcule pas lui-même
///
/// L'arithmétique du réordonnancement est dans `Reorder.swift` (`ReorderTarget`, `ReorderLayout`),
/// déjà écrite et déjà vérifiée pour la page d'une liste et la sidebar. Ce type ne fait que la
/// nourrir : il n'y a pas deux façons de calculer un trou d'insertion dans cette app.
///
/// ## Ce qu'il ne décide pas
///
/// Ce qu'on ÉCRIT au relâchement ne le regarde pas. Il rend l'ordre obtenu (`dropped(in:)`) ; à la
/// page d'en tirer sa règle — renuméroter `smartOrder`, et sur « Tâches » rattacher la tâche à la
/// liste où elle a atterri. C'est la même frontière que celle posée en tête de `Reorder.swift`.
@MainActor @Observable
final class TaskPageReorder {
  /// Cadres des lignes dans le repère `taskPageSpace`, publiés par `measureTaskRow`.
  ///
  /// Clés en `TaskRowKey` et non en identités de tâche : une page peut intercaler des rangées qui
  /// ne sont pas des tâches (le champ « Nouvelle tâche » d'un bloc) et qui occupent pourtant de la
  /// hauteur. Les pages qui n'ont que des tâches n'émettent que des `.task`.
  private(set) var frames: [TaskRowKey: CGRect] = [:]

  /// Ce qui VOYAGE : la ligne empoignée, et ce qu'elle emporte.
  ///
  /// Une tâche voyage seule ; une EN-TÊTE de section emporte tout son bloc. C'est la seule chose
  /// que la page d'une liste savait faire et que ce moteur ignorait — au prix d'un second moteur
  /// entier, écrit à côté, qui a fini par diverger sur des sujets sans rapport (son conteneur, ses
  /// lectures SwiftData). D'où la généralisation ici plutôt qu'une troisième implémentation.
  ///
  /// **Le PREMIER élément est celui qui suit le curseur** : c'est lui qu'on mesure, lui dont le
  /// créneau sert de pivot, et lui dont la hauteur est l'unité d'écartement. Les suivants ne font
  /// que l'accompagner. Ils doivent être CONTIGUS dans `rows` — `ReorderLayout` suppose que la
  /// place laissée par le groupe est d'un seul tenant.
  private(set) var dragged: [PersistentIdentifier] = []

  /// La ligne empoignée — celle qui suit le curseur.
  var dragging: PersistentIdentifier? { dragged.first }
  /// Translation du geste en cours, depuis l'empoignade.
  private(set) var translation: CGSize = .zero
  /// La séquence de lignes FIGÉE à l'empoignade, pour le CALCUL.
  ///
  /// Une vue intelligente ne stocke pas son ordre : elle le recalcule (filtre, tri, regroupement) à
  /// chaque rendu, donc à chaque image du geste. Le calcul s'appuie donc sur cette copie, prise une
  /// fois, et pas sur une liste qui pourrait changer sous lui — exactement comme les CADRES sont
  /// gelés, et pour la même raison.
  ///
  /// Ce que la page RÉAFFICHE, en revanche, reste sa séquence vivante : rendre celle-ci pendant le
  /// geste puis rebasculer sur celle-là au relâchement ferait deux mouvements simultanés, et la
  /// rangée déposée partirait à l'opposé avant de revenir.
  private(set) var rows: [TaskItem] = []

  /// La séquence PHYSIQUE figée à l'empoignade : TOUT ce qui occupe de la hauteur, dans l'ordre
  /// d'affichage — les tâches et les rangées « Nouvelle tâche ».
  ///
  /// Vide = la page n'a que des tâches, et les deux mises en page se confondent. C'est le cas des
  /// quatre pages intelligentes ; seule la page d'une liste intercale des champs.
  private(set) var physicalRows: [TaskRowKey] = []

  /// Comment viser quand ce qui voyage est un BLOC et non une ligne. `nil` = visée ligne à ligne.
  private(set) var blockTargeting: BlockTargeting?

  /// Ce que le trou retire en haut et en bas du cadre de la ligne tirée. Une EN-TÊTE porte ses
  /// marges HORS de sa pilule (`HeaderRow.topInset`/`bottomInset`) : un trou à la hauteur de sa
  /// rangée serait plus grand que ce qu'on transporte. Zéro pour une tâche, qui les porte dedans.
  struct HoleInset: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
  }
  private(set) var holeInset = HoleInset()

  /// Le point empoigné, dans le repère des cadres — l'ancre du soulevé d'une page qui en a un. Figé
  /// à l'empoignade, comme le reste.
  private(set) var grabPoint: CGPoint?

  /// Où tombe le point empoigné dans la ligne tirée, en fractions de sa taille (0…1). Agrandir
  /// autour de LUI le laisse fixe sous le curseur ; autour du centre, il dériverait.
  var grabFraction: CGPoint? {
    guard let grabPoint, let dragging, let f = frames[.task(dragging)], f.width > 0, f.height > 0
    else { return nil }
    return CGPoint(x: (grabPoint.x - f.minX) / f.width, y: (grabPoint.y - f.minY) / f.height)
  }

  /// Les mêmes questions que `isDragging(_:)`/`carries(_:)`, par clé de ligne : un champ
  /// « Nouvelle tâche » n'est jamais tiré ni emporté.
  func isGrabbed(_ key: TaskRowKey) -> Bool { dragging.map(TaskRowKey.task) == key }
  func carries(_ key: TaskRowKey) -> Bool {
    guard case .task(let id) = key else { return false }
    return dragged.contains(id)
  }

  /// La visée d'un groupe qui voyage REPLIÉ — une en-tête de section et son bloc.
  ///
  /// Deux différences avec une ligne seule, et elles vont ensemble :
  ///
  /// - **on se pose au DÉBUT d'un bloc, jamais au milieu.** Un bloc est un tout ; l'insérer entre
  ///   deux tâches d'un autre bloc ne veut rien dire. Même politique que le glisser d'un projet
  ///   dans la barre latérale, d'où `ReorderTarget.byBlockStart`, partagé avec elle ;
  /// - **le bloc se REPLIE sous le curseur** : ses tâches s'estompent, il ne reste que l'en-tête.
  ///   Tout ce qui était sous lui remonte d'autant (`collapse`), et les centres des blocs candidats
  ///   doivent être corrigés de ce repli — sinon on vise le mauvais bloc dès qu'on descend.
  ///
  /// **L'énumération des blocs appartient à la PAGE**, pas au moteur : lui ne connaît qu'une
  /// séquence de lignes, elle seule sait ce qui fait un bloc. C'est la frontière posée en tête de
  /// `Reorder.swift` — l'arithmétique est commune, la règle métier ne l'est pas.
  struct BlockTargeting {
    /// Le début d'un bloc candidat : son rang dans la séquence des tâches restantes, et le centre
    /// de son pavé au repos, DÉJÀ corrigé du repli par la page.
    struct Candidate {
      let insert: Int
      let center: CGFloat
    }

    let candidates: [Candidate]
    /// Hauteur que le groupe perd en se repliant. 0 s'il ne se replie pas.
    let collapse: CGFloat

    /// Les candidats d'un bloc tiré, calculés depuis les cadres de repos — la partie de la visée
    /// qui vivait dans `ListPageView` (`headerInsert`, `blockDelta`, `groupRect`).
    ///
    /// `blocks` : les lignes AFFICHÉES de chaque bloc (en-tête d'abord), dans l'ordre. `others` :
    /// la séquence des tâches restantes, ARCHIVÉES COMPRISES — le rang d'un bloc s'y lit par
    /// identité, jamais par cumul de lignes visibles (cumuler oubliait les cochées masquées et
    /// posait l'en-tête trop haut). `fieldHeight` : le champ « Nouvelle tâche » du bloc tiré, qui
    /// disparaît avec lui.
    static func make(
      blocks: [[PersistentIdentifier]], dragged: Int, others: [PersistentIdentifier],
      frames: [TaskRowKey: CGRect], fieldHeight: CGFloat
    ) -> BlockTargeting? {
      func rect(_ ids: [PersistentIdentifier]) -> CGRect? {
        let found = ids.compactMap { frames[.task($0)] }
        guard let first = found.first else { return nil }
        let minY = found.map(\.minY).min() ?? 0
        let maxY = found.map(\.maxY).max() ?? 0
        return CGRect(x: first.minX, y: minY, width: first.width, height: maxY - minY)
      }
      guard blocks.indices.contains(dragged), let header = blocks[dragged].first,
        let headerFrame = frames[.task(header)], let whole = rect(blocks[dragged])
      else { return nil }
      let collapse = whole.height - headerFrame.height + fieldHeight
      var candidates: [Candidate] = []
      for (index, block) in blocks.enumerated() where index != dragged {
        guard let r = rect(block), let first = block.first else { continue }
        let insert = others.firstIndex(of: first) ?? others.count
        // Un bloc est tout au-dessus ou tout au-dessous du bloc tiré : celui du dessous a déjà
        // remonté du repli.
        candidates.append(
          Candidate(insert: insert, center: r.midY - (index > dragged ? collapse : 0)))
      }
      return BlockTargeting(candidates: candidates, collapse: collapse)
    }
  }

  /// Le numéro de la mise en page courante. **C'est la SEULE chose qu'une vue observe de ce
  /// type** : tout le reste se déduit, et un compteur unique évite d'abonner chaque rangée aux six
  /// stockages qui la composent.
  ///
  /// Il monte à chaque mutation qui change vraiment quelque chose, et il sert de clé au cache
  /// ci-dessous — une image, un calcul.
  private(set) var revision = 0

  /// Les décalages de l'image courante, calculés une fois et redemandés par chaque rangée.
  ///
  /// `@ObservationIgnored` : il est ÉCRIT pendant la lecture d'un `body` (la première rangée qui
  /// demande son décalage le remplit). Observé, ce serait « Modifying state during view update »
  /// à chaque image.
  @ObservationIgnored private var cache: (revision: Int, offsets: [TaskRowKey: CGSize])?

  private func bump() {
    revision &+= 1
    cache = nil
  }

  init() {}

  var isDragging: Bool { !dragged.isEmpty }

  /// L'ATTERRISSAGE : le geste est fini, l'ordre est écrit, mais les lignes tirées ne sont pas
  /// encore à leur place — elles y glissent, par leur seul décalage (cf. `land()`).
  struct Landing: Equatable {
    var offsets: [TaskRowKey: CGSize]
    /// La ligne qui suivait le curseur : elle garde son ombre et son plan le temps d'atterrir.
    var lifted: TaskRowKey
  }
  private(set) var landing: Landing?

  /// Passe du glissement à l'atterrissage, et rend `false` quand il n'y en a pas (bloc, ligne non
  /// mesurée) — l'appelant retombe alors sur le relâchement d'un seul tenant.
  ///
  /// **Pourquoi pas une seule transaction animée.** Au relâchement, une ligne bougeait par DEUX
  /// animations censées s'annuler : son décalage revenait à zéro pendant que sa place dans la pile
  /// changeait d'autant. Filmé à 60 i/s le 4 décembre 2026 au vrai geste souris, elles ne
  /// s'annulaient pas : la ligne lâchée remontait de ~18 pt vers sa place d'origine avant de
  /// redescendre à la nouvelle — le « rebond ». Le même code rejoué sans souris ne le faisait pas.
  ///
  /// D'où l'inverse : la pile change de place SANS animation, et chaque ligne tirée reçoit le
  /// décalage qui la laisse exactement où on la voit (sa translation, moins le chemin que la pile
  /// vient de lui faire faire). Les voisines n'ont rien à recevoir : leur écartement valait déjà
  /// leur nouvelle place. Puis `settle()`, animé, ramène ces seuls décalages à zéro — une
  /// animation, plus rien à accorder.
  ///
  /// Pas pour un BLOC : il voyage replié et se redéplie en atterrissant, sa place finale n'est pas
  /// celle du trou.
  func land() -> Bool {
    guard blockTargeting == nil, let dragging, let frame = frames[.task(dragging)],
      let layout = rowLayout(),
      let top = layout.placeholderTop(frames: frames, draggedTop: frame.minY)
    else { return false }
    let travel = CGSize(
      width: translation.width, height: translation.height - (top - frame.minY))
    let keys = dragged.map(TaskRowKey.task)
    let lifted = TaskRowKey.task(dragging)
    end()
    landing = Landing(
      offsets: Dictionary(uniqueKeysWithValues: keys.map { ($0, travel) }), lifted: lifted)
    bump()
    return true
  }

  /// Fin de l'atterrissage : les décalages qui restent reviennent à zéro (à animer par l'appelant).
  func settle() {
    guard landing != nil else { return }
    landing = nil
    bump()
  }

  /// Cette ligne est-elle celle qu'on TIRE ? Vrai pour la seule ligne qui suit le curseur — pas
  /// pour celles qu'elle emporte, qui restent à leur place et s'estompent (cf. `carries`).
  func isDragging(_ task: TaskItem) -> Bool { dragging == task.persistentModelID }

  /// Cette ligne est-elle EMPORTÉE par le glissement en cours ? Vrai pour la ligne tirée comme
  /// pour ses passagères. C'est ce que regarde une page pour estomper le reste d'un bloc pendant
  /// que son en-tête voyage.
  func carries(_ task: TaskItem) -> Bool { dragged.contains(task.persistentModelID) }

  /// La tâche empoignée, tant que le geste dure. Une page en a besoin au relâchement : ce qu'elle
  /// écrit dépend d'OÙ cette tâche-là a atterri, pas seulement de l'ordre obtenu.
  var draggedTask: TaskItem? { rows.first { $0.persistentModelID == dragging } }

  /// Tout ce qui voyage, dans l'ordre d'affichage.
  var draggedTasks: [TaskItem] {
    let carried = Set(dragged)
    return rows.filter { carried.contains($0.persistentModelID) }
  }

  /// Où en est le CENTRE de la ligne tirée, dans le repère des cadres. `nil` hors glissement.
  ///
  /// C'est le point qu'une page compare aux bandes de ses sections pour savoir sur QUOI on lâche —
  /// la seule question à laquelle l'ordre des lignes ne répond pas, quand la section visée est vide.
  /// Le calcul est déjà celui de `layout()`, sorti ici pour ne pas être réécrit à l'identique.
  var draggedCenterY: CGFloat? {
    guard let dragging, let frame = frames[.task(dragging)] else { return nil }
    return frame.midY + translation.height
  }

  /// Nouvelle mesure des lignes — **ignorée pendant un glissement**.
  ///
  /// Le gel n'est pas une optimisation. `frame(in:)` inclut le `.offset` appliqué aux lignes
  /// pendant le geste : réinjecter ces cadres décalés dans un calcul qui suppose les positions de
  /// REPOS boucle (décalage → cadre → décalage…), ce que SwiftUI signale par « update multiple
  /// times per frame » et que l'œil voit comme une saccade. Le layout de repos, lui, ne bouge pas
  /// d'un glissement : les cadres pris avant l'empoignade restent valides jusqu'au relâchement.
  ///
  /// Et elle ne touche PAS à `revision`. Hors glissement, les décalages sont nuls quels que soient
  /// les cadres — rien à recalculer. Or toute animation qui déplace des lignes (une coche qui
  /// descend, un ajout, une suppression) republie les cadres à CHAQUE image : avec `bump()` ici,
  /// chaque rangée de la page rejouait son modificateur de glissement à chaque image, sans qu'aucun
  /// glissement n'existe. `begin` relance le calcul au moment où il redevient utile.
  func measured(_ new: [TaskRowKey: CGRect]) {
    guard !isDragging, frames != new else { return }
    frames = new
  }

  /// **Le seul point d'entrée d'un glissement.** Empoigne au premier mouvement, puis suit.
  ///
  /// Les pages appelaient `begin` puis `drag` chacune de leur côté, avec le même `if` en tête.
  /// Deux lignes recopiées, c'est déjà deux occasions de diverger — et l'ordre des deux appels
  /// n'est pas anodin : empoigner APRÈS avoir suivi perdrait la première translation.
  func track(_ task: TaskItem, by translation: CGSize, in rows: [TaskItem]) {
    track([task], by: translation, in: rows)
  }

  /// La variante qui emporte un groupe (une en-tête et son bloc). `carrying.first` est la ligne
  /// empoignée ; un appel avec un groupe vide ne fait rien plutôt que d'armer un geste sans sujet.
  func track(
    _ carrying: [TaskItem], by translation: CGSize, in rows: [TaskItem],
    physical: [TaskRowKey] = [], blocks: BlockTargeting? = nil, hole: HoleInset = HoleInset(),
    grabbedAt: CGPoint? = nil
  ) {
    guard !carrying.isEmpty else { return }
    if !isDragging {
      begin(
        carrying, in: rows, physical: physical, blocks: blocks, hole: hole, grabbedAt: grabbedAt)
    }
    drag(translation)
  }

  func begin(_ task: TaskItem, in rows: [TaskItem]) {
    begin([task], in: rows)
  }

  /// `physical` : la séquence complète des lignes qui occupent de la hauteur, champs compris. À
  /// omettre quand la page n'a que des tâches — les deux mises en page se confondent alors.
  func begin(
    _ carrying: [TaskItem], in rows: [TaskItem], physical: [TaskRowKey] = [],
    blocks: BlockTargeting? = nil, hole: HoleInset = HoleInset(), grabbedAt: CGPoint? = nil
  ) {
    holeInset = hole
    grabPoint = grabbedAt
    dragged = carrying.map(\.persistentModelID)
    translation = .zero
    self.rows = rows
    physicalRows = physical
    blockTargeting = blocks
    bump()
  }

  func drag(_ translation: CGSize) {
    guard isDragging, self.translation != translation else { return }
    self.translation = translation
    bump()
  }

  func end() {
    landing = nil
    dragged = []
    translation = .zero
    rows = []
    physicalRows = []
    blockTargeting = nil
    holeInset = HoleInset()
    grabPoint = nil
    bump()
  }

  /// La mise en page du glissement dans `rows`, l'ordre affiché. `nil` hors glissement, ou tant que
  /// la ligne tirée n'est pas mesurée.
  func layout() -> ReorderLayout<TaskRowKey>? {
    guard let dragging, let dragFrame = frames[.task(dragging)],
      let origin = rows.firstIndex(where: { $0.persistentModelID == dragging })
    else { return nil }

    // `others` écarte TOUT le groupe, pas seulement la ligne tirée : c'est la place laissée d'un
    // seul tenant que `ReorderLayout` réinsère. `origin`, lui, reste l'index de la LIGNE TIRÉE dans
    // la séquence complète — pour un groupe contigu, c'est aussi le rang de la place qu'il libère.
    let carried = Set(dragged)
    let others = rows.filter { !carried.contains($0.persistentModelID) }
      .map { TaskRowKey.task($0.persistentModelID) }
    let center = dragFrame.midY + translation.height

    // Un BLOC se pose au début d'un autre bloc, jamais au milieu — et il voyage replié, ce que
    // `collapse` fait remonter à tout ce qui était sous lui (cf. `BlockTargeting`).
    if let blockTargeting {
      return ReorderLayout(
        others: others,
        origin: origin,
        insert: ReorderTarget.byBlockStart(
          center: center,
          blocks: blockTargeting.candidates.map { (insert: $0.insert, center: $0.center) },
          fallback: others.count),
        unit: dragFrame.height,
        collapse: blockTargeting.collapse)
    }

    // Visée par frontières, sur la séquence de repos COMPLÈTE — le groupe y compris, dont le
    // créneau sert de pivot (cf. `ReorderTarget.byBoundary`).
    let raw = ReorderTarget.byBoundary(
      center: center,
      centers: rows.map { frames[.task($0.persistentModelID)]?.midY })

    return ReorderLayout(
      others: others,
      origin: origin,
      insert: insertIndex(from: raw, carried: carried),
      unit: dragFrame.height)
  }

  /// La mise en page des lignes PHYSIQUES — celle qui produit les décalages visibles.
  ///
  /// **Deux espaces d'index, et c'est délibéré.** `layout()` raisonne en TÂCHES : c'est là que le
  /// trou d'insertion s'ancre et que l'ordre s'écrit. Un trou calé sous un champ « Nouvelle tâche »
  /// se poserait un cran trop bas (le champ est invisible pendant le transport), et `sortIndex` ne
  /// numérote que des tâches. Mais les DÉCALAGES, eux, doivent compter toutes les lignes qui
  /// occupent de la hauteur, champs compris : c'est cette uniformité qui donne au champ la même
  /// continuité qu'aux autres au relâchement, sans traitement séparé.
  ///
  /// Le dépôt visé est le MÊME dans les deux espaces — on le traduit par l'IDENTITÉ de la ligne
  /// devant laquelle on se pose, jamais par un calcul d'indices. Les deux séquences ont le même
  /// ordre relatif ; c'est tout ce qu'il faut, et ça reste vrai quels que soient les champs
  /// intercalés.
  ///
  /// Sans séquence physique, il n'y a qu'un espace : on rend la mise en page des tâches telle
  /// quelle. Les quatre pages intelligentes sont dans ce cas.
  func rowLayout() -> ReorderLayout<TaskRowKey>? {
    guard let tasks = layout() else { return nil }
    // Un BLOC qui voyage n'a qu'un espace : pendant son transport, tous les champs « Nouvelle
    // tâche » sont masqués (ils encombreraient le déplacement), et les voisines se calculent donc
    // en tâches seulement. Les deux mises en page sont alors la même.
    guard blockTargeting == nil else { return tasks }
    guard !physicalRows.isEmpty else { return tasks }
    guard let dragging, let dragFrame = frames[.task(dragging)] else { return nil }

    let carried = Set(dragged.map(TaskRowKey.task))
    let others = physicalRows.filter { !carried.contains($0) }
    guard let origin = physicalRows.firstIndex(of: .task(dragging)) else { return nil }

    let insert =
      tasks.insert < tasks.others.count
      ? (others.firstIndex(of: tasks.others[tasks.insert]) ?? others.count)
      : others.count

    return ReorderLayout(others: others, origin: origin, insert: insert, unit: dragFrame.height)
  }

  /// Traduit le rang rendu par `byBoundary` — qui compte dans la séquence COMPLÈTE — vers celui
  /// qu'attend `ReorderLayout`, qui compte dans `others`.
  ///
  /// Pour UNE ligne tirée, les deux espaces se recollent d'eux-mêmes : son propre créneau sert de
  /// pivot, et l'index maximal (`n`) tombe pile sur la fin des `n − 1` restantes. C'est ce que
  /// documente `ReorderTarget.byBoundary`, et c'est vrai — mais **seulement pour k = 1**. Pour un
  /// groupe de `k` lignes, tout rang situé après le groupe compte encore ses `k` créneaux alors
  /// qu'`others` n'en a plus aucun : il dépasse de `k − 1` (le pivot, lui, reste dû).
  ///
  /// Sans cette correction, tirer un bloc de deux lignes de trois crans vers le bas l'envoyait tout
  /// en bas de la liste — l'index dépassait, `ReorderLayout` le bornait à la fin, et le bloc
  /// atterrissait ailleurs que là où on le voyait. Trouvé par le test, pas à l'écran.
  private func insertIndex(from raw: Int, carried: Set<PersistentIdentifier>) -> Int {
    let before = rows.prefix(raw).reduce(into: 0) {
      if carried.contains($1.persistentModelID) { $0 += 1 }
    }
    return raw - max(before - 1, 0)
  }

  /// Le décalage de CHAQUE ligne, en un passage : la ligne tirée suit le curseur, les autres
  /// s'écartent pour ouvrir le trou. À calculer une fois par rendu — une recherche par rangée
  /// coûterait un balayage quadratique à chaque image.
  /// Sur la mise en page PHYSIQUE : un champ « Nouvelle tâche » s'écarte comme une ligne de tâche,
  /// parce qu'il occupe de la hauteur comme elle (cf. `rowLayout`).
  func offsets() -> [TaskRowKey: CGSize] {
    // La lecture de `revision` est ce qui ABONNE la rangée appelante : sans elle, un décalage servi
    // depuis le cache ne déclencherait plus rien à l'image suivante.
    let revision = self.revision
    if let cache, cache.revision == revision { return cache.offsets }
    let result = computeOffsets()
    cache = (revision, result)
    return result
  }

  /// Le décalage d'UNE rangée, demandé par elle-même (cf. `taskRowDragLayer`). Passe par le cache :
  /// recalculer la mise en page par rangée referait le balayage quadratique par image que
  /// `offsets()` existe justement pour éviter.
  func offset(of task: TaskItem) -> CGSize {
    offsets()[.task(task.persistentModelID)] ?? .zero
  }

  private func computeOffsets() -> [TaskRowKey: CGSize] {
    if let landing { return landing.offsets }
    guard let layout = rowLayout() else { return [:] }
    var result = layout.offsets().mapValues { CGSize(width: 0, height: $0) }
    // Tout le groupe suit le curseur, pas seulement la ligne tirée. Une page qui estompe ses
    // passagères (cf. `carries`) ne le verra pas ; une page qui les montre, si.
    for id in dragged { result[.task(id)] = translation }
    return result
  }

  /// Le trou d'insertion, dans le repère des cadres. `nil` s'il n'y a rien à montrer.
  func placeholder() -> CGRect? {
    guard let dragging, let dragFrame = frames[.task(dragging)], let layout = layout(),
      let top = layout.placeholderTop(frames: frames, draggedTop: dragFrame.minY)
    else { return nil }
    return CGRect(
      x: dragFrame.minX, y: top + holeInset.top, width: dragFrame.width,
      height: dragFrame.height - holeInset.top - holeInset.bottom)
  }

  /// L'ordre obtenu si on relâchait maintenant. `nil` hors glissement.
  func dropped() -> [TaskItem]? {
    guard let layout = layout() else { return nil }
    let carried = Set(dragged)
    let moving = rows.filter { carried.contains($0.persistentModelID) }
    guard !moving.isEmpty else { return nil }
    return layout.reordered(moving, among: rows.filter { !carried.contains($0.persistentModelID) })
  }
}
