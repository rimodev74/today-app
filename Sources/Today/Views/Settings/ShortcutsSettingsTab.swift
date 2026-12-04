import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

/// Les deux façons de déclencher une action, dans deux sections distinctes : la combinaison de
/// touches (qui répond même app en arrière-plan) et l'abréviation tapée dans la capsule. Même
/// vocabulaire d'actions des deux côtés, réglé indépendamment — rien n'oblige une action à porter
/// les deux déclencheurs.
struct ShortcutsSettingsTab: View {
  var body: some View {
    SettingsPane {
      KeyShortcutsSection()
      TextShortcutsSection()
    }
  }
}

/// Le menu des actions, commun aux deux sections : dates, destinations atteignables, pages de l'app.
/// Le modèle stocke un jeton (`@today`, `#Courses`, `!today`) mais le menu le compose — personne n'a
/// à connaître la syntaxe `@`/`#`/`!` pour se fabriquer un raccourci.
struct ActionPicker: View {
  @Binding var token: String

  @Query(sort: [SortDescriptor(\TodoList.sortIndex)]) private var lists: [TodoList]

  /// Mêmes destinations qu'ailleurs : l'inbox et les listes DANS un projet. Une liste orpheline
  /// n'est atteignable nulle part dans l'app, la proposer ici serait un raccourci mort.
  private var destinations: [TodoList] { lists.filter { $0.isInbox || $0.project != nil } }

  var body: some View {
    Picker("", selection: $token) {
      Section("Date") {
        ForEach(TextShortcut.dateOptions, id: \.token) { option in
          Text(option.label).tag(option.token)
        }
      }
      Section("Destination") {
        ForEach(destinations) { list in
          // Un jeton ne porte jamais d'espace (cf. `QuickEntry.fold`) : une liste au nom composé
          // ("Bugs / Modifications") écrirait sinon ses mots suivants tels quels dans le champ au
          // lieu de se résoudre en destination.
          Text(list.title).tag("#" + list.title.filter { !$0.isWhitespace })
        }
      }
      Section("Application") {
        // Le minuteur a sa propre section, dans l'onglet Pomodoro — les proposer ici aussi
        // ferait deux endroits pour régler le même raccourci.
        ForEach(AppCommand.allCases.filter { !$0.isPomodoro }) { command in
          Text(command.label).tag(command.token)
        }
      }
    }
    .labelsHidden()
    .frame(maxWidth: .infinity, alignment: .leading)
    // Une liste renommée depuis que ce raccourci la vise casse la correspondance du `Picker` :
    // ses options suivent le titre COURANT (ci-dessus), le jeton enregistré reste à l'ancien nom
    // tant que rien ne l'écrit. `initial: true` répare une liste déjà renommée avant l'ouverture
    // des Réglages ; le déclenchement sur `destinations` répare un renommage vécu PENDANT qu'ils
    // sont ouverts — les deux écrivent la même correction (`QuickEntry.reconciledListToken`).
    .onChange(of: destinations.map(\.title), initial: true) {
      token = QuickEntry.reconciledListToken(token, against: destinations.map(\.title))
    }
  }
}

/// La croix de retrait d'une rangée. Toujours présente — un contrôle qui n'existe qu'au survol est
/// introuvable au clavier — mais en retrait tant que la rangée n'est pas visée : trois croix pleines
/// alignées feraient lire la liste comme une zone de danger.
struct RemoveButton: View {
  var isHighlighted: Bool
  var action: () -> Void

  static let width: CGFloat = 15

  var body: some View {
    Button(action: action) { Image(systemName: "minus.circle.fill") }
      .buttonStyle(.plain)
      .frame(width: Self.width)
      .foregroundStyle(isHighlighted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
      .help("Supprimer ce raccourci")
  }
}

/// Section 1 — les combinaisons de touches : celle qui ouvre la capsule, puis une par action.
// ponytail: pas de détection de conflit entre deux combinaisons identiques — la première
// enregistrée gagne (cf. `GlobalHotKey.reload`). Un badge si ça devient un vrai problème.
struct KeyShortcutsSection: View {
  @AppStorage(KeyShortcut.storageKey) private var keyData = Data()
  /// La combinaison de la capsule vit dans trois clés de défauts, pas dans un état de vue : sans
  /// cette observation, rien n'invaliderait le bouton et il afficherait encore l'ancienne
  /// combinaison jusqu'au prochain redessin fortuit.
  @AppStorage(GlobalHotKey.keyCodeStorageKey) private var quickEntryKeyCode = GlobalHotKey
    .quickEntryDefault.keyCode
  @State private var hovered: KeyShortcut.ID?

