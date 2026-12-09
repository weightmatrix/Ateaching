/*
AppKit editor routing adapted from tw93/MiaoYan V4.10.0, Views/EditTextView.swift
and Shell/ShellEditor.swift. Paragraph context adapted from Helpers/CustomTextStorage.swift.

MIT License

Copyright (c) 2022 Tw93

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
#if os(macOS)
import AppKit
import SwiftUI

/// The host owns the file and save state. The native editor owns the live buffer.
struct MiaoYanNativeMarkdownEditor: NSViewRepresentable {
    @Binding var source: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let style: MarkdownDocumentStyle
    let commitBridge: MarkdownTextKit2CommitBridge
    @Environment(\.teachingMarkdownImagePolicy) private var imageInsertionPolicy

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        let editor = MiaoYanNativeEditTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.layoutManager?.allowsNonContiguousLayout =
            !UserDefaults.standard.bool(forKey: "Markdown.miaoyanContiguousLayout")
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.smartInsertDeleteEnabled = true
        editor.usesFindBar = true
        scrollView.documentView = editor
        scrollView.contentView.postsBoundsChangedNotifications = true

        let coordinator = context.coordinator
        coordinator.editor = editor
        editor.interactionTrace = commitBridge.interactionTrace
        editor.delegate = coordinator
        editor.textStorage?.delegate = coordinator
        coordinator.replaceSourceIfNeeded()
        commitBridge.commitHandler = { [weak coordinator] in coordinator?.publish() }
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.clipBoundsChanged),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        TeachingDebugLogStore.append("backend=MiaoYan-AppKit TextKit1=\(editor.layoutManager != nil) nonContiguous=\(editor.layoutManager?.allowsNonContiguousLayout == true)",
                                     category: "Markdown.Pipeline", force: true)
        return scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let styleChanged = coordinator.parent.style != style
        coordinator.parent = self
        coordinator.replaceSourceIfNeeded()
        if styleChanged { coordinator.invalidateStyles() }
        guard let offset = targetUTF16Offset, coordinator.lastTarget != offset,
              let editor = coordinator.editor else {
            if targetUTF16Offset == nil { coordinator.lastTarget = nil }
            return
        }
        coordinator.lastTarget = offset
        let range = NSRange(location: min(max(0, offset), editor.textStorage?.length ?? 0), length: 0)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        coordinator.parent.commitBridge.commitPendingText()
        coordinator.parent.commitBridge.commitHandler = nil
        NotificationCenter.default.removeObserver(coordinator)
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let policy = parent.imageInsertionPolicy, let replacementString,
                  NodeMarkdownImageResourceManager.containsImageInsertion(replacementString) else { return true }
            return policy.allows(in: textView.string, replacing: range, with: replacementString)
        }

        var parent: MiaoYanNativeMarkdownEditor
        weak var editor: MiaoYanNativeEditTextView?
        var lastTarget: Int?
        private var lastSource: MarkdownEditorSource?
        private var installingSource = false
        private var restyling = false
        private var viewportWork: DispatchWorkItem?
        private var styledViewport: NSRange?
        private var lastViewportY: CGFloat?
        private let appliesStyles = !UserDefaults.standard.bool(forKey: "Markdown.miaoyanUnstyled")

        init(_ parent: MiaoYanNativeMarkdownEditor) { self.parent = parent }

        func replaceSourceIfNeeded() {
            guard let editor, lastSource != parent.source else { return }
            installingSource = true
            lastSource = parent.source
            if appliesStyles {
                editor.font = markdownResolvedFont(name: parent.style.body.fontName, size: parent.style.body.fontSize)
                editor.textColor = NSColor(parent.style.body.renderedColor)
            }
            editor.string = parent.source.text
            installingSource = false
            invalidateStyles()
            parent.commitBridge.interactionTrace?.editorReady(length: editor.textStorage?.length ?? 0, viewportStyling: appliesStyles)
        }

        func publish() {
            guard let buffer = editor?.textStorage?.mutableString.copy() as? NSString else { return }
            var updated = parent.source
            updated.text = buffer as String
            lastSource = updated
            parent.source = updated
        }

        func textDidChange(_ notification: Notification) {
            guard !installingSource, let editor, !editor.hasMarkedText() else { return }
            updateTypingStyle()
            parent.commitBridge.markDirty()
            if parent.commitBridge.isOutlineVisible || ScreenCastContentHub.shared.isRequested(.markdown) {
                parent.commitBridge.commitPendingText()
            }
        }

        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range editedRange: NSRange, changeInLength delta: Int) {
            guard appliesStyles, !installingSource, !restyling, mask.contains(.editedCharacters),
                  editor?.hasMarkedText() != true, editedRange.length <= 8_192 else { return }
            let paragraph = storage.mutableString.paragraphRange(for: editedRange)
            styleParagraphs(in: expandedSyntaxContextRange(for: paragraph, in: storage), storage: storage)
            styledViewport = nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            updateTypingStyle()
        }

        func invalidateStyles() {
            styledViewport = nil
            updateTypingStyle()
            viewportChanged()
        }

        private func updateTypingStyle() {
            guard appliesStyles, !installingSource, !restyling, let editor, !editor.hasMarkedText(),
                  let source = editor.textStorage?.mutableString else { return }
            let location = min(editor.selectedRange().location, source.length)
            let paragraph = source.paragraphRange(for: NSRange(location: location, length: 0))
            let prefix = NSRange(location: paragraph.location, length: min(paragraph.length, 512))
            editor.typingAttributes = attributes(for: source.substring(with: prefix))
        }

        private func attributes(for line: String) -> [NSAttributedString.Key: Any] {
            let level = parseHeadingLevelForStyling(in: line)
            let role = level.map { parent.style.headingStyle(level: $0) }
                ?? (parseCommentLine(line) == nil ? parent.style.body : parent.style.comment)
            let font = markdownResolvedFont(name: role.fontName, size: role.fontSize)
            let indent = markdownHeadingIndent(in: line, enabled: parent.style.progressivelyIndentHeadings,
                                               step: parent.style.progressiveIndentStep)
            let paragraph = markdownHangingParagraphStyle(for: line, font: font, baseIndent: indent)
                ?? NSParagraphStyle.default
            return [.font: font, .foregroundColor: NSColor(role.renderedColor), .paragraphStyle: paragraph]
        }

        @objc func clipBoundsChanged(_ notification: Notification) {
            if let y = (notification.object as? NSClipView)?.bounds.minY {
                if let lastViewportY { parent.commitBridge.interactionTrace?.viewportMoved(distance: y - lastViewportY) }
                lastViewportY = y
            }
            viewportChanged()
        }

        func viewportChanged() {
            guard appliesStyles else { return }
            viewportWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.styleVisibleParagraphs() }
            viewportWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
        }

        private func styleVisibleParagraphs() {
            guard let editor, !editor.hasMarkedText(), let storage = editor.textStorage,
                  storage.length > 0, let manager = editor.layoutManager, let container = editor.textContainer else { return }
            var visible = editor.visibleRect
            visible.origin.x -= editor.textContainerOrigin.x
            visible.origin.y -= editor.textContainerOrigin.y
            let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
            let text = NSIntersectionRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil),
                                           NSRange(location: 0, length: storage.length))
            guard text.length > 0 else { return }
            let paragraphs = storage.mutableString.paragraphRange(for: text)
            guard styledViewport != paragraphs else { return }
            styledViewport = paragraphs
            styleParagraphs(in: paragraphs, storage: storage)
        }

        private func styleParagraphs(in range: NSRange, storage: NSTextStorage) {
            guard range.length > 0, range.length <= 16_384 else { return }
            restyling = true
            storage.beginEditing()
            defer { storage.endEditing(); restyling = false }
            var cursor = range.location
            while cursor < NSMaxRange(range) {
                let paragraph = storage.mutableString.paragraphRange(for: NSRange(location: cursor, length: 0))
                guard paragraph.length > 0 else { break }
                let line = storage.mutableString.substring(with: paragraph)
                storage.addAttributes(attributes(for: line), range: paragraph)
                cursor = NSMaxRange(paragraph)
            }
        }

    @MainActor private func expandedSyntaxContextRange(for range: NSRange, in textStorage: NSTextStorage) -> NSRange {
        guard textStorage.length > 0 else { return NSRange(location: 0, length: 0) }

        var lowerBound = range.location
        var upperBound = range.upperBound
        let maxParagraphExpansion = 8

        if lowerBound > 0 {
            for _ in 0..<maxParagraphExpansion {
                guard lowerBound > 0 else { break }
                let previousParagraph = textStorage.mutableString.paragraphRange(for: NSRange(location: lowerBound - 1, length: 0))
                let paragraphText = textStorage.mutableString.substring(with: previousParagraph)
                if isSyntaxBoundaryParagraph(paragraphText) {
                    break
                }
                lowerBound = previousParagraph.location
            }
        }

        if upperBound < textStorage.length {
            for _ in 0..<maxParagraphExpansion {
                guard upperBound < textStorage.length else { break }
                let nextParagraph = textStorage.mutableString.paragraphRange(for: NSRange(location: upperBound, length: 0))
                let paragraphText = textStorage.mutableString.substring(with: nextParagraph)
                if isSyntaxBoundaryParagraph(paragraphText) {
                    break
                }
                upperBound = nextParagraph.upperBound
            }
        }

        return NSRange(location: lowerBound, length: max(0, upperBound - lowerBound))
    }

    private func isSyntaxBoundaryParagraph(_ paragraph: String) -> Bool {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("```")
    }
    }
}

/// Native key dispatch from the MiaoYan editor, with the host's no-disk list rule.
final class MiaoYanNativeEditTextView: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        MarkdownNativeShortcuts.handle(event, in: self) || super.performKeyEquivalent(with: event)
    }

    var interactionTrace: MarkdownInteractionTrace?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        interactionTrace?.didDraw()
    }

    override func keyDown(with event: NSEvent) {
        let start = MarkdownInteractionTrace.now
        let kind: String?
        switch event.keyCode {
        case 36, 76: kind = "return"
        case 51, 117: kind = "delete"
        case 123...126: kind = nil
        default: kind = event.modifierFlags.contains(.command) ? nil : "input"
        }
        let id = kind.flatMap { interactionTrace?.input(kind: $0, eventTime: event.timestamp, startedAt: start) }
        defer {
            if let id { interactionTrace?.inputHandled(id: id, since: start, marked: hasMarkedText()) }
        }
        if (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() {
            breakUndoCoalescing()
            if !event.modifierFlags.contains(.shift), continueMarkdownLine() { return }
            insertNewline(nil)
            return
        }
        if event.keyCode == 51, event.modifierFlags.contains(.option), !hasMarkedText() {
            deleteWordBackward(nil)
            return
        }
        super.keyDown(with: event)
    }

    private func continueMarkdownLine() -> Bool {
        guard let source = textStorage?.mutableString, selectedRange().length == 0 else { return false }
        let caret = selectedRange().location
        guard caret <= source.length else { return false }
        var start = 0
        var end = 0
        source.getParagraphStart(&start, end: nil, contentsEnd: &end,
                                 for: NSRange(location: caret, length: 0))
        guard caret == end, end > start, end - start <= 8_192 else { return false }
        let text = source.substring(with: NSRange(location: start, length: end - start)) as NSString
        if let edit = MiaoYanListContinuation.lineEdit(in: text,
            line: NSRange(location: 0, length: text.length), caret: text.length, lineBreak: "\n") {
            insertText(edit.replacement, replacementRange: NSRange(location: start + edit.range.location, length: edit.range.length))
            setSelectedRange(NSRange(location: start + edit.caret, length: 0))
            return true
        }
        let line = text as String
        guard line.hasPrefix("\t") || line.hasPrefix("  "), let first = line.first else { return false }
        let indent = line.prefix { $0 == first }
        insertText("\n" + String(indent), replacementRange: NSRange(location: caret, length: 0))
        return true
    }
}
#endif
