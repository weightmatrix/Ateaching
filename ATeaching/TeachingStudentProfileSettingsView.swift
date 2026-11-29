import SwiftUI
import UniformTypeIdentifiers

// MARK: - 学生覆盖设置面板 - v2 - 与系统设置页统一为模板与目录选择交互
struct TeachingStudentProfileSettingsView: View {
    let student: TeachingStudentItem
    var onStudentRenamed: ((UUID, String) -> Void)? = nil

    @State private var currentStudent: TeachingStudentItem?
    @State private var name = ""
    @State private var icon = "person.fill"
    @State private var roster: TeachingScheduleRoster?
    @State private var loadingLinkedFields = false
    @State private var remote: TeachingScheduleRoster.Student?
    @State private var managerID: UUID?
    @State private var grade: Int?
    @State private var defaultPrice = ""
    @State private var chargePrice = ""
    @State private var remainingHours = ""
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
                    Picker("学生图标", selection: $icon) {
                        ForEach(TeachingStudentItem.supportedIcons, id: \.self) { option in
                            Label(TeachingStudentItem.displayName(forIcon: option), systemImage: option).tag(option)
                        }
                    }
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
                            Text("未选择").tag(UUID?.none)
                            ForEach(roster.managers) { manager in
                                Text(manager.name).tag(Optional(manager.id))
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
                        TextField("教师费用（每小时）", text: $defaultPrice)
                        TextField("收费价格（每小时）", text: $chargePrice)
                        TextField("剩余课时", text: $remainingHours)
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

                TeachingStatusMessageSection(message: statusMessage)

                Section {
                    HStack {
                        Button("保存") { Task { await save() } }
                            .appGlassButtonStyle(.prominent)
                        Button("恢复默认") { Task { await resetOverride() } }
                        Button("重跑建档") { Task { await save(provision: true) } }
                    }
                    .disabled(saving || !didLoad || (loadingLinkedFields && remote == nil))
                }
            }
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

    private func load() async {
        name = student.name
        icon = student.iconName
        currentStudent = student
        do {
            if let loaded = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id) {
                settings = loaded
            } else {
                settings = TeachingStudentProfileSettings()
            }
            if reloadSelectionSources() {
                TeachingStudentSelectionSupport.sanitizeSelections(&settings, using: selectionData)
            }
            if let teacher = student.scheduleTeacherID, let id = student.scheduleStudentID,
               let connection = TeachingScheduleConnection.load() {
                loadingLinkedFields = true
                let roster = try await connection.roster()
                guard roster.teacherID == teacher,
                      let remote = roster.students.first(where: { $0.id == id && !$0.recycled }) else {
                    throw TeachingScheduleStudentSync.failure("排课学生已变更，请刷新学生列表。")
                }
                self.roster = roster
                self.remote = remote
                managerID = remote.managerID
                grade = remote.grade
                defaultPrice = remote.defaultPrice ?? ""
                chargePrice = remote.chargePrice ?? ""
                remainingHours = remote.remainingHours ?? ""
                payment = remote.paymentTiming ?? "postpaid"
            }
        } catch {
            statusMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func save(provision: Bool = false) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            guard var current = currentStudent else { return }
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
                guard let connection = TeachingScheduleConnection.load(),
                      try await connection.roster().teacherID == roster.teacherID else {
                    throw TeachingScheduleStudentSync.failure("排课账号已变更，请重新打开学生设置。")
                }
                var fields: [String: String] = [:]
                var cleared: [String] = []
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
                for (field, text, original) in [
                    ("default_price", defaultPrice, remote.defaultPrice),
                    ("charge_price", chargePrice, remote.chargePrice),
                    ("remaining_hours", remainingHours, remote.remainingHours)
                ] {
                    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard value != (original ?? "") else { continue }
                    if value.isEmpty { cleared.append(field) } else { fields[field] = value }
                }
                if !fields.isEmpty || !cleared.isEmpty {
                    try await connection.writeStudent(id: remote.id, method: "PATCH", fields: fields, clearedFields: cleared)
                    if let refreshed = try? await connection.roster() {
                        self.remote = refreshed.students.first(where: { $0.id == remote.id }) ?? remote
                    }
                }
            }
            try await TeachingScheduleStudentSync.saveProfile(settings, for: current, icon: icon)
            if provision {
                try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                    for: current, defaultSettings: TeachingStudentSettingsStore.loadStudentSystemSettings(),
                    profileOverride: settings.normalized()
                )
            }
            if let path = settings.syncBaseFolderPath, !path.isEmpty {
                try TeachingStudentSyncFolderService.ensureStructure(syncRootPath: path, studentName: current.name)
            }
            statusMessage = provision ? "已完成建档。" : "已保存。"
        } catch {
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func resetOverride() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let student = currentStudent ?? student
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
