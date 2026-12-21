import Foundation
import Markdown

/// An ordinary Markdown document with optional identity comments on its top-level H3 sections.
nonisolated struct TeachingMarkdownLabDocument {
    struct Source: Hashable {
        let path: String
        let id: UUID
    }

    struct Package: Identifiable {
        let id: UUID?
        let title: String
        let source: Source?
        let range: NSRange
        fileprivate let headingLine: NSRange
        fileprivate let headingLineIndex: Int
        fileprivate let metadataLine: NSRange?
    }

    enum DocumentError: LocalizedError {
        case invalidMetadata(line: Int)
        case duplicateID(UUID)
        case missingPackage(UUID)
        case linkedSourcePackage(UUID)
        case invalidSourcePath(String)
        case invalidInsertion
        case protectedHeading(String)

        var errorDescription: String? {
            switch self {
            case .invalidMetadata(let line):
                "第 \(line) 行的 H3 标记无效。标记应紧跟题目标题。"
            case .duplicateID(let id):
                "题目 UUID 已重复或被其他题目使用：\(id.uuidString)。"
            case .missingPackage(let id):
                "教案中找不到题目：\(id.uuidString)。"
            case .linkedSourcePackage(let id):
                "所选题目已经引用其他教案：\(id.uuidString)。"
            case .invalidSourcePath(let path):
                "教案来源须使用相对路径：\(path)。"
            case .invalidInsertion:
                "当前插入位置无法容纳新的独立 H3 题目，请检查未结束的代码块等结构。"
            case .protectedHeading(let title):
                "「\(title)」已入库。请保留它的三级标题，再保存。"
            }
        }
    }

    var editorText: String {
        let visible = NSMutableString(string: source)
        for package in packages.reversed() {
            if let line = package.metadataLine { visible.deleteCharacters(in: line) }
        }
        return visible as String
    }

    /// 1-based line numbers of protected (registered) H3 headings in `editorText`.
    var protectedH3EditorLines: Set<Int> {
        var lines = Set<Int>()
        var hiddenBefore = 0
        for package in packages {
            if package.id != nil {
                lines.insert(package.headingLineIndex + 1 - hiddenBefore)
            }
            if package.metadataLine != nil {
                hiddenBefore += 1
            }
        }
        return lines
    }

    func registeredPackage(atEditorLine line: Int) -> Package? {
        var hidden = 0
        for package in packages {
            if package.headingLineIndex + 1 - hidden == line {
                return package.id == nil ? nil : package
            }
            if package.metadataLine != nil { hidden += 1 }
        }
        return nil
    }

    func protectedH3EditorLines(in currentEditorText: String) -> Set<Int> {
        if currentEditorText == editorText { return protectedH3EditorLines }
        if let updated = try? storingEditorText(currentEditorText) {
            return updated.protectedH3EditorLines
        }
        return protectedH3EditorLines
    }

    /// The insertion point and any replaced text must stay below the heading of one registered H3.
    func permitsImageInsertion(in text: String, replacing range: NSRange, with pastedText: String? = nil) -> Bool {
        guard let packageID = registeredImagePackage(in: text, range: range) else { return false }
        guard let pastedText else { return true }
        let tokens = NodeMarkdownImageResourceManager.parseImageTokens(in: pastedText)
        guard !tokens.isEmpty else { return true }
        let updated = (text as NSString).replacingCharacters(in: range, with: pastedText)
        return tokens.allSatisfy { token in
            let insertion = NSRange(location: range.location + token.sourceRange.location, length: token.sourceRange.length)
            return registeredImagePackage(in: updated, range: insertion) == packageID
        }
    }

    private func registeredImagePackage(in text: String, range: NSRange) -> UUID? {
        let source = text as NSString
        guard range.location >= 0, range.location <= source.length,
              range.length >= 0, range.length <= source.length - range.location,
              let draft = try? Self(source: text),
              let packageIndex = draft.packages.firstIndex(where: { package in
                  let headingEnd = NSMaxRange(package.headingLine)
                  let packageEnd = NSMaxRange(package.range)
                  let headingLine = source.substring(with: package.headingLine)
                  guard Self.trailingLineEnding(in: headingLine) != nil,
                        range.location >= headingEnd else { return false }
                  return NSMaxRange(range) < packageEnd
                      || (packageEnd == source.length && NSMaxRange(range) == packageEnd)
              }) else { return nil }
        let package = draft.packages[packageIndex]
        if let id = package.id, packages.contains(where: { $0.id == id }) { return id }
        let matches = try? matchIdentities(in: draft, text: text)
        return matches?.identities[packageIndex]?.id
    }

    func linkedH3Headings(in text: String) throws -> [Int: Source] {
        let draft = try Self(source: text)
        let matches = try matchIdentities(in: draft, text: text)
        return Dictionary(uniqueKeysWithValues: draft.packages.indices.compactMap { index in
            matches.identities[index]?.source.map { (draft.packages[index].headingLine.location, $0) }
        })
    }

    func linkedSource(atH3EditorLine line: Int, in text: String) throws -> Source? {
        let lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line - 1) else { return nil }
        let offset = lines.prefix(line - 1).reduce(0) { $0 + $1.utf16.count + 1 }
        return try linkedH3Headings(in: text)[offset]
    }

    /// Reattach identities only when the heading or package can be matched unambiguously.
    func storingEditorText(_ text: String) throws -> Self {
        if text == editorText { return self }
        let draft = try Self(source: text)
        let (identities, unmatched) = try matchIdentities(in: draft, text: text)
        if let protected = unmatched.first {
            throw DocumentError.protectedHeading(protected.title)
        }

        let output = NSMutableString(string: text)
        let fallback = Self.preferredLineEnding(in: output)
        for index in draft.packages.indices.reversed() where draft.packages[index].id == nil {
            let heading = draft.packages[index].headingLine
            let ending = Self.trailingLineEnding(in: output.substring(with: heading))
            guard let identity = identities[index], let id = identity.id else { continue }
            let comment = Self.comment(id: id, source: identity.source)
            output.insert(ending.map { comment + $0 } ?? fallback + comment, at: NSMaxRange(heading))
        }
        return try Self(source: output as String)
    }

    /// Removes entire H3 packages whose heading was deleted, returning both the cleaned document and removed source UUIDs.
    func removingPackagesMissingHeadingWithSourceIDs(
        from previousEditorText: String,
        editedText: String
    ) throws -> (cleaned: Self, removedSourceIDs: Set<UUID>)? {
        let baseline = try storingEditorText(previousEditorText)
        let draft = try Self(source: editedText)
        let (_, unmatched) = try baseline.matchIdentities(in: draft, text: editedText)
        let removedIDs = Set(unmatched.compactMap(\.id))
        guard !removedIDs.isEmpty else { return nil }

        let removedSourceIDs = Set(unmatched.compactMap { $0.source?.id })
        let output = NSMutableString(string: baseline.source)
        for package in baseline.packages.reversed() where package.id.map(removedIDs.contains) == true {
            output.deleteCharacters(in: package.range)
        }
        return (try Self(source: output as String), removedSourceIDs)
    }

    /// Removes entire H3 packages whose heading was deleted in lesson-notebook mode.
    func removingPackagesMissingHeading(from previousEditorText: String, editedText: String) throws -> Self? {
        try removingPackagesMissingHeadingWithSourceIDs(from: previousEditorText, editedText: editedText)?.cleaned
    }

    private func matchIdentities(in draft: Self, text: String) throws -> (identities: [Int: Package], unmatched: [Package]) {
        let prior = packages.filter { $0.id != nil }
        var remaining = Set(draft.packages.indices.filter { draft.packages[$0].id == nil })
        var identities: [Int: Package] = [:]
        var unmatched: [Package] = []
        let priorCounts = Dictionary(grouping: prior, by: \.title)
        let titles = Dictionary(grouping: draft.packages.indices, by: { draft.packages[$0].title })
        for old in prior {
            if priorCounts[old.title]?.count == 1, let matches = titles[old.title],
               matches.count == 1, let index = matches.first, remaining.remove(index) != nil {
                identities[index] = old
            } else {
                unmatched.append(old)
            }
        }
        // Enter on a registered H3 moves its title suffix into a new first H4.
        // Match the exact original package after reversing that one split.
        func packageText(_ package: Package, in source: String, undoHeadingSplit: Bool) -> String? {
            let text = source as NSString
            let heading = text.substring(with: package.headingLine)
            let bodyStart = NSMaxRange(package.metadataLine ?? package.headingLine)
            guard undoHeadingSplit else {
                let body = text.substring(with: NSRange(location: bodyStart, length: NSMaxRange(package.range) - bodyStart))
                return (heading + body).trimmingCharacters(in: .newlines)
            }
            let prefix = "#### "
            guard let ending = Self.trailingLineEnding(in: heading),
                  bodyStart + prefix.utf16.count < NSMaxRange(package.range),
                  text.substring(with: NSRange(location: bodyStart, length: prefix.utf16.count)) == prefix else { return nil }
            let firstBodyLine = text.lineRange(for: NSRange(location: bodyStart, length: 0))
            let suffixStart = bodyStart + prefix.utf16.count
            let suffix = text.substring(with: NSRange(location: suffixStart, length: NSMaxRange(firstBodyLine) - suffixStart))
            guard !suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let tail = text.substring(with: NSRange(location: suffixStart, length: NSMaxRange(package.range) - suffixStart))
            return (String(heading.dropLast(ending.count)) + tail).trimmingCharacters(in: .newlines)
        }
        if !unmatched.isEmpty {
            let originals = Dictionary(grouping: unmatched, by: { packageText($0, in: source, undoHeadingSplit: false) })
            let splits = Dictionary(grouping: remaining.compactMap { index in
                packageText(draft.packages[index], in: text, undoHeadingSplit: true).map { (index, $0) }
            }, by: { $0.1 })
            unmatched.removeAll { old in
                guard let key = packageText(old, in: source, undoHeadingSplit: false),
                      originals[key]?.count == 1, let matches = splits[key], matches.count == 1,
                      let index = matches.first?.0, remaining.remove(index) != nil else { return false }
                identities[index] = old
                return true
            }
        }
        func body(_ package: Package, in source: String) -> String {
            let start = NSMaxRange(package.metadataLine ?? package.headingLine)
            return (source as NSString).substring(with: NSRange(location: start, length: NSMaxRange(package.range) - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let oldBodies = Dictionary(grouping: unmatched, by: { body($0, in: source) })
        let newBodies = Dictionary(grouping: remaining, by: { body(draft.packages[$0], in: text) })
        unmatched.removeAll { old in
            let key = body(old, in: source)
            guard !key.isEmpty, oldBodies[key]?.count == 1, let matches = newBodies[key],
                  matches.count == 1, let index = matches.first, remaining.remove(index) != nil else { return false }
            identities[index] = old
            return true
        }
        let oldTitles = Dictionary(grouping: unmatched, by: \.title)
        let newTitles = Dictionary(grouping: remaining.sorted(), by: { draft.packages[$0].title })
        for (title, originals) in oldTitles {
            guard let positions = newTitles[title], positions.count == originals.count else { continue }
            for (original, position) in zip(originals, positions) {
                identities[position] = original
                remaining.remove(position)
            }
        }
        let assignedIDs = Set(identities.values.compactMap(\.id))
        unmatched.removeAll { $0.id.map(assignedIDs.contains) == true }
        if packages.count == draft.packages.count, unmatched.count == 1, remaining.count == 1,
           let old = unmatched.first, let index = remaining.first,
           let formerIndex = packages.firstIndex(where: { $0.id == old.id }) {
            let projected = try Self(source: editorText)
            if projected.packages[formerIndex].headingLine.location == draft.packages[index].headingLine.location {
                identities[index] = old
                unmatched.removeAll()
            }
        }
        return (identities, unmatched)
    }

    private struct Metadata {
        let id: UUID
        let source: Source?
        let line: NSRange
    }

    private static let marker = "ateaching-h3:"
    private static let commentPattern = try! NSRegularExpression(
        pattern: #"(?m)^ {0,3}<!--[\t ]*ateaching-h3\b[^\r\n]*"#
    )

    private static let headingPattern = try! NSRegularExpression(pattern: #"(?m)^ {0,3}###(?=[\t ]|$)"#)

    static func possibleH3Count(in text: String) -> Int {
        headingPattern.numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    let source: String
    let packages: [Package]

    init(source: String) throws {
        self.source = source
        let text = source as NSString
        let syntax = NormalMarkdownSyntax.parse(Self.parsingInput(for: source))
        let topLevelOffsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        let headings = syntax.headings.filter { $0.level <= 3 && topLevelOffsets.contains($0.offset) }
        let records = try Self.metadata(in: text, syntax: syntax)
        var unmatched = records
        var seenIDs = Set<UUID>()
        var packages: [Package] = []

        for (index, heading) in headings.enumerated() where heading.level == 3 {
            let headingLine = text.lineRange(for: NSRange(location: heading.offset, length: 0))
            let nextHeading = headings.dropFirst(index + 1).first.map {
                text.lineRange(for: NSRange(location: $0.offset, length: 0)).location
            } ?? text.length
            let record = unmatched.removeValue(forKey: NSMaxRange(headingLine))
            if let record, !seenIDs.insert(record.id).inserted {
                throw DocumentError.duplicateID(record.id)
            }
            packages.append(Package(
                id: record?.id,
                title: heading.title,
                source: record?.source,
                range: NSRange(location: headingLine.location, length: nextHeading - headingLine.location),
                headingLine: headingLine,
                headingLineIndex: syntax.lineIndex(at: headingLine.location),
                metadataLine: record?.line
            ))
        }

        if let orphan = unmatched.keys.min() {
            throw DocumentError.invalidMetadata(line: syntax.lineIndex(at: orphan) + 1)
        }
        self.packages = packages
    }

    /// Leaves existing text unchanged except for insertion of missing H3 identity comments.
    func assigningMissingIDs() throws -> String {
        guard packages.contains(where: { $0.id == nil }) else { return source }
        let text = NSMutableString(string: source)
        let fallbackEnding = Self.preferredLineEnding(in: text)
        for package in packages.reversed() where package.id == nil && !package.title.isEmpty {
            let offset = NSMaxRange(package.headingLine)
            let ending = Self.trailingLineEnding(in: text.substring(with: package.headingLine))
            let comment = Self.comment(id: UUID(), source: nil)
            text.insert(ending.map { comment + $0 } ?? fallbackEnding + comment, at: offset)
        }
        let assigned = text as String
        _ = try Self(source: assigned)
        return assigned
    }

    /// Builds standard `ChecklistTemplateRow` entries (reusing NodeMarkdown's 6-column format)
    /// containing H1/H2 chapter positions and registered H3 package UUIDs.
    func checklistRows(sourcePath: String, completedIDs: Set<UUID>) -> [ChecklistTemplateRow] {
        let syntax = NormalMarkdownSyntax.parse(Self.parsingInput(for: source))
        let topLevelOffsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        let headings = syntax.headings.filter { $0.level <= 3 && topLevelOffsets.contains($0.offset) }
        let packageByOffset = Dictionary(
            uniqueKeysWithValues: packages.map { ($0.headingLine.location, $0) }
        )
        let text = source as NSString
        var rows: [ChecklistTemplateRow] = []
        var sectionIndex = 0
        for heading in headings {
            let lineStart = text.lineRange(for: NSRange(location: heading.offset, length: 0)).location
            if heading.level == 1 || heading.level == 2 {
                sectionIndex += 1
                rows.append(ChecklistTemplateRow(
                    id: "section-\(heading.level)-\(sectionIndex)",
                    task: heading.title,
                    level: heading.level,
                    status: 0,
                    sourceFile: sourcePath,
                    sourceID: ""
                ))
            } else if heading.level == 3,
                      let package = packageByOffset[lineStart],
                      let id = package.id {
                rows.append(ChecklistTemplateRow(
                    id: id.uuidString,
                    task: package.title,
                    level: 3,
                    status: completedIDs.contains(id) ? 1 : 0,
                    sourceFile: sourcePath,
                    sourceID: id.uuidString
                ))
            }
        }
        return rows
    }

    /// Rebuilds the notebook by pulling the latest H3 package content from the central lesson plan,
    /// and removes H3 packages whose source UUID no longer exists in the lesson plan.
    func rebuildingFromPlan(
        _ plan: TeachingMarkdownLabDocument,
        sourcePath: String
    ) throws -> (document: TeachingMarkdownLabDocument, updatedCount: Int, removedCount: Int) {
        let planByID = Dictionary(
            uniqueKeysWithValues: plan.packages.compactMap { pkg -> (UUID, Package)? in
                guard let id = pkg.id else { return nil }
                return (id, pkg)
            }
        )
        let planText = plan.source as NSString
        let output = NSMutableString(string: source)
        let fallbackEnding = Self.preferredLineEnding(in: output)
        var updatedCount = 0
        var removedCount = 0

        for package in packages.reversed() {
            guard let id = package.id,
                  let src = package.source,
                  src.path == sourcePath else { continue }
            guard let latest = planByID[src.id] else {
                output.deleteCharacters(in: package.range)
                removedCount += 1
                continue
            }
            let heading = planText.substring(with: latest.headingLine)
            let bodyStart = NSMaxRange(latest.metadataLine ?? latest.headingLine)
            let body = planText.substring(with: NSRange(location: bodyStart, length: NSMaxRange(latest.range) - bodyStart))
            let ending = Self.trailingLineEnding(in: heading)
            let comment = Self.comment(id: id, source: src)
            let rebuilt = heading + (ending.map { comment + $0 } ?? fallbackEnding + comment) + body
            let current = output.substring(with: package.range)
            if rebuilt != current {
                output.replaceCharacters(in: package.range, with: rebuilt)
                updatedCount += 1
            }
        }

        let finalSource = output as String
        if finalSource == source { return (self, 0, 0) }
        return (try Self(source: finalSource), updatedCount, removedCount)
    }

    struct InsertionNode: Identifiable, Equatable {
        let id: Int
        let level: Int
        let title: String
    }

    var insertionNodes: [InsertionNode] {
        topLevelInsertionHeadings.enumerated().map { index, heading in
            InsertionNode(id: index, level: heading.level, title: heading.title)
        }
    }

    private var topLevelInsertionHeadings: [NormalMarkdownSyntax.HeadingInfo] {
        let syntax = NormalMarkdownSyntax.parse(Self.parsingInput(for: source))
        let offsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        return syntax.headings.filter { (1...3).contains($0.level) && offsets.contains($0.offset) }
    }

    /// Returns top-level H1/H2 headings in document order for chapter-targeted insertion.
    var sectionHeadings: [(level: Int, title: String)] {
        let syntax = NormalMarkdownSyntax.parse(Self.parsingInput(for: source))
        let topLevelOffsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        return syntax.headings
            .filter { ($0.level == 1 || $0.level == 2) && topLevelOffsets.contains($0.offset) }
            .map { ($0.level, $0.title) }
    }

    /// Returns the UTF-16 offset at the end of the section headed by `title` (before the next heading of equal or higher level).
    func insertionOffset(afterHeadingTitle title: String) -> Int? {
        let syntax = NormalMarkdownSyntax.parse(Self.parsingInput(for: source))
        let topLevelOffsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        let headings = syntax.headings.filter { ($0.level == 1 || $0.level == 2) && topLevelOffsets.contains($0.offset) }
        guard let targetIndex = headings.firstIndex(where: { $0.title == title }) else { return nil }
        let targetLevel = headings[targetIndex].level
        let text = source as NSString
        for next in headings.dropFirst(targetIndex + 1) where next.level <= targetLevel {
            return text.lineRange(for: NSRange(location: next.offset, length: 0)).location
        }
        return text.length
    }

    /// Inserts a raw H3 package block at the end of the specified H1/H2 section (or document end when `afterHeadingTitle` is nil).
    func insertingRawPackage(
        _ rawPackage: String, afterHeadingTitle: String? = nil, afterNode: InsertionNode? = nil
    ) throws -> String {
        let text = source as NSString
        let offset: Int
        if let afterNode {
            let headings = topLevelInsertionHeadings
            guard headings.indices.contains(afterNode.id),
                  headings[afterNode.id].level == afterNode.level,
                  headings[afterNode.id].title == afterNode.title else { throw DocumentError.invalidInsertion }
            let next = afterNode.id + 1
            offset = headings.indices.contains(next)
                ? text.lineRange(for: NSRange(location: headings[next].offset, length: 0)).location : text.length
        } else {
            offset = afterHeadingTitle.flatMap { insertionOffset(afterHeadingTitle: $0) } ?? text.length
        }
        let prefix = text.substring(to: offset)
        let suffix = text.substring(from: offset)
        let sepBefore = Self.appendSeparator(for: prefix)
        let sepAfter = suffix.isEmpty ? "" : Self.appendSeparator(for: rawPackage)
        let result = prefix + sepBefore + rawPackage + sepAfter + suffix
        let verified = try Self(source: result)
        guard verified.packages.count == packages.count + 1 else { throw DocumentError.invalidInsertion }
        return result
    }

    func movingPackage(_ sourceID: UUID, relativeTo targetID: UUID) throws -> Self {
        guard let moving = packages.first(where: { $0.id == sourceID }) else {
            throw DocumentError.missingPackage(sourceID)
        }
        guard let target = packages.first(where: { $0.id == targetID }) else {
            throw DocumentError.missingPackage(targetID)
        }
        return try movingSection(from: moving.headingLine.location, relativeTo: target.headingLine.location, inEditorText: false)
    }

    func movingSection(from sourceOffset: Int, relativeTo targetOffset: Int, inEditorText: Bool) throws -> Self {
        let original = Self.sectionBoundaries(in: source)
        let visible = inEditorText ? Self.sectionBoundaries(in: editorText) : original
        guard visible.count == original.count,
              let from = visible.firstIndex(where: { $0.offset == sourceOffset }),
              let target = visible.firstIndex(where: { $0.offset == targetOffset }),
              original[from].level == original[target].level else {
            throw DocumentError.invalidInsertion
        }
        let moved = try Self.reorderingSections(in: source, boundaries: original, from: from, target: target)
        let document = try Self(source: moved)
        guard Set(document.packages.compactMap(\.id)) == Set(packages.compactMap(\.id)) else {
            throw DocumentError.invalidInsertion
        }
        return document
    }

    static func reorderingSections(in text: String, from sourceOffset: Int, relativeTo targetOffset: Int) throws -> String {
        let boundaries = sectionBoundaries(in: text)
        guard let from = boundaries.firstIndex(where: { $0.offset == sourceOffset }),
              let target = boundaries.firstIndex(where: { $0.offset == targetOffset }) else {
            throw DocumentError.invalidInsertion
        }
        return try reorderingSections(in: text, boundaries: boundaries, from: from, target: target)
    }

    private static func sectionBoundaries(in text: String) -> [(offset: Int, level: Int, title: String)] {
        let syntax = NormalMarkdownSyntax.parse(parsingInput(for: text))
        let offsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        let source = text as NSString
        return syntax.headings.filter { offsets.contains($0.offset) }.map {
            (source.lineRange(for: NSRange(location: $0.offset, length: 0)).location, $0.level, $0.title)
        }
    }

    private static func reorderingSections(
        in text: String, boundaries: [(offset: Int, level: Int, title: String)], from: Int, target: Int
    ) throws -> String {
        guard from != target else { return text }
        let level = boundaries[from].level
        guard boundaries[target].level == level else { throw DocumentError.invalidInsertion }

        let source = text as NSString
        func endIndex(after index: Int) -> Int {
            boundaries.indices.dropFirst(index + 1).first { boundaries[$0].level <= level } ?? boundaries.count
        }
        func offset(at index: Int) -> Int {
            index == boundaries.count ? source.length : boundaries[index].offset
        }
        let end = endIndex(after: from)
        let destination = endIndex(after: target)
        guard destination != from else { return text }
        let range = NSRange(location: offset(at: from), length: offset(at: end) - offset(at: from))
        let unaffected = NSMutableString(string: text)
        let section = source.substring(with: range)
        unaffected.deleteCharacters(in: range)
        let adjusted = offset(at: destination) - (destination > from ? range.length : 0)
        let prefix = unaffected.substring(to: adjusted)
        let suffix = unaffected.substring(from: adjusted)
        let moved = prefix + appendSeparator(for: prefix) + section + (suffix.isEmpty ? "" : appendSeparator(for: section)) + suffix

        var expected = Array(boundaries[..<from]) + Array(boundaries[end...])
        expected.insert(contentsOf: boundaries[from..<end], at: destination - (destination > from ? end - from : 0))
        let actual = sectionBoundaries(in: moved)
        guard actual.elementsEqual(expected, by: { $0.level == $1.level && $0.title == $1.title }) else {
            throw DocumentError.invalidInsertion
        }
        return moved
    }

    /// Removes a package by UUID and returns the updated source along with the removed raw package text.
    func removingPackage(id: UUID) throws -> (source: String, rawPackage: String) {
        guard let package = packages.first(where: { $0.id == id }) else {
            throw DocumentError.missingPackage(id)
        }
        let whole = NSMutableString(string: source)
        let raw = whole.substring(with: package.range)
        whole.deleteCharacters(in: package.range)
        return (whole as String, raw)
    }

    /// Relinks any package in this notebook referencing `(fromPath, id)` to `(toPath, id)`.
    func relinkingSource(id: UUID, fromPath: String, toPath: String) throws -> String {
        guard Self.isRelativeSourcePath(toPath) else { throw DocumentError.invalidSourcePath(toPath) }
        let output = NSMutableString(string: source)
        var changed = false
        for package in packages.reversed() {
            guard package.source?.path == fromPath,
                  package.source?.id == id,
                  let metadataLine = package.metadataLine else { continue }
            let ending = Self.trailingLineEnding(in: output.substring(with: metadataLine)) ?? ""
            let replacement = Self.comment(id: id, source: Source(path: toPath, id: id)) + ending
            output.replaceCharacters(in: metadataLine, with: replacement)
            changed = true
        }
        guard changed else { return source }
        return try Self(source: output as String).source
    }

    /// Adds source packages in selection order. An existing exact source link is a no-op.
    /// The optional editor line is 1-based and excludes hidden package metadata.
    func inserting(
        packageIDs: [UUID],
        from plan: Self,
        sourcePath: String,
        afterEditorLine: Int? = nil,
        rebase: (String) throws -> String = { $0 }
    ) throws -> String {
        guard Self.isRelativeSourcePath(sourcePath) else { throw DocumentError.invalidSourcePath(sourcePath) }
        let sourcePackages = Self.indexedPackages(plan.packages)
        let notebookPackages = Self.indexedPackages(packages)
        var selected = Set<UUID>()
        var inserted: [Source] = []
        var segments: [String] = []
        let planText = plan.source as NSString

        for packageID in packageIDs where selected.insert(packageID).inserted {
            guard let package = sourcePackages[packageID],
                  let metadataLine = package.metadataLine else { throw DocumentError.missingPackage(packageID) }
            guard package.source == nil else { throw DocumentError.linkedSourcePackage(packageID) }

            let link = Source(path: sourcePath, id: packageID)
            if let existing = notebookPackages[packageID] {
                guard existing.source == link else { throw DocumentError.duplicateID(packageID) }
                continue
            }

            let raw = planText.substring(with: package.range)
            let copy = NSMutableString(string: raw)
            let localMarker = NSRange(location: metadataLine.location - package.range.location, length: metadataLine.length)
            let markerEnding = Self.trailingLineEnding(in: copy.substring(with: localMarker)) ?? ""
            copy.replaceCharacters(in: localMarker, with: Self.comment(id: packageID, source: link) + markerEnding)
            if let previous = segments.last {
                segments.append(Self.appendSeparator(for: previous))
            }
            segments.append(copy as String)
            inserted.append(link)
        }

        guard !inserted.isEmpty else { return source }
        let rebased = try rebase(segments.joined())
        let result: String
        if let afterEditorLine {
            let offset = classroomInsertionOffset(editorLine: afterEditorLine)
            let nsSource = source as NSString
            let prefix = nsSource.substring(to: offset)
            let suffix = nsSource.substring(from: offset)
            let sepBefore = Self.appendSeparator(for: prefix)
            let sepAfter = suffix.isEmpty ? "" : Self.appendSeparator(for: rebased)
            result = prefix + sepBefore + rebased + sepAfter + suffix
            let verified = try Self(source: result)
            let verifiedSources = Set(verified.packages.compactMap(\.source))
            guard verified.packages.count == packages.count + inserted.count,
                  inserted.allSatisfy({ verifiedSources.contains($0) }) else {
                throw DocumentError.invalidInsertion
            }
        } else {
            result = source + Self.appendSeparator(for: source) + rebased
            let verified = try Self(source: result)
            guard verified.packages.suffix(inserted.count).map(\.source) == inserted.map(Optional.some) else {
                throw DocumentError.invalidInsertion
            }
        }
        return result
    }

    private func classroomInsertionOffset(editorLine: Int) -> Int {
        let stored = source as NSString
        let visible = editorText as NSString
        guard editorLine > 0 else { return stored.length }
        var offset = 0
        for _ in 1..<editorLine {
            guard offset < visible.length else { return stored.length }
            offset = NSMaxRange(visible.lineRange(for: NSRange(location: offset, length: 0)))
        }
        let visibleHeadings = Self.sectionBoundaries(in: editorText).filter { $0.level <= 3 }
        let headings = topLevelInsertionHeadings
        guard visibleHeadings.count == headings.count,
              let index = visibleHeadings.lastIndex(where: { $0.offset <= offset }),
              visibleHeadings[index].level == headings[index].level else { return stored.length }
        let heading = headings[index]
        if heading.level == 3 {
            return packages.first(where: { NSLocationInRange(heading.offset, $0.headingLine) }).map { NSMaxRange($0.range) }
                ?? stored.length
        }
        // H1/H2 match NodeMarkdown: insert after the heading, before its existing child rows.
        let syntax = NormalMarkdownSyntax.parse(Self.parsingInput(for: source))
        let end = syntax.units.first(where: { $0.kind == .heading && $0.range.location == heading.offset })
            .map { NSMaxRange($0.range) } ?? (heading.offset + 1)
        return NSMaxRange(stored.lineRange(for: NSRange(location: min(stored.length - 1, end - 1), length: 0)))
    }

    private static func indexedPackages(_ packages: [Package]) -> [UUID: Package] {
        Dictionary(uniqueKeysWithValues: packages.compactMap { package in package.id.map { ($0, package) } })
    }

    struct Update {
        enum ConflictResolution: String, CaseIterable, Identifiable {
            case useNotebook = "采用笔记"
            case usePlan = "采用母本"
            case skip = "仅清标记"
            var id: String { rawValue }
        }

        struct Item: Identifiable {
            let id: Int
            let title: String
            let isNew: Bool
        }

        let notebook: TeachingMarkdownLabDocument
        let plan: TeachingMarkdownLabDocument
        let notebookURL: URL
        let planURL: URL
        let sourcePath: String
        let items: [Item]

        static func packageBaseline(for document: TeachingMarkdownLabDocument) -> [UUID: String] {
            var baseline: [UUID: String] = [:]
            for package in document.packages {
                let key = package.source?.id ?? package.id
                if let key {
                    baseline[key] = normalizedPackageText(document.visiblePackage(package))
                }
            }
            return baseline
        }

        static func pendingKinds(in document: TeachingMarkdownLabDocument, baseline: [UUID: String]) -> (linked: Bool, unlinked: Bool) {
            var linked = false
            var unlinked = false
            for package in document.packages {
                if let link = package.source {
                    if !linked && baseline[link.id] != normalizedPackageText(document.visiblePackage(package)) {
                        linked = true
                    }
                } else if !unlinked && !package.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    unlinked = package.id.map { baseline[$0] != normalizedPackageText(document.visiblePackage(package)) } ?? true
                }
                if linked && unlinked { break }
            }
            return (linked, unlinked)
        }

        static func hasPendingPackages(in document: TeachingMarkdownLabDocument, baseline: [UUID: String]) -> Bool {
            document.packages.contains { package in
                let key = package.source?.id ?? package.id
                if package.source == nil && package.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
                guard let key else { return true }
                return baseline[key] != normalizedPackageText(document.visiblePackage(package))
            }
        }

        static func prepareClassroomUpdate(
            notebook: TeachingMarkdownLabDocument, notebookURL: URL,
            chapters: [(url: URL, sourcePath: String)], defaultPlan: URL,
            baseline: [UUID: String], readPlan: (URL) throws -> TeachingMarkdownLabDocument
        ) throws -> Self? {
            guard hasPendingPackages(in: notebook, baseline: baseline) else { return nil }
            let current = packageBaseline(for: notebook)
            let dirtyPaths = notebook.packages.compactMap { package -> String? in
                guard let link = package.source, current[link.id] != baseline[link.id] else { return nil }
                return link.path
            }
            var checked = Set<String>()
            for path in dirtyPaths where !checked.contains(path) {
                let exact = chapters.filter { $0.sourcePath == path }
                let matches = exact.isEmpty ? chapters.filter { "教案/\(TeachingMarkdownFileName.legacyPlanFilename($0.url))" == path } : exact
                guard matches.count == 1, let chapter = matches.first else { continue }
                checked.insert(path)
                let update = try Self(
                    notebook: notebook, plan: readPlan(chapter.url), notebookURL: notebookURL,
                    planURL: chapter.url, baselineByID: baseline, linkedSourcePath: path
                )
                if !update.items.isEmpty { return update }
            }
            let path = chapters.first { $0.url == defaultPlan }?.sourcePath ?? "教案/\(TeachingMarkdownFileName.legacyPlanFilename(defaultPlan))"
            guard !checked.contains(path) else { return nil }
            let update = try Self(
                notebook: notebook, plan: readPlan(defaultPlan), notebookURL: notebookURL,
                planURL: defaultPlan, baselineByID: baseline, linkedSourcePath: path
            )
            return update.items.isEmpty ? nil : update
        }

        func baselineAfterApplying(
            to updated: TeachingMarkdownLabDocument, selected: Set<Int>, preserving baseline: [UUID: String]
        ) -> [UUID: String] {
            var result = baseline
            for item in items where !item.isNew || selected.contains(item.id) {
                guard updated.packages.indices.contains(item.id) else { continue }
                let package = updated.packages[item.id]
                if let key = package.source?.id ?? package.id {
                    result[key] = Self.normalizedPackageText(updated.visiblePackage(package))
                }
            }
            return result
        }

        init(
            notebook: TeachingMarkdownLabDocument,
            plan: TeachingMarkdownLabDocument,
            notebookURL: URL,
            planURL: URL,
            baselineByID: [UUID: String]? = nil,
            linkedSourcePath: String? = nil
        ) throws {
            self.notebook = notebook
            self.plan = plan
            self.notebookURL = notebookURL
            self.planURL = planURL
            let path = linkedSourcePath ?? "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
            sourcePath = path
            let originals = TeachingMarkdownLabDocument.indexedPackages(plan.packages)
            items = try notebook.packages.enumerated().compactMap { index, package in
                let title = package.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let currentNormalized = Self.normalizedPackageText(notebook.visiblePackage(package))
                // Older test notebooks can contain a UUID without a mother-plan link.
                guard let link = package.source else {
                    if let baselineByID, let id = package.id, baselineByID[id] == currentNormalized {
                        return nil
                    }
                    return title.isEmpty ? nil : Item(id: index, title: title, isNew: true)
                }
                guard link.path == path else { return nil }
                if let baselineByID, baselineByID[link.id] == currentNormalized {
                    return nil
                }
                guard link.id == package.id, let original = originals[link.id], original.source == nil else {
                    throw DocumentError.missingPackage(link.id)
                }
                let expected = TeachingMarkdownLabDocument.rebasingInlineLinks(
                    in: plan.visiblePackage(original), from: planURL, to: notebookURL
                )
                return Self.normalizedPackageText(expected) == currentNormalized ? nil
                    : Item(id: index, title: title.isEmpty ? "空标题" : title, isNew: false)
            }
        }

        private static func normalizedPackageText(_ text: String) -> String {
            text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in
                    var s = String(line)
                    while let last = s.last, last == " " || last == "\t" {
                        s.removeLast()
                    }
                    return s
                }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func applying(
            newItems: Set<Int>,
            afterHeadingTitle: String? = nil,
            afterNode: InsertionNode? = nil,
            resolutions: [Int: ConflictResolution] = [:]
        ) throws -> (notebook: String, plan: String, updated: Int, inserted: Int) {
            let result = try applying(
                newItems: newItems,
                targetPlan: plan,
                targetPlanURL: planURL,
                afterHeadingTitle: afterHeadingTitle,
                afterNode: afterNode,
                resolutions: resolutions
            )
            return (result.notebook, result.targetPlan, result.updated, result.inserted)
        }

        func applying(
            newItems: Set<Int>,
            targetPlan: TeachingMarkdownLabDocument,
            targetPlanURL: URL,
            targetLinkedSourcePath: String? = nil,
            afterHeadingTitle: String? = nil,
            afterNode: InsertionNode? = nil,
            resolutions: [Int: ConflictResolution] = [:]
        ) throws -> (notebook: String, plan: String, targetPlan: String, updated: Int, inserted: Int) {
            let samePlan = targetPlanURL.standardizedFileURL == planURL.standardizedFileURL
            let targetSourcePath = targetLinkedSourcePath ?? (samePlan ? sourcePath : "教案/\(TeachingMarkdownFileName.legacyPlanFilename(targetPlanURL))")
            let planText = NSMutableString(string: plan.source)
            let notebookText = NSMutableString(string: notebook.source)
            let originals = TeachingMarkdownLabDocument.indexedPackages(plan.packages)
            let targetOriginals = TeachingMarkdownLabDocument.indexedPackages(targetPlan.packages)
            var replacements: [(NSRange, String)] = []
            var inserts: [String] = []
            var links: [(NSRange, String)] = []
            for item in items where !item.isNew || newItems.contains(item.id) {
                let package = notebook.packages[item.id]
                let id = package.id ?? UUID()
                if item.isNew {
                    let masterText = TeachingMarkdownLabDocument.rebasingInlineLinks(
                        in: notebook.visiblePackage(package), from: notebookURL, to: targetPlanURL
                    )
                    let mother = try TeachingMarkdownLabDocument(source: masterText)
                    guard let motherPackage = mother.packages.first, mother.packages.count == 1 else {
                        throw DocumentError.invalidInsertion
                    }
                    let stored = mother.packageWithIdentity(motherPackage, id: id, link: nil)
                    guard targetOriginals[id] == nil else { throw DocumentError.duplicateID(id) }
                    inserts.append(stored)
                    links.append((package.range, notebook.packageWithIdentity(package, id: id, link: Source(path: targetSourcePath, id: id))))
                } else if let original = originals[id] {
                    let strategy = resolutions[item.id] ?? .useNotebook
                    switch strategy {
                    case .useNotebook:
                        let masterText = TeachingMarkdownLabDocument.rebasingInlineLinks(
                            in: notebook.visiblePackage(package), from: notebookURL, to: planURL
                        )
                        let mother = try TeachingMarkdownLabDocument(source: masterText)
                        guard let motherPackage = mother.packages.first, mother.packages.count == 1 else {
                            throw DocumentError.invalidInsertion
                        }
                        let stored = mother.packageWithIdentity(motherPackage, id: id, link: nil)
                        replacements.append((original.range, stored + TeachingMarkdownLabDocument.appendSeparator(for: stored)))
                    case .usePlan:
                        let planVisible = TeachingMarkdownLabDocument.rebasingInlineLinks(
                            in: plan.visiblePackage(original), from: planURL, to: notebookURL
                        )
                        let rebasedDoc = try TeachingMarkdownLabDocument(source: planVisible)
                        guard let rebasedPkg = rebasedDoc.packages.first, rebasedDoc.packages.count == 1 else {
                            throw DocumentError.invalidInsertion
                        }
                        let restored = rebasedDoc.packageWithIdentity(rebasedPkg, id: id, link: Source(path: sourcePath, id: id))
                        links.append((package.range, restored + TeachingMarkdownLabDocument.appendSeparator(for: restored)))
                    case .skip:
                        break
                    }
                }
            }
            for (range, replacement) in replacements.sorted(by: { $0.0.location > $1.0.location }) {
                planText.replaceCharacters(in: range, with: replacement)
            }
            var finalPlanSource = planText as String
            var finalTargetPlanSource = samePlan ? finalPlanSource : targetPlan.source
            for item in afterNode == nil ? inserts : Array(inserts.reversed()) {
                let currentTargetDoc = try TeachingMarkdownLabDocument(source: finalTargetPlanSource)
                finalTargetPlanSource = try currentTargetDoc.insertingRawPackage(
                    item, afterHeadingTitle: afterHeadingTitle, afterNode: afterNode
                )
            }
            if samePlan { finalPlanSource = finalTargetPlanSource }
            for (range, replacement) in links.reversed() { notebookText.replaceCharacters(in: range, with: replacement) }
            let updatedPlan = try TeachingMarkdownLabDocument(source: finalPlanSource)
            let updatedTargetPlan = try TeachingMarkdownLabDocument(source: finalTargetPlanSource)
            let updatedNotebook = try TeachingMarkdownLabDocument(source: notebookText as String)
            let expectedTargetCount = (samePlan ? plan.packages.count : targetPlan.packages.count) + inserts.count
            guard updatedTargetPlan.packages.count == expectedTargetCount,
                  updatedNotebook.packages.count == notebook.packages.count else { throw DocumentError.invalidInsertion }
            return (updatedNotebook.source, updatedPlan.source, updatedTargetPlan.source, replacements.count, inserts.count)
        }
    }

    private func visiblePackage(_ package: Package) -> String {
        let text = NSMutableString(string: (source as NSString).substring(with: package.range))
        if let metadata = package.metadataLine {
            text.deleteCharacters(in: NSRange(location: metadata.location - package.range.location, length: metadata.length))
        }
        return (text as String).trimmingCharacters(in: .newlines)
    }

    private func packageWithIdentity(_ package: Package, id: UUID, link: Source?) -> String {
        let whole = source as NSString
        let heading = whole.substring(with: package.headingLine)
        let ending = Self.trailingLineEnding(in: heading) ?? Self.preferredLineEnding(in: whole)
        let start = NSMaxRange(package.metadataLine ?? package.headingLine)
        let body = whole.substring(with: NSRange(location: start, length: NSMaxRange(package.range) - start))
        return heading + (Self.trailingLineEnding(in: heading) == nil ? ending : "")
            + Self.comment(id: id, source: link) + ending + body
    }

    /// Rewrites relative, inline Markdown links and images while leaving their labels and titles intact.
    static func rebasingInlineLinks(in source: String, from sourceFile: URL, to targetFile: URL) -> String {
        let origin = sourceFile.deletingLastPathComponent()
        let target = targetFile.deletingLastPathComponent()
        guard origin.standardizedFileURL != target.standardizedFileURL,
              source.contains("](") else { return source }

        let parserInput = parsingInput(for: source)
        let lines = parserInput.components(separatedBy: "\n")
        var currentStart = 0
        let starts = lines.map { line in
            defer { currentStart += line.utf16.count + 1 }
            return currentStart
        }
        func offset(_ location: SourceLocation) -> Int? {
            let row = location.line - 1
            let column = location.column - 1
            guard lines.indices.contains(row), column >= 0, column <= lines[row].utf8.count,
                  let index = String.Index(lines[row].utf8.index(lines[row].utf8.startIndex, offsetBy: column), within: lines[row]) else {
                return nil
            }
            return starts[row] + index.utf16Offset(in: lines[row])
        }

        let original = source as NSString
        var replacements: [(range: NSRange, text: String)] = []
        func visit(_ node: any Markup) {
            let destination = (node as? Image)?.source ?? (node as? Link)?.destination
            if let destination, let nodeRange = node.range,
               let start = offset(nodeRange.lowerBound), let end = offset(nodeRange.upperBound),
               start < end, end <= original.length,
               let rebased = rebasedDestination(destination, origin: origin, target: target) {
                let raw = original.substring(with: NSRange(location: start, length: end - start))
                let lastChild = node.childCount > 0 ? node.child(at: node.childCount - 1) : nil
                let lastChildEnd = lastChild?.range.flatMap { offset($0.upperBound) }
                if let range = inlineDestinationRange(raw, labelEnd: lastChildEnd.map { $0 - start }) {
                    replacements.append((NSRange(location: start + range.location, length: range.length), rebased))
                }
            }
            for child in node.children { visit(child) }
        }
        visit(Document(parsing: parserInput))
        guard !replacements.isEmpty else { return source }

        let result = NSMutableString(string: source)
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        return result as String
    }

    private static func rebasedDestination(_ value: String, origin: URL, target: URL) -> String? {
        guard let components = URLComponents(string: value), components.scheme == nil, components.host == nil,
              !components.path.isEmpty, !components.path.hasPrefix("/") else { return nil }

        let parentComponents = components.path.split(separator: "/").dropLast()
        if parentComponents.contains(where: {
            $0.caseInsensitiveCompare("Pic") == .orderedSame || $0 == "Markdown图片"
        }) {
            return nil
        }

        let fm = FileManager.default
        let resolved = URL(fileURLWithPath: components.path, relativeTo: origin).standardizedFileURL
        if !fm.fileExists(atPath: resolved.path) {
            let inTarget = URL(fileURLWithPath: components.path, relativeTo: target).standardizedFileURL
            if fm.fileExists(atPath: inTarget.path) {
                return nil
            }
        }
        let destinationParts = resolved.pathComponents
        let targetParts = target.standardizedFileURL.pathComponents
        let commonLength = zip(destinationParts, targetParts).prefix { $0 == $1 }.count
        let path = Array(repeating: "..", count: targetParts.count - commonLength)
            + Array(destinationParts.dropFirst(commonLength))
        let safePath = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        var result = path.joined(separator: "/").addingPercentEncoding(withAllowedCharacters: safePath) ?? ""
        if result.isEmpty { result = "." }
        if components.path.hasSuffix("/"), !result.hasSuffix("/") { result += "/" }
        func markdownSafeSuffix(_ value: String) -> String {
            value.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        }
        if let query = components.percentEncodedQuery { result += "?" + markdownSafeSuffix(query) }
        if let fragment = components.percentEncodedFragment { result += "#" + markdownSafeSuffix(fragment) }
        return result
    }

    private static func inlineDestinationRange(_ raw: String, labelEnd: Int?) -> NSRange? {
        let units = Array(raw.utf16)
        let emptyLabelStart = raw.hasPrefix("![") ? 2 : 1
        guard raw.hasPrefix("![") || raw.hasPrefix("[") else { return nil }
        var position = labelEnd ?? emptyLabelStart
        func isWhitespace(_ value: UInt16) -> Bool {
            value == 0x20 || value == 0x09 || value == 0x0A || value == 0x0D
        }
        guard units.indices.contains(position) else { return nil }
        while position < units.count, isWhitespace(units[position]) { position += 1 }
        // CommonMark link nodes can also come from reference syntax. Only edit direct destinations.
        guard position + 1 < units.count, units[position] == 0x5D, units[position + 1] == 0x28 else { return nil }
        position += 2
        while position < units.count, isWhitespace(units[position]) { position += 1 }
        guard position < units.count else { return nil }
        let angle = units[position] == 0x3C
        if angle { position += 1 }
        let start = position
        var parens = 0
        while position < units.count {
            let unit = units[position]
            if unit == 0x5C, position + 1 < units.count {
                position += 2
                continue
            }
            if angle {
                if unit == 0x3E { break }
            } else {
                if isWhitespace(unit) || (unit == 0x29 && parens == 0) { break }
                if unit == 0x28 { parens += 1 }
                if unit == 0x29 { parens -= 1 }
            }
            position += 1
        }
        guard position > start, position < units.count else { return nil }
        return NSRange(location: start, length: position - start)
    }

    private static func metadata(in text: NSString, syntax: NormalMarkdownSyntax.Snapshot) throws -> [Int: Metadata] {
        var result: [Int: Metadata] = [:]
        let matches = commentPattern.matches(in: text as String, range: NSRange(location: 0, length: text.length))
        guard !matches.isEmpty else { return result }
        let topLevelOtherStarts = Set(syntax.units.lazy.filter { $0.kind == .other }.map {
            text.lineRange(for: NSRange(location: $0.range.location, length: 0)).location
        })
        for match in matches {
            let line = text.lineRange(for: match.range)
            // Ignore examples inside an existing HTML comment, list, or code block.
            guard topLevelOtherStarts.contains(line.location) else { continue }
            let rawLine = text.substring(with: match.range)
            let comment = rawLine.trimmingCharacters(in: .whitespaces)
            let tokenOffset = match.range.location + (rawLine as NSString).range(of: "<!--").location
            if syntax.isLiteral(at: tokenOffset) { continue }
            let lineNumber = syntax.lineIndex(at: line.location) + 1
            guard comment.hasSuffix("-->") else { throw DocumentError.invalidMetadata(line: lineNumber) }
            let payload = comment.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
            let fields = payload.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2 || fields.count == 4,
                  fields[0] == Substring(marker), let id = UUID(uuidString: String(fields[1])) else {
                throw DocumentError.invalidMetadata(line: lineNumber)
            }
            var source: Source?
            if fields.count == 4 {
                guard let pathData = Data(base64Encoded: String(fields[2])),
                      let path = String(data: pathData, encoding: .utf8),
                      isRelativeSourcePath(path),
                      UUID(uuidString: String(fields[3])) == id else {
                    throw DocumentError.invalidMetadata(line: lineNumber)
                }
                source = Source(path: path, id: id)
            }
            result[line.location] = Metadata(id: id, source: source, line: line)
        }
        return result
    }

    static func comment(id: UUID, source: Source?) -> String {
        if let source {
            let encodedPath = Data(source.path.utf8).base64EncodedString()
            return "<!-- \(marker) \(id.uuidString) \(encodedPath) \(source.id.uuidString) -->"
        }
        return "<!-- \(marker) \(id.uuidString) -->"
    }

    private static func isRelativeSourcePath(_ path: String) -> Bool {
        guard !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func parsingInput(for source: String) -> String {
        // Bare CR is a Markdown line break. Keep the UTF-16 offsets of the authoritative source.
        source.utf16.contains(13)
            ? source.replacingOccurrences(of: #"\r(?!\n)"#, with: "\n", options: .regularExpression)
            : source
    }

    private static func preferredLineEnding(in text: NSString) -> String {
        guard text.length > 0 else { return "\n" }
        let line = text.lineRange(for: NSRange(location: 0, length: 0))
        return trailingLineEnding(in: text.substring(with: line)) ?? "\n"
    }

    private static func trailingLineEnding(in line: String) -> String? {
        switch line.unicodeScalars.suffix(2).map(\.value) {
        case [13, 10]: "\r\n"
        case let tail where tail.last == 10: "\n"
        case let tail where tail.last == 13: "\r"
        default: nil
        }
    }

    private static func appendSeparator(for source: String) -> String {
        guard !source.isEmpty else { return "" }
        let text = source as NSString
        let ending = preferredLineEnding(in: text)
        guard let trailing = trailingLineEnding(in: source) else { return ending + ending }
        let beforeTrailing = text.substring(to: text.length - trailing.utf16.count)
        return trailingLineEnding(in: beforeTrailing) == nil ? ending : ""
    }
}
