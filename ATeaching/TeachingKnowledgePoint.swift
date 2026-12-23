import Foundation

// MARK: - 12 级教案 0–4 级知识点源码协议与子树解析器

nonisolated enum TeachingKnowledgePointProtocol {
    static let levelRange = 0...4

    /// 行尾标准 HTML 注释：` <!-- kp:<UUIDv4>:L<0..4> -->`
    static let trailingPattern = try! NSRegularExpression(
        pattern: #"[ \t]*<!--\s*kp:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}):L([0-4])\s*-->[ \t]*$"#
    )

    static let inlinePattern = try! NSRegularExpression(
        pattern: #"[ \t]*<!--\s*kp:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}):L([0-4])\s*-->"#
    )

    static let ateachingH3Pattern = try! NSRegularExpression(
        pattern: #"^[ \t]*<!--[\t ]*ateaching-h3:[\t ]*([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})(?:[\t ]+[^\r\n]*)?-->[ \t]*$"#
    )

    struct Tag: Hashable, Sendable {
        let uuid: String
        let level: Int
        let range: NSRange
    }

    static func parseTag(in line: String) -> Tag? {
        let ns = line as NSString
        guard let match = trailingPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              let level = Int(ns.substring(with: match.range(at: 2))),
              levelRange.contains(level) else {
            return nil
        }
        return Tag(
            uuid: ns.substring(with: match.range(at: 1)).uppercased(),
            level: level,
            range: match.range
        )
    }

    static func strippingTag(from line: String) -> String {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard inlinePattern.firstMatch(in: line, range: range) != nil else { return line }
        return inlinePattern.stringByReplacingMatches(in: line, range: range, withTemplate: "")
            .replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
    }

    static func settingLevel(
        _ level: Int,
        in line: String,
        toggle: Bool = true,
        uuidGenerator: () -> String = { UUID().uuidString.uppercased() }
    ) -> String {
        guard levelRange.contains(level) else { return line }
        if let existing = parseTag(in: line) {
            let base = (line as NSString).substring(to: existing.range.location)
            if toggle && existing.level == level {
                return base
            }
            return "\(base) <!-- kp:\(existing.uuid):L\(level) -->"
        }
        let cleaned = strippingTag(from: line)
        let uuid = uuidGenerator().uppercased()
        return "\(cleaned) <!-- kp:\(uuid):L\(level) -->"
    }

    static func removingTag(from line: String) -> String {
        strippingTag(from: line)
    }

    static func lineDepth(of line: String) -> Int? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->") { return nil }
        var hashes = 0
        for ch in line {
            if ch == "#" { hashes += 1 } else { break }
        }
        if (1...6).contains(hashes) {
            let idx = line.index(line.startIndex, offsetBy: hashes)
            if idx == line.endIndex || line[idx] == " " || line[idx] == "\t" {
                return hashes
            }
        }
        let ns = line as NSString
        if let listMatch = listPrefixPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
            let indent = ns.substring(with: listMatch.range(at: 1))
            var columns = 0
            for ch in indent {
                columns += ch == "\t" ? (4 - columns % 4) : 1
            }
            return min(11, 7 + columns / 2)
        }
        if trimmed.hasPrefix(">") {
            return 12
        }
        return nil
    }

    static func strippedTitle(of line: String) -> String {
        let withoutTag = strippingTag(from: line)
        let ns = withoutTag as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let match = markerStripPattern.firstMatch(in: withoutTag, range: range) {
            return ns.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces)
        }
        return withoutTag.trimmingCharacters(in: .whitespaces)
    }

    private static let listPrefixPattern = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)"#
    )
    private static let markerStripPattern = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:#{1,6}(?:[ \t]+|$)|(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)|(?:>[ \t]*)+)"#
    )
}

nonisolated struct TeachingKnowledgePointNode: Codable, Hashable, Identifiable, Sendable {
    var id: String { uuid }
    let uuid: String
    let level: Int
    let title: String
    let lineDepth: Int
    let parentKPUUID: String?
    let h3UUID: String?
    let subtreeMarkdown: String
    var children: [TeachingKnowledgePointNode]?

    enum CodingKeys: String, CodingKey {
        case uuid
        case level
        case title
        case lineDepth = "line_depth"
        case parentKPUUID = "parent_kp_uuid"
        case h3UUID = "h3_uuid"
        case subtreeMarkdown = "subtree_markdown"
        case children
    }
}

