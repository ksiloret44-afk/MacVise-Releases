import AppKit
import SwiftUI

/// Éditeur de code intégré avec coloration syntaxique en direct (NSViewRepresentable + NSTextView)
public struct SyntaxTextEditor: NSViewRepresentable {
    @Binding var text: String
    let fileExtension: String

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)

        let textView = NSTextView()
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.backgroundColor = NSColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
        textView.insertionPointColor = NSColor.white
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = NSColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator

        scroll.documentView = textView
        textView.string = text
        Self.applyHighlighting(to: textView, ext: fileExtension)
        return scroll
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        if textView.string != text {
            let sel = textView.selectedRange()
            textView.string = text
            Self.applyHighlighting(to: textView, ext: fileExtension)
            if sel.location <= (text as NSString).length {
                textView.setSelectedRange(sel)
            }
        }
    }

    public static func applyHighlighting(to textView: NSTextView, ext: String) {
        guard let storage = textView.textStorage else { return }
        let fullStr = storage.string
        let fullRange = NSRange(location: 0, length: (fullStr as NSString).length)
        guard fullRange.length > 0 && fullRange.length < 350_000 else { return }

        let baseFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let baseColor = NSColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
        let keywordColor = NSColor(red: 0.78, green: 0.56, blue: 1.0, alpha: 1.0)
        let stringColor = NSColor(red: 0.55, green: 0.90, blue: 0.62, alpha: 1.0)
        let numberColor = NSColor(red: 1.0, green: 0.75, blue: 0.42, alpha: 1.0)
        let commentColor = NSColor(red: 0.52, green: 0.56, blue: 0.64, alpha: 1.0)
        let tagColor = NSColor(red: 0.42, green: 0.82, blue: 1.0, alpha: 1.0)

        storage.beginEditing()
        storage.setAttributes([.font: baseFont, .foregroundColor: baseColor], range: fullRange)

        func colorize(_ pattern: String, color: NSColor, options: NSRegularExpression.Options = []) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            for m in regex.matches(in: fullStr, range: fullRange) {
                storage.addAttribute(.foregroundColor, value: color, range: m.range)
            }
        }

        // Nombres
        colorize("\\b[0-9]+(\\.[0-9]+)?\\b", color: numberColor)

        // Mots-clés selon le langage
        let lower = ext.lowercased()
        if lower == "json" {
            colorize("\"([^\"\\\\]|\\\\.)*\"\\s*:", color: tagColor)
            colorize("\\b(true|false|null)\\b", color: keywordColor)
        } else if ["html", "xml", "svg", "php"].contains(lower) {
            colorize("</?[a-zA-Z0-9:_-]+|/?>", color: tagColor)
            colorize("\\b(function|return|if|else|elseif|foreach|for|while|class|public|private|protected|echo|require|include|use|namespace|try|catch|new|const|let|var|true|false|null)\\b", color: keywordColor)
        } else if ["htaccess", "conf", "ini", "nginx", "env", "yml", "yaml"].contains(lower) {
            colorize("^\\s*[A-Za-z0-9_.-]+(?=\\s|=|:)", color: tagColor, options: [.anchorsMatchLines])
            colorize("\\b(RewriteEngine|RewriteCond|RewriteRule|Header|Require|Options|ErrorDocument|Redirect|server|location|listen|root|index|proxy_pass|on|off|true|false)\\b", color: keywordColor)
        } else {
            colorize("\\b(func|function|def|class|struct|enum|import|from|export|return|if|else|elif|for|while|switch|case|break|continue|try|catch|throw|async|await|const|let|var|public|private|static|void|int|string|bool|true|false|nil|null|None|echo|fi|then|done|esac|SELECT|FROM|WHERE|INSERT|UPDATE|DELETE|CREATE|TABLE)\\b", color: keywordColor)
        }

        // Chaînes de caractères
        colorize("\"([^\"\\\\]|\\\\.)*\"", color: stringColor)
        colorize("'([^'\\\\]|\\\\.)*'", color: stringColor)

        // Commentaires (#, //, /* ... */, <!-- ... -->)
        colorize("(^|\\s)#[^\\n]*", color: commentColor)
        colorize("//[^\\n]*", color: commentColor)
        colorize("/\\*[\\s\\S]*?\\*/", color: commentColor)
        colorize("<!--[\\s\\S]*?-->", color: commentColor)

        storage.endEditing()
    }

    public class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SyntaxTextEditor

        init(_ parent: SyntaxTextEditor) {
            self.parent = parent
        }

        public func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let newStr = tv.string
            if parent.text != newStr {
                parent.text = newStr
            }
            SyntaxTextEditor.applyHighlighting(to: tv, ext: parent.fileExtension)
        }
    }
}

