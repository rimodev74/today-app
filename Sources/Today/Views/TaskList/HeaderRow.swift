// La ligne d'un en-tête de section : titre, couleur, repli, et son propre glisser (il emmène les
// tâches de son bloc). Sortie de `TaskListView.swift` — cf. l'en-tête de `TaskRow.swift`.

import AppKit
import SwiftData
import SwiftUI

/// En-tête de section dans la liste. La pilule grise de sélection (ou teintée si une `PaletteColor` est
/// choisie) est TOUJOURS visible, repos comme sélection/édition — ce n'est plus un indicateur de
/// sélection mais l'apparence permanente de l'en-tête. Le ••• apparaît au survol ou en
/// sélection/édition ; en édition le champ devient actif + focus (curseur de saisie).
/// - **drag** : la pilule est portée sous le curseur, avec DERRIÈRE elle des calques en cascade
///   (un par tâche rattachée, plafonné à 3, de plus en plus petits et pâles) et, en haut à gauche,
///   une bulle rouge portant le nombre RÉEL de tâches emportées.
struct HeaderRow: View {
  @Bindable var task: TaskItem
  let isSelected: Bool
  let isEditing: Bool
  /// Le glissement de la page, lu ICI et pas par la page : seule cette rangée a besoin de savoir
  /// qu'elle est tirée, et `TaskPageReorder` ne doit jamais être lu depuis le corps d'une page. Ce
  /// qu'elle en lit (`dragged`) ne change qu'à l'empoignade et au lâcher, jamais par image.
  let reorder: TaskPageReorder

  private var isDragging: Bool { reorder.isDragging(task) }
  /// Nombre réel de tâches rattachées, connu seulement pendant le drag (0 sinon).
  private var attachedTaskCount: Int { isDragging ? reorder.dragged.count - 1 : 0 }
  /// Autres listes où déplacer l'en-tête (et son bloc). Vide ⇒ entrée de menu désactivée.
  let moveTargets: [TodoList]
  var onEndEditing: () -> Void
  var onMove: (TodoList) -> Void
  var onCopy: () -> Void
  var onDuplicate: () -> Void
  var onDelete: () -> Void

  @FocusState private var titleFocused: Bool
  @State private var hovering = false
  /// Bascule brièvement l'icône de copie en checkmark après un clic, pour confirmer visuellement
  /// que le texte est bien dans le presse-papiers (sinon rien à l'écran ne le montre).
  @State private var copied = false
  /// Palette révélée DANS la pilule. Ni un sous-menu (un menu contextuel macOS ne dessine pas les
  /// images de ses items) ni un popover (une fenêtre présentée depuis le layout tue le process —
  /// tout est dans l'en-tête de `PalettePicker`).
  @State private var pickingColor = false

  /// Cascade du drag : décalage vertical d'un calque et retrait horizontal (plus étroit, centré) par
  /// niveau. Couleurs OPAQUES, du même bleu, de plus en plus claires — assez SATURÉES pour se lire
  /// comme des cartes (des tons quasi blancs ne montraient que leur ombre → aspect brouillon).
  private static let layerStep: CGFloat = 7
  private static let layerInset: CGFloat = 6

  /// Marges de la RANGÉE autour de la pilule. Nommées parce que `dragPlaceholderRect` les retire :
  /// une en-tête, contrairement à une tâche, porte ses marges À L'EXTÉRIEUR de son fond — le trou
  /// d'insertion doit valoir la pilule qu'on transporte, pas la rangée qui la contient.
  static let topInset: CGFloat = 20
  static let bottomInset: CGFloat = 4

