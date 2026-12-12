import Foundation

nonisolated enum TeachingMarkdownFileName {
    enum Kind: String, CaseIterable {
        case table = ".表格.MD"
        case template = ".表格模板.MD"
        case plan = ".教案.MD"
        case notebook = ".随堂.MD"
    }

    static func isKind(_ url: URL, _ kind: Kind) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(kind.rawValue.lowercased())
    }

    static func stem(_ url: URL) -> String {
        let name = url.lastPathComponent
        for kind in [Kind.table, .template, .plan, .notebook] where isKind(url, kind) {
            return String(name.dropLast(kind.rawValue.count))
        }
        return url.deletingPathExtension().lastPathComponent
    }

    static func replacingSuffix(of url: URL, with kind: Kind) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(stem(url) + kind.rawValue)
    }

    static func isReflection(_ url: URL) -> Bool {
        (isKind(url, .table) || url.pathExtension.lowercased() == "csv") &&
            stem(url).hasPrefix("上课信息_")
    }

    static func legacyPlanFilename(_ url: URL) -> String {
        isKind(url, .plan) ? stem(url) + ".md" : url.lastPathComponent
    }

    static func reflectionDate(_ url: URL) -> String? {
        guard isReflection(url) else { return nil }
        let token = stem(url).suffix(6)
        return token.count == 6 && token.allSatisfy { $0.isASCII && $0.isNumber } ? String(token) : nil
    }

    static func legacyCopies(of url: URL, in fileManager: FileManager) throws -> [URL] {
        guard isKind(url, .table) || isKind(url, .template) else { return [] }
        let directory = url.deletingLastPathComponent()
        let base = stem(url)
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
            guard stem($0) == base else { return false }
            if $0.pathExtension.lowercased() == "csv" { return true }
            return base.hasPrefix("上课信息·") && $0.lastPathComponent.lowercased() == (base + ".md").lowercased()
        }
    }

    static func preferredCopies(_ urls: [URL], kind: Kind, legacyExtension: String) -> [URL] {
        let upgraded = Set(urls.filter { isKind($0, kind) }.map { replacingSuffix(of: $0, with: kind).path })
        return urls.filter { url in
            isKind(url, kind) || (url.pathExtension.lowercased() == legacyExtension &&
                !upgraded.contains(replacingSuffix(of: url, with: kind).path))
        }
    }
}

