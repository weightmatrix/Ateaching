import SwiftUI

extension Notification.Name {
    static let teachingReflectionTaskStarted = Notification.Name("ATeaching.reflectionTaskStarted")
    static let teachingReflectionImageExported = Notification.Name("ATeaching.reflectionImageExported")
    static let teachingScheduleConnectionChanged = Notification.Name("ATeaching.scheduleConnectionChanged")
    static let teachingScheduleStudentsChanged = Notification.Name("ATeaching.scheduleStudentsChanged")
    static let teachingScheduleInboxChanged = Notification.Name("ATeaching.scheduleInboxChanged")
}

struct TeachingScheduleRoster: Decodable {
    struct Student: Decodable, Identifiable {
        let id: UUID
        let name: String
        let color: String
        let recycled: Bool
        let teachingProfile: TeachingScheduleProfile?
        let grade: Int?
        let managerID: UUID?
        let institutionName: String?
        let defaultPrice: String?
        let teachingArchiveRequested: Bool?
        let paymentTiming: String?
        let linkedOnlineUsername: String?
        let linkedStudentUsername: String?

        enum CodingKeys: String, CodingKey {
            case id = "uuid"
            case name, color, grade
            case managerID = "academic_manager"
            case institutionName = "institution_name"
            case defaultPrice = "default_price"
            case teachingArchiveRequested = "teaching_archive_requested"
            case paymentTiming = "payment_timing"
            case linkedOnlineUsername = "linked_online_username"
            case linkedStudentUsername = "linked_student_username"
            case recycled = "is_recycled"
            case teachingProfile = "teaching_profile"
        }
    }

    struct Manager: Decodable, Identifiable {
        let id: UUID
        let name: String
        let institution: UUID?
        let institutionName: String?

        var displayName: String {
            guard let institutionName = institutionName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !institutionName.isEmpty else { return name }
            return "\(name)·\(institutionName)"
        }

        enum CodingKeys: String, CodingKey {
            case id = "uuid"
            case name, institution
            case institutionName = "institution_name"
        }
    }

    struct Today: Decodable {
        let date: String
        let studentIDs: [UUID]

        enum CodingKeys: String, CodingKey {
            case date
            case studentIDs = "student_ids"
        }

        @MainActor func isCurrent(on currentDate: Date) -> Bool {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
            formatter.dateFormat = "yyyy-MM-dd"
            return date == formatter.string(from: currentDate)
        }
    }

    let today: Today?
    let teacherID: UUID
    let managers: [Manager]
    let students: [Student]
    let studentsComplete: Bool?

    func shouldArchiveLinkedStudent(_ id: UUID) -> Bool {
        students.first { $0.id == id }?.recycled ?? (studentsComplete == true)
    }

    enum CodingKeys: String, CodingKey {
        case teacherID = "teacher_id"
        case students, managers, today
        case studentsComplete = "students_complete"
    }
}

nonisolated struct TeachingScheduleProfile: Codable, Equatable {
    var studentInfoTemplateID: String?
    var studentNameKeyID: String?
    var classInfoTemplateID: String?
    var classInfoNameKeyID: String?
    var classInfoContentKeyID: String?
    var classInfoTimeKeyID: String?
    var lessonPlanFolderIDs: [String]?
    var workbookFileID: String?

    init(settings: TeachingStudentProfileSettings) {
        studentInfoTemplateID = settings.studentInfoTemplateID
        studentNameKeyID = settings.studentNameKeyID
        classInfoTemplateID = settings.classInfoTemplateID
        classInfoNameKeyID = settings.classInfoNameKeyID
        classInfoContentKeyID = settings.classInfoContentKeyID
        classInfoTimeKeyID = settings.classInfoTimeKeyID
        lessonPlanFolderIDs = settings.lessonPlanFolderIDs
        workbookFileID = settings.workbookFileID
    }

    var hasTeachingSettings: Bool {
        lessonPlanFolderIDs != nil || studentInfoTemplateID != nil || studentNameKeyID != nil ||
            classInfoTemplateID != nil || classInfoNameKeyID != nil || classInfoContentKeyID != nil ||
            classInfoTimeKeyID != nil || workbookFileID != nil
    }

    func apply(to settings: inout TeachingStudentProfileSettings) {
        settings.studentInfoTemplateID = studentInfoTemplateID
        settings.studentNameKeyID = studentNameKeyID
        settings.classInfoTemplateID = classInfoTemplateID
        settings.classInfoNameKeyID = classInfoNameKeyID
        settings.classInfoContentKeyID = classInfoContentKeyID
        settings.classInfoTimeKeyID = classInfoTimeKeyID
        settings.lessonPlanFolderIDs = lessonPlanFolderIDs ?? []
        settings.workbookFileID = workbookFileID
    }
}

