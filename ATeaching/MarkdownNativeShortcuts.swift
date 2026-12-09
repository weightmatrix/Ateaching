import Foundation
import JavaScriptCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
enum MarkdownNativeShortcuts {
    enum Command {
        case plainBody
        case continueNumber
    }

    private struct Entry {
        let prefix: String
        let level: String
        let text: String
    }

    private static let marker = try! NSRegularExpression(
        pattern: #"^([ \t]*)(#{1,6}|[-+*]|\d{1,9}[.)])(?:[ \t]+|$)"#
    )
    private static let ordered = try! NSRegularExpression(pattern: #"^([ \t]*)(\d{1,9})([.)])[ \t]*$"#)
    private static let engine: JSValue? = {
        guard let url = markdownWebAssetURL(fileName: "markdown-content.js"),
              let script = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.evaluateScript("var window = {};")
        context.evaluateScript(script)
        return context.objectForKeyedSubscript("window")?
            .objectForKeyedSubscript("markdownContent")?.objectForKeyedSubscript("nextNumberedPrefix")
    }()

    static func key(_ command: Command) -> String {
        switch command {
        case .plainBody:
            UserDefaults.standard.string(forKey: MarkdownShortcutDefaults.plainBody) ?? "r"
        case .continueNumber:
            UserDefaults.standard.string(forKey: MarkdownShortcutDefaults.continueNumber) ?? "t"
        }
    }

    #if os(macOS)
    static func handle(_ event: NSEvent, in view: NSTextView) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command, view.isEditable, !view.hasMarkedText(),
              let input = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let command: Command
        if input == key(.plainBody) { command = .plainBody }
        else if input == key(.continueNumber) { command = .continueNumber }
        else { return false }
        if let edit = change(command, source: view.string, selection: view.selectedRange()),
           view.shouldChangeText(in: edit.range, replacementString: edit.text) {
            view.textStorage?.replaceCharacters(in: edit.range, with: edit.text)
            view.didChangeText()
            view.setSelectedRange(NSRange(location: NSMaxRange(edit.range) + edit.text.utf16.count - edit.range.length, length: 0))
        }
        return true
    }
    #endif

    static func change(_ command: Command, source: String, selection: NSRange) -> (range: NSRange, text: String)? {
        let text = source as NSString
        guard selection.location <= text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let literals = NormalMarkdownSyntax.parse(source).units.filter { $0.kind == .code }.map(\.range)
        guard !literals.contains(where: { NSLocationInRange(line.location, $0) }) else { return nil }
        let current = entry(text.substring(with: line).trimmingCharacters(in: .newlines))
        if command == .plainBody {
            guard !current.prefix.isEmpty else { return nil }
            return (NSRange(location: line.location, length: current.prefix.utf16.count), "")
        }
        let start = line.location + current.prefix.utf16.count
        var offset = line.location
        while offset > 0 {
            let previous = text.lineRange(for: NSRange(location: offset - 1, length: 0))
            guard previous.location < offset else { break }
            offset = previous.location
            let raw = text.substring(with: previous).trimmingCharacters(in: .newlines)
            if raw.trimmingCharacters(in: .whitespaces).isEmpty ||
                literals.contains(where: { NSLocationInRange(previous.location, $0) }) { continue }
            let prior = entry(raw)
            guard prior.level == current.level else { continue }
            if let next = ordinal(prior.text.trimmingCharacters(in: .whitespaces)) {
                let oldLength = ordinal(current.text)?.length ?? 0
                return (NSRange(location: start, length: oldLength), next.text)
            }
            let prefix = prior.prefix as NSString
            guard let match = ordered.firstMatch(in: prior.prefix, range: NSRange(location: 0, length: prefix.length)),
                  let number = Int(prefix.substring(with: match.range(at: 2))), number < 999999999 else { return nil }
            let next = prefix.substring(with: match.range(at: 1)) + String(number + 1)
                + prefix.substring(with: match.range(at: 3)) + " "
            return (NSRange(location: line.location, length: current.prefix.utf16.count), next)
        }
        return nil
    }

    private static func entry(_ raw: String) -> Entry {
        let text = raw as NSString
        guard let match = marker.firstMatch(in: raw, range: NSRange(location: 0, length: text.length)) else {
            return Entry(prefix: "", level: "body", text: raw)
        }
        let symbol = text.substring(with: match.range(at: 2))
        let level = symbol.hasPrefix("#") ? symbol : "list:\(match.range(at: 1).length)"
        return Entry(prefix: text.substring(with: match.range), level: level,
                     text: text.substring(from: NSMaxRange(match.range)))
    }

    private static func ordinal(_ text: String) -> (length: Int, text: String)? {
        guard let value = engine?.call(withArguments: [text]), !value.isNull, !value.isUndefined,
              let next = value.objectForKeyedSubscript("next")?.toString(),
              let length = value.objectForKeyedSubscript("length")?.toNumber()?.intValue else { return nil }
        return (length, next)
    }
}