nonisolated enum TeachingSingleListMarkdown {
    struct Header: Codable {
        var id: String
        var templateID: String
        var createdAt: String
        var type: String
        var titleStyle: SingleListTextStyle?
    }

    struct Field: Codable {
        var id: String
        var name: String
        var style: SingleListRowConfig?
    }

    private static let headerTag = "teaching-table"
    private static let rowTag = "teaching-field"

    static func render(
        title: String, header: Header, fields: [(Field, String)]
    ) throws -> String {
        var lines = ["# " + headingText(title), try comment(headerTag, header) + "\n"]
        for (field, content) in fields {
            lines += ["## " + headingText(field.name), try comment(rowTag, field), "\n" + constrainedContent(content) + "\n"]
        }
        let source = lines.joined(separator: "\n")
        let (_, decoded) = try read(source)
        guard decoded.map({ $0.0.id }) == fields.map({ $0.0.id }),
              decoded.map({ $0.1 }) == fields.map({ constrainedContent($0.1) }) else {
            throw ArchiveStorage.StorageError.invalidTemplateFormat
        }
        return source
    }

    static func read(_ source: String) throws -> (Header, [(Field, String)]) {
        let lines = source.components(separatedBy: "\n")
        guard lines.count > 1, let header = decode(lines[1], tag: headerTag, type: Header.self) else {
            throw ArchiveStorage.StorageError.invalidTemplateFormat
        }
        // Pair each hidden row marker with its H2 so an unfinished code fence in
        // one field cannot prevent the other fields from being loaded or saved.
        let rows = lines.indices.dropFirst(2).compactMap { index -> (Int, Field)? in
            guard lines[index - 1].hasPrefix("## "),
                  let field = decode(lines[index], tag: rowTag, type: Field.self) else { return nil }
            return (index, field)
        }
        var fields: [(Field, String)] = []
        var seen = Set<String>()
        for (index, row) in rows.enumerated() {
            let (metadataIndex, field) = row
            guard seen.insert(field.id).inserted else { throw ArchiveStorage.StorageError.invalidTemplateFormat }
            let nextHeading = index + 1 < rows.count ? rows[index + 1].0 - 1 : lines.count
            let contentStart = metadataIndex + 1
            guard nextHeading >= contentStart else { throw ArchiveStorage.StorageError.invalidTemplateFormat }
            var content = Array(lines[contentStart..<nextHeading])
            if content.first == "" { content.removeFirst() }
            if content.last == "" { content.removeLast() }
            fields.append((field, content.joined(separator: "\n")))
        }
        return (header, fields)
    }

    static func constrainedContent(_ source: String) -> String {
        let syntax = NormalMarkdownSyntax.parse(source)
        let output = NSMutableString(string: source)
        for heading in syntax.headings.reversed() where heading.level < 3 {
            let range = NSRange(location: heading.offset, length: heading.length)
            let original = output.substring(with: range)
            let indentation = original.prefix(while: { $0 == " " })
            let trimmed = original.dropFirst(indentation.count)
            if trimmed.hasPrefix("#") {
                let markers = trimmed.prefix(while: { $0 == "#" })
                output.replaceCharacters(in: NSRange(location: range.location + indentation.count, length: markers.count), with: "###")
            } else {
                let trailingNewlines = original.reversed().prefix(while: \.isNewline).reversed()
                let lines = original.dropLast(trailingNewlines.count).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                let title = lines.dropLast().map { line in
                    line.trimmingCharacters(in: .whitespaces).drop(while: { $0 == ">" || $0 == " " })
                }.joined(separator: " ")
                output.replaceCharacters(in: range, with: "### " + title + String(trailingNewlines))
            }
        }
        return output as String
    }

    static func header(in source: String) -> Header? {
        let line = source.components(separatedBy: .newlines).dropFirst().first ?? ""
        return decode(line, tag: headerTag, type: Header.self)
    }

    static func editableDocument(rows: [SingleListDocumentRow]) -> String {
        rows.map { row in
            "## " + headingText(row.keyName) + "\n" + constrainedContent(row.content)
        }.joined(separator: "\n")
    }

    static func applyEditableDocument(_ source: String, to rows: [SingleListDocumentRow]) -> [SingleListDocumentRow] {
        guard !rows.isEmpty else { return rows }
        let lines = source.components(separatedBy: "\n")
        var headerIndices: [Int] = []
        var scan = 0
        for row in rows {
            let expected = "## " + headingText(row.keyName)
            guard let found = lines[scan...].firstIndex(of: expected) else {
                return rows
            }
            headerIndices.append(found)
            scan = found + 1
        }
        var updated = rows
        for i in rows.indices {
            let contentStart = headerIndices[i] + 1
            let contentEnd = i + 1 < headerIndices.count ? headerIndices[i + 1] : lines.count
            let content = contentStart <= contentEnd ? lines[contentStart..<contentEnd].joined(separator: "\n") : ""
            updated[i].content = constrainedContent(content)
        }
        return updated
    }

    static func headerUTF16Offset(forRowIndex targetIndex: Int, in source: String, rows: [SingleListDocumentRow]) -> Int? {
        guard rows.indices.contains(targetIndex) else { return nil }
        let lines = source.components(separatedBy: "\n")
        var scan = 0
        var offset = 0
        for i in 0...targetIndex {
            let expected = "## " + headingText(rows[i].keyName)
            var found: Int?
            for idx in scan..<lines.count {
                if lines[idx] == expected {
                    found = idx
                    break
                }
                offset += (lines[idx] as NSString).length + 1
            }
            guard let match = found else { return nil }
            if i == targetIndex { return offset }
            offset += (lines[match] as NSString).length + 1
            scan = match + 1
        }
        return nil
    }

    private static func headingText(_ value: String) -> String {
        let title = value.components(separatedBy: .newlines).joined(separator: " ")
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "未命名" : trimmed.replacingOccurrences(of: "#", with: "\\#")
    }

    private static func comment<T: Encodable>(_ tag: String, _ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return "<!-- \(tag):\(try encoder.encode(value).base64EncodedString()) -->"
    }

    private static func decode<T: Decodable>(_ line: String, tag: String, type: T.Type) -> T? {
        let prefix = "<!-- \(tag):"
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix), trimmed.hasSuffix(" -->"),
              let data = Data(base64Encoded: String(trimmed.dropFirst(prefix.count).dropLast(4))) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

extension ArchiveStorage {
    nonisolated static func preferredSingleListDocument(_ url: URL) -> URL {
        let proposed = TeachingMarkdownFileName.replacingSuffix(of: url, with: .table)
        if FileManager.default.fileExists(atPath: proposed.path) { return proposed }
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let legacy = url.deletingLastPathComponent().appendingPathComponent(TeachingMarkdownFileName.stem(url) + ".CSV")
        return FileManager.default.fileExists(atPath: legacy.path) ? legacy : proposed
    }

    nonisolated static func upgradeSingleListFile(_ source: URL, to destination: URL) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".migration-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent(destination.lastPathComponent)
        if TeachingMarkdownFileName.isKind(destination, .template) {
            let (rows, meta) = try readSingleListTemplate(fileURL: source)
            try writeSingleListTemplate(fileURL: temporary, rows: rows, meta: meta)
        } else {
            let (rows, meta) = try readSingleListDocument(fileURL: source)
            if meta.type.lowercased() == "autosinglelist" {
                try writeAutoFillDocument(fileURL: temporary, rows: rows, meta: meta)
            } else {
                try writeSingleListDocument(fileURL: temporary, rows: rows, meta: meta)
            }
        }
        // The staged file has the final basename, so its H1 is already correct.
        do { try FileManager.default.moveItem(at: temporary, to: destination) }
        catch CocoaError.fileWriteFileExists { return }
    }
}