  /// Les trois teintes de la cascade, du calque le plus proche au plus lointain.
  ///
  /// Elles doivent rester OPAQUES (les calques se recouvrent : la moindre translucidité les ferait
  /// transparaître les uns à travers les autres), donc figées, donc à doubler pour le mode sombre —
  /// même contrainte et même solution que `rowSelectionFill`. Sans ce doublon, tout le drag
  /// d'en-tête s'affichait en bleu pâle de mode clair par-dessus une page sombre.
  ///
  /// Les valeurs sont NEUTRES depuis la refonte, comme la pilule au repos (`rowSelectionFill`) : le
  /// bleu d'avant reprenait le lavande de Things, et par-dessus le verre il jurait avec la teinte de
  /// la page. Ce sont les équivalents OPAQUES du gris de sélection, éclaircis d'un cran par calque —
  /// la pilule tirée garde donc la teinte perçue qu'elle a au repos, sans pari de contraste.
  private static let dragTop = dualColor(light: 0xDB_DBDF, dark: 0x3E_3E44)
  private static let dragLayer1 = dualColor(light: 0xE6_E6EA, dark: 0x34_343A)
  private static let dragLayer2 = dualColor(light: 0xEF_EFF2, dark: 0x2C_2C31)

  var body: some View {
    let active = isSelected || isEditing
    // Calques DERRIÈRE l'en-tête : 2 au plus, pour un total de 3 avec l'en-tête (elle + deux calques
    // de plus en plus transparents). Le compte réel vit dans la bulle rouge, pas dans la pile.
    let layers = min(max(attachedTaskCount, 0), 2)
    VStack(alignment: .leading, spacing: 6) {
      // Calques en cascade DERRIÈRE la pilule, décalés vers le bas et rétrécis. Chacun est une
      // pilule grise OPAQUE globalement atténuée : nettement visible (pas noyée comme un simple
      // voile translucide) mais de plus en plus transparente.
      //
      // En `.background` de la pilule et NON en frères dans un `ZStack`, et ce n'est pas cosmétique.
      // Un `RoundedRectangle` est une forme : flexible dans les DEUX dimensions, elle prend la
      // taille qu'on lui propose. Frère de la pilule, elle proposait donc sa propre hauteur au
      // conteneur — et comme ces calques n'existent QUE pendant le drag, la rangée d'en-tête
      // devenait flexible à cet instant précis. Depuis que la page est en `VStack` (cf. l'en-tête de
      // `TaskListView`), la hauteur restante est distribuée aux enfants flexibles : l'en-tête tirée
      // avalait tout l'espace libre de la page et s'affichait en pavé bleu géant, le trou
      // d'insertion mesurant du même coup n'importe quoi. Invisible en `LazyVStack`, qui ne
      // distribue rien. Un `.background`, lui, reçoit la taille de ce qu'il habille : les calques
      // valent exactement la pilule, quoi qu'il arrive.
      pill(active: active)
        .background(alignment: .topLeading) {
          if isDragging {
            // Du plus LOINTAIN au plus proche : le calque le plus décalé/clair est dessiné en
            // premier (donc DERRIÈRE), sinon il passait par-dessus le plus proche et la cascade
            // s'inversait.
            ForEach(Array((0..<layers).reversed()), id: \.self) { i in
              let step = CGFloat(i + 1)
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(i == 0 ? Self.dragLayer1 : Self.dragLayer2)
                // Plus étroit (centré) + décalé vers le bas → l'empilement de papiers. Ombre propre
                // et douce par calque : chaque carte se détache de celle du dessous, proprement.
                .padding(.horizontal, step * Self.layerInset)
                .offset(y: step * Self.layerStep)
                .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                // Apparition/disparition NETTE (pas de fondu) : au drop, un fondu de sortie suivrait
                // l'en-tête en vol et se lirait comme une doublure fantôme.
                .transition(.identity)
            }
          }
        }
    }
    .padding(.top, Self.topInset)
    .padding(.bottom, Self.bottomInset)
    // Bulle rouge du compte réel, en haut à gauche de la pilule (elle déborde le coin).
    .overlay(alignment: .topLeading) {
      if isDragging && attachedTaskCount > 0 {
        Text("\(attachedTaskCount)")
          .font(.app(11, weight: .bold))
          .foregroundStyle(.white)
          .frame(minWidth: 20, minHeight: 20)
          .background(Circle().fill(Color.red))
          .offset(x: -6, y: 12)
          .transition(.identity)  // disparaît net au drop, pas de fondu fantôme
      }
    }
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    // Le champ existe déjà au repos : le focus ne peut se poser à son .onAppear. On le pose/retire
    // au basculement d'état (comme TaskRow).
    .onChange(of: isEditing) { _, editing in titleFocused = editing }
  }

