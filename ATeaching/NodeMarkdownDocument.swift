import Foundation

// MARK: - NodeMarkdown节点 - v2 - 定义12层节点文本来源与缓存时间的统一数据模型
nonisolated struct NodeMarkdownNode: Hashable, Identifiable, Codable {
    var id: UUID
    var level: Int
    var text: String
    var sourceID: String
    var sourceFile: String
    var cache: String
    var mtimeCache: Date

    init(
        id: UUID = UUID(),
        level: Int,
        text: String,
        sourceID: String = "",
        sourceFile: String = "",
        cache: String = "",
        mtimeCache: Date = Date()
    ) {
        let safeLevel = max(0, min(12, level))
        self.id = id
        self.level = safeLevel
        self.text = text
        self.sourceID = sourceID
        self.sourceFile = sourceFile
        self.cache = cache
        self.mtimeCache = mtimeCache
    }

    var isHeading: Bool {
        level > 0
    }

    var persistenceSourceID: String {
        level == 3 ? sourceID : ""
    }

    var persistenceSourceFile: String {
        level == 3 ? sourceFile : ""
    }

    var persistenceCache: String {
        guard level == 3 else { return "" }
        return cache.isEmpty ? NodeMarkdownCacheCodec.encode(mtime: mtimeCache) : cache
    }
}

// MARK: - NodeMarkdown元信息 - v1 - 定义NodeMarkdown文件末尾META字段
nonisolated struct NodeMarkdownFileMeta: Hashable, Codable {
    var id: String
    var title: String
    var template: String
    var createdAt: String
    var type: String
    var diskDigest: String? = nil
    var diskPath: String? = nil

    init(
        id: String = UUID().uuidString,
        title: String = "",
        template: String = "nil",
        createdAt: String = ISO8601DateFormatter().string(from: Date()),
        type: String = "nodemarkdown"
    ) {
        self.id = id
        self.title = title
        self.template = template
        self.createdAt = createdAt
        self.type = type
    }
}