nonisolated enum TeachingSingleListMigration {
    struct Report: Sendable {
        var reflections = 0
        var tables = 0
        var templates = 0
        var plans = 0
        var notebooks = 0
        var existing = 0
        var failures: [String] = []
    }

    static func run(in root: URL, renameLessons: Bool = true) -> Report {
        let manager = FileManager.default
        var result = Report()
        let archive = root.appendingPathComponent("档案", isDirectory: true)
        let system = root.appendingPathComponent("系统", isDirectory: true)
        let tableRoots = [
            (system.appendingPathComponent("模板/单列表模板", isDirectory: true), TeachingMarkdownFileName.Kind.template),
            (archive, .table),
            (system.appendingPathComponent("自动填写", isDirectory: true), .table)
        ]
        for (directory, kind) in tableRoots {
            visitFiles(in: directory) { source in
                let ext = source.pathExtension.lowercased()
                let isFlatReflection = kind == .table && ext == "md" && source.lastPathComponent.hasPrefix("上课信息·")
                    && !TeachingMarkdownFileName.isKind(source, .table)
                guard ext == "csv" || isFlatReflection else { return }
                let target = TeachingMarkdownFileName.replacingSuffix(of: source, with: kind)
                if manager.fileExists(atPath: target.path) {
                    result.existing += 1
                    return
                }
                let reflection = TeachingMarkdownFileName.isReflection(source) || isFlatReflection
                let type = reflection || kind == .template ? nil : ArchiveStorage.readMetaType(fileURL: source)?.lowercased()
                guard kind == .template || reflection || type == "singlelist" || type == "autosinglelist" else { return }
                do {
                    if isFlatReflection {
                        try copyLegacyReflection(source, to: target)
                    } else {
                        try ArchiveStorage.upgradeSingleListFile(source, to: target)
                    }
                    if kind == .template { result.templates += 1 }
                    else if reflection { result.reflections += 1 }
                    else { result.tables += 1 }
                } catch {
                    result.failures.append("\(source.lastPathComponent)（\(error.localizedDescription)）")
                }
            }
        }
        if renameLessons {
            let lessonRoot = system.appendingPathComponent("教案", isDirectory: true)
            let templateRoot = system.appendingPathComponent("模板/教案模板", isDirectory: true)
            for directory in [lessonRoot, templateRoot] {
                visitFiles(in: directory) { source in
                    let depth = source.pathComponents.count - directory.pathComponents.count
                    guard depth <= 2, source.pathExtension.lowercased() == "md",
                          !TeachingMarkdownFileName.isKind(source, .plan) else { return }
                    do {
                        try renameMarkdown(source, to: TeachingMarkdownFileName.replacingSuffix(of: source, with: .plan))
                        result.plans += 1
                    } catch {
                        result.failures.append("\(source.lastPathComponent)（\(error.localizedDescription)）")
                    }
                }
            }
            visitFiles(in: archive.appendingPathComponent("学生", isDirectory: true)) { source in
                guard source.pathExtension.lowercased() == "md", source.lastPathComponent.hasPrefix("随堂笔记·"),
                      !TeachingMarkdownFileName.isKind(source, .notebook) else { return }
                do {
                    try renameMarkdown(source, to: TeachingMarkdownFileName.replacingSuffix(of: source, with: .notebook))
                    result.notebooks += 1
                } catch {
                    result.failures.append("\(source.lastPathComponent)（\(error.localizedDescription)）")
                }
            }
        }
        return result
    }

    static func writeReport(_ details: String, root: URL?) throws {
        let report = "# 检测·Markdown 迁移\n\n" + details + "\n"
        if let root, (try? report.write(to: root.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)) != nil {
            return
        }
        let local = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
            .appendingPathComponent("ATeaching", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try report.write(to: local.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)
    }

    static func copyLegacyReflection(_ source: URL, to destination: URL) throws {
        let original = try String(contentsOf: source, encoding: .utf8)
        let lines = original.components(separatedBy: "\n")
        let body = lines.first?.hasPrefix("# ") == true
            ? lines.dropFirst().drop(while: \.isEmpty).joined(separator: "\n") : original
        let rows = [SingleListDocumentRow(id: UUID().uuidString, keyName: "课程内容", content: body)]
        let header = TeachingSingleListMarkdown.Header(id: UUID().uuidString, templateID: "", createdAt: "",
                                                      type: "singlelist", titleStyle: .titleDefault)
        let markdown = try TeachingSingleListMarkdown.render(title: TeachingMarkdownFileName.stem(destination),
            header: header, fields: rows.map { (.init(id: $0.id, name: $0.keyName, style: .default), $0.content) })
        do { try Data(markdown.utf8).write(to: destination, options: .withoutOverwriting) }
        catch CocoaError.fileWriteFileExists { return }
    }

    static func adoptNotebookIfNeeded(in folder: URL, studentName: String) throws -> URL {
        let target = folder.appendingPathComponent("随堂笔记·\(studentName).随堂.MD")
        let manager = FileManager.default
        guard !manager.fileExists(atPath: target.path) else { return target }
        let legacy = folder.appendingPathComponent("随堂笔记·\(studentName).md")
        if manager.fileExists(atPath: legacy.path) {
            try renameMarkdown(legacy, to: target)
        } else {
            let candidates = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles]).filter {
                TeachingMarkdownFileName.isKind($0, .notebook) && $0.lastPathComponent.hasPrefix("随堂笔记·")
            }
            if candidates.count == 1 {
                try renameMarkdown(candidates[0], to: target)
            }
        }
        return target
    }

    static func renameMarkdown(_ source: URL, to destination: URL) throws {
        let manager = FileManager.default
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: source, options: .forMoving,
                               writingItemAt: destination, options: .forReplacing, error: &coordinationError) { from, to in
            result = Result {
                if !manager.fileExists(atPath: from.path), manager.fileExists(atPath: to.path) { return }
                guard !manager.fileExists(atPath: to.path) else { throw CocoaError(.fileWriteFileExists) }
                try manager.moveItem(at: from, to: to)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }

    private static func visitFiles(in root: URL, _ body: (URL) -> Void) {
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }
        for case let url as URL in files {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { body(url) }
        }
    }
}