  private static let keyWidth: CGFloat = 104
  private static let columns: CGFloat = 10

  /// Le minuteur a sa propre section (onglet Pomodoro, même stockage) : ses rangées restent hors
  /// de cette liste pour ne pas se régler à deux endroits, mais `set` les préserve — un ajout ou un
  /// retrait ICI ne doit pas effacer ce que l'onglet Pomodoro a posé.
  private var shortcuts: Binding<[KeyShortcut]> {
    Binding(
      get: { KeyShortcut.decode(keyData).filter { !isPomodoro($0.expansion) } },
      set: { edited in
        let pomodoro = KeyShortcut.decode(keyData).filter { isPomodoro($0.expansion) }
        keyData = KeyShortcut.encode(pomodoro + edited)
      })
  }

  private func isPomodoro(_ token: String) -> Bool {
    AppCommand(token: token)?.isPomodoro ?? false
  }

  private var quickEntryCombo: Binding<KeyCombo?> {
    Binding(
      get: { quickEntryKeyCode >= 0 ? GlobalHotKey.current : nil },
      set: { GlobalHotKey.store($0) })
  }

  var body: some View {
    Section {
      columnHeaders
      quickEntryRow
      ForEach(shortcuts) { $shortcut in row($shortcut) }
      addButton
    } header: {
      Text("Saisie rapide")
    } footer: {
      Text(
        """
        Les combinaisons répondent même quand Today est en arrière-plan. Une action de date ou de \
        liste ouvre la capsule avec le jeton déjà posé.
        """
      )
      .foregroundStyle(.secondary)
    }
    // Les combinaisons sont enregistrées auprès du système : toute modification de la liste (une
    // touche changée, une ligne supprimée) doit les réenregistrer, sinon l'ancienne répond encore.
    .onChange(of: keyData) { GlobalHotKey.shared.reload() }
  }

