// La ligne d'une tâche : au repos, en sélection, en édition. Sortie de `TaskListView.swift`, qui
// mélangeait le routage des pages, la ligne, l'en-tête de section et la case à cocher dans un seul
// fichier de 2 750 lignes. Rien n'a changé de comportement — seul `HeaderRow` a dû passer de
// `private` à interne pour rester atteignable.

import AppKit
import SwiftData
import SwiftUI

/// Une tâche dans la liste. Deux modes :
/// - **affichage** : case à cocher + titre. Double-clic pour éditer.
/// - **édition** (double-clic) : carte détachée avec titre, notes, sous-tâches, et une rangée
///   d'actions en bas (sous-tâche, date, priorité), façon Things. Au repos, la sous-tâche s'ajoute
///   aussi depuis le SURVOL de la ligne (`subtaskHint`), qui ouvre la carte.
///
/// Sélection, édition et glissement sont UN SEUL geste, posé par la page (`rowPressGesture`, ou
/// `dragGesture(for:)` sur une liste) : jamais un `.onTapGesture(count: 2)` à côté, qui ferait
/// retenir le tap simple le temps de la fenêtre de double-clic. Possible parce qu'on n'est plus sur
/// une `List`/NSTableView (qui avalait ses clics).
/// Internal et pas `private` : « Aujourd'hui » la réutilise telle quelle (cf. `TodayPageView`).
/// C'était la seule façon d'y avoir édition, suppression, dates et durée sans réécrire la ligne —
/// une deuxième implémentation aurait dérivé de celle-ci au premier changement.
struct TaskRow: View {
  /// Respiration de la carte d'édition, en place du `rowInset` d'une ligne au repos. Nommée parce
  /// que le retrait gauche s'en déduit, pour que la case ne bouge pas au clic.
  private static let editInset: CGFloat = 16

  @Bindable var task: TaskItem
  let isSelected: Bool
  let isEditing: Bool
  /// Listes vers lesquelles déplacer la tâche (toutes sauf la sienne), calculées UNE fois par page
  /// (cf. `MoveTargetIndex`) : la rangée n'a rien à lire dans SwiftData pour les connaître.
  var moveTargets: MoveTargets
  /// Faux dans « Aujourd'hui » : la page ne montre QUE le jour même, la date répétée sur chaque
  /// ligne n'apprend rien. Elle reste indispensable dans une liste, qui mélange les échéances.
  var showsDate: Bool = true
  /// Rattachement affiché devant le titre. `nil` dans une page de liste (on sait déjà où l'on
  /// est) ; renseigné dans « Aujourd'hui », qui mélange les provenances.
  var parentTag: TaskParentTag? = nil
  var onBeginEditing: () -> Void
  var onEndEditing: () -> Void
  var onMove: (TaskDestination) -> Void
  var onDuplicate: () -> Void
  var onDelete: () -> Void
  /// Cocher/décocher : la page décide ce qu'elle en fait (ici, programmer l'archivage).
  var onCompletionChanged: () -> Void
  /// La ligne VOYAGE : ses sous-tâches se replient le temps du geste, quel que soit l'état du
  /// chevron, et il ne part sous le curseur que le titre.
  ///
  /// Une tâche à huit sous-tâches ouvrait sinon un trou de neuf lignes derrière elle : les cadres
  /// sont GELÉS à l'empoignade, donc la hauteur retenue pour le trou, le calque et l'écartement des
  /// voisines était celle de la ligne DÉPLIÉE. D'où le séquencement côté page — replier d'abord,
  /// empoigner ensuite (cf. `ListPageView.dragGesture`) : le repli doit avoir eu sa passe de mise en
  /// page AVANT que le gel n'arrive, sinon on replie l'image sans corriger le calcul.
  ///
  /// Valeur par défaut assumée, contrairement à `TaskPageBase.reorder` : une page sans glissement
  /// n'a rien à replier, `false` n'y est pas un oubli.
  var collapsedForDrag: Bool = false

  @Environment(RemindersService.self) private var remindersService
  @Environment(\.modelContext) private var modelContext
  @Environment(\.openSettings) private var openSettings
  /// La couleur de la page courante : la case à cocher la lit aussi, mais la pastille de
  /// quand doit la teindre depuis ici (cf. `EnvironmentValues.pageTint`).
  @Environment(\.pageTint) private var tint

  /// Aucun calendrier d'événements désigné — donc une durée posée ici ne créera rien dans l'agenda.
  ///
  /// Lu dans `UserDefaults` SANS `@AppStorage` : un réglage qui change une fois dans la vie de
  /// l'app n'a pas à abonner les deux cents rangées d'une page à ses notifications. Le contenu du
  /// menu est évalué AVEC le corps de la rangée (`.contextMenu { taskMenu }`), pas à son ouverture :
  /// la valeur est celle du dernier rendu, et un changement de réglage n'apparaît qu'au prochain
  /// rendu de la rangée. Acceptable pour un réglage qu'on pose une fois ; un abonnement par
  /// rangée ne le serait pas.
  private var eventCalendarMissing: Bool {
    (UserDefaults.standard.string(forKey: RemindersSync.eventCalendarStorageKey) ?? "").isEmpty
  }

  /// Le nom du calendrier désigné, retenu par les Réglages (cf.
  /// `RemindersSync.eventCalendarNameStorageKey`). Vide tant qu'ils n'ont pas été ouverts depuis
  /// cette version — d'où la formule de repli, qui dit la même chose sans nommer.
  private var eventCalendarName: String {
    UserDefaults.standard.string(forKey: RemindersSync.eventCalendarNameStorageKey) ?? ""
  }
  /// Focus de la sous-tâche en cours d'édition (clé = uuid stable, pas `persistentModelID` qui
  /// mute à l'autosave), pour poser le focus sur celle qu'on vient de créer.
  /// uuid de la sous-tâche à focaliser (clé de focus stable, cf. `SubtaskRowView`).
  @FocusState private var focusedSubtask: UUID?
  /// Dépliant de sous-tâches ouvert/fermé : permet de replier une longue checklist pour ne pas
  /// surcharger la tâche.
  ///
  /// `nil` = « pas encore touché sur cette vue » et non « fermé » : `isSubtasksExpanded` retombe
  /// alors sur ce que `SubtaskExpansion` a retenu du dernier lancement. Sans cet état à trois
  /// valeurs, il faudrait un `init` explicite pour poser la valeur de départ (les pages construisent
  /// `TaskRow` par son init mémberwise), ou la lire dans un `onAppear` — auquel cas une tâche
  /// repliée s'afficherait ouverte une image avant de se refermer sous les yeux.
  @State private var subtasksExpanded: Bool?

  @FocusState private var titleFocused: Bool
  @State private var hovering = false
  /// Compte les coches faites ICI : déclenche l'atténuation du trajet (cf. `toggleCompletion`).
  /// Un compteur et non un booléen : une coche pendant le trajet relance l'atténuation au lieu de
  /// se heurter à un état encore armé.
  @State private var relocations = 0
  /// Numéro de la session d'édition : le focus du titre, posé en fin d'ouverture, ne se pose que si
  /// la session qui l'a demandé est toujours la bonne (fermeture ou réouverture rapide entre-temps).
  @State private var editSession = 0
  /// L'édition a été ouverte par l'icône « sous-tâche » du survol : le focus doit atterrir sur une
  /// sous-tâche neuve, pas sur le titre. Remis à faux dès qu'il a servi — un drapeau qui survit à son
  /// geste ferait ouvrir la carte suivante sur une sous-tâche vide.
  @State private var pendingSubtask = false

  /// Le panneau ouvert sur cette tâche, s'il y en a un — « Quand » ou le rappel. UN état pour les
  /// deux : ils s'ancrent au même endroit, et deux ouverts à la fois sur la même rangée n'auraient
  /// aucun sens. Révélés DANS la fenêtre, plus en popover ni en feuille (cf. `PagePanel.swift`).
  @State private var panel: Panel?

  enum Panel: String {
    case when, reminder
  }

  /// Un seul point d'entrée pour tous les chemins (icône au survol, menu ▸ *Quand…*, carte
  /// d'édition, menu ▸ *Envoyer vers Rappels…*) — sans quoi ils divergeraient au premier réglage
  /// ajouté. Le fondu enveloppe la MUTATION (cf. `pagePanelFade`).
  private func openPanel(_ kind: Panel) {
    withAnimation(pagePanelFade) { panel = kind }
  }