@MainActor
private enum TeachingPublishedCatalog {
    static var last: (code: UUID, body: Data)?
}

extension TeachingScheduleSession {
    struct TodaySchedule: Decodable {
        let teacherID: UUID
        let today: TeachingScheduleRoster.Today?

        enum CodingKeys: String, CodingKey {
            case teacherID = "teacher_id"
            case today
        }
    }

    func todaySchedule() async throws -> TodaySchedule {
        let data: Data
        do {
            data = try await request(resource.appendingPathComponent("today", isDirectory: true), method: "GET")
        } catch let error as NSError where error.domain == "ATeaching.Schedule" && error.code == 404 {
            data = try await request(resource.appendingPathComponent("roster", isDirectory: true), method: "GET")
        }
        return try JSONDecoder().decode(TodaySchedule.self, from: data)
    }

    func roster() async throws -> TeachingScheduleRoster {
        let data = try await request(resource.appendingPathComponent("roster", isDirectory: true), method: "GET")
        let roster = try JSONDecoder().decode(TeachingScheduleRoster.self, from: data)
        if roster.teacherID != teacherID {
            throw TeachingScheduleStudentSync.failure("排课网返回了不同教师的课表。")
        }
        return roster
    }

    func archiveInbox() async throws -> [TeachingScheduleRoster.Student] {
        struct Inbox: Decodable { let students: [TeachingScheduleRoster.Student] }
        let data = try await request(resource.appendingPathComponent("archive-inbox", isDirectory: true), method: "GET")
        return try JSONDecoder().decode(Inbox.self, from: data).students
    }

    func acknowledgeArchive(_ id: UUID) async throws {
        let body = try JSONEncoder().encode(["student_id": id.uuidString])
        _ = try await request(resource.appendingPathComponent("archive-inbox", isDirectory: true), method: "POST", body: body)
    }

    private struct StudentChangeInbox: Decodable {
        struct Change: Decodable {
            let id: UUID
        }

        let changes: [Change]
    }

    func pendingStudentChangeIDs() async throws -> [UUID] {
        let url = resource.appendingPathComponent("student-changes", isDirectory: true)
        do {
            let data = try await request(url, method: "GET")
            return try JSONDecoder().decode(StudentChangeInbox.self, from: data).changes.map(\.id)
        } catch let error as NSError where error.domain == "ATeaching.Schedule" && error.code == 404 {
            return []
        }
    }

    func acknowledgeStudentChanges(_ ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        let url = resource.appendingPathComponent("student-changes", isDirectory: true)
        let body = try JSONEncoder().encode(["ids": ids])
        _ = try await request(url, method: "POST", body: body)
    }

    func allocateStudentID() async throws -> UUID {
        struct Allocation: Decodable { let uuid: UUID }
        let url = resource.appendingPathComponent("student-id", isDirectory: true)
        let data = try await request(url, method: "POST")
        return try JSONDecoder().decode(Allocation.self, from: data).uuid
    }

    struct CreatedStudent: Decodable {
        let uuid: UUID
        let name: String
    }

