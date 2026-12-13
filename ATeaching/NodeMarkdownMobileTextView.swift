#if os(iOS)
import SwiftUI
import UIKit

struct NodeMarkdownMobileTextView: UIViewRepresentable {
    let editor: NodeMarkdownTextKit2Editor
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator {
        Coordinator(editor: editor)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.backgroundColor = .clear
        view.textColor = .label
        view.textContainerInset = UIEdgeInsets(top: 8, left: 12, bottom: 12, right: 12)
        view.keyboardDismissMode = .interactive
        view.smartDashesType = .no
        view.smartQuotesType = .no
        let coordinator = context.coordinator
        view.delegate = coordinator
        editor.draftCommitController?.install(
            commit: { [weak view, weak coordinator] in
                guard let view, let coordinator, view.markedTextRange != nil else { return }
                view.unmarkText()
                if view.text != coordinator.lastText {
                    coordinator.textViewDidChange(view)
                }
            },
            focusRowEnd: { [weak view, weak coordinator] row in
                guard let view, let coordinator else { return }
                coordinator.navigate(to: row, in: view, moveToEnd: true)
            }
        )
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.editor = editor
        view.isEditable = isEnabled
        let pointSize = CGFloat(editor.documentStyle.platformDisplayStyle.style(forLevel: 7).fontSize)
        if view.font?.pointSize != pointSize {
            view.font = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        }

        if coordinator.syncToken != editor.externalTextSyncToken || view.text != editor.text {
            let caret = coordinator.caretAfterSync(from: view.selectedRange.location)
            coordinator.syncToken = editor.externalTextSyncToken
            coordinator.metadata = editor.rowMetadata
            coordinator.installTextSnapshot(editor.text)
            coordinator.updatingView = true
            view.text = editor.text
            view.selectedRange = NSRange(location: caret, length: 0)
            coordinator.updatingView = false
        } else if coordinator.metadata != editor.rowMetadata {
            coordinator.metadata = editor.rowMetadata
        }

        if coordinator.navigationToken != editor.navigationRequestToken {
            coordinator.navigationToken = editor.navigationRequestToken
            if let row = editor.activeRowIndex {
                coordinator.navigate(to: row, in: view)
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: NodeMarkdownTextKit2Editor
        var syncToken: Int?
        var navigationToken: Int?
        var metadata: [NodeMarkdownTextKitRowMetadata] = []
        var lastText = ""
        private var lineCount = 1
        var updatingView = false
        private var reportedRow: Int?
        private var pendingStructure: (text: String, metadata: [NodeMarkdownTextKitRowMetadata])?

        init(editor: NodeMarkdownTextKit2Editor) {
            self.editor = editor
        }

        func installTextSnapshot(_ text: String) {
            lastText = text
            lineCount = text.utf16.filter { $0 == 10 }.count + 1
            pendingStructure = nil
            reportedRow = nil
        }

        func caretAfterSync(from location: Int) -> Int {
            let fallback = min(location, editor.text.utf16.count)
            let previous = lastText as NSString
            guard location <= previous.length else { return fallback }
            let previousRow = rowIndex(in: previous, at: location)
            guard metadata.indices.contains(previousRow),
                  let nextRow = editor.rowMetadata.firstIndex(where: {
                      $0.nodeID == metadata[previousRow].nodeID
                  }) else { return fallback }
            let lines = editor.text.components(separatedBy: "\n")
            guard lines.indices.contains(nextRow) else { return fallback }
            let start = lines.prefix(nextRow).reduce(0) { $0 + $1.utf16.count + 1 }
            let column = previous.substring(to: location).components(separatedBy: "\n").last?.utf16.count ?? 0
            return start + min(column, lines[nextRow].utf16.count)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            editor.onInputSessionStateChange?(true)
            editor.onBeginEditing?()
            reportRow(in: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            reportedRow = nil
            editor.onActiveRowChange?(nil)
            editor.onInputSessionStateChange?(false)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            reportRow(in: textView)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText replacement: String
        ) -> Bool {
            pendingStructure = nil
            let source = lastText as NSString
            guard range.location <= source.length, range.length <= source.length - range.location else {
                return false
            }
            let removed = source.substring(with: range)
            guard removed.utf16.contains(10) || replacement.utf16.contains(10) else { return true }

            let firstRow = rowIndex(in: source, at: range.location)
            let lastRow = firstRow + removed.utf16.filter { $0 == 10 }.count
            var updated = metadata
            if updated.isEmpty, source.length == 0 {
                updated = [.fresh(level: 7)]
            }
            guard updated.indices.contains(firstRow), updated.indices.contains(lastRow) else { return false }
            // Keep classroom packages linked to their source when UIKit combines lines.
            if firstRow != lastRow && updated[firstRow...lastRow].contains(where: \.isProtectedH3) {
                return false
            }
            let prefix = source.substring(to: range.location)
            let atLineStart = prefix.isEmpty || prefix.utf16.last == 10
            let insertedRows = replacement.components(separatedBy: "\n")
            var newRows = insertedRows.map { line in
                let prefix = NodeMarkdownPlainTextCodec.detectPrefix(in: line)
                return NodeMarkdownTextKitRowMetadata.fresh(
                    level: prefix.isEmpty ? 7 : NodeMarkdownPrefixCodec.decode(prefix: prefix)
                )
            }
            let originalIndex = firstRow == lastRow && atLineStart ? newRows.count - 1 : 0
            newRows[originalIndex] = updated[firstRow]
            updated.replaceSubrange(firstRow...lastRow, with: newRows)
            pendingStructure = (source.replacingCharacters(in: range, with: replacement), updated)
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            let newText = textView.text ?? ""
            let newLineCount = newText.utf16.filter { $0 == 10 }.count + 1
            if let pendingStructure, pendingStructure.text == newText {
                metadata = pendingStructure.metadata
            } else if pendingStructure != nil || newLineCount != lineCount {
                // A system edit without a matching range cannot safely move row identities.
                updatingView = true
                let caret = min(textView.selectedRange.location, lastText.utf16.count)
                textView.text = lastText
                textView.selectedRange = NSRange(location: caret, length: 0)
                updatingView = false
                pendingStructure = nil
                return
            }
            pendingStructure = nil
            lastText = newText
            lineCount = newLineCount
            reportRow(in: textView)
            editor.onTextChangeWithRowMetadata?(newText, metadata)
        }

        func navigate(to row: Int, in view: UITextView, moveToEnd: Bool = false) {
            let lines = lastText.components(separatedBy: "\n")
            guard lines.indices.contains(row) else { return }
            let start = lines.prefix(row).reduce(0) { $0 + $1.utf16.count + 1 }
            let lineLength = lines[row].utf16.count
            let offset = moveToEnd
                ? lineLength
                : min(max(0, editor.activeMatchLocationInRow ?? 0), lineLength)
            let matchLength = editor.activeMatchLocationInRow.map { _ in
                min(editor.searchQuery.text.utf16.count, lineLength - offset)
            } ?? 0
            let range = NSRange(location: start + offset, length: matchLength)
            updatingView = true
            view.scrollRangeToVisible(range)
            if view.markedTextRange == nil {
                view.selectedRange = range
            }
            updatingView = false
            reportRow(in: view)
        }

        private func reportRow(in view: UITextView) {
            guard !updatingView, view.isFirstResponder else { return }
            let source = (view.text ?? "") as NSString
            let position = min(view.selectedRange.location, source.length)
            let row = rowIndex(in: source, at: position)
            guard row != reportedRow else { return }
            reportedRow = row
            editor.onActiveRowChange?(row)
        }

        private func rowIndex(in text: NSString, at location: Int) -> Int {
            text.substring(to: location).utf16.filter { $0 == 10 }.count
        }
    }
}
#endif