public final class CodeEditorState: ObservableObject {
    @Published public var content: String = ""
    @Published public var originalContent: String = ""
    @Published public var isLoading: Bool = true
    @Published public var isSaving: Bool = false
    @Published public var statusMessage: String = ""
    @Published public var isError: Bool = false

    public var isDirty: Bool { content != originalContent }
    public var lineCount: Int { max(1, content.components(separatedBy: .newlines).count) }

    public init() {}
}

public struct CodeEditorSheet: View {
    let remoteItem: FileItem
    @ObservedObject var remoteFS: RealRemoteFileSystem
    @ObservedObject var editorState: CodeEditorState
    let onClose: () -> Void

    private var fileExtension: String {
        let name = remoteItem.name
        if name.lowercased() == ".htaccess" { return "htaccess" }
        return (name as NSString).pathExtension.lowercased()
    }

    public init(remoteItem: FileItem, remoteFS: RealRemoteFileSystem, editorState: CodeEditorState, onClose: @escaping () -> Void) {
        self.remoteItem = remoteItem
        self.remoteFS = remoteFS
        self.editorState = editorState
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Barre supérieure de l'éditeur
            HStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(remoteItem.name)
                            .font(.headline)
                        if editorState.isDirty {
                            Text("● Modifié")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }
                        if !fileExtension.isEmpty {
                            Text(fileExtension.uppercased())
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.2))
                                .cornerRadius(4)
                        }
                    }
                    Text(remoteItem.path)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if !editorState.statusMessage.isEmpty {
                    Text(editorState.statusMessage)
                        .font(.caption)
                        .foregroundColor(editorState.isError ? .red : .green)
                }

                Button(action: saveFile) {
                    HStack(spacing: 5) {
                        if editorState.isSaving {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                        }
                        Text("Enregistrer")
                    }
                }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(editorState.isLoading || editorState.isSaving || !editorState.isDirty)

                Button("Fermer") {
                    onClose()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            if editorState.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Téléchargement de \(remoteItem.name)…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SyntaxTextEditor(text: $editorState.content, fileExtension: fileExtension)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack {
                Text("\(editorState.lineCount) lignes · \(editorState.content.count) caractères · UTF-8")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Text("⌘S pour enregistrer directement sur le serveur")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .frame(minWidth: 780, minHeight: 540)
        .onAppear {
            loadFile()
        }
    }

    private func loadFile() {
        editorState.isLoading = true
        editorState.statusMessage = ""
        editorState.isError = false
        Task {
            let res = await remoteFS.readRemoteTextFile(path: remoteItem.path)
            await MainActor.run {
                if let err = res.error {
                    editorState.isError = true
                    editorState.statusMessage = err
                } else {
                    editorState.content = res.content
                    editorState.originalContent = res.content
                }
                editorState.isLoading = false
            }
        }
    }

    private func saveFile() {
        editorState.isSaving = true
        editorState.statusMessage = "Enregistrement…"
        editorState.isError = false
        let textToSave = editorState.content
        Task {
            let res = await remoteFS.writeRemoteTextFile(path: remoteItem.path, content: textToSave)
            await MainActor.run {
                editorState.isSaving = false
                if res.success {
                    editorState.originalContent = textToSave
                    editorState.isError = false
                    editorState.statusMessage = "✅ Enregistré sur le serveur"
                } else {
                    editorState.isError = true
                    editorState.statusMessage = res.error ?? "Erreur d'enregistrement"
                }
            }
        }
    }
}
