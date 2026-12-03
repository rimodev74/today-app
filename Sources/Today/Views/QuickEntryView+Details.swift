import AppKit
import SwiftData
import SwiftUI

/// Les blocs `.details` (sous-tâches) et `.queue` (la fournée en attente) de la capsule.
extension QuickEntryView {
  /// Les sous-tâches, et rien d'autre.
  ///
  /// Les notes ont été retirées : dans une capsule dont le geste est « noter vite et repartir »,
  /// personne n'écrivait de texte long — et elles coûtaient cher pour ça. C'est leur `TextField`
  /// que Tab ouvrait, le double sens de touche par lequel la capsule plantait dès qu'elle affichait
  /// autre chose. Une note s'écrit dans la tâche, une fois ouverte.
  var detailsBox: some View {
    VStack(alignment: .leading, spacing: 9) {
      ForEach(subtasks.indices, id: \.self, content: subtaskRow)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Case décorative réduite, comme dans les sous-tâches d'une vraie tâche : il n'y a rien à cocher
  /// sur une étape qu'on est en train d'écrire, mais la ligne doit se lire comme une sous-tâche.
  func subtaskRow(_ index: Int) -> some View {
    HStack(spacing: 9) {
      TaskCheckbox(isCompleted: false, compact: true) {}
        .allowsHitTesting(false)
      TextField("Sous-tâche", text: $subtasks[index])
        .textFieldStyle(.plain)
        .font(.app(14))
        .focused($focus, equals: .subtask(index))
        .onKeyPress(phases: .down, action: enqueueShortcut)
        // Même geste que dans la page d'une tâche (cf. `enterOnSubtask`) : Entrée enchaîne sur une
        // étape de plus, et n'enregistre que si celle-ci est restée vide.
        .onSubmit {
          if subtasks[index].trimmingCharacters(in: .whitespaces).isEmpty {
            save()
          } else {
            addSubtask()
          }
        }
    }
  }

  /// La fournée en attente. Sa raison d'être est de rendre VISIBLE ce qui est déjà déposé : sans
  /// elle, empiler à l'aveugle reviendrait à taper dans le vide en espérant que ça a pris.
  var queueBox: some View {
    VStack(spacing: 0) {
      ForEach(Array(queued.enumerated()), id: \.element.id) { index, pending in
        if index > 0 { Divider() }
        queueRow(pending)
      }
    }
    .padding(.vertical, 4)
  }

  func queueRow(_ pending: PendingTask) -> some View {
    HStack(spacing: 10) {
      TaskCheckbox(isCompleted: false) {}
        .allowsHitTesting(false)
      Text(pending.title).font(.app(14)).lineLimit(1)
      Spacer(minLength: 10)
      if let when = pending.when {
        Text(TokenPill.schedule(when, minutes: pending.minutes))
          .font(.app(11))
          .foregroundStyle(Color.accentColor)
      }
      // La destination est rappelée sur chaque ligne : rien n'oblige les tâches d'une même fournée
      // à partir au même endroit, le chip peut changer entre deux ⌘↩.
      if let name = project(for: pending.targetID)?.title ?? list(for: pending.targetID)?.title {
        Text(name).font(.app(11)).foregroundStyle(.tertiary)
      }
      Button {
        withAnimation(.bouncy(duration: 0.35)) { queued.removeAll { $0.id == pending.id } }
      } label: {
        Image(systemName: "xmark").font(.app(10, weight: .semibold))
      }
      .buttonStyle(.plain)
      .foregroundStyle(.tertiary)
      .help("Retirer de la fournée")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }

  /// Teinte du chip de destination : la même couleur de base que le fond de la capsule, mélangée au
  /// noir par petites touches pour se lire un cran plus SOMBRE — mais gardée translucide, PAS un
  /// aplat opaque. Un aplat opaque se voit bien sur un fond clair (c'est pour ça qu'il avait
  /// remplacé `.quaternary.opacity(…)`, qui s'y noyait), mais posé par-dessus un verre qui, lui,
  /// laisse deviner ce qu'il y a derrière, il devient un timbre mort dès que le fond est chargé —
  /// mesuré par-dessus une capture d'écran riche en contraste : le chip seul perdait tout l'effet
  /// liquid glass que le reste de la capsule gardait.
  static func chipTint(picking: Bool) -> Color {
    // Un cran au-dessus du tint de la capsule (0.45) : assez pour rester lisible sur un fond clair
    // sans redevenir l'aplat qu'on vient de retirer.
    chipBase(picking: picking).opacity(0.6)
  }

  /// Repli pré-macOS 26 : pas de verre à nourrir, donc l'aplat opaque d'origine reste le bon choix —
  /// c'est la même densification que le repli material de `pane`.
  static func chipFill(picking: Bool) -> Color { chipBase(picking: picking) }

  /// Le fond de la fenêtre, assombri : UNE définition pour les deux chemins.
  ///
  /// Pas `dualColor` (cf. `Theme.swift`) : il fige deux valeurs hexadécimales, alors que cette
  /// teinte se DÉRIVE de `windowBackgroundColor` — qui varie avec la version de macOS et l'accent
  /// de fenêtre. En figer deux copies changerait la teinte du chip sur chaque système.
  static func chipBase(picking: Bool) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let base =
          NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB) ?? .windowBackgroundColor
        let fraction = picking ? (dark ? 0.22 : 0.14) : (dark ? 0.14 : 0.08)
        return base.blended(withFraction: fraction, of: .black) ?? base
      })
  }
}
