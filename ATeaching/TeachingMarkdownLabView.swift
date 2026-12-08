import SwiftUI

struct TeachingMarkdownLabClassroom {
    var student: Int?
    var notebook: URL?
}

struct TeachingMarkdownLabView: View {
    @Binding var classroom: TeachingMarkdownLabClassroom
    @State private var showingLessonPlan = false
    @State private var lessonPlan: URL?
    @State private var errorMessage: String?
    @State private var lessonSelection: LessonSelection?
    @State private var notebookEdit: MarkdownEditorView.SourceEdit?
    @State private var planEdit: MarkdownEditorView.SourceEdit?
    @State private var pendingUpdate: UpdatePresentation?
    @State private var classInfoSheetURL: URL?
    @State private var lastInsertBackup: (notebook: URL, previousSource: String)?
    @State private var updateStatus: String?
    @State private var isLoadingLessonPackages = false
    @State private var isFinishing = false
    @State private var exportedPDF: URL?

    private struct LessonSelection: Identifiable {
        let id = UUID()
        let plan: URL
        let notebook: URL
        let document: TeachingMarkdownLabDocument
        let sourcePath: String
        let completed: Set<UUID>
    }
    private struct UpdatePresentation: Identifiable {
        let id = UUID()
        let update: TeachingMarkdownLabDocument.Update
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("名单", systemImage: "person.2") { showingLessonPlan = false }
                    .tint(showingLessonPlan ? .secondary : .accentColor)
                Button("教案", systemImage: "book.closed", action: openLessonPlan)
                    .tint(showingLessonPlan ? .accentColor : .secondary)
                Spacer()
                if showingLessonPlan, let lessonPlan {
                    Button("更新", systemImage: "arrow.clockwise") { registerPlanDrafts(lessonPlan) }
                }
                if let notebook = classroom.notebook, !showingLessonPlan {
                    Button(isFinishing ? "正在导出…" : "下课", systemImage: "stop.fill") { finishClass(notebook) }
                        .disabled(isFinishing)
                }
            }
            .disabled(isFinishing)
            .padding(.horizontal)
            .padding(.top, 8)

