import AppKit
import SwiftData
import SwiftUI

/// Le bloc `.bar` de la capsule : le champ, ses jetons et ses boutons.
extension QuickEntryView {
  func bar(_ palette: QuickPalette) -> some View {
    HStack(spacing: 12) {
      barLeading
      // La date à GAUCHE, en pastille, exactement comme la rangée « Nouvelle tâche » d'une liste
      // (cf. `TokenPill`) : c'est là que se lit ce qui est déjà décidé. Le menu calendrier de
      // droite n'en garde que l'icône, sans quoi la date s'afficherait deux fois.
      if step.composesTask, let when {
        // Jour et heure dans UNE pastille, comme sur la ligne au repos (cf. `TokenPill.schedule`).
        TokenPill(text: TokenPill.schedule(when, minutes: whenMinutes))
          .onTapGesture {
            self.when = nil
            whenMinutes = nil
          }
          .help("Retirer la date")
      }
      TextField(placeholder, text: $title, axis: .vertical)
        .textFieldStyle(.plain)
        .font(.app(20))
        // Une recherche tient sur UNE ligne, quoi qu'il arrive : l'axe vertical sert aux titres de
        // tâche longs, mais il ferait aussi passer le libellé de recherche à la ligne et la barre
        // grandirait sous le curseur avant même qu'on ait tapé.
        .lineLimit(step.isSearch ? 1 : nil)
        .focused($focus, equals: .title)
        // Seul chemin d'enregistrement au clavier depuis que la barre de validation a disparu :
        // plus de bouton par défaut avec qui se dédoubler.
        .onSubmit(save)
        // Les jetons quittent le texte dès qu'un espace les valide, comme dans les listes. Le
        // panneau ne les analysait qu'à l'enregistrement : rien ne confirmait « @demain » sous les
        // doigts — et un raccourci texte n'aurait rien eu à montrer non plus.
        .onChange(of: title) { _, new in
          // La première frappe est le moment où la palette a besoin des tâches — et le premier où
          // elle en a besoin tout court (cf. `allTasks`).
          if !new.isEmpty { loadAllTasks() }
          // Les jetons n'ont de sens que sur une tâche en train de s'écrire : dans une recherche,
          // « @demain » est un texte cherché, pas une date à ranger.
          if step.composesTask {
            let cleaned = consumeTokens(new)
            if cleaned != new { title = cleaned }
          }
          // La frappe rebat la liste : en recherche la sélection revient sur la première ligne (↩
          // doit toujours avoir une action), en seconde étape elle rend la main à la barre.
          selection = step.isSearch ? 0 : nil
        }
        // Un SEUL gestionnaire pour les deux gestes, plutôt que deux `.onKeyPress(phases:)`
        // empilés dont l'ordre de consultation ne se lit nulle part.
        .onKeyPress(phases: .down) { press in
          if openSelected(press) == .handled { return .handled }
          if enqueueShortcut(press) == .handled { return .handled }
          return moveSelection(press, count: palette.rows.count)
        }
        // Tab ne sert PLUS qu'à un geste : changer le dernier mot en jeton (« ajd » → une date).
        //
        // Il ouvrait aussi les notes quand aucun raccourci ne correspondait, et c'est ce double
        // sens qui le rendait imprévisible dès que la capsule affichait autre chose qu'une tâche en
        // cours d'écriture. Les notes parties, la question ne se pose plus : hors de ce cas précis,
        // Tab ne répond rien du tout.
        .onKeyPress(.tab) {
          guard step.composesTask,
            let resolved = QuickEntry.resolving(title, shortcuts: shortcuts)
          else { return .ignored }
          // Une commande n'écrit rien : elle emmène ailleurs, et la capsule s'efface derrière elle.
          // `save` la reconnaît par le même chemin qu'Entrée, emporte la fournée et referme.
          if resolved.command == nil { title = resolved.text } else { save() }
          return .handled
        }
      if step.composesTask, canSave {
        // Sans cette mention, l'empilement n'existe que pour qui le connaît déjà.
        Text("⌘↩")
          .font(.app(11, weight: .medium))
          .foregroundStyle(.tertiary)
          .transition(.opacity)
      }
      // Date et sous-tâches : les attributs d'une TÂCHE. Ils n'ont rien à faire dans une recherche
      // ni dans le nom d'une liste, et les laisser là était la porte par laquelle une touche
      // prenait deux sens.
      if step.composesTask {
        dateMenu
        subtaskButton
      }
      if !step.isSearch { sendButton }
    }
    // Les icônes de droite n'ont pas de police à elles : la donner ICI les met à l'échelle du champ
    // sans toucher aux vues qui fixent déjà la leur (le champ, la mention ⌘↩, le chip).
    .font(.app(15))
    .padding(.horizontal, 17)
    .padding(.vertical, 15)
    // La pastille de date entre et sort de la rangée : sans ça, la barre se réagence d'un coup
    // sous le curseur au moment où le jeton est reconnu. L'heure la fait GRANDIR sans la faire
    // entrer — même réagencement, même courbe.
    .animation(.bouncy(duration: 0.35), value: when)
    .animation(.bouncy(duration: 0.35), value: whenMinutes)
  }

  /// La date est le seul réglage que le modèle porte ET que la saisie rapide ne sait pas déjà
  /// exprimer par un jeton.
  // ponytail: pas de tag (le modèle n'en a pas), pas de checklist ni de drapeau ici — ils
  // s'ajoutent en deux clics sur la tâche une fois créée.
  var dateMenu: some View {
    Menu {
      Button("Aujourd'hui") { when = Calendar.current.startOfDay(for: Date()) }
      Button("Demain") {
        when = Calendar.current.date(
          byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
      }
      if when != nil {
        Divider()
        Button("Aucune date") {
          when = nil
          whenMinutes = nil  // l'heure ne survit pas à son jour (cf. `TaskItem.whenMinutes`)
        }
      }
    } label: {
      // Icône seule : la date choisie se lit dans la pastille de gauche (cf. `bar`).
      Image(systemName: "calendar")
        .foregroundStyle(when == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Planifier la tâche")
  }

  var subtaskButton: some View {
    Button(action: addSubtask) {
      Image(systemName: "checklist")
        .foregroundStyle(
          subtasks.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
    }
    .buttonStyle(.plain)
    .help("Ajouter une sous-tâche")
  }

  var sendButton: some View {
    Button(action: save) {
      Image(systemName: "arrow.up").font(.app(15, weight: .semibold))
    }
    .buttonStyle(.plain)
    .foregroundStyle(canSave ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
    .disabled(!canSave)
    .scaleEffect(canSave ? 1 : 0.82)
    .animation(Self.sendFlow, value: canSave)
    .help(queued.isEmpty ? "Enregistrer (↩)" : "Enregistrer les \(queued.count + 1) tâches (↩)")
  }

  /// Ouvre le bloc des sous-tâches — et referme les destinations : réciproque du chip, un seul
  /// bloc à la fois.
  func expand(focusing field: Field) {
    withAnimation(.bouncy(duration: 0.45)) {
      expanded = true
      picking = false
    }
    focus = field
  }

  func addSubtask() {
    subtasks.append("")
    expand(focusing: .subtask(subtasks.count - 1))
  }
}
