import SwiftUI

public class ConsoleState: ObservableObject {
    @Published public var logEntries: [String] = []
    @Published public var commandInput: String = ""
    @Published public var isRunning: Bool = false

    public init() {
        appendLog("[MacVise Console] Prêt. Entrez une commande pour l'exécuter sur le serveur.")
    }

    public func appendLog(_ text: String) {
        logEntries.append(text)
    }

    public func clear() {
        logEntries.removeAll()
    }
}

public struct ConsoleView: View {
    @ObservedObject var state: ConsoleState
    let showHeader: Bool
    let onSendCommand: (String) -> Void

    public init(
        state: ConsoleState,
        showHeader: Bool = true,
        onSendCommand: @escaping (String) -> Void
    ) {
        self.state = state
        self.showHeader = showHeader
        self.onSendCommand = onSendCommand
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showHeader {
                // Header Console
                HStack {
                    Label("Terminal & Console SSH", systemImage: "terminal.fill")
                        .font(.headline)
                    Spacer()
                    Button("Effacer") {
                        state.clear()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(NSColor.controlBackgroundColor))

                Divider()
            }

            // Sortie Console / Logs
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(state.logEntries.enumerated()), id: \.offset) { index, log in
                            Text(log)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.green)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(index)
                        }
                    }
                    .padding(8)
                }
                .background(Color.black)
                .onChange(of: state.logEntries.count) { _ in
                    if !state.logEntries.isEmpty {
                        proxy.scrollTo(state.logEntries.count - 1, anchor: .bottom)
                    }
                }
            }

            Divider()

            // Barre de saisie de commandes
            HStack(spacing: 8) {
                Text("$")
                    .font(.system(.body, design: .monospaced))
                    .fontWeight(.bold)
                    .foregroundColor(.green)

                TextField("Entrez une commande (ex: ls -la, df -h, uname -a...)", text: $state.commandInput, onCommit: submitCommand)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(.body, design: .monospaced))

                Button("Envoyer", action: submitCommand)
                    .disabled(state.commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(6)
            .background(Color(NSColor.controlBackgroundColor))
        }
    }

    private func submitCommand() {
        let cmd = state.commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cmd.isEmpty {
            state.appendLog("$ \(cmd)")
            state.commandInput = ""
            onSendCommand(cmd)
        }
    }
}
