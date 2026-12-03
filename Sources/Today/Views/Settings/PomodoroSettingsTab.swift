import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

/// Ce que le champ « Playlist » a compris du lien Spotify collé. Un état de VUE, pas une règle
/// métier : il ne dit rien de plus que « où en est la vérification », et c'est pour ça qu'il vit ici.
enum SpotifyLinkCheck {
  case idle
  case checking
  case found(String)
  case unknown

  var message: String? {
    switch self {
    case .idle: return nil
    case .checking: return "Vérification…"
    case .found(let title): return title
    case .unknown: return "Lien Spotify non reconnu."
    }
  }

  var icon: String {
    switch self {
    case .found: return "checkmark.circle.fill"
    case .unknown: return "exclamationmark.triangle.fill"
    case .idle, .checking: return "ellipsis.circle"
    }
  }

  /// `.secondary` et pas une couleur figée pour les deux états neutres — et pour les deux autres,
  /// des couleurs SÉMANTIQUES, qui s'adaptent seules au thème sombre (cf. CLAUDE.md, Conventions).
  var tint: Color {
    switch self {
    case .found: return .green
    case .unknown: return .orange
    case .idle, .checking: return .secondary
    }
  }
}

/// Les playlists enregistrées, au MÊME patron que `TextShortcutsSection` : en-têtes de colonnes,
/// une rangée par entrée avec ses champs et son « − » au survol, un lien d'ajout accentué en pied.
/// Le maître-détail qui l'a précédée (un menu qui choisit, des champs qui éditent l'entrée choisie)
/// forçait à apprendre un second vocabulaire pour la même idée — retiré le 9 août 2026.
///
/// Le rond en tête de rangée porte ce que la liste des raccourcis n'a pas à porter : là-bas chaque
/// ligne agit, ici une seule joue.
///
/// Le choix du LECTEUR vit ici, et pas dans la section « Musique » d'à côté, parce que c'est lui qui
/// pilote ce tableau : il change le titre de la colonne, filtre les entrées affichées, et décide
/// d'un champ ou d'un menu. Rangé à côté du volume, la cause était dans un bloc et l'effet dans
/// l'autre — « Musique » dit désormais COMMENT ça joue, « Playlists » dit QUOI, et où.
struct MusicPlaylistsSection: View {
  @AppStorage(MusicPlayer.appKey) private var musicApp = MusicApp.spotify.rawValue
  @AppStorage(SavedPlaylist.storageKey) private var libraryData = Data()
  @AppStorage(MusicPlayer.selectionKey) private var selection = ""
  @AppStorage(MusicPlayer.legacyPlaylistKey) private var legacyPlaylist = ""

  @State private var hovered: SavedPlaylist.ID?
  @State private var linkCheck = SpotifyLinkCheck.idle
  /// Les noms lus dans Musique. Chargés ici depuis que le choix du lecteur y est : c'est cette
  /// section qui sait quand il change, et elle seule qui s'en sert.
  @State private var musicPlaylists: [String] = []

  private var player: MusicApp { MusicApp(rawValue: musicApp) ?? .spotify }

  private static let nameWidth: CGFloat = 104
  private static let columns: CGFloat = 12
  private static let radioWidth: CGFloat = 16

  /// Même idiome que les deux sections de raccourcis : on n'AFFICHE que les entrées du lecteur
  /// courant, mais l'écriture réinjecte les autres — sans quoi passer à Musique effacerait les
  /// playlists Spotify, sans un mot.
  private var playlists: Binding<[SavedPlaylist]> {
    Binding(
      get: { SavedPlaylist.decode(libraryData).filter { $0.app == player } },
      set: { edited in
        let others = SavedPlaylist.decode(libraryData).filter { $0.app != player }
        libraryData = SavedPlaylist.encode(others + edited)
      })
  }

  /// Comparé en `UUID` et pas en chaîne : `uuidString` sort en MAJUSCULES, et une sélection écrite
  /// autrement ne désignerait plus rien — une liste où aucun rond n'est plein, sans explication.
  private func isSelected(_ id: UUID) -> Bool { UUID(uuidString: selection) == id }

  private var selected: SavedPlaylist? {
    playlists.wrappedValue.first { isSelected($0.id) }
  }

