import AppKit
import SwiftData
import SwiftUI

/// La fenêtre de saisie rapide : une capsule flottante qui s'ouvre PAR-DESSUS l'app en cours sans la
/// désactiver. C'est le seul point de l'app qui capture une tâche sans qu'on ait à venir à l'app.
///
/// Un `NSPanel` et pas une `Window` SwiftUI : une scène SwiftUI ne sait ni devenir clé sans activer
/// Today (la fenêtre principale passerait devant, exactement ce qu'on veut éviter), ni flotter
/// au-dessus des autres apps. `.nonactivatingPanel` + `becomesKeyOnlyIfNeeded = false` donne le
/// couple recherché : le panneau prend le clavier, l'app de premier plan garde la main. Le contenu,
/// lui, reste du SwiftUI ordinaire adossé au même `ModelContainer` que la fenêtre principale — une
/// tâche créée ici apparaît immédiatement dans les listes.
@MainActor
final class QuickEntryWindow {
  static let shared = QuickEntryWindow()
  /// Le nom de la notification distribuée qui ouvre ou ferme la capsule (cf. `TodayApp.init`).
  static let toggleNotification = "app.today.quickEntry.toggle"

  /// La largeur VISIBLE, c'est `capsuleWidth`. La fenêtre garde 120 pt de plus pour laisser déborder
  /// le verre et l'ombre (`paneShadow`, rayon 40) : les deux se resserrent ensemble, sinon cette
  /// marge devient une zone morte — un clic y tombe dans le panneau sans le fermer.
  static let panelSize = NSSize(width: 770, height: 620)
  static let capsuleWidth: CGFloat = 650
  /// L'écart entre le haut de la fenêtre et celui de la capsule. Lu des deux côtés : la vue s'en
  /// sert pour son retrait, la fenêtre pour ancrer son ressort sur le haut de la capsule.
  ///
  /// 56, pas 32 : le halo de `paneShadow` (rayon 40) déborde d'environ radius − y = 22pt au-dessus
  /// de la capsule, et sa traîne va plus loin encore (un flou n'a pas de bord net). 32pt le coupait
  /// au ras de la fenêtre — un aplat au lieu d'un fondu.
  static let capsuleTopInset: CGFloat = 56
  /// La hauteur de la barre repliée — le seul bloc TOUJOURS visible de la capsule. C'est elle qu'on
  /// centre, pas la fenêtre : celle-ci descend 500pt plus bas pour loger les résultats.
  /// ponytail: mesurée sur le rendu (champ en `.app(20)` + 15pt de retrait haut et bas) plutôt que
  /// relevée à l'exécution — la position est calculée avant que le contenu existe.
  static let capsuleBarHeight: CGFloat = 56

  /// Où la barre se pose DANS l'écran, en FRACTIONS de la zone utile — 0,5 / 0,5, le centre, tant
  /// qu'on ne l'a pas déplacée. Une fraction et pas des points : la capsule paraît sur l'écran où
  /// l'on travaille, et deux écrans n'ont ni la même taille ni la même origine.
  ///
  /// Surtout pas l'autosave d'AppKit (`setFrameAutosaveName`) : il enregistre le CADRE avec la
  /// configuration d'écrans du moment, puis remet la fenêtre « à l'échelle » dès qu'elle change.
  /// C'est par là que la capsule dérivait. → `PIEGES.md` § Fenêtres.
  private static let barCenterKey = "quickEntry.barCenter"

  /// Le panneau, créé UNE fois et GARDÉ pour la vie du process. Le jeter à chaque fermeture coûtait
  /// un plantage : le champ de texte de la capsule fait créer la liste de complétion d'AppKit, qui
  /// vit HORS PROCESS ; sa fenêtre conteneur disparue, l'abonnement de cette vue distante survit et
  /// la fenêtre suivante ordonnée à l'écran fait lever une assertion d'Apple qui tue le process.
  /// Mesuré : 3 morts sur 594 ouvertures en le reconstruisant. → `PIEGES.md` § Fenêtres.
  ///
  /// Ce qui reste NEUF à chaque ouverture, c'est le CONTENU — `contentView`, donc tout l'état
  /// SwiftUI et le canal. Rien du titre à moitié tapé ne survit ; le brouillon volontairement gardé
  /// passe, lui, par `QuickEntryDraftStore`.
  private var panel: FloatingPanel?
  private var channel: QuickEntryChannel?