nonisolated enum TeachingKnowledgePointParser {
    private struct ParsedLine {
        let index: Int
        let raw: String
        let depth: Int?
        let isLiteral: Bool
        let isH3Comment: Bool
        let h3CommentUUID: String?
        let kpTag: TeachingKnowledgePointProtocol.Tag?
    }

    static func parseFlat(markdown: String) -> [TeachingKnowledgePointNode] {
        let rawLines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var parsed: [ParsedLine] = []
        parsed.reserveCapacity(rawLines.count)

        var activeFence: (char: Character, count: Int)?
        var activeMathClose: String?

        for (index, raw) in rawLines.enumerated() {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if let fence = activeFence {
                parsed.append(ParsedLine(index: index, raw: raw, depth: nil, isLiteral: true,
                                         isH3Comment: false, h3CommentUUID: nil, kpTag: nil))
                if trimmed.allSatisfy({ $0 == fence.char }) && trimmed.count >= fence.count {
                    activeFence = nil
                }
                continue
            }
            if let close = activeMathClose {
                parsed.append(ParsedLine(index: index, raw: raw, depth: nil, isLiteral: true,
                                         isH3Comment: false, h3CommentUUID: nil, kpTag: nil))
                if trimmed == close { activeMathClose = nil }
                continue
            }
            if let fence = openingFence(trimmed) {
                activeFence = fence
                parsed.append(ParsedLine(index: index, raw: raw, depth: nil, isLiteral: true,
                                         isH3Comment: false, h3CommentUUID: nil, kpTag: nil))
                continue
            }
            if let close = openingDisplayMathClose(trimmed) {
                activeMathClose = close
                parsed.append(ParsedLine(index: index, raw: raw, depth: nil, isLiteral: true,
                                         isH3Comment: false, h3CommentUUID: nil, kpTag: nil))
                continue
            }

            let ns = raw as NSString
            if let h3Match = TeachingKnowledgePointProtocol.ateachingH3Pattern.firstMatch(
                in: raw, range: NSRange(location: 0, length: ns.length)
            ) {
                let uuid = ns.substring(with: h3Match.range(at: 1)).uppercased()
                parsed.append(ParsedLine(index: index, raw: raw, depth: nil, isLiteral: false,
                                         isH3Comment: true, h3CommentUUID: uuid, kpTag: nil))
                continue
            }

            let depth = TeachingKnowledgePointProtocol.lineDepth(of: raw)
            let tag = depth != nil ? TeachingKnowledgePointProtocol.parseTag(in: raw) : nil
            parsed.append(ParsedLine(index: index, raw: raw, depth: depth, isLiteral: false,
                                     isH3Comment: false, h3CommentUUID: nil, kpTag: tag))
        }

        // Track enclosing H3 UUID (from next-line `<!-- ateaching-h3: UUID -->`) and active KP ancestor stack.
        var enclosingH3UUID: [String?] = Array(repeating: nil, count: parsed.count)
        var currentH3UUID: String?
        for i in parsed.indices {
            let line = parsed[i]
            if let depth = line.depth {
                if depth <= 2 {
                    currentH3UUID = nil
                } else if depth == 3 {
                    let nextH3 = (i + 1 < parsed.count && parsed[i + 1].isH3Comment) ? parsed[i + 1].h3CommentUUID : nil
                    currentH3UUID = nextH3
                }
            }
            enclosingH3UUID[i] = currentH3UUID
        }

        var kpStack: [(depth: Int, uuid: String)] = []
        var nodes: [TeachingKnowledgePointNode] = []

        for i in parsed.indices {
            let line = parsed[i]
            if let depth = line.depth {
                while let top = kpStack.last, top.depth >= depth {
                    kpStack.removeLast()
                }
            }
            guard let tag = line.kpTag, let depth = line.depth else { continue }
            let parentUUID = kpStack.last?.uuid
            kpStack.append((depth: depth, uuid: tag.uuid))

            // Subtree: from line i downward until first non-comment structural line with depth <= d_i.
            var end = i + 1
            while end < parsed.count {
                let candidate = parsed[end]
                if !candidate.isLiteral, !candidate.isH3Comment, let candidateDepth = candidate.depth,
                   candidateDepth <= depth {
                    break
                }
                end += 1
            }

            var subtreeLines: [String] = []
            for j in i..<end {
                let item = parsed[j]
                if item.isH3Comment { continue }
                subtreeLines.append(item.isLiteral ? item.raw : TeachingKnowledgePointProtocol.strippingTag(from: item.raw))
            }
            while subtreeLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                subtreeLines.removeLast()
            }

            nodes.append(TeachingKnowledgePointNode(
                uuid: tag.uuid,
                level: tag.level,
                title: TeachingKnowledgePointProtocol.strippedTitle(of: line.raw),
                lineDepth: depth,
                parentKPUUID: parentUUID,
                h3UUID: enclosingH3UUID[i],
                subtreeMarkdown: subtreeLines.joined(separator: "\n"),
                children: nil
            ))
        }
        return nodes
    }

    static func parseTree(markdown: String) -> [TeachingKnowledgePointNode] {
        let flat = parseFlat(markdown: markdown)
        var byParent: [String?: [TeachingKnowledgePointNode]] = [:]
        let known = Set(flat.map(\.uuid))
        for node in flat {
            let parentKey = node.parentKPUUID.flatMap { known.contains($0) ? $0 : nil }
            byParent[parentKey, default: []].append(node)
        }
        func build(_ node: TeachingKnowledgePointNode) -> TeachingKnowledgePointNode {
            var copy = node
            let kids = (byParent[node.uuid] ?? []).map(build)
            copy.children = kids.isEmpty ? nil : kids
            return copy
        }
        return (byParent[nil] ?? []).map(build)
    }

    static func exportJSON(markdown: String, tree: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if tree {
            return try encoder.encode(parseTree(markdown: markdown))
        }
        return try encoder.encode(parseFlat(markdown: markdown))
    }

    private static func openingFence(_ trimmed: String) -> (char: Character, count: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        if first == "`", trimmed.dropFirst(count).contains("`") { return nil }
        return (first, count)
    }

    private static func openingDisplayMathClose(_ trimmed: String) -> String? {
        if trimmed == "$$" { return "$$" }
        if trimmed == "\\[" { return "\\]" }
        let envs = ["equation", "equation*", "align", "align*", "alignat", "alignat*", "gather", "gather*", "CD"]
        for env in envs where trimmed == "\\begin{\(env)}" {
            return "\\end{\(env)}"
        }
        return nil
    }
}