  /// Les colonnes se nomment une fois, en haut, plutôt qu'un intitulé répété à chaque rangée.
  private var columnHeaders: some View {
    HStack(spacing: Self.columns) {
      // Retrait optique : le texte d'un menu commence à l'intérieur de son cadre, l'en-tête doit
      // s'aligner sur les LETTRES, pas sur les bords.
      Text("Action")
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text("Touches")
        .frame(width: Self.keyWidth, alignment: .center)
      // La place de la croix de retrait, pour que la colonne « Touches » tombe bien au-dessus des
      // enregistreurs et pas décalée de leur largeur.
      Color.clear.frame(width: RemoveButton.width, height: 0)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  /// L'ouverture de la capsule est une combinaison COMME les autres : sa place est sous les mêmes
  /// colonnes, pas au-dessus d'elles. Elle ne se supprime pas — la colonne de la croix porte donc
  /// son retour aux réglages d'usine, dans la même largeur que les croix des rangées voisines
  /// (« Réinitialiser » en toutes lettres aurait débordé de la colonne et cassé l'alignement).
  private var quickEntryRow: some View {
    HStack(spacing: Self.columns) {
      Text("Ouvrir la capsule")
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
      HotKeyRecorder(combo: quickEntryCombo, width: Self.keyWidth)
      Button {
        GlobalHotKey.store(GlobalHotKey.quickEntryDefault)
      } label: {
        Image(systemName: "arrow.uturn.backward.circle.fill")
      }
      .buttonStyle(.plain)
      .frame(width: RemoveButton.width)
      .foregroundStyle(.tertiary)
      .help("Revenir à ⌃Espace")
    }
  }

  private func row(_ shortcut: Binding<KeyShortcut>) -> some View {
    let id = shortcut.wrappedValue.id
    return HStack(spacing: Self.columns) {
      ActionPicker(token: shortcut.expansion)
      HotKeyRecorder(combo: shortcut.key, width: Self.keyWidth)
      RemoveButton(isHighlighted: hovered == id) {
        withAnimation(.snappy(duration: 0.2)) {
          shortcuts.wrappedValue.removeAll { $0.id == id }
        }
      }
    }
    .onHover { inside in
      if inside {
        hovered = id
      } else if hovered == id {
        hovered = nil
      }
    }
    .animation(.easeOut(duration: 0.12), value: hovered)
  }

  private var addButton: some View {
    AddRowButton("Ajouter une combinaison") {
      shortcuts.wrappedValue.append(KeyShortcut(expansion: "@today"))
    }
    // Une rangée de plus n'apporte rien tant que la précédente n'a pas reçu ses touches.
    .disabled(shortcuts.wrappedValue.contains { $0.key == nil })
  }
}

/// Section 2 — les abréviations tapées dans la capsule : « ajd » puis ⇥ pose la date du jour.
// ponytail: pas de garde-fou sur les doublons de déclencheur — le premier de la liste gagne, et la
// liste est courte et sous les yeux. Un badge de conflit si ça devient un vrai problème.
struct TextShortcutsSection: View {
  @AppStorage(TextShortcut.storageKey) private var shortcutData = Data()
  @State private var hovered: TextShortcut.ID?

  /// Largeur de la colonne « Raccourci », partagée par l'en-tête et les rangées : c'est elle qui
  /// tient les deux colonnes alignées. Un `Grid` serait de trop pour deux champs par ligne.
  private static let triggerWidth: CGFloat = 96
  private static let columns: CGFloat = 12

  /// Même règle que côté combinaisons de touches (cf. `KeyShortcutsSection.shortcuts`) : les
  /// abréviations du minuteur restent réglables uniquement depuis l'onglet Pomodoro.
  private var shortcuts: Binding<[TextShortcut]> {
    Binding(
      get: { TextShortcut.decode(shortcutData).filter { !isPomodoro($0.expansion) } },
      set: { edited in
        let pomodoro = TextShortcut.decode(shortcutData).filter { isPomodoro($0.expansion) }
        shortcutData = TextShortcut.encode(pomodoro + edited)
      })
  }

  private func isPomodoro(_ token: String) -> Bool {
    AppCommand(token: token)?.isPomodoro ?? false
  }

  var body: some View {
    Section {
      columnHeaders
      if shortcuts.wrappedValue.isEmpty {
        Text("Aucun raccourci")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      ForEach(shortcuts) { $shortcut in row($shortcut) }
      addButton
    } header: {
      Text("Actions Spotlight")
    } footer: {
      // Le geste est invisible sans ça : rien à l'écran n'annonce que ⇥ valide une abréviation.
      Text("Tapez l'abréviation puis ⇥, dans la saisie rapide comme dans une liste.")
        .foregroundStyle(.secondary)
    }
  }

  /// Les deux colonnes se nomment une fois, en haut, plutôt qu'une flèche répétée à chaque rangée :
  /// la flèche redisait à dix reprises ce qu'un en-tête dit une seule.
  private var columnHeaders: some View {
    HStack(spacing: Self.columns) {
      // Retraits optiques : le texte d'un champ bordé et celui d'un menu commencent à l'intérieur
      // de leur cadre, l'en-tête doit s'aligner sur les LETTRES, pas sur les bords.
      Text("Raccourci")
        .padding(.leading, 5)
        .frame(width: Self.triggerWidth, alignment: .leading)
      Text("Action")
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
      Color.clear.frame(width: RemoveButton.width, height: 0)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  private func row(_ shortcut: Binding<TextShortcut>) -> some View {
    let id = shortcut.wrappedValue.id
    return HStack(spacing: Self.columns) {
      // Sans texte d'invite : la colonne est déjà nommée au-dessus, et « abrév. » répétait ce mot
      // dans chaque rangée vide.
      // `TextField` + `multilineTextAlignment` ne centre RIEN ici, vérifié à l'écran avec `.plain`
      // comme avec `.roundedBorder` : sur macOS ce modificateur n'atteint pas le champ mono-ligne.
      // `AlignedTextField` pose l'alignement directement sur le `NSTextField` sous-jacent.
      AlignedTextField(text: shortcut.trigger)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.2)))
        .frame(width: Self.triggerWidth)

      ActionPicker(token: shortcut.expansion)

      RemoveButton(isHighlighted: hovered == id) {
        withAnimation(.snappy(duration: 0.2)) {
          shortcuts.wrappedValue.removeAll { $0.id == id }
        }
      }
    }
    .onHover { inside in
      if inside {
        hovered = id
      } else if hovered == id {
        hovered = nil
      }
    }
    .animation(.easeOut(duration: 0.12), value: hovered)
  }

  private var addButton: some View {
    AddRowButton("Ajouter un raccourci") {
      shortcuts.wrappedValue.append(TextShortcut(trigger: "", expansion: "@today"))
    }
    // Une rangée vierge de plus n'apporte rien tant que la précédente n'a pas de déclencheur.
    .disabled(
      shortcuts.wrappedValue.contains { $0.trigger.trimmingCharacters(in: .whitespaces).isEmpty })
  }
}

/// Champ mono-ligne centré, en `NSTextField` direct : `multilineTextAlignment` sur un `TextField`
/// SwiftUI n'a aucun effet ici, avec `.plain` comme avec `.roundedBorder` (vérifié à l'écran).
/// AppKit reste la seule couche où l'alignement s'applique vraiment.
struct AlignedTextField: NSViewRepresentable {
  @Binding var text: String
  /// Centré pour une abréviation (une poignée de lettres dans une colonne étroite), à GAUCHE pour
  /// une valeur qu'on lit de son début — un nom de playlist, un lien qui déborde de sa colonne.
  var alignment: NSTextAlignment = .center
  /// `placeholderString` d'AppKit, et pas un `Text` en fond : c'est le champ lui-même qui l'efface
  /// à la première frappe, sans qu'on ait à suivre l'état de la saisie.
  var placeholder: String = ""

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.alignment = alignment
    field.font = .systemFont(ofSize: NSFont.systemFontSize)
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    // Le coordinateur est fabriqué UNE fois, avec le binding de ce moment-là. Une rangée réutilisée
    // pour un autre élément (la liste se réordonne, un raccourci disparaît) lui garderait l'ancien
    // binding, et la frappe s'écrirait dans la mauvaise ligne.
    context.coordinator.text = $text
    if field.stringValue != text { field.stringValue = text }
    // L'invite suit le LECTEUR choisi : elle change sous la rangée, sans que celle-ci soit refaite.
    if field.placeholderString != placeholder { field.placeholderString = placeholder }
    if field.alignment != alignment { field.alignment = alignment }
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  // ponytail: le champ GARDE le focus quand on clique à côté — AppKit ne le retire pas tout seul, et
  // la fenêtre de réglages le donne d'office au premier champ venu. Un moniteur `NSEvent` posé à la
  // prise de focus a été écrit puis RETIRÉ le 9 août 2026 : impossible de démontrer qu'il marchait
  // (un clic synthétique envoyé par `NSApp.sendEvent` ne réveille pas les moniteurs locaux, donc le
  // banc ne prouvait rien dans un sens ni dans l'autre). Le rétablir demande d'abord un moyen de
  // rejouer un VRAI clic — sans quoi on rachète du code qu'on ne peut pas juger.
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var text: Binding<String>
    init(text: Binding<String>) { self.text = text }
    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      text.wrappedValue = field.stringValue
    }
  }
}

/// Pas un bouton gris encadré : dans une fenêtre de réglages macOS, l'ajout d'une ligne est un lien
/// accentué au pied de la liste (« Ajouter un compte… » des Réglages Système). Le cadre faisait de
/// cette action banale le point le plus lourd de la section.
struct AddRowButton: View {
  let title: String
  let action: () -> Void

  init(_ title: String, action: @escaping () -> Void) {
    self.title = title
    self.action = action
  }

  var body: some View {
    Button {
      withAnimation(.snappy(duration: 0.2), action)
    } label: {
      Label(title, systemImage: "plus.circle.fill")
        .foregroundStyle(.tint)
    }
    .buttonStyle(.plain)
  }
}