    @discardableResult
    func writeStudent(id: UUID, method: String, fields: [String: String]? = nil, profile: TeachingScheduleProfile? = nil, clearedFields: [String] = []) async throws -> CreatedStudent? {
        guard Self.load()?.code == code else {
            throw TeachingScheduleStudentSync.failure("排课账号已变更，请重新打开学生页面。")
        }
        let url = resource.appendingPathComponent("students", isDirectory: true)
            .appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        var payload: [String: Any] = fields ?? [:]
        for field in clearedFields { payload[field] = NSNull() }
        if let profile {
            payload["teaching_profile"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile))
        }
        let body = method == "DELETE" ? nil : try JSONSerialization.data(withJSONObject: payload)
        let response = try await request(url, method: method, body: body)
        guard method == "PUT" else { return nil }
        return try JSONDecoder().decode(CreatedStudent.self, from: response)
    }

    @MainActor func publishCatalog() async throws {
        let selection = try TeachingStudentSelectionSupport.loadSelectionData()
        let settings = try TeachingStudentSettingsStore.loadStudentSystemSettings()
        let defaults = TeachingScheduleProfile(settings: TeachingStudentProfileSettings(
            studentInfoTemplateID: settings.studentInfoTemplateID,
            studentNameKeyID: settings.studentNameKeyID,
            classInfoTemplateID: settings.classInfoTemplateID,
            classInfoNameKeyID: settings.classInfoNameKeyID,
            classInfoContentKeyID: settings.classInfoContentKeyID,
            classInfoTimeKeyID: settings.classInfoTimeKeyID,
            lessonPlanFolderIDs: settings.lessonPlanFolderIDs,
            workbookFileID: settings.workbookFileID
        ))
        let catalog: [String: Any] = [
            "defaults": try JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)),
            "templates": selection.singleListTemplates.map { template in
                ["id": template.id, "title": template.title,
                 "rows": template.rows.map { ["id": $0.id, "title": $0.title] }] as [String: Any]
            },
            "workbooks": selection.checklistTemplates.map { ["id": $0.id, "title": $0.title] },
            "lessonPlans": selection.lessonPlanFolders
        ]
        let body = try JSONSerialization.data(withJSONObject: ["catalog": catalog], options: .sortedKeys)
        if let last = TeachingPublishedCatalog.last, last.code == code, last.body == body { return }
        _ = try await request(resource.appendingPathComponent("catalog", isDirectory: true), method: "PATCH", body: body)
        TeachingPublishedCatalog.last = (code, body)
    }
}

@MainActor
enum TeachingScheduleStudentSync {
    static func matchName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func processArchive(_ remote: TeachingScheduleRoster.Student, teacherID: UUID) async throws -> Bool {
        let snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        guard !snapshot.hasCloudConflict else { return false }
        if let local = snapshot.students.first(where: {
            $0.scheduleTeacherID == teacherID && $0.scheduleStudentID == remote.id
        }) {
            try await finishRequestedArchive(studentID: local.id)
        } else {
            let remoteName = TeachingScheduleNameMatching.normalized(remote.name)
            guard !snapshot.students.contains(where: {
                let localName = TeachingScheduleNameMatching.normalized($0.name)
                return localName == remoteName ||
                    ($0.scheduleStudentID == nil && TeachingScheduleNameMatching.similar(localName, remoteName))
            }) else { return false }
            try await adopt(remote, teacherID: teacherID, localID: nil)
        }
        let current = try TeachingStudentSettingsStore.loadSnapshot()
        return !current.hasCloudConflict && current.students.contains {
            $0.scheduleTeacherID == teacherID && $0.scheduleStudentID == remote.id && $0.scheduleArchivePending != true
        }
    }