// MARK: - NodeMarkdown文档模型 - v2 - 管理节点数组并提供增量编辑层级与H3包修时联动
nonisolated struct NodeMarkdownDocument: Hashable, Codable {
    var nodes: [NodeMarkdownNode]

    init(nodes: [NodeMarkdownNode] = []) {
        self.nodes = nodes
    }

    mutating func ensureTrailingBlankLine(defaultLevel: Int = 1) -> Int {
        if let last = nodes.last, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return max(0, nodes.count - 1)
        }
        let now = Date()
        let node = NodeMarkdownNode(
            level: max(1, min(12, defaultLevel)),
            text: "",
            sourceID: "",
            sourceFile: "",
            cache: NodeMarkdownCacheCodec.encode(mtime: now),
            mtimeCache: now
        )
        nodes.append(node)
        return max(0, nodes.count - 1)
    }

    mutating func insertSibling(after index: Int) -> Int {
        let safeIndex = max(0, min(index, max(0, nodes.count - 1)))
        let level = nodes.indices.contains(safeIndex) ? nodes[safeIndex].level : 1
        let now = Date()
        let newNode = NodeMarkdownNode(
            level: max(1, level),
            text: "",
            sourceID: "",
            sourceFile: "",
            cache: NodeMarkdownCacheCodec.encode(mtime: now),
            mtimeCache: now
        )
        let target = min(nodes.count, safeIndex + 1)
        nodes.insert(newNode, at: target)
        touchMutation(at: target, changedLevelOrText: true)
        return target
    }

    mutating func updateText(
        at index: Int,
        to newText: String,
        structuralIndex: NodeMarkdownDocumentIndex? = nil
    ) {
        guard nodes.indices.contains(index) else { return }
        guard nodes[index].text != newText else { return }
        nodes[index].text = newText
        touchMutation(at: index, changedLevelOrText: true, structuralIndex: structuralIndex)
    }

    mutating func indent(at index: Int) {
        guard nodes.indices.contains(index) else { return }
        let previousLevel = nodes[index].level
        nodes[index].level = min(12, max(1, previousLevel + 1))
        if nodes[index].level != previousLevel {
            touchMutation(at: index, changedLevelOrText: true)
        }
    }

    mutating func outdent(at index: Int) {
        guard nodes.indices.contains(index) else { return }
        let previousLevel = nodes[index].level
        nodes[index].level = max(1, previousLevel - 1)
        if nodes[index].level != previousLevel {
            touchMutation(at: index, changedLevelOrText: true)
        }
    }

    mutating func touchMutation(
        at index: Int,
        changedLevelOrText: Bool,
        structuralIndex: NodeMarkdownDocumentIndex? = nil
    ) {
        guard nodes.indices.contains(index) else { return }
        let now = Date()
        nodes[index].mtimeCache = now
        if nodes[index].level == 3 {
            nodes[index].cache = NodeMarkdownCacheCodec.encode(mtime: now)
        } else {
            nodes[index].cache = ""
        }
        guard changedLevelOrText else { return }
        guard let ownerIndex = owningH3Index(for: index, structuralIndex: structuralIndex) else { return }
        nodes[ownerIndex].mtimeCache = now
        nodes[ownerIndex].cache = NodeMarkdownCacheCodec.encode(mtime: now)
    }

    /// 将H3包内任意子节点比根节点更晚的mtimeCache传播到根节点。
    /// 仅依赖当前文档自身的时间戳，不比较外部版本。
    mutating func propagateChildMtimeToH3Roots() {
        var h3RootIndex: Int?
        var maxChildMtime: Date?
        for index in nodes.indices {
            let node = nodes[index]
            if node.level == 3 {
                if let root = h3RootIndex, let mtime = maxChildMtime, mtime > nodes[root].mtimeCache {
                    nodes[root].mtimeCache = mtime
                    nodes[root].cache = NodeMarkdownCacheCodec.encode(mtime: mtime)
                }
                h3RootIndex = index
                maxChildMtime = nil
            } else if node.level > 3, h3RootIndex != nil {
                if maxChildMtime == nil || node.mtimeCache > maxChildMtime! {
                    maxChildMtime = node.mtimeCache
                }
            } else if node.level < 3 {
                h3RootIndex = nil
                maxChildMtime = nil
            }
        }
        if let root = h3RootIndex, let mtime = maxChildMtime, mtime > nodes[root].mtimeCache {
            nodes[root].mtimeCache = mtime
            nodes[root].cache = NodeMarkdownCacheCodec.encode(mtime: mtime)
        }
    }

    /// Apply the same H3 timestamp rules as a full snapshot, limited to the
    /// transaction's changes and packages whose boundaries may have moved.
    mutating func maintainH3AfterStructuralEdit(
        previous: NodeMarkdownDocument,
        changedIDs: Set<UUID>,
        previousIndex: NodeMarkdownDocumentIndex,
        currentIndex: NodeMarkdownDocumentIndex,
        at timestamp: Date
    ) -> Set<UUID> {
        var impacted = Set<UUID>()
        var touched = Set<UUID>()

        func owner(in document: NodeMarkdownDocument, index: NodeMarkdownDocumentIndex, row: Int?) -> UUID? {
            row.flatMap(index.owningH3Row(for:)).map { document.nodes[$0].id }
        }

        func collectOwners(of id: UUID) {
            if let owner = owner(in: previous, index: previousIndex, row: previousIndex.row(for: id)) {
                impacted.insert(owner)
            }
            if let owner = owner(in: self, index: currentIndex, row: currentIndex.row(for: id)) {
                impacted.insert(owner)
            }
        }

        for id in changedIDs {
            let oldRow = previousIndex.row(for: id)
            let newRow = currentIndex.row(for: id)
            collectOwners(of: id)
            if let row = oldRow, row > 0 {
                collectOwners(of: previous.nodes[row - 1].id)
            }
            if let row = newRow, row > 0 {
                collectOwners(of: nodes[row - 1].id)
            }
            if let row = oldRow, row + 1 < previous.nodes.count {
                collectOwners(of: previous.nodes[row + 1].id)
            }
            if let row = newRow, row + 1 < nodes.count {
                collectOwners(of: nodes[row + 1].id)
            }
            let oldOwner = owner(in: previous, index: previousIndex, row: oldRow)
            let newOwner = owner(in: self, index: currentIndex, row: newRow)
            switch (oldRow, newRow) {
            case (let old?, let new?):
                let before = previous.nodes[old]
                let after = nodes[new]
                if before.level != after.level || before.text != after.text {
                    if let oldOwner { touched.insert(oldOwner) }
                    if let newOwner { touched.insert(newOwner) }
                }
            case (nil, let new?):
                if nodes[new].level != 3, let newOwner { touched.insert(newOwner) }
            case (.some, nil):
                if let oldOwner { touched.insert(oldOwner) }
            case (nil, nil):
                break
            }
        }

        for id in impacted {
            guard let range = currentIndex.packageRange(rootID: id) else { continue }
            let root = range.lowerBound
            var mtime = touched.contains(id) ? timestamp : nodes[root].mtimeCache
            // The full snapshot flushes the previous package at the next H3
            // or at end of document. H1/H2 boundaries discard that accumulator.
            if range.upperBound == nodes.count || nodes[range.upperBound].level == 3 {
                for row in range.dropFirst() {
                    mtime = max(mtime, nodes[row].mtimeCache)
                }
            }
            if mtime != nodes[root].mtimeCache {
                nodes[root].mtimeCache = mtime
                nodes[root].cache = NodeMarkdownCacheCodec.encode(mtime: mtime)
            }
        }
        return impacted
    }

    mutating func touchChangedH3Packages(
        comparedTo previousDocument: NodeMarkdownDocument,
        at timestamp: Date = Date(),
        currentStructuralIndex: NodeMarkdownDocumentIndex? = nil,
        previousStructuralIndex: NodeMarkdownDocumentIndex? = nil
    ) -> Set<String> {
        let currentIndex = currentStructuralIndex ?? NodeMarkdownDocumentIndex(nodes: nodes)
        let previousStructureIndex = previousStructuralIndex ?? NodeMarkdownDocumentIndex(nodes: previousDocument.nodes)
        var previousByID: [UUID: NodeMarkdownNode] = [:]
        var previousIndexByID: [UUID: Int] = [:]
        for (index, node) in previousDocument.nodes.enumerated() {
            previousByID[node.id] = node
            previousIndexByID[node.id] = index
        }
        var touchedIDs: Set<String> = []

        func currentH3Index(withID id: UUID) -> Int? {
            guard let row = currentIndex.row(for: id), nodes.indices.contains(row), nodes[row].level == 3 else {
                return nil
            }
            return row
        }

        func touchH3(at index: Int) {
            guard nodes.indices.contains(index), nodes[index].level == 3 else { return }
            nodes[index].mtimeCache = timestamp
            nodes[index].cache = NodeMarkdownCacheCodec.encode(mtime: timestamp)
            touchedIDs.insert(nodes[index].id.uuidString)
        }

        for index in nodes.indices {
            let node = nodes[index]
            guard let previous = previousByID[node.id] else {
                // A newly inserted child belongs to the H3 that contains its new
                // position. A newly inserted H3 is a new package, not a dirty one.
                if node.level != 3, let ownerIndex = currentIndex.owningH3Row(for: index) {
                    touchH3(at: ownerIndex)
                }
                continue
            }
            guard previous.level != node.level || previous.text != node.text else { continue }

            var candidateIndexes: [Int] = []
            if node.level == 3 {
                candidateIndexes.append(index)
            }
            if let ownerIndex = currentIndex.owningH3Row(for: index) {
                candidateIndexes.append(ownerIndex)
            }
            if let previousIndex = previousIndexByID[node.id],
               let previousOwnerID = previousStructureIndex.owningH3Row(for: previousIndex).map({ previousDocument.nodes[$0].id }),
               let currentOwnerIndex = currentIndex.row(for: previousOwnerID) {
                candidateIndexes.append(currentOwnerIndex)
            }

            for h3Index in candidateIndexes where nodes.indices.contains(h3Index) && nodes[h3Index].level == 3 {
                touchH3(at: h3Index)
            }
        }

        // Deleted nodes are absent from the current scan. Recover their pre-edit
        // owners by UUID so one group deletion can report every affected H3.
        let currentNodeIDs = Set(nodes.map(\.id))
        for (previousIndex, previousNode) in previousDocument.nodes.enumerated()
        where !currentNodeIDs.contains(previousNode.id) {
            guard let previousOwnerIndex = previousStructureIndex.owningH3Row(for: previousIndex) else { continue }
            let previousOwnerID = previousDocument.nodes[previousOwnerIndex].id
            if let ownerIndex = currentH3Index(withID: previousOwnerID) {
                touchH3(at: ownerIndex)
            }
        }

        return touchedIDs
    }

    mutating func touchChangedH3Packages(
        comparedTo previousDocument: NodeMarkdownDocument,
        affectedRowIndex: Int?,
        currentStructuralIndex: NodeMarkdownDocumentIndex? = nil,
        previousStructuralIndex: NodeMarkdownDocumentIndex? = nil,
        at timestamp: Date = Date()
    ) -> Set<String> {
        guard let affectedRowIndex else { return [] }
        let currentIndex = currentStructuralIndex ?? NodeMarkdownDocumentIndex(nodes: nodes)
        let previousStructureIndex = previousStructuralIndex ?? NodeMarkdownDocumentIndex(nodes: previousDocument.nodes)

        var candidateIndexes: Set<Int> = []
        if nodes.indices.contains(affectedRowIndex) {
            if nodes[affectedRowIndex].level == 3 {
                candidateIndexes.insert(affectedRowIndex)
            }
            if let ownerIndex = currentIndex.owningH3Row(for: affectedRowIndex) {
                candidateIndexes.insert(ownerIndex)
            }
        }

        if previousDocument.nodes.indices.contains(affectedRowIndex),
           let previousOwnerIndex = previousStructureIndex.owningH3Row(for: affectedRowIndex) {
            let previousOwnerID = previousDocument.nodes[previousOwnerIndex].id
            if let currentOwnerIndex = currentIndex.row(for: previousOwnerID),
               nodes.indices.contains(currentOwnerIndex), nodes[currentOwnerIndex].level == 3 {
                candidateIndexes.insert(currentOwnerIndex)
            }
        }

        var touchedIDs: Set<String> = []
        for h3Index in candidateIndexes where nodes.indices.contains(h3Index) && nodes[h3Index].level == 3 {
            nodes[h3Index].mtimeCache = timestamp
            nodes[h3Index].cache = NodeMarkdownCacheCodec.encode(mtime: timestamp)
            touchedIDs.insert(nodes[h3Index].id.uuidString)
        }
        return touchedIDs
    }

    @discardableResult
    mutating func restoreMissingH3SourceLinks(from previousDocument: NodeMarkdownDocument) -> Int {
        var previousH3ByID: [UUID: NodeMarkdownNode] = [:]
        for node in previousDocument.nodes where node.level == 3 {
            previousH3ByID[node.id] = node
        }

        var restoredCount = 0
        for index in nodes.indices where nodes[index].level == 3 {
            let currentSourceID = nodes[index].sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            let currentSourceFile = nodes[index].sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            guard currentSourceID.isEmpty || currentSourceFile.isEmpty else { continue }
            guard let previous = previousH3ByID[nodes[index].id] else { continue }
            let previousSourceID = previous.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            let previousSourceFile = previous.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !previousSourceID.isEmpty, !previousSourceFile.isEmpty else { continue }
            nodes[index].sourceID = previous.sourceID
            nodes[index].sourceFile = previous.sourceFile
            restoredCount += 1
        }
        return restoredCount
    }

    func owningH3Index(
        for index: Int,
        structuralIndex: NodeMarkdownDocumentIndex? = nil
    ) -> Int? {
        guard nodes.indices.contains(index) else { return nil }
        if let structuralIndex, structuralIndex.nodeCount == nodes.count {
            return structuralIndex.owningH3Row(for: index)
        }
        var cursor = index
        while cursor >= 0 {
            let node = nodes[cursor]
            if node.level == 3 { return cursor }
            if node.level > 0 && node.level < 3 { return nil }
            cursor -= 1
        }
        return nil
    }

    @discardableResult
    mutating func removeEmptyNodes(keepProtectedH3: Bool = true) -> Int {
        let beforeCount = nodes.count
        nodes = nodes.filter { node in
            let isEmpty = node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isProtected = keepProtectedH3
                && node.level == 3
                && !node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return !isEmpty || isProtected
        }

        if nodes.isEmpty {
            let now = Date()
            nodes = [
                NodeMarkdownNode(
                    level: 1,
                    text: "",
                    sourceID: "",
                    sourceFile: "",
                    cache: NodeMarkdownCacheCodec.encode(mtime: now),
                    mtimeCache: now
                )
            ]
        }
        _ = ensureTrailingBlankLine(defaultLevel: min(12, max(1, nodes.last?.level ?? 1)))
        return max(0, beforeCount - nodes.count)
    }

    @discardableResult
    mutating func removeH3Package(startingAt h3Index: Int) -> Int {
        guard nodes.indices.contains(h3Index), nodes[h3Index].level == 3 else { return 0 }
        let index = NodeMarkdownDocumentIndex(nodes: nodes)
        let end = index.subtreeRange(startingAt: h3Index)?.upperBound ?? (h3Index + 1)
        let removeCount = max(0, end - h3Index)
        if removeCount == 0 { return 0 }
        nodes.removeSubrange(h3Index..<end)
        if nodes.isEmpty {
            let now = Date()
            nodes = [
                NodeMarkdownNode(
                    level: 1,
                    text: "",
                    sourceID: "",
                    sourceFile: "",
                    cache: NodeMarkdownCacheCodec.encode(mtime: now),
                    mtimeCache: now
                )
            ]
        }
        _ = ensureTrailingBlankLine(defaultLevel: min(12, max(1, nodes.last?.level ?? 1)))
        return removeCount
    }
}

