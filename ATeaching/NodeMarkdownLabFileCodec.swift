import CryptoKit
import Foundation

/// Persistence projection for the local lab. The text after the comment is the document body.
nonisolated enum NodeMarkdownLabFileCodec {
    private static let label = "<!-- ateaching-node-document-v1"
    private static let endOfMetadata = "\n-->\n\n"
    private static let writeLock = NSLock()

    private struct Envelope: Codable {
        let document: NodeMarkdownFileMeta
        let bodyDigest: String
        let rows: [Row]
    }

    private struct Row: Codable {
        let id: UUID
        let level: Int
        let textBytes: Int
        let prefixBytes: Int
        let identityBytes: Int
        let visibleSignature: String
        let firstLineSignature: String?
        let lineCount: Int?
        let sourceID: String?
        let sourceFile: String?
        let cache: String?
        let modified: Date

        func node(text: String, level: Int? = nil, source: TeachingMarkdownLabDocument.Source? = nil) -> NodeMarkdownNode {
            NodeMarkdownNode(
                id: id, level: level ?? self.level, text: text, sourceID: source?.id.uuidString ?? sourceID ?? "",
                sourceFile: source?.path ?? sourceFile ?? "", cache: cache ?? "", mtimeCache: modified
            )
        }
    }

    enum CodecError: LocalizedError {
        case invalidMetadata, unsafePath

        var errorDescription: String? {
            switch self {
            case .invalidMetadata: "Markdown 试验文件的节点元数据损坏，已停止读取。"
            case .unsafePath: "Markdown 试验文件路径超出试验目录，已停止读写。"
            }
        }
    }

    private static func labRoot(under support: URL) -> URL {
        support.appendingPathComponent("李知本·授课", isDirectory: true)
            .appendingPathComponent("Markdown试验", isDirectory: true)
    }

    private static var supportURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    static var rootURL: URL? {
        guard let supportURL else { return nil }
        let root = labRoot(under: resolvingExistingAncestors(of: supportURL))
        return resolvingExistingAncestors(of: root).path == root.path ? root : nil
    }

    static func claims(_ fileURL: URL) -> Bool {
        guard fileURL.isFileURL, let supportURL else { return false }
        let target = fileURL.standardizedFileURL.pathComponents
        return isDescendant(target, of: labRoot(under: supportURL).pathComponents)
            || isDescendant(target, of: labRoot(under: resolvingExistingAncestors(of: supportURL)).pathComponents)
    }

    static func contains(_ fileURL: URL) -> Bool {
        guard claims(fileURL), let rootURL else { return false }
        return isDescendant(resolvingExistingAncestors(of: fileURL).pathComponents, of: rootURL.pathComponents)
    }

    static func owns(_ fileURL: URL) -> Bool {
        fileURL.pathExtension.lowercased() == "md" && contains(fileURL)
    }

    static func write(_ data: Data, to fileURL: URL, expectedDigest: String?) throws {
        guard owns(fileURL) else { throw CodecError.unsafePath }
        writeLock.lock()
        defer { writeLock.unlock() }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                guard owns(url) else { throw CodecError.unsafePath }
                if let expectedDigest {
                    guard let current = try? Data(contentsOf: url),
                          TeachingCloudFileAccess.digest(current) == expectedDigest else {
                        throw TeachingCloudFileAccess.AccessError.changed(url.lastPathComponent)
                    }
                }
                try data.write(to: url, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TeachingCloudFileAccess.AccessError.coordination }
        try result.get()
    }

    private static func isDescendant(_ target: [String], of root: [String]) -> Bool {
        target.count > root.count && target.prefix(root.count).elementsEqual(root)
    }

    private static func resolvingExistingAncestors(of url: URL) -> URL {
        let manager = FileManager.default
        var existing = url.standardizedFileURL
        var suffix: [String] = []
        while !manager.fileExists(atPath: existing.path) && existing.path != "/" {
            if (try? manager.destinationOfSymbolicLink(atPath: existing.path)) != nil {
                // A dangling link cannot establish containment for a write.
                return URL(fileURLWithPath: "/")
            }
            suffix.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        return suffix.reversed().reduce(existing.resolvingSymlinksInPath().standardizedFileURL) {
            $0.appendingPathComponent($1)
        }
    }

    static func serialize(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta) throws -> String {
        var body = Data()
        var rows: [Row] = []
        rows.reserveCapacity(document.nodes.count)
        for node in document.nodes {
            let text = NodeMarkdownLegacyAttachmentSourceRepair.repair(node.text)
            let prefix = !text.isEmpty && (1...6).contains(node.level)
                ? NodeMarkdownPrefixCodec.encode(level: node.level) : ""
            let visible = prefix + text
            let logicalLines = visible.utf8.contains(10) || visible.utf8.contains(13)
                ? normalizedLines(visible).components(separatedBy: "\n") : [visible]
            let firstLineSignature = logicalLines.count > 1 ? logicalLines.first.map(signature) : nil
            let identity = inlineIdentity(for: node, text: text)
            body.append(contentsOf: visible.utf8)
            body.append(10)
            body.append(contentsOf: identity.utf8)
            rows.append(Row(
                id: node.id, level: node.level, textBytes: text.utf8.count, prefixBytes: prefix.utf8.count,
                identityBytes: identity.utf8.count, visibleSignature: signature(logicalLines.joined(separator: "\n")),
                firstLineSignature: firstLineSignature, lineCount: logicalLines.count > 1 ? logicalLines.count : nil,
                sourceID: nonEmpty(node.persistenceSourceID),
                sourceFile: nonEmpty(node.persistenceSourceFile), cache: nonEmpty(node.persistenceCache),
                modified: node.mtimeCache
            ))
        }

        var portableMeta = meta
        portableMeta.diskDigest = nil
        portableMeta.diskPath = nil
        let envelope = Envelope(document: portableMeta, bodyDigest: TeachingCloudFileAccess.digest(body), rows: rows)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(envelope).base64EncodedString()
        return label + "\n" + encoded + endOfMetadata + String(decoding: body, as: UTF8.self)
    }

    static func read(_ source: String, fileURL: URL) throws -> (NodeMarkdownDocument, NodeMarkdownFileMeta) {
        var source = source
        if source.hasPrefix("\u{FEFF}" + label) { source.removeFirst() }
        var envelope: Envelope?
        if source.hasPrefix(label) {
            // Editor-save tools often normalize all line endings at once.
            if source.hasPrefix(label + "\r\n") {
                source = source.replacingOccurrences(of: "\r\n", with: "\n")
            }
            guard source.hasPrefix(label + "\n"),
                  let end = source.range(of: endOfMetadata),
                  let payload = Data(base64Encoded: String(source[source.index(source.startIndex, offsetBy: label.count + 1)..<end.lowerBound])),
                  let decoded = try? JSONDecoder().decode(Envelope.self, from: payload) else {
                throw CodecError.invalidMetadata
            }
            try validate(decoded.rows)
            envelope = decoded
            source = String(source[end.upperBound...])
        }

        let namespace = fileURL.standardizedFileURL.path
        let title = fileURL.deletingPathExtension().lastPathComponent
        let defaultType = fileURL.deletingLastPathComponent().pathComponents.contains("教案") ? "lessonplan" : "nodemarkdown"
        let meta = envelope?.document ?? NodeMarkdownFileMeta(
            id: deterministicID(namespace + "#document").uuidString, title: title, type: defaultType
        )
        let bytes = Data(source.utf8)
        if let envelope, envelope.bodyDigest == TeachingCloudFileAccess.digest(bytes) {
            return (try exactDocument(bytes, rows: envelope.rows), meta)
        }
        return (try recoverDocument(from: source, namespace: namespace, previousRows: envelope?.rows ?? []), meta)
    }

    private static func exactDocument(_ bytes: Data, rows: [Row]) throws -> NodeMarkdownDocument {
        var start = bytes.startIndex
        let nodes = try rows.map { row in
            guard row.prefixBytes <= bytes.endIndex - start else { throw CodecError.invalidMetadata }
            let textStart = start + row.prefixBytes
            guard row.textBytes < bytes.endIndex - textStart else { throw CodecError.invalidMetadata }
            let textEnd = textStart + row.textBytes
            guard bytes[textEnd] == 10, row.identityBytes <= bytes.endIndex - textEnd - 1,
                  let text = String(data: bytes[textStart..<textEnd], encoding: .utf8) else {
                throw CodecError.invalidMetadata
            }
            start = textEnd + 1 + row.identityBytes
            return row.node(text: text)
        }
        guard start == bytes.endIndex else { throw CodecError.invalidMetadata }
        return NodeMarkdownDocument(nodes: nodes)
    }

    private static func recoverDocument(
        from source: String, namespace: String, previousRows: [Row]
    ) throws -> NodeMarkdownDocument {
        let text = normalizedLines(source)
        let syntax = NormalMarkdownSyntax.parse(text)
        let headings = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        let headingLevels = Dictionary(uniqueKeysWithValues: syntax.headings.compactMap { heading in
            headings.contains(heading.offset) ? (syntax.lineIndex(at: heading.offset), heading.level) : nil
        })
        let packages = try TeachingMarkdownLabDocument(source: text).packages
        let roots = Dictionary(uniqueKeysWithValues: packages.map { (syntax.lineIndex(at: $0.headingLine.location), $0) })
        let markerLines = Set(packages.compactMap { $0.metadataLine.map { syntax.lineIndex(at: $0.location) } })
        let fixedIDs = Set(packages.compactMap(\.id))
        let previousByID = Dictionary(uniqueKeysWithValues: previousRows.map { ($0.id, $0) })
        let previousBySignature = Dictionary(grouping: previousRows, by: \.visibleSignature)
        var lines = text.components(separatedBy: "\n")
        // Every saved row has a line terminator. A terminator is distinct from an empty row.
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        let setext = setextHeadings(in: lines, syntax: syntax)
        let physicalRows = lines.enumerated().compactMap { index, line -> (offset: Int, element: String)? in
            guard !markerLines.contains(index), !setext.continuations.contains(index) else { return nil }
            return (index, setext.titles[index] ?? line)
        }
        let available = recoverLogicalRows(from: physicalRows, previousRows: previousRows)
        let counts = Dictionary(grouping: available, by: \.signature).mapValues(\.count)
        var occurrence: [String: Int] = [:]
        var used = fixedIDs
        var nodes: [NodeMarkdownNode] = []
        nodes.reserveCapacity(available.count)
        for (index, line, key) in available {
            let root = roots[index]
            // Plain Markdown blank lines separate paragraphs within a section.
            let isEmptyDocument = available.count == 1 && line.isEmpty
            let guessedLevel = headingLevels[index] ?? (isEmptyDocument ? 1 : 7)
            let previous: Row?
            if let fixed = root?.id {
                previous = previousByID[fixed]
            } else {
                let candidates = previousBySignature[key] ?? []
                let ordinal = occurrence[key, default: 0]
                occurrence[key] = ordinal + 1
                if counts[key] == candidates.count, candidates.indices.contains(ordinal),
                   (candidates[ordinal].level != 3 || guessedLevel == 3),
                   used.insert(candidates[ordinal].id).inserted {
                    previous = candidates[ordinal]
                } else {
                    previous = nil
                }
            }
            let sameVisible = previous?.visibleSignature == key
            let level = root?.id != nil ? 3 : (sameVisible ? previous?.level ?? guessedLevel : guessedLevel)
            let content: String
            if level <= 6, sameVisible, let prefix = previous?.prefixBytes, prefix <= line.utf8.count {
                content = String(decoding: line.utf8.dropFirst(prefix), as: UTF8.self)
            } else if headingLevels[index] != nil, level <= 6 {
                content = strippingHeadingPrefix(line)
            } else {
                content = line
            }
            let repaired = NodeMarkdownLegacyAttachmentSourceRepair.repair(content)
            if let previous {
                nodes.append(previous.node(text: repaired, level: level, source: root?.source))
            } else {
                let id = root?.id ?? deterministicID(namespace + "#\(index):\(key)")
                nodes.append(NodeMarkdownNode(
                    id: id, level: level, text: repaired,
                    sourceID: root?.source?.id.uuidString ?? "", sourceFile: root?.source?.path ?? ""
                ))
            }
        }
        return NodeMarkdownDocument(nodes: nodes)
    }

    private static func recoverLogicalRows(
        from physicalRows: [(offset: Int, element: String)], previousRows: [Row]
    ) -> [(offset: Int, element: String, signature: String)] {
        let multiline = Dictionary(grouping: previousRows.filter { $0.firstLineSignature != nil }) {
            $0.firstLineSignature ?? ""
        }
        var logicalRows: [(Int, String, String)] = []
        var index = 0
        while index < physicalRows.count {
            let row = physicalRows[index]
            let first = signature(row.element)
            var matched = false
            for candidate in multiline[first] ?? [] {
                guard let count = candidate.lineCount, count > 1, count <= physicalRows.count - index,
                      physicalRows[index + count - 1].offset == row.offset + count - 1 else { continue }
                let joined = physicalRows[index..<(index + count)].map(\.element).joined(separator: "\n")
                if signature(joined) == candidate.visibleSignature {
                    logicalRows.append((row.offset, joined, candidate.visibleSignature))
                    index += count
                    matched = true
                    break
                }
            }
            if !matched {
                logicalRows.append((row.offset, row.element, first))
                index += 1
            }
        }
        return logicalRows
    }

    private static func setextHeadings(
        in lines: [String], syntax: NormalMarkdownSyntax.Snapshot
    ) -> (titles: [Int: String], continuations: Set<Int>) {
        var titles: [Int: String] = [:]
        var continuations = Set<Int>()
        for unit in syntax.units where unit.kind == .heading && unit.range.length > 0 {
            let first = unit.startLine
            let last = syntax.lineIndex(at: NSMaxRange(unit.range) - 1)
            guard first < last, lines.indices.contains(last) else { continue }
            let delimiter = lines[last].trimmingCharacters(in: .whitespaces)
            guard let marker = delimiter.first, marker == "=" || marker == "-",
                  delimiter.allSatisfy({ $0 == marker }) else { continue }
            titles[first] = lines[first..<last].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            continuations.formUnion((first + 1)...last)
        }
        return (titles, continuations)
    }

    private static func validate(_ rows: [Row]) throws {
        var used = Set<UUID>()
        for row in rows {
            guard used.insert(row.id).inserted, (0...12).contains(row.level),
                  row.textBytes >= 0, (0...7).contains(row.prefixBytes), row.identityBytes >= 0 else {
                throw CodecError.invalidMetadata
            }
        }
    }

    private static func inlineIdentity(for node: NodeMarkdownNode, text: String) -> String {
        guard node.level == 3, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.utf8.contains(10), !text.utf8.contains(13) else { return "" }
        let link: TeachingMarkdownLabDocument.Source?
        if UUID(uuidString: node.sourceID) == node.id,
           TeachingMarkdownLabDocument.isRelativeSourcePath(node.sourceFile) {
            link = .init(path: node.sourceFile, id: node.id)
        } else {
            link = nil
        }
        return TeachingMarkdownLabDocument.comment(id: node.id, source: link) + "\n"
    }

    private static func strippingHeadingPrefix(_ line: String) -> String {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        let withoutHashes = trimmed.drop(while: { $0 == "#" })
        guard withoutHashes.count != trimmed.count else { return line }
        return String(withoutHashes.drop(while: { $0 == " " || $0 == "\t" }))
    }

    private static func nonEmpty(_ value: String) -> String? { value.isEmpty ? nil : value }

    private static func normalizedLines(_ source: String) -> String {
        source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func signature(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8)).prefix(12)).base64EncodedString()
    }

    private static func deterministicID(_ seed: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