    static func adopt(_ remote: TeachingScheduleRoster.Student, teacherID: UUID, localID: UUID?, interactive: Bool = false) async throws {
        guard !remote.recycled else { return }
        let cleanName = remote.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName != ".", cleanName != "..",
              cleanName.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.newlines)) == nil else {
            throw failure("排课学生姓名无法用作档案名称：\(remote.name)")
        }
        var snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        guard !snapshot.hasCloudConflict else {
            throw failure("学生设置存在 iCloud 冲突，请先恢复学生设置。")
        }
        let matched = snapshot.students.first {
            $0.scheduleTeacherID == teacherID && $0.scheduleStudentID == remote.id
        }
        if let localID, let matched, matched.id != localID {
            throw failure("该排课学生已关联其他档案。")
        }
        let targetID = matched?.id ?? localID
        if let targetID {
            guard let target = snapshot.students.first(where: { $0.id == targetID }),
                  target.scheduleTeacherID == nil ||
                    (target.scheduleTeacherID == teacherID && target.scheduleStudentID == remote.id) else {
                throw failure("这个授课学生已关联其他排课档案。")
            }
            try await TeachingStudentRenameService.renameStudent(
                studentID: target.id, from: target.name, to: cleanName,
                scheduleIdentity: .init(studentID: remote.id, teacherID: teacherID, color: remote.color),
                requireUnchangedName: true
            )
            try applyRemoteProfile(remote, localID: remote.id)
            try await finishRequestedArchive(studentID: remote.id, interactive: interactive)
            NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
            return
        } else {
            let archive = try ArchiveStorage.ensureArchiveRoot()
                .appendingPathComponent("学生", isDirectory: true)
                .appendingPathComponent(cleanName, isDirectory: true)
            guard !snapshot.students.contains(where: {
                $0.id == remote.id || $0.name.compare(cleanName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }), !FileManager.default.fileExists(atPath: archive.path) else {
                throw failure("已存在名为「\(cleanName)」的授课档案，请先选择对应学生。")
            }
            var student = TeachingStudentItem(id: remote.id, name: cleanName, scheduleColorHex: remote.color,
                                              scheduleStudentID: remote.id, scheduleTeacherID: teacherID,
                                              scheduleArchivePending: remote.teachingArchiveRequested == true ? true : nil)
            if let teaching = remote.teachingProfile, teaching.hasTeachingSettings {
                var profile = TeachingStudentProfileSettings()
                teaching.apply(to: &profile)
                TeachingStudentSelectionSupport.sanitizeSelections(&profile, using: try TeachingStudentSelectionSupport.loadSelectionData())
                snapshot.studentProfiles[student.id.uuidString] = profile
                student.scheduleProfile = teaching
            }
            snapshot.students.append(student)
        }
        try TeachingStudentSettingsStore.saveSnapshot(snapshot)
        NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
        try await finishRequestedArchive(studentID: remote.id, interactive: interactive)
    }

    private struct SyncFolderAuthorizationRequired: LocalizedError {
        let directory: URL

        var errorDescription: String? {
            "学生已匹配。请授权“\(directory.lastPathComponent)”后补齐同步文件夹。"
        }
    }

    static func finishRequestedArchive(studentID: UUID, interactive: Bool = false) async throws {
        do {
            try await completeRequestedArchive(studentID: studentID)
        } catch let failure as SyncFolderAuthorizationRequired {
            #if os(macOS)
            if interactive {
                try TeachingSecurityScopedAccess.authorizeStudentFolder(failure.directory, actionDescription: "学生建档")
                try await completeRequestedArchive(studentID: studentID)
                return
            }
            #endif
            throw failure
        }
    }

    private static func completeRequestedArchive(studentID: UUID) async throws {
        let baseline = try TeachingStudentSettingsStore.loadSnapshot()
        guard !baseline.hasCloudConflict,
              let student = baseline.students.first(where: { $0.id == studentID }) else { return }
        let pending = student.scheduleArchivePending == true
        let baselineProfile = baseline.studentProfiles[studentID.uuidString]
        let profile = baselineProfile ?? TeachingStudentProfileSettings()
        let missingLink = profile.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        guard pending || missingLink else { return }

        let syncPath = try await Task.detached(priority: .utility) {
            let defaults = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            let syncPath: String?
            do {
                syncPath = try TeachingStudentSyncFolderFactory.ensureStudentSyncFolder(
                    studentName: student.name, linkedPath: profile.syncBaseFolderPath,
                    defaultBasePath: defaults.syncBaseFolderPath
                )
            } catch where TeachingSecurityScopedAccess.isPermissionError(error) {
                guard let path = missingLink ? defaults.syncBaseFolderPath : profile.syncBaseFolderPath else { throw error }
                throw SyncFolderAuthorizationRequired(directory: URL(fileURLWithPath: path, isDirectory: true))
            }
            if pending, try TeachingStudentSettingsStore.loadFeatureFlags().enableStudentProvisioning {
                try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                    for: student, defaultSettings: defaults, profileOverride: profile
                )
            }
            return syncPath
        }.value

        guard pending || syncPath != nil else { return }
        var snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        guard !snapshot.hasCloudConflict,
              let index = snapshot.students.firstIndex(where: { $0.id == studentID && $0.name == student.name }),
              snapshot.studentProfiles[studentID.uuidString] == baselineProfile else {
            throw failure("学生档案在建档期间发生变化，将在下次同步时核对。")
        }
        var updatedProfile = profile
        updatedProfile.syncBaseFolderPath = syncPath
        snapshot.studentProfiles[studentID.uuidString] = updatedProfile
        snapshot.students[index].scheduleArchivePending = nil
        try TeachingStudentSettingsStore.saveSnapshot(snapshot)
        NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
    }

    private static func applyRemoteProfile(_ remote: TeachingScheduleRoster.Student, localID: UUID) throws {
        var snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        guard let index = snapshot.students.firstIndex(where: { $0.id == localID }) else { return }
        let colorChanged = snapshot.students[index].scheduleColorHex != remote.color
        let previousProfile = snapshot.students[index].scheduleProfile
        let profile = remote.teachingProfile.flatMap { $0.hasTeachingSettings ? $0 : nil }
        let profileChanged = remote.teachingProfile != nil && previousProfile != profile
        guard colorChanged || profileChanged else { return }
        snapshot.students[index].scheduleColorHex = remote.color
        if profileChanged, let teaching = remote.teachingProfile {
            var settings = snapshot.studentProfiles[localID.uuidString] ?? TeachingStudentProfileSettings()
            teaching.apply(to: &settings)
            TeachingStudentSelectionSupport.sanitizeSelections(&settings, using: try TeachingStudentSelectionSupport.loadSelectionData())
            snapshot.studentProfiles[localID.uuidString] = settings
            snapshot.students[index].scheduleProfile = profile
        }
        try TeachingStudentSettingsStore.saveSnapshot(snapshot)
        NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
    }

    static func syncMatchedColors(_ roster: TeachingScheduleRoster) throws {
        var snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        let remoteColors = Dictionary(uniqueKeysWithValues: roster.students.filter { !$0.recycled }.map { ($0.id, $0.color) })
        var changed = false
        for index in snapshot.students.indices {
            let student = snapshot.students[index]
            guard student.scheduleTeacherID == roster.teacherID,
                  let id = student.scheduleStudentID, let color = remoteColors[id],
                  student.scheduleColorHex != color else { continue }
            snapshot.students[index].scheduleColorHex = color
            changed = true
        }
        if changed {
            try TeachingStudentSettingsStore.saveSnapshot(snapshot)
            NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
        }
    }

    @discardableResult
    static func pull(_ roster: TeachingScheduleRoster) async throws -> Bool {
        guard TeachingClassSessionCenter.shared.session == nil,
              !(await TeachingCourseJobCenter.shared.hasActiveJobs()) else { return false }
        var snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        guard !snapshot.hasCloudConflict else { throw failure("学生设置存在 iCloud 冲突，未同步网站变更。") }
        let backups = try TeachingStudentBackupService.listBackups()
        var failures: [String] = []
        let archivedOnWebsite = snapshot.students.filter { student in
            guard student.scheduleTeacherID == roster.teacherID, let id = student.scheduleStudentID else { return false }
            return roster.shouldArchiveLinkedStudent(id)
        }
        for live in archivedOnWebsite {
            do {
                let backupExists = backups.contains {
                    $0.student.scheduleTeacherID == roster.teacherID && $0.student.scheduleStudentID == live.scheduleStudentID
                }
                let archived = try TeachingStudentBackupService.backupStudents([live])
                guard archived.movedStudentIDs.contains(live.id) || backupExists else {
                    throw failure("档案未能移入备份。")
                }
                snapshot.students.removeAll { $0.id == live.id }
                snapshot.studentProfiles.removeValue(forKey: live.id.uuidString)
                try TeachingStudentSettingsStore.saveSnapshot(snapshot)
                snapshot = try TeachingStudentSettingsStore.loadSnapshot()
                NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
            } catch {
                snapshot = try TeachingStudentSettingsStore.loadSnapshot()
                failures.append("\(live.name)：\(error.localizedDescription)")
            }
        }
        for remote in roster.students where !remote.recycled {
            guard !snapshot.students.contains(where: {
                $0.scheduleTeacherID == roster.teacherID && $0.scheduleStudentID == remote.id
            }), let backup = backups.first(where: {
                $0.student.scheduleTeacherID == roster.teacherID && $0.student.scheduleStudentID == remote.id
            }) else { continue }
            do {
                guard !snapshot.students.contains(where: { $0.name == backup.student.name || $0.id == backup.student.id }) else {
                    throw failure("恢复时与当前档案冲突。")
                }
                let restored = try TeachingStudentBackupService.restoreBackups([backup]) { student, profile in
                    var next = snapshot
                    next.students.append(student)
                    next.studentProfiles[student.id.uuidString] = profile
                    try TeachingStudentSettingsStore.saveSnapshot(next)
                }
                guard !restored.restoredStudents.isEmpty else {
                    throw failure("档案未能恢复。")
                }
                snapshot = try TeachingStudentSettingsStore.loadSnapshot()
                NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
            } catch {
                snapshot = try TeachingStudentSettingsStore.loadSnapshot()
                failures.append("\(remote.name)：\(error.localizedDescription)")
            }
        }
        for remote in roster.students where !remote.recycled {
            do {
                let local = snapshot.students.first {
                    $0.scheduleTeacherID == roster.teacherID && $0.scheduleStudentID == remote.id
                }
                if let local {
                    if local.name != remote.name {
                        try await adopt(remote, teacherID: roster.teacherID, localID: local.id)
                    } else {
                        try applyRemoteProfile(remote, localID: local.id)
                        try await finishRequestedArchive(studentID: local.id)
                    }
                }
            } catch {
                failures.append("\(remote.name)：\(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            throw failure(failures.joined(separator: "；"))
        }
        return true
    }

    static func saveProfile(_ profile: TeachingStudentProfileSettings, for student: TeachingStudentItem, icon: String? = nil, color: String? = nil) async throws {
        let selectedIcon = icon ?? student.iconName
        let teaching = TeachingScheduleProfile(settings: profile)
        if let id = student.scheduleStudentID {
            guard let teacher = student.scheduleTeacherID, let connection = TeachingScheduleSession.load() else {
                throw failure("请先登录这位学生对应的排课教师账号。")
            }
            guard try await connection.roster().teacherID == teacher else {
                throw failure("当前排课老师和这位学生的关联不一致。")
            }
            try await connection.writeStudent(id: id, method: "PATCH", profile: teaching)
        }
        var snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        guard let index = snapshot.students.firstIndex(where: { $0.id == student.id }) else {
            throw failure("学生档案已经变更。")
        }
        snapshot.studentProfiles[student.id.uuidString] = profile
        snapshot.students[index].iconName = selectedIcon
        if let color { snapshot.students[index].scheduleColorHex = color }
        if student.scheduleStudentID != nil { snapshot.students[index].scheduleProfile = teaching }
        try TeachingStudentSettingsStore.saveSnapshot(snapshot)
        NotificationCenter.default.post(name: .teachingStudentsDidChange, object: nil)
    }

    nonisolated static func failure(_ message: String) -> NSError {
        NSError(domain: "ATeaching.Schedule.Roster", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

struct TeachingScheduleInitializationView: View {
    @State private var roster: TeachingScheduleRoster?
    @State private var localStudents: [TeachingStudentItem] = []
    @State private var missingSyncFolderIDs: Set<UUID> = []
    @State private var choices: [UUID: UUID] = [:]
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        AppSettingsPage(title: "学生配置", subtitle: "确认建议匹配，或手动选择授课学生") {
            AppSettingsCard(title: "学生名单", systemImage: "person.2") {
                Button("刷新排课名单") { run { try await reload() } }.disabled(busy)
                if let roster {
                    ForEach(roster.students.filter { !$0.recycled }) { remote in
                        HStack {
                            Text(remote.name)
                            Spacer()
                            if let matched = localStudents.first(where: {
                                $0.scheduleTeacherID == roster.teacherID && $0.scheduleStudentID == remote.id
                            }) {
                                Text(matched.name).foregroundStyle(.secondary)
                                if matched.scheduleArchivePending == true || missingSyncFolderIDs.contains(matched.id) {
                                    Button("补齐同步文件夹") {
                                        run {
                                            try await TeachingScheduleStudentSync.finishRequestedArchive(studentID: matched.id, interactive: true)
                                            try refreshLocalStudents()
                                        }
                                    }
                                    .disabled(busy)
                                }
                            } else {
                                Picker("对应授课学生", selection: Binding(
                                    get: { choices[remote.id] },
                                    set: { choices[remote.id] = $0 }
                                )) {
                                    Text("暂不匹配").tag(UUID?.none)
                                    ForEach(localStudents.filter { $0.scheduleTeacherID == nil && $0.scheduleStudentID == nil }) { student in
                                        Text(student.name).tag(Optional(student.id))
                                    }
                                }
                                Button(choices[remote.id] == nil ? "添加到授课" : "确认匹配") {
                                    run {
                                        try await TeachingScheduleStudentSync.adopt(
                                            remote, teacherID: roster.teacherID, localID: choices[remote.id], interactive: true
                                        )
                                        try refreshLocalStudents()
                                    }
                                }
                                .disabled(busy)
                            }
                        }
                    }
                }
                AppSettingsStatusMessage(message: message)
            }
        }
        .task { run { try await reload() } }
    }

    private func reload() async throws {
        guard let connection = TeachingScheduleSession.load() else {
            throw TeachingScheduleStudentSync.failure("请先在「项目设置 → 排课账号」登录教师账号。")
        }
        let roster = try await connection.roster()
        self.roster = roster
        try TeachingScheduleStudentSync.syncMatchedColors(roster)
        try await connection.publishCatalog()
        try refreshLocalStudents()
        let claimed = Set(localStudents.filter { $0.scheduleTeacherID == roster.teacherID }.compactMap(\.scheduleStudentID))
        let keepLocal = Set(UserDefaults.standard.stringArray(forKey: "teaching.schedule.localOnly.\(roster.teacherID.uuidString)") ?? [])
        let matches = TeachingScheduleNameMatching.suggestions(
            local: localStudents.filter { $0.scheduleTeacherID == nil && $0.scheduleStudentID == nil }
                .map { ($0.id, $0.name) },
            remote: roster.students.filter { !$0.recycled && !claimed.contains($0.id) }.map { ($0.id, $0.name) }
        )
        choices = Dictionary(uniqueKeysWithValues: matches.compactMap { local, remote in
            keepLocal.contains(local.uuidString) ? nil : (remote, local)
        })
    }

    private func refreshLocalStudents() throws {
        let snapshot = try TeachingStudentSettingsStore.loadSnapshot()
        localStudents = snapshot.students
        missingSyncFolderIDs = []
        if let base = snapshot.studentSystem.syncBaseFolderPath, !base.isEmpty {
            missingSyncFolderIDs = Set(snapshot.students.filter {
                snapshot.studentProfiles[$0.id.uuidString]?.syncBaseFolderPath?.isEmpty ?? true
            }.map(\.id))
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch {
                message = error.localizedDescription
                try? refreshLocalStudents()
            }
        }
    }
}