// MARK: - NodeMarkdown缓存编解码 - v1 - 统一“#修时...@”格式解析与生成
nonisolated enum NodeMarkdownCacheCodec {
    private static let formatter = ISO8601DateFormatter()

    static func encode(mtime: Date) -> String {
        "#修时\(formatter.string(from: mtime))@"
    }

    static func decode(_ value: String) -> Date? {
        guard value.hasPrefix("#"), value.hasSuffix("@") else { return nil }
        let body = String(value.dropFirst().dropLast())
        guard body.hasPrefix("修时") else { return nil }
        let timestamp = String(body.dropFirst(2))
        return formatter.date(from: timestamp)
    }
}

// MARK: - NodeMarkdown前缀映射 - v1 - 映射12层到Prefix并支持逆向解析
nonisolated enum NodeMarkdownPrefixCodec {
    static func encode(level: Int) -> String {
        let safeLevel = max(1, min(12, level))
        switch safeLevel {
        case 1...6:
            return String(repeating: "#", count: safeLevel) + " "
        case 7:
            return "- "
        case 8:
            return "  - "
        case 9:
            return "    - "
        case 10:
            return "      - "
        case 11:
            return "        - "
        default:
            return "> "
        }
    }

    static func decode(prefix: String) -> Int {
        if prefix == "> " {
            return 12
        }
        if prefix.hasSuffix("- ") {
            let spaces = max(0, prefix.count - 2)
            if spaces % 2 == 0 {
                let bodyLevel = min(5, max(1, spaces / 2 + 1))
                return 6 + bodyLevel
            }
        }
        let hashCount = prefix.prefix { $0 == "#" }.count
        if hashCount > 0 {
            return min(6, hashCount)
        }
        return 7
    }
}

