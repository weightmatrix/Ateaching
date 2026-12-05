import SwiftUI
import UniformTypeIdentifiers

// MARK: - 学生建档
struct TeachingAddStudentSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingStudents: [TeachingStudentItem]
    @State private var scheduleRoster: TeachingScheduleRoster?
    @State private var connectionCode: UUID?
    @State private var checkingSchedule = true
    @State private var scheduleError: String?

    @State private var studentID = UUID()
    @State private var allocatedStudentID: UUID?
    @State private var saving = false
    @State private var scheduleManager: UUID?
    @State private var scheduleTeacherPrice = ""
    @State private var scheduleGrade: Int?
    @State private var schedulePayment = "postpaid"
    let onConfirm: (TeachingStudentItem, TeachingStudentProfileSettings, String?) async throws -> Void

    @State private var name = ""
    @State private var iconName = TeachingStudentItem.supportedIcons.first ?? "person.fill"
    @State private var selectedColor: String?

    @State private var defaultSettings = TeachingStudentSystemSettings()
    @State private var draftSettings = TeachingStudentProfileSettings()
    @State private var selectionData = TeachingSelectionData.empty
    @State private var featureFlags = TeachingFeatureFlags()
    @State private var statusMessage = ""
    @State private var didLoadDefaults = false
    @State private var showSyncFolderPicker = false

    var body: some View {
        Group {
            if AppBackgroundSettingsStore.load().designStyle == .floatingLight {
                MarkdownPopupPanel(title: "添加学生") {
                    studentForm.padding(.top, 8)
                } actions: {
                    cancelButton.appGlassButtonStyle()
                    createButton.appGlassButtonStyle(.prominent)
                }
            } else {
                NavigationStack {
                    studentForm
                        .navigationTitle("添加学生")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { cancelButton }
                            ToolbarItem(placement: .confirmationAction) { createButton }
                        }
                }
            }
        }
        .singleListAdaptivePresentation(minWidth: 600, minHeight: 620)
        .task {
            if !didLoadDefaults {
                didLoadDefaults = true
                loadDefaults()
            }
            await loadScheduleRoster()
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingScheduleConnectionChanged)) { _ in
            if !saving { Task { await loadScheduleRoster() } }
        }
        .fileImporter(
            isPresented: $showSyncFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let folderURL = urls.first {
                    let canonicalURL = TeachingSecurityScopedAccess.canonicalFolderURL(folderURL)
                    draftSettings.syncBaseFolderPath = canonicalURL.path
                    do {
                        try TeachingSecurityScopedAccess.storeBookmark(for: folderURL)
                    } catch {
                        statusMessage = "目录授权保存失败：\(error.localizedDescription)"
                    }
                }
            case .failure(let error):
                statusMessage = "目录选择失败：\(error.localizedDescription)"
            }
        }
        .onChange(of: draftSettings.studentInfoTemplateID) { _, _ in
            TeachingStudentSelectionSupport.sanitizeSelections(&draftSettings, using: selectionData)
        }
        .onChange(of: draftSettings.classInfoTemplateID) { _, _ in
            TeachingStudentSelectionSupport.sanitizeSelections(&draftSettings, using: selectionData)
        }
    }

    private var studentForm: some View {
        Form {
            basicInfoSection
            studentInfoSection
            classInfoSection
            lessonPlansSection
            workbookSection
            syncFolderSection
            if let scheduleRoster {
                Section("排课信息") {
                    Picker("学管", selection: $scheduleManager) {
                        Text("未分配学管").tag(UUID?.none).disabled(true)
                        ForEach(scheduleRoster.managers) { manager in
                            Text(manager.displayName).tag(Optional(manager.id))
                        }
                    }
                    Picker("年级", selection: $scheduleGrade) {
                        Text("未指定").tag(Int?.none)
                        ForEach(1...12, id: \.self) { grade in
                            Text("\(grade) 年级").tag(Optional(grade))
                        }
                    }
                    TextField("课费（每小时）", text: $scheduleTeacherPrice)
                    Picker("付款方式", selection: $schedulePayment) {
                        Text("课后付").tag("postpaid")
                        Text("预付").tag("prepaid")
                    }
                }
            }

            if checkingSchedule {
                ProgressView("正在读取排课资料")
            } else if let scheduleError {
                Section("排课资料") {
                    Text(scheduleError).foregroundStyle(.secondary)
                    Button("重新读取排课") { Task { await loadScheduleRoster() } }
                        .appGlassButtonStyle()
                }
            }
            TeachingStatusMessageSection(message: statusMessage)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var cancelButton: some View {
        Button("取消") { dismiss() }.disabled(saving)
    }

    private var createButton: some View {
        Button("创建") { Task { await createStudent() } }
            .disabled(!canCreateStudent || saving)
    }

    private func loadScheduleRoster() async {
        checkingSchedule = true
        defer { checkingSchedule = false }
        scheduleError = nil
        scheduleRoster = nil
        let connection = TeachingScheduleSession.load()
        if connection?.code != connectionCode {
            scheduleManager = nil
            allocatedStudentID = nil
        }
        connectionCode = connection?.code
        guard let connection else {
            if TeachingScheduleSession.requiresOnlineStudentWrites {
                scheduleError = "请先在「项目设置 → 排课账号」登录教师账号，再创建学生。"
            }
            return
        }
        do {
            let roster = try await connection.roster()
            guard TeachingScheduleSession.load()?.code == connection.code else {
                throw TeachingScheduleStudentSync.failure("排课账号已变更，请重新读取排课。")
            }
            scheduleRoster = roster
        } catch {
            guard !Task.isCancelled else { return }
            scheduleError = error.localizedDescription
        }
    }

    private var basicInfoSection: some View {
        let activeColor = effectiveColor
        return Section("基础信息") {
            TextField("学生姓名", text: $name)
            TeachingStudentAvatarPicker(selection: $iconName, color: TeachingScheduleStudentColors.color(activeColor) ?? .accentColor)
            Button("自动选色") { selectedColor = nil }
                .appGlassButtonStyle()
                .accessibilityAddTraits(selectedColor == nil ? .isSelected : [])
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 34))], spacing: 10) {
                ForEach(TeachingScheduleStudentColors.presets, id: \.self) { hex in
                    Button {
                        selectedColor = hex
                    } label: {
                        ZStack {
                            Circle().fill(TeachingScheduleStudentColors.color(hex) ?? .clear)
                            if hex == activeColor {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hex)
                    .accessibilityAddTraits(hex == activeColor ? .isSelected : [])
                }
            }
        }
    }

    private var studentInfoSection: some View {
        Section("学生信息模板") {
            Picker("学生信息模板", selection: $draftSettings.studentInfoTemplateID) {
                Text("未选择").tag(Optional<String>.none)
                ForEach(selectionData.singleListTemplates) { template in
                    Text(template.title).tag(Optional(template.id))
                }
            }
            .pickerStyle(.menu)

            Picker("姓名栏", selection: $draftSettings.studentNameKeyID) {
                Text("未选择").tag(Optional<String>.none)
                ForEach(studentNameRowOptions) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
            .pickerStyle(.menu)
            .disabled(draftSettings.studentInfoTemplateID == nil || studentNameRowOptions.isEmpty)
        }
    }

    private var classInfoSection: some View {
        Section("上课信息模板") {
            Picker("上课信息模板", selection: $draftSettings.classInfoTemplateID) {
                Text("未选择").tag(Optional<String>.none)
                ForEach(selectionData.singleListTemplates) { template in
                    Text(template.title).tag(Optional(template.id))
                }
            }
            .pickerStyle(.menu)

            Picker("姓名", selection: $draftSettings.classInfoNameKeyID) {
                Text("未选择").tag(Optional<String>.none)
                ForEach(classInfoNameRowOptions) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
            .pickerStyle(.menu)
            .disabled(draftSettings.classInfoTemplateID == nil || classInfoNameRowOptions.isEmpty)

            Picker("内容", selection: $draftSettings.classInfoContentKeyID) {
                Text("未选择").tag(Optional<String>.none)
                ForEach(classInfoContentRowOptions) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
            .pickerStyle(.menu)
            .disabled(draftSettings.classInfoTemplateID == nil || classInfoContentRowOptions.isEmpty)

            Picker("时间", selection: $draftSettings.classInfoTimeKeyID) {
                Text("未选择").tag(Optional<String>.none)
                ForEach(classInfoTimeRowOptions) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
            .pickerStyle(.menu)
            .disabled(draftSettings.classInfoTemplateID == nil || classInfoTimeRowOptions.isEmpty)
        }
    }

    private var lessonPlansSection: some View {
        Section("教案（可多选）") {
            if selectionData.lessonPlanFolders.isEmpty {
                Text("未发现可选教案文件夹")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(selectionData.lessonPlanFolders, id: \.self) { folder in
                    Toggle(
                        folder,
                        isOn: TeachingStudentSelectionBindings.containsLessonPlanFolder(
                            settings: Binding(
                                get: { draftSettings },
                                set: { draftSettings = $0 }
                            ),
                            folder: folder
                        )
                    )
                }
            }
            Text("当前选择：\(draftSettings.lessonPlanFolderIDs.isEmpty ? "未选择" : draftSettings.lessonPlanFolderIDs.joined(separator: "、"))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var workbookSection: some View {
        Section("教辅（可选）") {
            if selectionData.checklistTemplates.isEmpty {
                Text("暂无教辅模板").foregroundStyle(.secondary)
            }
            ForEach(selectionData.checklistTemplates) { template in
                Toggle(template.title, isOn: Binding(
                    get: { draftSettings.workbookFileID == template.id },
                    set: { draftSettings.workbookFileID = $0 ? template.id : nil }
                ))
            }
        }
    }

    private var syncFolderSection: some View {
        Section("文件夹") {
            Text(draftSettings.syncBaseFolderPath ?? "未选择")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2...4)
            HStack {
                Button("选择文件夹") {
                    showSyncFolderPicker = true
                }
                if draftSettings.syncBaseFolderPath != nil {
                    Button("清除") {
                        draftSettings.syncBaseFolderPath = nil
                    }
                }
            }
            Text("创建时会在该目录下生成“5位序号-学生名”，并自动创建 1·教案 / 2·问题 / 3·试卷。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var effectiveColor: String {
        let linkedColors = scheduleRoster?.students.filter { !$0.recycled }.map(\.color)
        return selectedColor ?? TeachingScheduleStudentColors.next(
            used: Set(linkedColors ?? existingStudents.compactMap(\.scheduleColorHex))
        )
    }

    private var canCreateStudent: Bool {
        let classInfoKeys = [
            draftSettings.classInfoNameKeyID,
            draftSettings.classInfoContentKeyID,
            draftSettings.classInfoTimeKeyID
        ].compactMap { $0 }
        return didLoadDefaults && !checkingSchedule && scheduleError == nil &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            draftSettings.studentInfoTemplateID != nil &&
            draftSettings.studentNameKeyID != nil &&
            draftSettings.classInfoTemplateID != nil &&
            Set(classInfoKeys).count == 3
    }

    private var studentNameRowOptions: [TeachingTemplateRowOption] {
        TeachingStudentSelectionSupport.rowOptions(for: draftSettings.studentInfoTemplateID, in: selectionData)
    }

    private var classInfoAllRowOptions: [TeachingTemplateRowOption] {
        TeachingStudentSelectionSupport.classInfoRowOptions(for: draftSettings.classInfoTemplateID, in: selectionData)
    }

    private var classInfoNameRowOptions: [TeachingTemplateRowOption] {
        classInfoAllRowOptions
    }

    private var classInfoContentRowOptions: [TeachingTemplateRowOption] {
        classInfoAllRowOptions.filter { $0.id != draftSettings.classInfoNameKeyID }
    }

    private var classInfoTimeRowOptions: [TeachingTemplateRowOption] {
        classInfoAllRowOptions.filter {
            $0.id != draftSettings.classInfoNameKeyID &&
            $0.id != draftSettings.classInfoContentKeyID
        }
    }

    private func loadDefaults() {
        do {
            defaultSettings = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            featureFlags = try TeachingStudentSettingsStore.loadFeatureFlags()
            selectionData = (try? TeachingStudentSelectionSupport.loadSelectionData()) ?? .empty
            draftSettings = TeachingStudentProfileSettings(
                studentInfoTemplateID: defaultSettings.studentInfoTemplateID,
                studentNameKeyID: defaultSettings.studentNameKeyID,
                classInfoTemplateID: defaultSettings.classInfoTemplateID,
                classInfoNameKeyID: defaultSettings.classInfoNameKeyID,
                classInfoContentKeyID: defaultSettings.classInfoContentKeyID,
                classInfoTimeKeyID: defaultSettings.classInfoTimeKeyID,
                lessonPlanFolderIDs: defaultSettings.lessonPlanFolderIDs,
                workbookFileID: defaultSettings.workbookFileID,
                syncBaseFolderPath: defaultSettings.syncBaseFolderPath
            )
            TeachingStudentSelectionSupport.sanitizeSelections(&draftSettings, using: selectionData)
        } catch {
            statusMessage = "默认设置加载失败：\(error.localizedDescription)"
        }
    }

    private func createStudent() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            statusMessage = "请输入学生姓名。"
            return
        }
        var onlineConfirmed = false
        var stage = "validate"
        do {
            guard !existingStudents.contains(where: {
                $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) else {
                throw TeachingScheduleStudentSync.failure("已存在同名学生。")
            }
            guard TeachingScheduleSession.load()?.code == connectionCode else {
                throw TeachingScheduleStudentSync.failure("排课账号已变更，请重新打开建档页面。")
            }
            guard scheduleRoster != nil || !TeachingScheduleSession.requiresOnlineStudentWrites else {
                throw TeachingScheduleStudentSync.failure("请连网并读取排课名单后再创建学生。")
            }
            let snapshot = try await Task.detached(priority: .utility) {
                try TeachingStudentSettingsStore.loadSnapshot()
            }.value
            guard !snapshot.hasCloudConflict else {
                throw TeachingScheduleStudentSync.failure("学生设置存在 iCloud 冲突，请先检查同步状态。")
            }
            stage = "website"
            var confirmedStudentID = studentID
            var confirmedStudentName = trimmedName
            if let scheduleRoster {
                guard let connection = TeachingScheduleSession.load() else {
                    throw TeachingScheduleStudentSync.failure("教师账号已变更，请重新打开建档页面。")
                }
                let fresh = try await connection.roster()
                guard fresh.teacherID == scheduleRoster.teacherID,
                      connection.code == connectionCode, TeachingScheduleSession.load()?.code == connection.code else {
                    throw TeachingScheduleStudentSync.failure("教师账号已变更，请重新打开建档页面。")
                }
                if fresh.students.contains(where: {
                    !$0.recycled && $0.id != allocatedStudentID &&
                    $0.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }) {
                    throw TeachingScheduleStudentSync.failure("排课网已有同名学生。请关闭建档窗口，在「匹配排课学生」中核对并导入已有记录。")
                }
                var fields = [
                    "name": trimmedName, "color": effectiveColor,
                    "payment_timing": schedulePayment
                ]
                if let scheduleManager { fields["academic_manager"] = scheduleManager.uuidString }
                if let scheduleGrade { fields["grade"] = String(scheduleGrade) }
                if !scheduleTeacherPrice.isEmpty { fields["default_price"] = scheduleTeacherPrice }
                let remoteID: UUID
                if let allocatedStudentID {
                    remoteID = allocatedStudentID
                } else {
                    remoteID = try await connection.allocateStudentID()
                    guard TeachingScheduleSession.load()?.code == connection.code else {
                        throw TeachingScheduleStudentSync.failure("排课账号已变更，请重新打开建档页面。")
                    }
                    allocatedStudentID = remoteID
                }
                guard let websiteStudent = try await connection.writeStudent(
                    id: remoteID, method: "PUT", fields: fields,
                    profile: TeachingScheduleProfile(settings: draftSettings)
                ) else {
                    throw TeachingScheduleStudentSync.failure("排课网站未确认学生 UUID。")
                }
                confirmedStudentID = websiteStudent.uuid
                confirmedStudentName = websiteStudent.name
                onlineConfirmed = true
            }
            let draft = draftSettings
            let defaults = defaultSettings
            let provision = featureFlags.enableStudentProvisioning
            var student = TeachingStudentItem(
                id: confirmedStudentID,
                name: confirmedStudentName,
                iconName: iconName,
                scheduleColorHex: effectiveColor,
                scheduleStudentID: onlineConfirmed ? confirmedStudentID : nil,
                scheduleTeacherID: scheduleRoster?.teacherID,
                scheduleProfile: onlineConfirmed ? TeachingScheduleProfile(settings: draft) : nil
            )
            let initialStudent = student
            stage = "folders"
            let (profile, warning) = await Task.detached(priority: .utility) {
                var profile = draft
                var warning: String?
                do {
                    if let basePath = draft.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !basePath.isEmpty {
                        profile.syncBaseFolderPath = try TeachingStudentSyncFolderFactory.createStudentSyncFolder(
                            baseFolderPath: basePath, studentName: initialStudent.name, reuseExisting: true
                        ).path
                    }
                } catch {
                    profile.syncBaseFolderPath = nil
                    let failure = error as NSError
                    TeachingDebugLogStore.append("create optional=sync-folder domain=\(failure.domain) code=\(failure.code)",
                                                 category: "Student.Write", force: true)
                    warning = "同步文件夹待补齐：\(error.localizedDescription)"
                }
                if provision {
                    do {
                        try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                            for: initialStudent, defaultSettings: defaults, profileOverride: profile
                        )
                    } catch {
                        let failure = error as NSError
                        TeachingDebugLogStore.append("create optional=archive domain=\(failure.domain) code=\(failure.code)",
                                                     category: "Student.Write", force: true)
                        let archiveWarning = "档案待补齐：\(error.localizedDescription)"
                        warning = warning.map { $0 + "；" + archiveWarning } ?? archiveWarning
                    }
                }
                return (profile, warning)
            }.value
            if warning != nil, onlineConfirmed { student.scheduleArchivePending = true }
            stage = "local-save"
            try await onConfirm(student, profile, warning.map { "学生已创建。\($0)" })
            dismiss()
        } catch {
            let failure = error as NSError
            TeachingDebugLogStore.append("create stage=\(stage) onlineConfirmed=\(onlineConfirmed) domain=\(failure.domain) code=\(failure.code)",
                                         category: "Student.Write", force: true)
            statusMessage = onlineConfirmed
                ? "排课网已创建，本机保存失败：\(error.localizedDescription)"
                : "建档失败：\(error.localizedDescription)"
        }
    }
}

nonisolated enum TeachingStudentSyncFolderFactory {
    static func ensureStudentSyncFolder(
        studentName: String,
        linkedPath: String?,
        defaultBasePath: String?
    ) throws -> String? {
        if let path = linkedPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            try TeachingStudentSyncFolderService.ensureStructure(syncRootPath: path, studentName: studentName)
            return path
        }
        guard let basePath = defaultBasePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !basePath.isEmpty else { return nil }
        return try createStudentSyncFolder(
            baseFolderPath: basePath, studentName: studentName, reuseExisting: true
        ).path
    }

    static func createStudentSyncFolder(baseFolderPath: String, studentName: String, reuseExisting: Bool = false) throws -> URL {
        try TeachingSecurityScopedAccess.withWritableAccess(toPath: baseFolderPath) { writableBaseURL in
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: writableBaseURL, withIntermediateDirectories: true)

            let children = try fileManager.contentsOfDirectory(
                at: writableBaseURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            if reuseExisting {
                let matches = children.filter { url in
                    let name = url.lastPathComponent
                    guard let dash = name.firstIndex(of: "-"),
                          name.distance(from: name.startIndex, to: dash) >= 5,
                          Int(name[..<dash]) != nil else { return false }
                    return name[name.index(after: dash)...] == studentName &&
                        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                }
                guard matches.count <= 1 else {
                    throw TeachingScheduleStudentSync.failure("找到多个同名同步文件夹，请在学生设置中选择正确的文件夹。")
                }
                if let existing = matches.first {
                    try TeachingStudentSyncFolderService.ensureStructure(
                        syncRootPath: existing.path, studentName: studentName, fileManager: fileManager
                    )
                    return existing
                }
            }
            let maxPrefix = children.compactMap { url -> Int? in
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
                let name = url.lastPathComponent
                guard name.count >= 5 else { return nil }
                let prefix = String(name.prefix(5))
                return Int(prefix)
            }.max() ?? 0

            var next = maxPrefix + 1
            var studentFolderURL: URL
            while true {
                let folderName = String(format: "%05d-%@", next, studentName)
                let candidate = writableBaseURL.appendingPathComponent(folderName, isDirectory: true)
                if !fileManager.fileExists(atPath: candidate.path) {
                    studentFolderURL = candidate
                    break
                }
                next += 1
            }

            try fileManager.createDirectory(at: studentFolderURL, withIntermediateDirectories: true)
            try TeachingStudentSyncFolderService.ensureStructure(
                syncRootPath: studentFolderURL.path,
                studentName: studentName,
                fileManager: fileManager
            )
            return studentFolderURL
        }
    }
}