  var body: some View {
    Section {
      Picker("Lecteur", selection: $musicApp) {
        ForEach(MusicApp.allCases) { app in
          Text(app.label).tag(app.rawValue)
        }
      }

      columnHeaders

      if playlists.wrappedValue.isEmpty {
        Text("Aucune playlist")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      ForEach(playlists) { $entry in row($entry) }

      addButton
    } header: {
      Text("Playlists")
    } footer: {
      footer
    }
    .task(id: musicApp) {
      adoptLegacyPlaylist()
      musicPlaylists = player == .music ? await MusicPlayer.shared.musicPlaylistNames() : []
      await checkSelectedLink()
    }
    // L'identité EXCLUT `name` : c'est `checkSelectedLink` qui l'écrit quand Spotify le lui donne,
    // et se rejouer là-dessus repartait pour un aller-retour réseau qui ne pouvait rien apprendre
    // de neuf. Seuls l'entrée choisie et son lien décident qu'il y a quelque chose à revérifier.
    .task(id: selected.map { [$0.id.uuidString, $0.link] }) { await checkSelectedLink() }
  }

  private var columnHeaders: some View {
    HStack(spacing: Self.columns) {
      Color.clear.frame(width: Self.radioWidth, height: 0)
      // Retraits optiques : le texte d'un champ bordé commence à l'intérieur de son cadre, l'en-tête
      // s'aligne sur les LETTRES (cf. `TextShortcutsSection.columnHeaders`).
      Text("Nom")
        .padding(.leading, 5)
        .frame(width: Self.nameWidth, alignment: .leading)
      Text(player.linkColumn)
        .padding(.leading, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
      Color.clear.frame(width: RemoveButton.width, height: 0)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  private func row(_ entry: Binding<SavedPlaylist>) -> some View {
    let id = entry.wrappedValue.id
    return HStack(spacing: Self.columns) {
      // Un rond et pas une case à cocher : une seule playlist joue à la fois, et c'est exactement ce
      // qu'un radio dit sur macOS. Recliquer le rond plein le VIDE — sinon, une fois une playlist
      // choisie, on ne pourrait plus revenir à « reprendre la lecture en cours ».
      Button {
        selection = isSelected(id) ? "" : id.uuidString
      } label: {
        Image(systemName: isSelected(id) ? "largecircle.fill.circle" : "circle")
          .foregroundStyle(isSelected(id) ? Color.accentColor : .secondary)
      }
      .buttonStyle(.plain)
      .frame(width: Self.radioWidth)
      .help("La playlist qui se lance avec un pomodoro")

      field(entry.name, prompt: "Deep Focus")
        .frame(width: Self.nameWidth)

      // Spotify se COLLE, Musique se CHOISIT : sa bibliothèque est lisible (cf.
      // `MusicPlayer.musicPlaylistNames`), celle de Spotify ne l'est pas. Un menu là où l'on peut
      // proposer, un champ là où il faut coller — le même partage que `ActionPicker` dans la rangée
      // d'un raccourci. Musique fermée, rien à proposer : le champ reprend la main, sans quoi la
      // rangée deviendrait inéditable.
      if player == .music, !musicPlaylists.isEmpty {
        Picker("", selection: entry.link) {
          // La valeur enregistrée peut ne plus exister dans Musique (playlist renommée) : sans cette
          // entrée, le menu s'afficherait vide et l'effacerait au premier rendu.
          if !musicPlaylists.contains(entry.wrappedValue.link) {
            Text(entry.wrappedValue.link.isEmpty ? "Choisir…" : entry.wrappedValue.link)
              .tag(entry.wrappedValue.link)
          }
          ForEach(musicPlaylists, id: \.self) { name in
            Text(name).tag(name)
          }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity)
      } else {
        field(entry.link, prompt: player.playlistPrompt)
          .frame(maxWidth: .infinity)
      }

      RemoveButton(isHighlighted: hovered == id) {
        withAnimation(.snappy(duration: 0.2)) {
          playlists.wrappedValue.removeAll { $0.id == id }
          if isSelected(id) { selection = "" }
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

  /// `AlignedTextField` et pas un `TextField` SwiftUI : mêmes métriques exactement que la rangée
  /// d'un raccourci — le `TextField` rendait une boîte plus haute, texte flottant vers le bas
  /// (vérifié à la capture le 9 août 2026). C'est la raison d'être de ce composant.
  private func field(_ text: Binding<String>, prompt: String) -> some View {
    AlignedTextField(text: text, alignment: .left, placeholder: prompt)
      .padding(.horizontal, 5)
      .padding(.vertical, 3)
      .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.2)))
  }

  private var addButton: some View {
    AddRowButton("Ajouter une playlist") {
      let entry = SavedPlaylist(app: player)
      playlists.wrappedValue.append(entry)
      // La nouvelle joue d'office : on vient de demander une playlist, pas de garder l'ancienne.
      selection = entry.id.uuidString
    }
    // Une rangée vierge de plus n'apporte rien tant que la précédente n'a pas de destination — même
    // règle que les raccourcis, et c'est elle qui empêche d'empiler des lignes vides d'un doigt.
    .disabled(
      playlists.wrappedValue.contains { $0.link.trimmingCharacters(in: .whitespaces).isEmpty })
  }

  @ViewBuilder private var footer: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let message = linkCheck.message {
        Label(message, systemImage: linkCheck.icon)
          .foregroundStyle(linkCheck.tint)
      }
      Text(
        "Le rond désigne la playlist qui se lance avec un pomodoro — sans lui, Today reprend "
          + "simplement la lecture en cours. Elle repart du début à chaque remise à zéro du "
          + "minuteur, pas après une pause."
      )
      .foregroundStyle(.secondary)
    }
  }

  /// Spotify ne sait pas lister ses playlists, alors la section dit au moins ce qu'elle a COMPRIS du
  /// lien de celle qui joue — la vraie question devant un identifiant de 22 caractères. Et le titre
  /// obtenu la NOMME quand elle n'a pas de nom : celui qu'on taperait est déjà celui de Spotify.
  private func checkSelectedLink() async {
    linkCheck = .idle
    guard player == .spotify, let entry = selected,
      let uri = MusicPlaylist.spotifyURI(from: entry.link)
    else { return }
    // Le champ se remplit caractère par caractère. `.task(id:)` annule la passe précédente à chaque
    // frappe : cette attente fait qu'une seule part vraiment sur le réseau, la dernière.
    try? await Task.sleep(for: .milliseconds(500))
    guard !Task.isCancelled else { return }
    linkCheck = .checking
    guard let title = await MusicPlayer.spotifyTitle(for: uri) else {
      linkCheck = .unknown
      return
    }
    linkCheck = .found(title)
    guard entry.name.isEmpty else { return }
    var all = playlists.wrappedValue
    guard let index = all.firstIndex(where: { $0.id == entry.id }) else { return }
    all[index].name = title
    playlists.wrappedValue = all
  }

  /// Le lien d'avant la bibliothèque, promu en première entrée. `libraryData` vide et pas « décodée
  /// vide » : une bibliothèque que l'utilisateur a VIDÉE contient « [] », et ne doit pas voir
  /// l'ancien lien ressusciter à chaque ouverture des réglages.
  private func adoptLegacyPlaylist() {
    guard libraryData.isEmpty, !legacyPlaylist.isEmpty else { return }
    let entry = SavedPlaylist(link: legacyPlaylist, app: player)
    libraryData = SavedPlaylist.encode([entry])
    selection = entry.id.uuidString
    legacyPlaylist = ""
  }
}

struct PomodoroSettingsTab: View {
  @AppStorage(PomodoroTimer.autoStartStorageKey) private var pomodoroAutoStart = false
  @AppStorage(PomodoroAlertStyle.storageKey) private var phaseEndAlert = PomodoroAlertStyle.none
    .rawValue
  @AppStorage(MusicPlayer.enabledKey) private var musicEnabled = false
  @AppStorage(MusicPlayer.volumeKey) private var musicVolume = MusicPlayer.defaultVolume
  @AppStorage(MusicPlayer.fadeKey) private var musicFade = MusicPlayer.defaultFadeSeconds

  var body: some View {
    // 820 : ce qu'il faut pour que « Minuteur », « Sons » et « Musique » tiennent SANS défiler —
    // vérifié à la capture d'écran le 9 août 2026 (la section « Sons » est passée d'1 à 4 rangées,
    // une par événement sonore, chacune alignée sur une seule ligne via `LabeledContent`). Les deux
    // sections de raccourcis, elles, débordent et déborderont toujours : leurs tableaux grandissent
    // d'une ligne à chaque raccourci ajouté, aucune hauteur fixe ne peut les contenir. Elles sont en
    // dernier pour cette raison, et c'est le défilement du `Form` qui les sert.
    SettingsPane(height: 820) {
      Section("Minuteur") {
        Toggle("Enchaîner automatiquement les phases", isOn: $pomodoroAutoStart)

        Picker("Fin d'étape", selection: $phaseEndAlert) {
          ForEach(PomodoroAlertStyle.allCases) { style in
            Text(style.label).tag(style.rawValue)
          }
        }
        .help(
          "Le plein écran n'apparaît qu'à la fin d'un travail, et c'est son bouton qui ouvre la "
            + "pause — l'enchaînement automatique l'attend.")
      }

      // Les quatre événements sonores du minuteur, chacun réglable indépendamment — sans ça, un son
      // qui rappelle une autre app (ex. le bruit de fin de tâche d'un outil en ligne de commande) ne
      // se change pas.
      Section("Sons") {
        SoundPickerRow(
          label: "Démarrage", key: PomodoroSound.start.storageKey,
          defaultValue: PomodoroSound.start.defaultSoundName)
        SoundPickerRow(
          label: "Pause", key: PomodoroSound.pause.storageKey,
          defaultValue: PomodoroSound.pause.defaultSoundName)
        SoundPickerRow(
          label: "Début de pause", key: PomodoroSound.rest.storageKey,
          defaultValue: PomodoroSound.rest.defaultSoundName)
        SoundPickerRow(
          label: "Alarme", key: PomodoroTimer.alertSoundStorageKey,
          defaultValue: PomodoroTimer.defaultAlertSound)
      }

      // Ce que fait la musique, pas ce qu'elle joue : le choix du lecteur est parti avec le tableau
      // qu'il pilote (cf. `MusicPlaylistsSection`).
      Section("Musique") {
        Toggle("Jouer pendant les phases de travail", isOn: $musicEnabled)

        Stepper("Volume : \(musicVolume) %", value: $musicVolume, in: 0...100, step: 5)

        Stepper("Fondu avant l'alarme : \(musicFade) s", value: $musicFade, in: 3...15)
      }

      MusicPlaylistsSection()

      PomodoroKeyShortcutsSection()
      PomodoroTextShortcutsSection()
    }
  }
}

/// Une rangée « son système + bouton de test », pour un des quatre événements sonores du pomodoro
/// (démarrage, pause, début de pause, alarme — cf. `PomodoroSound` et
/// `PomodoroTimer.alertSoundStorageKey`). Les quatre rangées ne diffèrent que par leur étiquette et
/// leur clé de réglage, d'où la clé passée à l'initialisation plutôt que quatre blocs Picker+Bouton
/// recopiés.
struct SoundPickerRow: View {
  let label: String
  @AppStorage private var sound: String

  init(label: String, key: String, defaultValue: String) {
    self.label = label
    _sound = AppStorage(wrappedValue: defaultValue, key)
  }

  var body: some View {
    // `LabeledContent`, comme « Recherche manuelle » plus haut : c'est lui qui aligne le picker et
    // le bouton sur la colonne des autres rangées, seuls, ils flotteraient à gauche l'un sous
    // l'autre.
    LabeledContent(label) {
      HStack(spacing: 12) {
        Picker("", selection: $sound) {
          ForEach(PomodoroTimer.availableSounds, id: \.self) { name in
            Text(name).tag(name)
          }
        }
        .labelsHidden()
        .frame(width: 130)

        Button("Tester le son") {
          NSSound(named: sound)?.play()
        }
      }
    }
  }
}

/// Le pendant, pour les cinq commandes du minuteur, de `KeyShortcutsSection` (onglet Raccourcis) :
/// MÊME patron — une ligne par raccourci, chacune choisit sa propre action, ajout/retrait libres —
/// plutôt qu'un tableau à 5 lignes fixes. Le tableau fixe avait fini par cohabiter avec une section
/// de synonymes greffée dessus (le 4 août 2026) : deux façons de lire « une combinaison pour une
/// action » dans la même fenêtre, la confusion signalée. Reprendre le patron déjà clair de l'onglet
/// Raccourcis, restreint aux actions du minuteur via `PomodoroActionPicker`, n'en laisse qu'une.
///
/// Même stockage que l'onglet Raccourcis (`KeyShortcut.storageKey`) : un raccourci Pomodoro réglé ici
/// répondrait aussi à un onglet Raccourcis qui l'afficherait — il ne l'affiche plus (cf.
/// `KeyShortcutsSection.shortcuts`, qui filtre l'inverse), mais rien n'empêcherait de le remontrer un
/// jour sans migration.
struct PomodoroKeyShortcutsSection: View {
  @AppStorage(KeyShortcut.storageKey) private var keyData = Data()
  @State private var hovered: KeyShortcut.ID?

  private static let keyWidth: CGFloat = 104
  private static let columns: CGFloat = 10

  private var shortcuts: Binding<[KeyShortcut]> {
    Binding(
      get: { KeyShortcut.decode(keyData).filter { isPomodoro($0.expansion) } },
      set: { edited in
        var all = KeyShortcut.decode(keyData)
        all.removeAll { isPomodoro($0.expansion) }
        keyData = KeyShortcut.encode(all + edited)
      })
  }

  private func isPomodoro(_ token: String) -> Bool {
    AppCommand(token: token)?.isPomodoro ?? false
  }

  var body: some View {
    Section {
      if shortcuts.wrappedValue.isEmpty {
        Text("Aucune combinaison")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        columnHeaders
      }
      ForEach(shortcuts) { $shortcut in row($shortcut) }
      addButton
    } header: {
      Text("Saisie rapide")
    } footer: {
      Text("Une combinaison agit même quand Today est en arrière-plan.")
        .foregroundStyle(.secondary)
    }
    // Les combinaisons sont enregistrées auprès du système : sans réenregistrement, l'ancienne
    // répondrait encore (même raison qu'à l'onglet Raccourcis).
    .onChange(of: keyData) { GlobalHotKey.shared.reload() }
  }

  private var columnHeaders: some View {
    HStack(spacing: Self.columns) {
      Text("Action")
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text("Touches")
        .frame(width: Self.keyWidth, alignment: .center)
      Color.clear.frame(width: RemoveButton.width, height: 0)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }

  private func row(_ shortcut: Binding<KeyShortcut>) -> some View {
    let id = shortcut.wrappedValue.id
    return HStack(spacing: Self.columns) {
      PomodoroActionPicker(token: shortcut.expansion)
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
      shortcuts.wrappedValue.append(KeyShortcut(expansion: AppCommand.pomodoroStart.token))
    }
    .disabled(shortcuts.wrappedValue.contains { $0.key == nil })
  }
}

/// Le pendant, pour les cinq commandes du minuteur, de `TextShortcutsSection` — même raison et même
/// patron que `PomodoroKeyShortcutsSection` ci-dessus, côté abréviations tapées dans la capsule.
struct PomodoroTextShortcutsSection: View {
  @AppStorage(TextShortcut.storageKey) private var textData = Data()
  @State private var hovered: TextShortcut.ID?

  private static let triggerWidth: CGFloat = 96
  private static let columns: CGFloat = 12

  private var shortcuts: Binding<[TextShortcut]> {
    Binding(
      get: { TextShortcut.decode(textData).filter { isPomodoro($0.expansion) } },
      set: { edited in
        var all = TextShortcut.decode(textData)
        all.removeAll { isPomodoro($0.expansion) }
        textData = TextShortcut.encode(all + edited)
      })
  }

  private func isPomodoro(_ token: String) -> Bool {
    AppCommand(token: token)?.isPomodoro ?? false
  }

  var body: some View {
    Section {
      if shortcuts.wrappedValue.isEmpty {
        Text("Aucune abréviation")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        columnHeaders
      }
      ForEach(shortcuts) { $shortcut in row($shortcut) }
      addButton
    } header: {
      Text("Actions Spotlight")
    } footer: {
      Text("Tapez l'abréviation puis ⇥, dans la saisie rapide comme dans une liste.")
        .foregroundStyle(.secondary)
    }
  }

  private var columnHeaders: some View {
    HStack(spacing: Self.columns) {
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
      AlignedTextField(text: shortcut.trigger)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.2)))
        .frame(width: Self.triggerWidth)
      PomodoroActionPicker(token: shortcut.expansion)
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
    AddRowButton("Ajouter une abréviation") {
      shortcuts.wrappedValue.append(
        TextShortcut(trigger: "", expansion: AppCommand.pomodoroStart.token))
    }
    .disabled(
      shortcuts.wrappedValue.contains { $0.trigger.trimmingCharacters(in: .whitespaces).isEmpty })
  }
}

/// Le même menu qu'`ActionPicker`, réduit aux cinq actions du minuteur : les seules concernées ici.
struct PomodoroActionPicker: View {
  @Binding var token: String

  var body: some View {
    Picker("", selection: $token) {
      ForEach(AppCommand.pomodoroCommands) { command in
        Text(command.label).tag(command.token)
      }
    }
    .labelsHidden()
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
