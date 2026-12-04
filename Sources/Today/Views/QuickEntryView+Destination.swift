import AppKit
import SwiftData
import SwiftUI

/// Le bloc `.destination` de la capsule : le chip de destination et la liste qui s'ouvre dessous.
extension QuickEntryView {
  /// Le bloc des destinations n'est JAMAIS inséré ni retiré : il est toujours là, à hauteur nulle
  /// quand il est fermé. C'est la seule façon d'obtenir la fusion progressive du verre — pendant
  /// une `transition`, SwiftUI compose la vue qui entre dans un calque séparé, et le
  /// `GlassEffectContainer` ne la fond au reste qu'une fois la transition terminée : le pont se
  /// collait d'un coup, à la dernière image. En animant la HAUTEUR d'une vue déjà en place, le
  /// verre s'étire hors de la barre et la jonction se forme au fil de la croissance.
  ///
  /// Un `HStack` + `Spacer` plutôt qu'un `frame(maxWidth:alignment:)` pour le caler à gauche : le
  /// gabarit pleine largeur deviendrait la vue animée, et le bloc grandirait depuis le milieu de
  /// la capsule au lieu de son chip.
  var destinationPane: some View {
    HStack(spacing: 0) {
      pane(
        .destination, shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
        morphing: false
      ) {
        destinationBox
      }
      // Une mesure ratée doit donner un bloc TROP GRAND, jamais un bloc invisible : sans ce repli,
      // une hauteur restée à zéro rendrait le menu impossible à ouvrir.
      .frame(
        width: 290,
        height: picking ? (destinationHeight > 0 ? min(destinationHeight, 260) : 260) : 0
      )
      // La hauteur cible se mesure sur une copie INVISIBLE, laissée à sa taille idéale. Mesurer
      // la vraie ferait un nœud : repliée à zéro, elle se mesure à zéro, et le bloc ne pourrait
      // plus jamais s'ouvrir.
      //
      // Bornée DEUX fois. À l'étape qui COMPOSE une tâche, parce que c'est la seule où le chip
      // existe, donc la seule où `picking` peut passer à vrai : la rendre en recherche revenait à
      // mesurer un bloc que rien ne peut ouvrir (8 ms sur chaque ouverture de la capsule, payés
      // avant que la fenêtre paraisse). Et tant que la hauteur n'est pas connue : une fois mesurée
      // elle est en `@State` pour la session, la copie n'a plus rien à apprendre — sans quoi elle
      // se reconstruirait à chaque frappe du titre.
      .background(alignment: .top) {
        if step.composesTask, destinationHeight == 0 {
          destinationList
            .frame(width: 290)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .background {
              GeometryReader { proxy in
                Color.clear.preference(key: DestinationHeightKey.self, value: proxy.size.height)
              }
            }
        }
      }
      // Zéro n'est jamais une mesure, c'est le défaut de la clé — celui que la copie publie en
      // partant. Le retenir la ferait remonter aussitôt, et les deux se relanceraient sans fin.
      .onPreferenceChange(DestinationHeightKey.self) { if $0 > 0 { destinationHeight = $0 } }
      Spacer(minLength: 0)
    }
    .padding(.leading, 14)
    .padding(.top, picking ? 10 : 0)
    // Fermé, le bloc ne fait plus que 0pt de haut mais reste dans l'arbre : sans ça il avalerait
    // les clics de la zone qu'il occupe encore.
    .allowsHitTesting(picking)
  }

