import Foundation

extension Notification.Name {
    static let teachingStudentsDidChange = Notification.Name("ATeaching.teachingStudentsDidChange")
}

/// 学生改名事务。学生 UUID 是唯一身份，姓名只是可变的显示快照。
///
/// 标准：
/// 1. 改名前完成所有路径、重名和目标冲突检查，不覆盖任何已有文件。
/// 2. 只改自动生成且名称精确匹配的文件，不猜测、不改用户自建副本。
/// 3. 成课、排课、周表仅依据 studentID 更新姓名；缺少 ID 的旧数据保持不动。
/// 4. 只改学生个人同步目录，不改系统默认同步目录。
/// 5. 任意一步失败都逆序恢复已移动文件、CSV 内容、设置和三份课单。
@MainActor
enum TeachingStudentRenameService {
    private struct SyncFolderPermissionError: LocalizedError {
        let parent: URL

        var errorDescription: String? {
            "改名需要“\(parent.lastPathComponent)”目录的写入权限。请重新授权该目录或它的上级目录后重试。"
        }
    }

    private struct FileMove {
        let source: URL
        let destination: URL
        var syncRoot: URL? = nil
    }

    private struct FileRewrite {
        let url: URL
        let originalData: Data
        let updatedData: Data
    }

    private struct StoreBackup {
        let lessonRecords: [TeachingLessonRecord]
        let planningRecords: [TeachingLessonRecord]
        let weeklyRecords: [TeachingLessonRecord]
        let lessonRecordsExisted: Bool
        let planningRecordsExisted: Bool
        let weeklyRecordsExisted: Bool
    }

    private enum RenameError: LocalizedError {
        case emptyName
        case invalidName
        case duplicateName(String)
        case studentNotFound
        case nameChanged
        case cloudConflict
        case activeSession
        case activeBackgroundJob
        case archiveFolderMissing(String)
        case syncFolderMissing(String)
        case destinationExists(String)
        case caseOnlyRename
        case unreadableCSV(String)
        case rollbackFailed(original: Error, rollback: Error)

        var errorDescription: String? {
            switch self {
            case .emptyName:
                return "学生姓名不能为空。"
            case .invalidName:
                return "学生姓名不能包含 / 、 : 或换行，也不能是 . 或 ..。"
            case .duplicateName(let name):
                return "学生姓名“\(name)”已经存在。"
            case .studentNotFound:
                return "未找到目标学生。"
            case .nameChanged:
                return "学生姓名已变更，请刷新后重试。"
            case .cloudConflict:
                return "学生设置存在 iCloud 冲突，暂不能迁移档案。"
            case .activeSession:
                return "正在上课或编辑随堂笔记，请先关闭当前会话再改名。"
            case .activeBackgroundJob:
                return "正在执行同步或数据任务，请等任务完成后再改名。"
            case .archiveFolderMissing(let path):
                return "学生档案目录不存在，未执行改名：\(path)"
            case .syncFolderMissing(let path):
                return "学生个人同步目录不可用，未执行改名：\(path)"
            case .destinationExists(let path):
                return "改名目标已存在，不会覆盖：\(path)"
            case .caseOnlyRename:
                return "当前不支持只改英文大小写，请先改为一个临时姓名。"
            case .unreadableCSV(let path):
                return "无法读取需要更新的 CSV 文件：\(path)"
            case let .rollbackFailed(original, rollback):
                return "改名失败：\(original.localizedDescription)；自动恢复也失败：\(rollback.localizedDescription)"
            }
        }
    }

    struct ScheduleIdentity {
        let studentID: UUID
        let teacherID: UUID
        let color: String
    }