  /// Le corps de l'en-tête : titre + menu, sur une pilule grise quand elle est active. La palette
  /// se révèle SOUS la ligne du titre, dans la même pilule, qui grandit pour l'accueillir.
  private func pill(active: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      titleLine(active: active)
      if pickingColor {
        // Retrait/insertion RÉELS : c'est donc le premier cas de la règle des dépliants, celui du
        // `.transition(.opacity)` — pas l'`.opacity()` réservé au `DisclosureGroup`, dont le
        // contenu reste monté (cf. `disclosureFlow` dans `TaskPageChrome`).
        Group {
          Divider().padding(.vertical, 6)
          PalettePicker(selection: $task.headerColor, dismiss: closePalette)
        }
        .transition(.opacity)
      }
    }
    .padding(.vertical, 6)
    .padding(.horizontal, rowInset)
    .background {
      // La pilule est TOUJOURS visible (plus un indicateur de sélection) : c'est l'apparence
      // permanente de l'en-tête. Pendant le drag, l'en-tête est le calque du DESSUS de la
      // cascade : couleur OPAQUE dédiée (`dragTop`), sinon les calques derrière transparaissent à
      // travers. Hors drag, le gris translucide (comme une tâche sélectionnée) suffit, ou la
      // teinte choisie si définie. Ombre de soulevé seulement au drag.
      // ponytail: opacité fixe (0.22) plutôt que le double palier clair/sombre de
      // `rowSelectionFill` — à aligner si l'écart se voit trop en mode sombre.
      let tinted = task.headerColor.map { AnyShapeStyle($0.color.opacity(0.22)) }
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(
          isDragging
            ? AnyShapeStyle(Self.dragTop) : (tinted ?? AnyShapeStyle(rowSelectionFill))
        )
        .shadow(color: .black.opacity(isDragging ? 0.14 : 0), radius: 6, y: 3)
    }
    // Même règle que le cadre de notes : la pilule est TOUJOURS visible, c'est donc son BORD qui se
    // cale sur `taskContentColumn`, pas son titre (que le retrait intérieur pose ensuite 10 pt plus
    // loin, comme « Notes »). Un simple `rowInset` la laissait 10 pt à gauche de l'anneau et des
    // cases — même oubli qu'`EventRow`, le dépliant des archivées et le `NotesBox` avant elle.
    .padding(.leading, taskContentColumn)
    // Clic droit = le même jeu d'actions que le •••, qui n'apparaît qu'au survol : sans ça,
    // supprimer une en-tête demandait de viser un bouton invisible au repos.
    .contextMenu { menuItems }
    // Échap referme la palette : sans lui, l'ouvrir par erreur oblige à choisir une couleur pour
    // s'en sortir (« Par défaut » en est une). Les deux autres sorties sont le choix lui-même et un
    // second passage par ▸ *Couleur…*, qui bascule.
    .escapeHandler(.field, isActive: pickingColor, perform: closePalette)
  }

  /// Ouvrir et fermer passent par la MUTATION enveloppée, jamais par un `.animation(value:)` posé
  /// à côté — c'est la règle de tout dépliant de l'app (cf. `disclosureFlow`).
  private func togglePalette() {
    withAnimation(disclosureFlow) { pickingColor.toggle() }
  }

  private func closePalette() {
    withAnimation(disclosureFlow) { pickingColor = false }
  }

  private func titleLine(active: Bool) -> some View {
    HStack(spacing: 8) {
      // TOUJOURS le même TextField (repos comme édition) : identité de vue stable, pas de bascule
      // Text↔TextField qui « recharge » le titre. Au repos il ne capte pas les clics — ils vont au
      // geste de la page (sélection, drag) — et l'édition le rend actif + focus (curseur).
      TextField("Nouvel en-tête", text: $task.title.changesOnly)
        .textFieldStyle(.plain)
        .font(.app(.headline))
        .foregroundStyle((task.headerColor?.color ?? Color.accentColor).opacity(0.85))
        .focused($titleFocused)
        .allowsHitTesting(isEditing)
        .onSubmit(onEndEditing)
        // Au repos, c'est un `Text` qu'on voit, comme le titre d'une tâche (cf. `TaskRow.titleText`).
        // Le champ reste monté ; seule l'opacité bascule.
        .opacity(isEditing ? 1 : 0)
        .overlay(alignment: .leading) {
          Text(task.title.isEmpty ? "Nouvel en-tête" : task.title)
            .font(.app(.headline))
            .foregroundStyle(
              task.title.isEmpty
                ? AnyShapeStyle(.tertiary)
                : AnyShapeStyle((task.headerColor?.color ?? Color.accentColor).opacity(0.85))
            )
            .lineLimit(1)
            // Sans transition de contenu : cf. `TaskRow.titleText`.
            .contentTransition(.identity)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(isEditing ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      Spacer(minLength: 0)
      // MONTÉS au survol seulement, pas cachés par une opacité nulle (même règle que
      // `TaskRow.trailing`) : le ••• est un menu AppKit, une vraie vue native créée pour chaque
      // en-tête qu'on survole ou non. Leur place reste RÉSERVÉE au repos — le titre est un champ
      // glouton, sans ça il gagnerait leur largeur et se replierait autrement au survol.
      //
      // Copie texte du bloc entier (en-tête + tâches rattachées) dans le presse-papiers, sans
      // passer par le menu ; checkmark temporaire au clic : la copie est silencieuse côté système,
      // sans ce retour rien ne confirme à l'utilisateur qu'elle a eu lieu.
      Group {
        if (hovering || active || copied) && !isDragging {
          Button {
            onCopy()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
          } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
              .font(.app(11, weight: .semibold))
              .foregroundStyle(.secondary)
              // Largeur figée : "doc.on.doc" et "checkmark" n'ont pas la même largeur intrinsèque,
              // sans ce cadre la pilule respire d'un pixel ou deux au moment du bascule.
              .frame(width: 16, height: 16)
          }
          .buttonStyle(.plain)
          .help("Copier l'en-tête et ses tâches")
        } else {
          Color.clear.frame(width: 16, height: 16)
        }
      }
      // Le fondu du bouton qui apparaît ou disparaît AVEC la copie (souris déjà partie) : un
      // changement que la page ne pilote pas, local à la rangée.
      .animation(.easeOut(duration: 0.15), value: copied)
      if (hovering || active) && !isDragging {
        // ••• visible en survol et à l'état actif, mais pas pendant le drag (la pilule est en vol).
        Menu {
          menuItems
        } label: {
          Image(systemName: "ellipsis")
            .font(.app(14, weight: .semibold))
            .foregroundStyle(Color.accentColor.opacity(0.85))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
      } else {
        // Mêmes dimensions que le menu monté (mesuré : glyphe + 3 pt de bordure, soit 20 pt de large
        // à l'échelle par défaut) : le glyphe suit l'échelle de texte, le reste est constant.
        Image(systemName: "ellipsis")
          .font(.app(14, weight: .semibold))
          .padding(.horizontal, 1.5)
          .frame(minHeight: 14)
          .opacity(0)
      }
    }
  }

  /// Les actions d'une en-tête, écrites une fois pour ses deux points d'entrée (••• et clic droit).
  @ViewBuilder private var menuItems: some View {
    Button("Couleur…", action: togglePalette)
    Menu {
      if moveTargets.isEmpty {
        Text("Aucune autre liste")
      } else {
        ForEach(moveTargets, id: \.uuid) { target in
          Button(target.title) { onMove(target) }
        }
      }
    } label: {
      Text("Déplacer vers…")
    }
    Button("Dupliquer", action: onDuplicate)
    Divider()
    Button("Supprimer", role: .destructive, action: onDelete)
  }
}
