import Foundation
import PDFKit

/// #123：只记录身份与几何，不记录正文，沿用有界后台日志队列。
nonisolated enum TeachingH3InsertDiagnostic123 {
    static func record(_ message: String) {
        TeachingDebugLogStore.append(message, category: "诊断·123·H3插入显示", force: true)
    }
}

nonisolated enum TeachingCourseDiagnostic116 {
    static func now() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func elapsedMilliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    static func record(_ message: @autoclosure () -> String) {
        let line = "[诊断·116] " + message()
        print(line)
        TeachingDebugLogStore.append(line, category: "诊断·116")
    }

    static func rowSummary(_ rows: [ChecklistTemplateRow]) -> String {
        let level3 = rows.filter { $0.level == 3 }
        let statusZero = rows.filter { $0.status == 0 }
        let validSource = rows.filter {
            !$0.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let duplicateRowIDs = rows.count - Set(rows.map(\.id)).count
        let sourceKeys = rows.map {
            $0.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                + "#"
                + $0.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let duplicateSourceKeys = sourceKeys.count - Set(sourceKeys).count
        let samples = rows.prefix(4).map {
            "L\($0.level)/S\($0.status)/\(URL(fileURLWithPath: $0.sourceFile).lastPathComponent)#\(String($0.sourceID.prefix(8)))"
        }.joined(separator: ",")
        return "rows=\(rows.count) level3=\(level3.count) status0=\(statusZero.count) validSource=\(validSource.count) duplicateRowID=\(duplicateRowIDs) duplicateSourceKey=\(duplicateSourceKeys) samples=[\(samples)]"
    }
}

struct TeachingCoursePreparationSummary: Hashable {
    var lessonPlanCount: Int
    var templateFileCount: Int
    var completionFileCount: Int
    var refreshedPackageCount: Int
    var detachedPackageCount: Int
    var completedTaskCount: Int
    var classInfoCreated: Bool
}

struct TeachingCourseSyncSummary: Hashable {
    var updatedSourcePackageCount: Int
    var collectedNewPackageCount: Int
    var conflictPackageCount: Int = 0
    var packageResults: [TeachingCourseSyncPackageResult] = []
}

struct TeachingCourseSyncPackageResult: Hashable, Identifiable {
    var packageTitle: String
    var sourceFile: String
    var sourceID: String
    var isNewPackage: Bool
    var success: Bool
    var reason: String

    var id: String {
        "\(sourceFile)#\(sourceID)#\(packageTitle)"
    }
}

struct TeachingCourseInsertSummary: Hashable {
    var insertedPackageCount: Int
    var skippedPackageCount: Int
    var firstInsertedRowIndex: Int?
    var canUndo: Bool
    var insertedH3Titles: [String] = []
    var insertedNodes: [NodeMarkdownNode] = []
    var writtenDocument: NodeMarkdownDocument?
    var writtenDigest: String?
}

nonisolated struct TeachingH3PackageDeletionSummary: Hashable {
    var updatedNotebookCount: Int = 0
    var removedNotebookPackageCount: Int = 0
    var removedSourcePackageCount: Int = 0
}

nonisolated enum TeachingCourseConflictResolutionAction: String, Hashable, CaseIterable {
    case acceptSource
    case acceptNotebook
    case clearMarker

    var displayName: String {
        switch self {
        case .acceptSource:
            return "采用母本"
        case .acceptNotebook:
            return "采用笔记"
        case .clearMarker:
            return "仅清标记"
        }
    }
}

nonisolated struct TeachingCourseSyncConflictItem: Hashable, Identifiable {
    var timestamp: String
    var sourceFile: String
    var sourceID: String
    var note: String

    var id: String {
        "\(timestamp)|\(sourceFile)|\(sourceID)"
    }

    var displayText: String {
        "\(timestamp) | \(sourceFile)#\(sourceID) | \(note)"
    }
}

struct TeachingCourseAuditLogItem: Hashable, Identifiable {
    enum Source: String, Hashable {
        case transaction
        case conflict
        case exportSignature
    }

    var id: String
    var source: Source
    var timestamp: String
    var summary: String
    var rawLine: String
}

struct TeachingCourseConsistencyIssue: Hashable, Identifiable {
    enum Code: String, Hashable {
        case missingStudentFolder
        case missingNotebook
        case corruptedNotebook
        case missingStudentInfo
        case corruptedStudentInfo
        case missingLessonFolder
        case missingSyncBasePath
        case missingSyncPDFFolder
        case notebookFileNameMismatch
        case notebookMetaTypeMismatch
        case notebookDuplicateSourceID
        case notebookBrokenSourceFile
        case notebookBrokenSourceID
    }

    var code: Code
    var message: String
    var context: String?
    var fixable: Bool

    var id: String {
        if let context, !context.isEmpty {
            return "\(code.rawValue)-\(context)"
        }
        return code.rawValue
    }
}

struct TeachingCourseConsistencySummary: Hashable {
    var checkedItemCount: Int
    var issueItems: [TeachingCourseConsistencyIssue]

    var isHealthy: Bool {
        issueItems.isEmpty
    }

    var issues: [String] {
        issueItems.map(\.message)
    }
}

struct TeachingCourseConsistencyFixSummary: Hashable, Codable {
    var requestedIssueCount: Int
    var fixedIssueCount: Int
    var skippedIssueCount: Int
    var repairBatchID: String? = nil
    var rolledBackStudentCount: Int = 0
}

enum TeachingCourseRepairStrategy: String, Hashable, CaseIterable {
    case conservative
    case standard
    case aggressive

    var displayName: String {
        switch self {
        case .conservative:
            return "保守"
        case .standard:
            return "标准"
        case .aggressive:
            return "激进"
        }
    }
}

struct TeachingCourseConsistencyBulkFixResult: Hashable {
    var summary: TeachingCourseConsistencyFixSummary
    var reportsByStudent: [String: TeachingCourseConsistencySummary]
}

struct TeachingCourseUpdatePreview: Hashable {
    var dirtyPackageCount: Int
    var newPackageCount: Int
    var sourceUpdatePackageCount: Int = 0
    var conflictPackageCount: Int = 0
    var chapterTargets: [TeachingCourseUpdateChapterTarget]

    var totalPendingCount: Int {
        dirtyPackageCount + newPackageCount + sourceUpdatePackageCount + conflictPackageCount
    }
}

struct TeachingCourseUpdateChapterTarget: Hashable, Identifiable {
    var relativePath: String
    var displayName: String
    var anchors: [TeachingCourseUpdateAnchorTarget]

    var id: String { relativePath }
}

struct TeachingCourseUpdateAnchorTarget: Hashable, Identifiable {
    var sourceID: String
    var displayName: String

    var id: String { sourceID }
}

struct TeachingCourseUpdatePlacementTarget: Hashable {
    var sourceFile: String
    var anchorSourceID: String?
}

struct TeachingCourseFinishSummary: Hashable {
    var removedEmptyNodeCount: Int
    var syncSummary: TeachingCourseSyncSummary
    var exportedPDFPath: String?
}

struct TeachingNotebookExportFile: Sendable {
    let fileName: String
    let data: Data
}

nonisolated struct TeachingNotebookExportDestination {
    let folder: URL
    let baseName: String

    init(syncFolder: URL, studentName: String) {
        folder = syncFolder.lastPathComponent == "1·教案"
            ? syncFolder : syncFolder.appendingPathComponent("1·教案", isDirectory: true)
        baseName = "随堂笔记·\(studentName)"
    }

    var pdf: URL { folder.appendingPathComponent("\(baseName).PDF") }
    var html: URL { folder.appendingPathComponent("\(baseName).HTML") }
    var split: URL {
        folder.appendingPathComponent("\(baseName)·笔记按天切分内容相同", isDirectory: true)
    }
}

private struct TeachingNotebookExportPayload: Sendable {
    let pdf: Data
    let splitPDFs: [TeachingNotebookExportFile]
    let html: Data
}

nonisolated private struct TeachingCourseFinishClassService {
    struct CleanupResult {
        var removedNodeCount: Int
        var dirtyH3NodeIDs: [String]
    }

    static func runCleanup(document: inout NodeMarkdownDocument, syncTime: Date) -> CleanupResult {
        let originalNodes = document.nodes
        var dirtyH3IDs = Set<UUID>()

        for index in originalNodes.indices {
            let node = originalNodes[index]
            guard node.level != 3 else { continue }
            guard node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if let ownerIndex = document.owningH3Index(for: index),
               document.nodes.indices.contains(ownerIndex) {
                dirtyH3IDs.insert(document.nodes[ownerIndex].id)
            }
        }

        let filteredNodes = originalNodes.filter { node in
            if node.level == 3 { return true }
            return !node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let removedNodeCount = max(0, originalNodes.count - filteredNodes.count)
        document.nodes = filteredNodes

        if document.nodes.isEmpty {
            let now = Date()
            document.nodes = [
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

        for index in document.nodes.indices where document.nodes[index].level == 3 {
            if dirtyH3IDs.contains(document.nodes[index].id) {
                document.nodes[index].mtimeCache = syncTime
                document.nodes[index].cache = NodeMarkdownCacheCodec.encode(mtime: syncTime)
            }
        }

        _ = document.ensureTrailingBlankLine(defaultLevel: min(12, max(1, document.nodes.last?.level ?? 1)))
        let dirtyIDs = document.nodes
            .filter { $0.level == 3 && dirtyH3IDs.contains($0.id) }
            .map { $0.id.uuidString }
        return CleanupResult(
            removedNodeCount: removedNodeCount,
            dirtyH3NodeIDs: dirtyIDs
        )
    }
}

actor TeachingCourseEditingAnchorStore {
    static let shared = TeachingCourseEditingAnchorStore()

    private var activeRowByFilePath: [String: Int] = [:]

    func setActiveRow(filePath: String, rowIndex: Int?) {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let rowIndex {
            activeRowByFilePath[trimmed] = rowIndex
        } else {
            activeRowByFilePath.removeValue(forKey: trimmed)
        }
    }

    func activeRow(filePath: String) -> Int? {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return activeRowByFilePath[trimmed]
    }
}

/// 随堂插包只接受稳定Node身份或明确文末，禁止把编辑器里的瞬时行号带入磁盘事务。
enum TeachingCourseInsertAnchor: Sendable, Equatable {
    case documentEnd
    case node(UUID)

    /// 活动行本身不能证明编辑器仍有焦点。只有有效输入会话中的Node身份
    /// 才能成为锚点；ESC、弹窗或窗口失焦后统一回到文末。
    static func resolve(isEditing: Bool, activeNodeID: UUID?) -> TeachingCourseInsertAnchor {
        guard isEditing, let activeNodeID else { return .documentEnd }
        return .node(activeNodeID)
    }
}

/// 随堂插入位置的纯数据规则，便于回归检查，不依赖窗口焦点或字符位置。
nonisolated enum TeachingCourseInsertPlacementPolicy {
    static func insertionIndex(
        document: NodeMarkdownDocument,
        activeRowIndex: Int?
    ) -> Int {
        guard let activeRowIndex, document.nodes.indices.contains(activeRowIndex) else {
            return document.nodes.count
        }
        if let ownerH3Index = document.owningH3Index(for: activeRowIndex) {
            var end = ownerH3Index + 1
            while end < document.nodes.count {
                let level = document.nodes[end].level
                if level > 0 && level <= 3 { break }
                end += 1
            }
            return end
        }
        if let ownerHeadingIndex = stride(from: activeRowIndex, through: 0, by: -1).first(where: {
            let level = document.nodes[$0].level
            return level == 1 || level == 2
        }) {
            return min(ownerHeadingIndex + 1, document.nodes.count)
        }
        return document.nodes.count
    }
}

private nonisolated struct TeachingCourseTransactionLogEntry: Codable {
    var timestamp: String
    var transactionID: String
    var operation: String
    var studentID: String
    var studentName: String
    var phase: String
    var detail: String
}

private struct TeachingCourseFolderSnapshot: Codable {
    var folderExisted: Bool
    var fileDataByRelativePath: [String: Data]
    var directoryRelativePaths: [String]
}

nonisolated private struct TeachingCourseSyncConflictRecord: Codable {
    var timestamp: String
    var studentID: String
    var studentName: String
    var sourceFile: String
    var sourceID: String
    var baselineDigest: String?
    var notebookDigest: String
    var sourceDigest: String
    var note: String
}

nonisolated enum TeachingCourseWorkflowService {
    static func prepareForTeaching(student: TeachingStudentItem) async throws -> TeachingCoursePreparationSummary {
        try await runStudentFolderTransaction(student: student, operation: "prepareForTeaching") {
            try await prepareForSession(student: student, createClassInfo: true)
        }
    }

    static func prepareForNotes(student: TeachingStudentItem) async throws -> TeachingCoursePreparationSummary {
        try await runStudentFolderTransaction(student: student, operation: "prepareForNotes") {
            try await prepareForSession(student: student, createClassInfo: false)
        }
    }

    nonisolated static func syncNotebookDirtyPackages(
        student: TeachingStudentItem,
        placementTarget: TeachingCourseUpdatePlacementTarget? = nil,
        allowedNewPackageIDs: Set<String>? = nil
    ) async throws -> TeachingCourseSyncSummary {
        try await runStudentFolderTransaction(student: student, operation: "syncNotebookDirtyPackages") {
            try await performNotebookSync(
                student: student,
                placementTarget: placementTarget,
                allowedNewPackageIDs: allowedNewPackageIDs
            )
        }
    }

    static func previewNotebookUpdate(student: TeachingStudentItem) async throws -> TeachingCourseUpdatePreview {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try performPreviewNotebookUpdate(student: student)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func performPreviewNotebookUpdate(student: TeachingStudentItem) throws -> TeachingCourseUpdatePreview {
        let notebookURL = try notebookURL(for: student)
        startDownloadingUbiquitousItemIfNeeded(notebookURL)
        let notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
        let chapterTargets = try buildUpdateChapterTargets(student: student)
        let summary = try TeachingCoursePackageStateEngine.summarizePreviewState(
            notebookDocument: notebookPayload.0,
            resolveSourceURL: { sourceFile in
                try sourceURLFromRelative(sourceFile)
            },
            loadSourceDocument: { sourceURL in
                startDownloadingUbiquitousItemIfNeeded(sourceURL)
                return try NodeMarkdownFileManager.read(fileURL: sourceURL).0
            }
        )
        return TeachingCourseUpdatePreview(
            dirtyPackageCount: summary.dirtyPackageCount,
            newPackageCount: summary.newPackageCount,
            sourceUpdatePackageCount: summary.sourceUpdatePackageCount,
            conflictPackageCount: summary.conflictPackageCount,
            chapterTargets: chapterTargets
        )
    }

    static func deleteH3PackageEverywhere(
        sourceFile: String,
        sourceID: String,
        excludingNotebookURL: URL? = nil,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> TeachingH3PackageDeletionSummary {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let summary = try performDeleteH3PackageEverywhere(
                        sourceFile: sourceFile,
                        sourceID: sourceID,
                        excludingNotebookURL: excludingNotebookURL,
                        progress: progress
                    )
                    continuation.resume(returning: summary)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func performDeleteH3PackageEverywhere(
        sourceFile: String,
        sourceID: String,
        excludingNotebookURL: URL?,
        progress: (@Sendable (Int, Int) -> Void)?
    ) throws -> TeachingH3PackageDeletionSummary {
        let trimmedSourceFile = sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSourceID = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSourceFile.isEmpty, !trimmedSourceID.isEmpty else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 4701,
                userInfo: [NSLocalizedDescriptionKey: "母本身份无效，无法删除。"]
            )
        }

        var summary = TeachingH3PackageDeletionSummary()

        // 1. 删除所有随堂笔记中引用该母本H3的包。
        let workspace = try ArchiveStorage.ensureWorkspace()
        let notebookURLs = try collectRegularFilesRecursively(root: workspace).filter {
            $0.pathExtension.caseInsensitiveCompare("csv") == .orderedSame
                && $0.lastPathComponent.hasPrefix("随堂笔记_")
        }.sorted { $0.path < $1.path }
        let excludingPath = excludingNotebookURL?.standardizedFileURL.path
        progress?(0, notebookURLs.count)
        for (offset, notebookURL) in notebookURLs.enumerated() {
            defer { progress?(offset + 1, notebookURLs.count) }
            if let excludingPath, notebookURL.standardizedFileURL.path == excludingPath { continue }
            startDownloadingUbiquitousItemIfNeeded(notebookURL)
            // 读失败必须报告，不能静默跳过后宣称清库成功。
            let payload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
            var document = payload.0
            let meta = payload.1
            var removedCount = 0
            while let index = document.nodes.firstIndex(where: { node in
                node.level == 3
                    && node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(trimmedSourceID) == .orderedSame
                    && node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedSourceFile
            }) {
                let removed = document.removeH3Package(startingAt: index)
                guard removed > 0 else { break }
                removedCount += 1
            }
            if removedCount > 0 {
                try NodeMarkdownFileManager.write(document: document, meta: meta, to: notebookURL)
                summary.updatedNotebookCount += 1
                summary.removedNotebookPackageCount += removedCount
            }
        }

        // 2. 删除母本中的对应H3包。
        guard let sourceURL = try sourceURLFromRelative(trimmedSourceFile) else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 4702,
                userInfo: [NSLocalizedDescriptionKey: "母本路径无效。"]
            )
        }
        startDownloadingUbiquitousItemIfNeeded(sourceURL)
        guard let payload = try? NodeMarkdownFileManager.read(fileURL: sourceURL) else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 4703,
                userInfo: [NSLocalizedDescriptionKey: "无法读取母本文件。"]
            )
        }
        var sourceDocument = payload.0
        let sourceMeta = payload.1
        guard let targetIndex = sourceDocument.nodes.firstIndex(where: {
            $0.level == 3
                && $0.id.uuidString.caseInsensitiveCompare(trimmedSourceID) == .orderedSame
        }) else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 4704,
                userInfo: [NSLocalizedDescriptionKey: "母本中未找到对应H3包。"]
            )
        }
        guard sourceDocument.removeH3Package(startingAt: targetIndex) > 0 else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 4705,
                userInfo: [NSLocalizedDescriptionKey: "母本H3包删除失败。"]
            )
        }
        try NodeMarkdownFileManager.write(document: sourceDocument, meta: sourceMeta, to: sourceURL)
        summary.removedSourcePackageCount = 1

        return summary
    }

    static func insertLessonPackagesIntoNotebook(
        student: TeachingStudentItem,
        pickedRows: [ChecklistTemplateRow],
        completionChecklistFileURL: URL? = nil,
        insertionAnchorOverride: TeachingCourseInsertAnchor? = nil,
        usesStoredActiveRow: Bool = true,
        diagnosticID: String = "-"
    ) async throws -> TeachingCourseInsertSummary {
        let operationStart = TeachingCourseDiagnostic116.now()
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) workflow请求 student=\(student.name) anchor=\(String(describing: insertionAnchorOverride)) storedAnchor=\(usesStoredActiveRow) "
                + TeachingCourseDiagnostic116.rowSummary(pickedRows)
        )
        let result = try await runStudentFolderTransaction(student: student, operation: "insertLessonPackagesIntoNotebook") {
            let transactionStart = TeachingCourseDiagnostic116.now()
            let notebookURL = try notebookURL(for: student)
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 已进入学生目录事务 notebook=\(notebookURL.lastPathComponent) wait=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: operationStart)))ms"
            )
            let undoStart = TeachingCourseDiagnostic116.now()
            try persistInsertUndoSnapshot(student: student, notebookURL: notebookURL)
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 撤销快照完成 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: undoStart)))ms"
            )
            let notebookReadStart = TeachingCourseDiagnostic116.now()
            var notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 随堂读盘完成 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: notebookReadStart)))ms nodes=\(notebookPayload.0.nodes.count)"
            )
            let storedActiveRowIndex = usesStoredActiveRow
                ? await TeachingCourseEditingAnchorStore.shared.activeRow(filePath: notebookURL.path)
                : nil
            let activeRowIndex: Int? = {
                switch insertionAnchorOverride {
                case .documentEnd:
                    return nil
                case let .node(nodeID):
                    return notebookPayload.0.nodes.firstIndex { $0.id == nodeID }
                case nil:
                    return storedActiveRowIndex
                }
            }()
            let candidateRows = pickedRows.filter { row in
                row.level == 3
                    && row.status == 0
                    && !row.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !row.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let orderedRows = candidateRows
            let wrongLevelCount = pickedRows.filter { $0.level != 3 }.count
            let completedCount = pickedRows.filter { $0.status != 0 }.count
            let missingSourceFileCount = pickedRows.filter {
                $0.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.count
            let missingSourceIDCount = pickedRows.filter {
                $0.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.count
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 候选过滤 picked=\(pickedRows.count) candidate=\(orderedRows.count) wrongLevel=\(wrongLevelCount) completed=\(completedCount) missingFile=\(missingSourceFileCount) missingID=\(missingSourceIDCount) activeRow=\(activeRowIndex.map(String.init) ?? "nil")"
            )
            guard !orderedRows.isEmpty else {
                TeachingCourseDiagnostic116.record("op=\(diagnosticID) workflow终止 reason=候选为空")
                return TeachingCourseInsertSummary(
                    insertedPackageCount: 0,
                    skippedPackageCount: pickedRows.count,
                    firstInsertedRowIndex: nil,
                    canUndo: false,
                    insertedH3Titles: []
                )
            }

            var sourceCache: [String: NodeMarkdownDocument] = [:]
            var packagesToInsert: [[NodeMarkdownNode]] = []
            var insertedH3Titles: [String] = []
            var skippedCount = max(0, pickedRows.count - orderedRows.count)
            var handledRows: [ChecklistTemplateRow] = []
            var existingPackageKeys = completedLessonPackageKeys(in: notebookPayload.0)
            var existingPackageIDs = completedLessonPackageIDs(in: notebookPayload.0)
            var existingIDCount = 0
            var existingKeyCount = 0
            var invalidSourcePathCount = 0
            var missingSourceRangeCount = 0
            var emptyPackageCount = 0
            var migratedIdentityPackageCount = 0
            var migratedIdentityNodeCount = 0
            var migratedNotebookCount = 0
            var reservedNodeIDs = Set(notebookPayload.0.nodes.map(\.id))

            for (offset, row) in orderedRows.enumerated() {
                if let sourceUUID = UUID(uuidString: row.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)),
                   existingPackageIDs.contains(sourceUUID) {
                    existingIDCount += 1
                    skippedCount += 1
                    handledRows.append(row)
                    continue
                }
                if let packageKey = lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID),
                   existingPackageKeys.contains(packageKey) {
                    existingKeyCount += 1
                    skippedCount += 1
                    handledRows.append(row)
                    continue
                }
                guard let sourceURL = try sourceURLFromRelative(row.sourceFile) else {
                    invalidSourcePathCount += 1
                    skippedCount += 1
                    continue
                }
                var sourceDocument: NodeMarkdownDocument
                if let cached = sourceCache[sourceURL.path] {
                    sourceDocument = cached
                } else {
                    let sourceReadStart = TeachingCourseDiagnostic116.now()
                    let payload: (NodeMarkdownDocument, NodeMarkdownFileMeta)
                    do {
                        payload = try NodeMarkdownFileManager.read(fileURL: sourceURL)
                    } catch {
                        TeachingCourseDiagnostic116.record(
                            "op=\(diagnosticID) 母本读取异常 offset=\(offset) file=\(sourceURL.lastPathComponent) sourceID=\(String(row.sourceID.prefix(8))) type=\(String(reflecting: type(of: error))) message=\(error.localizedDescription)"
                        )
                        throw error
                    }
                    TeachingCourseDiagnostic116.record(
                        "op=\(diagnosticID) 母本首次读取 file=\(sourceURL.lastPathComponent) nodes=\(payload.0.nodes.count) duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: sourceReadStart)))ms"
                    )
                    sourceCache[sourceURL.path] = payload.0
                    sourceDocument = payload.0
                }
                guard let sourceRange = h3PackageRange(in: sourceDocument.nodes, sourceID: row.sourceID) else {
                    missingSourceRangeCount += 1
                    skippedCount += 1
                    continue
                }
                var package = Array(sourceDocument.nodes[sourceRange.start..<sourceRange.end])
                if package.isEmpty {
                    emptyPackageCount += 1
                    skippedCount += 1
                    continue
                }
                let collisions = Set(package.map(\.id)).intersection(reservedNodeIDs)
                if !collisions.isEmpty {
                    guard let root = package.first, !collisions.contains(root.id) else {
                        throw NSError(
                            domain: "TeachingCourseWorkflowService",
                            code: 8118,
                            userInfo: [NSLocalizedDescriptionKey: "H3根UUID与随堂既有节点冲突，无法自动迁移：\(row.task)"]
                        )
                    }
                    let migration = try TeachingLessonWashService.reassignLinkedPackageDescendantIDs(
                        sourceFile: row.sourceFile,
                        sourceID: row.sourceID
                    )
                    sourceDocument = migration.sourceDocument
                    // Identity migration may have rewritten this notebook as well.
                    notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
                    sourceCache[sourceURL.path] = sourceDocument
                    package = migration.package
                    migratedIdentityPackageCount += 1
                    migratedIdentityNodeCount += migration.reassignedNodeCount
                    migratedNotebookCount += migration.updatedNotebookCount
                    let remainingCollisions = Set(package.map(\.id)).intersection(reservedNodeIDs)
                    guard remainingCollisions.isEmpty else {
                        throw NSError(
                            domain: "TeachingCourseWorkflowService",
                            code: 8119,
                            userInfo: [NSLocalizedDescriptionKey: "H3包完成身份迁移后仍存在UUID冲突：\(row.task)"]
                        )
                    }
                    TeachingCourseDiagnostic116.record(
                        "op=\(diagnosticID) 包身份迁移 source=\(row.sourceFile)#\(String(row.sourceID.prefix(8))) reassigned=\(migration.reassignedNodeCount) notebooks=\(migration.updatedNotebookCount)"
                    )
                }
                package[0].sourceID = row.sourceID
                package[0].sourceFile = row.sourceFile
                packagesToInsert.append(package)
                reservedNodeIDs.formUnion(package.map(\.id))
                insertedH3Titles.append(package[0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? row.task : package[0].text)
                handledRows.append(row)
                if let packageKey = lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID) {
                    existingPackageKeys.insert(packageKey)
                }
                existingPackageIDs.insert(package[0].id)
            }

            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 包解析汇总 accepted=\(packagesToInsert.count) acceptedNodes=\(packagesToInsert.reduce(0) { $0 + $1.count }) skipped=\(skippedCount) existingID=\(existingIDCount) existingKey=\(existingKeyCount) invalidPath=\(invalidSourcePathCount) missingRange=\(missingSourceRangeCount) emptyPackage=\(emptyPackageCount) migratedPackages=\(migratedIdentityPackageCount) migratedNodes=\(migratedIdentityNodeCount) migratedNotebooks=\(migratedNotebookCount) sourceFiles=\(sourceCache.count) handled=\(handledRows.count)"
            )

            if packagesToInsert.isEmpty {
                if let completionChecklistFileURL, !handledRows.isEmpty {
                    try markCompletionChecklistRowsDone(
                        checklistURL: completionChecklistFileURL,
                        pickedRows: handledRows
                    )
                }
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) workflow终止 reason=无待插入包 skipped=\(skippedCount)"
                )
                return TeachingCourseInsertSummary(
                    insertedPackageCount: 0,
                    skippedPackageCount: skippedCount,
                    firstInsertedRowIndex: nil,
                    canUndo: false,
                    insertedH3Titles: []
                )
            }

            removeTrailingBlankNodesBeforeCourseInsert(from: &notebookPayload.0)
            var insertIndex = insertionIndexForCourseInsert(
                document: notebookPayload.0,
                activeRowIndex: activeRowIndex
            )
            let firstInsertedRowIndex = insertIndex
            let beforeInsertNodeCount = notebookPayload.0.nodes.count
            for package in packagesToInsert {
                notebookPayload.0.nodes.insert(contentsOf: package, at: insertIndex)
                insertIndex += package.count
            }
            _ = notebookPayload.0.ensureTrailingBlankLine(defaultLevel: 1)
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 内存插入完成 firstRow=\(firstInsertedRowIndex) beforeNodes=\(beforeInsertNodeCount) afterNodes=\(notebookPayload.0.nodes.count) packages=\(packagesToInsert.count)"
            )
            for (offset, node) in packagesToInsert.joined().enumerated().filter({ $0.element.level == 3 }).prefix(8) {
                TeachingH3InsertDiagnostic123.record("op=\(diagnosticID) stage=写盘前H3 node=\(node.id) sourceID=\(node.sourceID) row=\(firstInsertedRowIndex + offset) level=\(node.level) chars=\(node.text.utf16.count)")
            }
            let writeStart = TeachingCourseDiagnostic116.now()
            let writtenDigest = try NodeMarkdownFileManager.writeReturningDigest(document: notebookPayload.0, meta: notebookPayload.1, to: notebookURL)
            TeachingH3InsertDiagnostic123.record("op=\(diagnosticID) stage=写盘成功 packages=\(packagesToInsert.count) nodes=\(notebookPayload.0.nodes.count)")
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 随堂写盘完成 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: writeStart)))ms file=\(notebookURL.lastPathComponent)"
            )
            try appendInsertedH3TitlesToClassInfoIfExists(student: student, on: Date(), titles: insertedH3Titles)
            NotificationCenter.default.post(
                name: .teachingNotebookDidPersistChange,
                object: nil,
                userInfo: ["filePath": notebookURL.path, "reason": "courseInsert"]
            )

            if let completionChecklistFileURL {
                let checklistStart = TeachingCourseDiagnostic116.now()
                try markCompletionChecklistRowsDone(
                    checklistURL: completionChecklistFileURL,
                    pickedRows: handledRows
                )
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) 完成清单回写结束 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: checklistStart)))ms handled=\(handledRows.count)"
                )
            }

            let summary = TeachingCourseInsertSummary(
                insertedPackageCount: packagesToInsert.count,
                skippedPackageCount: skippedCount,
                firstInsertedRowIndex: firstInsertedRowIndex,
                canUndo: true,
                insertedH3Titles: insertedH3Titles,
                insertedNodes: packagesToInsert.flatMap { $0 },
                writtenDocument: notebookPayload.0,
                writtenDigest: writtenDigest
            )
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) 学生目录事务即将返回 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: transactionStart)))ms inserted=\(summary.insertedPackageCount) skipped=\(summary.skippedPackageCount) insertedNodes=\(summary.insertedNodes.count)"
            )
            return summary
        }
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) workflow最终返回 totalDuration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: operationStart)))ms inserted=\(result.insertedPackageCount) skipped=\(result.skippedPackageCount)"
        )
        return result
    }

    private static func markCompletionChecklistRowsDone(
        checklistURL: URL,
        pickedRows: [ChecklistTemplateRow]
    ) throws {
        guard !pickedRows.isEmpty else { return }
        guard FileManager.default.fileExists(atPath: checklistURL.path) else { return }
        var payload = try ArchiveStorage.readChecklistDocument(fileURL: checklistURL)
        let pickedIDs = Set(pickedRows.map(\.id))
        let pickedPackageKeys = Set(pickedRows.compactMap { row in
            lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID)
        })
        guard !pickedIDs.isEmpty || !pickedPackageKeys.isEmpty else { return }
        var touched = false
        for index in payload.0.indices {
            guard payload.0[index].level == 3 else { continue }
            let rowPackageKey = lessonPackageKey(
                sourceFile: payload.0[index].sourceFile,
                sourceID: payload.0[index].sourceID
            )
            let shouldMarkDone = pickedIDs.contains(payload.0[index].id)
                || rowPackageKey.map { pickedPackageKeys.contains($0) } == true
            if shouldMarkDone, payload.0[index].status != 1 {
                payload.0[index].status = 1
                touched = true
            }
        }
        guard touched else { return }
        try ArchiveStorage.writeChecklistDocument(
            fileURL: checklistURL,
            rows: payload.0,
            meta: payload.1
        )
    }

    private static func latestUnfinishedPickedRows(
        _ pickedRows: [ChecklistTemplateRow],
        completionChecklistFileURL: URL?
    ) throws -> [ChecklistTemplateRow] {
        guard !pickedRows.isEmpty else { return [] }
        guard let completionChecklistFileURL,
              FileManager.default.fileExists(atPath: completionChecklistFileURL.path) else {
            return pickedRows.filter { $0.status == 0 }
        }

        let payload = try ArchiveStorage.readChecklistDocument(fileURL: completionChecklistFileURL)
        let unfinishedIDs = Set(
            payload.0
                .filter { $0.level == 3 && $0.status == 0 }
                .map(\.id)
        )
        let unfinishedPackageKeys = Set(
            payload.0.compactMap { row -> String? in
                guard row.level == 3, row.status == 0 else { return nil }
                return lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID)
            }
        )

        return pickedRows.filter { row in
            if unfinishedIDs.contains(row.id) {
                return true
            }
            guard let key = lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID) else {
                return false
            }
            return unfinishedPackageKeys.contains(key)
        }
    }

    private static func completedLessonPackageKeys(in document: NodeMarkdownDocument) -> Set<String> {
        Set(document.nodes.compactMap { node in
            guard node.level == 3 else { return nil }
            return lessonPackageKey(sourceFile: node.sourceFile, sourceID: node.sourceID)
        })
    }

    /// UUID是H3包跨改名、跨文件移动后仍不变化的身份。插入前先按UUID拦截，
    /// 不能只依赖SourceFile，否则母本改名后同一个包仍可能被再次选中插入。
    private static func completedLessonPackageIDs(in document: NodeMarkdownDocument) -> Set<UUID> {
        Set(document.nodes.compactMap { node in
            guard node.level == 3 else { return nil }
            if let linkedID = UUID(uuidString: node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return linkedID
            }
            return node.id
        })
    }

    private static func lessonPackageKey(sourceFile: String, sourceID: String) -> String? {
        let file = sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !file.isEmpty, !id.isEmpty else { return nil }
        return "\(file.lowercased())#\(id.lowercased())"
    }

    static func undoLastLessonPackageInsert(student: TeachingStudentItem) async throws -> Bool {
        try await runStudentFolderTransaction(student: student, operation: "undoLastLessonPackageInsert") {
            let snapshotURL = try insertUndoSnapshotURL(for: student)
            guard FileManager.default.fileExists(atPath: snapshotURL.path) else {
                return false
            }
            let data = try Data(contentsOf: snapshotURL)
            var stack = try JSONDecoder().decode(TeachingCourseInsertUndoStack.self, from: data)
            guard let snapshot = stack.snapshots.popLast() else {
                try? FileManager.default.removeItem(at: snapshotURL)
                return false
            }
            let notebookURL = try notebookURL(for: student)
            let parent = notebookURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            guard let snapshotText = String(data: snapshot.notebookData, encoding: .utf8) else {
                throw NSError(
                    domain: "TeachingCourseWorkflowService",
                    code: 7836,
                    userInfo: [NSLocalizedDescriptionKey: "撤销快照不是有效的UTF-8 NodeMarkdown文件。"]
                )
            }
            var snapshotPayload = NodeMarkdownFileManager.read(
                rawText: snapshotText,
                fileTitleFallback: notebookURL.deletingPathExtension().lastPathComponent
            )
            let currentMeta = try NodeMarkdownFileManager.read(fileURL: notebookURL).1
            snapshotPayload.1.diskDigest = currentMeta.diskDigest
            snapshotPayload.1.diskPath = currentMeta.diskPath
            try NodeMarkdownFileManager.write(
                document: snapshotPayload.0,
                meta: snapshotPayload.1,
                to: notebookURL
            )
            if stack.snapshots.isEmpty {
                try FileManager.default.removeItem(at: snapshotURL)
            } else {
                let stackData = try JSONEncoder().encode(stack)
                try stackData.write(to: snapshotURL, options: .atomic)
            }
            return true
        }
    }

    static func checkStudentConsistency(student: TeachingStudentItem) throws -> TeachingCourseConsistencySummary {
        var checked = 0
        var issues: [TeachingCourseConsistencyIssue] = []
        let fileManager = FileManager.default

        let studentFolder = try studentFolderURL(for: student)
        checked += 1
        if !fileManager.fileExists(atPath: studentFolder.path) {
            issues.append(
                TeachingCourseConsistencyIssue(
                    code: .missingStudentFolder,
                    message: "学生目录缺失",
                    context: nil,
                    fixable: true
                )
            )
            return TeachingCourseConsistencySummary(checkedItemCount: checked, issueItems: issues)
        }

        let notebookFile = try notebookURL(for: student)
        checked += 1
        if !fileManager.fileExists(atPath: notebookFile.path) {
            issues.append(
                TeachingCourseConsistencyIssue(
                    code: .missingNotebook,
                    message: "随堂笔记缺失",
                    context: nil,
                    fixable: true
                )
            )
        } else {
            let expectedNotebookName = "随堂笔记_\(student.name).CSV"
            if notebookFile.lastPathComponent != expectedNotebookName {
                issues.append(
                    TeachingCourseConsistencyIssue(
                        code: .notebookFileNameMismatch,
                        message: "随堂笔记文件名不规范：\(notebookFile.lastPathComponent)",
                        context: expectedNotebookName,
                        fixable: false
                    )
                )
            }
            if let notebookPayload = try? NodeMarkdownFileManager.read(fileURL: notebookFile) {
                let metaType = notebookPayload.1.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let allowedTypes: Set<String> = ["nodemarkdown", "nodesmarkdown", "lessonplan"]
                if !allowedTypes.contains(metaType) {
                    issues.append(
                        TeachingCourseConsistencyIssue(
                            code: .notebookMetaTypeMismatch,
                            message: "随堂笔记META类型异常：\(notebookPayload.1.type)",
                            context: notebookPayload.1.type,
                            fixable: true
                        )
                    )
                }

                let packageRanges = h3PackageRanges(in: notebookPayload.0.nodes)
                var sourceIDSet: Set<String> = []
                for packageRange in packageRanges {
                    guard notebookPayload.0.nodes.indices.contains(packageRange.start) else { continue }
                    let rootNode = notebookPayload.0.nodes[packageRange.start]
                    let sourceID = rootNode.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
                    let sourceFile = rootNode.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !sourceID.isEmpty, !sourceFile.isEmpty else { continue }

                    if sourceIDSet.contains(sourceID) {
                        issues.append(
                            TeachingCourseConsistencyIssue(
                                code: .notebookDuplicateSourceID,
                                message: "随堂笔记存在重复SourceID：\(sourceID)",
                                context: sourceID,
                                fixable: false
                            )
                        )
                    } else {
                        sourceIDSet.insert(sourceID)
                    }

                    guard let sourceURL = try sourceURLFromRelative(sourceFile),
                          fileManager.fileExists(atPath: sourceURL.path) else {
                        issues.append(
                            TeachingCourseConsistencyIssue(
                                code: .notebookBrokenSourceFile,
                                message: "SourceFile失效：\(sourceFile)",
                                context: sourceFile,
                                fixable: false
                            )
                        )
                        continue
                    }
                    if let sourcePayload = try? NodeMarkdownFileManager.read(fileURL: sourceURL),
                       h3PackageRange(in: sourcePayload.0.nodes, sourceID: sourceID) == nil {
                        issues.append(
                            TeachingCourseConsistencyIssue(
                                code: .notebookBrokenSourceID,
                                message: "SourceID断链：\(sourceID)",
                                context: sourceID,
                                fixable: false
                            )
                        )
                    }
                }
            } else {
                issues.append(
                    TeachingCourseConsistencyIssue(
                        code: .corruptedNotebook,
                        message: "随堂笔记损坏",
                        context: nil,
                        fixable: true
                    )
                )
            }
        }

        let studentInfoFile = try studentInfoFileURL(student: student)
        checked += 1
        if !fileManager.fileExists(atPath: studentInfoFile.path) {
            issues.append(
                TeachingCourseConsistencyIssue(
                    code: .missingStudentInfo,
                    message: "学生信息文件缺失",
                    context: nil,
                    fixable: true
                )
            )
        } else if (try? ArchiveStorage.readSingleListDocument(fileURL: studentInfoFile)) == nil {
            issues.append(
                TeachingCourseConsistencyIssue(
                    code: .corruptedStudentInfo,
                    message: "学生信息文件损坏",
                    context: nil,
                    fixable: true
                )
            )
        }

        let effective = try resolveEffectiveSettings(student: student)
        let lessonPlanFolderIDs = try selectedLessonPlanFolders(effectiveSettings: effective)
        for folderID in lessonPlanFolderIDs {
            checked += 1
            let folderURL = try lessonFolderURL(for: folderID)
            if !fileManager.fileExists(atPath: folderURL.path) {
                issues.append(
                    TeachingCourseConsistencyIssue(
                        code: .missingLessonFolder,
                        message: "教案目录缺失：\(folderID)",
                        context: folderID,
                        fixable: true
                    )
                )
            }
        }

        checked += 1
        if let syncBasePath = effective.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines), !syncBasePath.isEmpty {
            let syncBaseURL = URL(fileURLWithPath: syncBasePath, isDirectory: true)
            let pdfFolderURL: URL = {
                if syncBaseURL.lastPathComponent == "1·教案" {
                    return syncBaseURL
                }
                return syncBaseURL.appendingPathComponent("1·教案", isDirectory: true)
            }()
            if !fileManager.fileExists(atPath: pdfFolderURL.path) {
                issues.append(
                    TeachingCourseConsistencyIssue(
                        code: .missingSyncPDFFolder,
                        message: "同步PDF目录缺失",
                        context: pdfFolderURL.path,
                        fixable: true
                    )
                )
            }
        } else {
            issues.append(
                TeachingCourseConsistencyIssue(
                    code: .missingSyncBasePath,
                    message: "未配置同步基础目录",
                    context: nil,
                    fixable: false
                )
            )
        }

        return TeachingCourseConsistencySummary(checkedItemCount: checked, issueItems: issues)
    }

    static func fixStudentConsistency(
        student: TeachingStudentItem,
        strategy: TeachingCourseRepairStrategy = .standard
    ) throws -> TeachingCourseConsistencyFixSummary {
        let result = try fixConsistencyForStudents(
            students: [student],
            reportsByStudent: nil,
            strategy: strategy
        )
        return result.summary
    }

    static func fixStudentConsistencyIssues(
        student: TeachingStudentItem,
        issues: [TeachingCourseConsistencyIssue],
        strategy: TeachingCourseRepairStrategy = .standard
    ) throws -> TeachingCourseConsistencyFixSummary {
        let reports = [
            student.name: TeachingCourseConsistencySummary(
                checkedItemCount: issues.count,
                issueItems: issues
            )
        ]
        let result = try fixConsistencyForStudents(
            students: [student],
            reportsByStudent: reports,
            strategy: strategy
        )
        return result.summary
    }

    static func fixConsistencyForStudents(
        students: [TeachingStudentItem],
        reportsByStudent: [String: TeachingCourseConsistencySummary]?,
        strategy: TeachingCourseRepairStrategy
    ) throws -> TeachingCourseConsistencyBulkFixResult {
        guard !students.isEmpty else {
            return TeachingCourseConsistencyBulkFixResult(
                summary: TeachingCourseConsistencyFixSummary(
                    requestedIssueCount: 0,
                    fixedIssueCount: 0,
                    skippedIssueCount: 0
                ),
                reportsByStudent: [:]
            )
        }

        let issueMapByStudentID = try buildIssueMap(
            students: students,
            reportsByStudent: reportsByStudent
        )
        let requestedIssueCount = issueMapByStudentID.values.reduce(0) { $0 + $1.count }
        guard requestedIssueCount > 0 else {
            let refreshed = try buildConsistencyReports(students: students)
            return TeachingCourseConsistencyBulkFixResult(
                summary: TeachingCourseConsistencyFixSummary(
                    requestedIssueCount: 0,
                    fixedIssueCount: 0,
                    skippedIssueCount: 0
                ),
                reportsByStudent: refreshed
            )
        }

        let batchID = UUID().uuidString
        let studentByID = Dictionary(uniqueKeysWithValues: students.map { ($0.id, $0) })
        var studentSnapshots: [String: TeachingCourseFolderSnapshot] = [:]
        for student in students {
            let folderURL = try studentFolderURL(for: student)
            studentSnapshots[student.id.uuidString] = try captureStudentFolderSnapshot(studentFolderURL: folderURL)
        }

        let externalPaths = try collectExternalRepairPaths(
            studentByID: studentByID,
            issueMapByStudentID: issueMapByStudentID
        )
        var externalSnapshots: [String: TeachingCourseFolderSnapshot] = [:]
        for path in externalPaths {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            externalSnapshots[path] = try captureStudentFolderSnapshot(studentFolderURL: url)
        }

        var fixedIssueCount = 0
        var skippedIssueCount = 0
        do {
            for student in students {
                let issues = issueMapByStudentID[student.id] ?? []
                let result = try applyConsistencyFixes(
                    student: student,
                    issues: issues,
                    strategy: strategy
                )
                fixedIssueCount += result.fixed
                skippedIssueCount += result.skipped
            }
            let refreshedReports = try buildConsistencyReports(students: students)
            let summary = TeachingCourseConsistencyFixSummary(
                requestedIssueCount: requestedIssueCount,
                fixedIssueCount: fixedIssueCount,
                skippedIssueCount: skippedIssueCount,
                repairBatchID: batchID
            )
            try appendRepairAuditBatch(
                batchID: batchID,
                strategy: strategy,
                studentByID: studentByID,
                studentIssueMapByID: issueMapByStudentID,
                studentSnapshots: studentSnapshots,
                externalSnapshots: externalSnapshots,
                summary: summary
            )
            return TeachingCourseConsistencyBulkFixResult(
                summary: summary,
                reportsByStudent: refreshedReports
            )
        } catch {
            for student in students {
                let folderURL = try studentFolderURL(for: student)
                if let snapshot = studentSnapshots[student.id.uuidString] {
                    try? restoreStudentFolderSnapshot(snapshot, studentFolderURL: folderURL)
                }
            }
            for (path, snapshot) in externalSnapshots {
                try? restoreStudentFolderSnapshot(snapshot, studentFolderURL: URL(fileURLWithPath: path, isDirectory: true))
            }
            throw error
        }
    }

    static func rollbackLatestConsistencyRepairBatch() throws -> TeachingCourseConsistencyFixSummary {
        let latestURL = try latestRepairAuditPointerURL()
        guard FileManager.default.fileExists(atPath: latestURL.path) else {
            return TeachingCourseConsistencyFixSummary(
                requestedIssueCount: 0,
                fixedIssueCount: 0,
                skippedIssueCount: 0,
                repairBatchID: nil,
                rolledBackStudentCount: 0
            )
        }
        let latestData = try Data(contentsOf: latestURL)
        let pointer = try JSONDecoder().decode(TeachingCourseRepairAuditPointer.self, from: latestData)
        let batchURL = try repairAuditBatchURL(batchID: pointer.latestBatchID)
        guard FileManager.default.fileExists(atPath: batchURL.path) else {
            return TeachingCourseConsistencyFixSummary(
                requestedIssueCount: 0,
                fixedIssueCount: 0,
                skippedIssueCount: 0,
                repairBatchID: nil,
                rolledBackStudentCount: 0
            )
        }
        let batchData = try Data(contentsOf: batchURL)
        let batch = try JSONDecoder().decode(TeachingCourseRepairAuditBatch.self, from: batchData)

        var restoredStudents = 0
        for (studentID, snapshot) in batch.studentSnapshotsByID {
            guard let studentName = batch.studentNameByID[studentID] else { continue }
            let student = TeachingStudentItem(id: UUID(uuidString: studentID) ?? UUID(), name: studentName)
            let folderURL = try studentFolderURL(for: student)
            try restoreStudentFolderSnapshot(snapshot, studentFolderURL: folderURL)
            restoredStudents += 1
        }
        for (path, snapshot) in batch.externalSnapshotsByPath {
            try restoreStudentFolderSnapshot(snapshot, studentFolderURL: URL(fileURLWithPath: path, isDirectory: true))
        }

        try FileManager.default.removeItem(at: batchURL)
        let remaining = try listRepairAuditBatchIDsSortedDescending()
        if let next = remaining.first {
            let newPointer = TeachingCourseRepairAuditPointer(latestBatchID: next)
            let pointerData = try JSONEncoder().encode(newPointer)
            try pointerData.write(to: latestURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: latestURL)
        }

        return TeachingCourseConsistencyFixSummary(
            requestedIssueCount: batch.summary.requestedIssueCount,
            fixedIssueCount: 0,
            skippedIssueCount: 0,
            repairBatchID: batch.batchID,
            rolledBackStudentCount: restoredStudents
        )
    }

    static func loadRecentSyncConflicts(student: TeachingStudentItem, limit: Int = 50) throws -> [String] {
        try loadRecentSyncConflictItems(student: student, limit: limit).map(\.displayText)
    }

    static func loadRecentSyncConflictItems(
        student: TeachingStudentItem,
        limit: Int = 50
    ) throws -> [TeachingCourseSyncConflictItem] {
        let logURL = try syncConflictLogURL(student: student)
        guard FileManager.default.fileExists(atPath: logURL.path) else { return [] }
        let text = try String(contentsOf: logURL, encoding: .utf8)
        let lines = text.split(separator: "\n").suffix(max(1, limit))
        return lines.compactMap { line in
            guard let data = String(line).data(using: .utf8),
                  let record = try? JSONDecoder().decode(TeachingCourseSyncConflictRecord.self, from: data) else {
                return nil
            }
            return TeachingCourseSyncConflictItem(
                timestamp: record.timestamp,
                sourceFile: record.sourceFile,
                sourceID: record.sourceID,
                note: record.note
            )
        }
    }

    static func clearSyncConflicts(student: TeachingStudentItem) throws {
        let logURL = try syncConflictLogURL(student: student)
        if FileManager.default.fileExists(atPath: logURL.path) {
            try FileManager.default.removeItem(at: logURL)
        }
    }

    static func resolveSyncConflict(
        student: TeachingStudentItem,
        item: TeachingCourseSyncConflictItem,
        action: TeachingCourseConflictResolutionAction
    ) async throws -> String {
        try await runStudentFolderTransaction(student: student, operation: "resolveSyncConflict") {
            let notebookFileURL = try notebookURL(for: student)
            var notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookFileURL)
            guard let notebookRange = h3PackageRange(in: notebookPayload.0.nodes, sourceID: item.sourceID) else {
                throw NSError(
                    domain: "TeachingCourseWorkflowService",
                    code: 4101,
                    userInfo: [NSLocalizedDescriptionKey: "笔记中未找到冲突包：\(item.sourceID)"]
                )
            }

            var notebookPackage = Array(notebookPayload.0.nodes[notebookRange.start..<notebookRange.end])
            notebookPackage = clearConflictMarkers(in: notebookPackage)

            switch action {
            case .acceptSource:
                guard let sourceURL = try sourceURLFromRelative(item.sourceFile) else {
                    throw NSError(
                        domain: "TeachingCourseWorkflowService",
                        code: 4102,
                        userInfo: [NSLocalizedDescriptionKey: "母本路径不存在：\(item.sourceFile)"]
                    )
                }
                let sourcePayload = try NodeMarkdownFileManager.read(fileURL: sourceURL)
                guard let sourceRange = h3PackageRange(in: sourcePayload.0.nodes, sourceID: item.sourceID) else {
                    throw NSError(
                        domain: "TeachingCourseWorkflowService",
                        code: 4103,
                        userInfo: [NSLocalizedDescriptionKey: "母本中未找到冲突包：\(item.sourceID)"]
                    )
                }
                var sourcePackage = Array(sourcePayload.0.nodes[sourceRange.start..<sourceRange.end])
                sourcePackage = clearConflictMarkers(in: sourcePackage)
                notebookPayload.0.nodes.replaceSubrange(notebookRange.start..<notebookRange.end, with: sourcePackage)
                try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookFileURL)

            case .acceptNotebook:
                guard let sourceURL = try sourceURLFromRelative(item.sourceFile) else {
                    throw NSError(
                        domain: "TeachingCourseWorkflowService",
                        code: 4104,
                        userInfo: [NSLocalizedDescriptionKey: "母本路径不存在：\(item.sourceFile)"]
                    )
                }
                var sourcePayload = try NodeMarkdownFileManager.read(fileURL: sourceURL)
                guard let sourceRange = h3PackageRange(in: sourcePayload.0.nodes, sourceID: item.sourceID) else {
                    throw NSError(
                        domain: "TeachingCourseWorkflowService",
                        code: 4105,
                        userInfo: [NSLocalizedDescriptionKey: "母本中未找到冲突包：\(item.sourceID)"]
                    )
                }
                sourcePayload.0.nodes.replaceSubrange(sourceRange.start..<sourceRange.end, with: notebookPackage)
                try NodeMarkdownFileManager.write(document: sourcePayload.0, meta: sourcePayload.1, to: sourceURL)
                notebookPayload.0.nodes.replaceSubrange(notebookRange.start..<notebookRange.end, with: notebookPackage)
                try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookFileURL)

            case .clearMarker:
                notebookPayload.0.nodes.replaceSubrange(notebookRange.start..<notebookRange.end, with: notebookPackage)
                try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookFileURL)
            }

            var baselineMap = (try? loadSyncBaselineMap(student: student)) ?? [:]
            let baselineKey = syncBaselineKey(sourceFile: item.sourceFile, sourceID: item.sourceID)
            baselineMap[baselineKey] = packageDigest(notebookPackage)
            try saveSyncBaselineMap(baselineMap, student: student)

            try removeSyncConflictRecords(student: student, sourceFile: item.sourceFile, sourceID: item.sourceID)

            return "\(action.displayName)完成：\(item.sourceFile)#\(item.sourceID)"
        }
    }

    static func searchAuditLogs(
        keyword: String,
        limit: Int = 200
    ) throws -> [TeachingCourseAuditLogItem] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let loweredKeyword = trimmedKeyword.lowercased()
        let systemFolder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
        let fileManager = FileManager.default
        var results: [TeachingCourseAuditLogItem] = []

        let transactionLog = systemFolder.appendingPathComponent("course-transactions.log", isDirectory: false)
        if fileManager.fileExists(atPath: transactionLog.path) {
            let text = (try? String(contentsOf: transactionLog, encoding: .utf8)) ?? ""
            for line in text.split(separator: "\n").suffix(max(1, limit)) {
                let rawLine = String(line)
                if !loweredKeyword.isEmpty && !rawLine.lowercased().contains(loweredKeyword) {
                    continue
                }
                let json = (try? JSONSerialization.jsonObject(with: Data(rawLine.utf8))) as? [String: Any]
                let timestamp = (json?["timestamp"] as? String) ?? ""
                let operation = (json?["operation"] as? String) ?? ""
                let studentName = (json?["studentName"] as? String) ?? ""
                let phase = (json?["phase"] as? String) ?? ""
                let summary = [operation, studentName, phase]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                results.append(
                    TeachingCourseAuditLogItem(
                        id: "txn-\(timestamp)-\(results.count)",
                        source: .transaction,
                        timestamp: timestamp,
                        summary: summary.isEmpty ? rawLine : summary,
                        rawLine: rawLine
                    )
                )
            }
        }

        let conflictFolder = systemFolder.appendingPathComponent("course-sync-conflicts", isDirectory: true)
        if fileManager.fileExists(atPath: conflictFolder.path) {
            let urls = (try? fileManager.contentsOfDirectory(
                at: conflictFolder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in urls where url.pathExtension.lowercased() == "log" {
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                for line in text.split(separator: "\n").suffix(80) {
                    let rawLine = String(line)
                    if !loweredKeyword.isEmpty && !rawLine.lowercased().contains(loweredKeyword) {
                        continue
                    }
                    let json = (try? JSONSerialization.jsonObject(with: Data(rawLine.utf8))) as? [String: Any]
                    let timestamp = (json?["timestamp"] as? String) ?? ""
                    let sourceFile = (json?["sourceFile"] as? String) ?? ""
                    let sourceID = (json?["sourceID"] as? String) ?? ""
                    let summary = "\(url.deletingPathExtension().lastPathComponent) · \(sourceFile)#\(sourceID)"
                    results.append(
                        TeachingCourseAuditLogItem(
                            id: "conf-\(timestamp)-\(results.count)",
                            source: .conflict,
                            timestamp: timestamp,
                            summary: summary,
                            rawLine: rawLine
                        )
                    )
                }
            }
        }

        let signatureLog = systemFolder.appendingPathComponent("course-export-signatures.log", isDirectory: false)
        if fileManager.fileExists(atPath: signatureLog.path) {
            let text = (try? String(contentsOf: signatureLog, encoding: .utf8)) ?? ""
            for line in text.split(separator: "\n").suffix(max(1, limit)) {
                let rawLine = String(line)
                if !loweredKeyword.isEmpty && !rawLine.lowercased().contains(loweredKeyword) {
                    continue
                }
                let json = (try? JSONSerialization.jsonObject(with: Data(rawLine.utf8))) as? [String: Any]
                let timestamp = (json?["timestamp"] as? String) ?? ""
                let destinationPath = (json?["destinationPath"] as? String) ?? ""
                results.append(
                    TeachingCourseAuditLogItem(
                        id: "sig-\(timestamp)-\(results.count)",
                        source: .exportSignature,
                        timestamp: timestamp,
                        summary: destinationPath.isEmpty ? "导出签名" : destinationPath,
                        rawLine: rawLine
                    )
                )
            }
        }

        return results
            .sorted { $0.timestamp > $1.timestamp }
            .prefix(max(1, limit))
            .map { $0 }
    }

    static func finishClass(student: TeachingStudentItem) async throws -> TeachingCourseFinishSummary {
        try await runStudentFolderTransaction(student: student, operation: "finishClass") {
            let notebookURL = try notebookURL(for: student)
            var notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
            let syncTime = Date()
            let cleanupResult = TeachingCourseFinishClassService.runCleanup(
                document: &notebookPayload.0,
                syncTime: syncTime
            )
            let dirtyH3Summary: String = {
                if cleanupResult.dirtyH3NodeIDs.isEmpty { return "none" }
                return cleanupResult.dirtyH3NodeIDs.joined(separator: "|")
            }()
            try appendTransactionLog(
                transactionID: UUID().uuidString,
                operation: "finishClassCleanup",
                student: student,
                phase: "cleanup",
                detail: "removedEmptyNonH3=\(cleanupResult.removedNodeCount), dirtyH3=\(cleanupResult.dirtyH3NodeIDs.count), dirtyH3IDs=\(dirtyH3Summary)"
            )
            try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookURL)
            let syncSummary = try await performNotebookSync(student: student, placementTarget: nil)
            #if os(macOS)
            let exportedPDFPath = try await exportNotebookExportsIfPossible(
                student: student,
                notebookURL: notebookURL,
                document: notebookPayload.0
            )
            #else
            let exportedPDFPath: String? = nil
            #endif
            return TeachingCourseFinishSummary(
                removedEmptyNodeCount: cleanupResult.removedNodeCount,
                syncSummary: syncSummary,
                exportedPDFPath: exportedPDFPath
            )
        }
    }

    /// 同步页与下课共用同一套导出实现，始终重建普通PDF、分H1 PDF、分文件PDF和HTML。
    static func regenerateNotebookExports(student: TeachingStudentItem) async throws -> String? {
        try await runStudentFolderTransaction(student: student, operation: "regenerateNotebookExports") {
            let notebookURL = try notebookURL(for: student)
            let document = try NodeMarkdownFileManager.read(fileURL: notebookURL).0
            return try await exportNotebookExportsIfPossible(
                student: student,
                notebookURL: notebookURL,
                document: document
            )
        }
    }

    static func latestClassInfoFileURL(student: TeachingStudentItem) throws -> URL? {
        try classInfoFileURLs(student: student).first
    }

    /// 首页“上课记录”入口：当天排课存在时先补齐当天课反，再打开日期最晚的一份。
    /// 课反仍只由明确的排课或开课动作建立；仅浏览学生不会凭空产生文件。
    static func latestClassInfoFileURLPreparingScheduledToday(
        student: TeachingStudentItem,
        now: Date = Date()
    ) throws -> URL? {
        let calendar = Calendar.current
        let hasScheduledLessonToday = try TeachingLessonPlanningStore.load(.planning).contains { record in
            guard record.studentID == student.id,
                  let start = TeachingLessonStatisticsStore.date(from: record.startAt) else {
                return false
            }
            return calendar.isDate(start, inSameDayAs: now)
        }
        if hasScheduledLessonToday {
            _ = try classInfoFileURL(student: student, on: now)
        }
        return try latestClassInfoFileURL(student: student)
    }

    static func classInfoFileURLs(student: TeachingStudentItem) throws -> [URL] {
        let folderURL = try studentFolderURL(for: student)
        let prefix = "上课信息_\(student.name)_"
        let urls = try FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let reflections = urls.filter {
            TeachingMarkdownFileName.stem($0).hasPrefix(prefix) && TeachingMarkdownFileName.reflectionDate($0) != nil
        }
        return TeachingMarkdownFileName.preferredCopies(reflections, kind: .table, legacyExtension: "csv")
            .sorted { TeachingMarkdownFileName.stem($0) > TeachingMarkdownFileName.stem($1) }
    }

    struct ClassReminder {
        let message: String
        let fingerprint: String
    }

    static func previousClassReminder(student: TeachingStudentItem, before date: Date) throws -> ClassReminder? {
        guard let key = try resolveEffectiveSettings(student: student).classInfoReminderKeyID else { return nil }
        let today = classInfoDateToken(for: date)
        let files = try classInfoFileURLs(student: student)
        let sameDay = files.first { TeachingMarkdownFileName.reflectionDate($0) == today }
        let previous = files.first { (TeachingMarkdownFileName.reflectionDate($0) ?? "") < today }
        for file in [sameDay, previous].compactMap({ $0 }) {
            let rows = try ArchiveStorage.readSingleListDocument(fileURL: file).0
            guard let message = rows.first(where: { $0.id == key })?
                .content.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty else { continue }
            let fingerprint = TeachingCloudFileAccess.digest(Data(
                "\((TeachingMarkdownFileName.reflectionDate(file) ?? "") + ".CSV")\n\(key)\n\(message)".utf8
            ))
            let storageKey = "teaching.classReminder.\(student.id.uuidString)"
            if UserDefaults.standard.string(forKey: storageKey) == fingerprint { return nil }
            return ClassReminder(message: message, fingerprint: fingerprint)
        }
        return nil
    }

    static func acknowledgeClassReminder(_ reminder: ClassReminder, studentID: UUID) {
        UserDefaults.standard.set(reminder.fingerprint, forKey: "teaching.classReminder.\(studentID.uuidString)")
    }

    static func studentInfoFileURL(student: TeachingStudentItem) throws -> URL {
        try ArchiveStorage.preferredSingleListDocument(studentFolderURL(for: student).appendingPathComponent("学生信息_\(student.name).表格.MD"))
    }

    /// 排课页按课程日期打开课反。文件不存在时复用学生统一模板建立对应日期的上课信息表。
    static func classInfoFileURL(student: TeachingStudentItem, on date: Date) throws -> URL {
        let studentFolder = try studentFolderURL(for: student)
        let effectiveSettings = try resolveEffectiveSettings(student: student)
        let dateToken = classInfoDateToken(for: date)
        _ = try createClassInfoIfNeeded(
            student: student,
            studentFolder: studentFolder,
            effectiveSettings: effectiveSettings,
            date: dateToken
        )
        return studentFolder.appendingPathComponent("上课信息_\(student.name)_\(dateToken).表格.MD", isDirectory: false)
    }

    static func expectedClassInfoFileURL(student: TeachingStudentItem, on date: Date) throws -> URL {
        try studentFolderURL(for: student).appendingPathComponent(
            "上课信息_\(student.name)_\(classInfoDateToken(for: date)).表格.MD", isDirectory: false
        )
    }

    static func lessonCompletionChecklistFiles(student: TeachingStudentItem) throws -> [URL] {
        let effective = try resolveEffectiveSettings(student: student)
        let lessonFolderIDs = try selectedLessonPlanFolders(effectiveSettings: effective)
        let studentFolder = try studentFolderURL(for: student)
        let files = lessonFolderIDs.map { folderID in
            studentFolder.appendingPathComponent("教案_\(folderID)_完成情况_\(student.name).CSV", isDirectory: false)
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func lessonPickingRows(student: TeachingStudentItem, checklistURL: URL) throws -> [ChecklistTemplateRow] {
        let lessonFolderIDs = try selectedLessonPlanFolders(effectiveSettings: resolveEffectiveSettings(student: student))
        let studentFolder = try studentFolderURL(for: student)
        guard let folderID = lessonFolderIDs.first(where: {
            studentFolder.appendingPathComponent("教案_\($0)_完成情况_\(student.name).CSV").standardizedFileURL
                == checklistURL.standardizedFileURL
        }) else {
            throw lessonPickingError("找不到这份完成清单对应的教案。")
        }
        let notebook = try NodeMarkdownFileManager.read(fileURL: notebookURL(for: student)).0
        let insertedIDs = completedLessonPackageIDs(in: notebook)
        return try buildTemplateRows(lessonFolderID: folderID).map { row in
            var row = row
            if let id = UUID(uuidString: row.sourceID), insertedIDs.contains(id) { row.status = 1 }
            return row
        }
    }

    static func removeLessonPackageFromNotebook(
        student: TeachingStudentItem, row: ChecklistTemplateRow, checklistURL: URL
    ) async throws {
        let path = try await runStudentFolderTransaction(student: student, operation: "removeLessonPackageFromNotebook") {
            let url = try notebookURL(for: student)
            let payload = try NodeMarkdownFileManager.read(fileURL: url)
            var document = payload.0
            let meta = payload.1
            guard let sourceID = UUID(uuidString: row.sourceID), row.level == 3 else {
                throw lessonPickingError("找不到该词条的母本标识。")
            }
            let matches = document.nodes.indices.filter { index in
                let node = document.nodes[index]
                return node.level == 3 && !node.sourceFile.isEmpty &&
                    (UUID(uuidString: node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)) ?? node.id) == sourceID
            }
            guard matches.count == 1, let index = matches.first else {
                throw lessonPickingError("随堂笔记中找不到唯一的对应词条。")
            }
            let original = try TeachingCloudFileAccess.read(url)
            guard TeachingCloudFileAccess.digest(original) == meta.diskDigest else {
                throw lessonPickingError("随堂笔记已变化，请重新打开清单。")
            }
            guard document.removeH3Package(startingAt: index) > 0 else {
                throw lessonPickingError("无法删除随堂笔记中的词条。")
            }
            let checklistOriginal = try TeachingCloudFileAccess.read(checklistURL)
            let checklistPayload = try ArchiveStorage.readChecklistDocument(fileURL: checklistURL)
            var checklist = checklistPayload.0
            for index in checklist.indices where UUID(uuidString: checklist[index].sourceID) == sourceID {
                checklist[index].status = 0
            }
            let digest = try NodeMarkdownFileManager.writeReturningDigest(document: document, meta: meta, to: url)
            do {
                try ArchiveStorage.writeChecklistDocument(
                    fileURL: checklistURL, rows: checklist, meta: checklistPayload.1,
                    expectedDigest: TeachingCloudFileAccess.digest(checklistOriginal)
                )
            } catch {
                try restoreLessonPickingWrites([(url, original, digest)], after: error)
            }
            return url.standardizedFileURL.path
        }
        NotificationCenter.default.post(name: .teachingNotebookDidPersistChange, object: nil, userInfo: ["filePath": path])
    }

    static func moveLessonPackage(student: TeachingStudentItem, source: ChecklistTemplateRow,
                                  target: ChecklistTemplateRow, before: Bool) async throws {
        guard source.level == 3, target.level == 3,
              let sourceID = UUID(uuidString: source.sourceID),
              let targetID = UUID(uuidString: target.sourceID), sourceID != targetID,
              let sourceURL = try sourceURLFromRelative(source.sourceFile)?.standardizedFileURL,
              let targetURL = try sourceURLFromRelative(target.sourceFile)?.standardizedFileURL else {
            throw lessonPickingError("请选择不同的教案词条作为拖动目标。")
        }
        let lessonRoot = try lessonPlanRootURL().standardizedFileURL
        let folder = sourceURL.deletingLastPathComponent()
        guard folder.deletingLastPathComponent() == lessonRoot,
              targetURL.deletingLastPathComponent() == folder else {
            throw lessonPickingError("目标必须在这份教案的章节中。")
        }
        let keys = Array(Set([sourceURL.path, targetURL.path, folder.path])).sorted()
        let changedURLs = try await runStudentFolderTransaction(student: student, operation: "moveLessonPackage") {
            await acquireWriteKeys(keys)
            do {
                let changed = try moveLessonPackageOnDisk(
                    sourceID: sourceID, sourceURL: sourceURL, targetID: targetID, targetURL: targetURL, before: before
                )
                await releaseWriteKeys(keys)
                return changed
            } catch {
                await releaseWriteKeys(keys)
                throw error
            }
        }
        for url in changedURLs {
            NotificationCenter.default.post(name: .teachingNotebookDidPersistChange, object: nil,
                                            userInfo: ["filePath": url.path, "reason": "lessonPackageMove"])
        }
    }

    private static func moveLessonPackageOnDisk(
        sourceID: UUID, sourceURL: URL, targetID: UUID, targetURL: URL, before: Bool
    ) throws -> [URL] {
        let sourcePayload = try NodeMarkdownFileManager.read(fileURL: sourceURL)
        var sourceDocument = sourcePayload.0
        let sourceMeta = sourcePayload.1
        let originalSource = try TeachingCloudFileAccess.read(sourceURL)
        guard TeachingCloudFileAccess.digest(originalSource) == sourceMeta.diskDigest,
              let sourceRange = h3PackageRange(in: sourceDocument.nodes, sourceID: sourceID.uuidString) else {
            throw lessonPickingError("原章节已变化，请重新打开清单。")
        }
        let moving = Array(sourceDocument.nodes[sourceRange.start..<sourceRange.end])
        sourceDocument.nodes.removeSubrange(sourceRange.start..<sourceRange.end)
        if sourceURL == targetURL {
            guard let targetRange = h3PackageRange(in: sourceDocument.nodes, sourceID: targetID.uuidString) else {
                throw lessonPickingError("找不到目标词条。")
            }
            sourceDocument.nodes.insert(contentsOf: moving, at: before ? targetRange.start : targetRange.end)
            try NodeMarkdownFileManager.write(document: sourceDocument, meta: sourceMeta, to: sourceURL)
            return [sourceURL]
        }

        let targetPayload = try NodeMarkdownFileManager.read(fileURL: targetURL)
        var targetDocument = targetPayload.0
        let targetMeta = targetPayload.1
        let originalTarget = try TeachingCloudFileAccess.read(targetURL)
        guard TeachingCloudFileAccess.digest(originalTarget) == targetMeta.diskDigest,
              let targetRange = h3PackageRange(in: targetDocument.nodes, sourceID: targetID.uuidString) else {
            throw lessonPickingError("目标章节已变化，请重新打开清单。")
        }
        if let collision = NodeMarkdownIdentityPolicy.firstCollision(inserting: moving, into: targetDocument) {
            throw lessonPickingError("目标章节已有相同节点标识：\(collision.uuidString)。")
        }
        targetDocument.nodes.insert(contentsOf: moving, at: before ? targetRange.start : targetRange.end)
        if sourceDocument.nodes.isEmpty { sourceDocument.nodes = [NodeMarkdownNode(level: 1, text: "")] }

        var writes: [(URL, Data, String)] = []
        do {
            let sourceDigest = try NodeMarkdownFileManager.writeReturningDigest(document: sourceDocument, meta: sourceMeta, to: sourceURL)
            writes.append((sourceURL, originalSource, sourceDigest))
            let targetDigest = try NodeMarkdownFileManager.writeReturningDigest(document: targetDocument, meta: targetMeta, to: targetURL)
            writes.append((targetURL, originalTarget, targetDigest))
            try relinkNotebookPackagesAfterLessonMove(h3RootIDs: [sourceID], destinationLessonFileURL: targetURL)
        } catch {
            try restoreLessonPickingWrites(writes, after: error)
        }
        return [sourceURL, targetURL]
    }

    private static func restoreLessonPickingWrites(_ writes: [(URL, Data, String)], after error: Error) throws -> Never {
        var failures: [String] = []
        for (url, previous, digest) in writes.reversed() {
            do { try TeachingCloudFileAccess.write(previous, to: url, expectedDigest: digest) }
            catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
        }
        if failures.isEmpty { throw error }
        throw lessonPickingError("\(error.localizedDescription)；外部改动阻止了部分回滚：\(failures.joined(separator: "；"))")
    }

    private static func lessonPickingError(_ message: String) -> NSError {
        NSError(domain: "TeachingCourseWorkflowService.LessonPicking", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// 随堂笔记真正删掉已入库H3包后，立即把该学生完成清单中的对应行退回未完成。
    /// 只根据已绑定的母本身份匹配，不会把同名H3或未入库新包误改。
    @discardableResult
    static func markLessonPackagesIncomplete(
        student: TeachingStudentItem,
        removedH3Roots: [NodeMarkdownNode]
    ) throws -> Int {
        let roots = removedH3Roots.filter { node in
            node.level == 3
                && !node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !roots.isEmpty else { return 0 }

        let sourceIDs = Set(roots.map { $0.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let packageKeys = Set(roots.compactMap {
            lessonPackageKey(sourceFile: $0.sourceFile, sourceID: $0.sourceID)
        })
        var resetCount = 0

        for checklistURL in try lessonCompletionChecklistFiles(student: student) {
            var payload = try ArchiveStorage.readChecklistDocument(fileURL: checklistURL)
            var changed = false
            for index in payload.0.indices where payload.0[index].level == 3 {
                let row = payload.0[index]
                let rowSourceID = row.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let rowKey = lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID)
                let matches = sourceIDs.contains(rowSourceID)
                    || rowKey.map { packageKeys.contains($0) } == true
                guard matches, payload.0[index].status != 0 else { continue }
                payload.0[index].status = 0
                resetCount += 1
                changed = true
            }
            if changed {
                try ArchiveStorage.writeChecklistDocument(
                    fileURL: checklistURL,
                    rows: payload.0,
                    meta: payload.1
                )
            }
        }
        return resetCount
    }

    /// 章教案之间移动H3包时UUID永远不变，只迁移所有随堂笔记H3根的SourceFile。
    /// 所有待写文件先留内存备份；任何一份写入失败时恢复本次已改文件。
    @discardableResult
    static func relinkNotebookPackagesAfterLessonMove(
        h3RootIDs: Set<UUID>,
        destinationLessonFileURL: URL
    ) throws -> Int {
        guard !h3RootIDs.isEmpty else { return 0 }
        let lessonRoot = try lessonPlanRootURL().standardizedFileURL
        let destination = destinationLessonFileURL.standardizedFileURL
        let prefix = lessonRoot.path.hasSuffix("/") ? lessonRoot.path : lessonRoot.path + "/"
        guard destination.path.hasPrefix(prefix) else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 7838,
                userInfo: [NSLocalizedDescriptionKey: "粘贴目标不是系统教案中的章教案。"]
            )
        }
        let newSourceFile = String(destination.path.dropFirst(prefix.count))
        let archiveRoot = try ArchiveStorage.ensureArchiveRoot()
        let notebookURLs = try collectRegularFilesRecursively(root: archiveRoot).filter {
            $0.pathExtension.caseInsensitiveCompare("csv") == .orderedSame
                && $0.lastPathComponent.lowercased().hasPrefix("随堂笔记_")
        }

        var writes: [(url: URL, document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, oldData: Data)] = []
        var relinkedCount = 0
        for notebookURL in notebookURLs {
            guard let oldData = try? Data(contentsOf: notebookURL),
                  let payload = try? NodeMarkdownFileManager.read(fileURL: notebookURL) else { continue }
            var nextDocument = payload.0
            var changed = false
            for index in nextDocument.nodes.indices where nextDocument.nodes[index].level == 3 {
                let nodeID = nextDocument.nodes[index].id
                let linkedID = UUID(uuidString: nextDocument.nodes[index].sourceID.trimmingCharacters(in: .whitespacesAndNewlines))
                guard h3RootIDs.contains(nodeID)
                        || linkedID.map({ h3RootIDs.contains($0) }) == true else { continue }
                let canonicalID = linkedID.flatMap { h3RootIDs.contains($0) ? $0 : nil } ?? nodeID
                nextDocument.nodes[index].sourceID = canonicalID.uuidString
                nextDocument.nodes[index].sourceFile = newSourceFile
                relinkedCount += 1
                changed = true
            }
            if changed {
                guard TeachingCloudFileAccess.digest(oldData) == payload.1.diskDigest else {
                    throw lessonPickingError("随堂笔记已变化：\(notebookURL.lastPathComponent)。请重试。")
                }
                writes.append((notebookURL, nextDocument, payload.1, oldData))
            }
        }

        var written: [(url: URL, oldData: Data, digest: String)] = []
        do {
            for write in writes {
                let digest = try NodeMarkdownFileManager.writeReturningDigest(document: write.document, meta: write.meta, to: write.url)
                written.append((write.url, write.oldData, digest))
            }
        } catch {
            var rollbackErrors: [String] = []
            for item in written.reversed() {
                do { try TeachingCloudFileAccess.write(item.oldData, to: item.url, expectedDigest: item.digest) }
                catch { rollbackErrors.append(error.localizedDescription) }
            }
            if !rollbackErrors.isEmpty {
                throw NSError(domain: "TeachingCloud", code: 9, userInfo: [NSLocalizedDescriptionKey:
                    "操作失败：\(error.localizedDescription)；部分回滚已停止以保护外部修改：\(rollbackErrors.joined(separator: "；"))"])
            }
            throw error
        }
        for write in written {
            NotificationCenter.default.post(
                name: .teachingNotebookDidPersistChange,
                object: nil,
                userInfo: ["filePath": write.url.path, "reason": "lessonPackageMove"]
            )
        }
        return relinkedCount
    }

    private static func prepareForSession(
        student: TeachingStudentItem,
        createClassInfo: Bool
    ) async throws -> TeachingCoursePreparationSummary {
        try ensureInitializationReadyForTeaching(student: student)
        let effective = try resolveEffectiveSettings(student: student)
        let lessonFolderIDs = try selectedLessonPlanFolders(effectiveSettings: effective)
        let studentFolder = try studentFolderURL(for: student)
        let lessonTemplateFolder = try lessonPlanTemplateRootURL()
        let notebookURL = try notebookURL(for: student)

        var lessonTemplateMap: [String: [ChecklistTemplateRow]] = [:]
        var templateFileCount = 0
        var completionFileCount = 0
        var completedTaskCount = 0

        for folderID in lessonFolderIDs {
            let templateRows = try buildTemplateRows(lessonFolderID: folderID)
            lessonTemplateMap[folderID] = templateRows
            templateFileCount += 1

            let templateMeta = ChecklistDocumentMeta(
                id: UUID().uuidString,
                title: "教案_\(folderID)",
                templateID: "",
                createdAt: ISO8601DateFormatter().string(from: Date()),
                type: "workbook"
            )
            let templateURL = lessonTemplateFolder.appendingPathComponent("教案_\(folderID).CSV", isDirectory: false)
            try writeChecklistRows(templateRows, meta: templateMeta, to: templateURL, metaType: "workbook")
            let legacyTemplateURL = studentFolder.appendingPathComponent("教案_\(folderID).CSV", isDirectory: false)
            if FileManager.default.fileExists(atPath: legacyTemplateURL.path) {
                try? FileManager.default.removeItem(at: legacyTemplateURL)
            }
        }

        var notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
        let notebookBeforePreparation = notebookPayload.0
        let studentWriteKey = notebookURL.deletingLastPathComponent().standardizedFileURL.path
        let sourceKeys = try sourceWriteKeys(document: notebookPayload.0, placementTarget: nil)
            .filter { $0 != studentWriteKey }
        await acquireWriteKeys(sourceKeys)
        let refreshResult: (replacedCount: Int, detachedCount: Int)
        do {
            refreshResult = try refreshNotebookBySources(document: &notebookPayload.0)
            if notebookPayload.0 != notebookBeforePreparation {
                try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookURL)
            }
            await releaseWriteKeys(sourceKeys)
        } catch {
            await releaseWriteKeys(sourceKeys)
            throw error
        }

        let completedPackageKeys = completedLessonPackageKeys(in: notebookPayload.0)

        for folderID in lessonFolderIDs {
            let templateRows = lessonTemplateMap[folderID] ?? []
            let completionRows = templateRows.map { row in
                var next = row
                if let packageKey = lessonPackageKey(sourceFile: row.sourceFile, sourceID: row.sourceID) {
                    next.status = completedPackageKeys.contains(packageKey) ? 1 : 0
                } else {
                    next.status = 0
                }
                return next
            }
            completedTaskCount += completionRows.filter { $0.status == 1 && $0.level == 3 }.count
            completionFileCount += 1
            let completionMeta = ChecklistDocumentMeta(
                id: UUID().uuidString,
                title: "教案_\(folderID)_完成情况_\(student.name)",
                templateID: "",
                createdAt: ISO8601DateFormatter().string(from: Date()),
                type: "tablelist"
            )
            let completionURL = studentFolder.appendingPathComponent("教案_\(folderID)_完成情况_\(student.name).CSV", isDirectory: false)
            try writeChecklistRows(completionRows, meta: completionMeta, to: completionURL, metaType: "tablelist")
        }

        var classInfoCreated = false
        if createClassInfo {
            classInfoCreated = try createClassInfoForTodayIfNeeded(
                student: student,
                studentFolder: studentFolder,
                effectiveSettings: effective
            )
            let focusRowIndex = appendTeachingSessionHeader(to: &notebookPayload.0, at: Date())
            try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookURL)
            await TeachingCourseEditingAnchorStore.shared.setActiveRow(
                filePath: notebookURL.standardizedFileURL.path,
                rowIndex: focusRowIndex
            )
        }

        return TeachingCoursePreparationSummary(
            lessonPlanCount: lessonFolderIDs.count,
            templateFileCount: templateFileCount,
            completionFileCount: completionFileCount,
            refreshedPackageCount: refreshResult.replacedCount,
            detachedPackageCount: refreshResult.detachedCount,
            completedTaskCount: completedTaskCount,
            classInfoCreated: classInfoCreated
        )
    }

    /// 开课区块固定为“日期H1 + 空H2”。当天日期H1在整篇随堂笔记中唯一：
    /// 已存在时直接复用其后的H2，不因日期节点位于文中而重复追加。仅在首次追加时
    /// 清理文件末尾普通空节点，绝不删除带来源信息的受保护H3。
    private static func appendTeachingSessionHeader(
        to document: inout NodeMarkdownDocument,
        at date: Date
    ) -> Int {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyMMdd"
        let dateText = formatter.string(from: date)

        if let dateRowIndex = document.nodes.lastIndex(where: {
            $0.level == 1 && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == dateText
        }) {
            let followingRowIndex = dateRowIndex + 1
            if document.nodes.indices.contains(followingRowIndex),
               document.nodes[followingRowIndex].level == 2 {
                return followingRowIndex
            }
            document.nodes.insert(
                NodeMarkdownNode(level: 2, text: "", mtimeCache: Date()),
                at: followingRowIndex
            )
            return followingRowIndex
        }

        while let last = document.nodes.last,
              last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !(last.level == 3 && (!last.sourceID.isEmpty || !last.sourceFile.isEmpty)) {
            document.nodes.removeLast()
        }
        let now = Date()
        document.nodes.append(
            NodeMarkdownNode(level: 1, text: dateText, mtimeCache: now)
        )
        document.nodes.append(
            NodeMarkdownNode(level: 2, text: "", mtimeCache: now)
        )
        return document.nodes.count - 1
    }

    private static func ensureInitializationReadyForTeaching(student: TeachingStudentItem) throws {
        let profile = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id)
        let syncPath = profile?.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !syncPath.isEmpty else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 4601,
                userInfo: [NSLocalizedDescriptionKey: "未完成初始化：请先在“初始”页选择同步文件夹后再开始上课。"]
            )
        }
    }

    private nonisolated static func performNotebookSync(
        student: TeachingStudentItem,
        placementTarget: TeachingCourseUpdatePlacementTarget?,
        allowedNewPackageIDs: Set<String>? = nil
    ) async throws -> TeachingCourseSyncSummary {
        let initialNotebookURL = try notebookURL(for: student)
        let initialNotebook = try NodeMarkdownFileManager.read(fileURL: initialNotebookURL).0
        let studentWriteKey = initialNotebookURL.deletingLastPathComponent().standardizedFileURL.path
        let sourceKeys = try sourceWriteKeys(
            document: initialNotebook,
            placementTarget: placementTarget
        ).filter { $0 != studentWriteKey }
        await acquireWriteKeys(sourceKeys)
        do {
            let result = try await performNotebookSyncWithSourcesLocked(
                student: student,
                placementTarget: placementTarget,
                allowedNewPackageIDs: allowedNewPackageIDs
            )
            await releaseWriteKeys(sourceKeys)
            return result
        } catch {
            await releaseWriteKeys(sourceKeys)
            throw error
        }
    }

    private nonisolated static func performNotebookSyncWithSourcesLocked(
        student: TeachingStudentItem,
        placementTarget: TeachingCourseUpdatePlacementTarget?,
        allowedNewPackageIDs: Set<String>?
    ) async throws -> TeachingCourseSyncSummary {
        let notebookURL = try notebookURL(for: student)
        var notebookPayload = try NodeMarkdownFileManager.read(fileURL: notebookURL)
        let baselineMap = (try? loadSyncBaselineMap(student: student)) ?? [:]
        let originalNotebookDocument = notebookPayload.0
        var execution = try TeachingCoursePackageSyncEngine.execute(
            student: student,
            notebookDocument: notebookPayload.0,
            placementTarget: placementTarget,
            allowedNewPackageIDs: allowedNewPackageIDs,
            baselineMap: baselineMap,
            resolveSourceURL: { sourceFile in
                try sourceURLFromRelative(sourceFile)
            },
            loadSourcePayload: { sourceURL in
                try NodeMarkdownFileManager.read(fileURL: sourceURL)
            },
            appendPackageToTargetOrCollector: { packageNodes, placementTarget in
                try appendPackageToTargetOrCollector(
                    packageNodes: packageNodes,
                    placementTarget: placementTarget
                )
            }
        )

        // 新包入口会先把完整H3包写入用户选中的章教案。若同一章在本轮还有脏包，
        // 同步引擎手里可能已经有一份较早的章教案缓存；必须先把脏包改动合并到
        // 刚写入新包的磁盘版本，后面才能以一份最终文档统一迁图、落盘和复核。
        try reconcileSourceCacheWithPersistedNewPackages(execution: &execution)
        try migrateCollectedPackageImages(
            previousNotebookDocument: originalNotebookDocument,
            execution: &execution,
            notebookURL: notebookURL
        )
        notebookPayload.0 = execution.notebookDocument

        for (path, payload) in execution.sourceDocumentCache {
            try NodeMarkdownFileManager.write(document: payload.0, meta: payload.1, to: URL(fileURLWithPath: path))
        }
        if notebookPayload.0 != originalNotebookDocument {
            try NodeMarkdownFileManager.write(document: notebookPayload.0, meta: notebookPayload.1, to: notebookURL)
            NodeMarkdownImageResourceManager.restoreReferencedStashedImages(
                currentDocument: notebookPayload.0,
                notebookFileURL: notebookURL
            )
        }
        try verifyCollectedNewPackagesAfterPersistence(
            execution: &execution,
            notebookURL: notebookURL,
            requireAllNewPackagesResolved: allowedNewPackageIDs == nil
        )
        try saveSyncBaselineMap(execution.baselineMap, student: student)
        let workflowConflictRecords = execution.conflictRecords.map {
            TeachingCourseSyncConflictRecord(
                timestamp: $0.timestamp,
                studentID: $0.studentID,
                studentName: $0.studentName,
                sourceFile: $0.sourceFile,
                sourceID: $0.sourceID,
                baselineDigest: $0.baselineDigest,
                notebookDigest: $0.notebookDigest,
                sourceDigest: $0.sourceDigest,
                note: $0.note
            )
        }
        try appendSyncConflictRecords(workflowConflictRecords, student: student)

        return TeachingCourseSyncSummary(
            updatedSourcePackageCount: execution.updatedSourcePackageCount,
            collectedNewPackageCount: execution.collectedNewPackageCount,
            conflictPackageCount: execution.conflictPackageCount,
            packageResults: execution.packageResults
        )
    }

    private nonisolated static func reconcileSourceCacheWithPersistedNewPackages(
        execution: inout TeachingCoursePackageSyncExecutionResult
    ) throws {
        let newPackageSourcePaths = Set(
            try execution.packageResults.compactMap { result -> String? in
                guard result.isNewPackage,
                      result.success,
                      result.reason != "new package skipped by selection",
                      let sourceURL = try sourceURLFromRelative(result.sourceFile) else {
                    return nil
                }
                return sourceURL.standardizedFileURL.path
            }
        )
        guard !newPackageSourcePaths.isEmpty else { return }

        let dirtyResults = execution.packageResults.filter {
            !$0.isNewPackage
                && $0.success
                && $0.reason == "notebook H3 modification time won"
        }

        for cachePath in Array(execution.sourceDocumentCache.keys) {
            let standardizedPath = URL(fileURLWithPath: cachePath).standardizedFileURL.path
            guard newPackageSourcePaths.contains(standardizedPath),
                  let cachedPayload = execution.sourceDocumentCache[cachePath] else {
                continue
            }

            let diskPayload = try NodeMarkdownFileManager.read(
                fileURL: URL(fileURLWithPath: standardizedPath)
            )
            var finalDocument = diskPayload.0

            for result in dirtyResults {
                guard let resultURL = try sourceURLFromRelative(result.sourceFile),
                      resultURL.standardizedFileURL.path == standardizedPath,
                      let cachedRange = TeachingCoursePackageContentSignature.packageRange(
                          in: cachedPayload.0.nodes,
                          sourceID: result.sourceID
                      ),
                      let finalRange = TeachingCoursePackageContentSignature.packageRange(
                          in: finalDocument.nodes,
                          sourceID: result.sourceID
                      ) else {
                    continue
                }
                let replacement = cachedPayload.0.nodes[cachedRange.start..<cachedRange.end]
                finalDocument.nodes.replaceSubrange(
                    finalRange.start..<finalRange.end,
                    with: replacement
                )
            }

            execution.sourceDocumentCache[cachePath] = (finalDocument, diskPayload.1)
        }
    }

    // 入库成功以磁盘事实为准：随堂H3、SourceID和母本H3必须是同一个出生UUID。
    private nonisolated static func verifyCollectedNewPackagesAfterPersistence(
        execution: inout TeachingCoursePackageSyncExecutionResult,
        notebookURL: URL,
        requireAllNewPackagesResolved: Bool
    ) throws {
        let notebook = try NodeMarkdownFileManager.read(fileURL: notebookURL).0
        var verifiedCount = 0

        for index in execution.packageResults.indices {
            let result = execution.packageResults[index]
            guard result.isNewPackage,
                  result.success,
                  result.reason != "new package skipped by selection" else {
                continue
            }

            let sourceID = result.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceFile = result.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let packageUUID = UUID(uuidString: sourceID),
                  !sourceFile.isEmpty,
                  let notebookRoot = notebook.nodes.first(where: {
                      $0.level == 3 && $0.id == packageUUID
                  }),
                  notebookRoot.sourceID.caseInsensitiveCompare(sourceID) == .orderedSame,
                  notebookRoot.sourceFile == sourceFile else {
                execution.packageResults[index].success = false
                execution.packageResults[index].reason = "new package persistence verification failed in notebook"
                continue
            }

            guard let notebookRange = TeachingCoursePackageContentSignature.packageRange(
                      in: notebook.nodes,
                      rootID: packageUUID
                  ),
                  let sourceURL = try sourceURLFromRelative(sourceFile),
                  FileManager.default.fileExists(atPath: sourceURL.path),
                  let sourceDocument = try? NodeMarkdownFileManager.read(fileURL: sourceURL).0,
                  let sourceRange = TeachingCoursePackageContentSignature.packageRange(
                      in: sourceDocument.nodes,
                      rootID: packageUUID
                  ) else {
                execution.packageResults[index].success = false
                execution.packageResults[index].reason = "new package persistence verification failed in source"
                continue
            }
            let notebookPackage = Array(notebook.nodes[notebookRange.start..<notebookRange.end])
            let sourcePackage = Array(sourceDocument.nodes[sourceRange.start..<sourceRange.end])
            guard TeachingCoursePackageContentSignature.persistenceDigest(
                notebookPackage,
                documentFileURL: notebookURL
            ) == TeachingCoursePackageContentSignature.persistenceDigest(
                sourcePackage,
                documentFileURL: sourceURL
            ) else {
                execution.packageResults[index].success = false
                execution.packageResults[index].reason = "new package content verification failed in source"
                continue
            }
            verifiedCount += 1
        }
        execution.collectedNewPackageCount = verifiedCount

        // 关闭和下课不相信界面名单，重新扫描磁盘；名单残影不会进入这里。
        guard requireAllNewPackagesResolved else { return }
        for root in notebook.nodes where root.level == 3 {
            guard TeachingCoursePackageContentSignature.isCollectableNewPackageRoot(root) else { continue }
            execution.packageResults.append(
                TeachingCourseSyncPackageResult(
                    packageTitle: root.text,
                    sourceFile: "",
                    sourceID: root.id.uuidString,
                    isNewPackage: true,
                    success: false,
                    reason: "final disk scan found an uncollected new package"
                )
            )
        }
    }

    private nonisolated static func migrateCollectedPackageImages(
        previousNotebookDocument: NodeMarkdownDocument,
        execution: inout TeachingCoursePackageSyncExecutionResult,
        notebookURL: URL
    ) throws {
        let notebookBaseDirectoryURL = notebookURL.deletingLastPathComponent()
        var previousH3ByID: [UUID: NodeMarkdownNode] = [:]
        for node in previousNotebookDocument.nodes where node.level == 3 {
            if let existing = previousH3ByID[node.id] {
                previousH3ByID[node.id] = preferredPreviousH3ForImageMigration(existing, node)
            } else {
                previousH3ByID[node.id] = node
            }
        }

        for range in h3PackageRanges(in: execution.notebookDocument.nodes).reversed() {
            guard execution.notebookDocument.nodes.indices.contains(range.start) else { continue }
            let currentRoot = execution.notebookDocument.nodes[range.start]
            let currentSourceFile = currentRoot.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            let currentSourceID = currentRoot.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentSourceFile.isEmpty, !currentSourceID.isEmpty else { continue }

            guard let previousRoot = previousH3ByID[currentRoot.id] else { continue }
            let previousSourceFile = previousRoot.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            let previousSourceID = previousRoot.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard previousSourceFile.isEmpty || previousSourceID.isEmpty else { continue }
            guard let sourceURL = try sourceURLFromRelative(currentSourceFile) else { continue }

            let temporaryPackageID = previousSourceID.isEmpty ? previousRoot.id.uuidString : previousSourceID
            let notebookPackage = Array(execution.notebookDocument.nodes[range.start..<range.end])
            let migratedNotebookPackage = try NodeMarkdownImageResourceManager.migrateTemporaryImageTokens(
                in: notebookPackage,
                temporaryPackageID: temporaryPackageID,
                formalSourceFileURL: sourceURL,
                sourceTokenBaseDirectoryURL: notebookBaseDirectoryURL,
                outputTokenBaseDirectoryURL: notebookBaseDirectoryURL,
                notebookFileURL: notebookURL
            )
            guard migratedNotebookPackage.migratedCount > 0 else { continue }

            execution.notebookDocument.nodes.replaceSubrange(range.start..<range.end, with: migratedNotebookPackage.nodes)
            try migrateCollectedPackageImagesInSource(
                sourceURL: sourceURL,
                sourceFile: currentSourceFile,
                sourceID: currentSourceID,
                temporaryPackageID: temporaryPackageID,
                notebookBaseDirectoryURL: notebookBaseDirectoryURL,
                notebookURL: notebookURL,
                execution: &execution
            )

            let baselineKey = syncBaselineKey(sourceFile: currentSourceFile, sourceID: currentSourceID)
            execution.baselineMap[baselineKey] = packageDigest(migratedNotebookPackage.nodes)
        }
    }

    private nonisolated static func preferredPreviousH3ForImageMigration(
        _ lhs: NodeMarkdownNode,
        _ rhs: NodeMarkdownNode
    ) -> NodeMarkdownNode {
        let lhsNeedsMigration = lhs.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || lhs.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rhsNeedsMigration = rhs.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || rhs.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if lhsNeedsMigration != rhsNeedsMigration {
            return lhsNeedsMigration ? lhs : rhs
        }
        return lhs
    }

    private nonisolated static func migrateCollectedPackageImagesInSource(
        sourceURL: URL,
        sourceFile: String,
        sourceID: String,
        temporaryPackageID: String,
        notebookBaseDirectoryURL: URL,
        notebookURL: URL,
        execution: inout TeachingCoursePackageSyncExecutionResult
    ) throws {
        let cacheKey = sourceURL.path
        let payload: (NodeMarkdownDocument, NodeMarkdownFileMeta)
        if let cached = execution.sourceDocumentCache[cacheKey] {
            payload = cached
        } else {
            payload = try NodeMarkdownFileManager.read(fileURL: sourceURL)
        }

        var sourceDocument = payload.0
        guard let sourceRange = h3PackageRange(in: sourceDocument.nodes, sourceID: sourceID) else { return }
        let sourcePackage = Array(sourceDocument.nodes[sourceRange.start..<sourceRange.end])
        let migratedSourcePackage = try NodeMarkdownImageResourceManager.migrateTemporaryImageTokens(
            in: sourcePackage,
            temporaryPackageID: temporaryPackageID,
            formalSourceFileURL: sourceURL,
            sourceTokenBaseDirectoryURL: notebookBaseDirectoryURL,
            outputTokenBaseDirectoryURL: sourceURL.deletingLastPathComponent(),
            notebookFileURL: notebookURL
        )
        guard migratedSourcePackage.migratedCount > 0 else { return }

        sourceDocument.nodes.replaceSubrange(sourceRange.start..<sourceRange.end, with: migratedSourcePackage.nodes)
        execution.sourceDocumentCache[cacheKey] = (sourceDocument, payload.1)
    }

    private nonisolated static func packageDigest(_ packageNodes: [NodeMarkdownNode]) -> String {
        TeachingCoursePackageContentSignature.digest(packageNodes)
    }

    private nonisolated static func syncBaselineKey(sourceFile: String, sourceID: String) -> String {
        "\(sourceFile)#\(sourceID)"
    }

    private nonisolated static func loadSyncBaselineMap(student: TeachingStudentItem) throws -> [String: String] {
        let url = try syncBaselineFileURL(student: student)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private nonisolated static func saveSyncBaselineMap(_ baselineMap: [String: String], student: TeachingStudentItem) throws {
        let url = try syncBaselineFileURL(student: student)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(baselineMap)
        try data.write(to: url, options: .atomic)
    }

    private nonisolated static func syncBaselineFileURL(student: TeachingStudentItem) throws -> URL {
        try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent("course-sync-baselines", isDirectory: true)
            .appendingPathComponent("\(student.id.uuidString).json", isDirectory: false)
    }

    private nonisolated static func appendSyncConflictRecords(
        _ records: [TeachingCourseSyncConflictRecord],
        student: TeachingStudentItem
    ) throws {
        guard !records.isEmpty else { return }
        let logURL = try syncConflictLogURL(student: student)
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()

        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            for record in records {
                let data = try encoder.encode(record)
                if let line = String(data: data, encoding: .utf8)?.appending("\n").data(using: .utf8) {
                    try handle.write(contentsOf: line)
                }
            }
        } else {
            var text = ""
            for record in records {
                let data = try encoder.encode(record)
                if let line = String(data: data, encoding: .utf8) {
                    text.append(line)
                    text.append("\n")
                }
            }
            try text.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    private nonisolated static func syncConflictLogURL(student: TeachingStudentItem) throws -> URL {
        try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent("course-sync-conflicts", isDirectory: true)
            .appendingPathComponent("\(student.id.uuidString).log", isDirectory: false)
    }

    private static func removeSyncConflictRecords(
        student: TeachingStudentItem,
        sourceFile: String,
        sourceID: String
    ) throws {
        let logURL = try syncConflictLogURL(student: student)
        guard FileManager.default.fileExists(atPath: logURL.path) else { return }
        let text = try String(contentsOf: logURL, encoding: .utf8)
        let remains = text.split(separator: "\n").filter { line in
            guard let data = String(line).data(using: .utf8),
                  let record = try? JSONDecoder().decode(TeachingCourseSyncConflictRecord.self, from: data) else {
                return false
            }
            return !(record.sourceFile == sourceFile && record.sourceID == sourceID)
        }
        let output = remains.map(String.init).joined(separator: "\n")
        let finalText = output.isEmpty ? "" : output + "\n"
        try finalText.write(to: logURL, atomically: true, encoding: .utf8)
    }

    private static func markPackageConflictIfNeeded(_ packageNodes: [NodeMarkdownNode]) -> [NodeMarkdownNode] {
        guard !packageNodes.isEmpty else { return packageNodes }
        let markerPrefix = "⚠️冲突待确认"
        if packageNodes.contains(where: { $0.text.hasPrefix(markerPrefix) }) {
            return packageNodes
        }
        var result = packageNodes
        let marker = NodeMarkdownNode(
            level: min(12, max(7, result[0].level + 4)),
            text: "\(markerPrefix)：母本与随堂笔记均有更新，请人工确认后再同步",
            sourceID: "",
            sourceFile: "",
            cache: NodeMarkdownCacheCodec.encode(mtime: Date()),
            mtimeCache: Date()
        )
        result.insert(marker, at: 1)
        return result
    }

    private static func clearConflictMarkers(in packageNodes: [NodeMarkdownNode]) -> [NodeMarkdownNode] {
        let markerPrefix = "⚠️冲突待确认"
        return packageNodes.filter { !$0.text.hasPrefix(markerPrefix) }
    }

    private static func buildTemplateRows(lessonFolderID: String) throws -> [ChecklistTemplateRow] {
        let lessonFolderURL = try lessonFolderURL(for: lessonFolderID)
        let chapterURLs = try FileManager.default.contentsOfDirectory(
            at: lessonFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        .filter { url in
            guard url.pathExtension.lowercased() == "csv" else { return false }
            let metaType = (ArchiveStorage.readMetaType(fileURL: url) ?? "").lowercased()
            return metaType == "lessonplan" || metaType == "nodemarkdown" || metaType == "nodesmarkdown"
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var rows: [ChecklistTemplateRow] = []
        for chapterURL in chapterURLs {
            let payload = try NodeMarkdownFileManager.read(fileURL: chapterURL)
            for node in payload.0.nodes where (1...3).contains(node.level) {
                let trimmed = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let level = node.level
                let sourceFile = level == 3 ? "\(lessonFolderID)/\(chapterURL.lastPathComponent)" : ""
                let sourceID = level == 3 ? node.id.uuidString : ""
                rows.append(
                    ChecklistTemplateRow(
                        id: node.id.uuidString,
                        task: trimmed,
                        level: level,
                        status: 0,
                        sourceFile: sourceFile,
                        sourceID: sourceID
                    )
                )
            }
        }
        return rows
    }

    private static func refreshNotebookBySources(
        document: inout NodeMarkdownDocument
    ) throws -> (replacedCount: Int, detachedCount: Int) {
        var replaced = 0
        var detached = 0
        var sourceCache: [String: (NodeMarkdownDocument, NodeMarkdownFileMeta)] = [:]
        var dirtySourcePaths: Set<String> = []
        let ranges = h3PackageRanges(in: document.nodes)

        for range in ranges.reversed() {
            guard document.nodes.indices.contains(range.start) else { continue }
            let rootNode = document.nodes[range.start]
            let sourceID = rootNode.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            let sourceFile = rootNode.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sourceID.isEmpty, !sourceFile.isEmpty else { continue }
            guard let sourceURL = try sourceURLFromRelative(sourceFile),
                  FileManager.default.fileExists(atPath: sourceURL.path) else {
                document.nodes[range.start].sourceID = ""
                document.nodes[range.start].sourceFile = ""
                detached += 1
                continue
            }

            var sourceDocument: NodeMarkdownDocument
            let sourceMeta: NodeMarkdownFileMeta
            if let cached = sourceCache[sourceURL.path] {
                sourceDocument = cached.0
                sourceMeta = cached.1
            } else {
                let loaded = try NodeMarkdownFileManager.read(fileURL: sourceURL)
                sourceCache[sourceURL.path] = loaded
                sourceDocument = loaded.0
                sourceMeta = loaded.1
            }

            guard let sourceRange = h3PackageRange(in: sourceDocument.nodes, sourceID: sourceID) else {
                document.nodes[range.start].sourceID = ""
                document.nodes[range.start].sourceFile = ""
                detached += 1
                continue
            }

            var sourcePackage = Array(sourceDocument.nodes[sourceRange.start..<sourceRange.end])
            guard let sourceRoot = sourcePackage.first else { continue }
            let notebookPackage = Array(document.nodes[range.start..<range.end])
            let notebookDigest = TeachingCoursePackageContentSignature.digest(notebookPackage)
            let sourceDigest = TeachingCoursePackageContentSignature.digest(sourcePackage)
            if notebookDigest == sourceDigest {
                continue
            }
            if sourceRoot.mtimeCache > rootNode.mtimeCache {
                sourcePackage[0].sourceID = sourceID
                sourcePackage[0].sourceFile = sourceFile
                document.nodes.replaceSubrange(range.start..<range.end, with: sourcePackage)
                replaced += 1
            } else {
                var sourceReplacement = NodeMarkdownPackageCleaner.cleanPackage(notebookPackage)
                sourceReplacement[0].id = sourceRoot.id
                sourceReplacement[0].sourceID = sourceRoot.sourceID
                sourceReplacement[0].sourceFile = sourceRoot.sourceFile
                sourceDocument.nodes.replaceSubrange(sourceRange.start..<sourceRange.end, with: sourceReplacement)
                sourceCache[sourceURL.path] = (sourceDocument, sourceMeta)
                dirtySourcePaths.insert(sourceURL.path)
            }
        }

        for path in dirtySourcePaths {
            guard let payload = sourceCache[path] else { continue }
            try NodeMarkdownFileManager.write(
                document: payload.0,
                meta: payload.1,
                to: URL(fileURLWithPath: path)
            )
        }

        _ = document.ensureTrailingBlankLine(defaultLevel: 1)
        return (replaced, detached)
    }

    private static func createClassInfoForTodayIfNeeded(
        student: TeachingStudentItem,
        studentFolder: URL,
        effectiveSettings: TeachingStudentProfileSettings
    ) throws -> Bool {
        try createClassInfoIfNeeded(
            student: student,
            studentFolder: studentFolder,
            effectiveSettings: effectiveSettings,
            date: compactDate()
        )
    }

    private static func createClassInfoIfNeeded(
        student: TeachingStudentItem,
        studentFolder: URL,
        effectiveSettings: TeachingStudentProfileSettings,
        date: String
    ) throws -> Bool {
        let fileURL = studentFolder.appendingPathComponent("上课信息_\(student.name)_\(date).表格.MD", isDirectory: false)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return false
        }

        let legacyURL = fileURL.deletingLastPathComponent().appendingPathComponent(TeachingMarkdownFileName.stem(fileURL) + ".CSV")
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            try ArchiveStorage.upgradeSingleListFile(legacyURL, to: fileURL)
            return false
        }
        var rows: [SingleListDocumentRow] = []
        var templateID = ""
        if let classTemplateID = effectiveSettings.classInfoTemplateID,
           let templateURL = try resolveSingleListTemplateURL(by: classTemplateID) {
            let templatePayload = try ArchiveStorage.readSingleListTemplate(fileURL: templateURL)
            rows = templatePayload.0.map { row in
                SingleListDocumentRow(id: row.id, keyName: row.keyName, content: row.content)
            }
            templateID = classTemplateID
        } else {
            rows = [
                SingleListDocumentRow(id: UUID().uuidString, keyName: "姓名", content: ""),
                SingleListDocumentRow(id: UUID().uuidString, keyName: "内容", content: ""),
                SingleListDocumentRow(id: UUID().uuidString, keyName: "时间", content: "")
            ]
        }

        for index in rows.indices {
            if let key = effectiveSettings.classInfoNameKeyID, rows[index].id == key {
                rows[index].content = student.name
            }
            if let key = effectiveSettings.classInfoTimeKeyID, rows[index].id == key {
                rows[index].content = date
            }
        }

        let meta = SingleListDocumentMeta(
            id: UUID().uuidString,
            title: "上课信息_\(student.name)_\(date)",
            templateID: templateID,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "singlelist"
        )
        try ArchiveStorage.writeSingleListDocument(fileURL: fileURL, rows: rows, meta: meta)
        return true
    }

    @discardableResult
    static func appendInsertedH3TitlesToClassInfoIfExists(
        student: TeachingStudentItem,
        on date: Date,
        titles rawTitles: [String]
    ) throws -> Bool {
        let titles = rawTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !titles.isEmpty else { return false }

        let fileURL = try expectedClassInfoFileURL(student: student, on: date)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }

        let effectiveSettings = try resolveEffectiveSettings(student: student)
        var payload = try ArchiveStorage.readSingleListDocument(fileURL: fileURL)
        guard let contentIndex = classInfoContentRowIndex(in: payload.0, effectiveSettings: effectiveSettings) else {
            return false
        }

        payload.0[contentIndex].content = appendedClassInfoContent(
            existing: payload.0[contentIndex].content,
            titles: titles
        )
        try ArchiveStorage.writeSingleListDocument(fileURL: fileURL, rows: payload.0, meta: payload.1)
        return true
    }

    private static func classInfoContentRowIndex(
        in rows: [SingleListDocumentRow],
        effectiveSettings: TeachingStudentProfileSettings
    ) -> Int? {
        if let contentKeyID = effectiveSettings.classInfoContentKeyID,
           let index = rows.firstIndex(where: { $0.id == contentKeyID }) {
            return index
        }

        if let exactIndex = rows.firstIndex(where: {
            let keyName = $0.keyName.trimmingCharacters(in: .whitespacesAndNewlines)
            return keyName == "上课内容" || keyName == "内容" || keyName.caseInsensitiveCompare("content") == .orderedSame
        }) {
            return exactIndex
        }

        return rows.firstIndex {
            $0.keyName.localizedStandardContains("内容")
        }
    }

    static func appendedClassInfoContent(existing: String, titles: [String]) -> String {
        let heading = "### 详细内容"
        let legacyHeading = "详细内容："
        let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = trimmed.isEmpty || trimmed == "上课"
            ? [] : existing.trimmingCharacters(in: .newlines).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if let legacyIndex = lines.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == legacyHeading }) {
            lines[legacyIndex] = heading
        } else if !lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == heading }) {
            lines.append(heading)
        }
        let headingIndex = lines.lastIndex { $0.trimmingCharacters(in: .whitespaces) == heading } ?? lines.count - 1
        var lastNumber = 0
        for index in (headingIndex + 1)..<lines.count {
            guard lines[index].firstMatch(of: #/^[ \t]*([0-9]{1,9})\./#) != nil else { continue }
            // Older versions appended several generated entries to the same line.
            lines[index] = lines[index].replacingOccurrences(
                of: #"；[ \t]+(?=[0-9]{1,9}\.)"#, with: "；\n", options: .regularExpression
            )
            for line in lines[index].split(separator: "\n") {
                if let match = line.firstMatch(of: #/^[ \t]*([0-9]{1,9})\./#), let number = Int(match.1) {
                    lastNumber = max(lastNumber, number)
                }
            }
        }
        lines += titles.enumerated().map { offset, title in
            let singleLineTitle = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            return "\(lastNumber + offset + 1). \(singleLineTitle)；"
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func resolveEffectiveSettings(student: TeachingStudentItem) throws -> TeachingStudentProfileSettings {
        let defaults = try TeachingStudentSettingsStore.loadStudentSystemSettings()
        let override = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id)
        return TeachingStudentProfileSettings(
            studentInfoTemplateID: override?.studentInfoTemplateID ?? defaults.studentInfoTemplateID,
            studentNameKeyID: override?.studentNameKeyID ?? defaults.studentNameKeyID,
            classInfoTemplateID: override?.classInfoTemplateID ?? defaults.classInfoTemplateID,
            classInfoNameKeyID: override?.classInfoNameKeyID ?? defaults.classInfoNameKeyID,
            classInfoContentKeyID: override?.classInfoContentKeyID ?? defaults.classInfoContentKeyID,
            classInfoReminderKeyID: override?.classInfoReminderKeyID ?? defaults.classInfoReminderKeyID,
            classInfoTimeKeyID: override?.classInfoTimeKeyID ?? defaults.classInfoTimeKeyID,
            lessonPlanFolderIDs: override?.lessonPlanFolderIDs.isEmpty == false ? (override?.lessonPlanFolderIDs ?? []) : defaults.lessonPlanFolderIDs,
            workbookFileID: student.scheduleProfile?.workbookFileID == ""
                ? nil : (override?.workbookFileID ?? defaults.workbookFileID),
            syncBaseFolderPath: override?.syncBaseFolderPath ?? defaults.syncBaseFolderPath
        )
    }

    static func selectedLessonPlanFolderNames(for student: TeachingStudentItem) -> [String] {
        guard let effective = try? resolveEffectiveSettings(student: student) else { return [] }
        return effective.lessonPlanFolderIDs
    }

    private static func selectedLessonPlanFolders(effectiveSettings: TeachingStudentProfileSettings) throws -> [String] {
        if !effectiveSettings.lessonPlanFolderIDs.isEmpty {
            return effectiveSettings.lessonPlanFolderIDs
        }
        let rootPayload = try LessonPlanStorage.loadRootEntries()
        return rootPayload.1.filter(\.isDirectory).map(\.name)
    }

    private static func writeChecklistRows(
        _ rows: [ChecklistTemplateRow],
        meta: ChecklistDocumentMeta,
        to fileURL: URL,
        metaType: String
    ) throws {
        func encodeCSV(_ value: String) -> String {
            if value.contains(",") || value.contains("\"") || value.contains("\n") {
                return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
            }
            return value
        }
        let header = ["UUID", "Task", "Level", "Status", "SourceFile", "SourceID"]
        let records = rows.map { row in
            [row.id, row.task, String(row.level), row.status == 0 ? "0" : "1", row.sourceFile, row.sourceID]
        }
        var lines: [String] = [header.joined(separator: ",")]
        lines.append(contentsOf: records.map { $0.map(encodeCSV).joined(separator: ",") })
        lines.append("")
        lines.append("[META_ID],\(encodeCSV(meta.id))")
        lines.append("[META_TITLE],\(encodeCSV(meta.title))")
        lines.append("[META_TEMPLATE],\(encodeCSV(meta.templateID))")
        lines.append("[META_CREATED],\(encodeCSV(meta.createdAt))")
        lines.append("[META_TYPE],\(encodeCSV(metaType))")
        try lines.joined(separator: "\n").write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private nonisolated static func lessonPlanRootURL() throws -> URL {
        let folder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent("node教案", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func lessonPlanTemplateRootURL() throws -> URL {
        let folder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent(ArchiveStorage.templateFolderName, isDirectory: true)
            .appendingPathComponent("教案模板", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func lessonFolderURL(for folderID: String) throws -> URL {
        try lessonPlanRootURL().appendingPathComponent(folderID, isDirectory: true)
    }

    private nonisolated static func studentFolderURL(for student: TeachingStudentItem) throws -> URL {
        try ArchiveStorage.ensureArchiveRoot()
            .appendingPathComponent("学生", isDirectory: true)
            .appendingPathComponent(student.name, isDirectory: true)
    }

    private nonisolated static func notebookURL(for student: TeachingStudentItem) throws -> URL {
        try studentFolderURL(for: student).appendingPathComponent("随堂笔记_\(student.name).CSV", isDirectory: false)
    }

    private nonisolated static func sourceURLFromRelative(_ relative: String) throws -> URL? {
        let trimmed = relative.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("档案/") {
            let suffix = String(trimmed.dropFirst("档案/".count))
            guard !suffix.isEmpty else { return nil }
            return try ArchiveStorage.ensureArchiveRoot().appendingPathComponent(suffix, isDirectory: false)
        }
        return try lessonPlanRootURL().appendingPathComponent(trimmed, isDirectory: false)
    }

    private static func resolveSingleListTemplateURL(by templateID: String) throws -> URL? {
        let entries = try ArchiveStorage.loadTemplateEntries(category: .singleList)
        for entry in entries {
            let payload = try ArchiveStorage.readSingleListTemplate(fileURL: entry.url)
            if payload.1.id == templateID {
                return entry.url
            }
        }
        return nil
    }

    private static func compactDate() -> String {
        classInfoDateToken(for: Date())
    }

    /// 上课、首页与排课必须用同一套课反文件名：两位年份 + 月 + 日。
    private static func classInfoDateToken(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyMMdd"
        return formatter.string(from: date)
    }

    private nonisolated static func h3PackageRanges(in nodes: [NodeMarkdownNode]) -> [(start: Int, end: Int)] {
        var ranges: [(start: Int, end: Int)] = []
        var index = 0
        while index < nodes.count {
            if nodes[index].level == 3 {
                var end = index + 1
                while end < nodes.count {
                    let level = nodes[end].level
                    if level == 1 || level == 2 || level == 3 {
                        break
                    }
                    end += 1
                }
                ranges.append((start: index, end: end))
                index = end
            } else {
                index += 1
            }
        }
        return ranges
    }

    private nonisolated static func h3PackageRange(in nodes: [NodeMarkdownNode], sourceID: String) -> (start: Int, end: Int)? {
        guard !sourceID.isEmpty else { return nil }
        guard let startIndex = nodes.firstIndex(where: {
            $0.level == 3 && $0.id.uuidString.caseInsensitiveCompare(sourceID) == .orderedSame
        }) else {
            return nil
        }
        var end = startIndex + 1
        while end < nodes.count {
            let level = nodes[end].level
            if level == 1 || level == 2 || level == 3 {
                break
            }
            end += 1
        }
        return (start: startIndex, end: end)
    }

    private static func insertionIndexForCourseInsert(
        document: NodeMarkdownDocument,
        activeRowIndex: Int?
    ) -> Int {
        TeachingCourseInsertPlacementPolicy.insertionIndex(
            document: document,
            activeRowIndex: activeRowIndex
        )
    }

    /// 无焦点时，插包必须落在最后一个有效Node之后。尾部普通空行全部清掉，
    /// 但H3本身即使标题为空也可能是受保护包或尚未命名的新包，不能在这里删除。
    private static func removeTrailingBlankNodesBeforeCourseInsert(
        from document: inout NodeMarkdownDocument
    ) {
        while let last = document.nodes.last,
              last.level != 3,
              last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            document.nodes.removeLast()
        }
    }

    private nonisolated static func appendToCollector(packageNodes: [NodeMarkdownNode]) throws -> (sourceFile: String, sourceID: String) {
        let collectorFolder = try lessonPlanRootURL().appendingPathComponent("上课收集", isDirectory: true)
        try FileManager.default.createDirectory(at: collectorFolder, withIntermediateDirectories: true)
        let collectorURL = collectorFolder.appendingPathComponent("上课收集.CSV", isDirectory: false)
        let payload: (NodeMarkdownDocument, NodeMarkdownFileMeta)
        if FileManager.default.fileExists(atPath: collectorURL.path) {
            payload = try NodeMarkdownFileManager.read(fileURL: collectorURL)
        } else {
            let now = Date()
            payload = (
                NodeMarkdownDocument(nodes: [
                    NodeMarkdownNode(level: 1, text: "", cache: NodeMarkdownCacheCodec.encode(mtime: now), mtimeCache: now)
                ]),
                NodeMarkdownFileMeta(
                    id: UUID().uuidString,
                    title: "上课收集",
                    template: "nil",
                    createdAt: ISO8601DateFormatter().string(from: now),
                    type: "lessonplan"
                )
            )
        }

        var document = payload.0
        let package = normalizedNewPackageForInsertion(packageNodes)
        let sourceID = package[0].id.uuidString

        if let existingRange = TeachingCoursePackageContentSignature.packageRange(
            in: document.nodes,
            rootID: package[0].id
        ) {
            document.nodes.replaceSubrange(existingRange.start..<existingRange.end, with: package)
        } else {
            let insertIndex: Int
            if let last = document.nodes.last, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                insertIndex = max(0, document.nodes.count - 1)
            } else {
                insertIndex = document.nodes.count
            }
            document.nodes.insert(contentsOf: package, at: insertIndex)
        }
        _ = document.ensureTrailingBlankLine(defaultLevel: 1)
        if document != payload.0 {
            try NodeMarkdownFileManager.write(document: document, meta: payload.1, to: collectorURL)
        }
        return ("上课收集/上课收集.CSV", sourceID)
    }

    private nonisolated static func appendPackageToTargetOrCollector(
        packageNodes: [NodeMarkdownNode],
        placementTarget: TeachingCourseUpdatePlacementTarget?
    ) throws -> (sourceFile: String, sourceID: String) {
        let package = normalizedNewPackageForInsertion(packageNodes)
        if let existingSourceFile = try existingSourceFile(
            containingPackageID: package[0].id
        ) {
            return try appendToLessonFile(
                packageNodes: package,
                sourceFile: existingSourceFile,
                anchorSourceID: nil
            )
        }
        guard let placementTarget else {
            return try appendToCollector(packageNodes: package)
        }
        do {
            return try appendToLessonFile(
                packageNodes: package,
                sourceFile: placementTarget.sourceFile,
                anchorSourceID: placementTarget.anchorSourceID
            )
        } catch {
            return try appendToCollector(packageNodes: package)
        }
    }

    // 上次若只写成了母本而未能回写随堂，重试先凭出生UUID找回原入库位置。
    private nonisolated static func existingSourceFile(containingPackageID packageID: UUID) throws -> String? {
        let rootURL = try lessonPlanRootURL().standardizedFileURL
        let csvFiles = try collectRegularFilesRecursively(root: rootURL)
            .filter { $0.pathExtension.caseInsensitiveCompare("csv") == .orderedSame }
            .sorted { $0.path < $1.path }
        var matches: [String] = []

        for fileURL in csvFiles {
            guard let document = try? NodeMarkdownFileManager.read(fileURL: fileURL).0,
                  TeachingCoursePackageContentSignature.packageRange(
                      in: document.nodes,
                      rootID: packageID
                  ) != nil else {
                continue
            }
            let prefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
            guard fileURL.standardizedFileURL.path.hasPrefix(prefix) else { continue }
            matches.append(String(fileURL.standardizedFileURL.path.dropFirst(prefix.count)))
        }
        guard matches.count <= 1 else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: 7802,
                userInfo: [NSLocalizedDescriptionKey: "中心教案中发现多个相同UUID的新包，已停止自动入库：\(packageID.uuidString)"]
            )
        }
        return matches.first
    }

    private nonisolated static func appendToLessonFile(
        packageNodes: [NodeMarkdownNode],
        sourceFile: String,
        anchorSourceID: String?
    ) throws -> (sourceFile: String, sourceID: String) {
        guard let chapterURL = try sourceURLFromRelative(sourceFile) else {
            return try appendToCollector(packageNodes: packageNodes)
        }
        let payload = try NodeMarkdownFileManager.read(fileURL: chapterURL)
        var document = payload.0
        let package = normalizedNewPackageForInsertion(packageNodes)
        let sourceID = package[0].id.uuidString

        if let existingRange = TeachingCoursePackageContentSignature.packageRange(
            in: document.nodes,
            rootID: package[0].id
        ) {
            document.nodes.replaceSubrange(existingRange.start..<existingRange.end, with: package)
            _ = document.ensureTrailingBlankLine(defaultLevel: 1)
            if document != payload.0 {
                try NodeMarkdownFileManager.write(document: document, meta: payload.1, to: chapterURL)
            }
            return (sourceFile, sourceID)
        }

        let insertIndex: Int
        if let anchorSourceID,
           let anchorIndex = document.nodes.firstIndex(where: { $0.id.uuidString == anchorSourceID }) {
            let anchorLevel = document.nodes[anchorIndex].level
            if anchorLevel == 3,
               let anchorRange = h3PackageRange(in: document.nodes, sourceID: anchorSourceID) {
                insertIndex = anchorRange.end
            } else {
                insertIndex = anchorIndex + 1
            }
        } else if let lastMeaningfulIndex = document.nodes.lastIndex(where: {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            insertIndex = lastMeaningfulIndex + 1
        } else {
            insertIndex = 0
        }

        document.nodes.insert(contentsOf: package, at: max(0, min(insertIndex, document.nodes.count)))
        _ = document.ensureTrailingBlankLine(defaultLevel: 1)
        try NodeMarkdownFileManager.write(document: document, meta: payload.1, to: chapterURL)
        return (sourceFile, sourceID)
    }

    // 新包的H3 UUID从创建起就是母本UUID；入库只补来源信息，永不换身份证。
    private nonisolated static func normalizedNewPackageForInsertion(
        _ packageNodes: [NodeMarkdownNode]
    ) -> [NodeMarkdownNode] {
        var package = NodeMarkdownPackageCleaner.cleanPackage(packageNodes)
        if package.isEmpty {
            let now = Date()
            package = [
                NodeMarkdownNode(
                    level: 3,
                    text: "",
                    cache: NodeMarkdownCacheCodec.encode(mtime: now),
                    mtimeCache: now
                )
            ]
        }
        package[0].level = 3
        package[0].sourceID = ""
        package[0].sourceFile = ""
        return package
    }

    private static func startDownloadingUbiquitousItemIfNeeded(_ url: URL) {
        let manager = FileManager.default
        guard manager.isUbiquitousItem(at: url) else { return }
        _ = try? manager.startDownloadingUbiquitousItem(at: url)
    }

    private static func buildUpdateChapterTargets(student: TeachingStudentItem) throws -> [TeachingCourseUpdateChapterTarget] {
        let effective = try resolveEffectiveSettings(student: student)
        let folderIDs = try selectedLessonPlanFolders(effectiveSettings: effective)
        var targets: [TeachingCourseUpdateChapterTarget] = []
        for folderID in folderIDs {
            let folderURL = try lessonFolderURL(for: folderID)
            let chapterURLs = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            .filter { $0.pathExtension.lowercased() == "csv" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            for chapterURL in chapterURLs {
                startDownloadingUbiquitousItemIfNeeded(chapterURL)
                let payload = try NodeMarkdownFileManager.read(fileURL: chapterURL)
                let anchors = payload.0.nodes.compactMap { node -> TeachingCourseUpdateAnchorTarget? in
                    guard node.level == 1 || node.level == 2 || node.level == 3 else { return nil }
                    let title = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallback = "H\(node.level)-\(node.id.uuidString.prefix(8))"
                    let prefix = String(repeating: "　", count: max(0, node.level - 1))
                    let display = "\(prefix)H\(node.level) \(title.isEmpty ? fallback : title)"
                    return TeachingCourseUpdateAnchorTarget(sourceID: node.id.uuidString, displayName: display)
                }
                let relative = "\(folderID)/\(chapterURL.lastPathComponent)"
                targets.append(
                    TeachingCourseUpdateChapterTarget(
                        relativePath: relative,
                        displayName: relative,
                        anchors: anchors
                    )
                )
            }
        }
        return targets
    }

    static func notebookExportSyncPath(for student: TeachingStudentItem) throws -> String? {
        let settings = try resolveEffectiveSettings(student: student)
        guard let path = settings.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return nil }
        return path
    }

    @MainActor
    static func withNotebookExportDestination<T>(
        syncPath: String,
        studentName: String,
        _ write: (TeachingNotebookExportDestination) throws -> T
    ) throws -> T {
        try TeachingSecurityScopedAccess.withWritableAccess(
            toPath: syncPath,
            allowInteractiveRecovery: true
        ) { syncFolder in
            try write(TeachingNotebookExportDestination(syncFolder: syncFolder, studentName: studentName))
        }
    }

    private static func exportNotebookExportsIfPossible(
        student: TeachingStudentItem,
        notebookURL: URL,
        document: NodeMarkdownDocument
    ) async throws -> String? {
        guard let syncBase = try notebookExportSyncPath(for: student) else { return nil }

        let style = NodeMarkdownSettingsStore.loadDocumentStyle() ?? NodeMarkdownDocumentStyle()
        let baseName = "随堂笔记·\(student.name)"
        let exportData = try await MainActor.run {
            let pdfData = try NodeMarkdownPDFExporter.renderData(
                sourceFileURL: notebookURL,
                document: document,
                style: style
            )
            let splitPDFs = try NodeMarkdownH1FileSectionBuilder.build(
                document: document,
                sourceBaseName: baseName
            ).map { section in
                TeachingNotebookExportFile(
                    fileName: section.fileBaseName + ".PDF",
                    data: try NodeMarkdownPDFExporter.renderData(
                        sourceFileURL: notebookURL,
                        document: section.document,
                        style: style,
                        paginationMode: .natural
                    )
                )
            }
            let htmlData = try NodeMarkdownHTMLExporter.renderData(
                sourceFileURL: notebookURL,
                document: document,
                style: style
            )
            return TeachingNotebookExportPayload(
                pdf: pdfData,
                splitPDFs: splitPDFs,
                html: htmlData
            )
        }

        let transactionID = UUID().uuidString
        let exportedPaths = try await withNotebookExportDestination(syncPath: syncBase, studentName: student.name) { destination in
            try TeachingCoursePDFExporter.writeNotebookPDFData(
                sourceFileURL: notebookURL,
                destinationURL: destination.pdf,
                pdfData: exportData.pdf
            )
            let obsoleteH1PDFURL = destination.folder.appendingPathComponent("\(destination.baseName)_分H1.PDF")
            if FileManager.default.fileExists(atPath: obsoleteH1PDFURL.path) {
                try FileManager.default.removeItem(at: obsoleteH1PDFURL)
            }
            try replaceNotebookSplitExport(at: destination.split, files: exportData.splitPDFs)
            try exportData.html.write(to: destination.html, options: .atomic)
            return (pdf: destination.pdf.path, splitPDFDirectory: destination.split.path, html: destination.html.path)
        }

        try? appendTransactionLog(
            transactionID: transactionID,
            operation: "finishClassExportPDFAndHTML",
            student: student,
            phase: "exported-manual-channel",
            detail: "PDF=\(exportedPaths.pdf); 分文件PDF=\(exportedPaths.splitPDFDirectory); HTML=\(exportedPaths.html)"
        )
        return exportedPaths.pdf
    }

    /// 先在同级临时目录生成完整文件集，再整体换入正式目录；旧H1文件不会残留，失败也不会留下半套结果。
    static func replaceNotebookSplitExport(
        at destinationURL: URL,
        files: [TeachingNotebookExportFile]
    ) throws {
        guard !files.isEmpty else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: -41,
                userInfo: [NSLocalizedDescriptionKey: "PDF分文件导出为空。"]
            )
        }

        let fileManager = FileManager.default
        let parentURL = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
        let stagingURL = parentURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: true
        )
        let backupURL = parentURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).backup",
            isDirectory: true
        )
        defer {
            try? fileManager.removeItem(at: stagingURL)
        }

        try fileManager.createDirectory(at: stagingURL, withIntermediateDirectories: true)
        for file in files {
            let safeName = URL(fileURLWithPath: file.fileName).lastPathComponent
            guard !safeName.isEmpty, safeName == file.fileName, !file.data.isEmpty else {
                throw NSError(
                    domain: "TeachingCourseWorkflowService",
                    code: -42,
                    userInfo: [NSLocalizedDescriptionKey: "PDF分文件内容或文件名无效：\(file.fileName)"]
                )
            }
            try file.data.write(
                to: stagingURL.appendingPathComponent(safeName, isDirectory: false),
                options: .atomic
            )
        }

        let hadPreviousDirectory = fileManager.fileExists(atPath: destinationURL.path)
        if hadPreviousDirectory {
            try fileManager.moveItem(at: destinationURL, to: backupURL)
        }
        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            if hadPreviousDirectory {
                try? fileManager.removeItem(at: backupURL)
            }
        } catch {
            if hadPreviousDirectory,
               !fileManager.fileExists(atPath: destinationURL.path),
               fileManager.fileExists(atPath: backupURL.path) {
                do {
                    try fileManager.moveItem(at: backupURL, to: destinationURL)
                } catch let restoreError {
                    throw NSError(
                        domain: "TeachingCourseWorkflowService",
                        code: -43,
                        userInfo: [
                            NSLocalizedDescriptionKey: "PDF分文件换入失败，旧目录保留在\(backupURL.lastPathComponent)：\(restoreError.localizedDescription)",
                            NSUnderlyingErrorKey: error
                        ]
                    )
                }
            }
            throw error
        }
    }

    static let splitExportManifestFileName = ".ateaching-split-manifest.json"

    static func readNotebookSplitManifest(at destinationURL: URL) -> [String: String] {
        let manifestURL = destinationURL.appendingPathComponent(splitExportManifestFileName, isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    /// 增量更新按天 PDF 目录：仅写入本次重导的文件，清理已不存在的旧 PDF，并原子更新哈希清单。
    static func updateNotebookSplitExport(
        at destinationURL: URL,
        updatedFiles: [TeachingNotebookExportFile],
        expectedFileNames: Set<String>,
        manifest: [String: String]
    ) throws {
        guard !expectedFileNames.isEmpty else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: -41,
                userInfo: [NSLocalizedDescriptionKey: "PDF分文件导出为空。"]
            )
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        for file in updatedFiles {
            let safeName = URL(fileURLWithPath: file.fileName).lastPathComponent
            guard !safeName.isEmpty, safeName == file.fileName, !file.data.isEmpty else {
                throw NSError(
                    domain: "TeachingCourseWorkflowService",
                    code: -42,
                    userInfo: [NSLocalizedDescriptionKey: "PDF分文件内容或文件名无效：\(file.fileName)"]
                )
            }
            try file.data.write(
                to: destinationURL.appendingPathComponent(safeName, isDirectory: false),
                options: .atomic
            )
        }
        if let existing = try? fileManager.contentsOfDirectory(atPath: destinationURL.path) {
            for name in existing {
                guard name.lowercased().hasSuffix(".pdf"), !expectedFileNames.contains(name) else { continue }
                try? fileManager.removeItem(at: destinationURL.appendingPathComponent(name, isDirectory: false))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let manifestData = try? encoder.encode(manifest) {
            try manifestData.write(
                to: destinationURL.appendingPathComponent(splitExportManifestFileName, isDirectory: false),
                options: .atomic
            )
        }
    }

    /// 按顺序将按天 PDF 目录中的分文件拼合为整份 PDF，避免重复渲染整份长文档。
    static func mergeNotebookSplitPDFs(
        at destinationURL: URL,
        orderedFileNames: [String]
    ) throws -> Data {
        let merged = PDFDocument()
        for fileName in orderedFileNames {
            let fileURL = destinationURL.appendingPathComponent(fileName, isDirectory: false)
            guard let part = PDFDocument(url: fileURL) else {
                throw NSError(
                    domain: "TeachingCourseWorkflowService",
                    code: -44,
                    userInfo: [NSLocalizedDescriptionKey: "无法读取按天 PDF 用于拼合：\(fileName)"]
                )
            }
            for pageIndex in 0..<part.pageCount {
                if let page = part.page(at: pageIndex) {
                    merged.insert(page, at: merged.pageCount)
                }
            }
        }
        guard let data = merged.dataRepresentation(), data.starts(with: Data("%PDF-".utf8)) else {
            throw NSError(
                domain: "TeachingCourseWorkflowService",
                code: -45,
                userInfo: [NSLocalizedDescriptionKey: "拼合整份 PDF 失败。"]
            )
        }
        return data
    }

    private nonisolated static func runStudentFolderTransaction<T>(
        student: TeachingStudentItem,
        operation: String,
        work: () async throws -> T
    ) async throws -> T {
        let studentFolder = try studentFolderURL(for: student)
        let writeKey = studentFolder.standardizedFileURL.path
        await TeachingCourseWriteCoordinator.shared.acquire(key: writeKey)
        let transactionID = UUID().uuidString

        do {
            try appendTransactionLog(
                transactionID: transactionID,
                operation: operation,
                student: student,
                phase: "started",
                detail: "serializedWriteQueue=acquired"
            )
            let value = try await work()
            try appendTransactionLog(
                transactionID: transactionID,
                operation: operation,
                student: student,
                phase: "succeeded",
                detail: "committed"
            )
            await TeachingCourseWriteCoordinator.shared.release(key: writeKey)
            return value
        } catch {
            try? appendTransactionLog(
                transactionID: transactionID,
                operation: operation,
                student: student,
                phase: "failed",
                detail: "rollback=suspended, reason=\(error.localizedDescription)"
            )
            await TeachingCourseWriteCoordinator.shared.release(key: writeKey)
            throw error
        }
    }

    private nonisolated static func sourceWriteKeys(
        document: NodeMarkdownDocument,
        placementTarget: TeachingCourseUpdatePlacementTarget?
    ) throws -> [String] {
        var keys: Set<String> = []
        for node in document.nodes where node.level == 3 {
            let sourceFile = node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveSourceFile: String
            if !sourceFile.isEmpty {
                effectiveSourceFile = sourceFile
            } else if let recovered = try existingSourceFile(containingPackageID: node.id) {
                effectiveSourceFile = recovered
            } else {
                continue
            }
            guard let sourceURL = try sourceURLFromRelative(effectiveSourceFile) else { continue }
            keys.insert(sourceURL.standardizedFileURL.path)
            keys.insert(sourceURL.deletingLastPathComponent().standardizedFileURL.path)
        }
        if let target = placementTarget,
           let targetURL = try sourceURLFromRelative(target.sourceFile) {
            keys.insert(targetURL.standardizedFileURL.path)
            keys.insert(targetURL.deletingLastPathComponent().standardizedFileURL.path)
        }
        let collectorURL = try lessonPlanRootURL()
            .appendingPathComponent("上课收集", isDirectory: true)
            .appendingPathComponent("上课收集.CSV", isDirectory: false)
        keys.insert(collectorURL.standardizedFileURL.path)
        keys.insert(collectorURL.deletingLastPathComponent().standardizedFileURL.path)
        return keys.sorted()
    }

    private static func acquireWriteKeys(_ keys: [String]) async {
        for key in keys.sorted() {
            await TeachingCourseWriteCoordinator.shared.acquire(key: key)
        }
    }

    private static func releaseWriteKeys(_ keys: [String]) async {
        for key in keys.sorted().reversed() {
            await TeachingCourseWriteCoordinator.shared.release(key: key)
        }
    }

    private static func captureStudentFolderSnapshot(studentFolderURL: URL) throws -> TeachingCourseFolderSnapshot {
        let fileManager = FileManager.default
        let folderExists = fileManager.fileExists(atPath: studentFolderURL.path)
        guard folderExists else {
            return TeachingCourseFolderSnapshot(folderExisted: false, fileDataByRelativePath: [:], directoryRelativePaths: [])
        }

        let allURLs = try fileManager.contentsOfDirectory(
            at: studentFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        var fileDataByRelativePath: [String: Data] = [:]
        var directoryRelativePaths: [String] = [""]

        var queue = allURLs
        while !queue.isEmpty {
            let url = queue.removeFirst()
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            let relativePath = url.path.replacingOccurrences(of: studentFolderURL.path + "/", with: "")
            if values.isDirectory == true {
                directoryRelativePaths.append(relativePath)
                let children = try fileManager.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
                queue.append(contentsOf: children)
                continue
            }
            if values.isRegularFile == true {
                let data = try Data(contentsOf: url)
                fileDataByRelativePath[relativePath] = data
            }
        }

        return TeachingCourseFolderSnapshot(
            folderExisted: true,
            fileDataByRelativePath: fileDataByRelativePath,
            directoryRelativePaths: directoryRelativePaths.sorted()
        )
    }

    private static func restoreStudentFolderSnapshot(
        _ snapshot: TeachingCourseFolderSnapshot,
        studentFolderURL: URL
    ) throws {
        let fileManager = FileManager.default
        let folderExistsNow = fileManager.fileExists(atPath: studentFolderURL.path)

        if !snapshot.folderExisted {
            if folderExistsNow {
                try fileManager.removeItem(at: studentFolderURL)
            }
            return
        }

        if !folderExistsNow {
            try fileManager.createDirectory(at: studentFolderURL, withIntermediateDirectories: true)
        }

        let currentFiles = try collectRegularFilesRecursively(root: studentFolderURL)
        for fileURL in currentFiles {
            let relativePath = fileURL.path.replacingOccurrences(of: studentFolderURL.path + "/", with: "")
            if snapshot.fileDataByRelativePath[relativePath] == nil {
                try? fileManager.removeItem(at: fileURL)
            }
        }

        for relativePath in snapshot.directoryRelativePaths {
            let directoryURL: URL = {
                if relativePath.isEmpty { return studentFolderURL }
                return studentFolderURL.appendingPathComponent(relativePath, isDirectory: true)
            }()
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }

        for (relativePath, data) in snapshot.fileDataByRelativePath {
            let targetURL = studentFolderURL.appendingPathComponent(relativePath, isDirectory: false)
            let parent = targetURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            try data.write(to: targetURL, options: .atomic)
        }
    }

    private static func collectRegularFilesRecursively(root: URL) throws -> [URL] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        var files: [URL] = []
        var queue: [URL] = [root]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let values = try current.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values.isDirectory == true {
                let children = try fileManager.contentsOfDirectory(
                    at: current,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
                queue.append(contentsOf: children)
            } else if values.isRegularFile == true {
                files.append(current)
            }
        }
        return files
    }

    private static func buildIssueMap(
        students: [TeachingStudentItem],
        reportsByStudent: [String: TeachingCourseConsistencySummary]?
    ) throws -> [UUID: [TeachingCourseConsistencyIssue]] {
        var issueMap: [UUID: [TeachingCourseConsistencyIssue]] = [:]
        for student in students {
            let issues: [TeachingCourseConsistencyIssue]
            if let report = reportsByStudent?[student.name] {
                issues = report.issueItems
            } else {
                issues = try checkStudentConsistency(student: student).issueItems
            }
            issueMap[student.id] = issues
        }
        return issueMap
    }

    private static func buildConsistencyReports(
        students: [TeachingStudentItem]
    ) throws -> [String: TeachingCourseConsistencySummary] {
        var reports: [String: TeachingCourseConsistencySummary] = [:]
        for student in students {
            reports[student.name] = try checkStudentConsistency(student: student)
        }
        return reports
    }

    private static func collectExternalRepairPaths(
        studentByID: [UUID: TeachingStudentItem],
        issueMapByStudentID: [UUID: [TeachingCourseConsistencyIssue]]
    ) throws -> Set<String> {
        var paths: Set<String> = []
        for (studentID, issues) in issueMapByStudentID {
            guard let student = studentByID[studentID] else { continue }
            for issue in issues {
                switch issue.code {
                case .missingLessonFolder:
                    if let folderID = issue.context?.trimmingCharacters(in: .whitespacesAndNewlines), !folderID.isEmpty {
                        let folderURL = try lessonFolderURL(for: folderID)
                        paths.insert(folderURL.path)
                    }
                case .missingSyncPDFFolder:
                    if let path = issue.context?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                        paths.insert(path)
                    } else {
                        let effective = try resolveEffectiveSettings(student: student)
                        if let syncBasePath = effective.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines), !syncBasePath.isEmpty {
                            let baseURL = URL(fileURLWithPath: syncBasePath, isDirectory: true)
                            let pdfFolderURL: URL = {
                                if baseURL.lastPathComponent == "1·教案" {
                                    return baseURL
                                }
                                return baseURL.appendingPathComponent("1·教案", isDirectory: true)
                            }()
                            paths.insert(pdfFolderURL.path)
                        }
                    }
                default:
                    break
                }
            }
        }
        return paths
    }

    private static func applyConsistencyFixes(
        student: TeachingStudentItem,
        issues: [TeachingCourseConsistencyIssue],
        strategy: TeachingCourseRepairStrategy
    ) throws -> (fixed: Int, skipped: Int) {
        guard !issues.isEmpty else { return (0, 0) }
        let fileManager = FileManager.default
        var fixed = 0
        var skipped = 0
        var shouldProvision = false

        for issue in issues {
            switch issue.code {
            case .missingStudentFolder, .missingNotebook, .missingStudentInfo:
                shouldProvision = true
                fixed += 1
            case .corruptedNotebook:
                switch strategy {
                case .conservative:
                    skipped += 1
                case .standard, .aggressive:
                    let notebookFile = try notebookURL(for: student)
                    if fileManager.fileExists(atPath: notebookFile.path) {
                        try? fileManager.removeItem(at: notebookFile)
                    }
                    shouldProvision = true
                    fixed += 1
                }
            case .corruptedStudentInfo:
                switch strategy {
                case .conservative:
                    skipped += 1
                case .standard, .aggressive:
                    let studentInfo = try studentInfoFileURL(student: student)
                    if fileManager.fileExists(atPath: studentInfo.path) {
                        try? fileManager.removeItem(at: studentInfo)
                    }
                    shouldProvision = true
                    fixed += 1
                }
            case .missingLessonFolder:
                if let folderID = issue.context?.trimmingCharacters(in: .whitespacesAndNewlines), !folderID.isEmpty {
                    let folderURL = try lessonFolderURL(for: folderID)
                    try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
                    fixed += 1
                } else {
                    skipped += 1
                }
            case .missingSyncPDFFolder:
                if let path = issue.context?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                    let target = URL(fileURLWithPath: path, isDirectory: true)
                    try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                    fixed += 1
                } else {
                    skipped += 1
                }
            case .missingSyncBasePath, .notebookFileNameMismatch, .notebookDuplicateSourceID:
                skipped += 1
            case .notebookMetaTypeMismatch:
                let notebookFile = try notebookURL(for: student)
                if fileManager.fileExists(atPath: notebookFile.path),
                   var payload = try? NodeMarkdownFileManager.read(fileURL: notebookFile) {
                    payload.1.type = "nodemarkdown"
                    try NodeMarkdownFileManager.write(document: payload.0, meta: payload.1, to: notebookFile)
                    fixed += 1
                } else {
                    skipped += 1
                }
            case .notebookBrokenSourceFile, .notebookBrokenSourceID:
                switch strategy {
                case .conservative, .standard:
                    skipped += 1
                case .aggressive:
                    let notebookFile = try notebookURL(for: student)
                    if fileManager.fileExists(atPath: notebookFile.path),
                       var payload = try? NodeMarkdownFileManager.read(fileURL: notebookFile) {
                        let target = issue.context?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        var changed = false
                        for index in payload.0.nodes.indices where payload.0.nodes[index].level == 3 {
                            if issue.code == .notebookBrokenSourceFile,
                               payload.0.nodes[index].sourceFile == target {
                                payload.0.nodes[index].sourceFile = ""
                                payload.0.nodes[index].sourceID = ""
                                changed = true
                            }
                            if issue.code == .notebookBrokenSourceID,
                               payload.0.nodes[index].sourceID == target {
                                payload.0.nodes[index].sourceFile = ""
                                payload.0.nodes[index].sourceID = ""
                                changed = true
                            }
                        }
                        if changed {
                            try NodeMarkdownFileManager.write(document: payload.0, meta: payload.1, to: notebookFile)
                            fixed += 1
                        } else {
                            skipped += 1
                        }
                    } else {
                        skipped += 1
                    }
                }
            }
        }

        if strategy == .aggressive, !issues.isEmpty {
            shouldProvision = true
        }
        if shouldProvision {
            let defaults = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            let profileOverride = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id)
            try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                for: student,
                defaultSettings: defaults,
                profileOverride: profileOverride
            )
        }
        return (fixed, skipped)
    }

    private nonisolated static func appendTransactionLog(
        transactionID: String,
        operation: String,
        student: TeachingStudentItem,
        phase: String,
        detail: String
    ) throws {
        let systemFolder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: systemFolder, withIntermediateDirectories: true)
        let logURL = systemFolder.appendingPathComponent("course-transactions.log", isDirectory: false)
        let entry = TeachingCourseTransactionLogEntry(
            timestamp: ISO8601DateFormatter().string(from: Date()),
            transactionID: transactionID,
            operation: operation,
            studentID: student.id.uuidString,
            studentName: student.name,
            phase: phase,
            detail: detail
        )
        let lineData = try JSONEncoder().encode(entry)
        let line = String(data: lineData, encoding: .utf8) ?? "{}"
        let payload = "\(line)\n"
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            if let data = payload.data(using: .utf8) {
                try handle.write(contentsOf: data)
            }
        } else {
            try payload.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    private static func appendRepairAuditBatch(
        batchID: String,
        strategy: TeachingCourseRepairStrategy,
        studentByID: [UUID: TeachingStudentItem],
        studentIssueMapByID: [UUID: [TeachingCourseConsistencyIssue]],
        studentSnapshots: [String: TeachingCourseFolderSnapshot],
        externalSnapshots: [String: TeachingCourseFolderSnapshot],
        summary: TeachingCourseConsistencyFixSummary
    ) throws {
        let auditDirectory = try repairAuditDirectoryURL()
        try FileManager.default.createDirectory(at: auditDirectory, withIntermediateDirectories: true)

        var studentNameByID: [String: String] = [:]
        var issueMessagesByStudentID: [String: [String]] = [:]
        for (studentID, issues) in studentIssueMapByID {
            guard let student = studentByID[studentID] else { continue }
            studentNameByID[studentID.uuidString] = student.name
            issueMessagesByStudentID[studentID.uuidString] = issues.map(\.message)
        }

        let batch = TeachingCourseRepairAuditBatch(
            batchID: batchID,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            strategy: strategy.rawValue,
            summary: summary,
            studentNameByID: studentNameByID,
            issueMessagesByStudentID: issueMessagesByStudentID,
            studentSnapshotsByID: studentSnapshots,
            externalSnapshotsByPath: externalSnapshots
        )
        let batchData = try JSONEncoder().encode(batch)
        let batchURL = try repairAuditBatchURL(batchID: batchID)
        try batchData.write(to: batchURL, options: .atomic)

        let pointer = TeachingCourseRepairAuditPointer(latestBatchID: batchID)
        let pointerData = try JSONEncoder().encode(pointer)
        let latestURL = try latestRepairAuditPointerURL()
        try pointerData.write(to: latestURL, options: .atomic)
    }

    private static func repairAuditDirectoryURL() throws -> URL {
        try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent("course-repair-audit", isDirectory: true)
    }

    private static func repairAuditBatchURL(batchID: String) throws -> URL {
        try repairAuditDirectoryURL().appendingPathComponent("\(batchID).json", isDirectory: false)
    }

    private static func latestRepairAuditPointerURL() throws -> URL {
        try repairAuditDirectoryURL().appendingPathComponent("latest.json", isDirectory: false)
    }

    private static func listRepairAuditBatchIDsSortedDescending() throws -> [String] {
        let directoryURL = try repairAuditDirectoryURL()
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return urls
            .filter { $0.pathExtension.lowercased() == "json" && $0.lastPathComponent != "latest.json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0 > $1 }
    }

    private struct TeachingCourseRepairAuditPointer: Codable {
        var latestBatchID: String
    }

    private struct TeachingCourseRepairAuditBatch: Codable {
        var batchID: String
        var timestamp: String
        var strategy: String
        var summary: TeachingCourseConsistencyFixSummary
        var studentNameByID: [String: String]
        var issueMessagesByStudentID: [String: [String]]
        var studentSnapshotsByID: [String: TeachingCourseFolderSnapshot]
        var externalSnapshotsByPath: [String: TeachingCourseFolderSnapshot]
    }

    private struct TeachingCourseInsertUndoSnapshot: Codable {
        var notebookData: Data
        var createdAt: Date
    }

    private struct TeachingCourseInsertUndoStack: Codable {
        var snapshots: [TeachingCourseInsertUndoSnapshot]
    }

    private static func persistInsertUndoSnapshot(student: TeachingStudentItem, notebookURL: URL) throws {
        guard FileManager.default.fileExists(atPath: notebookURL.path) else { return }
        let snapshot = TeachingCourseInsertUndoSnapshot(
            notebookData: try Data(contentsOf: notebookURL),
            createdAt: Date()
        )
        let snapshotURL = try insertUndoSnapshotURL(for: student)
        let parent = snapshotURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var stack: TeachingCourseInsertUndoStack
        if FileManager.default.fileExists(atPath: snapshotURL.path),
           let data = try? Data(contentsOf: snapshotURL),
           let decoded = try? JSONDecoder().decode(TeachingCourseInsertUndoStack.self, from: data) {
            stack = decoded
        } else {
            stack = TeachingCourseInsertUndoStack(snapshots: [])
        }
        stack.snapshots.append(snapshot)
        let maxUndoDepth = 12
        if stack.snapshots.count > maxUndoDepth {
            stack.snapshots = Array(stack.snapshots.suffix(maxUndoDepth))
        }
        let data = try JSONEncoder().encode(stack)
        try data.write(to: snapshotURL, options: .atomic)
    }

    private static func insertUndoSnapshotURL(for student: TeachingStudentItem) throws -> URL {
        let folder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent("course-insert-undo", isDirectory: true)
        return folder.appendingPathComponent("\(student.id.uuidString).json", isDirectory: false)
    }
}
