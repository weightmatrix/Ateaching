// PIPELINE MARKER: NodeMarkdown TextKit2 new pipeline.
import SwiftUI

#if os(macOS)
import AppKit

extension NodeMarkdownTextKit2TextView {
    static let inlineHighlightBackgroundColorKey = NSAttributedString.Key("NodeMarkdownHighlightBackgroundColor")

    static func inlineHighlightColor() -> NSColor {
        NSColor(
            red: 240.0 / 255.0,
            green: 200.0 / 255.0,
            blue: 71.0 / 255.0,
            alpha: 0.46
        )
    }

    static func applyInlineMarkdownStyles(
        to storage: NSMutableAttributedString,
        source: NSString,
        contentRange: NSRange,
        baseFont: NSFont,
        textColor: NSColor,
        protectedRanges initialProtectedRanges: [NSRange] = [],
        hideHTMLDelimiters: Bool = false
    ) {
        var protectedRanges = initialProtectedRanges

        func applyDelimiterStyle(fullRange: NSRange, innerRange: NSRange) {
            if hideHTMLDelimiters {
                hideDelimiterText(to: storage, fullRange: fullRange, innerRange: innerRange)
            } else {
                applyDelimiterFade(to: storage, fullRange: fullRange, innerRange: innerRange, textColor: textColor)
            }
        }

        func applyCodeStyle(fullRange: NSRange, innerRange: NSRange) {
            guard !overlapsAny(fullRange, protectedRanges) else { return }
            applyDelimiterStyle(fullRange: fullRange, innerRange: innerRange)
            storage.addAttributes(
                [
                    .font: NSFont.monospacedSystemFont(ofSize: max(11, baseFont.pointSize * 0.95), weight: .regular),
                    .backgroundColor: NSColor.textColor.withAlphaComponent(0.08)
                ],
                range: innerRange
            )
            protectedRanges.append(fullRange)
        }

        applyInlinePattern(#"`([^`\n]+)`"#, source: source, contentRange: contentRange) { fullRange, innerRange in
            applyCodeStyle(fullRange: fullRange, innerRange: innerRange)
        }

        let nativeHTMLProtectedRanges = protectedRanges
        applyInlinePattern(#"(?i)<code(?:\s+[^<>]*)?>([^\n]*?)</code\s*>"#, source: source, contentRange: contentRange) { fullRange, _ in
            protectedRanges.append(fullRange)
        }

        func applyFontTraitStyle(
            fullRange: NSRange,
            innerRange: NSRange,
            trait: NSFontTraitMask
        ) {
            guard !overlapsAny(fullRange, protectedRanges) else { return }
            applyDelimiterStyle(fullRange: fullRange, innerRange: innerRange)
            storage.addAttribute(
                .font,
                value: NSFontManager.shared.convert(baseFont, toHaveTrait: trait),
                range: innerRange
            )
        }

        applyInlinePattern(#"\*\*([^*\n]+)\*\*|__([^_\n]+)__"#, source: source, contentRange: contentRange) { fullRange, innerRange in
            applyFontTraitStyle(fullRange: fullRange, innerRange: innerRange, trait: .boldFontMask)
        }

        applyInlinePattern(#"(?<!\*)\*([^*\n]+)\*(?!\*)|(?<!_)_([^_\n]+)_(?!_)"#, source: source, contentRange: contentRange) { fullRange, innerRange in
            applyFontTraitStyle(fullRange: fullRange, innerRange: innerRange, trait: .italicFontMask)
        }

        func applyStrikethroughStyle(fullRange: NSRange, innerRange: NSRange) {
            guard !overlapsAny(fullRange, protectedRanges) else { return }
            applyDelimiterStyle(fullRange: fullRange, innerRange: innerRange)
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: innerRange)
        }

        applyInlinePattern(#"~~([^~\n]+)~~"#, source: source, contentRange: contentRange) { fullRange, innerRange in
            applyStrikethroughStyle(fullRange: fullRange, innerRange: innerRange)
        }

        applyInlinePattern(#"==([^\n]+?)=="#, source: source, contentRange: contentRange) { fullRange, innerRange in
            applyDelimiterStyle(fullRange: fullRange, innerRange: innerRange)
            let color = inlineHighlightColor()
            storage.addAttributes(
                [
                    .backgroundColor: color,
                    inlineHighlightBackgroundColorKey: color
                ],
                range: innerRange
            )
        }

