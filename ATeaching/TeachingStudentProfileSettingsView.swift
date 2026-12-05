import SwiftUI
import UniformTypeIdentifiers

// MARK: - 学生覆盖设置面板 - v2 - 与系统设置页统一为模板与目录选择交互
struct TeachingStudentProfileSettingsView: View {
    let student: TeachingStudentItem
    var onStudentRenamed: ((UUID, String) -> Void)? = nil

    @State private var currentStudent: TeachingStudentItem?
    @State private var name = ""
    @State private var icon = "person.fill"
    @State private var chosenColor: String?
    @State private var usedLocalColors: Set<String> = []
    @State private var roster: TeachingScheduleRoster?
    @State private var loadingLinkedFields = false
    @State private var linkedFieldsError: String?
    @State private var remote: TeachingScheduleRoster.Student?
    @State private var managerID: UUID?
    @State private var grade: Int?
    @State private var defaultPrice = ""
    @State private var payment = "postpaid"

    @State private var settings = TeachingStudentProfileSettings()
    @State private var statusMessage = ""
    @State private var didLoad = false
    @State private var saving = false
    @State private var selectionData = TeachingSelectionData.empty
    @State private var selectionDataReady = false
    @State private var showSyncFolderPicker = false

    var body: some View {
        Form {
            Section("学生") {
                TextField("学生姓名", text: $name)
                TeachingStudentAvatarPicker(selection: $icon, color: avatarColor)
            }

            Section("学生颜色") {
                colorControls
                    .disabled(student.scheduleStudentID != nil && remote == nil)
            }

            TeachingStudentMappingSectionsView(
                settings: $settings,
                selectionData: selectionData,
                showSyncFolderPicker: $showSyncFolderPicker,
                titles: TeachingStudentMappingSectionTitles(
                    studentInfo: "学生信息",
                    classInfo: "上课信息",
                    lessonPlanAndSync: "教案、教辅、文件夹",
                    studentNameField: "姓名栏",
                    syncPathLineLimit: 1...3
                )
            )

            if let roster {
                Section("排课设置") {
                    Picker("学管", selection: $managerID) {
                        Text("未分配学管").tag(UUID?.none).disabled(true)
                        ForEach(roster.managers) { manager in
                            Text(manager.displayName).tag(Optional(manager.id))
                        }
                    }
                    if let institution = roster.managers.first(where: { $0.id == managerID })?.institutionName ?? remote?.institutionName {
                        LabeledContent("机构", value: institution)
                    }
                    Picker("年级", selection: $grade) {
                        Text("未指定").tag(Int?.none)
                        ForEach(1...12, id: \.self) { value in
                            Text("\(value) 年级").tag(Optional(value))
                        }
                    }
                    TextField("课费（每小时）", text: $defaultPrice)
                    if let guardian = remote?.linkedOnlineUsername, !guardian.isEmpty {
                        LabeledContent("家长账号", value: guardian)
                    }
                    if let account = remote?.linkedStudentUsername, !account.isEmpty {
                        LabeledContent("学生账号", value: account)
                    }
                    Picker("付款方式", selection: $payment) {
                        Text("现付").tag("prepaid")
                        Text("后付").tag("postpaid")
                    }
                }
            }

            if loadingLinkedFields {
                ProgressView("正在读取排课设置")
            } else if let linkedFieldsError {
                Section("排课设置") {
                    Text(linkedFieldsError).foregroundStyle(.secondary)
                    Button("重新读取排课") { Task { await loadLinkedFields() } }
                        .appGlassButtonStyle()
                }
            }

            TeachingStatusMessageSection(message: statusMessage)

            Section {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { settingsActions }
                    VStack(alignment: .leading, spacing: 8) { settingsActions }
                }
                .disabled(saving || !didLoad || loadingLinkedFields)
            }
        }
        .formStyle(.grouped)
        .font(.system(size: 14))
        .scrollContentBackground(.hidden)
        .navigationTitle("学生设置")
        .task {
            guard !didLoad else { return }
            await load()
            didLoad = true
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
                    settings.syncBaseFolderPath = canonicalURL.path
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
        .onChange(of: settings.studentInfoTemplateID) { _, _ in
            guard selectionDataReady else { return }
            TeachingStudentSelectionSupport.sanitizeSelections(&settings, using: selectionData)
        }
        .onChange(of: settings.classInfoTemplateID) { _, _ in
            guard selectionDataReady else { return }
            TeachingStudentSelectionSupport.sanitizeSelections(&settings, using: selectionData)
            }
    }

    @ViewBuilder
    private var settingsActions: some View {
        Button("保存") { Task { await save() } }
            .appGlassButtonStyle(.prominent)
        Button("恢复默认") { Task { await resetOverride() } }.appGlassButtonStyle()
        Button("重跑建档") { Task { await save(provision: true) } }.appGlassButtonStyle()
    }