    static func renameFromTeaching(_ student: TeachingStudentItem, to nextName: String) async throws {
        let scheduleConnection: TeachingScheduleSession?
        if let teacherID = student.scheduleTeacherID, student.scheduleStudentID != nil {
            guard let connection = TeachingScheduleSession.load() else {
                throw TeachingScheduleStudentSync.failure("请先连接这位学生对应的排课教师账号。")
            }
            let roster = try await connection.roster()
            guard roster.teacherID == teacherID else {
                throw TeachingScheduleStudentSync.failure("请先连接这位学生对应的排课教师账号。")
            }
            guard let remote = roster.students.first(where: { $0.id == student.scheduleStudentID }),
                  !remote.recycled, remote.name == student.name else {
                throw TeachingScheduleStudentSync.failure("排课端学生已变更，请返回学生列表同步后重试。")
            }
            scheduleConnection = connection
        } else {
            scheduleConnection = nil
        }
        do {
            try await renameStudent(studentID: student.id, from: student.name, to: nextName, requireUnchangedName: true)
        } catch let failure as SyncFolderPermissionError {
            #if os(macOS)
            try TeachingSecurityScopedAccess.authorizeParentForStudentRename(failure.parent)
            try await renameStudent(studentID: student.id, from: student.name, to: nextName, requireUnchangedName: true)
            #else
            throw failure
            #endif
        }
        if let scheduleConnection, let id = student.scheduleStudentID {
            do {
                try await scheduleConnection.writeStudent(
                    id: id, method: "PATCH", fields: ["name": nextName, "expected_name": student.name]
                )
            } catch {
                let remote = try? await scheduleConnection.roster()
                if remote?.students.first(where: { $0.id == id })?.name != nextName {
                    do {
                        try await TeachingStudentRenameService.renameStudent(
                            studentID: student.id, from: nextName, to: student.name,
                            requireUnchangedName: true
                        )
                    } catch let rollbackError {
                        NotificationCenter.default.post(name: .teachingStudentsDidChange, object: student.id)
                        throw TeachingScheduleStudentSync.failure(
                            "排课改名失败，授课回退也未完成：\(rollbackError.localizedDescription)"
                        )
                    }
                    throw error
                }
            }
        }
    }