        applyInlinePattern(#"\[([^\]\n]+)\]\(([^\)\n]+)\)"#, source: source, contentRange: contentRange) { fullRange, innerRange in
            guard !overlapsAny(fullRange, protectedRanges) else { return }
            applyDelimiterStyle(fullRange: fullRange, innerRange: innerRange)
            storage.addAttributes(
                [
                    .foregroundColor: NSColor.systemBlue,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: NSColor.systemBlue
                ],
                range: innerRange
            )
        }
        applyNativeHTMLStyles(
            to: storage, source: source, contentRange: contentRange, baseFont: baseFont,
            textColor: textColor, protectedRanges: nativeHTMLProtectedRanges,
            rendered: hideHTMLDelimiters, usesSourceTokenProjection: true
        )
    }

    private static let inlineHTMLTag = try! NSRegularExpression(
        pattern: #"<(/?)([a-z][a-z0-9]*)(?=[\s/>])((?:"[^"]*"|'[^']*'|[^"'<>])*)>"#,
        options: [.caseInsensitive]
    )
    private static let inlineHTMLHref = try! NSRegularExpression(
        pattern: #"(?:^|\s)href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )
    private static let inlineHTMLStyle = try! NSRegularExpression(
        pattern: #"(?i)(?:^|\s)(style|color)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
    )
    private static let inlineHTMLTags: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "big", "cite", "code", "data", "del", "dfn",
        "em", "font", "i", "ins", "kbd", "mark", "q", "rp", "rt", "ruby", "s", "samp",
        "small", "span", "stong", "strike", "strong", "sub", "sup", "time", "tt", "u", "var"
    ]

    static func applyNativeHTMLStyles(
        to storage: NSMutableAttributedString,
        source: NSString,
        contentRange: NSRange,
        baseFont: NSFont,
        textColor: NSColor,
        protectedRanges: [NSRange],
        rendered: Bool,
        usesSourceTokenProjection: Bool
    ) {
        guard source.range(of: "<", options: [], range: contentRange).location != NSNotFound else { return }
        var openTags: [(name: String, tag: NSRange, attributes: NSRange)] = []
        for match in inlineHTMLTag.matches(in: source as String, range: contentRange) {
            let range = match.range
            if overlapsAny(range, protectedRanges) { continue }
            let name = source.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length > 0
            if openTags.last?.name == "code", name != "code" { continue }
            if name == "br", !closing {
                if rendered && usesSourceTokenProjection {
                    let first = NSRange(location: range.location, length: 1)
                    storage.replaceCharacters(in: first, with: "\u{2028}")
                    storage.addAttribute(nodeMarkdownTextKit2AttachmentSourceTokenKey, value: "<", range: first)
                    hideInlineTokenText(in: storage, range: NSRange(location: range.location + 1, length: range.length - 1))
                } else if !rendered {
                    storage.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(0.36), range: range)
                }
                continue
            }
            guard inlineHTMLTags.contains(name) else { continue }
            if !closing {
                openTags.append((name, range, match.range(at: 3)))
                continue
            }
            guard let index = openTags.lastIndex(where: { $0.name == name }) else { continue }
            let opening = openTags[index]
            openTags.removeSubrange(index...)
            let inner = NSRange(location: NSMaxRange(opening.tag), length: range.location - NSMaxRange(opening.tag))
            for delimiter in [opening.tag, range] {
                if rendered {
                    hideInlineTokenText(in: storage, range: delimiter)
                } else {
                    storage.addAttribute(.foregroundColor, value: textColor.withAlphaComponent(0.36), range: delimiter)
                }
            }
            guard inner.length > 0, name == "mark" || !overlapsAny(inner, protectedRanges) else { continue }
            let trait: NSFontTraitMask
            switch name {
            case "b", "strong", "stong": trait = .boldFontMask
            case "em", "i", "cite", "var", "dfn": trait = .italicFontMask
            default: trait = []
            }
            if !trait.isEmpty {
                var runs: [(NSRange, NSFont)] = []
                storage.enumerateAttribute(.font, in: inner) { value, run, _ in
                    runs.append((run, value as? NSFont ?? baseFont))
                }
                for (run, font) in runs {
                    storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: run)
                }
            }
            switch name {
            case "a":
                guard let href = inlineHTMLHref.firstMatch(in: source as String, range: opening.attributes),
                      let address = firstCapturedRange(in: href),
                      let url = URL(string: source.substring(with: address).replacingOccurrences(of: "&amp;", with: "&")),
                      let scheme = url.scheme?.lowercased(), ["https", "http", "mailto", "tel"].contains(scheme) else { break }
                storage.addAttributes([.link: url, .foregroundColor: NSColor.systemBlue,
                                       .underlineStyle: NSUnderlineStyle.single.rawValue], range: inner)
            case "u", "ins", "abbr":
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: inner)
            case "s", "del", "strike":
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: inner)
            case "mark":
                storage.addAttributes([.backgroundColor: inlineHighlightColor(),
                                       inlineHighlightBackgroundColorKey: inlineHighlightColor()], range: inner)
            case "code", "kbd", "samp", "tt":
                storage.addAttributes(
                    [.font: NSFont.monospacedSystemFont(ofSize: max(11, baseFont.pointSize * 0.95), weight: .regular),
                     .backgroundColor: NSColor.textColor.withAlphaComponent(0.08)],
                    range: inner
                )
            case "sub", "sup", "small", "big", "rt":
                let bigger = name == "big"
                let size = bigger ? baseFont.pointSize * 1.18 : baseFont.pointSize * 0.78
                storage.addAttribute(.font, value: NSFontManager.shared.convert(baseFont, toSize: size), range: inner)
                if name == "sub" || name == "sup" {
                    storage.addAttribute(.baselineOffset, value: baseFont.pointSize * (name == "sub" ? -0.2 : 0.32), range: inner)
                }
            default:
                break
            }
            applyNativeHTMLProperties(
                to: storage, source: source, attributes: opening.attributes, content: inner
            )
        }
    }

    private static func applyNativeHTMLProperties(
        to storage: NSMutableAttributedString,
        source: NSString,
        attributes: NSRange,
        content: NSRange
    ) {
        for match in inlineHTMLStyle.matches(in: source as String, range: attributes) {
            guard let valueRange = (2...4).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { continue }
            let value = source.substring(with: valueRange)
            let attribute = source.substring(with: match.range(at: 1)).lowercased()
            let declarations = attribute == "color" ? ["color:" + value] : value.components(separatedBy: ";")
            for declaration in declarations {
                let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                guard parts.count == 2 else { continue }
                switch parts[0] {
                case "color", "background-color":
                    if let color = inlineHTMLColor(parts[1]) {
                        storage.addAttribute(parts[0] == "color" ? .foregroundColor : .backgroundColor, value: color, range: content)
                    }
                case "text-decoration", "text-decoration-line":
                    if parts[1].contains("underline") {
                        storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: content)
                    }
                    if parts[1].contains("line-through") {
                        storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: content)
                    }
                default:
                    break
                }
            }
        }
    }

    private static func inlineHTMLColor(_ value: String) -> NSColor? {
        if value.hasPrefix("#") {
            let text = value.dropFirst()
            let hex = text.count == 3 ? text.map { String(repeating: $0, count: 2) }.joined() : String(text)
            if hex.count == 6, let rgb = UInt32(hex, radix: 16) { return NSColor(markdownHexColor(rgb)) }
        }
        let named: [String: NSColor] = [
            "black": .black, "white": .white, "red": .red, "blue": .blue,
            "green": NSColor(srgbRed: 0, green: 128.0 / 255, blue: 0, alpha: 1),
            "yellow": .yellow, "orange": .orange, "purple": .purple, "gray": .gray, "grey": .gray,
            "transparent": .clear
        ]
        return named[value]
    }

    static func applyInlinePattern(
        _ pattern: String,
        source: NSString,
        contentRange: NSRange,
        block: (NSRange, NSRange) -> Void
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return }
        let matches = regex.matches(in: source as String, options: [], range: contentRange)
        for match in matches {
            let fullRange = match.range
            guard fullRange.location != NSNotFound,
                  fullRange.length > 0,
                  NSIntersectionRange(fullRange, contentRange).length == fullRange.length,
                  let innerRange = firstCapturedRange(in: match) else { continue }
            block(fullRange, innerRange)
        }
    }

    static func applyDelimiterFade(
        to storage: NSMutableAttributedString,
        fullRange: NSRange,
        innerRange: NSRange,
        textColor: NSColor
    ) {
        let fadedColor = textColor.withAlphaComponent(0.36)
        let leadingLength = max(0, innerRange.location - fullRange.location)
        if leadingLength > 0 {
            storage.addAttribute(
                .foregroundColor,
                value: fadedColor,
                range: NSRange(location: fullRange.location, length: leadingLength)
            )
        }

        let trailingStart = innerRange.location + innerRange.length
        let trailingEnd = fullRange.location + fullRange.length
        let trailingLength = max(0, trailingEnd - trailingStart)
        if trailingLength > 0 {
            storage.addAttribute(
                .foregroundColor,
                value: fadedColor,
                range: NSRange(location: trailingStart, length: trailingLength)
            )
        }
    }

    static func hideDelimiterText(
        to storage: NSMutableAttributedString,
        fullRange: NSRange,
        innerRange: NSRange
    ) {
        let leadingLength = max(0, innerRange.location - fullRange.location)
        if leadingLength > 0 {
            hideInlineTokenText(
                in: storage,
                range: NSRange(location: fullRange.location, length: leadingLength)
            )
        }

        let trailingStart = innerRange.location + innerRange.length
        let trailingEnd = fullRange.location + fullRange.length
        let trailingLength = max(0, trailingEnd - trailingStart)
        if trailingLength > 0 {
            hideInlineTokenText(
                in: storage,
                range: NSRange(location: trailingStart, length: trailingLength)
            )
        }
    }

    private static func hideInlineTokenText(in storage: NSMutableAttributedString, range: NSRange) {
        guard range.length > 0 else { return }
        storage.addAttributes(
            [
                .foregroundColor: NSColor.clear,
                .font: NSFont.monospacedSystemFont(ofSize: 0.1, weight: .regular),
                .kern: -2.0,
                .ligature: 0
            ],
            range: range
        )
    }

    static func overlapsAny(_ range: NSRange, _ protectedRanges: [NSRange]) -> Bool {
        protectedRanges.contains { NSIntersectionRange($0, range).length > 0 }
    }

    private static func firstCapturedRange(in match: NSTextCheckingResult) -> NSRange? {
        guard match.numberOfRanges > 1 else { return nil }
        for index in 1..<match.numberOfRanges {
            let range = match.range(at: index)
            if range.location != NSNotFound, range.length > 0 {
                return range
            }
        }
        return nil
    }
}
#endif