  /// La sortie dure ~400 ms, pendant lesquelles le panneau est encore visible. Sans ces deux-là, le
  /// raccourci global frappé dans cet intervalle ne ferait rien du tout : il verrait une capsule
  /// « ouverte » et redemanderait une fermeture déjà en cours.
  private var isClosing = false
  private var closeGeneration = 0

  /// Ouverte = le panneau est À L'ÉCRAN, sortie exclue. `panel != nil` ne le dit plus : il survit
  /// aux fermetures.
  private var isOpen: Bool { panel?.isVisible == true && !isClosing }

  private init() {}

  /// `reminders` : le service de l'app, le MÊME que celui des fenêtres — la capsule vit hors de
  /// l'arbre de `ContentView` et n'en hérite pas. Sans lui, une tâche liée cochée ici se décochait
  /// (cf. `TaskCompletion`).
  func toggle(container: ModelContainer, reminders: RemindersService) {
    if isOpen { requestClose() } else { show(container: container, reminders: reminders) }
  }

  /// Le raccourci clavier d'une action de saisie (`@today`, `#Courses`). Capsule OUVERTE, le jeton
  /// se pose sur la tâche en cours d'écriture — exactement ce que ferait l'abréviation tapée ;
  /// fermée, il ouvre la capsule avec le jeton déjà appliqué. Rouvrir dans tous les cas jetterait
  /// le titre à moitié tapé, alors que le geste ne demandait qu'à le dater.
  func apply(token: String, container: ModelContainer, reminders: RemindersService) {
    if let channel, isOpen {
      channel.token = token
    } else {
      show(container: container, reminders: reminders, prefill: token)
    }
  }

  func show(container: ModelContainer, reminders: RemindersService, prefill: String = "") {
    let panel = self.panel ?? makePanel()
    self.panel = panel
    // Un glissement interrompu par une fermeture ne voit JAMAIS son `onEnded` : le contenu SwiftUI,
    // et le geste avec lui, viennent d'être remplacés. Sans cette remise à zéro, l'ancre périmée
    // ferait sauter la capsule au premier mouvement du glissement suivant.
    dragAnchor = nil
    // Replacée à CHAQUE ouverture : la capsule doit paraître là où l'on travaille, pas là où on l'a
    // laissée la fois d'avant — sur un autre écran, ou sur un écran débranché depuis.
    position(panel)

    let channel = QuickEntryChannel()
    self.channel = channel
    // Pas de `.preferredColorScheme` : le panneau est GARDÉ, et SwiftUI ne lui rend jamais le thème
    // du système une fois un thème explicite posé. Il hérite de `NSApp.appearance` (cf. `AppAppearance`).
    let hosting = NSHostingView(
      rootView: QuickEntryView(
        channel: channel, prefill: prefill, onClose: { [weak self] in self?.close() }
      )
      .modelContainer(container)
      .environment(reminders)
    )
    hosting.layer?.backgroundColor = .clear
    panel.contentView = hosting
    // Une sortie en cours n'a plus lieu d'être : le contenu qu'elle escamotait vient d'être
    // remplacé. Le compteur invalide son `finishClose` différé.
    isClosing = false
    closeGeneration += 1
    animate(hosting, to: .shown)
    panel.makeKeyAndOrderFront(nil)
  }