  /// Un bloc de la pile. Générique sur la forme pour que le repli garde `.strokeBorder` (défini sur
  /// `InsettableShape` seulement), et pour n'écrire qu'une fois le contenu des deux branches.
  ///
  /// `morphing: false` laisse le bloc HORS du morphing : un bloc identifié naît du barycentre des
  /// autres verres du conteneur — soit le centre de la capsule — et aucune `.transition` ne reprend
  /// la main dessus. C'est juste pour les blocs pleine largeur, faux pour un bloc accroché à un
  /// bouton précis, qui doit sortir de CE bouton.
  @ViewBuilder
  func pane<S: InsettableShape, V: View>(
    _ id: Block, shape: S, morphing: Bool = true, @ViewBuilder content: () -> V
  ) -> some View {
    if #available(macOS 26, *) {
      // Le verre nu laisse trop passer le bureau : le texte perd son contraste. Le `tint` est la
      // seule densification prévue par l'API — un calque posé par-dessus tuerait les reflets
      // internes. `windowBackgroundColor` suit déjà le thème, pas de couleur figée ici.
      let glass = content()
        .glassEffect(
          .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.25)).interactive(),
          in: shape
        )
      let identified = Group {
        if morphing {
          glass.glassEffectID(id, in: morph)
        } else {
          glass
        }
      }
      // La bordure vient APRÈS `glassEffectID`, pas avant : posée sur le verre lui-même (chaînée
      // avant l'identité de morphing), elle ne se voyait quasiment pas — deux hausses de densité
      // sans effet visible. Le conteneur retraite le sous-arbre identifié pour son fondu élastique ;
      // ce qui est accroché AVANT cette étape n'en ressortait pas intact, exactement comme
      // `paneShadow`, qu'il a fallu sortir du conteneur pour la même raison.
      identified
        .overlay { shape.strokeBorder(Color.primary.opacity(0.35), lineWidth: 1.25) }
    } else {
      content()
        .background(.regularMaterial, in: shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5) }
        .paneShadow()
        .transition(.scale(scale: 0.92, anchor: .top).combined(with: .opacity))
    }
  }

  /// Ce que la barre annonce — et c'est le seul endroit qui dit à quel temps on en est, avec les
  /// icônes de droite. Un état qui ne se voit pas est un état qu'on oublie.
  var placeholder: String {
    switch step {
    case .search: return "Rechercher une vue, un dossier, une liste, une tâche…"
    case .addTask(let target): return "Nouvelle tâche dans " + target.label
    case .createList(let project):
      return "Nom de la liste dans " + (project.title.isEmpty ? "ce dossier" : project.title)
    }
  }

  /// À gauche du champ : la loupe quand on cherche, la destination quand on écrit une tâche, le
  /// dossier quand on nomme une liste.
  @ViewBuilder var barLeading: some View {
    switch step {
    case .search:
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
    case .addTask:
      destinationChip
    case .createList(let project):
      HStack(spacing: 6) {
        Image(systemName: "folder").foregroundStyle(.secondary)
        Text(project.title.isEmpty ? "Sans titre" : project.title)
      }
      .font(.app(14))
      .fixedSize()
    }
  }

  /// Où ira la tâche, à gauche du champ : la seule information que la capsule doit porter en
  /// permanence, parce qu'elle est la seule qu'on ne peut pas deviner en lisant ce qu'on tape.
  var destinationChip: some View {
    Button {
      // Un seul bloc ouvert à la fois sous la barre : les destinations et les sous-tâches empilées
      // faisaient une colonne plus haute que la capsule elle-même, dans une fenêtre qui doit se
      // lire d'un coup d'œil.
      withAnimation(.bouncy(duration: 0.4)) {
        picking.toggle()
        if picking { expanded = false }
      }
    } label: {
      chipLabel
    }
    .buttonStyle(.plain)
    .fixedSize()
    .help("Choisir la destination")
  }

  /// Verre imbriqué plutôt qu'un aplat : le chip doit rester du VERRE, comme le reste de la
  /// capsule, sinon il se détache en timbre opaque dès que le fond derrière la fenêtre est chargé
  /// (cf. `chipTint`).
  @ViewBuilder
  var chipLabel: some View {
    let content = HStack(spacing: 6) {
      destinationIcon
      Text(chipTitle)
    }
    .font(.app(14))
    .padding(.vertical, 5)
    .padding(.horizontal, 12)
    .contentShape(Capsule())

    if #available(macOS 26, *) {
      content.glassEffect(
        .regular.tint(Self.chipTint(picking: picking)).interactive(), in: Capsule())
    } else {
      content.background(Self.chipFill(picking: picking), in: Capsule())
    }
  }

  /// Le chip dit l'endroit QU'ON A CHOISI, pas la liste dans laquelle il se résout.
  ///
  /// « Aujourd'hui » se range dans la boîte de réception avec une date — le chip affichait donc
  /// « Tâches » alors qu'on venait de choisir « Aujourd'hui ». Le contenant et son point de chute
  /// sont deux choses différentes, et c'est le premier qui doit se lire.
  var chipTitle: String {
    if case .addTask(let target) = step { return target.label }
    return project(for: targetID)?.title ?? destination?.title ?? SmartList.all.label
  }

  @ViewBuilder var destinationIcon: some View {
    if case .addTask(.today) = step {
      Image(systemName: SmartList.today.systemImage).foregroundStyle(.secondary)
    } else if let destination, !destination.isInbox {
      ProgressRing(progress: counts[destination].progress, size: 11, lineWidth: 1.8)
        .tint(destination.project?.color?.color)
    } else {
      Image(systemName: "tray.full.fill").foregroundStyle(.secondary)
    }
  }

  /// Les destinations, dans un bloc de la pile plutôt que dans un `Menu` : le verre d'un `NSMenu`
  /// est celui du système, impossible à accorder à celui de la capsule (ni à faire participer au
  /// morphing du `GlassEffectContainer`). Le prix est la coche et le survol à écrire à la main.
  var destinationBox: some View {
    // Monté sur `showsDestinations` et non sur `picking` : le contenu survit à la fermeture, le
    // temps que la hauteur retombe à zéro. Démonté d'un coup, le bloc se viderait sous les yeux
    // avant d'avoir fini de se replier.
    ScrollView {
      if showsDestinations { destinationList.transition(.identity) }
    }
    // Les listes sans projet sont volontairement absentes : la sidebar n'en montre aucune (elle
    // ne rend que l'inbox et les listes DANS un projet), les proposer ici revenait à offrir
    // comme destination des listes héritées que rien d'autre dans l'app ne sait rouvrir.
    .scrollBounceBehavior(.basedOnSize)
  }

  var destinationList: some View {
    // Les anneaux viennent du décompte en UNE passe (`counts`), et la destination courante se lit
    // UNE fois ici : chaque rangée la relisait via `destination`, qui re-filtre toutes les listes —
    // un coût quadratique rejoué à chaque survol, puisque `hovered` réécrit tout le corps.
    let current = destination?.persistentModelID
    return VStack(alignment: .leading, spacing: 1) {
      if let inbox { destinationRow(inbox, counts, current: current) }
      // Un projet n'est PAS une destination : `TaskItem.project` se déduit de la liste
      // (`list?.project`), une tâche se pose donc toujours dans une liste. Il n'est ici qu'un
      // titre de section.
      ForEach(projects) { project in
        // Lu UNE fois : `activeLists` trie la relation puis la filtre, le relire pour le `ForEach`
        // la retraverse entièrement.
        let lists = project.activeLists
        if !lists.isEmpty {
          Text(project.title.isEmpty ? "Sans titre" : project.title)
            .font(.app(11, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 1)
          ForEach(lists) { destinationRow($0, counts, current: current) }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 6)
    .padding(.horizontal, 6)
  }

  func destinationRow(
    _ list: TodoList, _ counts: SidebarCounts, current: PersistentIdentifier?
  ) -> some View {
    let id = list.persistentModelID
    return Button {
      withAnimation(.bouncy(duration: 0.4)) {
        targetID = id
        // L'étape suit le choix, sinon le chip continuerait d'annoncer l'endroit d'où l'on vient
        // (« Aujourd'hui ») alors que la tâche partirait ailleurs. Une seule vérité pour la
        // destination. La date, elle, reste : elle est visible dans sa pastille et s'y retire.
        step = .addTask(.list(list))
        picking = false
      }
      focus = .title
    } label: {
      HStack(spacing: 8) {
        Group {
          if list.isInbox {
            Image(systemName: "tray.full.fill").foregroundStyle(.secondary)
          } else {
            ProgressRing(progress: counts[list].progress, size: 11, lineWidth: 1.8)
              .tint(list.project?.color?.color)
          }
        }
        .frame(width: 14)
        Text(list.title.isEmpty ? "Sans titre" : list.title).font(.app(13)).lineLimit(1)
        Spacer(minLength: 8)
        if current == id {
          Image(systemName: "checkmark")
            .font(.app(11, weight: .semibold))
            .foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
      .background(
        hovered == id ? Color.primary.opacity(0.08) : .clear,
        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 ? id : (hovered == id ? nil : hovered) }
  }
}