            if showingLessonPlan, let lessonPlan {
                editor(for: lessonPlan)
            } else if let student = classroom.student {
                studentClassroom(student)
            } else {
                List(1...4, id: \.self) { student in
                    Button {
                        classroom.student = student
                        exportedPDF = nil
                    } label: {
                        Label("学生\(student)", systemImage: "person.crop.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .scrollContentBackground(.hidden)
            }
            if let updateStatus {
                Text(updateStatus).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .preference(key: MainWindowSubpages.self, value: [pageTitle])
        .sheet(item: $lessonSelection) { selection in
            TeachingMarkdownLabLessonPicker(
                rows: selection.document.checklistRows(sourcePath: selection.sourcePath, completedIDs: selection.completed),
                canUndoLastInsert: lastInsertBackup?.notebook == selection.notebook,
                onInsert: { ids in
                    lessonSelection = nil
                    requestInsertion(ids, selection: selection)
                },
                onRemoveCompleted: { id in
                    lessonSelection = nil
                    requestRemoval(id, selection: selection)
                },
                onUndoLastInsert: {
                    lessonSelection = nil
                    undoLastInsertion()
                }
            )
        }
        .sheet(item: $pendingUpdate) { presentation in
            TeachingMarkdownLabUpdatePicker(items: presentation.update.items) { selected in
                pendingUpdate = nil
                applyUpdate(presentation.update, selected: selected)
            }
        }
        .sheet(isPresented: Binding(
            get: { classInfoSheetURL != nil },
            set: { if !$0 { classInfoSheetURL = nil } }
        )) {
            if let url = classInfoSheetURL {
                VStack(spacing: 0) {
                    HStack {
                        Text(url.deletingPathExtension().lastPathComponent)
                            .font(.headline)
                        Spacer()
                        Button("完成") { classInfoSheetURL = nil }
                    }
                    .padding()
                    Divider()
                    MarkdownEditorView(fileURL: url, isEmbedded: true)
                        .id(url)
                }
                .frame(minWidth: 520, minHeight: 420)
            }
        }
        .alert("试验课堂操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var pageTitle: String {
        if showingLessonPlan { return "教案" }
        if let student = classroom.student { return "学生\(student)" }
        return "名单"
    }

    private func studentClassroom(_ student: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if classroom.notebook == nil {
                    Button("返回名单", systemImage: "chevron.left") { classroom.student = nil }
                }
                Text("学生\(student) · \(classroom.notebook == nil ? "上课" : "随堂笔记")")
                    .font(.headline)
                Spacer()
                if let notebook = classroom.notebook {
                    Button("随堂", systemImage: "list.bullet.rectangle") {
                        Task { await chooseLessonPackages(for: notebook) }
                    }
                    .disabled(isLoadingLessonPackages)
                    Button("更新", systemImage: "arrow.clockwise") { previewUpdate(notebook) }
                    Button("上课信息", systemImage: "doc.text") { openTodayClassInfo(for: student) }
                    if lastInsertBackup?.notebook == notebook {
                        Button("撤销插入", systemImage: "arrow.uturn.backward") { undoLastInsertion() }
                    }
                    Button("退出", systemImage: "rectangle.portrait.and.arrow.right") {
                        exitClass(notebook, student: student)
                    }
                }
            }
            .padding(.horizontal)

            if let notebook = classroom.notebook {
                MarkdownEditorView(
                    fileURL: notebook,
                    isEmbedded: true,
                    sourceEdit: notebookEdit,
                    isLessonLab: true,
                    deletesLessonPackageOnHeadingRemoval: true
                )
                .id(notebook)
            } else {
                Button("开课", systemImage: "play.fill") { startClass(for: student) }
                    .padding(.horizontal)
                if let exportedPDF {
                    ShareLink(item: exportedPDF) {
                        Label("分享随堂笔记 PDF", systemImage: "square.and.arrow.up")
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private func editor(for url: URL) -> some View {
        MarkdownEditorView(fileURL: url, isEmbedded: true, sourceEdit: planEdit, isLessonLab: true)
            .id(url)
    }

    private func openLessonPlan() {
        do {
            lessonPlan = try TeachingMarkdownLabStorage.lessonPlan()
            showingLessonPlan = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startClass(for student: Int) {
        do {
            notebookEdit = nil
            exportedPDF = nil
            let result = try TeachingMarkdownLabStorage.prepareForTeaching(for: student)
            classroom.notebook = result.notebook
            var parts = ["完成清单 \(result.completedCount) 项"]
            if result.updatedCount > 0 { parts.append("同步 \(result.updatedCount) 题") }
            if result.removedCount > 0 { parts.append("清理已删母本 \(result.removedCount) 题") }
            if result.classInfoCreated { parts.append("已建当日上课信息") }
            updateStatus = "开课就绪：" + parts.joined(separator: "，") + "。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func chooseLessonPackages(for notebook: URL) async {
        guard !isLoadingLessonPackages else { return }
        isLoadingLessonPackages = true
        defer { isLoadingLessonPackages = false }
        do {
            let plan = try TeachingMarkdownLabStorage.lessonPlan()
            let sourcePath = "教案/\(plan.lastPathComponent)"
            let (document, completed) = try await Task.detached(priority: .userInitiated) {
                let data = try TeachingCloudFileAccess.read(plan)
                guard let source = String(data: data, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                let document = try TeachingMarkdownLabDocument(source: source)
                let saved = try TeachingMarkdownLabDocument(source: String(contentsOf: notebook, encoding: .utf8))
                let completed = Set(saved.packages.compactMap { $0.source?.path == sourcePath ? $0.source?.id : nil })
                return (document, completed)
            }.value
            guard classroom.notebook == notebook, !showingLessonPlan else { return }
            lessonSelection = LessonSelection(
                plan: plan,
                notebook: notebook,
                document: document,
                sourcePath: sourcePath,
                completed: completed
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func registerPlanDrafts(_ plan: URL) {
        planEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { errorMessage = $0.localizedDescription }, afterSave: { _ in
            let before = try TeachingMarkdownLabStorage.readDocument(plan)
            let after = try before.assigningMissingIDs()
            if after != before.source {
                try TeachingMarkdownLabStorage.writeAssignedIDs(Data(after.utf8), replacing: Data(before.source.utf8), in: plan)
            }
            let registered = try TeachingMarkdownLabDocument(source: after)
            try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: registered, planURL: plan)
            updateStatus = "已入库 \(registered.packages.compactMap(\.id).count - before.packages.compactMap(\.id).count) 题。"
        }, reloadAfterSave: true)
    }

    private func previewUpdate(_ notebook: URL) {
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { errorMessage = $0.localizedDescription }, afterSave: { _ in
            let plan = try TeachingMarkdownLabStorage.lessonPlan()
            let update = try TeachingMarkdownLabDocument.Update(
                notebook: TeachingMarkdownLabStorage.readDocument(notebook),
                plan: TeachingMarkdownLabStorage.readDocument(plan), notebookURL: notebook, planURL: plan
            )
            pendingUpdate = UpdatePresentation(update: update)
        })
    }

    private func applyUpdate(_ update: TeachingMarkdownLabDocument.Update, selected: Set<Int>) {
        let student = classroom.student
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { errorMessage = $0.localizedDescription }, afterSave: { _ in
            let result = try update.applying(newItems: selected)
            try TeachingMarkdownLabStorage.commitUpdate(update, notebook: result.notebook, plan: result.plan)
            let updatedPlan = try TeachingMarkdownLabDocument(source: result.plan)
            try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedPlan, planURL: update.planURL)
            if let student {
                try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
            }
            updateStatus = "已回写 \(result.updated) 题，新入库 \(result.inserted) 题。"
        }, reloadAfterSave: true)
    }

    private func openTodayClassInfo(for student: Int) {
        do {
            classInfoSheetURL = try TeachingMarkdownLabStorage.ensureTodayClassInfo(for: student)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func exitClass(_ notebook: URL, student: Int) {
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
            lastInsertBackup = nil
            classroom.notebook = nil
            notebookEdit = nil
            updateStatus = "已保存随堂笔记并退出上课。"
        })
    }

    private func finishClass(_ notebook: URL) {
        let student = classroom.student
        isFinishing = true
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { error in
            isFinishing = false
            errorMessage = error.localizedDescription
        }, afterSave: { text in
            var style = MarkdownEditorSettingsCenter.shared.lessonDocumentStyle
            style.showsLessonHeadingBands = true
            let exportResult = try TeachingMarkdownLabStorage.exportLessonOutputs(
                source: text,
                notebookURL: notebook,
                style: style
            )
            if let student {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
            }
            exportedPDF = exportResult.pdfURL
            lastInsertBackup = nil
            classroom.notebook = nil
            isFinishing = false
            notebookEdit = nil
            updateStatus = "下课已导出整份 PDF、HTML 及 \(exportResult.splitCount) 份按天切分。"
        })
    }

    private func requestInsertion(_ ids: [UUID], selection: LessonSelection) {
        let alertMessage = $errorMessage
        let student = classroom.student
        let titlesByID = Dictionary(
            uniqueKeysWithValues: selection.document.packages.compactMap { pkg -> (UUID, String)? in
                guard let id = pkg.id else { return nil }
                return (id, pkg.title)
            }
        )
        let insertedTitles = ids.compactMap { titlesByID[$0] }
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { source in
            let diskData = try TeachingCloudFileAccess.read(selection.plan)
            guard diskData == Data(selection.document.source.utf8) else {
                throw TeachingCloudFileAccess.AccessError.changed(selection.plan.lastPathComponent)
            }
            lastInsertBackup = (selection.notebook, source)
            return try TeachingMarkdownLabDocument(source: source)
                .inserting(packageIDs: ids, from: selection.document, sourcePath: selection.sourcePath) {
                    TeachingMarkdownLabDocument.rebasingInlineLinks(
                        in: $0, from: selection.plan, to: selection.notebook
                    )
                }
        }, onError: { error in
            alertMessage.wrappedValue = error.localizedDescription
        }, afterSave: { _ in
            if let student {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
                try? TeachingMarkdownLabStorage.appendTitlesToTodayClassInfo(insertedTitles, for: student)
            }
            updateStatus = "已插入 \(ids.count) 题并同步完成清单与上课信息。"
        })
    }

    private func requestRemoval(_ sourceID: UUID, selection: LessonSelection) {
        let student = classroom.student
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { source in
            let doc = try TeachingMarkdownLabDocument(source: source)
            let output = NSMutableString(string: source)
            var removed = false
            for pkg in doc.packages.reversed() where pkg.source?.path == selection.sourcePath && pkg.source?.id == sourceID {
                output.deleteCharacters(in: pkg.range)
                removed = true
            }
            return removed ? (output as String) : source
        }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            if let student {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
            }
            updateStatus = "已从随堂笔记移除该题并恢复为未完成。"
        })
    }

    private func undoLastInsertion() {
        guard let backup = lastInsertBackup else { return }
        let student = classroom.student
        let restored = backup.previousSource
        lastInsertBackup = nil
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { _ in
            restored
        }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            if let student {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
            }
            updateStatus = "已撤销上次插入并同步完成清单。"
        })
    }
}

private struct TeachingMarkdownLabUpdatePicker: View {
    let items: [TeachingMarkdownLabDocument.Update.Item]
    let onApply: (Set<Int>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("更新教案").font(.headline)
            if items.isEmpty {
                ContentUnavailableView("没有待回写或入库的题", systemImage: "checkmark.circle")
            } else {
                List {
                    Section("回写到原题") {
                        ForEach(items.filter { !$0.isNew }) { Text($0.title) }
                    }
                    Section("新增到当前教案末尾") {
                        ForEach(items.filter(\.isNew)) { item in
                            Toggle(item.title, isOn: Binding(
                                get: { selected.contains(item.id) },
                                set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                            ))
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button("执行更新") { onApply(selected) }
                    .disabled(selected.isEmpty && !items.contains { !$0.isNew })
            }
        }
        .onAppear { selected = Set(items.filter(\.isNew).map(\.id)) }
        .padding()
        .frame(minWidth: 350, minHeight: 300)
    }
}

private struct TeachingMarkdownLabLessonPicker: View {
    let rows: [ChecklistTemplateRow]
    let canUndoLastInsert: Bool
    let onInsert: ([UUID]) -> Void
    let onRemoveCompleted: (UUID) -> Void
    let onUndoLastInsert: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [UUID] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("教案完成清单").font(.headline)
                Spacer()
                if canUndoLastInsert {
                    Button("撤销上次插入", systemImage: "arrow.uturn.backward") {
                        onUndoLastInsert()
                    }
                    .controlSize(.small)
                }
            }
            if !rows.contains(where: { $0.level == 3 }) {
                ContentUnavailableView("教案还没有已入库的题", systemImage: "book.closed")
            } else {
                List(rows) { row in
                    if row.level == 1 {
                        Text(row.task)
                            .font(.headline)
                            .padding(.top, 4)
                    } else if row.level == 2 {
                        Text(row.task)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 10)
                    } else if let uuid = UUID(uuidString: row.sourceID) {
                        let isDone = row.status == 1
                        HStack {
                            Button {
                                guard !isDone else { return }
                                if let index = selected.firstIndex(of: uuid) {
                                    selected.remove(at: index)
                                } else {
                                    selected.append(uuid)
                                }
                            } label: {
                                Label(
                                    isDone ? "\(row.task) · 已插入" : row.task,
                                    systemImage: isDone || selected.contains(uuid) ? "checkmark.circle.fill" : "circle"
                                )
                                .foregroundStyle(isDone ? .secondary : .primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isDone)

                            if isDone {
                                Button("移除", role: .destructive) {
                                    onRemoveCompleted(uuid)
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                            }
                        }
                        .padding(.leading, 20)
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button("插入 \(selected.count) 题") { onInsert(selected) }
                    .disabled(selected.isEmpty)
            }
        }
        .padding()
        .frame(minWidth: 420, minHeight: 360)
    }
}

enum TeachingMarkdownLabStorage {
    static func readDocument(_ url: URL) throws -> TeachingMarkdownLabDocument {
        try TeachingMarkdownLabDocument(source: String(contentsOf: url, encoding: .utf8))
    }

    static func commitUpdate(_ update: TeachingMarkdownLabDocument.Update, notebook: String, plan: String) throws {
        let oldPlan = Data(update.plan.source.utf8)
        let oldNotebook = Data(update.notebook.source.utf8)
        let newPlan = Data(plan.utf8)
        let newNotebook = Data(notebook.utf8)
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(
            writingItemAt: update.planURL, options: .forReplacing,
            writingItemAt: update.notebookURL, options: .forReplacing, error: &coordinationError
        ) { planURL, notebookURL in
            result = Result {
                guard try Data(contentsOf: planURL) == oldPlan else {
                    throw TeachingCloudFileAccess.AccessError.changed(planURL.lastPathComponent)
                }
                guard try Data(contentsOf: notebookURL) == oldNotebook else {
                    throw TeachingCloudFileAccess.AccessError.changed(notebookURL.lastPathComponent)
                }
                if newPlan != oldPlan { try newPlan.write(to: planURL, options: .atomic) }
                do {
                    if newNotebook != oldNotebook { try newNotebook.write(to: notebookURL, options: .atomic) }
                } catch {
                    if newPlan != oldPlan { try oldPlan.write(to: planURL, options: .atomic) }
                    throw error
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TeachingCloudFileAccess.AccessError.coordination }
        try result.get()
    }

    nonisolated static func writeAssignedIDs(_ data: Data, replacing baseline: Data, in url: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                guard try Data(contentsOf: target) == baseline else {
                    throw TeachingCloudFileAccess.AccessError.changed(url.lastPathComponent)
                }
                try data.write(to: target, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TeachingCloudFileAccess.AccessError.coordination }
        try result.get()
    }

    static func lessonPlan() throws -> URL {
        let url = try directory("教案").appendingPathComponent("测试教案.md")
        if !FileManager.default.fileExists(atPath: url.path) {
            let sample = """
            # 测试教案

            ## 第一课

            ### 例题

            求方程 $2x + 1 = 7$ 的解。

            | 项目 | 内容 |
            | --- | --- |
            | 知识点 | 一元一次方程 |

            """
            do {
                let registeredSample = try TeachingMarkdownLabDocument(source: sample).assigningMissingIDs()
                try Data(registeredSample.utf8).write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // Another window has already created the sample.
            }
        }
        return url
    }

    static func notebook(for student: Int) throws -> URL {
        let folder = try directory("随堂笔记/学生\(student)")
        let url = folder.appendingPathComponent("随堂笔记·学生\(student).md")
        let legacy = folder.appendingPathComponent("随堂笔记.md")
        if !FileManager.default.fileExists(atPath: url.path) {
            if FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.moveItem(at: legacy, to: url)
            }
            if !FileManager.default.fileExists(atPath: url.path) {
                do {
                    try Data("# 学生\(student) 随堂笔记\n\n".utf8).write(to: url, options: .withoutOverwriting)
                } catch CocoaError.fileWriteFileExists {
                    // Another window has already created the notebook.
                }
            }
        }
        return url
    }

    static func lessonPlanChecklistTemplateURL(for planURL: URL) -> URL {
        let baseName = planURL.deletingPathExtension().lastPathComponent
        return planURL.deletingLastPathComponent()
            .appendingPathComponent("\(baseName)·完成清单模板.csv")
    }

    @discardableResult
    static func syncLessonPlanChecklistTemplate(
        document: TeachingMarkdownLabDocument,
        planURL: URL
    ) throws -> [ChecklistTemplateRow] {
        let templateURL = lessonPlanChecklistTemplateURL(for: planURL)
        let sourcePath = "教案/\(planURL.lastPathComponent)"
        let rows = document.checklistRows(sourcePath: sourcePath, completedIDs: [])
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: templateURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "\(planURL.deletingPathExtension().lastPathComponent)·完成清单模板",
            templateID: planURL.lastPathComponent,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "workbook"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: templateURL, rows: rows, meta: meta)
        return rows
    }

    static func completionChecklistURL(for student: Int) throws -> URL {
        let folder = try directory("随堂笔记/学生\(student)")
        return folder.appendingPathComponent("完成情况清单·学生\(student).csv")
    }

    static func todayClassInfoURL(for student: Int, on date: Date = Date()) throws -> URL {
        let folder = try directory("随堂笔记/学生\(student)")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        let stamp = formatter.string(from: date)
        return folder.appendingPathComponent("上课信息·\(stamp).md")
    }

    @discardableResult
    static func ensureTodayClassInfo(for student: Int, on date: Date = Date()) throws -> URL {
        let classInfoURL = try todayClassInfoURL(for: student, on: date)
        if !FileManager.default.fileExists(atPath: classInfoURL.path) {
            let stamp = classInfoURL.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "上课信息·", with: "")
            let header = "# 学生\(student) 上课信息（\(stamp)）\n\n- 课程内容：\n"
            do {
                try Data(header.utf8).write(to: classInfoURL, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // Already created.
            }
        }
        return classInfoURL
    }

    static func appendTitlesToTodayClassInfo(_ titles: [String], for student: Int) throws {
        guard !titles.isEmpty else { return }
        let url = try ensureTodayClassInfo(for: student)
        var content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let additions = titles.map { "  - \($0)" }.joined(separator: "\n")
        if !content.hasSuffix("\n") { content += "\n" }
        content += additions + "\n"
        try Data(content.utf8).write(to: url, options: .atomic)
    }

    static func syncStudentCompletionChecklist(for student: Int) throws {
        let notebookURL = try notebook(for: student)
        let planURL = try lessonPlan()
        let sourcePath = "教案/\(planURL.lastPathComponent)"
        let planDoc = try readDocument(planURL)
        let notebookDoc = try readDocument(notebookURL)
        let templateRows = try syncLessonPlanChecklistTemplate(document: planDoc, planURL: planURL)
        let completedUUIDs = Set(notebookDoc.packages.compactMap {
            $0.source?.path == sourcePath ? $0.source?.id.uuidString : nil
        })
        let completionRows = templateRows.map { row -> ChecklistTemplateRow in
            var next = row
            if row.level == 3, !row.sourceID.isEmpty {
                next.status = completedUUIDs.contains(row.sourceID) ? 1 : 0
            } else {
                next.status = 0
            }
            return next
        }
        let checklistURL = try completionChecklistURL(for: student)
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: checklistURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "完成情况清单·学生\(student)",
            templateID: planURL.lastPathComponent,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "tablelist"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: checklistURL, rows: completionRows, meta: meta)
    }

    /// Updates ONLY the deleted H3 package rows' status to 0 in the student's completion checklist.
    static func markCompletionChecklistRowsIncomplete(sourceIDs: Set<UUID>, notebookURL: URL) throws {
        guard !sourceIDs.isEmpty else { return }
        let folder = notebookURL.deletingLastPathComponent()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let targetIDs = Set(sourceIDs.map(\.uuidString))
        for file in files where file.lastPathComponent.hasPrefix("完成情况清单·") && file.pathExtension.lowercased() == "csv" {
            var (rows, meta) = try ArchiveStorage.readChecklistDocument(fileURL: file)
            var changed = false
            for idx in rows.indices where rows[idx].level == 3 && targetIDs.contains(rows[idx].sourceID) {
                if rows[idx].status != 0 {
                    rows[idx].status = 0
                    changed = true
                }
            }
            if changed {
                try ArchiveStorage.writeChecklistDocument(fileURL: file, rows: rows, meta: meta)
            }
        }
    }

    /// Exports full PDF, full HTML, and per-H1 (daily) split PDF & HTML files on class finish.
    static func exportLessonOutputs(
        source: String,
        notebookURL: URL,
        style: MarkdownDocumentStyle
    ) throws -> (pdfURL: URL, htmlURL: URL, splitCount: Int) {
        let baseURL = notebookURL.deletingLastPathComponent()
        let pdfData = try MarkdownExportRenderer.renderLessonPDF(source: source, style: style, baseURL: baseURL)
        guard pdfData.starts(with: Data("%PDF-".utf8)) else { throw CocoaError(.fileWriteUnknown) }
        let pdfURL = notebookURL.deletingPathExtension().appendingPathExtension("pdf")
        try pdfData.write(to: pdfURL, options: .atomic)

        let html = MarkdownExportRenderer.renderedHTML(source: source, style: style, preferredScheme: .light)
        let htmlURL = notebookURL.deletingPathExtension().appendingPathExtension("html")
        try Data(html.utf8).write(to: htmlURL, options: .atomic)

        let sections = splitMarkdownByH1(source)
        let splitFolder = baseURL.appendingPathComponent("按天导出", isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: splitFolder.path) {
            try? fm.removeItem(at: splitFolder)
        }
        try fm.createDirectory(at: splitFolder, withIntermediateDirectories: true)

        for (index, section) in sections.enumerated() {
            let safeTitle = sanitizeExportFilename(section.title)
            let prefix = String(format: "%02d-%@", index + 1, safeTitle.isEmpty ? "第\(index + 1)部分" : safeTitle)
            let sectionPDF = try MarkdownExportRenderer.renderLessonPDF(source: section.content, style: style, baseURL: baseURL)
            if sectionPDF.starts(with: Data("%PDF-".utf8)) {
                try sectionPDF.write(to: splitFolder.appendingPathComponent("\(prefix).pdf"), options: .atomic)
            }
            let sectionHTML = MarkdownExportRenderer.renderedHTML(source: section.content, style: style, preferredScheme: .light)
            try Data(sectionHTML.utf8).write(to: splitFolder.appendingPathComponent("\(prefix).html"), options: .atomic)
        }

        return (pdfURL, htmlURL, sections.count)
    }

    private static func splitMarkdownByH1(_ source: String) -> [(title: String, content: String)] {
        let lines = source.components(separatedBy: "\n")
        var sections: [(title: String, lines: [String])] = []
        var currentTitle: String?
        var currentLines: [String] = []
        for line in lines {
            if line.hasPrefix("# "), !line.hasPrefix("##") {
                if let title = currentTitle {
                    sections.append((title, currentLines))
                } else if !currentLines.joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sections.append(("导言", currentLines))
                }
                currentTitle = String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                currentLines = [line]
            } else {
                currentLines.append(line)
            }
        }
        if let title = currentTitle {
            sections.append((title, currentLines))
        } else if !currentLines.isEmpty {
            sections.append(("随堂笔记", currentLines))
        }
        return sections.map { ($0.title, $0.lines.joined(separator: "\n")) }
    }

    private static func sanitizeExportFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(60))
    }

    /// Replicates NodeMarkdown's 5-step class-start preparation:
    /// 1. Locate student folder, lesson plan, and notebook;
    /// 2. Rebuild lesson plan checklist template (type: workbook);
    /// 3. Refresh notebook H3 packages from central plan (and delete packages whose mother was removed);
    /// 4. Rebuild student completion checklist by UUID (type: tablelist);
    /// 5. Create today's class-info file if needed.
    static func prepareForTeaching(
        for student: Int,
        createClassInfo: Bool = true
    ) throws -> (notebook: URL, updatedCount: Int, removedCount: Int, completedCount: Int, classInfoCreated: Bool) {
        let notebookURL = try notebook(for: student)
        let planURL = try lessonPlan()
        let sourcePath = "教案/\(planURL.lastPathComponent)"
        let planDoc = try readDocument(planURL)
        let notebookDoc = try readDocument(notebookURL)

        let templateRows = try syncLessonPlanChecklistTemplate(document: planDoc, planURL: planURL)

        let (rebuiltDoc, updatedCount, removedCount) = try notebookDoc.rebuildingFromPlan(planDoc, sourcePath: sourcePath)
        if rebuiltDoc.source != notebookDoc.source {
            try writeAssignedIDs(
                Data(rebuiltDoc.source.utf8),
                replacing: Data(notebookDoc.source.utf8),
                in: notebookURL
            )
        }

        let completedUUIDs = Set(rebuiltDoc.packages.compactMap {
            $0.source?.path == sourcePath ? $0.source?.id.uuidString : nil
        })
        let completionRows = templateRows.map { row -> ChecklistTemplateRow in
            var next = row
            if row.level == 3, !row.sourceID.isEmpty {
                next.status = completedUUIDs.contains(row.sourceID) ? 1 : 0
            } else {
                next.status = 0
            }
            return next
        }
        let checklistURL = try completionChecklistURL(for: student)
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: checklistURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "完成情况清单·学生\(student)",
            templateID: planURL.lastPathComponent,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "tablelist"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: checklistURL, rows: completionRows, meta: meta)

        var classInfoCreated = false
        if createClassInfo {
            let classInfoURL = try todayClassInfoURL(for: student)
            if !FileManager.default.fileExists(atPath: classInfoURL.path) {
                let header = "# 学生\(student) 上课信息（\(classInfoURL.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "上课信息·", with: ""))）\n\n- 课程内容：\n"
                do {
                    try Data(header.utf8).write(to: classInfoURL, options: .withoutOverwriting)
                    classInfoCreated = true
                } catch CocoaError.fileWriteFileExists {
                    classInfoCreated = false
                }
            }
        }

        return (notebookURL, updatedCount, removedCount, completedUUIDs.count, classInfoCreated)
    }

    private static func directory(_ name: String) throws -> URL {
        let manager = FileManager.default
        let support = try manager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let folder = support
            .appendingPathComponent("李知本·授课", isDirectory: true)
            .appendingPathComponent("Markdown试验", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
