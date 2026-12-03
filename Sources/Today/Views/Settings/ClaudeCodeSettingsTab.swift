import AppKit
import Carbon.HIToolbox
import SwiftData
import SwiftUI

/// Le branchement de Claude Code sur le serveur MCP de Today (cf. `MCPServer`, `MCPSettings`).
struct ClaudeCodeSettingsTab: View {
  @Environment(MCPServer.self) private var server
  @AppStorage(MCPSettings.enabledKey) private var enabled = false
  @State private var key = MCPSettings.key()
  @State private var copied = false

  private var command: String {
    MCPSettings.command(name: MCPSettings.serverName(), port: MCPSettings.port(), key: key)
  }

  var body: some View {
    SettingsPane(height: 400) {
      Section {
        Toggle("Autoriser Claude Code à modifier Today", isOn: $enabled)
        LabeledContent("État") { status }
      } footer: {
        Text(
          "Claude Code peut alors lire et modifier tes projets, listes et tâches, quand tu le lui "
            + "demandes. Today doit être ouvert.")
      }
      if enabled {
        Section {
          Text(command)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
          HStack {
            Button {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(command, forType: .string)
              copied = true
            } label: {
              // Les deux libellés sont toujours là, l'un transparent : le bouton garde la largeur
              // du plus long et ne rétrécit pas sous le doigt au « Copié ! ».
              ZStack {
                Text("Copier la commande").opacity(copied ? 0 : 1)
                Text("Copié !").opacity(copied ? 1 : 0)
              }
            }
            // Le libellé revient seul : un « Copié ! » figé ne dirait plus rien au clic suivant.
            .task(id: copied) {
              guard copied else { return }
              try? await Task.sleep(nanoseconds: 1_500_000_000)
              copied = false
            }
            Button("Régénérer la clé") {
              key = MCPSettings.regenerateKey()
              server.start(port: MCPSettings.port(), key: key)
            }
          }
        } header: {
          Text("Brancher Claude Code, une seule fois")
        } footer: {
          Text(
            "À coller dans un terminal. Régénérer la clé débranche l'ancienne commande. Ne mets "
              + "jamais delete_item en « toujours autoriser » : chaque suppression doit te demander "
              + "confirmation.")
        }
      }
    }
    .onChange(of: enabled) { _, on in
      if on { server.start(port: MCPSettings.port(), key: key) } else { server.stop() }
    }
  }

  @ViewBuilder private var status: some View {
    switch server.state {
    case .off: Text("Éteint").foregroundStyle(.secondary)
    case .listening(let port): Text("Écoute sur le port \(port)").foregroundStyle(.secondary)
    case .failed(let message): Text(message).foregroundStyle(.red)
    }
  }
}
