import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

struct TasksSettingsTab: View {
  @AppStorage(CompletedTaskRetention.storageKey) private var retentionRaw = CompletedTaskRetention
    .untilNextDay.rawValue
  @AppStorage(TodoList.autoSortCompletedStorageKey) private var autoSortCompleted = true
  @AppStorage(TaskItem.progressResetsDailyStorageKey) private var progressResetsDaily = true

  var body: some View {
    SettingsPane(height: 500) {
      Section {
        Picker("Conserver", selection: $retentionRaw) {
          ForEach(CompletedTaskRetention.allCases) { option in
            Text(option.label).tag(option.rawValue)
          }
        }

        Toggle("Descendre en bas de la liste", isOn: $autoSortCompleted)
        Toggle("Réinitialiser l'anneau de progression chaque jour", isOn: $progressResetsDaily)
      } header: {
        Text("Tâches cochées")
      } footer: {
        Text(
          "Désactivé, l'anneau d'une liste ou d'un projet cumule tout ce qui a jamais été coché, "
            + "au lieu de repartir de zéro chaque jour."
        )
        .foregroundStyle(.secondary)
      }

      RemindersSyncSection()
    }
  }
}

/// Le pont avec l'app Rappels : UNE liste, et deux sens qu'on active séparément.
///
/// La même liste dans les deux sens, et c'est le réglage qui porte tout le reste : elle borne
/// l'import à ce que l'utilisateur a désigné. Sans elle, activer l'import aspirerait tout ce que
/// contient Rappels — les courses, les rappels d'anniversaire, les listes partagées — dans une app
/// de travail. Les deux bascules restent inertes tant qu'aucune liste n'est choisie, et la vue le
/// DIT plutôt que de le laisser deviner : un réglage qui peut s'oublier en silence est un bug en
/// attente.
struct RemindersSyncSection: View {
  @Environment(RemindersService.self) private var remindersService
  @AppStorage(RemindersSync.pushStorageKey) private var push = false
  @AppStorage(RemindersSync.importStorageKey) private var importReminders = false
  @AppStorage(RemindersSync.listStorageKey) private var listID = ""
  @AppStorage(RemindersSync.dueHourStorageKey) private var dueHour = RemindersSync.dueHour
  @AppStorage(RemindersSync.eventCalendarStorageKey) private var eventCalendarID = ""
  @State private var accessDenied = false

  var body: some View {
    Section("Rappels et Calendrier Apple") {
      if accessDenied {
        Text(RemindersError.accessDenied.errorDescription ?? "")
          .font(.app(.caption)).foregroundStyle(.secondary)
        Button("Ouvrir les Réglages Système") {
          let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!
          NSWorkspace.shared.open(url)
        }
      } else {
        Picker("Liste", selection: $listID) {
          Text("Aucune").tag("")
          ForEach(remindersService.writableLists, id: \.calendarIdentifier) { list in
            Text(list.title).tag(list.calendarIdentifier)
          }
        }

        Toggle("Créer un rappel pour les tâches datées", isOn: $push)
        Toggle("Importer les rappels datés comme tâches", isOn: $importReminders)

        if push {
          // L'heure des tâches qui n'en ont pas : une tâche peut porter la sienne (cf.
          // `WhenPicker`), et c'est elle qui prime alors. Sans aucune des deux, le rappel échoirait
          // à minuit et sonnerait la veille au soir.
          // ponytail: heures pleines seulement — les minutes demanderaient de stocker un minutage
          // plutôt qu'une heure, à faire si 8 h 30 manque vraiment comme DÉFAUT (une tâche, elle,
          // sait déjà se poser à 8 h 30).
          Picker("Heure par défaut", selection: $dueHour) {
            ForEach(0..<24, id: \.self) { hour in
              Text(String(format: "%02d:00", hour)).tag(hour)
            }
          }
          Text(
            "Pour les tâches sans heure à elles. Les rappels déjà créés gardent la leur : "
              + "seuls les prochains suivent ce réglage."
          )
          .font(.app(.caption)).foregroundStyle(.secondary)
        }

        // HORS du `if push`, et c'est délibéré : ce réglage-ci se suffit à lui-même. Rangé sous la
        // bascule des rappels, il fallait TROIS réglages justes pour qu'une durée devienne un
        // événement, et rien ne disait lequel manquait. Il n'en reste qu'un — et le menu
        // « Durée… » d'une tâche vient le chercher ici quand il est vide.
        //
        // La durée est ce qui sépare une sonnerie d'un créneau : une tâche qui dit combien de
        // temps elle prend demande de la PLACE dans la journée.
        Picker("Calendrier des tâches avec durée", selection: $eventCalendarID) {
          Text("Aucun").tag("")
          ForEach(remindersService.writableEventCalendars, id: \.calendarIdentifier) { calendar in
            Text(calendar.title).tag(calendar.calendarIdentifier)
          }
        }
        Text(
          "Une tâche DATÉE à laquelle on donne une durée (clic droit ▸ Durée…) part comme "
            + "ÉVÉNEMENT dans ce calendrier, au lieu d'un rappel. Sans date, rien ne part : "
            + "c'est la date qui déclenche. Le lien vaut dans les deux sens : retirer la durée "
            + "efface l'événement, et un créneau déplacé, rallongé ou supprimé dans Calendrier "
            + "revient dans la tâche."
        )
        .font(.app(.caption)).foregroundStyle(.secondary)

        if listID.isEmpty && (push || importReminders) {
          // Le triangle plutôt que le texte seul : une bascule allumée a l'air de marcher, et un
          // gris secondaire sous elle se lit comme une note de bas de page. L'icône est ce qui dit
          // que le réglage est INCOMPLET. `.orange` en dur est correct ici — c'est la couleur
          // système de l'avertissement, la même dans les deux thèmes (contrairement à un fond de
          // maquette, qui lui se doublerait).
          Label {
            Text("Choisis une liste : sans elle, rien ne circule dans un sens ni dans l'autre.")
              .font(.app(.caption)).foregroundStyle(.secondary)
          } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
          }
        }
      }
    }
    // L'accès est demandé à l'ouverture de l'onglet, pas au premier basculement : `writableLists`
    // est VIDE tant qu'il n'est pas accordé, et le Picker n'aurait affiché que « Aucune » — soit
    // un réglage qui a l'air cassé plutôt qu'un réglage qui demande la permission. Celui du
    // CALENDRIER est une autorisation distincte, et son Picker a le même besoin.
    .task {
      accessDenied = ((try? await remindersService.requestAccess()) == nil)
      await remindersService.requestEventAccess()
      rememberCalendarName()
    }
    .onChange(of: eventCalendarID) { rememberCalendarName() }
  }

  /// Recopie le nom du calendrier choisi à côté de son identifiant — cf.
  /// `RemindersSync.eventCalendarNameStorageKey` pour la raison. À l'ouverture ET au changement :
  /// un calendrier renommé ailleurs se rattrape à la visite suivante.
  private func rememberCalendarName() {
    remindersService.rememberEventCalendarName(for: eventCalendarID)
  }
}