  /// La fermeture d'un panneau (« Quand », rappel) est la fin de son geste : ce qu'il a écrit
  /// s'enregistre là (cf. `ModelContext+Edits`).
  private func closePanel() {
    withAnimation(pagePanelFade) { panel = nil }
    modelContext.saveWhenSettled()
  }

  /// La liaison que `pagePanel` attend : il ne sait que refermer, l'ouverture passe par `openPanel`.
  private var panelPresented: Binding<Bool> {
    Binding(
      get: { panel != nil },
      set: {
        guard !$0 else { return }
        panel = nil
        modelContext.saveWhenSettled()
      })
  }

  /// UN SEUL arbre de vues, jamais un if/else entre deux racines : c'est ce qui rend la
  /// transition fluide. La ligne titre (case + titre) est TOUJOURS là et garde son identité ;
  /// l'édition ne fait qu'ajouter le corps sous elle et grossir le padding. SwiftUI a donc une
  /// hauteur continue à animer — un if/else échangerait deux vues d'un coup, d'où le « snap ».
  var body: some View {
    // UNE traversée de la relation pour toute la rangée, distribuée ensuite (cf. `SubtaskTally`).
    let subtasks = SubtaskTally(task)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        TaskCheckbox(isCompleted: task.isCompleted, onToggle: toggleCompletion)
        // Durée estimée, à gauche du titre. Rien tant que rien n'est estimé — la page
        // « Aujourd'hui » est le seul endroit qui réclame l'absence de durée.
        if !isEditing, let estimate = Estimate.label(task.estimateMinutes) {
          Text(estimate)
            .font(.app(.callout))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        // DEVANT le titre, avec la durée, et pas après lui. Le titre est un `TextField`, donc
        // glouton : il prend toute la largeur restante, et tout ce qui le suit se retrouve collé
        // au bord droit de la fenêtre quelle que soit la longueur du texte. C'est ce que faisait
        // ce libellé — une colonne de gris en dents de scie, détachée des titres qu'elle qualifie.
        // Ici il rejoint le cluster des attributs de la tâche, fixe, qui se lit d'un bloc avec le
        // titre. (Le QUAND, lui, est reparti à droite : il est de largeur quasi constante et
        // forme une vraie colonne — cf. plus bas.)
        // Toujours sur UNE ligne : la ligne garde la hauteur qu'elle a dans une page de liste,
        // l'ouverture de la carte d'édition reste donc continue.
        if !isEditing, let parentTag { parentPill(parentTag) }
        titleView
        Spacer(minLength: 0)
        // Le QUAND part à DROITE, teinté. Il était à gauche du titre, comme dans Things — donc
        // dans le paquet d'attributs qu'on lit AVANT de savoir de quelle tâche il s'agit. Une
        // journée se lit par ses heures : à droite elles forment une colonne qu'on parcourt d'un
        // coup d'œil, et le titre récupère le bord gauche pour lui seul.
        //
        // Ce n'est PAS le cas de la pastille de provenance, restée à gauche : elle qualifie le
        // titre, et sa largeur varie avec un nom de projet — à droite, elle refaisait la colonne
        // en dents de scie qui l'avait fait déménager.
        //
        // Le QUAND vit DANS `trailing`, après le résumé des sous-tâches : posé avant lui, il se
        // décalait de toute la largeur de « N sous-tâches ⌄ » sur les seules lignes qui en ont, et
        // la colonne de dates cessait d'en être une.
        if !isEditing { trailing(subtasks) }
      }

      // Aperçu de la note au repos : sa première ligne sous le titre. Disparaît en édition — le
      // corps d'édition ci-dessous prend le relais avec la note complète et modifiable.
      if !isEditing && !task.notes.isEmpty { notePreview }

      // OUVERTURE PAR RÉVÉLATION, jamais par translation ni apparition sèche : la note est posée à
      // sa place définitive — `fixedSize` lui garde sa hauteur naturelle — et c'est la fenêtre qui
      // la découvre qui grandit (`editorReveal`). La fermeture, elle, l'efface (cf. ce type).
      //
      // Montée sur `isEditing` et rien d'autre, pour une raison de TEMPS. Elle l'était sur un
      // `@State` posé depuis `onChange(of: isEditing)`, avec une hauteur MESURÉE puis animée dans
      // un second `withAnimation` : trois départs (la carte, la note une passe de mesure plus tard,
      // la rangée d'actions à son `onAppear`), trois animations décalées sur une seule ouverture —
      // la note tombait à côté du reste. Une transition insérée par `isEditing` part dans la
      // transaction de la PAGE : même courbe, même image que la carte. Au retrait, SwiftUI garde la
      // note le temps de sa transition, NSTextView compris, puis la libère : plus de démontage à la
      // main.
      if isEditing {
        notesField
          .padding(.top, 12)
          // Respiration sous la note, DANS la fenêtre révélée : elle n'est plus le bas de la carte
          // (sous-tâches et rangée d'actions suivent), inutile d'y porter toute la marge basse.
          .padding(.bottom, 4)
          .fixedSize(horizontal: false, vertical: true)
          .transition(.editorReveal)
      }

      // Sous-tâches : montées au repos comme en édition, APRÈS l'éditeur de notes pour respecter
      // l'ordre titre → notes → sous-tâches. Repliées, elles ne sont pas montées du tout — un bloc
      // vide laisserait sa marge haute et gonflerait la ligne fermée de quelques points.
      if mountsSubtasks(subtasks) { subtasksSection }

      // La rangée d'actions ferme la carte, SOUS les sous-tâches. Elle était entre la note et
      // elles — donc au milieu, détachée des deux blocs qu'elle séparait. En bas et au bord droit,
      // elle se lit comme la barre d'outils de la carte. Même révélation que la note, même départ.
      if isEditing { actionRow.transition(.editorReveal) }
    }
    // Ajout/suppression d'une sous-tâche : `withAnimation` autour de la mutation ne suffit PAS —
    // SwiftData notifie le changement de relation hors de la transaction, la carte sautait donc à sa
    // nouvelle hauteur. On anime ici sur le compte, qui, lui, est observé au rendu.
    .animation(taskFlow, value: subtasks.total)
    // PAS de `.clipped()` ici. Il y en avait un, « pour borner le contenu pendant que la carte
    // s'ouvre » — écrit quand une ligne avait une hauteur FIXE. Depuis que le titre est un
    // `TextField(axis: .vertical)`, la hauteur d'une ligne dépend du repli de son texte, donc de la
    // largeur qui lui reste : cocher une tâche la fait descendre (`moveToEndOfSection`), la colonne
    // d'icônes de survol change la largeur utile au passage, le texte se replie autrement — et le
    // clip COUPAIT ce qui dépassait pendant toute l'animation. Le seul contenu qui a vraiment besoin
    // d'être borné, c'est la fenêtre de révélation de l'éditeur, et elle porte déjà son propre
    // `.clipped()` (cf. `EditorReveal`). Celui-ci n'ajoutait que le défaut.
    // PAS de `.animation(value: isEditing)` ici, et c'est le correctif du 6 août 2026 : il y en
    // avait un (`.easeOut(0.2)`), et il COUPAIT la carte en deux.
    //
    // Un `.animation(_:value:)` ne s'applique qu'à ce qui le PRÉCÈDE dans la chaîne. Celui-ci
    // couvrait donc le contenu (titre, éditeur, sous-tâches) mais PAS ce qui suit — les paddings,
    // le fond, le rayon du coin. À l'ouverture, le contenu partait en `easeOut(0.2)` pendant que le
    // cadre partait en `taskFlow` (`timingCurve(0.4, 0, 0.2, 1)`), déclenché par le `withAnimation`
    // de la page. Deux courbes de même durée mais de forme différente sur UNE seule transition :
    // le contenu prend de l'avance au début, le cadre le rattrape à la fin, et la carte se déforme
    // en s'ouvrant. C'est ce que « ça ne fait pas natif » désignait.
    //
    // Retiré plutôt qu'aligné : les CINQ pages enveloppent déjà toutes leurs transitions d'édition
    // dans `withAnimation(taskFlow)` (vérifié site par site), il n'y a donc rien à rattraper ici.
    // C'est aussi ce que la convention du projet demande — les transitions se déclenchent en
    // explicite, côté page.
    // Le padding grandit en édition : la hauteur de la carte s'ouvre autour du titre resté en place.
    // Sélection et normal partagent le même padding — le texte ne saute donc pas au clic simple.
    // Bas en édition : les sous-tâches sont désormais le dernier élément de la carte (après
    // l'éditeur), il leur faut une respiration jusqu'au bord bas.
    .padding(.top, isEditing ? 16 : 4)
    // Au repos, une tâche DÉPLIÉE finit sur une rangée de sous-tâche et non sur son titre : il lui
    // faut un peu plus de fond que les 4 pt d'une ligne simple. Repliée, elle EST une ligne simple.
    .padding(.bottom, isEditing ? 14 : (showsSubtasks(subtasks) ? 8 : 4))
    .padding(.horizontal, isEditing ? Self.editInset : rowInset)
    .background { rowBackground }
    // Le bloc ENTIER glisse (fond ET case), le retrait interne reste intact : la case tombe sur
    // `taskRowColumn`, donc sur le TEXTE d'une en-tête, et le fond un `rowInset` avant, à l'aplomb
    // de la pilule de cette en-tête. En édition, le retrait interne passe à `editInset` : on retire
    // d'autant à gauche pour que la case ne BOUGE PAS au clic — la carte s'ouvre autour d'elle, en
    // débordant seulement de ce qu'elle a gagné en respiration.
    .padding(.leading, isEditing ? taskRowColumn - Self.editInset : taskContentColumn)
    // La rangée ENTIÈRE s'atténue pendant qu'elle change de place (cf. `toggleCompletion`). Des
    // images clés plutôt qu'un aller et un retour sous deux `withAnimation` séparés d'un minuteur :
    // un seul propriétaire, qui repart de l'opacité COURANTE si une coche tombe en plein trajet.
    // `content` est opaque : `TaskRow.body` n'est pas rejoué par image.
    .keyframeAnimator(initialValue: 1.0, trigger: relocations) { content, opacity in
      content.opacity(opacity)
    } keyframes: { _ in
      Self.relocationFade
    }
    .contentShape(Rectangle())
    // Survol : révèle le ••• à droite. Clic droit : même menu que le •••, via contentShape ;
    // bascule aussi en édition, via `RightClickObserver` posé par la page (cf. ce type).
    .onHover { hovering = $0 }
    .contextMenu { taskMenu }
    // Le panneau, ancré à la LIGNE entière (pas à un bouton du menu, qui disparaît hors survol) :
    // il a ainsi toujours une ancre valide, en repos comme en édition, et se pose sous elle,
    // aligné à son bord droit — là où vivent la date et l'icône qui l'ouvrent. C'est la page qui
    // le dessine, par-dessus les rangées voisines (`PagePanelHost`) : posé ici, il ferait grandir
    // la rangée ou serait rogné par elle. La rangée ne fait que le déclarer, tant qu'il est ouvert.
    //
    // Plus un `.popover(item:)` ni une `.sheet` : deux fenêtres présentées depuis le layout, la
    // famille des plantages d'août 2026 (`PIEGES.md` § Fenêtres) — le popover plantait sur une
    // ancre qui bouge (`NSPopover showRelativeToRect:` → `addChildWindow` → `NSRemoteView`, trois
    // rapports le 5 août), la feuille jetait à chaque fermeture une fenêtre qui avait hébergé les
    // champs Titre et heures.
    .pagePanel(
      id: "\(panel?.rawValue ?? "").\(task.uuid)", isPresented: panelPresented,
      alignment: .trailing
    ) {
      switch panel {
      case .when: WhenPicker(task: task, onClose: closePanel)
      case .reminder:
        SchedulePlannerView(task: task, remindersService: remindersService, onClose: closePanel)
      case nil: EmptyView()
      }
    }
    // Le panneau tient la tâche en `@Bindable` et ne vit que tant que la rangée le déclare : une
    // rangée démontée emporte sa déclaration. On remet quand même l'état à zéro en partant, pour
    // que la rangée qui REVIENT (section repliée puis rouverte, page quittée puis reprise) ne
    // rouvre pas un panneau qu'on n'a pas redemandé. La tâche peut partir d'ailleurs, sans que la
    // rangée n'y soit pour rien (⌘Z, synchro Rappels).
    .onDisappear { panel = nil }
    // Sélection / édition / réordonnancement sont pilotés par le geste UNIQUE posé par la page
    // (cf. `dragGesture(for:)`), pour que la sélection réagisse au mouseDown sans voler le drag.
    // Le champ titre existe déjà avant l'édition (même TextField) : le focus ne peut plus se
    // poser à son .onAppear. On le pose/retire au basculement d'état — sauf si l'édition a été
    // ouverte depuis l'icône « note » (`focusNotesOnAppear`), auquel cas le focus doit atterrir dans
    // les notes, pas dans le titre.
    // Pas de sous-tâche vide : dès que le focus quitte une sous-tâche restée sans texte, on la
    // supprime (annule une création vide). Couvre aussi la fermeture de la tâche — le focus retombe
    // alors à `nil`, ce qui déclenche la vérification sur la dernière sous-tâche éditée.
    .onChange(of: focusedSubtask) { old, _ in deleteIfEmpty(old) }
    // Tâche cochée AILLEURS (capsule, MCP, Rappels, « Terminer la liste ») : le dépliant se referme
    // aussi. Une coche faite ici l'a déjà refermé dans SA transaction (cf. `toggleCompletion`) — la
    // garde évite d'en rejouer une seconde, sur une autre courbe.
    .onChange(of: task.isCompleted) { _, done in
      if done, subtasksExpanded != false {
        withAnimation(disclosureFlow) { subtasksExpanded = false }
      }
    }
    .onChange(of: isEditing) { _, editing in
      if editing {
        editSession += 1
        // Le titre, SAUF si l'édition part de l'icône « sous-tâche » du survol : le geste promet un
        // champ de sous-tâche prêt, le focus doit y aller. (Même exception qu'avait l'icône
        // « note », retirée depuis — la différence est que celle-ci ouvre un champ qui n'existait
        // pas encore, d'où la création DANS le même tick que le focus.)
        //
        // DÉCALÉ, et dans `taskFlow` : les deux sont délibérés. Un `titleFocused = true` posé nu ici
        // fige la hauteur du champ à 0 pour toute la session d'édition (`PIEGES.md` § Layout).
        //
        // Et décalé jusqu'à la FIN de l'ouverture, pas d'un seul tick : prendre le focus coûte
        // ~40 ms sur le fil principal (field editor, fenêtre de Writing Tools ; la réécriture à
        // l'identique du titre, elle, est fermée par `changesOnly`). Au tick suivant, cette image tombait au début
        // d'une animation de 0,2 s et en mangeait le quart — c'était l'à-coup du double-clic.
        // Mesuré le 24 septembre 2026 : 40–60 ms en 2ᵉ image, contre 8,3 ms partout une fois
        // décalé. Le curseur arrive quand la carte a fini de s'ouvrir, comme dans Things.
        let session = editSession
        DispatchQueue.main.asyncAfter(deadline: .now() + taskFlowDuration) {
          guard session == editSession else { return }
          if pendingSubtask {
            pendingSubtask = false
            addNewSubtask()
          } else {
            withAnimation(taskFlow) { titleFocused = true }
          }
        }
      } else {
        titleFocused = false
        // Le drapeau ne survit pas à la session : le tick qui le consomme est gardé par
        // `editSession`, donc une fermeture arrivée entre-temps le laisserait armé — et la
        // réouverture suivante de CETTE ligne s'ouvrirait sur une sous-tâche vide.
        pendingSubtask = false
        // Invalide un focus encore en attente : il viserait une carte déjà refermée.
        editSession += 1
      }
    }
    // Les transitions d'ÉTAT (normal ↔ select ↔ édition) sont déclenchées en explicite
    // (`withAnimation`) côté page : une ligne au repos ne porte rien à animer pour elles.
    //
    // Ce commentaire affirmait « Pas de .animation(value:) ici ». C'était faux — il y en avait
    // trois, dont une qui cassait l'ouverture de la carte (cf. plus haut). Il en reste DEUX, et
    // chacune anime quelque chose que le `withAnimation` de la page ne peut pas atteindre :
    //
    // - `value: task.subtasks.count` — SwiftData notifie un changement de relation HORS de la
    //   transaction, un `withAnimation` autour de la mutation ne le capture donc pas ;
    // - `value: hovering` dans `trailing` — le survol est un état local à la rangée, aucune page
    //   ne le déclenche.
    //
    // La règle qui s'en dégage, et qui vaut pour la prochaine : un `.animation(value:)` ne se
    // justifie que pour un changement qu'AUCUNE transaction de page ne couvre. Dès qu'une page
    // pilote l'état, c'est elle qui anime, et un modificateur posé ici entre en concurrence avec
    // elle sur une partie seulement de la rangée.
  }

  // MARK: Titre

  /// La coche : la rangée GLISSE à sa nouvelle place, atténuée le temps du trajet — elle passe
  /// « derrière » les autres au lieu de les recouvrir de son texte — puis retrouve sa pleine opacité
  /// en arrivant.
  ///
  /// Le glissement n'est possible que parce que la rangée voyage d'UN bloc : titre et case sont
  /// tous deux dessinés par SwiftUI au repos (cf. `titleView`). Avant, le titre était le champ
  /// AppKit, qui sautait à l'arrivée pendant que la case glissait (30 octobre 2026) ; on avait
  /// alors remplacé le glissement par un fondu, abandonné une fois la cause corrigée.
  ///
  /// UNE transaction : le déplacement, le repli des sous-tâches et le départ de l'atténuation.
  /// C'étaient trois propriétaires — l'atténuation, le déplacement, puis un `onChange` qui repliait
  /// une image plus tard sur `disclosureFlow` (un ressort) — et un minuteur pour rétablir
  /// l'opacité. Le repli prend `taskInsert` et non `disclosureFlow` : ce n'est pas un geste de
  /// dépliant mais une partie du déplacement, et sur deux courbes la rangée se déformait en route.
  ///
  /// Aucun clic perdu : un second clic pendant le trajet décoche (ou recoche), la rangée repart
  /// d'où elle est, l'atténuation reprend de l'opacité courante. L'ancienne garde l'ignorait en
  /// silence pendant 0,2 s.
  ///
  /// Le repli n'est PAS retenu, contrairement au clic sur le chevron : c'est une conséquence de la
  /// coche, pas une préférence. Décochée puis relancée, la tâche retrouve l'état CHOISI.
  private func toggleCompletion() {
    withAnimation(taskInsert) {
      TaskCompletion.toggle(
        task, placement: .relocate, in: modelContext, push: remindersService.pushCompletion)
      if task.isCompleted { subtasksExpanded = false }
      relocations += 1
    }
    onCompletionChanged()
  }

  /// Atténuée tout de suite (« je passe derrière »), puis pleine sur la fin du glissement
  /// (`taskInsert`, 0,35 s) : à 0,2 s la rangée est presque arrivée, elle s'y pose pleine. Mêmes
  /// durées que l'aller-retour qu'elle remplace.
  private static var relocationFade: some Keyframes<Double> {
    KeyframeTrack {
      LinearKeyframe(relocatingOpacity, duration: 0.08, timingCurve: .easeOut)
      LinearKeyframe(relocatingOpacity, duration: 0.12)
      LinearKeyframe(1, duration: 0.15, timingCurve: .easeOut)
    }
  }
  /// Opacité pendant le trajet : assez basse pour que les textes croisés ne se mêlent pas, assez
  /// haute pour qu'on suive la tâche des yeux.
  static let relocatingOpacity = 0.3

  /// Le titre est UN SEUL et même `TextField` pour le repos (tâche active) ET l'édition : aucune
  /// bascule d'identité de vue entre les deux, donc SwiftUI n'échange rien. C'est ce qui
  /// supprime l'impression de « rechargement » — un `Text` au repos puis un `TextField` en
  /// édition sont deux types distincts que SwiftUI détruit/recrée en fondu croisé, d'où le
  /// shimmer sur une donnée pourtant identique.
  ///
  /// Au repos le champ ne capte pas les clics (`allowsHitTesting(false)`) : le clic va à la ligne
  /// (sélection), pas au curseur.
  /// Titre : TOUJOURS le même `TextField`, y compris pour une tâche complétée — invisible au repos,
  /// où un `Text` le recouvre (cf. plus bas pour pourquoi). Aucune bascule
  /// `Text` ↔ `TextField` — ce qui garantit une identité de vue stable (pas de shimmer) ET une
  /// gestion clavier cohérente : un champ recréé à l'édition d'une tâche complétée avait un field
  /// editor « frais » qui avalait le premier Échap, d'où le double appui pour fermer.
  /// Le barré (qu'un `TextField` ne rend pas sur son contenu) est tracé en overlay au repos.
  ///
  /// `axis: .vertical` : un titre trop long pour la ligne REVIENT à la ligne au lieu de déborder du
  /// viewport (`TextField` à axe horizontal ne fait jamais ça, il défile en interne sans jamais
  /// grandir). Pas de `lineLimit` : la tâche s'affiche en entier, quelle que soit sa longueur.
  /// Enter n'insère jamais de retour à la ligne dans un titre — un champ vertical le ferait par
  /// défaut (le field editor absorbe Entrée avant `onSubmit`, qui ne se déclenche plus dans ce
  /// mode), d'où l'interception : Entrée termine TOUJOURS l'édition, comme avant.
  private var titleView: some View {
    // Le champ donne sa taille au titre (il grandit pendant la frappe), le `Text` se pose dessus.
    titleField
      .overlay(alignment: .leading) { titleText }
  }

  private var titleField: some View {
    TextField("Nouvelle tâche", text: $task.title.changesOnly, axis: .vertical)
      .textFieldStyle(.plain)
      .font(.app(.body))
      .foregroundStyle(titleColor)
      .focused($titleFocused)
      .allowsHitTesting(isEditing)
      // `allowsHitTesting` ne ferme que la porte de la SOURIS. Le champ restait dans la boucle de
      // tabulation d'AppKit, donc « attrapable » au clavier — et AppKit attrape tout seul : quand
      // une fenêtre auxiliaire se referme (le panneau de date, alors un popover), il repose le
      // premier répondeur sur le premier champ texte venu de la fenêtre. Résultat mesuré le 5 août
      // 2026 : le curseur atterrissait dans le titre d'une tâche AU HASARD, éditable sans que la
      // ligne soit en édition — donc sans le `withAnimation`, sans la carte ouverte, et sans que ⌫
      // ni ↑/↓ ne sachent qu'un champ avait la main.
      //
      // C'est le même défaut que `WindowConfigurator` neutralise au lancement avec
      // `makeFirstResponder(nil)` : lui traite le symptôme une fois, celui-ci ferme la porte.
      .focusable(isEditing)
      .onKeyPress(phases: .down) { press in
        guard press.key == .return else { return .ignored }
        onEndEditing()
        return .handled
      }
      // AU REPOS, ce n'est PAS le champ qu'on voit : il s'efface derrière un `Text`, et ne
      // reparaît qu'en édition. Lui seul sait BARRER (un `TextField` ne barre pas son contenu), et
      // c'est un `Text` ordinaire, rendu par SwiftUI comme la case.
      //
      // Le champ reste MONTÉ, et c'est l'opacité qui bascule — jamais un `if` entre `Text` et
      // `TextField` : ce serait échanger deux identités de vue (shimmer, field editor neuf qui
      // avale le premier Échap, cf. plus haut). Même vue, même focus, même hauteur : c'est le champ
      // invisible donne sa taille à la rangée, le `Text` se pose dessus.
      .opacity(isEditing ? 1 : 0)
  }

  private var titleText: some View {
    // TOUJOURS monté, et c'est l'opacité qui bascule — jamais un `if`. Une vue INSÉRÉE pendant
    // une transaction qui déplace la rangée ne suit pas le déplacement : SwiftUI la fait
    // paraître directement à sa place d'arrivée (c'était le titre barré en double).
    //
    // Barré pour une tâche cochée : lui seul sait barrer, et il revient à la ligne comme le
    // champ qu'il recouvre (même police, même largeur).
    //
    // ponytail: un `Text` par rangée en plus du champ — mesuré négligeable (un `Text` à la
    // place du champ ne changeait rien au coût par image, cf. `PIEGES.md`). Le reprendre si un
    // banc dit le contraire sur une très longue liste.
    Text(task.title.isEmpty ? "Nouvelle tâche" : task.title)
      .font(.app(.body))
      .foregroundStyle(titleColor)
      .strikethrough(task.isCompleted)
      // LE correctif du décalage titre/case (30 octobre 2026). Un `Text` dont le contenu change dans
      // une transaction animée — ici le barré et le gris de la coche — joue sa propre transition de
      // contenu, qui ne suit pas le déplacement de la rangée : image par image, seul le titre de
      // la tâche cochée filait devant sa case, les rangées dont le texte ne changeait pas restaient
      // d'un bloc. Sans elle, l'aspect change d'un coup et le titre voyage avec sa case.
      .contentTransition(.identity)
      .frame(maxWidth: .infinity, alignment: .leading)
      .opacity(isEditing ? 0 : 1)
      .allowsHitTesting(false)
      // Le champ reste l'élément accessible : le lire deux fois serait du bruit.
      .accessibilityHidden(true)
  }

  private var titleColor: HierarchicalShapeStyle {
    task.isCompleted ? .secondary : (task.title.isEmpty ? .tertiary : .primary)
  }

  // MARK: Rangée d'actions

  /// Les actions de la carte : sous-tâche, date et priorité — la sous-tâche À GAUCHE du
  /// calendrier, dans le même ordre qu'au survol. Retirée un temps parce que chaque clic posait une
  /// sous-tâche vide de plus ; c'est `addNewSubtask` qui est devenu idempotent, pas le bouton qui
  /// devait disparaître : la carte ouverte masque la colonne du survol, il n'y avait donc plus
  /// AUCUN moyen visible d'ajouter une première sous-tâche une fois dedans.
  private var actionRow: some View {
    HStack(spacing: 16) {
      // Collée au bord DROIT de la carte, comme avant son déménagement en bas : à gauche elle
      // s'alignait sur la colonne du contenu et se lisait comme une troisième sous-tâche.
      Spacer(minLength: 0)
      Button(action: addNewSubtask) { actionIcon("checklist") }
        .buttonStyle(.plain)
        .help("Ajouter une sous-tâche")
      dateControl
      priorityControl
    }
    .padding(.top, 10)
  }

  // MARK: Notes

  /// `TextEditor` (et pas un `TextField`, cf. `notesBox` de la page de liste) : un `TextField`
  /// multiligne (`axis: .vertical`) n'insère pas de vrai retour à la ligne sur Entrée/Maj+Entrée,
  /// seul `TextEditor` le fait nativement. Aligné sous le titre (case 16 + espace 10), pas sous
  /// la case.
  private var notesField: some View {
    ZStack(alignment: .topLeading) {
      if task.notes.isEmpty {
        // Aucun retrait propre : le retrait est posé une seule fois sur le ZStack (padding
        // commun ci-dessous), donc le placeholder part exactement du même x que le texte tapé.
        Text("Notes")
          .foregroundStyle(.tertiary)
          .allowsHitTesting(false)
      }
      RichTextEditor(
        data: $task.notes.changesOnly,
        font: .app(),
        textColor: .labelColor,
        // Entrée valide la tâche (comme le titre) plutôt que d'ouvrir une ligne dans la note :
        // le retour à la ligne reste possible, mais seulement via Maj+Entrée.
        handleReturn: { shiftHeld in
          guard !shiftHeld else { return false }
          onEndEditing()
          return true
        }
      )
      .fixedSize(horizontal: false, vertical: true)
    }
    .font(.app(.body))
    .foregroundStyle(.secondary)
    .padding(.leading, 26)
  }

  // MARK: Fond

  /// UN SEUL fond pour les trois états, jamais deux formes qui se remplacent — c'est ce qui rend
  /// la transition select→édition fluide (la pilule GRANDIT en carte au lieu qu'une carte d'une
  /// autre forme apparaisse par-dessus). La même `RoundedRectangle` est toujours là ; seuls des
  /// nombres varient, et comme la bascule d'état est enveloppée d'un `withAnimation` côté page,
  /// SwiftUI les interpole :
  /// - `cornerRadius` 8 → 14 : le coin s'ouvre en même temps que la hauteur.
  /// - calque de sélection : visible en SÉLECTION SEULE (`isSelected && !isEditing`), jamais sous
  ///   la carte. S'il restait à pleine opacité pendant l'édition, la fermeture (blanc + sélection
  ///   qui s'effacent ensemble) le laisserait transparaître une fraction de seconde sous le blanc
  ///   qui part → un flash « edit → select → normal ». Caché en édition, il n'a rien à révéler.
  /// - calque blanc : ne monte qu'en édition, par-dessus la sélection → à l'ouverture la pilule
  ///   « devient » carte (crossfade sélection→blanc sur le même rect qui grandit).
  /// - bordure : ne se révèle qu'en édition.
  /// On n'interpole PAS entre deux `Color` dynamiques (sélection ↔ blanc système), ce qui
  /// scintille ; on anime l'OPACITÉ de calques à couleur fixe, c'est stable.
  ///
  /// L'ombre reste à zéro hors édition : un `.shadow` réellement rendu sur chaque ligne force un
  /// rendu offscreen et fait saccader le scroll. À couleur `.clear` / rayon 0, Core Animation
  /// court-circuite la passe d'ombre — le coût n'existe que sur la ligne éditée (une seule à la fois).
  /// ponytail: si le scroll saccade malgré le rayon nul, remettre l'ombre derrière un garde d'état.
  private var rowBackground: some View {
    let radius: CGFloat = isEditing ? 14 : 8
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return ZStack {
      shape.fill(rowSelectionFill).opacity(isSelected && !isEditing ? 1 : 0)
      shape.fill(Color(nsColor: .controlBackgroundColor)).opacity(isEditing ? 1 : 0)
      shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        .opacity(isEditing ? 1 : 0)
    }
    .shadow(
      color: .black.opacity(isEditing ? 0.18 : 0),
      radius: isEditing ? 12 : 0, y: isEditing ? 4 : 0)
  }

  // MARK: Date

  /// Tag de jour planifié (`when`), à DROITE de la ligne : capsule teintée à la couleur de
  /// la page. Rien si aucune date.
  ///
  /// Sur une page qui ne montre pas les dates (« Aujourd'hui », où le jour est implicite), l'HEURE
  /// reste affichée seule : c'est la seule chose que la page ne dit pas déjà, et c'est justement ce
  /// qui ordonne une journée.
  @ViewBuilder
  private var dateTag: some View {
    if let when = task.when {
      // Chaque libellé est mis en forme DANS la branche qui l'affiche, jamais au-dessus : une date
      // formatée pour toutes les lignes de toutes les pages puis jetée par « Aujourd'hui » (qui ne
      // montre que l'heure) n'est pas gratuite, et une ligne se redessine plusieurs fois par image
      // pendant une animation.
      if showsDate {
        TokenPill(text: TokenPill.schedule(when, minutes: task.whenMinutes), tint: tint)
      } else if let minutes = task.whenMinutes {
        TokenPill(text: TokenPill.time(minutes), tint: tint)
      }
    }
  }

  /// La provenance de la tâche, en pastille teintée à la couleur du projet, avec son nom.
  ///
  /// Teintée plutôt que grise parce que c'est ce que la couleur sert déjà à dire ailleurs — c'est
  /// la même que l'icône du projet dans la sidebar et que ses anneaux de progression. Une page qui
  /// mélange les provenances devient donc lisible d'un coup d'œil, sans lire les noms.
  /// Gris quand il n'y a pas de couleur à montrer : une liste hors projet n'en porte pas.
  ///
  /// ponytail: pas de largeur maximale — un nom de projet à rallonge rognerait la place du titre.
  /// Si ça arrive, `.frame(maxWidth:)` sous le `fixedSize` avec `.truncationMode(.tail)`.
  private func parentPill(_ tag: TaskParentTag) -> some View {
    // Toutes dynamiques (`PaletteColor` passe par les `systemXxx`, `.primary`/`.secondary` sont
    // hiérarchiques) : rien à doubler pour le mode sombre.
    let tint = tag.color?.color
    // Pas de point devant le nom : la capsule teintée dit déjà la couleur, le point la répétait.
    return Text(tag.title)
      .font(.app(11, weight: .medium))
      .lineLimit(1)
      .foregroundStyle(tint ?? Color.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(tint?.opacity(0.12) ?? Color.primary.opacity(0.06), in: Capsule())
      .fixedSize()
  }

  private var dateControl: some View {
    Button {
      openPanel(.when)
    } label: {
      actionIcon("calendar", active: task.when != nil)
    }
    .buttonStyle(.plain)
  }

  /// L'état du dépliant : celui de cette vue s'il a été touché, sinon celui retenu du dernier
  /// lancement. Un simple appel de `Set.contains` — pas de lecture de `UserDefaults` par rangée
  /// (cf. `SubtaskExpansion`).
  private var isSubtasksExpanded: Bool {
    subtasksExpanded ?? SubtaskExpansion.isExpanded(task)
  }

  /// En édition, toujours tout afficher (on manipule les sous-tâches) ; en mode normal, le repli
  /// est piloté par `isSubtasksExpanded` — et le temps d'un glissement, par `collapsedForDrag`, qui
  /// l'emporte sur les deux.
  private func showsSubtasks(_ subtasks: SubtaskTally) -> Bool {
    !collapsedForDrag && mountsSubtasks(subtasks)
  }

  /// Montées, mais pas forcément visibles : un glissement les garde dans l'arbre, à hauteur nulle
  /// et transparentes (cf. `subtasksSection`). Démontées au repli puis remontées au dépôt, elles
  /// naissaient à leur place FINALE pendant que le titre, lui, finissait son trajet : elles
  /// sortaient du flux de leur parente au lieu de la suivre.
  /// ponytail: une rangée tirée garde ses sous-tâches construites — quelques lignes, une seule
  /// rangée, et `TaskRow.body` n'est pas rejoué par image (cf. `TaskRowDragLayer`).
  private func mountsSubtasks(_ subtasks: SubtaskTally) -> Bool {
    !subtasks.isEmpty && (isEditing || isSubtasksExpanded)
  }

  private var subtasksSection: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(task.orderedSubtasks, id: \.uuid) { subtask in
        SubtaskRowView(
          subtask: subtask,
          isEditing: isEditing,
          focus: $focusedSubtask,
          onEnter: { enterOnSubtask(subtask) },
          onDelete: { removeSubtask(subtask) }
        )
        // En ÉDITION, la rangée se fond en glissant depuis le haut pendant que la carte s'ouvre ;
        // sans transition elle apparaît nette d'un coup au milieu d'une hauteur encore en mouvement.
        // AU REPOS, fondu seul : la réouverture d'après un glissement se joue pendant que la tâche
        // atterrit, et le glissé depuis le haut faisait de chaque sous-tâche une seconde ligne
        // déplacée. Seule la parente se déplace ; ses sous-tâches la suivent déjà (le décalage du
        // glissement s'applique à la rangée entière) et ne font que paraître.
        .transition(isEditing ? .opacity.combined(with: .move(edge: .top)) : .opacity)
      }
    }
    .transition(.opacity)
    // Aligné sur le DÉBUT DU TEXTE du titre (case 16 + espace 10 = 26), comme l'aperçu de note :
    // les cases des sous-tâches partent de cette colonne.
    .padding(.leading, 26)
    // Flèche de filiation, dans la gouttière laissée par ce retrait : elle descend de la case de la
    // tâche parente vers la PREMIÈRE sous-tâche, et elle seule — répétée sur chaque rangée, elle
    // ferait une colonne de bruit là où une seule suffit à dire « ce qui suit dépend d'au-dessus ».
    // En overlay et non dans un HStack : elle ne prend aucune place, la colonne des cases ne bouge
    // donc pas selon qu'elle est là ou non.
    .overlay(alignment: .topLeading) {
      Image(systemName: "arrow.turn.down.right")
        .font(.app(11))
        .foregroundStyle(.tertiary)
        // Largeur de la case parente : la flèche est centrée dessous, pas collée au bord.
        .frame(width: 16)
        .padding(.top, 2)
    }
    .padding(.top, isEditing ? 10 : 5)
    // APRÈS la flèche, qu'elle couvre aussi. Transparente le temps du geste ; au dépôt, elle se
    // fond en suivant sa parente (cf. `TaskDragCollapse.reset`).
    .opacity(collapsedForDrag ? 0 : 1)
    // Le repli du glissement : hauteur NULLE, la vue reste montée. C'est ce qui la fait suivre sa
    // parente au dépôt — elle existe déjà, sa position s'anime avec la rangée au lieu de naître à
    // l'arrivée. Le débordement est transparent et ne prend aucune place.
    .frame(height: collapsedForDrag ? 0 : nil, alignment: .top)
    .allowsHitTesting(!collapsedForDrag)
  }

  /// Résumé du dépliant, POSÉ SUR LA LIGNE DU TITRE (à droite) et non dans un bloc sous elle :
  /// anneau de progression + « N sous-tâches » + chevron de repli. Le bloc précédent (trait +
  /// en-tête en gras sur sa propre ligne) doublait la hauteur d'une tâche à sous-tâches et cassait
  /// l'alignement de la liste ; ici la tâche garde exactement la hauteur d'une ligne simple.
  /// Absent en édition : la liste y est toujours dépliée, il n'y a rien à replier.
  private func subtasksSummary(_ subtasks: SubtaskTally) -> some View {
    let total = subtasks.total
    return Button {
      // Le SEUL geste qui exprime une préférence, donc le seul qu'on retienne. `withAnimation`
      // enveloppe l'écriture du `@State`, qui est ce qui rend ; l'enregistrement à côté n'a pas à
      // entrer dans la transaction (cf. `SubtaskExpansion`).
      let next = !isSubtasksExpanded
      withAnimation(disclosureFlow) { subtasksExpanded = next }
      SubtaskExpansion.set(next, for: task)
    } label: {
      HStack(spacing: 6) {
        SubtaskProgressRing(fraction: subtasks.fraction)
          .frame(width: 12, height: 12)
        Text("\(total) sous-tâche\(total > 1 ? "s" : "")")
          .font(.app(.callout))
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .fixedSize()
        Image(systemName: "chevron.right")
          .font(.app(11, weight: .semibold))
          .foregroundStyle(.tertiary)
          // Sur `showsSubtasks` et non sur `subtasksExpanded` : pendant un glissement le dépliant
          // est fermé sans que le chevron n'ait été touché, et un chevron qui pointe vers le bas
          // au-dessus de rien est un mensonge à l'écran.
          .rotationEffect(.degrees(showsSubtasks(subtasks) ? 90 : 0))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  /// Ajoute une sous-tâche vide, déplie le dépliant (pour la voir) et pose le focus dessus.
  /// `withAnimation` : sans lui la carte saute à sa nouvelle hauteur (la mutation SwiftData tombe
  /// hors transaction animée) — cf. `removeSubtask`/`deleteIfEmpty`, même raison.
  ///
  /// Une sous-tâche encore VIDE reprend le focus au lieu d'en poser une deuxième : deux clics ne
  /// laissent qu'un champ à remplir, jamais une pile de lignes blanches.
  private func addNewSubtask() {
    if let blank = task.subtasks.first(where: {
      $0.title.trimmingCharacters(in: .whitespaces).isEmpty
    }) {
      focusedSubtask = blank.uuid
      return
    }
    withAnimation(taskFlow) {
      subtasksExpanded = true
      focusedSubtask = task.addSubtask().uuid
    }
  }

  /// Entrée sur une sous-tâche : vide → termine (défocalise) ; non vide → nouvelle sous-tâche + focus.
  /// ponytail: la nouvelle va toujours en FIN (pas d'insertion au milieu) — sans réordonnancement,
  /// le flux « taper, Entrée, taper » reste toujours sur la dernière, donc « en dessous » en pratique.
  private func enterOnSubtask(_ subtask: Subtask) {
    if subtask.title.trimmingCharacters(in: .whitespaces).isEmpty {
      focusedSubtask = nil
    } else {
      // Même transaction que `addNewSubtask` : sans elle la rangée surgit et la carte saute.
      withAnimation(taskFlow) { focusedSubtask = task.addSubtask().uuid }
    }
  }

  /// Suppression d'une sous-tâche (corbeille au survol ou clic droit).
  private func removeSubtask(_ subtask: Subtask) {
    withAnimation(taskFlow) { modelContext.delete(subtask) }
    modelContext.saveWhenSettled()
  }

  /// Un choix de menu écrit, puis enregistre : c'est la fin de son geste (cf. `ModelContext+Edits`).
  private func commit(_ change: () -> Void) {
    change()
    modelContext.saveWhenSettled()
  }

  /// Supprime la sous-tâche d'uuid donné si son titre est vide (appelé au départ du focus). Suppression
  /// d'un SEUL objet retrouvé par uuid — pas d'énumération de `task.subtasks` pendant la mutation
  /// (le piège qui a causé le crash `_maintainInverseRelationship`).
  private func deleteIfEmpty(_ uuid: UUID?) {
    guard let uuid,
      let subtask = task.subtasks.first(where: { $0.uuid == uuid }),
      subtask.title.trimmingCharacters(in: .whitespaces).isEmpty
    else { return }
    withAnimation(taskFlow) { modelContext.delete(subtask) }
    // Souvent juste APRÈS la fin de l'édition (le focus retombe à `nil` en la fermant) : sa
    // demande rejoint celle de l'édition, un seul enregistrement pour les deux.
    modelContext.saveWhenSettled()
  }

  // MARK: Actions au survol / clic droit

  // L'icône « note » a été RETIRÉE du survol. Elle existait pour rendre le champ notes devinable,
  // mais son geste — ouvrir l'édition de la tâche — est déjà celui du clic sur la ligne, et le
  // double emploi se voyait : posée à côté de l'icône calendrier, qui elle fait quelque chose de
  // précis SANS ouvrir l'édition, elle donnait deux icônes voisines dont une seule tenait la
  // promesse de son affordance. Le champ notes reste atteignable par le clic sur la ligne et par
  // le menu ▸ ••• , et son aperçu (`notePreview`) dit déjà qu'il y a quelque chose à lire.

  /// Aperçu de la note au repos : sa première ligne en gris, tronquée. Rappelle le CONTENU de la
  /// note sans l'ouvrir — une simple icône dirait juste « il y en a une », pas ce qu'elle contient.
  /// Aligné sous le titre (case 16 + espace 10 = 26), comme le champ d'édition. Une ligne : les
  /// retours à la ligne sont repliés en amont (cf. `NotesCodec.plainText`).
  private var notePreview: some View {
    Text(NotesCodec.plainText(task.notes))
      .font(.app(.body))
      .foregroundStyle(.primary)
      .lineLimit(1)
      .truncationMode(.tail)
      .padding(.leading, 26)
  }

  /// Icône « calendrier » au survol : elle ouvre le sélecteur « Quand » SUR-LE-CHAMP, sans passer
  /// par l'édition. C'est le geste que son affordance promet — avant, l'icône n'existait que dans
  /// la carte d'édition, donc dater une tâche demandait d'abord de l'ouvrir, puis de recliquer au
  /// même endroit. C'est le MÊME panneau que le menu ▸ *Quand…* et que celui de la carte d'édition :
  /// les trois chemins passent par `openPanel`, un seul panneau, dessiné par la page.
  private var dateHint: some View {
    Button {
      openPanel(.when)
    } label: {
      Image(systemName: "calendar")
        .font(.app(13, weight: .regular))
        .foregroundStyle(task.when != nil ? tint : Color.secondary)
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Quand…")
  }

  /// Icône « sous-tâche » au survol : elle ouvre la carte AVEC une sous-tâche vide déjà focalisée.
  /// Même raison que le calendrier ci-dessus — ajouter une sous-tâche demandait d'ouvrir la carte
  /// (double-clic), puis de trouver l'icône checklist dans sa rangée d'actions, pour un geste qu'on
  /// répète. Ici le premier clic fait les trois.
  ///
  /// C'est le seul chemin du survol qui ENTRE en édition : une sous-tâche se tape, il faut donc le
  /// champ — contrairement à une date, qui se choisit dans un panneau.
  ///
  /// Même glyphe et même infobulle que le bouton de la capsule (`QuickEntryView.subtaskButton`) :
  /// c'est le même geste, il ne peut pas se présenter autrement d'un endroit à l'autre.
  private var subtaskHint: some View {
    Button {
      // En édition la colonne de survol n'est pas rendue, donc ce cas n'arrive pas depuis la
      // souris ; il garantit seulement que le drapeau ne peut pas rester armé.
      if isEditing {
        addNewSubtask()
      } else {
        pendingSubtask = true
        onBeginEditing()
      }
    } label: {
      Image(systemName: "checklist")
        .font(.app(13, weight: .regular))
        .foregroundStyle(Color.secondary)
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Ajouter une sous-tâche")
  }

  /// Colonne réservée EN PERMANENCE aux icônes de survol (sous-tâche + calendrier + •••), vide ou
  /// non. C'est elle qui garantit que le résumé des sous-tâches ne bouge pas quand la souris entre
  /// dans la ligne. Trois icônes de 22 pt, 6 pt entre elles, et les 4 pt de marge que la colonne a
  /// toujours eus.
  private static let hoverActionsWidth: CGFloat = 82

  /// Zone de droite, collée au bord. Le résumé des sous-tâches porte un chevron, donc une cible de
  /// clic : il est ANCRÉ, la colonne de survol lui garde sa place à droite, vide ou non. Le faire
  /// glisser comme le reste se retournait contre l'utilisateur — il voit le chevron, il y va, et le
  /// chevron s'échappe sous son curseur au moment précis où le survol commence. Une cible de clic ne
  /// se déplace jamais au survol.
  ///
  /// L'animation est bornée à `value: hovering` : elle ne se recalcule qu'au survol, pas au scroll.
  private func trailing(_ subtasks: SubtaskTally) -> some View {
    HStack(spacing: 8) {
      if !subtasks.isEmpty { subtasksSummary(subtasks) }
      // APRÈS le résumé : la date est la dernière chose avant la colonne de survol, donc à la même
      // abscisse sur toutes les lignes, avec ou sans sous-tâches.
      dateTag
      // MONTÉE au survol seulement, pas cachée par une opacité nulle. Une vue invisible coûte
      // plein tarif (cf. `CLAUDE.md`), et celle-ci plus que toute autre : le `•••` est un menu
      // AppKit, une vraie vue native par rangée — créée à chaque ligne qui apparaît, replacée à
      // chaque image d'une animation qui déplace les rangées. Une seule rangée est survolée à la
      // fois : c'est la seule qui en a besoin.
      if hovering {
        HStack(spacing: 6) {
          subtaskHint
          dateHint
          Menu {
            taskMenu
          } label: {
            Image(systemName: "ellipsis")
              .font(.app(14, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 22, height: 22)
              .contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
        }
        // Largeur FIXE, pas la largeur réelle du contenu : sans elle la colonne vaudrait 54 pt sur
        // une tâche sans notes et 26 sur une tâche qui en a, et le résumé ne serait plus aligné
        // d'une ligne à l'autre.
        .frame(width: Self.hoverActionsWidth, alignment: .trailing)
        // Le fondu d'avant, explicite : la colonne entre et sort au lieu de changer d'opacité.
        .transition(.opacity)
      } else {
        // Sa place reste réservée : rien ne bouge à droite quand la souris entre dans la ligne.
        Color.clear.frame(width: Self.hoverActionsWidth, height: 22)
      }
    }
    .animation(.easeOut(duration: 0.15), value: hovering)
  }

  /// Menu partagé par le ••• et le clic droit.
  /// Un sous-menu par projet. « Sans liste » en tête, même pour un projet qui n'a aucune liste : la
  /// tâche reste dans « Tâches », rattachée au projet (cf. `TaskItem.inboxProject`).
  private func projectMenus(_ projects: [MoveTargets.ProjectGroup]) -> some View {
    ForEach(projects) { group in
      Menu(group.title) {
        Button("Sans liste") { onMove(.project(group.project)) }
        if !group.lists.isEmpty { Divider() }
        ForEach(group.lists) { target in
          Button(target.title) { onMove(.list(target)) }
        }
      }
    }
  }

  @ViewBuilder
  private var taskMenu: some View {
    // Les deux mêmes raccourcis qu'en tête de `WhenPicker`, mêmes symboles : c'est le même geste,
    // il ne peut pas se présenter autrement d'un endroit à l'autre. Le panneau reste pour le reste.
    Button {
      commit { task.when = Calendar.current.startOfDay(for: Date()) }
    } label: {
      Label("Aujourd'hui", systemImage: SmartList.today.systemImage)
    }
    Button {
      let today = Calendar.current.startOfDay(for: Date())
      commit { task.when = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today }
    } label: {
      Label("Demain", systemImage: "sunrise.fill")
    }
    Button {
      openPanel(.when)
    } label: {
      Label("Quand…", systemImage: "calendar")
    }
    Menu {
      if moveTargets.isEmpty {
        Text("Aucune autre liste")
      } else {
        // Un projet est ce qu'on cherche d'abord en rangeant une tâche : les projets, rangés comme
        // dans la sidebar (cf. `MoveTargets.areas`) — la zone nomme sa section, sans quoi deux
        // projets homonymes seraient indiscernables. Les listes libres en dernier.
        ForEach(moveTargets.areas) { area in
          if let title = area.title {
            Section(title) { projectMenus(area.projects) }
          } else {
            projectMenus(area.projects)
          }
        }
        let loose = moveTargets.looseLists
        if !loose.isEmpty {
          Divider()
          ForEach(loose) { target in
            Button(target.title) { onMove(.list(target)) }
          }
        }
      }
    } label: {
      // Une tâche sans projet n'est pas « déplacée », elle est CLASSÉE — c'est le geste qui
      // manquait à la page « Tâches », où tout le non-classé arrive.
      Label(
        task.project == nil ? "Assigner la tâche" : "Déplacer vers…", systemImage: "arrow.right")
    }
    // Durée estimée : elle n'a d'effet visible que dans « Aujourd'hui » (la barre de capacité),
    // mais elle se pose ici, là où l'on planifie.
    // DEUX sections nommées, parce que ce menu porte deux idées différentes et que les empiler
    // sans les nommer ne marchait pas : une durée est d'abord une ESTIMATION (c'est elle que la
    // barre de capacité d'« Aujourd'hui » additionne), l'agenda n'est qu'une DESTINATION possible.
    // Une ligne « choisir le calendrier » posée en bas de la liste des durées se lisait comme une
    // durée de plus, et arrivait après que le choix soit fait — trop tard pour informer.
    Menu {
      // L'agenda EN TÊTE, et dans les deux états. La question « est-ce que poser 1 h va réserver
      // une heure dans mon agenda ? » se pose en ouvrant ce menu — elle doit trouver sa réponse
      // avant les chiffres, pas après le choix. Le réglage manquant se propose donc ici aussi :
      // personne ne peut deviner qu'un calendrier se désigne dans les Réglages.
      Section("Agenda") {
        if eventCalendarMissing {
          Button("Synchroniser les durées avec un calendrier…") {
            SettingsTab.select(.tasks)
            openSettings()
          }
        } else {
          // La coche est DANS le texte, pas un `systemImage` : macOS n'affiche pas les icônes des
          // items de ces menus (le soleil d'« Aujourd'hui » ne se voit nulle part). Elle est
          // là pour se lire d'un coup d'œil, sans lire la phrase.
          Text(
            eventCalendarName.isEmpty
              ? "✓ Synchronisé avec votre calendrier"
              : "✓ Synchronisé avec « \(eventCalendarName) »")
        }
      }
      Section("Estimation") {
        ForEach(Estimate.presets, id: \.self) { minutes in
          Button(Estimate.label(minutes) ?? "") { commit { task.estimateMinutes = minutes } }
        }
        if task.estimateMinutes > 0 {
          Button("Retirer la durée") { commit { task.estimateMinutes = 0 } }
        }
      }
    } label: {
      Label("Durée…", systemImage: "timer")
    }
    Button {
      openPanel(.reminder)
    } label: {
      Label(
        task.reminderIdentifier == nil ? "Envoyer vers Rappels…" : "Modifier le rappel…",
        systemImage: "bell")
    }
    Divider()
    Button {
      onDuplicate()
    } label: {
      Label("Dupliquer", systemImage: "plus.square.on.square")
    }
    Button(role: .destructive) {
      onDelete()
    } label: {
      Label("Supprimer", systemImage: "trash")
    }
  }

  // MARK: Priorité

  private var priorityControl: some View {
    Menu {
      // `.none` est dans allCases : il fait office de « retirer », pas besoin d'un bouton
      // séparé.
      ForEach(Priority.allCases) { priority in
        Button {
          commit { task.priority = priority }
        } label: {
          Label(priority.label, systemImage: priority.systemImage)
        }
      }
    } label: {
      actionIcon("flag", active: task.priority != .none, tint: task.priority.color)
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
  }

  /// Icône de la rangée d'actions : éteinte tant que rien n'est défini, teintée dès qu'une
  /// valeur existe — de sa couleur propre (priorité) ou, à défaut, de celle de la page.
  private func actionIcon(_ name: String, active: Bool = false, tint: Color? = nil) -> some View {
    Image(systemName: name)
      .font(.app(15))
      .foregroundStyle(
        active
          ? AnyShapeStyle(tint ?? self.tint)
          : AnyShapeStyle(.secondary)
      )
      .frame(width: 22, height: 22)
      .contentShape(Rectangle())
  }
}

/// Comparée SANS ses fermetures — c'est tout l'objet. Une vue qui porte des fermetures n'est jamais
/// « égale » pour SwiftUI : chaque rendu de page rejouait donc TOUTES ses rangées, menu `•••`,
/// champ du titre et menu contextuel compris, même celles que rien n'avait touchées. Or une coche
/// ou un ajout rend la page trois fois de suite (la mutation, la notification de SwiftData, puis
/// l'enregistrement) : trois reconstructions complètes dans les premières images de l'animation.
///
/// Ignorer les fermetures est sûr ici : elles ne capturent que la tâche et des états de page
/// adossés à un stockage (`@State`, `@Environment`), donc elles font la même chose d'un rendu à
/// l'autre. Et ce que la rangée lit de la tâche, elle l'observe elle-même — un titre ou une coche
/// la redessine sans passer par cette égalité.
extension TaskRow: Equatable {
  nonisolated static func == (a: TaskRow, b: TaskRow) -> Bool {
    MainActor.assumeIsolated {
      a.task === b.task && a.isSelected == b.isSelected && a.isEditing == b.isEditing
        && a.showsDate == b.showsDate && a.parentTag == b.parentTag
        && a.collapsedForDrag == b.collapsedForDrag
        && a.moveTargets == b.moveTargets
    }
  }
}

/// La révélation du corps d'édition (note, rangée d'actions) : une fenêtre ancrée en haut qui
/// passe de 0 à la hauteur naturelle de son contenu, et le contenu qui fond avec elle.
///
/// Le contenu ne bouge JAMAIS (`fixedSize` en amont lui garde sa hauteur) : c'est le clip qui le
/// découvre, du haut vers le bas — sans translation, qui ferait glisser la note sous les
/// sous-tâches, ni fondu seul, qui la poserait d'un coup à pleine hauteur par-dessus elles. Le
/// fondu du contenu est EXPLICITE, comme pour tout dépliant (cf. `CLAUDE.md` § Animations).
private struct EditorReveal: ViewModifier {
  let shown: Bool

  func body(content: Content) -> some View {
    content
      .frame(height: shown ? nil : 0, alignment: .top)
      .clipped()
      .opacity(shown ? 1 : 0)
      // Inerte tant qu'il n'est pas entièrement découvert.
      .allowsHitTesting(shown)
  }
}

extension AnyTransition {
  /// Asymétrique : une vue RETIRÉE ne suit plus la mise en page, elle reste à sa dernière place
  /// pendant que la carte se referme sous elle — vérifié au ralenti, la rangée d'actions passait
  /// sur la ligne suivante. Elle s'efface donc bien avant que la carte ne l'ait rattrapée.
  fileprivate static var editorReveal: AnyTransition {
    .asymmetric(
      insertion: .modifier(active: EditorReveal(shown: false), identity: EditorReveal(shown: true)),
      removal: .opacity.animation(.easeOut(duration: 0.08)))
  }
}