    static func renameStudent(
        studentID: UUID, from oldName: String, to newName: String, scheduleIdentity: ScheduleIdentity? = nil, requireUnchangedName: Bool = false
    ) async throws {
        let requestedOldName = oldName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { throw RenameError.emptyName }
        try validatePathName(newName)
        guard TeachingClassSessionCenter.shared.session == nil else { throw RenameError.activeSession }
        guard !(await TeachingCourseJobCenter.shared.hasActiveJobs()) else {
            throw RenameError.activeBackgroundJob
        }

        let fileManager = FileManager.default
        let oldSnapshot = try TeachingStudentSettingsStore.loadSnapshot(fileManager: fileManager)
        guard !oldSnapshot.hasCloudConflict else { throw RenameError.cloudConflict }
        guard let studentIndex = oldSnapshot.students.firstIndex(where: { $0.id == studentID }) else {
            throw RenameError.studentNotFound
        }

        // 设置中的名字是改名起点，界面传入的旧名只用于兼容旧调用。
        let persistedOldName = oldSnapshot.students[studentIndex].name
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let oldName = persistedOldName.isEmpty ? requestedOldName : persistedOldName
        guard !oldName.isEmpty else { throw RenameError.emptyName }
        if requireUnchangedName, oldName != requestedOldName {
            throw RenameError.nameChanged
        }
        let newID = scheduleIdentity?.studentID ?? studentID
        if let scheduleIdentity,
           oldSnapshot.students.contains(where: {
               $0.id != studentID && ($0.id == newID ||
                   ($0.scheduleTeacherID == scheduleIdentity.teacherID && $0.scheduleStudentID == newID))
           }) {
            throw RenameError.destinationExists(newID.uuidString)
        }
        guard oldName != newName || scheduleIdentity != nil else { return }
        if oldName != newName && foldedName(oldName) == foldedName(newName) {
            throw RenameError.caseOnlyRename
        }
        if oldSnapshot.students.contains(where: {
            $0.id != studentID && foldedName($0.name) == foldedName(newName)
        }) {
            throw RenameError.duplicateName(newName)
        }

        let oldProfile = oldSnapshot.studentProfiles[studentID.uuidString] ?? TeachingStudentProfileSettings()
        let effectiveNameKeys = resolveEffective(defaults: oldSnapshot.studentSystem, profile: oldProfile)
        let archiveRoot = try ArchiveStorage.ensureArchiveRoot(fileManager: fileManager)
            .appendingPathComponent("学生", isDirectory: true)
        let oldStudentFolder = archiveRoot.appendingPathComponent(oldName, isDirectory: true)
        let newStudentFolder = archiveRoot.appendingPathComponent(newName, isDirectory: true)

        var moves: [FileMove] = []
        var rewrites: [String: FileRewrite] = [:]
        var newSnapshot = oldSnapshot
        newSnapshot.students[studentIndex].name = newName
        var newProfile = oldProfile
        if oldName != newName {
            if fileManager.fileExists(atPath: oldStudentFolder.path) {
                try prepareArchiveChanges(
                    folder: oldStudentFolder, oldName: oldName, newName: newName,
                    studentNameKeyID: effectiveNameKeys.studentInfoNameKeyID,
                    classInfoNameKeyID: effectiveNameKeys.classInfoNameKeyID,
                    moves: &moves, rewrites: &rewrites, fileManager: fileManager
                )
                moves.append(FileMove(source: oldStudentFolder, destination: newStudentFolder))
            } else if scheduleIdentity == nil || fileManager.fileExists(atPath: newStudentFolder.path) {
                throw RenameError.archiveFolderMissing(oldStudentFolder.path)
            }
            var syncMoves: [FileMove] = []
            try preparePersonalSyncChanges(
                profile: &newProfile, oldName: oldName, newName: newName,
                moves: &syncMoves, fileManager: fileManager
            )
            moves.insert(contentsOf: syncMoves, at: 0)
        }
        if let scheduleIdentity {
            newSnapshot.students[studentIndex].id = newID
            newSnapshot.students[studentIndex].scheduleStudentID = newID
            newSnapshot.students[studentIndex].scheduleTeacherID = scheduleIdentity.teacherID
            newSnapshot.students[studentIndex].scheduleColorHex = scheduleIdentity.color
        }
        if newID != studentID {
            let system = try ArchiveStorage.ensureWorkspace(fileManager: fileManager)
                .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            for (folder, suffix) in [
                ("course-sync-baselines", "json"), ("course-sync-conflicts", "log"), ("course-insert-undo", "json")
            ] {
                let directory = system.appendingPathComponent(folder, isDirectory: true)
                let source = directory.appendingPathComponent("\(studentID.uuidString).\(suffix)")
                let destination = directory.appendingPathComponent("\(newID.uuidString).\(suffix)")
                if fileManager.fileExists(atPath: destination.path) {
                    throw RenameError.destinationExists(destination.path)
                }
                if fileManager.fileExists(atPath: source.path) {
                    moves.append(FileMove(source: source, destination: destination))
                }
            }
            newSnapshot.studentProfiles.removeValue(forKey: studentID.uuidString)
        }
        if oldSnapshot.studentProfiles[studentID.uuidString] != nil || oldName != newName {
            newSnapshot.studentProfiles[newID.uuidString] = newProfile.normalized()
        }

        try preflight(moves: moves, fileManager: fileManager)

        let oldLessonRecords = try TeachingLessonStatisticsStore.loadLessonRecords(fileManager: fileManager)
        let oldPlanningRecords = try TeachingLessonPlanningStore.load(.planning, fileManager: fileManager)
        let oldWeeklyRecords = try TeachingLessonPlanningStore.load(.weekly, fileManager: fileManager)
        let lessonRecordsURL = try TeachingLessonStatisticsStore.lessonRecordsFileURL(fileManager: fileManager)
        let planningRecordsURL = try TeachingLessonPlanningStore.fileURL(.planning, fileManager: fileManager)
        let weeklyRecordsURL = try TeachingLessonPlanningStore.fileURL(.weekly, fileManager: fileManager)
        let storeBackup = StoreBackup(
            lessonRecords: oldLessonRecords,
            planningRecords: oldPlanningRecords,
            weeklyRecords: oldWeeklyRecords,
            lessonRecordsExisted: fileManager.fileExists(atPath: lessonRecordsURL.path),
            planningRecordsExisted: fileManager.fileExists(atPath: planningRecordsURL.path),
            weeklyRecordsExisted: fileManager.fileExists(atPath: weeklyRecordsURL.path)
        )

        let newLessonRecords = renamedRecords(oldLessonRecords, studentID: studentID, newName: newName, newID: newID)
        let newPlanningRecords = renamedRecords(oldPlanningRecords, studentID: studentID, newName: newName, newID: newID)
        let newWeeklyRecords = renamedRecords(oldWeeklyRecords, studentID: studentID, newName: newName, newID: newID)

        var completedMoves: [FileMove] = []
        var completedRewrites: [FileRewrite] = []
        var writtenDigests: [String: String] = [:]
        do {
            for move in moves.prefix(while: { $0.syncRoot != nil }) {
                completedMoves.append(try performMove(move, fileManager: fileManager))
            }
            for rewrite in rewrites.values where rewrite.updatedData != rewrite.originalData {
                try LatestCloudFile.replaceForRename(
                    rewrite.updatedData, at: rewrite.url, matching: rewrite.originalData
                )
                completedRewrites.append(rewrite)
            }
            for move in moves where move.syncRoot == nil {
                completedMoves.append(try performMove(move, fileManager: fileManager))
            }
            writtenDigests[lessonRecordsURL.path] = try TeachingLessonStatisticsStore.saveLessonRecords(newLessonRecords, fileManager: fileManager)
            writtenDigests[planningRecordsURL.path] = try TeachingLessonPlanningStore.save(newPlanningRecords, kind: .planning, fileManager: fileManager)
            writtenDigests[weeklyRecordsURL.path] = try TeachingLessonPlanningStore.save(newWeeklyRecords, kind: .weekly, fileManager: fileManager)
            try TeachingStudentSettingsStore.saveSnapshot(newSnapshot, fileManager: fileManager)
        } catch {
            do {
                try rollback(
                    completedMoves: completedMoves,
                    rewrites: completedRewrites,
                    writtenDigests: writtenDigests,
                    oldSnapshot: oldSnapshot,
                    storeBackup: storeBackup,
                    lessonRecordsURL: lessonRecordsURL,
                    planningRecordsURL: planningRecordsURL,
                    weeklyRecordsURL: weeklyRecordsURL,
                    fileManager: fileManager
                )
            } catch let rollbackError {
                throw RenameError.rollbackFailed(original: error, rollback: rollbackError)
            }
            throw error
        }
    }