    private var activeColorHex: String? {
        chosenColor ?? remote?.color ?? currentStudent?.scheduleColorHex ?? student.scheduleColorHex
    }

    private var avatarColor: Color {
        activeColorHex.flatMap(TeachingScheduleStudentColors.color) ?? (currentStudent ?? student).displayColor
    }

    private var colorControls: some View {
        let activeHex = activeColorHex
        let preview = avatarColor
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle().fill(preview).frame(width: 19, height: 19)
                Text("当前选择")
                Spacer(minLength: 8)
                Button("自动选色", systemImage: "wand.and.stars") {
                    let linkedColors = roster?.students.filter { !$0.recycled && $0.id != student.scheduleStudentID }.map(\.color)
                    chosenColor = TeachingScheduleStudentColors.next(used: Set(linkedColors ?? Array(usedLocalColors)))
                }
                .buttonStyle(.borderless)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 28), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(TeachingScheduleStudentColors.presets, id: \.self) { hex in
                    let selected = activeHex?.uppercased() == hex
                    Button {
                        chosenColor = hex
                    } label: {
                        ZStack {
                            Circle().fill(TeachingScheduleStudentColors.color(hex) ?? .clear)
                            if selected {
                                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                            }
                        }
                        .frame(width: 25, height: 25)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hex)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            ColorPicker("自定义颜色", selection: Binding(
                get: { preview },
                set: { chosenColor = statisticsHex(from: $0).uppercased() }
            ), supportsOpacity: false)
        }
    }

    private func load() async {
        name = student.name
        icon = student.iconName
        currentStudent = student
        do {
            usedLocalColors = Set(try TeachingStudentSettingsStore.loadStudents().filter { $0.id != student.id }.compactMap(\.scheduleColorHex))
            if let loaded = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id) {
                settings = loaded
            } else {
                settings = TeachingStudentProfileSettings()
            }
            if reloadSelectionSources() {
                TeachingStudentSelectionSupport.sanitizeSelections(&settings, using: selectionData)
            }
        } catch {
            statusMessage = "加载失败：\(error.localizedDescription)"
        }
        await loadLinkedFields()
    }

    private func loadLinkedFields() async {
        guard let teacher = student.scheduleTeacherID, let id = student.scheduleStudentID,
              let connection = TeachingScheduleSession.load() else { return }
        loadingLinkedFields = true
        linkedFieldsError = nil
        defer { loadingLinkedFields = false }
        do {
            let roster = try await connection.roster()
            guard TeachingScheduleSession.load()?.code == connection.code,
                  roster.teacherID == teacher,
                  let remote = roster.students.first(where: { $0.id == id && !$0.recycled }) else {
                throw TeachingScheduleStudentSync.failure("排课账号或学生已变更，请刷新学生列表。")
            }
            self.roster = roster
            self.remote = remote
            managerID = remote.managerID
            grade = remote.grade
            defaultPrice = remote.defaultPrice ?? ""
            payment = remote.paymentTiming ?? "postpaid"
        } catch {
            guard !Task.isCancelled else { return }
            linkedFieldsError = error.localizedDescription
        }
    }

    private func verifyWebsiteWrite(for student: TeachingStudentItem) async throws {
        guard student.scheduleStudentID != nil else { return }
        guard let teacher = student.scheduleTeacherID, let id = student.scheduleStudentID else {
            throw TeachingScheduleStudentSync.failure("请先确认这位学生的排课关联，再修改学生。")
        }
        guard let connection = TeachingScheduleSession.load() else {
            throw TeachingScheduleStudentSync.failure("请先登录这位学生对应的排课教师账号。")
        }
        let current = try await connection.roster()
        guard TeachingScheduleSession.load()?.code == connection.code, current.teacherID == teacher,
              current.students.contains(where: { $0.id == id && !$0.recycled }) else {
            throw TeachingScheduleStudentSync.failure("排课学生已变更，请刷新名单后重试。")
        }
    }

    private func save(provision: Bool = false) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            guard var current = currentStudent else { return }
            try await verifyWebsiteWrite(for: current)
            let newName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !newName.isEmpty else { throw TeachingScheduleStudentSync.failure("请输入学生姓名。") }
            if newName != current.name {
                let syncPathBeforeSave = try TeachingStudentSettingsStore.loadStudentProfile(studentID: current.id)?.syncBaseFolderPath
                try await TeachingStudentRenameService.renameFromTeaching(current, to: newName)
                current.name = newName
                currentStudent = current
                onStudentRenamed?(current.id, newName)
                NotificationCenter.default.post(name: .teachingStudentsDidChange, object: current.id)
                settings = try TeachingStudentSettingsStore.loadStudentProfile(studentID: current.id).map { saved in
                    var draft = settings
                    if draft.syncBaseFolderPath == syncPathBeforeSave { draft.syncBaseFolderPath = saved.syncBaseFolderPath }
                    return draft
                } ?? settings
            }
            if let remote, let roster {
                guard let connection = TeachingScheduleSession.load() else {
                    throw TeachingScheduleStudentSync.failure("排课账号已变更，请重新打开学生设置。")
                }
                var fields: [String: String] = [:]
                var cleared: [String] = []
                if let chosenColor, chosenColor != remote.color { fields["color"] = chosenColor }
                if payment != remote.paymentTiming { fields["payment_timing"] = payment }
                if grade != remote.grade {
                    if let grade { fields["grade"] = String(grade) } else { cleared.append("grade") }
                }
                if managerID != remote.managerID {
                    guard let manager = roster.managers.first(where: { $0.id == managerID }),
                          let institution = manager.institution else {
                        throw TeachingScheduleStudentSync.failure("请选择所属机构有效的学管。")
                    }
                    fields["academic_manager"] = manager.id.uuidString
                    fields["institution"] = institution.uuidString
                }
                let price = defaultPrice.trimmingCharacters(in: .whitespacesAndNewlines)
                if price != (remote.defaultPrice ?? "") {
                    if price.isEmpty { cleared.append("default_price") }
                    else { fields["default_price"] = price }
                }
                if !fields.isEmpty || !cleared.isEmpty {
                    try await connection.writeStudent(id: remote.id, method: "PATCH", fields: fields, clearedFields: cleared)
                    if let refreshed = try? await connection.roster() {
                        self.remote = refreshed.students.first(where: { $0.id == remote.id }) ?? remote
                    }
                }
            }
            var draft = settings
            if provision {
                let defaults = try TeachingStudentSettingsStore.loadStudentSystemSettings()
                draft.syncBaseFolderPath = try TeachingStudentSyncFolderFactory.ensureStudentSyncFolder(
                    studentName: current.name, linkedPath: draft.syncBaseFolderPath,
                    defaultBasePath: defaults.syncBaseFolderPath
                )
                try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                    for: current, defaultSettings: defaults, profileOverride: draft.normalized()
                )
            }
            try await TeachingScheduleStudentSync.saveProfile(draft, for: current, icon: icon, color: chosenColor)
            settings = draft
            if let chosenColor {
                current.scheduleColorHex = chosenColor
                currentStudent = current
                if remote == nil || remote?.color == chosenColor {
                    self.chosenColor = nil
                }
            }
            if !provision, let path = draft.syncBaseFolderPath, !path.isEmpty {
                let currentName = current.name
                do {
                    try await Task.detached(priority: .utility) {
                        try TeachingStudentSyncFolderService.ensureStructure(syncRootPath: path, studentName: currentName)
                    }.value
                } catch {
                    statusMessage = "学生设置已保存，文件夹待补齐：\(error.localizedDescription)"
                    return
                }
            }
            if provision {
                statusMessage = draft.syncBaseFolderPath == nil
                    ? "档案已补齐。请在学生默认设置中选择同步总目录，再点重跑建档以创建同步文件夹。"
                    : "已补齐档案和同步文件夹，并保存绑定。"
            } else {
                statusMessage = "已保存。"
            }
        } catch {
            let failure = error as NSError
            TeachingDebugLogStore.append("edit domain=\(failure.domain) code=\(failure.code)",
                                         category: "Student.Write", force: true)
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func resetOverride() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let student = currentStudent ?? student
            try await verifyWebsiteWrite(for: student)
            if student.scheduleStudentID != nil {
                try await TeachingScheduleStudentSync.saveProfile(TeachingStudentProfileSettings(), for: student)
            } else {
                try TeachingStudentSettingsStore.removeStudentProfile(studentID: student.id)
            }
            settings = TeachingStudentProfileSettings()
            if selectionDataReady {
                TeachingStudentSelectionSupport.sanitizeSelections(&settings, using: selectionData)
            }
            statusMessage = "已恢复默认。"
        } catch {
            statusMessage = "恢复默认失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    private func reloadSelectionSources() -> Bool {
        do {
            selectionData = try TeachingStudentSelectionSupport.loadSelectionData()
            selectionDataReady = true
            return true
        } catch {
            selectionDataReady = false
            statusMessage = "选项加载失败：\(error.localizedDescription)"
            return false
        }
    }

}

struct TeachingStudentAvatar: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

struct TeachingStudentAvatarPicker: View {
    @Binding var selection: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("头像")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 8)], spacing: 8) {
                ForEach(TeachingStudentItem.supportedIcons, id: \.self) { symbol in
                    let selected = selection == symbol
                    let label = TeachingStudentItem.displayName(forIcon: symbol)
                    Button { selection = symbol } label: {
                        TeachingStudentAvatar(symbol: symbol, color: color)
                            .frame(width: 44, height: 44)
                            .overlay(alignment: .topTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, color)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(label)
                    .accessibilityLabel(label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}