// MARK: - NodeMarkdown文件协议管理器 - v1 - 统一CSV六列正文与META读写兼容旧类型
struct NodeMarkdownPersistResult {
    var document: NodeMarkdownDocument
    var touchedH3IDs: Set<String>
    var restoredH3SourceLinkCount: Int
    var diskDigest: String
}

nonisolated struct NodeMarkdownFileManager {
    static let header = ["UUID", "Prefix", "Content", "SourceID", "SourceFile", "Cach"]

    nonisolated static func read(fileURL: URL) throws -> (NodeMarkdownDocument, NodeMarkdownFileMeta) {
        let usesMarkdown = try usesMarkdownLabFormat(fileURL)
        let data = try TeachingCloudFileAccess.read(fileURL)
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        var payload = try read(rawText: text, fileURL: fileURL, usesMarkdown: usesMarkdown)
        payload.1.diskDigest = TeachingCloudFileAccess.digest(data)
        payload.1.diskPath = fileURL.standardizedFileURL.path
        return payload
    }

    nonisolated static func isMarkdownLabFile(_ fileURL: URL) -> Bool {
        NodeMarkdownLabFileCodec.owns(fileURL)
    }

    nonisolated static var markdownLabRootURL: URL? { NodeMarkdownLabFileCodec.rootURL }

    nonisolated static func isInMarkdownLab(_ fileURL: URL) -> Bool {
        NodeMarkdownLabFileCodec.contains(fileURL)
    }

    private nonisolated static func usesMarkdownLabFormat(_ fileURL: URL) throws -> Bool {
        guard fileURL.pathExtension.lowercased() == "md", NodeMarkdownLabFileCodec.claims(fileURL) else { return false }
        guard isMarkdownLabFile(fileURL) else { throw NodeMarkdownLabFileCodec.CodecError.unsafePath }
        return true
    }

    nonisolated static func read(rawText: String, fileURL: URL) throws -> (NodeMarkdownDocument, NodeMarkdownFileMeta) {
        try read(rawText: rawText, fileURL: fileURL, usesMarkdown: usesMarkdownLabFormat(fileURL))
    }

    private nonisolated static func read(
        rawText: String, fileURL: URL, usesMarkdown: Bool
    ) throws -> (NodeMarkdownDocument, NodeMarkdownFileMeta) {
        try usesMarkdown
            ? NodeMarkdownLabFileCodec.read(rawText, fileURL: fileURL)
            : read(rawText: rawText, fileTitleFallback: fileURL.deletingPathExtension().lastPathComponent)
    }

    nonisolated static func read(rawText: String, fileTitleFallback: String = "") -> (NodeMarkdownDocument, NodeMarkdownFileMeta) {
        let rows = parseCSVRows(rawText)
        if rows.isEmpty {
            return legacyFromPlainMarkdown(rawText, fileTitleFallback: fileTitleFallback)
        }

        let firstRow = rows[0].map { $0.lowercased() }
        let isNodeCSV = firstRow.count >= 3
            && firstRow[0] == "uuid"
            && firstRow[1] == "prefix"
            && firstRow[2] == "content"

        guard isNodeCSV else {
            return legacyFromPlainMarkdown(rawText, fileTitleFallback: fileTitleFallback)
        }

        var nodes: [NodeMarkdownNode] = []
        var metaMap: [String: String] = [:]
        let now = Date()

        for row in rows.dropFirst() {
            if row.isEmpty || row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                continue
            }
            if row.count > 1, row[0].hasPrefix("[META_") {
                metaMap[row[0]] = row[1]
                continue
            }

            let expanded = row + Array(repeating: "", count: max(0, 6 - row.count))
            let uuid = UUID(uuidString: expanded[0]) ?? UUID()
            let prefix = expanded[1]
            // U+FFFC只属于TextKit内存附件，绝不能进入领域文档。旧版本若曾把
            // 占位符写进CSV，在文件边界恢复后，新旧管线和导出共同得到干净源码。
            let content = NodeMarkdownLegacyAttachmentSourceRepair.repair(expanded[2])
            let sourceID = expanded[3]
            let sourceFile = expanded[4]
            let cache = expanded[5]
            let mtime = NodeMarkdownCacheCodec.decode(cache) ?? now
            let level = NodeMarkdownPrefixCodec.decode(prefix: prefix)
            let persistedSourceID = level == 3 ? sourceID : ""
            let persistedSourceFile = level == 3 ? sourceFile : ""
            let persistedCache = level == 3 ? (cache.isEmpty ? NodeMarkdownCacheCodec.encode(mtime: mtime) : cache) : ""

            nodes.append(
                NodeMarkdownNode(
                    id: uuid,
                    level: level,
                    text: content,
                    sourceID: persistedSourceID,
                    sourceFile: persistedSourceFile,
                    cache: persistedCache,
                    mtimeCache: mtime
                )
            )
        }

        if nodes.isEmpty {
            let defaultNow = Date()
            nodes = [
                NodeMarkdownNode(
                    level: 1,
                    text: "",
                    sourceID: "",
                    sourceFile: "",
                    cache: NodeMarkdownCacheCodec.encode(mtime: defaultNow),
                    mtimeCache: defaultNow
                )
            ]
        }

        let parsedType = (metaMap["[META_TYPE]"] ?? "nodemarkdown").lowercased()
        let normalizedType = (parsedType == "nodesmarkdown") ? "nodemarkdown" : parsedType
        let meta = NodeMarkdownFileMeta(
            id: metaMap["[META_ID]"] ?? UUID().uuidString,
            title: metaMap["[META_TITLE]"] ?? fileTitleFallback,
            template: metaMap["[META_TEMPLATE]"] ?? "nil",
            createdAt: metaMap["[META_CREATED]"] ?? ISO8601DateFormatter().string(from: Date()),
            type: normalizedType
        )
        return (NodeMarkdownDocument(nodes: nodes), meta)
    }

    nonisolated static func write(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, to fileURL: URL) throws {
        _ = try validatedWrite(document: document, meta: meta, to: fileURL)
    }

    nonisolated static func writeReturningDigest(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, to fileURL: URL) throws -> String {
        let data = try validatedWrite(document: document, meta: meta, to: fileURL)
        return TeachingCloudFileAccess.digest(data)
    }

    private nonisolated static func validatedWrite(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, to fileURL: URL) throws -> Data {
        try NodeMarkdownIdentityPolicy.validateForPersistence(document)
        return try serializeAndWrite(document: document, meta: meta, to: fileURL)
    }

    /// 已通过身份校验后的纯序列化+落盘，避免重复校验。
    private nonisolated static func serializeAndWrite(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, to fileURL: URL) throws -> Data {
        let data = Data(try serializeForFile(document: document, meta: meta, to: fileURL).utf8)
        TeachingDebugLogStore.append("file=\(fileURL.lastPathComponent) nodes=\(document.nodes.count) outputBytes=\(data.count) expectedDigestPresent=\(meta.diskDigest != nil)", category: "NodeMarkdown.WriteIntent", force: true)
        let expected = meta.diskPath == fileURL.standardizedFileURL.path ? meta.diskDigest : nil
        if try usesMarkdownLabFormat(fileURL) {
            try NodeMarkdownLabFileCodec.write(data, to: fileURL, expectedDigest: expected)
        } else {
            try TeachingCloudFileAccess.write(data, to: fileURL, expectedDigest: expected)
        }
        return data
    }

    /// 一次遍历完成「补齐H3来源 → 触摸脏H3 → 传播子节点时间戳 → 校验 → 序列化 → 原子写」。
    /// 纯计算与文件I/O，可在任意线程调用。
    nonisolated static func prepareAndWrite(
        document: NodeMarkdownDocument,
        meta: NodeMarkdownFileMeta,
        to fileURL: URL,
        comparedToDisk diskDocument: NodeMarkdownDocument?,
        restoreH3SourceLinksFromDisk: Bool
    ) throws -> NodeMarkdownPersistResult {
        var persistenceDocument = document
        var touchedH3IDs: Set<String> = []
        var restoredCount = 0

        if let diskDocument {
            if restoreH3SourceLinksFromDisk {
                restoredCount = persistenceDocument.restoreMissingH3SourceLinks(from: diskDocument)
            }
            touchedH3IDs = persistenceDocument.touchChangedH3Packages(comparedTo: diskDocument)
        }
        persistenceDocument.propagateChildMtimeToH3Roots()
        try NodeMarkdownIdentityPolicy.validateForPersistence(persistenceDocument)
        let data = try serializeAndWrite(document: persistenceDocument, meta: meta, to: fileURL)
        return NodeMarkdownPersistResult(
            document: persistenceDocument,
            touchedH3IDs: touchedH3IDs,
            restoredH3SourceLinkCount: restoredCount,
            diskDigest: TeachingCloudFileAccess.digest(data)
        )
    }

    /// 保存专用：串行队列内读盘一次并落盘，全部文件I/O与文档遍历都在后台执行。
    nonisolated static func persistToDiskAndPrepare(
        document: NodeMarkdownDocument,
        meta: NodeMarkdownFileMeta,
        to fileURL: URL
    ) async -> Result<NodeMarkdownPersistResult, Error> {
        let writeKey = TeachingCourseWriteCoordinator.key(forNotebookURL: fileURL)
        let workspace = ArchiveStorage.markdownLabWorkspace ?? (isMarkdownLabFile(fileURL) ? markdownLabRootURL : nil)
        await TeachingCourseWriteCoordinator.shared.acquire(key: writeKey)
        let result = await Task.detached(priority: .utility) { () -> Result<NodeMarkdownPersistResult, Error> in
            ArchiveStorage.$markdownLabWorkspace.withValue(workspace) {
                do {
                    _ = try usesMarkdownLabFormat(fileURL)
                    _ = NodeMarkdownImageResourceManager.restoreReferencedStashedImages(
                        currentDocument: document,
                        notebookFileURL: fileURL
                    )
                    let diskDocument: NodeMarkdownDocument?
                    if FileManager.default.fileExists(atPath: fileURL.path) {
                        diskDocument = try read(fileURL: fileURL).0
                    } else { diskDocument = nil }
                    let persist = try prepareAndWrite(
                        document: document,
                        meta: meta,
                        to: fileURL,
                        comparedToDisk: diskDocument,
                        restoreH3SourceLinksFromDisk: true
                    )
                    return .success(persist)
                } catch {
                    do {
                        let recovery = try serializeForFile(document: document, meta: meta, to: fileURL)
                        try TeachingCloudFileAccess.preserve(Data(recovery.utf8), original: fileURL, kind: "pending")
                        return .failure(error)
                    } catch let recoveryError {
                        return .failure(NSError(domain: "TeachingCloud", code: 3, userInfo: [NSLocalizedDescriptionKey:
                            "保存失败：\(error.localizedDescription)；恢复副本失败：\(recoveryError.localizedDescription)。请勿关闭页面。"]))
                    }
                }
            }
        }.value
        await TeachingCourseWriteCoordinator.shared.release(key: writeKey)
        return result
    }

    nonisolated static func serializeForFile(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, to fileURL: URL) throws -> String {
        try usesMarkdownLabFormat(fileURL)
            ? NodeMarkdownLabFileCodec.serialize(document: document, meta: meta)
            : serialize(document: document, meta: meta)
    }

    nonisolated static func serialize(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta) -> String {
        var lines: [String] = []
        lines.reserveCapacity(document.nodes.count + 8)
        lines.append(renderCSVRow(header))
        for node in document.nodes {
            lines.append(
                renderCSVRow([
                    node.id.uuidString,
                    NodeMarkdownPrefixCodec.encode(level: node.level),
                    NodeMarkdownLegacyAttachmentSourceRepair.repair(node.text),
                    node.persistenceSourceID,
                    node.persistenceSourceFile,
                    node.persistenceCache
                ])
            )
        }
        lines.append("")
        lines.append(renderCSVRow(["[META_ID]", meta.id]))
        lines.append(renderCSVRow(["[META_TITLE]", meta.title]))
        lines.append(renderCSVRow(["[META_TEMPLATE]", meta.template]))
        lines.append(renderCSVRow(["[META_CREATED]", meta.createdAt]))
        let rawType = meta.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let outputType = rawType.isEmpty ? "nodemarkdown" : rawType
        lines.append(renderCSVRow(["[META_TYPE]", outputType]))
        return lines.joined(separator: "\n")
    }

    private nonisolated static func legacyFromPlainMarkdown(_ text: String, fileTitleFallback: String) -> (NodeMarkdownDocument, NodeMarkdownFileMeta) {
        let now = Date()
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let nodes: [NodeMarkdownNode] = lines.isEmpty ? [
            NodeMarkdownNode(level: 1, text: "", cache: NodeMarkdownCacheCodec.encode(mtime: now), mtimeCache: now)
        ] : lines.map { line in
            let parsed = parseLegacyHeadingLine(
                NodeMarkdownLegacyAttachmentSourceRepair.repair(String(line))
            )
            return NodeMarkdownNode(
                level: parsed.level,
                text: parsed.text,
                sourceID: "",
                sourceFile: "",
                cache: NodeMarkdownCacheCodec.encode(mtime: now),
                mtimeCache: now
            )
        }
        return (
            NodeMarkdownDocument(nodes: nodes),
            NodeMarkdownFileMeta(title: fileTitleFallback, type: "nodemarkdown")
        )
    }

    private nonisolated static func parseLegacyHeadingLine(_ line: String) -> (level: Int, text: String) {
        guard !line.isEmpty else { return (1, "") }
        let chars = Array(line)
        var index = 0
        while index < chars.count, chars[index] == "#" {
            index += 1
        }
        guard index > 0, index <= 12 else {
            return (7, line)
        }
        guard index < chars.count, chars[index] == " " else {
            return (7, line)
        }
        let textStart = min(chars.count, index + 1)
        return (index, String(chars[textStart...]))
    }

    private nonisolated static func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        var index = 0

        while index < chars.count {
            let char = chars[index]
            if inQuotes {
                if char == "\"" {
                    if index + 1 < chars.count, chars[index + 1] == "\"" {
                        currentField.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(char)
                }
            } else {
                switch char {
                case "\"":
                    inQuotes = true
                case ",":
                    currentRow.append(currentField)
                    currentField = ""
                case "\n":
                    currentRow.append(currentField)
                    rows.append(currentRow)
                    currentRow = []
                    currentField = ""
                default:
                    currentField.append(char)
                }
            }
            index += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }
        return rows
    }

    private static func renderCSVRow(_ fields: [String]) -> String {
        fields.map { field in
            if field.contains(",") || field.contains("\"") || field.contains("\n") {
                let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\""
            }
            return field
        }
        .joined(separator: ",")
    }
}