    private static func prepareArchiveChanges(
        folder: URL,
        oldName: String,
        newName: String,
        studentNameKeyID: String?,
        classInfoNameKeyID: String?,
        moves: inout [FileMove],
        rewrites: inout [String: FileRewrite],
        fileManager: FileManager
    ) throws {
        let files = try fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ).filter {
            $0.pathExtension.lowercased() == "csv" || TeachingMarkdownFileName.isKind($0, .table) ||
                TeachingMarkdownFileName.isKind($0, .notebook)
        }

        for source in files {
            let fileName = source.lastPathComponent
            var destinationName: String?
            var nameKeyID: String?
            var legacyNameKeys: Set<String> = []

            if fileName == "随堂笔记_\(oldName).CSV" {
                destinationName = "随堂笔记_\(newName).CSV"
            } else if TeachingMarkdownFileName.isKind(source, .notebook),
                      TeachingMarkdownFileName.stem(source) == "随堂笔记·\(oldName)" {
                destinationName = "随堂笔记·\(newName)" + TeachingMarkdownFileName.Kind.notebook.rawValue
            } else if TeachingMarkdownFileName.stem(source) == "学生信息_\(oldName)" {
                let suffix = String(fileName.dropFirst(TeachingMarkdownFileName.stem(source).count))
                destinationName = "学生信息_\(newName)" + suffix
                nameKeyID = studentNameKeyID
                legacyNameKeys = ["姓名", "学生姓名", "name", "studentname"]
            } else if fileName.hasPrefix("上课信息_\(oldName)_") {
                destinationName = "上课信息_\(newName)_" + fileName.dropFirst("上课信息_\(oldName)_".count)
                nameKeyID = classInfoNameKeyID
                legacyNameKeys = ["姓名", "学生姓名", "name", "studentname"]
            } else if fileName.hasPrefix("教案_") && fileName.hasSuffix("完成情况_\(oldName).CSV") {
                destinationName = String(fileName.dropLast("完成情况_\(oldName).CSV".count))
                    + "完成情况_\(newName).CSV"
            }

            let shouldUpdateStudentInfo = fileName.hasPrefix("学生信息_")
            let shouldUpdateClassInfo = fileName.hasPrefix("上课信息_")
            if shouldUpdateStudentInfo {
                nameKeyID = studentNameKeyID
                legacyNameKeys = ["姓名", "学生姓名", "name", "studentname"]
            } else if shouldUpdateClassInfo {
                nameKeyID = classInfoNameKeyID
                legacyNameKeys = ["姓名", "学生姓名", "name", "studentname"]
            }

            if !TeachingMarkdownFileName.isKind(source, .notebook),
               destinationName != nil || shouldUpdateStudentInfo || shouldUpdateClassInfo {
                let title = destinationName.map { TeachingMarkdownFileName.stem(URL(fileURLWithPath: $0)) }
                let rewrite = try makeCSVRewrite(
                    url: source,
                    newTitle: title,
                    nameKeyID: nameKeyID,
                    legacyNameKeys: legacyNameKeys,
                    newName: newName
                )
                rewrites[source.path] = rewrite
            }
            if let destinationName {
                moves.append(FileMove(
                    source: source,
                    destination: folder.appendingPathComponent(destinationName, isDirectory: false)
                ))
            }
        }
    }

    private static func makeCSVRewrite(
        url: URL,
        newTitle: String?,
        nameKeyID: String?,
        legacyNameKeys: Set<String>,
        newName: String
    ) throws -> FileRewrite {
        try TeachingCloudFileAccess.ensureReady(url)
        let originalData = try Data(contentsOf: url)
        guard let text = String(data: originalData, encoding: .utf8) else {
            throw RenameError.unreadableCSV(url.path)
        }
        if TeachingMarkdownFileName.isKind(url, .table) {
            let (header, originalFields) = try TeachingSingleListMarkdown.read(text)
            var fields = originalFields
            let index = fields.firstIndex { $0.0.id == nameKeyID }
                ?? fields.firstIndex { legacyNameKeys.contains($0.0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .folding(options: [.caseInsensitive, .widthInsensitive], locale: .current).lowercased()) }
            if let index { fields[index].1 = newName }
            let updated = try TeachingSingleListMarkdown.render(
                title: newTitle ?? TeachingMarkdownFileName.stem(url), header: header, fields: fields
            )
            return FileRewrite(url: url, originalData: originalData, updatedData: Data(updated.utf8))
        }
        var rows = ArchiveStorage.parseCSVRowsForMigration(text)

        if let newTitle {
            if let index = rows.firstIndex(where: { $0.first == "[META_TITLE]" }) {
                while rows[index].count < 2 { rows[index].append("") }
                rows[index][1] = newTitle
            }
        }

        let normalizedKeyID = nameKeyID?.trimmingCharacters(in: .whitespacesAndNewlines)
        var contentRowIndex: Int?
        if let normalizedKeyID, !normalizedKeyID.isEmpty {
            contentRowIndex = rows.firstIndex(where: { $0.count >= 3 && $0[0] == normalizedKeyID })
        }
        if contentRowIndex == nil, !legacyNameKeys.isEmpty {
            contentRowIndex = rows.firstIndex(where: { row in
                guard row.count >= 3 else { return false }
                let key = row[1]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
                    .lowercased()
                return legacyNameKeys.contains(key)
            })
        }
        if let contentRowIndex {
            rows[contentRowIndex][2] = newName
        }

        let output = ArchiveStorage.renderCSVRowsForMigration(rows)
        return FileRewrite(url: url, originalData: originalData, updatedData: Data(output.utf8))
    }

    private static func preparePersonalSyncChanges(
        profile: inout TeachingStudentProfileSettings,
        oldName: String,
        newName: String,
        moves: inout [FileMove],
        fileManager: FileManager
    ) throws {
        guard let rawPath = profile.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else { return }
        let oldFolder = URL(fileURLWithPath: rawPath, isDirectory: true)
        let oldSuffix = "-\(oldName)"
        guard oldFolder.lastPathComponent.hasSuffix(oldSuffix) else { return }
        let parent = oldFolder.deletingLastPathComponent()
        try withSyncAccess(parent) { writableParentURL in
            let resolvedOldFolder = writableParentURL.appendingPathComponent(
                oldFolder.lastPathComponent,
                isDirectory: true
            )
            do {
                _ = try fileManager.attributesOfItem(atPath: resolvedOldFolder.path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                throw RenameError.syncFolderMissing(resolvedOldFolder.path)
            }

            let prefix = String(oldFolder.lastPathComponent.dropLast(oldSuffix.count))
            let resolvedNewFolder = writableParentURL
                .appendingPathComponent("\(prefix)-\(newName)", isDirectory: true)
            let exactFileNames: [String: String] = [
                "问题·\(oldName).pdf": "问题·\(newName).pdf",
                "试卷·\(oldName).pdf": "试卷·\(newName).pdf",
                "随堂笔记·\(oldName).pdf": "随堂笔记·\(newName).pdf",
                "随堂笔记·\(oldName).html": "随堂笔记·\(newName).html"
            ]
            var enumerationFailure: Error?
            if let enumerator = fileManager.enumerator(
                at: resolvedOldFolder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles],
                errorHandler: { _, error in
                    enumerationFailure = error
                    return false
                }
            ) {
                for case let source as URL in enumerator {
                    let lowerName = source.lastPathComponent.lowercased()
                    guard let entry = exactFileNames.first(where: { $0.key.lowercased() == lowerName }),
                          try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                    moves.append(FileMove(
                        source: source,
                        destination: source.deletingLastPathComponent().appendingPathComponent(entry.value),
                        syncRoot: writableParentURL
                    ))
                }
            }
            if let enumerationFailure { throw enumerationFailure }
            let lessonFolder = resolvedOldFolder.appendingPathComponent("1·教案", isDirectory: true)
            let splitNotebookSuffix = "·笔记按天切分内容相同"
            let splitNotebook = lessonFolder.appendingPathComponent(
                "随堂笔记·\(oldName)\(splitNotebookSuffix)", isDirectory: true
            )
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: splitNotebook.path, isDirectory: &isDirectory), isDirectory.boolValue {
                moves.append(FileMove(
                    source: splitNotebook,
                    destination: lessonFolder.appendingPathComponent(
                        "随堂笔记·\(newName)\(splitNotebookSuffix)", isDirectory: true
                    ),
                    syncRoot: writableParentURL
                ))
            }
            moves.append(FileMove(source: resolvedOldFolder, destination: resolvedNewFolder, syncRoot: writableParentURL))
            profile.syncBaseFolderPath = resolvedNewFolder.path
        }
    }

    private static func preflight(moves: [FileMove], fileManager: FileManager) throws {
        var destinations = Set<String>()
        for move in moves {
            try withResolvedMove(move) { resolvedMove in
                let sourcePath = resolvedMove.source.standardizedFileURL.path
                let destinationPath = resolvedMove.destination.standardizedFileURL.path
                if resolvedMove.syncRoot != nil {
                    _ = try fileManager.attributesOfItem(atPath: sourcePath)
                } else if !fileManager.fileExists(atPath: sourcePath) {
                    throw RenameError.archiveFolderMissing(sourcePath)
                }
                guard destinations.insert(destinationPath).inserted else {
                    throw RenameError.destinationExists(destinationPath)
                }
                if fileManager.fileExists(atPath: destinationPath) {
                    throw RenameError.destinationExists(destinationPath)
                }
            }
        }
    }

    private static func withSyncAccess<T>(_ root: URL, _ body: (URL) throws -> T) throws -> T {
        do {
            return try TeachingSecurityScopedAccess.withWritableAccess(toPath: root.path, body)
        } catch where TeachingSecurityScopedAccess.isPermissionError(error) {
            throw SyncFolderPermissionError(parent: root)
        }
    }

    private static func withResolvedMove<T>(
        _ move: FileMove,
        _ body: (FileMove) throws -> T
    ) throws -> T {
        if let root = move.syncRoot {
            return try withSyncAccess(root) { authorizedRoot in
                func remap(_ url: URL) -> URL {
                    let relative = url.pathComponents.dropFirst(root.pathComponents.count)
                    let remapped = relative.reduce(authorizedRoot) { $0.appendingPathComponent($1) }
                    return URL(fileURLWithPath: remapped.path, isDirectory: url.hasDirectoryPath)
                }
                return try body(FileMove(
                    source: remap(move.source), destination: remap(move.destination), syncRoot: authorizedRoot
                ))
            }
        }
        let sourceParent = move.source.deletingLastPathComponent()
        let destinationParent = move.destination.deletingLastPathComponent()
        guard sourceParent.standardizedFileURL.path == destinationParent.standardizedFileURL.path else {
            return try body(move)
        }
        return try TeachingSecurityScopedAccess.withWritableAccess(toPath: sourceParent.path) { writableParentURL in
            let resolvedMove = FileMove(
                source: writableParentURL.appendingPathComponent(move.source.lastPathComponent),
                destination: writableParentURL.appendingPathComponent(move.destination.lastPathComponent)
            )
            return try body(resolvedMove)
        }
    }

    private static func performMove(_ move: FileMove, fileManager: FileManager) throws -> FileMove {
        try withResolvedMove(move) { resolvedMove in
            guard resolvedMove.syncRoot != nil else {
                try fileManager.moveItem(at: resolvedMove.source, to: resolvedMove.destination)
                return resolvedMove
            }
            let coordinator = NSFileCoordinator()
            var coordinationError: NSError?
            var result: Result<FileMove, Error>?
            coordinator.coordinate(
                writingItemAt: resolvedMove.source, options: .forMoving,
                writingItemAt: resolvedMove.destination, options: .forReplacing, error: &coordinationError
            ) { source, destination in
                result = Result {
                    guard !fileManager.fileExists(atPath: destination.path) else {
                        throw RenameError.destinationExists(destination.path)
                    }
                    coordinator.item(at: source, willMoveTo: destination)
                    try fileManager.moveItem(at: source, to: destination)
                    coordinator.item(at: source, didMoveTo: destination)
                    return resolvedMove
                }
            }
            if let result { return try result.get() }
            throw coordinationError ?? TeachingCloudFileAccess.AccessError.coordination as NSError
        }
    }

    private static func renamedRecords(
        _ records: [TeachingLessonRecord],
        studentID: UUID,
        newName: String,
        newID: UUID
    ) -> [TeachingLessonRecord] {
        records.map { record in
            guard record.studentID == studentID else { return record }
            var next = record
            next.studentName = newName
            next.studentID = newID
            return next
        }
    }

    private static func rollback(
        completedMoves: [FileMove],
        rewrites: [FileRewrite],
        writtenDigests: [String: String],
        oldSnapshot: TeachingSettingsSnapshot,
        storeBackup: StoreBackup,
        lessonRecordsURL: URL,
        planningRecordsURL: URL,
        weeklyRecordsURL: URL,
        fileManager: FileManager
    ) throws {
        var firstError: Error?
        for move in completedMoves.reversed() {
            do {
                _ = try performMove(
                    FileMove(source: move.destination, destination: move.source, syncRoot: move.syncRoot),
                    fileManager: fileManager
                )
            } catch {
                firstError = firstError ?? error
            }
        }
        for rewrite in rewrites {
            do {
                try LatestCloudFile.replaceForRename(
                    rewrite.originalData, at: rewrite.url, matching: rewrite.updatedData, restoring: true
                )
            } catch {
                firstError = firstError ?? error
            }
        }
        do {
            if let digest = writtenDigests[lessonRecordsURL.path] {
                try TeachingLessonStatisticsStore.saveLessonRecords(storeBackup.lessonRecords, expectedDigest: digest, fileManager: fileManager)
            }
            if let digest = writtenDigests[planningRecordsURL.path] {
                try TeachingLessonPlanningStore.save(storeBackup.planningRecords, kind: .planning, expectedDigest: digest, fileManager: fileManager)
            }
            if let digest = writtenDigests[weeklyRecordsURL.path] {
                try TeachingLessonPlanningStore.save(storeBackup.weeklyRecords, kind: .weekly, expectedDigest: digest, fileManager: fileManager)
            }
            // Settings are committed last. A failed guarded write leaves the old snapshot intact.

        } catch {
            firstError = firstError ?? error
        }
        if let firstError { throw firstError }
    }

    private static func validatePathName(_ name: String) throws {
        let invalidScalars = CharacterSet(charactersIn: "/:\n\r")
        guard name != ".", name != "..", name.rangeOfCharacter(from: invalidScalars) == nil else {
            throw RenameError.invalidName
        }
    }

    private static func foldedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .lowercased()
    }

    private static func resolveEffective(
        defaults: TeachingStudentSystemSettings,
        profile: TeachingStudentProfileSettings
    ) -> (studentInfoNameKeyID: String?, classInfoNameKeyID: String?) {
        (
            profile.studentNameKeyID ?? defaults.studentNameKeyID,
            profile.classInfoNameKeyID ?? defaults.classInfoNameKeyID
        )
    }
}