  /// Le ressort d'entrée et de sortie de la capsule — sur le CALQUE, pas dans SwiftUI.
  ///
  /// Un `.scaleEffect` animé fait re-rendre tout l'arbre à CHAQUE image : mesuré 543 ms de CPU par
  /// cycle ouverture+fermeture, dont 284 pour la seule mise à l'échelle — soit ~9 ms par image sur
  /// un budget de 16,7. Dès qu'autre chose tourne, on rate un vsync sur deux et l'ouverture tombe à
  /// 30 Hz. Confié à CoreAnimation, le contenu est rendu UNE fois et le serveur de rendu met la
  /// texture à l'échelle : l'app ne fait plus rien pendant l'animation.
  ///
  /// `.compositingGroup()` et `.drawingGroup()` ont été essayés d'abord, pour rester en SwiftUI :
  /// 614 → 578 et 528 ms/cycle, dans le bruit de la mesure. → `PIEGES.md` § Animations.
  private enum Presentation { case hidden, shown }

  /// Mêmes nombres que le ressort SwiftUI qu'il remplace (`response: 0.34`, `dampingFraction:
  /// 0.62`) : `bounce` vaut `1 − dampingFraction`, `perceptualDuration` vaut `response`.
  private static func spring() -> CASpringAnimation {
    CASpringAnimation(perceptualDuration: 0.34, bounce: 0.38)
  }