// MARK: - NodeMarkdown解析器兼容层 - v2 - 保留旧调用入口并转发到文件协议管理器
enum NodeMarkdownParser {
    static func parse(_ text: String, now: Date = Date()) -> NodeMarkdownDocument {
        let parsed = NodeMarkdownFileManager.read(rawText: text)
        return parsed.0
    }

    static func serialize(_ document: NodeMarkdownDocument) -> String {
        NodeMarkdownFileManager.serialize(document: document, meta: NodeMarkdownFileMeta())
    }
}

// MARK: - NodeMarkdown缓存记录 - v1 - 以层级文本位置组合键映射mtimeCache
struct NodeMarkdownCacheRecord: Codable, Hashable {
    var level: Int
    var text: String
    var occurrence: Int
    var mtime: Date
}

// MARK: - NodeMarkdown缓存存储 - v1 - 持久化节点mtimeCache并在重载时回填
enum NodeMarkdownCacheStore {
    static func loadMtimeMap(for documentURL: URL) -> [NodeMarkdownCacheRecord] {
        guard let data = try? Data(contentsOf: cacheURL(for: documentURL)) else { return [] }
        return (try? JSONDecoder().decode([NodeMarkdownCacheRecord].self, from: data)) ?? []
    }

    static func saveMtimeMap(_ records: [NodeMarkdownCacheRecord], for documentURL: URL) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: cacheURL(for: documentURL), options: .atomic)
    }

    static func applyCache(_ records: [NodeMarkdownCacheRecord], to document: inout NodeMarkdownDocument) {
        guard !records.isEmpty else { return }
        var cacheBuckets: [String: [NodeMarkdownCacheRecord]] = [:]
        for record in records {
            let key = "\(record.level)|\(record.text)"
            cacheBuckets[key, default: []].append(record)
        }
        for (key, value) in cacheBuckets {
            cacheBuckets[key] = value.sorted { $0.occurrence < $1.occurrence }
        }

        var seenOccurrences: [String: Int] = [:]
        for index in document.nodes.indices {
            let node = document.nodes[index]
            let key = "\(node.level)|\(node.text)"
            let occurrence = seenOccurrences[key, default: 0]
            seenOccurrences[key] = occurrence + 1
            if let recordsForKey = cacheBuckets[key],
               let matched = recordsForKey.first(where: { $0.occurrence == occurrence }) {
                document.nodes[index].mtimeCache = matched.mtime
            }
        }
    }

    static func buildCacheRecords(from document: NodeMarkdownDocument) -> [NodeMarkdownCacheRecord] {
        var seenOccurrences: [String: Int] = [:]
        var records: [NodeMarkdownCacheRecord] = []
        records.reserveCapacity(document.nodes.count)

        for node in document.nodes {
            let key = "\(node.level)|\(node.text)"
            let occurrence = seenOccurrences[key, default: 0]
            seenOccurrences[key] = occurrence + 1
            records.append(
                NodeMarkdownCacheRecord(
                    level: node.level,
                    text: node.text,
                    occurrence: occurrence,
                    mtime: node.mtimeCache
                )
            )
        }
        return records
    }

    private static func cacheURL(for documentURL: URL) -> URL {
        let fileName = documentURL.lastPathComponent + ".nodecache.json"
        let parent = documentURL.deletingLastPathComponent()
        return parent.appendingPathComponent(fileName, isDirectory: false)
    }
}
