import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

struct GeneralSettingsTab: View {
  @Environment(UserProfile.self) private var profile
  @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.system.rawValue
  @AppStorage(DockIcon.hiddenKey) private var dockIconHidden = false
  @State private var autoCheckUpdates = SparkleUpdater.shared.automaticallyChecksForUpdates

  private var version: String {
    let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    return "\(short) (\(build))"
  }

  var body: some View {
    SettingsPane {
      Section("Profil") {
        ProfileSettingsRows(profile: profile)
      }

      Section("Apparence") {
        Picker("Thème", selection: $themeRaw) {
          ForEach(AppTheme.allCases) { option in
            Text(option.label).tag(option.rawValue)
          }
        }

        Toggle("Masquer l'icône du Dock", isOn: $dockIconHidden)
          .onChange(of: dockIconHidden) { _, hidden in DockIcon.apply(hidden: hidden) }
        Text(
          "Today reste ouvrable depuis son icône de barre de menus ou le raccourci de saisie rapide."
        )
        .font(.app(.caption))
        .foregroundStyle(.secondary)
      }

      Section("Mises à jour") {
        LabeledContent("Version installée", value: version)

        Toggle("Vérifier automatiquement", isOn: $autoCheckUpdates)
          .onChange(of: autoCheckUpdates) { _, value in
            SparkleUpdater.shared.automaticallyChecksForUpdates = value
          }

        // `LabeledContent` et pas un `HStack` : c'est lui qui aligne le bouton sur la colonne des
        // autres rangées du formulaire groupé, seul, il flottait à gauche.
        LabeledContent("Recherche manuelle") {
          Button("Rechercher une mise à jour") {
            SparkleUpdater.shared.checkForUpdates()
          }
        }
      }
    }
  }
}

/// Nom et photo du profil affiché en haut de la sidebar (cf. `ProfileCard`, qui ne fait plus
/// qu'afficher). Des rangées et pas une vue à part entière : c'est le `Form` de l'onglet qui
/// aligne les libellés sur ceux des autres sections.
struct ProfileSettingsRows: View {
  @Bindable var profile: UserProfile
  @State private var importError: String?

  var body: some View {
    LabeledContent("Photo") {
      HStack(spacing: 12) {
        AvatarView(profile: profile, size: 40)
        Button("Choisir…", action: choosePhoto)
        if profile.avatarData != nil {
          Button("Retirer") { profile.avatarData = nil }
        }
      }
    }

    TextField("Prénom", text: $profile.firstName)
    TextField("Nom", text: $profile.lastName)

    if let importError {
      Text(importError)
        .font(.caption)
        .foregroundStyle(.red)
    }
  }

  /// `NSOpenPanel` depuis l'action du bouton, pas `.fileImporter` (cf. `AvatarPicker`).
  private func choosePhoto() {
    importError = nil
    AvatarPicker.choose(
      onPicked: { profile.avatarData = $0 },
      onInvalid: { importError = "Ce fichier n'est pas une image valide." })
  }
}

/// Enregistreur de raccourci : le bouton passe en écoute et capture la PROCHAINE combinaison
/// frappée. Il ne stocke rien lui-même — il rend une `KeyCombo` à qui l'affiche, que ce soit le
/// réglage de la saisie rapide ou la ligne d'un raccourci d'action.
///
/// Moniteur `NSEvent` local et pas `.onKeyPress` : le second ne voit que ce que SwiftUI veut bien
/// lui laisser (une combinaison à modificateurs part d'abord au menu — ⌘Q quitterait l'app en pleine
/// saisie), alors qu'un moniteur local voit l'événement AVANT le menu et peut le consommer
/// (`return nil`).
///
/// Interne et non privé : l'accueil du premier lancement s'en sert pour changer la combinaison de
/// la capsule quand celle d'office est déjà prise.
struct HotKeyRecorder: View {
  @Binding var combo: KeyCombo?
  var width: CGFloat = 150

  @State private var monitor: Any?
  /// Écoute la perte de la clé de la fenêtre qui porte l'enregistreur : cliquer ailleurs, changer
  /// d'app ou fermer la fenêtre ne doit pas laisser l'écoute armée.
  @State private var resignObserver: Any?

  var body: some View {
    Button(title) {
      if monitor == nil { start() } else { stop() }
    }
    .frame(width: width)
    // Retirer une combinaison n'a pas de bouton à lui : une croix de plus par ligne ferait trois
    // contrôles pour un réglage qu'on pose une fois. ⌫ pendant l'écoute est le geste des Réglages
    // Système, et l'infobulle est là au moment exact où on cherche comment faire.
    .help("Cliquez puis tapez la combinaison. ⌫ la retire, ⎋ annule.")
    // Un moniteur laissé installé continuerait d'avaler les frappes de toute l'app.
    .onDisappear(perform: stop)
  }

  private var title: String {
    if monitor != nil { return "Tapez…" }
    return combo?.label ?? "Aucun"
  }

  private func start() {
    // La fenêtre clé AU CLIC est celle du bouton. Un moniteur local voit les frappes de TOUTES les
    // fenêtres de l'app : sans ce filtre, taper dans la fenêtre principale pendant l'écoute
    // capturait la combinaison à la place de l'enregistreur.
    guard let window = NSApp.keyWindow else { return }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: .main
    ) { _ in
      MainActor.assumeIsolated { stop() }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
      guard let window, event.window === window else { return event }
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      switch Int(event.keyCode) {
      case kVK_Escape where modifiers.isEmpty:
        stop()
        return nil
      case kVK_Delete where modifiers.isEmpty:
        combo = nil
        stop()
        return nil
      default:
        break
      }
      // Un raccourci GLOBAL sans modificateur volerait la touche à toutes les apps : on en exige
      // au moins un, d'où le `nil` que rend `combo(capturing:)`.
      guard let captured = GlobalHotKey.combo(capturing: event) else {
        NSSound.beep()
        return nil
      }
      combo = captured
      stop()
      return nil
    }
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    resignObserver = nil
  }
}
