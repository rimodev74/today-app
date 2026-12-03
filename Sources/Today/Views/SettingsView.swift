import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

/// Les quatre onglets des Réglages, nommés pour qu'un appelant puisse en VISER un.
///
/// Existe parce qu'un réglage sans lequel une fonction ne marche pas doit être atteignable depuis
/// l'endroit où l'on s'en aperçoit — le menu « Durée… » d'une tâche envoie ici quand aucun
/// calendrier d'événements n'est choisi. Sans onglet visé, on ouvrait les Réglages sur le dernier
/// panneau consulté, c'est-à-dire à côté de la réponse.
enum SettingsTab: String {
  case general
  case shortcuts
  case tasks
  case pomodoro
  case claudeCode

  static let storageKey = "settingsTab"

  /// Ouvre les Réglages sur cet onglet. `UserDefaults` en direct et pas un `@AppStorage` chez
  /// l'appelant : la rangée d'une tâche n'a aucune raison de s'abonner à un réglage qu'elle ne
  /// fait qu'écrire, et elles sont deux cents par page.
  static func select(_ tab: SettingsTab) {
    UserDefaults.standard.set(tab.rawValue, forKey: storageKey)
  }
}

struct SettingsView: View {
  @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.general.rawValue

  var body: some View {
    TabView(selection: $tab) {
      GeneralSettingsTab()
        .tabItem { Label("Général", systemImage: "gearshape") }
        .tag(SettingsTab.general.rawValue)

      ShortcutsSettingsTab()
        .tabItem { Label("Raccourcis", systemImage: "keyboard") }
        .tag(SettingsTab.shortcuts.rawValue)

      TasksSettingsTab()
        .tabItem { Label("Tâches", systemImage: "checklist") }
        .tag(SettingsTab.tasks.rawValue)

      PomodoroSettingsTab()
        .tabItem { Label("Pomodoro", systemImage: "timer") }
        .tag(SettingsTab.pomodoro.rawValue)

      ClaudeCodeSettingsTab()
        .tabItem { Label("Claude Code", systemImage: "terminal") }
        .tag(SettingsTab.claudeCode.rawValue)
    }
    .frame(width: 460)
    // Sans ça, `TabView` fait fondre l'ancien panneau dans le nouveau à chaque clic d'onglet.
    .transaction { $0.disablesAnimations = true }
  }
}

// ponytail: shared sizing only, pas de wrapper générique de pane
struct SettingsPane<Content: View>: View {
  /// 360 va à trois sections courtes (« Général » depuis le profil : 300 le faisait défiler). Un
  /// onglet plus chargé le dit — sans quoi ses dernières rangées ne sont pas absentes, elles sont
  /// SOUS le bord, ce qui est pire : rien ne les annonce.
  var height: CGFloat = 360
  @ViewBuilder var content: Content

  var body: some View {
    Form { content }
      .formStyle(.grouped)
      .frame(height: height)
  }
}