  private func animate(
    _ view: NSView, to state: Presentation, completion: (() -> Void)? = nil
  ) {
    guard let layer = view.layer else {
      completion?()
      return
    }
    // Les bornes de la VUE, pas celles du calque : celui-ci n'adopte le nouveau cadre qu'à la
    // passe de layout, et un pivot calculé sur des bornes encore nulles ferait entrer la capsule
    // de travers.
    let from = state == .shown ? Self.shrunk(in: view.bounds) : CATransform3DIdentity
    let to = state == .shown ? CATransform3DIdentity : Self.shrunk(in: view.bounds)

    // Valeurs de départ posées SANS animation : sans ça, la capsule paraîtrait une image à sa
    // taille pleine avant de rentrer.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = from
    layer.opacity = state == .shown ? 0 : 1
    CATransaction.commit()

    let scale = Self.spring()
    scale.keyPath = "transform"
    scale.fromValue = from
    scale.toValue = to
    let fade = Self.spring()
    fade.keyPath = "opacity"
    fade.fromValue = layer.opacity
    fade.toValue = state == .shown ? 1 : 0

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // CoreAnimation valide sa transaction sur le fil principal, mais son bloc de fin n'est pas
    // typé pour le dire — et ce qu'on y fait démonte une fenêtre. Même formule que l'observateur
    // de notification distribuée dans `TodayApp.init`.
    CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion?() } }
    layer.transform = to
    layer.opacity = state == .shown ? 1 : 0
    layer.add(scale, forKey: "quickEntry.transform")
    layer.add(fade, forKey: "quickEntry.opacity")
    CATransaction.commit()
  }

  /// L'état replié : 0,88 pris depuis le HAUT DE LA CAPSULE, pas du calque. Ancrée au centre, elle
  /// remonterait pendant le ressort — le bloc s'allonge vers le bas quand les sous-tâches s'ouvrent.
  /// Le `transform` d'un calque s'applique autour de son `anchorPoint` : plutôt que de déplacer
  /// celui-ci (AppKit le repositionnerait), on encadre l'échelle de deux translations.
  private static func shrunk(in bounds: CGRect) -> CATransform3D {
    let x = bounds.midX
    // Repère du calque : origine en bas à gauche.
    let y = bounds.maxY - capsuleTopInset
    var t = CATransform3DTranslate(CATransform3DIdentity, x, y, 0)
    t = CATransform3DScale(t, 0.88, 0.88, 1)
    return CATransform3DTranslate(t, -x, -y, 0)
  }

  /// Fermeture DEMANDÉE : on passe la main à la VUE, qui seule sait si ce geste doit tout fermer
  /// ou seulement défaire l'étape en cours (Échap sur un bloc ouvert). Elle rappelle `close()`,
  /// qui joue le ressort de sortie. Tout ce qui ferme le panneau passe par ici — Échap, le
  /// raccourci global rejoué — sans quoi la fenêtre disparaîtrait au milieu de l'animation.
  ///
  /// `discardDraft` distingue l'annulation VOLONTAIRE (Échap) de tout le reste (clic ailleurs, perte
  /// de la clé, raccourci global rejoué) : seule la première jette ce qui était en train de s'écrire,
  /// les autres le gardent pour la prochaine ouverture (cf. `QuickEntryView.persistDraft`).
  func requestClose(discardDraft: Bool = false) {
    guard let channel else {
      close()
      return
    }
    channel.discardDraft = discardDraft
    channel.isRequested = true
  }

  /// La sortie : le ressort d'entrée rejoué à l'envers, puis seulement le démontage. Un panneau
  /// qui s'évanouit d'un coup après être entré en rebondissant se lit comme un plantage.
  func close() {
    // `isVisible` écarte la fermeture d'un panneau déjà parti (`requestClose` sans canal y mène) :
    // elle jouerait un ressort sur une fenêtre hors écran, puis la redémonterait.
    guard let panel, panel.isVisible, let content = panel.contentView, !isClosing else { return }
    isClosing = true
    closeGeneration += 1
    let generation = closeGeneration
    animate(content, to: .hidden) { [weak self] in
      // Une réouverture pendant la sortie a déjà remplacé le contenu : ce démontage-ci est périmé.
      guard let self, self.closeGeneration == generation else { return }
      self.finishClose()
    }
  }

  private func finishClose() {
    isClosing = false
    panel?.orderOut(nil)
    // La fenêtre reste, son CONTENU part. Le garder laisserait les `@Query` de la capsule (listes,
    // projets) se rejouer à chaque écriture SwiftData, capsule fermée.
    panel?.contentView = NSView()
    channel = nil
  }

  private func makePanel() -> FloatingPanel {
    // Fenêtre volontairement plus grande que la capsule, et TRANSPARENTE : le verre a besoin de
    // composer sur ce qu'il y a derrière (une fenêtre opaque le réduirait à un aplat), et le
    // ressort d'ouverture comme le dépli des sous-tâches doivent avoir de la marge où déborder. On ne
    // redimensionne donc jamais le panneau — c'est le contenu qui bouge à l'intérieur.
    // ponytail: hauteur fixe dimensionnée pour la capsule + ses sous-tâches + une dizaine de tâches en
    // attente ; au-delà la fournée déborderait — à passer en `setFrame` animé si ça arrive.
    let panel = FloatingPanel(
      contentRect: NSRect(origin: .zero, size: Self.panelSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    // `.borderless` ne devient jamais clé tout seul (d'où `canBecomeKey` dans la sous-classe), mais
    // c'est le seul style sans chrome ni coins arrondis système imposés sous la capsule.
    panel.onCancel = { [weak self] in self?.requestClose() }
    panel.onEscape = { [weak self] in self?.requestClose(discardDraft: true) }
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false  // l'ombre vient du verre, à la forme de la capsule
    // PAS `isMovableByWindowBackground` : AppKit ne le consulte que sur une vue qui laisse passer le
    // clic, et tout le contenu ici est du SwiftUI qui le consomme — le glissement ne prenait que sur
    // la marge transparente, invisible, et rien n'enregistrait ce qu'il posait. La barre s'attrape
    // explicitement (`QuickEntryView.windowDrag`).
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = false
    panel.hidesOnDeactivate = false
    // La capsule ne fait pas partie de l'app « masquée ». Sans ça, ⌘H puis le raccourci global
    // rouvraient la capsule ET la fenêtre principale : ordonner devant une fenêtre masquable
    // oblige AppKit à démasquer TOUTE l'app. Exemptée, elle s'affiche seule, l'app reste cachée.
    panel.canHide = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
  }

  /// Toute l'arithmétique du placement, testée à part (`QuickEntryPlacementTests`).
  private static let placement = QuickEntryPlacement(
    panelSize: panelSize, barWidth: capsuleWidth, barHeight: capsuleBarHeight,
    topInset: capsuleTopInset)

  /// La barre, posée à sa fraction d'écran sur l'écran ACTIF.
  private func position(_ panel: NSPanel) {
    guard let visible = Self.activeScreen?.visibleFrame else { return }
    let fraction = Self.savedBarCenter ?? CGPoint(x: 0.5, y: 0.5)
    panel.setFrameOrigin(
      Self.placement.panelOrigin(
        barCenter: Self.placement.barCenter(fraction: fraction, in: visible)))
  }

  /// Une valeur trafiquée dans les défauts arrive telle quelle : c'est `QuickEntryPlacement` qui la
  /// rend inoffensive, seul endroit par lequel elle passe.
  private static var savedBarCenter: CGPoint? {
    UserDefaults.standard.string(forKey: barCenterKey).map(NSPointFromString)
  }

  /// L'écran où l'utilisateur travaille : celui de la fenêtre au premier plan. Pas la souris — la
  /// capsule s'ouvre au CLAVIER depuis n'importe quelle app, et le pointeur peut être resté sur un
  /// autre écran. Pas `NSScreen.main` non plus : sur une app qui n'est pas au premier plan,
  /// « principal » suit la fenêtre clé, celle d'une AUTRE app. La souris ne sert que de repli, quand
  /// l'app de devant n'a aucune fenêtre ordinaire (le Finder sur le bureau).
  private static var activeScreen: NSScreen? {
    screen(containing: frontWindowCenter() ?? NSEvent.mouseLocation) ?? NSScreen.main
  }

  private static func screen(containing point: CGPoint) -> NSScreen? {
    NSScreen.screens.first { $0.frame.contains(point) }
  }

  /// Le centre de la fenêtre de devant de l'app active, en coordonnées Cocoa.
  ///
  /// `CGWindowListCopyWindowInfo` et pas l'API d'accessibilité : celle-ci demande une autorisation
  /// que l'app n'a aucune raison de réclamer pour ça. La liste vient de l'avant vers l'arrière, et
  /// `layer 0` écarte panneaux flottants et menus, qui ne disent rien de l'endroit où l'on travaille.
  /// Mesuré le 22 août 2026 : 0,52 ms en moyenne (14 fenêtres à l'écran), une fois par ouverture.
  private static func frontWindowCenter() -> CGPoint? {
    guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
      // L'origine de Quartz est en HAUT à gauche de l'écran principal, celle de Cocoa en bas.
      let flip = NSScreen.screens.first?.frame.maxY
    else { return nil }
    for window in windows
    where window[kCGWindowOwnerPID as String] as? pid_t == pid
      && window[kCGWindowLayer as String] as? Int == 0
    {
      guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
        let x = bounds["X"], let y = bounds["Y"],
        let width = bounds["Width"], let height = bounds["Height"]
      else { continue }
      return CGPoint(x: x + width / 2, y: flip - (y + height / 2))
    }
    return nil
  }

  // MARK: Déplacement

  /// L'ancre du glissement en cours : où était le panneau, où était le pointeur.
  ///
  /// Les deltas se prennent sur `NSEvent.mouseLocation` et pas sur la translation du geste SwiftUI :
  /// la fenêtre bouge SOUS le curseur, donc une translation mesurée dans la vue se réinjecterait
  /// dans elle-même à chaque image et la capsule s'emballerait.
  private var dragAnchor: (origin: NSPoint, mouse: NSPoint)?

  /// La distance à laquelle l'aimant de ⌘ prend. 60pt : assez pour se sentir sans qu'on ait à viser,
  /// assez peu pour qu'on puisse encore poser la barre à 100pt du centre si on le veut.
  private static let snapDistance: CGFloat = 60

  func dragMoved() {
    guard let panel else { return }
    let anchor = dragAnchor ?? (panel.frame.origin, NSEvent.mouseLocation)
    dragAnchor = anchor
    let mouse = NSEvent.mouseLocation
    let free = NSPoint(
      x: anchor.origin.x + mouse.x - anchor.mouse.x,
      y: anchor.origin.y + mouse.y - anchor.mouse.y)
    // `NSEvent.modifierFlags` lit l'état COURANT du clavier : la touche peut être prise ou lâchée en
    // plein glissement, l'aimant suit sans qu'on ait à suivre des frappes.
    let center = Self.placement.barCenter(ofPanel: NSRect(origin: free, size: panel.frame.size))
    guard NSEvent.modifierFlags.contains(.command),
      let visible = (Self.screen(containing: center) ?? panel.screen)?.visibleFrame
    else {
      panel.setFrameOrigin(free)
      return
    }
    panel.setFrameOrigin(
      Self.placement.panelOrigin(
        barCenter: Self.placement.snappedToCenter(
          barCenter: center, in: visible, within: Self.snapDistance)))
  }

  /// La position n'est écrite qu'ICI : une fois, à la fin du geste, en fraction de l'écran où on
  /// vient de poser la barre — c'est ce qui la fera revenir au même endroit RELATIF sur l'écran où
  /// l'on travaillera la prochaine fois.
  func dragEnded() {
    guard let panel, dragAnchor != nil else { return }
    dragAnchor = nil
    let center = Self.placement.barCenter(ofPanel: panel.frame)
    guard let visible = (Self.screen(containing: center) ?? panel.screen)?.visibleFrame,
      let fraction = Self.placement.fraction(barCenter: center, in: visible)
    else { return }
    UserDefaults.standard.set(NSStringFromPoint(fraction), forKey: Self.barCenterKey)
  }
}

/// Le canal par lequel AppKit parle à la vue SwiftUI du panneau. Un objet observé plutôt qu'un appel
/// direct : `cancelOperation` comme un raccourci global sont déclenchés par la fenêtre, hors de tout
/// cycle de rendu, et n'ont aucun moyen d'atteindre l'état d'une vue autrement.
@MainActor @Observable final class QuickEntryChannel {
  var isRequested = false
  /// Jeton (`@today`, `#Courses`) poussé par un raccourci clavier alors que la capsule est déjà
  /// ouverte. Remis à `nil` par la vue une fois posé — sans quoi deux frappes de suite sur la même
  /// combinaison ne feraient rien la seconde fois, la valeur n'ayant pas changé.
  var token: String?
  /// Posé par `QuickEntryWindow.requestClose(discardDraft:)` juste avant `isRequested` : la vue le
  /// lit au même instant pour savoir si cette fermeture doit jeter le brouillon (Échap) ou le
  /// garder (tout le reste).
  var discardDraft = false
}

/// Une fenêtre sans bordure refuse le focus clavier et ignore Échap tant qu'on ne le lui apprend pas.
private final class FloatingPanel: NSPanel {
  /// Clic ailleurs, perte de la clé : ACCIDENTEL — le brouillon en cours doit survivre.
  var onCancel: (() -> Void)?
  /// Échap : annulation VOLONTAIRE — c'est le seul geste qui doit jeter le brouillon.
  var onEscape: (() -> Void)?

  override var canBecomeKey: Bool { true }

  /// AppKit route Échap ici via la chaîne de responder, y compris depuis le field editor d'un
  /// `TextField` — plus fiable qu'un `.keyboardShortcut(.cancelAction)` sur un bouton caché.
  override func cancelOperation(_ sender: Any?) {
    onEscape?()
  }

  /// Cliquer ailleurs referme, comme Spotlight. Perdre la clé est le bon signal plutôt qu'un moniteur
  /// de clics globaux : le panneau la garde pendant le tracking d'un `NSMenu` (le chip de
  /// destination), donc ouvrir le menu ne le ferme pas. `isVisible` écarte le rappel que `orderOut`
  /// provoque à la fermeture, qui relancerait la sortie sur une fenêtre déjà partie.
  override func resignKey() {
    super.resignKey()
    if isVisible { onCancel?() }
  }
}

/// L'ombre portée d'un bloc de la capsule, écrite UNE fois pour les deux branches de `pane` — la
/// branche verre n'en avait aucune (le panneau pose `hasShadow = false` en comptant sur le verre) et
/// le repli material avait la sienne, en dur : deux traitements pour un même besoin.
///
/// Le verre seul ne se détache pas d'un fond CLAIR — la capsule passait inaperçue par-dessus une
/// fenêtre blanche, là où le Spotlight système reste lisible partout. Deux ombres comme lui : une
/// courte et dense qui pose le contact, une longue et diffuse qui creuse le fond. Une seule obligerait
/// à choisir entre les deux, donc à la vouloir soit trop dure, soit trop molle.
///
/// Comparée au Spotlight système (capture du 4 août 2026) : la première version restait bien plus
/// pâle que lui sur un fond clair, alors même que Spotlight vit sur le même verre. Densités montées
/// pour tenir la comparaison — au prix, sur fond sombre, d'un contact qui se voit un peu plus qu'avant.
extension View {
  func paneShadow() -> some View {
    self
      .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
      .shadow(color: .black.opacity(0.24), radius: 40, y: 18)
  }
}

/// Remonte la hauteur naturelle de la liste des destinations jusqu'au bloc qui l'ouvre.
struct DestinationHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Le contenu du panneau : une capsule d'une ligne — d'où part la tâche, ce qu'elle dit, quand — qui
/// se déplie sur un second bloc pour les sous-tâches. Pas de barre de validation :
/// Entrée enregistre, Échap ferme, et les deux boutons ne faisaient qu'afficher des raccourcis que
/// tout le monde connaît.

/// Une tâche déposée mais pas encore écrite : les mêmes champs que la saisie, gelés. Le titre
/// garde ses jetons (`@demain`, `#liste`), analysés seulement à l'insertion — comme s'il venait
/// d'être tapé.
struct PendingTask: Identifiable {
  let id = UUID()
  var title: String
  var subtasks: [String]
  var when: Date?
  /// Heure planifiée, en minutes depuis minuit (cf. `TaskItem.whenMinutes`).
  var minutes: Int?
  var targetID: PersistentIdentifier?
}

/// Le brouillon perdu à une fermeture accidentelle (Échap, clic ailleurs, raccourci global rejoué)
/// — gardé en mémoire pour la durée de l'app, le CONTENU de la capsule étant neuf à chaque
/// ouverture (cf. `QuickEntryWindow.show`). Une vraie validation (`save`) ne le touche jamais : `restoreDraft`
/// le vide dès qu'il est repris, avant qu'aucune sauvegarde n'ait pu le voir.
@MainActor
final class QuickEntryDraftStore {
  static let shared = QuickEntryDraftStore()
  var draft: Draft?

  struct Draft {
    var title = ""
    var subtasks: [String] = []
    var when: Date?
    var minutes: Int?
    var targetID: PersistentIdentifier?
    var queued: [PendingTask] = []
    /// L'étape où l'on écrivait. Sans elle, un brouillon repris retombait en RECHERCHE : le titre
    /// d'une tâche en cours devenait une requête, et le bloc des sous-tâches s'ouvrait sans la barre
    /// qui sait en parler.
    var place: Place = .search

    /// `Step` sans les objets SwiftData : le brouillon survit aux fermetures, la liste visée a pu
    /// disparaître entre-temps — on garde donc son identifiant, résolu seulement à la reprise.
    enum Place {
      case search
      case addTask(Target)
      case createList(PersistentIdentifier)
    }

    enum Target {
      case inbox, today
      case list(PersistentIdentifier)
    }

    var isEmpty: Bool {
      title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && subtasks.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        && queued.isEmpty
    }
  }

  private init() {}
}
