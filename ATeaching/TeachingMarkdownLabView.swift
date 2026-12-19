import CryptoKit
import SwiftUI

struct TeachingMarkdownLabClassroom {
    var student: Int?
    var notebook: URL?
}

struct TeachingMarkdownLabView: View {
    @Binding var classroom: TeachingMarkdownLabClassroom
    @State private var showingLessonPlan = false
    @State private var lessonPlan: URL?
    @State private var availableLessonPlans: [URL] = []
    @State private var showingNewPlanAlert = false
    @State private var newPlanName = ""
    @State private var errorMessage: String?
    @State private var lessonSelection: LessonSelection?
    @State private var notebookEdit: MarkdownEditorView.SourceEdit?
    @State private var planEdit: MarkdownEditorView.SourceEdit?
    @State private var pendingUpdate: UpdatePresentation?
    @State private var classInfoSheetURL: URL?
    @State private var lastInsertBackup: (notebook: URL, previousSource: String)?
    @State private var sessionPackageBaseline: [UUID: String] = [:]
    @State private var updateStatus: String?
    @State private var isLoadingLessonPackages = false
    @State private var isFinishing = false
    @State private var exportedPDF: URL?
    @State private var consistencyIssues: [TeachingMarkdownLabStorage.ConsistencyIssue] = []
    @State private var showingConsistencySheet = false
    @State private var studentFiles: [URL] = []
    @State private var renamingFile: URL?
    @State private var renameDraft = ""

    private struct LessonSelection: Identifiable {
        let id = UUID()
        let plan: URL
        let availablePlans: [URL]
        let notebook: URL
        let document: TeachingMarkdownLabDocument
        let sourcePath: String
        let completed: Set<UUID>
    }
    private struct UpdatePresentation: Identifiable {
        let id = UUID()
        let update: TeachingMarkdownLabDocument.Update
        let availablePlans: [URL]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("名单", systemImage: "person.2") { showingLessonPlan = false }
                    .tint(showingLessonPlan ? .secondary : .accentColor)
                Button("教案", systemImage: "book.closed", action: openLessonPlan)
                    .tint(showingLessonPlan ? .accentColor : .secondary)
                Spacer()
                if showingLessonPlan, let currentPlan = lessonPlan {
                    if !availableLessonPlans.isEmpty {
                        Picker("教案", selection: Binding(
                            get: { currentPlan },
                            set: { lessonPlan = $0 }
                        )) {
                            ForEach(availableLessonPlans, id: \.self) { url in
                                Text(TeachingMarkdownFileName.stem(url)).tag(url)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 200)
                    }
                    Button("新建教案", systemImage: "plus") {
                        newPlanName = ""
                        showingNewPlanAlert = true
                    }
                    Button("更新", systemImage: "arrow.clockwise") { registerPlanDrafts(currentPlan) }
                }
                if let notebook = classroom.notebook, !showingLessonPlan {
                    Button(isFinishing ? "正在下课…" : "下课", systemImage: "stop.fill") { finishClass(notebook) }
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
                currentPlan: selection.plan,
                availablePlans: selection.availablePlans,
                rows: selection.document.checklistRows(sourcePath: selection.sourcePath, completedIDs: selection.completed),
                canUndoLastInsert: lastInsertBackup?.notebook == selection.notebook,
                onSelectPlan: { nextPlan in
                    Task { await chooseLessonPackages(for: selection.notebook, plan: nextPlan) }
                },
                onMovePackage: { sourceID, targetPlan, afterHeading in
                    moveLessonPackage(
                        sourceID: sourceID,
                        fromPlan: selection.plan,
                        toPlan: targetPlan,
                        afterHeadingTitle: afterHeading,
                        notebook: selection.notebook
                    )
                },
                onReorder: { sourceID, targetID in
                    moveLessonPackage(
                        sourceID: sourceID,
                        fromPlan: selection.plan,
                        toPlan: selection.plan,
                        afterHeadingTitle: nil,
                        relativeToPackage: targetID,
                        notebook: selection.notebook
                    )
                },
                onInsert: { ids, moveInserted in
                    lessonSelection = nil
                    requestInsertion(ids, moveInserted: moveInserted, selection: selection)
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
            TeachingMarkdownLabUpdatePicker(
                items: presentation.update.items,
                currentPlanURL: presentation.update.planURL,
                availablePlans: presentation.availablePlans
            ) { selected, targetPlanURL, afterHeadingTitle, afterNode, resolutions in
                pendingUpdate = nil
                applyUpdate(
                    presentation.update,
                    selected: selected,
                    targetPlanURL: targetPlanURL,
                    afterHeadingTitle: afterHeadingTitle,
                    afterNode: afterNode,
                    resolutions: resolutions
                )
            }
        }
        .sheet(isPresented: $showingConsistencySheet) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("一致性检查结果").font(.headline)
                    Spacer()
                    Button("完成") { showingConsistencySheet = false }
                }
                if consistencyIssues.isEmpty {
                    ContentUnavailableView("未发现一致性问题", systemImage: "checkmark.seal")
                } else {
                    List(consistencyIssues) { issue in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(issue.kind.rawValue)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                Text(issue.title).font(.body.weight(.medium))
                            }
                            Text(issue.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    Spacer()
                    if !consistencyIssues.isEmpty, let student = classroom.student {
                        Button("一键修复") {
                            fixConsistency(for: student)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding()
            .frame(minWidth: 440, minHeight: 320)
        }
        .alert("重命名文件", isPresented: Binding(
            get: { renamingFile != nil },
            set: { if !$0 { renamingFile = nil } }
        )) {
            TextField("新文件名", text: $renameDraft)
            Button("取消", role: .cancel) { renamingFile = nil }
            Button("确定") { commitRename() }
        } message: {
            Text("输入新的文件名（保留扩展名）。")
        }
        .alert("新建教案", isPresented: $showingNewPlanAlert) {
            TextField("教案名称", text: $newPlanName)
            Button("取消", role: .cancel) {}
            Button("创建") { createNewLessonPlan() }
        } message: {
            Text("在「教案」目录下创建新的 Markdown 教案。")
        }
        .sheet(isPresented: Binding(
            get: { classInfoSheetURL != nil },
            set: { if !$0 { classInfoSheetURL = nil } }
        )) {
            if let url = classInfoSheetURL {
                if TeachingMarkdownFileName.isKind(url, .table) {
                    SingleListDocumentEditorView(fileURL: url, onClose: { classInfoSheetURL = nil })
                        .frame(minWidth: 520, minHeight: 420)
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Text(TeachingMarkdownFileName.stem(url)).font(.headline)
                            Spacer()
                            Button("完成") { classInfoSheetURL = nil }
                        }
                        .padding()
                        Divider()
                        MarkdownEditorView(fileURL: url, isEmbedded: true).id(url)
                    }
                    .frame(minWidth: 520, minHeight: 420)
                }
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
                Button("一致性检查", systemImage: "checkmark.shield") {
                    runConsistencyCheck(for: student)
                }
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
                    deletesLessonPackageOnHeadingRemoval: true,
                    onSaveLessonPackages: {
                        do {
                            let result = try TeachingMarkdownLabStorage.updateDirtyLinkedPackages(
                                in: notebook, plans: TeachingMarkdownLabStorage.lessonPlans(),
                                baseline: sessionPackageBaseline
                            ) { plan in
                                try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student, planURL: plan)
                            }
                            sessionPackageBaseline = result.baseline
                            if result.count > 0 { updateStatus = "已保存并回写 \(result.count) 题。" }
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                )
                .id(notebook)
            } else {
                HStack(spacing: 12) {
                    Button("开课", systemImage: "play.fill") { startClass(for: student) }
                    Button("刷新并编辑笔记", systemImage: "doc.text.magnifyingglass") {
                        refreshAndEditNotebook(for: student)
                    }
                }
                .padding(.horizontal)
                if let exportedPDF {
                    ShareLink(item: exportedPDF) {
                        Label("分享随堂笔记 PDF", systemImage: "square.and.arrow.up")
                    }
                    .padding(.horizontal)
                }
                Divider()
                    .padding(.horizontal)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("学生文件").font(.subheadline.weight(.semibold))
                        Spacer()
                        Button("刷新", systemImage: "arrow.clockwise") {
                            reloadStudentFiles(for: student)
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal)
                    if studentFiles.isEmpty {
                        Text("暂无文件")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    } else {
                        List(studentFiles, id: \.self) { fileURL in
                            let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                            let isMarkdown = fileURL.pathExtension.lowercased() == "md"
                            HStack {
                                Button {
                                    if isMarkdown {
                                        classInfoSheetURL = fileURL
                                    } else {
                                        #if os(macOS)
                                        NSWorkspace.shared.open(fileURL)
                                        #endif
                                    }
                                } label: {
                                    Label(
                                        fileURL.lastPathComponent,
                                        systemImage: isDir ? "folder" : (isMarkdown ? "doc.text" : "doc")
                                    )
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button("重命名") {
                                    renamingFile = fileURL
                                    renameDraft = fileURL.lastPathComponent
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)

                                Button("删除", role: .destructive) {
                                    trashStudentFile(fileURL, student: student)
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
                .onAppear { reloadStudentFiles(for: student) }
                .onChange(of: classroom.student) { _, next in
                    if let next { reloadStudentFiles(for: next) }
                }
                .onChange(of: classroom.notebook) { _, next in
                    if next == nil { reloadStudentFiles(for: student) }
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
            let plans = try TeachingMarkdownLabStorage.lessonPlans()
            availableLessonPlans = plans
            if let current = lessonPlan, plans.contains(current) {
                lessonPlan = current
            } else if let first = plans.first {
                lessonPlan = first
            } else {
                lessonPlan = try TeachingMarkdownLabStorage.lessonPlan()
            }
            showingLessonPlan = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func createNewLessonPlan() {
        do {
            let created = try TeachingMarkdownLabStorage.createLessonPlan(named: newPlanName)
            availableLessonPlans = try TeachingMarkdownLabStorage.lessonPlans()
            lessonPlan = created
            showingLessonPlan = true
            updateStatus = "已新建教案「\(TeachingMarkdownFileName.stem(created))」。"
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
            if result.classInfoCreated { parts.append("已建当日课反") }
            updateStatus = "开课就绪：" + parts.joined(separator: "，") + "。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshAndEditNotebook(for student: Int) {
        do {
            notebookEdit = nil
            exportedPDF = nil
            let result = try TeachingMarkdownLabStorage.prepareForTeaching(for: student, createClassInfo: false)
            classroom.notebook = result.notebook
            var parts = ["完成清单 \(result.completedCount) 项"]
            if result.updatedCount > 0 { parts.append("同步 \(result.updatedCount) 题") }
            if result.removedCount > 0 { parts.append("清理已删母本 \(result.removedCount) 题") }
            updateStatus = "已刷新并打开随堂笔记：" + parts.joined(separator: "，") + "。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runConsistencyCheck(for student: Int) {
        do {
            consistencyIssues = try TeachingMarkdownLabStorage.checkConsistency(for: student)
            showingConsistencySheet = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func fixConsistency(for student: Int) {
        do {
            let fixed = try TeachingMarkdownLabStorage.fixConsistency(for: student)
            consistencyIssues = try TeachingMarkdownLabStorage.checkConsistency(for: student)
            reloadStudentFiles(for: student)
            updateStatus = "一致性修复完成：处理 \(fixed) 项问题。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reloadStudentFiles(for student: Int) {
        studentFiles = (try? TeachingMarkdownLabStorage.studentFiles(for: student)) ?? []
    }

    private func commitRename() {
        guard let sourceURL = renamingFile else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingFile = nil
        guard !trimmed.isEmpty, trimmed != sourceURL.lastPathComponent else { return }
        let targetURL = sourceURL.deletingLastPathComponent().appendingPathComponent(trimmed)
        do {
            try FileManager.default.moveItem(at: sourceURL, to: targetURL)
            if let student = classroom.student { reloadStudentFiles(for: student) }
            updateStatus = "已重命名为「\(trimmed)」。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func trashStudentFile(_ url: URL, student: Int) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            reloadStudentFiles(for: student)
            updateStatus = "已将「\(url.lastPathComponent)」移入废纸篓。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func chooseLessonPackages(for notebook: URL, plan explicitPlan: URL? = nil) async {
        guard !isLoadingLessonPackages else { return }
        isLoadingLessonPackages = true
        defer { isLoadingLessonPackages = false }
        do {
            let plans = try TeachingMarkdownLabStorage.lessonPlans()
            availableLessonPlans = plans
            let plan: URL
            if let explicitPlan {
                plan = explicitPlan
            } else if let current = lessonPlan {
                plan = current
            } else if let first = plans.first {
                plan = first
            } else {
                plan = try TeachingMarkdownLabStorage.lessonPlan()
            }
            lessonPlan = plan
            let sourcePath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(plan))"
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
                availablePlans: plans,
                notebook: notebook,
                document: document,
                sourcePath: sourcePath,
                completed: completed
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func moveLessonPackage(
        sourceID: UUID,
        fromPlan: URL,
        toPlan: URL,
        afterHeadingTitle: String?,
        relativeToPackage: UUID? = nil,
        notebook: URL
    ) {
        guard let student = classroom.student else { return }
        do {
            try TeachingMarkdownLabStorage.moveLessonPackage(
                sourceID: sourceID,
                fromPlan: fromPlan,
                toPlan: toPlan,
                afterHeadingTitle: afterHeadingTitle,
                relativeToPackage: relativeToPackage,
                student: student
            )
            updateStatus = relativeToPackage == nil
                ? "已将题目移至「\(TeachingMarkdownFileName.stem(toPlan))」并同步清单。"
                : "已调整教案题目顺序并同步清单。"
            Task { await chooseLessonPackages(for: notebook, plan: fromPlan) }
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
            let plans = try TeachingMarkdownLabStorage.lessonPlans()
            availableLessonPlans = plans
            let plan: URL
            if let current = lessonPlan {
                plan = current
            } else if let first = plans.first {
                plan = first
            } else {
                plan = try TeachingMarkdownLabStorage.lessonPlan()
            }
            let update = try TeachingMarkdownLabDocument.Update(
                notebook: TeachingMarkdownLabStorage.readDocument(notebook),
                plan: TeachingMarkdownLabStorage.readDocument(plan), notebookURL: notebook, planURL: plan
            )
            pendingUpdate = UpdatePresentation(update: update, availablePlans: plans)
        })
    }

    private func applyUpdate(
        _ update: TeachingMarkdownLabDocument.Update,
        selected: Set<Int>,
        targetPlanURL: URL,
        afterHeadingTitle: String?,
        afterNode: TeachingMarkdownLabDocument.InsertionNode?,
        resolutions: [Int: TeachingMarkdownLabDocument.Update.ConflictResolution]
    ) {
        let student = classroom.student
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { errorMessage = $0.localizedDescription }, afterSave: { _ in
            let samePlan = targetPlanURL.standardizedFileURL == update.planURL.standardizedFileURL
            if samePlan {
                let result = try update.applying(
                    newItems: selected,
                    afterHeadingTitle: afterHeadingTitle,
                    afterNode: afterNode,
                    resolutions: resolutions
                )
                try TeachingMarkdownLabStorage.commitUpdate(update, notebook: result.notebook, plan: result.plan)
                if let syncedDoc = try? TeachingMarkdownLabDocument(source: result.notebook) {
                    sessionPackageBaseline = update.baselineAfterApplying(
                        to: syncedDoc, selected: selected, preserving: sessionPackageBaseline
                    )
                }
                let updatedPlan = try TeachingMarkdownLabDocument(source: result.plan)
                try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedPlan, planURL: update.planURL)
                if let student {
                    try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student, planURL: update.planURL)
                }
                updateStatus = "已回写 \(result.updated) 题，新入库 \(result.inserted) 题。"
            } else {
                let targetPlanDoc = try TeachingMarkdownLabStorage.readDocument(targetPlanURL)
                let result = try update.applying(
                    newItems: selected,
                    targetPlan: targetPlanDoc,
                    targetPlanURL: targetPlanURL,
                    targetLinkedSourcePath: TeachingMarkdownLabStorage.sourcePath(for: targetPlanURL),
                    afterHeadingTitle: afterHeadingTitle,
                    afterNode: afterNode,
                    resolutions: resolutions
                )
                try TeachingMarkdownLabStorage.commitUpdate(update, notebook: result.notebook, plan: result.plan)
                if result.targetPlan != targetPlanDoc.source {
                    try TeachingMarkdownLabStorage.writeAssignedIDs(
                        Data(result.targetPlan.utf8),
                        replacing: Data(targetPlanDoc.source.utf8),
                        in: targetPlanURL
                    )
                }
                if let syncedDoc = try? TeachingMarkdownLabDocument(source: result.notebook) {
                    sessionPackageBaseline = update.baselineAfterApplying(
                        to: syncedDoc, selected: selected, preserving: sessionPackageBaseline
                    )
                }
                let updatedPlan = try TeachingMarkdownLabDocument(source: result.plan)
                try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedPlan, planURL: update.planURL)
                let updatedTargetPlan = try TeachingMarkdownLabDocument(source: result.targetPlan)
                try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedTargetPlan, planURL: targetPlanURL)
                if let student {
                    try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student, planURL: targetPlanURL)
                }
                updateStatus = "已回写 \(result.updated) 题，新入库 \(result.inserted) 题至「\(TeachingMarkdownFileName.stem(targetPlanURL))」。"
            }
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
        notebookEdit = MarkdownEditorView.SourceEdit(apply: {
            TeachingMarkdownLabStorage.removingBlankLines(from: $0)
        }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            if let plans = try? TeachingMarkdownLabStorage.lessonPlans(),
               let dirtyResult = try? TeachingMarkdownLabStorage.updateDirtyLinkedPackages(
                   in: notebook, plans: plans, baseline: sessionPackageBaseline,
                   syncChecklist: { plan in
                       try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student, planURL: plan)
                   }
               ) {
                sessionPackageBaseline = dirtyResult.baseline
            }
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
        notebookEdit = MarkdownEditorView.SourceEdit(apply: {
            TeachingMarkdownLabStorage.removingBlankLines(from: $0)
        }, onError: { error in
            isFinishing = false
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            let plans = try TeachingMarkdownLabStorage.lessonPlans()
            let dirtyResult = try TeachingMarkdownLabStorage.updateDirtyLinkedPackages(
                in: notebook, plans: plans, baseline: sessionPackageBaseline,
                syncChecklist: { plan in
                    if let student {
                        try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student, planURL: plan)
                    }
                }
            )
            sessionPackageBaseline = dirtyResult.baseline
            let collected = try TeachingMarkdownLabStorage.collectUnupdatedNewPackages(
                in: notebook, plans: plans, defaultPlan: lessonPlan, baseline: dirtyResult.baseline,
                document: dirtyResult.document
            )
            #if os(macOS)
            let latestText = collected == 0 ? dirtyResult.document.source : try String(contentsOf: notebook, encoding: .utf8)
            let style = MarkdownEditorSettingsCenter.shared.lessonPDFExportStyle
            Task {
                do {
                    let exportResult = try await TeachingMarkdownLabStorage.exportLessonOutputs(
                        source: latestText,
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
                } catch {
                    isFinishing = false
                    notebookEdit = nil
                    errorMessage = error.localizedDescription
                }
            }
            #else
            _ = collected
            if let student {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(for: student)
            }
            lastInsertBackup = nil
            classroom.notebook = nil
            isFinishing = false
            notebookEdit = nil
            updateStatus = "已保存随堂笔记并下课。"
            #endif
        })
    }

    private func requestInsertion(_ ids: [UUID], moveInserted: Bool = false, selection: LessonSelection) {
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
            let baseSource: String
            if moveInserted {
                let idSet = Set(ids)
                let doc = try TeachingMarkdownLabDocument(source: source)
                let output = NSMutableString(string: source)
                for pkg in doc.packages.reversed() where pkg.source?.path == selection.sourcePath && pkg.source.map({ idSet.contains($0.id) }) == true {
                    output.deleteCharacters(in: pkg.range)
                }
                baseSource = output as String
            } else {
                baseSource = source
            }
            return try TeachingMarkdownLabDocument(source: baseSource)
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
    let currentPlanURL: URL
    let availablePlans: [URL]
    let onApply: (Set<Int>, URL, String?, TeachingMarkdownLabDocument.InsertionNode?, [Int: TeachingMarkdownLabDocument.Update.ConflictResolution]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int>
    @State private var choosingLocation = false
    @State private var resolutions: [Int: TeachingMarkdownLabDocument.Update.ConflictResolution] = [:]
    @State private var targetPlanURL: URL
    @State private var selectedHeadingTitle: String = ""
    @State private var usesNodePicker = false
    @State private var locationLoadFailed = false
    @State private var nodes: [TeachingMarkdownLabDocument.InsertionNode] = []
    @State private var selectedRoot: Int?
    @State private var selectedNode: TeachingMarkdownLabDocument.InsertionNode?
    private var floating: Bool { AppBackgroundSettingsStore.load().designStyle == .floatingLight }
    @State private var targetHeadings: [(level: Int, title: String)] = []

    init(
        items: [TeachingMarkdownLabDocument.Update.Item],
        currentPlanURL: URL,
        availablePlans: [URL],
        onApply: @escaping (Set<Int>, URL, String?, TeachingMarkdownLabDocument.InsertionNode?, [Int: TeachingMarkdownLabDocument.Update.ConflictResolution]) -> Void
    ) {
        self.items = items
        self.currentPlanURL = currentPlanURL
        self.availablePlans = availablePlans
        self.onApply = onApply
        _targetPlanURL = State(initialValue: currentPlanURL)
        _selected = State(initialValue: Set(items.last(where: \.isNew).map { [$0.id] } ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("更新教案").font(.headline)
            if items.isEmpty {
                ContentUnavailableView("没有待回写或入库的题", systemImage: "checkmark.circle")
            } else if choosingLocation {
                VStack(alignment: .leading, spacing: 8) {
                    if availablePlans.count > 1 {
                        Picker("目标教案", selection: $targetPlanURL) {
                            ForEach(availablePlans, id: \.self) { url in
                                Text(TeachingMarkdownFileName.stem(url)).tag(url)
                            }
                        }
                    }
                    if locationLoadFailed {
                        Label("无法读取教案插入位置", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    } else if usesNodePicker {
                        locationPicker
                    } else {
                        Picker("入库落点", selection: $selectedHeadingTitle) {
                            Text("教案末尾").tag("")
                            ForEach(Array(targetHeadings.enumerated()), id: \.offset) { _, heading in
                                Text("\(heading.level == 1 ? "# " : "## ")\(heading.title) 之后")
                                    .tag(heading.title)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            } else {
                List {
                    Section("回写到原题（冲突策略）") {
                        ForEach(items.filter { !$0.isNew }) { item in
                            HStack {
                                Text(item.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Picker("策略", selection: Binding(
                                    get: { resolutions[item.id] ?? .useNotebook },
                                    set: { resolutions[item.id] = $0 }
                                )) {
                                    ForEach(TeachingMarkdownLabDocument.Update.ConflictResolution.allCases) { strategy in
                                        Text(strategy.rawValue).tag(strategy)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 110)
                            }
                        }
                    }
                    Section("新增入库") {
                        ForEach(items.filter(\.isNew)) { item in
                            Toggle(item.title, isOn: Binding(
                                get: { selected.contains(item.id) },
                                set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                            ))
                        }
                    }
                }
                .scrollContentBackground(floating ? .hidden : .automatic)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                if choosingLocation {
                    Button("上一步") { choosingLocation = false }
                }
                if !choosingLocation && !selected.isEmpty {
                    Button("下一步") {
                        loadTargetHeadings(for: targetPlanURL)
                        choosingLocation = true
                    }
                } else {
                    Button("执行更新") {
                        let heading = choosingLocation && !selectedHeadingTitle.isEmpty ? selectedHeadingTitle : nil
                        onApply(selected, choosingLocation ? targetPlanURL : currentPlanURL,
                                heading, choosingLocation ? selectedNode : nil, resolutions)
                    }
                    .disabled(choosingLocation
                        ? locationLoadFailed || (usesNodePicker && !nodes.isEmpty && selectedNode == nil)
                        : !items.contains { !$0.isNew })
                }
            }
        }
        .onChange(of: targetPlanURL) { _, nextPlan in
            selectedHeadingTitle = ""
            loadTargetHeadings(for: nextPlan)
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 440)
        #endif
        .presentationBackground {
            if floating { MarkdownPopupBackdrop() }
            else { Rectangle().fill(.background) }
        }
    }

    private var locationPicker: some View {
        let roots = nodes.filter { $0.level == 1 }
        let end = roots.first { $0.id > (selectedRoot ?? -1) }?.id ?? nodes.count
        let choosingRoot = selectedRoot == nil && !roots.isEmpty
        let rows = choosingRoot ? roots : nodes.filter { node in
            guard let selectedRoot else { return true }
            return node.id >= selectedRoot && node.id < end
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(choosingRoot ? "选择 H1 章节" : "选择插入位置").font(.subheadline.weight(.semibold))
                Spacer()
                if selectedRoot != nil {
                    Button("返回章节", systemImage: "chevron.backward") {
                        selectedRoot = nil
                        selectedNode = nil
                    }
                    .buttonStyle(.plain)
                }
            }
            if rows.isEmpty {
                Text("新题将插入教案末尾").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { node in
                            Button {
                                if choosingRoot { selectedRoot = node.id }
                                else { selectedNode = node }
                            } label: {
                                HStack {
                                    Text(node.title)
                                    Spacer()
                                    if choosingRoot {
                                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                                    } else if selectedNode == node {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.leading, CGFloat(max(0, node.level - 1)) * 14)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 38)
                                .background {
                                    if selectedNode == node {
                                        RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.16))
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selectedNode == node ? .isSelected : [])
                        }
                    }
                }
                .id(selectedRoot)
                .frame(height: min(CGFloat(rows.count) * 40, 220))
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func loadTargetHeadings(for url: URL) {
        let folder = TeachingMarkdownLabStorage.lessonPlanFolder(for: url)
        usesNodePicker = folder.map { TeachingMarkdownLabStorage.chapterFiles(in: $0).count == 1 } ?? true
        let document = try? TeachingMarkdownLabStorage.readDocument(url)
        locationLoadFailed = document == nil
        targetHeadings = document?.sectionHeadings ?? []
        nodes = document?.insertionNodes ?? []
        selectedRoot = nil
        selectedNode = nil
    }
}

private struct TeachingMarkdownLabLessonPicker: View {
    let currentPlan: URL
    let availablePlans: [URL]
    let rows: [ChecklistTemplateRow]
    let canUndoLastInsert: Bool
    let onSelectPlan: (URL) -> Void
    let onMovePackage: (UUID, URL, String?) -> Void
    let onReorder: (UUID, UUID) -> Void
    let onInsert: ([UUID], Bool) -> Void
    let onRemoveCompleted: (UUID) -> Void
    let onUndoLastInsert: () -> Void
    @State private var movesInserted = false
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var styleSettings = MarkdownEditorSettingsCenter.shared
    @State private var selected: [UUID] = []
    @State private var searchText = ""
    @AppStorage("TeachingMarkdown.lessonPicker.collapsed") private var collapseByDefault = false
    @State private var hidesInserted = false
    @State private var collapsedRowIDs: Set<String> = []
    @State private var dragScope = UUID().uuidString
    @State private var dropTarget: UUID?

    private var style: MarkdownDocumentStyle { styleSettings.documentStyle(isLessonLab: true) }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canReorder: Bool { !hidesInserted }

    private var collapsibleHeadingIDs: [String] {
        rows.filter { $0.level <= 2 }.map(\.id)
    }

    private var areAllCollapsed: Bool {
        let ids = collapsibleHeadingIDs
        return !ids.isEmpty && ids.allSatisfy { collapsedRowIDs.contains($0) }
    }

    private var visibleRows: [ChecklistTemplateRow] {
        let base = filteredRows
        guard !isSearching, !collapsedRowIDs.isEmpty else { return base }
        var result: [ChecklistTemplateRow] = []
        var hiddenByLevel: Int?
        for row in base {
            if let limit = hiddenByLevel {
                if row.level <= limit {
                    hiddenByLevel = nil
                } else {
                    continue
                }
            }
            result.append(row)
            if row.level <= 2, collapsedRowIDs.contains(row.id) {
                hiddenByLevel = row.level
            }
        }
        return result
    }

    private func toggleCollapse(for rowID: String) {
        withAnimation(.snappy(duration: 0.2)) {
            if collapsedRowIDs.contains(rowID) {
                collapsedRowIDs.remove(rowID)
            } else {
                collapsedRowIDs.insert(rowID)
            }
        }
    }

    private func toggleCollapseAll() {
        withAnimation(.snappy(duration: 0.2)) {
            collapseByDefault = !areAllCollapsed
            collapsedRowIDs = collapseByDefault ? Set(collapsibleHeadingIDs) : []
        }
    }

    private func packageStats(for headingID: String, level: Int) -> (done: Int, total: Int) {
        guard let startIdx = rows.firstIndex(where: { $0.id == headingID }) else { return (0, 0) }
        var done = 0
        var total = 0
        for row in rows[(startIdx + 1)...] {
            if row.level <= level { break }
            if row.level == 3 {
                total += 1
                if row.status == 1 { done += 1 }
            }
        }
        return (done, total)
    }

    private var rowOrdinals: [String: Int] {
        var counts = [0, 0, 0]
        var result: [String: Int] = [:]
        for row in rows where (1...3).contains(row.level) {
            counts[row.level - 1] += 1
            for k in row.level..<3 { counts[k] = 0 }
            result[row.id] = counts[row.level - 1]
        }
        return result
    }

    private func prefixedTitle(for row: ChecklistTemplateRow) -> String {
        guard (1...3).contains(row.level) else { return row.task }
        return style.prefixedHeadingTitle(row.task, level: row.level, ordinal: rowOrdinals[row.id] ?? 1)
    }

    private func chapterPackageIDs(for headingID: String, includeInserted: Bool) -> [UUID] {
        guard let startIdx = rows.firstIndex(where: { $0.id == headingID }) else { return [] }
        var ids: [UUID] = []
        for row in rows[(startIdx + 1)...] {
            if row.level <= 1 { break }
            guard row.level == 3, let uuid = UUID(uuidString: row.sourceID) else { continue }
            if includeInserted || row.status != 1 {
                ids.append(uuid)
            }
        }
        return ids
    }

    private func toggleChapterSelection(for headingID: String) {
        let ids = chapterPackageIDs(for: headingID, includeInserted: movesInserted)
        guard !ids.isEmpty else { return }
        let selectedSet = Set(selected)
        if ids.allSatisfy({ selectedSet.contains($0) }) {
            let removeSet = Set(ids)
            selected.removeAll { removeSet.contains($0) }
        } else {
            for id in ids where !selectedSet.contains(id) {
                selected.append(id)
            }
        }
    }

    private var filteredRows: [ChecklistTemplateRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = hidesInserted ? rows.filter { $0.level <= 2 || $0.status != 1 } : rows
        guard !query.isEmpty else { return candidates }
        var result: [ChecklistTemplateRow] = []
        var pendingH1: ChecklistTemplateRow?
        var pendingH2: ChecklistTemplateRow?
        var matchedAncestorLevel = 0
        for row in candidates {
            if row.level == 1 {
                pendingH1 = row
                pendingH2 = nil
                if row.task.localizedCaseInsensitiveContains(query) {
                    matchedAncestorLevel = 1
                    result.append(row)
                    pendingH1 = nil
                } else {
                    matchedAncestorLevel = 0
                }
            } else if row.level == 2 {
                pendingH2 = row
                if matchedAncestorLevel == 1 || row.task.localizedCaseInsensitiveContains(query) {
                    if let h1 = pendingH1 { result.append(h1); pendingH1 = nil }
                    result.append(row)
                    pendingH2 = nil
                    if matchedAncestorLevel == 0 { matchedAncestorLevel = 2 }
                } else if matchedAncestorLevel >= 2 {
                    matchedAncestorLevel = 0
                }
            } else {
                if matchedAncestorLevel > 0 || row.task.localizedCaseInsensitiveContains(query) {
                    if let h1 = pendingH1 { result.append(h1); pendingH1 = nil }
                    if let h2 = pendingH2 { result.append(h2); pendingH2 = nil }
                    result.append(row)
                }
            }
        }
        return result
    }

    private var otherPlans: [URL] {
        availablePlans.filter { $0.standardizedFileURL != currentPlan.standardizedFileURL }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "checklist")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(appHighlightBlue)
                    Text("教案完成清单")
                        .font(.system(size: 15, weight: .semibold))
                }

                if availablePlans.count > 1 {
                    Menu {
                        ForEach(availablePlans, id: \.self) { url in
                            Button {
                                guard url != currentPlan else { return }
                                selected.removeAll()
                                dropTarget = nil
                                onSelectPlan(url)
                            } label: {
                                if url == currentPlan {
                                    Label(TeachingMarkdownFileName.stem(url), systemImage: "checkmark")
                                } else {
                                    Text(TeachingMarkdownFileName.stem(url))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(TeachingMarkdownFileName.stem(currentPlan))
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .foregroundStyle(appHighlightBlue)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .floatingLightGlass(in: Capsule())
                        .overlay(Capsule().strokeBorder(appHighlightBlue.opacity(0.28), lineWidth: 0.75))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    Text(TeachingMarkdownFileName.stem(currentPlan))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .floatingLightGlass(in: Capsule())
                }

                Spacer()

                if !collapsibleHeadingIDs.isEmpty && !isSearching {
                    Button {
                        toggleCollapseAll()
                    } label: {
                        Image(systemName: areAllCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .floatingLightGlass(in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(areAllCollapsed ? "展开全部章节" : "折叠全部章节")
                }

                Button {
                    hidesInserted.toggle()
                    dropTarget = nil
                } label: {
                    Image(systemName: hidesInserted ? "eye.slash" : "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(hidesInserted ? appHighlightBlue : Color.secondary)
                        .frame(width: 28, height: 28)
                        .floatingLightGlass(in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hidesInserted ? "显示已插入的题包" : "隐藏已插入的题包")
                .help(hidesInserted ? "显示已插入的题包" : "隐藏已插入的题包")

                if canUndoLastInsert {
                    Button {
                        onUndoLastInsert()
                    } label: {
                        Label("撤销插入", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .floatingLightGlass(in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("搜索标题或题包…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .floatingLightGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75)
            )

            if !rows.contains(where: { $0.level == 3 }) {
                ContentUnavailableView("教案还没有已入库的题", systemImage: "book.closed")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleRows.isEmpty {
                ContentUnavailableView("没有匹配的题包", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(visibleRows) { row in
                            if row.level <= 2 {
                                let isCollapsed = !isSearching && collapsedRowIDs.contains(row.id)
                                let stats = packageStats(for: row.id, level: row.level)
                                let chapterIDs = row.level == 1 ? chapterPackageIDs(for: row.id, includeInserted: movesInserted) : []
                                let isChapterAllSelected = !chapterIDs.isEmpty && chapterIDs.allSatisfy { selected.contains($0) }
                                HStack(spacing: 6) {
                                    Button {
                                        guard !isSearching else { return }
                                        toggleCollapse(for: row.id)
                                    } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                                                .frame(width: 14, height: 14)
                                            MarkdownOutlineLabel(title: prefixedTitle(for: row), level: row.level, style: style)
                                            Spacer(minLength: 8)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if row.level == 1 && !chapterIDs.isEmpty {
                                        Button {
                                            toggleChapterSelection(for: row.id)
                                        } label: {
                                            Text(isChapterAllSelected ? "取消全章" : "全章选中")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(isChapterAllSelected ? .white : appHighlightBlue)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(
                                                    isChapterAllSelected ? appHighlightBlue : appHighlightBlue.opacity(0.12),
                                                    in: Capsule()
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    if stats.total > 0 {
                                        Text("\(stats.done)/\(stats.total)")
                                            .font(.system(size: 11, weight: .medium, design: .rounded))
                                            .foregroundStyle(stats.done == stats.total ? appHighlightBlue : .secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(.primary.opacity(0.06), in: Capsule())
                                    }
                                }
                                .padding(.leading, row.level == 1 ? 8 : 20)
                                .padding(.trailing, 10)
                                .padding(.vertical, row.level == 1 ? 7 : 5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(row.level == 1 ? Color.primary.opacity(0.05) : Color.clear)
                                )
                                .padding(.top, row.level == 1 ? 4 : 0)
                            } else if let uuid = UUID(uuidString: row.sourceID) {
                                let isDone = row.status == 1
                                let canSelect = !isDone || movesInserted
                                let pickNumber = selected.firstIndex(of: uuid).map { $0 + 1 }
                                let isSelected = pickNumber != nil
                                let packageRow = HStack(spacing: 8) {
                                    Button {
                                        guard canSelect else { return }
                                        if let index = selected.firstIndex(of: uuid) {
                                            selected.remove(at: index)
                                        } else {
                                            selected.append(uuid)
                                        }
                                    } label: {
                                        HStack(spacing: 8) {
                                            if let pickNumber {
                                                Text(pickNumber.formatted())
                                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                                    .monospacedDigit()
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 3)
                                                    .frame(minWidth: 19, minHeight: 19)
                                                    .background(appHighlightBlue, in: Capsule())
                                                    .accessibilityLabel("第 \(pickNumber) 项")
                                            } else {
                                                Image(systemName: isDone ? "minus.circle" : "circle")
                                                    .font(.system(size: 15))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 19)
                                            }
                                            MarkdownOutlineLabel(title: prefixedTitle(for: row), level: row.level, style: style)
                                                .opacity(isDone && !movesInserted ? 0.6 : 1.0)
                                            if isDone {
                                                Text("已插入")
                                                    .font(.system(size: 10, weight: .medium))
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(.primary.opacity(0.06), in: Capsule())
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!canSelect)

                                    if !otherPlans.isEmpty {
                                        Menu("移至") {
                                            ForEach(otherPlans, id: \.self) { plan in
                                                let headings = (try? TeachingMarkdownLabStorage.readDocument(plan).sectionHeadings) ?? []
                                                if headings.isEmpty {
                                                    Button(TeachingMarkdownFileName.stem(plan)) {
                                                        onMovePackage(uuid, plan, nil)
                                                    }
                                                } else {
                                                    Menu(TeachingMarkdownFileName.stem(plan)) {
                                                        Button("教案末尾") {
                                                            onMovePackage(uuid, plan, nil)
                                                        }
                                                        Divider()
                                                        ForEach(Array(headings.enumerated()), id: \.offset) { _, heading in
                                                            Button("\(heading.level == 1 ? "# " : "## ")\(heading.title) 之后") {
                                                                onMovePackage(uuid, plan, heading.title)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        .menuStyle(.borderlessButton)
                                        .controlSize(.small)
                                    }

                                    if isDone {
                                        Button("移除", role: .destructive) {
                                            onRemoveCompleted(uuid)
                                        }
                                        .buttonStyle(.borderless)
                                        .controlSize(.small)
                                    }
                                }
                                .padding(.leading, 28)
                                .padding(.trailing, 10)
                                .padding(.vertical, 6)
                                .frame(minHeight: 32)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(
                                            dropTarget == uuid
                                                ? appHighlightBlue.opacity(0.22)
                                                : (isSelected ? appHighlightBlue.opacity(0.14) : Color.primary.opacity(0.025))
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(
                                            dropTarget == uuid || isSelected ? appHighlightBlue.opacity(0.35) : Color.clear,
                                            lineWidth: 0.75
                                        )
                                )
                                .contentShape(Rectangle())
                                if canReorder {
                                    packageRow
                                        .draggable(dragScope + ":" + uuid.uuidString)
                                        .dropDestination(for: String.self) { items, _ in
                                            guard canReorder, items.count == 1, let item = items.first,
                                                  item.hasPrefix(dragScope + ":"),
                                                  let sourceID = UUID(uuidString: String(item.dropFirst(dragScope.count + 1))),
                                                  sourceID != uuid else { return false }
                                            onReorder(sourceID, uuid)
                                            return true
                                        } isTargeted: { active in
                                            if active && canReorder {
                                                dropTarget = uuid
                                            } else if dropTarget == uuid {
                                                dropTarget = nil
                                            }
                                        }
                                } else {
                                    packageRow
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            HStack(spacing: 10) {
                Button {
                    movesInserted.toggle()
                    if !movesInserted {
                        let insertedIDs = Set(rows.filter { $0.level == 3 && $0.status == 1 }.compactMap { UUID(uuidString: $0.sourceID) })
                        selected.removeAll { insertedIDs.contains($0) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: movesInserted ? "checkmark.square.fill" : "square")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(movesInserted ? appHighlightBlue : .secondary)
                        Text("移动已插入")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(movesInserted ? appHighlightBlue : .primary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        movesInserted ? appHighlightBlue.opacity(0.12) : Color.primary.opacity(0.05),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help("点选后可将已插入的题包从原位置删除并重新插入到当前位置")

                if !selected.isEmpty {
                    Text("已选 \(selected.count) 题")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(appHighlightBlue)
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .appGlassButtonStyle(.regular)
                Button("插入 \(selected.count) 题") { onInsert(selected, movesInserted) }
                    .appGlassButtonStyle(.prominent)
                    .disabled(selected.isEmpty)
                    .opacity(selected.isEmpty ? 0.5 : 1.0)
            }
        }
        .onChange(of: currentPlan, initial: true) { _, _ in
            collapsedRowIDs = collapseByDefault ? Set(collapsibleHeadingIDs) : []
        }
        .onChange(of: collapsibleHeadingIDs) { previous, current in
            collapsedRowIDs.formIntersection(current)
            if collapseByDefault {
                collapsedRowIDs.formUnion(Set(current).subtracting(previous))
            }
        }
        .focusEffectDisabled()
        .padding(18)
        .background(.ultraThinMaterial)
        .frame(minWidth: 480, minHeight: 420)
    }
}

nonisolated enum TeachingMarkdownLabStorage {
    struct ConsistencyIssue: Identifiable {
        enum Kind: String {
            case orphanPackage = "孤儿 H3 包"
            case duplicateUUID = "重复 UUID"
            case checklistMismatch = "清单状态不一致"
        }

        let id = UUID()
        let kind: Kind
        let title: String
        let detail: String
    }

    static func studentFiles(for student: Int) throws -> [URL] {
        let folder = try directory("随堂笔记/学生\(student)")
        let items = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return items.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    static func checkConsistency(for student: Int) throws -> [ConsistencyIssue] {
        var issues: [ConsistencyIssue] = []
        let notebookURL = try notebook(for: student)
        let notebookDoc = try readDocument(notebookURL)
        let plans = try lessonPlans()
        var planIDsByPath: [String: Set<UUID>] = [:]
        for planURL in plans {
            let path = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
            if let doc = try? readDocument(planURL) {
                planIDsByPath[path] = Set(doc.packages.compactMap(\.id))
            }
        }

        var seenUUIDs = Set<UUID>()
        for pkg in notebookDoc.packages {
            if let id = pkg.id, !seenUUIDs.insert(id).inserted {
                issues.append(ConsistencyIssue(
                    kind: .duplicateUUID,
                    title: pkg.title.isEmpty ? "空标题" : pkg.title,
                    detail: "随堂笔记中存在重复 UUID：\(id.uuidString)"
                ))
            }
            if let src = pkg.source {
                if let validIDs = planIDsByPath[src.path], validIDs.contains(src.id) {
                    continue
                }
                issues.append(ConsistencyIssue(
                    kind: .orphanPackage,
                    title: pkg.title.isEmpty ? "空标题" : pkg.title,
                    detail: "引用的母本 \(src.path) (\(src.id.uuidString)) 不存在"
                ))
            }
        }

        let checklistURL = try completionChecklistURL(for: student)
        if FileManager.default.fileExists(atPath: checklistURL.path),
           let (rows, _) = try? ArchiveStorage.readChecklistDocument(fileURL: checklistURL) {
            let notebookLinks = Set(notebookDoc.packages.compactMap { pkg -> String? in
                guard let src = pkg.source else { return nil }
                return "\(src.path)#\(src.id.uuidString)"
            })
            for row in rows where row.level == 3 && !row.sourceID.isEmpty {
                let key = "\(row.sourceFile)#\(row.sourceID)"
                let inNotebook = notebookLinks.contains(key)
                let markedDone = row.status == 1
                if inNotebook != markedDone {
                    issues.append(ConsistencyIssue(
                        kind: .checklistMismatch,
                        title: row.task,
                        detail: markedDone ? "清单标记已完成，但随堂笔记中不存在" : "随堂笔记已包含，但清单未标记完成"
                    ))
                }
            }
        }

        return issues
    }

    @discardableResult
    static func fixConsistency(for student: Int) throws -> Int {
        let issuesBefore = try checkConsistency(for: student)
        let notebookURL = try notebook(for: student)
        let notebookDoc = try readDocument(notebookURL)
        let plans = try lessonPlans()
        var planIDsByPath: [String: Set<UUID>] = [:]
        for planURL in plans {
            let path = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
            if let doc = try? readDocument(planURL) {
                planIDsByPath[path] = Set(doc.packages.compactMap(\.id))
                _ = try? syncLessonPlanChecklistTemplate(document: doc, planURL: planURL)
            }
        }

        var seenUUIDs = Set<UUID>()
        var rangesToRemove: [NSRange] = []
        for pkg in notebookDoc.packages {
            var shouldRemove = false
            if let id = pkg.id, !seenUUIDs.insert(id).inserted {
                shouldRemove = true
            }
            if let src = pkg.source {
                if planIDsByPath[src.path]?.contains(src.id) != true {
                    shouldRemove = true
                }
            }
            if shouldRemove {
                rangesToRemove.append(pkg.range)
            }
        }

        if !rangesToRemove.isEmpty {
            let output = NSMutableString(string: notebookDoc.source)
            for range in rangesToRemove.sorted(by: { $0.location > $1.location }) {
                output.deleteCharacters(in: range)
            }
            try writeAssignedIDs(
                Data((output as String).utf8),
                replacing: Data(notebookDoc.source.utf8),
                in: notebookURL
            )
        }

        let defaultPlan = plans.first
        try syncStudentCompletionChecklist(for: student, planURL: defaultPlan)
        return issuesBefore.count
    }

    struct ClassroomUpdateContext: Equatable {
        let plans: [URL]
        let defaultPlan: URL
        let baseline: [UUID: String]

        func prepare(notebook: TeachingMarkdownLabDocument, at url: URL) throws -> TeachingMarkdownLabDocument.Update? {
            var chapters = plans.map { ($0, TeachingMarkdownLabStorage.sourcePath(for: $0)) }
            if !plans.contains(defaultPlan) {
                chapters.append((defaultPlan, TeachingMarkdownLabStorage.sourcePath(for: defaultPlan)))
            }
            return try TeachingMarkdownLabDocument.Update.prepareClassroomUpdate(
                notebook: notebook, notebookURL: url, chapters: chapters, defaultPlan: defaultPlan,
                baseline: baseline, readPlan: TeachingMarkdownLabStorage.readDocument
            )
        }
    }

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

    static func lessonPlans() throws -> [URL] {
        let folder = try directory("教案")
        let defaultURL = folder.appendingPathComponent("示例教案.教案.MD")
        if !FileManager.default.fileExists(atPath: defaultURL.path) {
            let sample = """
            # 示例教案

            ## 第一课

            ### 例题

            求方程 $2x + 1 = 7$ 的解。

            | 项目 | 内容 |
            | --- | --- |
            | 知识点 | 一元一次方程 |

            """
            do {
                let registeredSample = try TeachingMarkdownLabDocument(source: sample).assigningMissingIDs()
                try Data(registeredSample.utf8).write(to: defaultURL, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // Another window has already created the sample.
            }
        }
        let items = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return items
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func createLessonPlan(named rawName: String) throws -> URL {
        let folder = try directory("教案")
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.lowercased().hasSuffix(".md")
            ? String(trimmed.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        let baseName = sanitizeExportFilename(stripped.isEmpty ? "新教案" : stripped)
        let finalBase = baseName.isEmpty ? "新教案" : baseName
        let url = folder.appendingPathComponent("\(finalBase).教案.MD")
        if !FileManager.default.fileExists(atPath: url.path) {
            let initial = "# \(finalBase)\n\n## 第一章\n\n"
            try Data(initial.utf8).write(to: url, options: .withoutOverwriting)
        }
        let doc = try readDocument(url)
        try syncLessonPlanChecklistTemplate(document: doc, planURL: url)
        return url
    }

    private static func reorderLessonPackage(
        _ sourceID: UUID, relativeTo targetID: UUID, in plan: URL
    ) throws {
        let baseline = try readDocument(plan)
        let moved = try baseline.movingPackage(sourceID, relativeTo: targetID)
        if baseline.source != moved.source {
            try writeAssignedIDs(Data(moved.source.utf8), replacing: Data(baseline.source.utf8), in: plan)
        }
    }

    static func moveLessonPackage(
        sourceID: UUID,
        fromPlan: URL,
        toPlan: URL,
        afterHeadingTitle: String?,
        relativeToPackage: UUID? = nil,
        student: Int
    ) throws {
        if let relativeToPackage {
            guard fromPlan.standardizedFileURL == toPlan.standardizedFileURL else {
                throw TeachingMarkdownLabDocument.DocumentError.invalidInsertion
            }
            try reorderLessonPackage(sourceID, relativeTo: relativeToPackage, in: fromPlan)
            try syncStudentCompletionChecklist(for: student, planURL: toPlan)
            return
        }
        let fromDoc = try readDocument(fromPlan)
        let (newFromSource, rawPackage) = try fromDoc.removingPackage(id: sourceID)
        let rebasedRaw = TeachingMarkdownLabDocument.rebasingInlineLinks(
            in: rawPackage,
            from: fromPlan,
            to: toPlan
        )
        let samePlan = fromPlan.standardizedFileURL == toPlan.standardizedFileURL
        let toDoc = samePlan ? try TeachingMarkdownLabDocument(source: newFromSource) : try readDocument(toPlan)
        let newToSource = try toDoc.insertingRawPackage(rebasedRaw, afterHeadingTitle: afterHeadingTitle)

        if samePlan {
            try writeAssignedIDs(Data(newToSource.utf8), replacing: Data(fromDoc.source.utf8), in: fromPlan)
        } else {
            let oldFromData = Data(fromDoc.source.utf8)
            let oldToData = Data(toDoc.source.utf8)
            let newFromData = Data(newFromSource.utf8)
            let newToData = Data(newToSource.utf8)
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(
                writingItemAt: toPlan, options: .forReplacing,
                writingItemAt: fromPlan, options: .forReplacing, error: &coordinationError
            ) { destURL, srcURL in
                result = Result {
                    guard try Data(contentsOf: destURL) == oldToData else {
                        throw TeachingCloudFileAccess.AccessError.changed(destURL.lastPathComponent)
                    }
                    guard try Data(contentsOf: srcURL) == oldFromData else {
                        throw TeachingCloudFileAccess.AccessError.changed(srcURL.lastPathComponent)
                    }
                    try newToData.write(to: destURL, options: .atomic)
                    do {
                        try newFromData.write(to: srcURL, options: .atomic)
                    } catch {
                        try oldToData.write(to: destURL, options: .atomic)
                        throw error
                    }
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw TeachingCloudFileAccess.AccessError.coordination }
            try result.get()
        }

        if !samePlan {
            let notebookURL = try notebook(for: student)
            let notebookDoc = try readDocument(notebookURL)
            let fromPath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(fromPlan))"
            let toPath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(toPlan))"
            let relinked = try notebookDoc.relinkingSource(id: sourceID, fromPath: fromPath, toPath: toPath)
            if relinked != notebookDoc.source {
                try writeAssignedIDs(Data(relinked.utf8), replacing: Data(notebookDoc.source.utf8), in: notebookURL)
            }
        }

        let updatedFromDoc = try readDocument(fromPlan)
        try syncLessonPlanChecklistTemplate(document: updatedFromDoc, planURL: fromPlan)
        if !samePlan {
            let updatedToDoc = try readDocument(toPlan)
            try syncLessonPlanChecklistTemplate(document: updatedToDoc, planURL: toPlan)
        }
        try syncStudentCompletionChecklist(for: student, planURL: toPlan)
    }

    static func lessonPlan() throws -> URL {
        let url = try directory("教案").appendingPathComponent("测试教案.教案.MD")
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
        let url = folder.appendingPathComponent("随堂笔记·学生\(student).随堂.MD")
        let namedLegacy = folder.appendingPathComponent("随堂笔记·学生\(student).md")
        let legacy = FileManager.default.fileExists(atPath: namedLegacy.path) ? namedLegacy : folder.appendingPathComponent("随堂笔记.md")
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

    /// 一个文件夹才是一个教案，一个 .md 文件只是一个章。
    /// 若 chapterURL 位于 `系统/教案/<教案名>/<章>.md`，返回教案文件夹；否则返回 nil（扁平文件兼容）。
    static func lessonPlanFolder(for chapterURL: URL) -> URL? {
        guard let root = try? LessonPlanStorage.lessonPlanRootURL().standardizedFileURL else {
            return nil
        }
        let parent = chapterURL.standardizedFileURL.deletingLastPathComponent()
        if parent.path != root.path, parent.path.hasPrefix(root.path + "/") {
            return parent
        }
        return nil
    }

    static func lessonPlanName(for chapterURL: URL) -> String {
        if let folder = lessonPlanFolder(for: chapterURL) {
            return folder.lastPathComponent
        }
        return TeachingMarkdownFileName.stem(chapterURL)
    }

    static func updateDirtyLinkedPackages(
        in notebook: URL,
        plans: [URL],
        baseline: [UUID: String],
        syncChecklist: (URL) throws -> Void
    ) throws -> (count: Int, baseline: [UUID: String], document: TeachingMarkdownLabDocument) {
        let document = try readDocument(notebook)
        let snapshot = TeachingMarkdownLabDocument.Update.packageBaseline(for: document)
        let dirtyLinks = document.packages.compactMap { package -> TeachingMarkdownLabDocument.Source? in
            guard let link = package.source, snapshot[link.id] != baseline[link.id] else { return nil }
            return link
        }
        let grouped = Dictionary(grouping: dirtyLinks, by: \.path)
        guard !grouped.isEmpty else { return (0, baseline, document) }
        let plansByPath = Dictionary(grouping: plans, by: sourcePath(for:))
        let legacyPlansByPath = Dictionary(grouping: plans) { "教案/\(TeachingMarkdownFileName.legacyPlanFilename($0))" }
        let resolvedPlans = try grouped.mapValues { links -> URL in
            let path = links[0].path
            let matches = plansByPath[path] ?? legacyPlansByPath[path] ?? []
            guard matches.count == 1 else { throw TeachingMarkdownLabDocument.DocumentError.missingPackage(links[0].id) }
            return matches[0]
        }
        var synchronized = baseline
        var count = 0
        // 自动回写只使用随堂版本更新原教案，随堂笔记快照可跨章节复用。
        for (path, plan) in resolvedPlans.sorted(by: { $0.key < $1.key }) {
            let update = try TeachingMarkdownLabDocument.Update(
                notebook: document, plan: readDocument(plan), notebookURL: notebook,
                planURL: plan, baselineByID: baseline, linkedSourcePath: path
            )
            let result = try update.applying(newItems: [])
            if result.updated > 0 {
                try commitUpdate(update, notebook: result.notebook, plan: result.plan)
                count += result.updated
            }
            // Rebuild even after a prior attempt wrote the plan and failed refreshing its checklist.
            try syncChecklist(plan)
            for link in grouped[path] ?? [] { synchronized[link.id] = snapshot[link.id] }
        }
        return (count, synchronized, document)
    }

    static func sourcePath(for chapterURL: URL) -> String {
        if let folder = lessonPlanFolder(for: chapterURL) {
            let stem = TeachingMarkdownFileName.stem(chapterURL)
            if stem == folder.lastPathComponent {
                return "教案/\(TeachingMarkdownFileName.legacyPlanFilename(chapterURL))"
            }
            return "教案/\(folder.lastPathComponent)/\(TeachingMarkdownFileName.legacyPlanFilename(chapterURL))"
        }
        return "教案/\(TeachingMarkdownFileName.legacyPlanFilename(chapterURL))"
    }

    static func chapterFiles(in lessonFolderURL: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: lessonFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .filter { url in
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return !isDir && url.pathExtension.lowercased() == "md"
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func lessonPlanTemplateRootURL() throws -> URL {
        let folder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent(ArchiveStorage.templateFolderName, isDirectory: true)
            .appendingPathComponent("教案模板", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func lessonPlanChecklistTemplateURL(for planURL: URL) -> URL {
        let lessonName = lessonPlanName(for: planURL)
        if let templateRoot = try? lessonPlanTemplateRootURL() {
            return templateRoot.appendingPathComponent("教案_\(lessonName)_模板.csv")
        }
        return planURL.deletingLastPathComponent()
            .appendingPathComponent(".\(lessonName)·完成清单模板.csv")
    }

    /// 按教案文件夹聚合该教案下所有 .md 章文件，生成唯一一份教案完成清单模板（存放于系统/模板/教案模板，在教案目录中不可见）。
    @discardableResult
    static func syncLessonPlanChecklistTemplate(for lessonFolderURL: URL) throws -> [ChecklistTemplateRow] {
        let chapters = chapterFiles(in: lessonFolderURL)
        let lessonName = lessonFolderURL.lastPathComponent
        var allRows: [ChecklistTemplateRow] = []
        for chapterURL in chapters {
            guard let doc = try? readDocument(chapterURL) else { continue }
            let path = sourcePath(for: chapterURL)
            allRows.append(contentsOf: doc.checklistRows(sourcePath: path, completedIDs: []))
        }
        let templateURL = try lessonPlanTemplateRootURL()
            .appendingPathComponent("教案_\(lessonName)_模板.csv")
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: templateURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "教案_\(lessonName)_模板",
            templateID: lessonName,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "workbook"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: templateURL, rows: allRows, meta: meta)

        // 清理此前误放进教案文件夹内的完成清单模板 CSV，确保教案目录干净不可见
        if let items = try? FileManager.default.contentsOfDirectory(at: lessonFolderURL, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasSuffix("·完成清单模板.csv") {
                try? FileManager.default.removeItem(at: item)
            }
        }
        return allRows
    }

    @discardableResult
    static func syncLessonPlanChecklistTemplate(
        document: TeachingMarkdownLabDocument,
        planURL: URL
    ) throws -> [ChecklistTemplateRow] {
        if let folder = lessonPlanFolder(for: planURL) {
            return try syncLessonPlanChecklistTemplate(for: folder)
        }
        let templateURL = lessonPlanChecklistTemplateURL(for: planURL)
        let path = sourcePath(for: planURL)
        let rows = document.checklistRows(sourcePath: path, completedIDs: [])
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: templateURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "\(TeachingMarkdownFileName.stem(planURL))·完成清单模板",
            templateID: planURL.lastPathComponent,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "workbook"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: templateURL, rows: rows, meta: meta)
        return rows
    }

    struct LessonPlanEditSession: Sendable {
        let sessionID: String
        let originalPlanURL: URL
        let sessionDirectoryURL: URL
        let stagedPlanURL: URL
        let stagedChecklistURL: URL
        let backupDirectoryURL: URL
        let backupPlanURL: URL
        let backupChecklistURL: URL
        let originalPlanDigest: String
        var hasStagedEdits: Bool = false
    }

    private static func lessonPlanStagingRootURL() throws -> URL {
        let workspace = try ArchiveStorage.ensureWorkspace()
        let root = workspace
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent("暂存", isDirectory: true)
            .appendingPathComponent("教案修改", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func beginLessonPlanEditSession(for planURL: URL, rawData: Data) throws -> LessonPlanEditSession {
        let sessionID = UUID().uuidString
        let sessionDir = try lessonPlanStagingRootURL().appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let stagedPlanURL = sessionDir.appendingPathComponent("plan.md")
        let stagedChecklistURL = sessionDir.appendingPathComponent("checklist.csv")
        let backupDir = sessionDir.appendingPathComponent("backup", isDirectory: true)
        let backupPlanURL = backupDir.appendingPathComponent("plan.md")
        let backupChecklistURL = backupDir.appendingPathComponent("checklist.csv")
        try rawData.write(to: stagedPlanURL, options: .atomic)
        return LessonPlanEditSession(
            sessionID: sessionID,
            originalPlanURL: planURL.standardizedFileURL,
            sessionDirectoryURL: sessionDir,
            stagedPlanURL: stagedPlanURL,
            stagedChecklistURL: stagedChecklistURL,
            backupDirectoryURL: backupDir,
            backupPlanURL: backupPlanURL,
            backupChecklistURL: backupChecklistURL,
            originalPlanDigest: TeachingCloudFileAccess.digest(rawData),
            hasStagedEdits: false
        )
    }

    static func saveStagedLessonPlan(_ data: Data, session: inout LessonPlanEditSession) throws {
        let current = try Data(contentsOf: session.stagedPlanURL)
        try writeAssignedIDs(data, replacing: current, in: session.stagedPlanURL)
        session.hasStagedEdits = true
    }

    static func commitLessonPlanEditSession(_ session: LessonPlanEditSession) throws {
        let fm = FileManager.default
        let draftData = try Data(contentsOf: session.stagedPlanURL)
        guard let draftText = String(data: draftData, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let stagedText = removingBlankLines(from: draftText)
        guard session.hasStagedEdits || stagedText != draftText else {
            try? fm.removeItem(at: session.sessionDirectoryURL)
            return
        }
        let stagedPlanData = Data(stagedText.utf8)
        if stagedPlanData != draftData {
            try stagedPlanData.write(to: session.stagedPlanURL, options: .atomic)
        }
        // 1. 生成新的完成清单到暂存文件
        let stagedDoc = try TeachingMarkdownLabDocument(source: stagedText)
        let targetChecklistURL: URL
        let checklistRows: [ChecklistTemplateRow]
        let checklistMeta: ChecklistDocumentMeta
        if let folder = lessonPlanFolder(for: session.originalPlanURL) {
            let chapters = chapterFiles(in: folder)
            let lessonName = folder.lastPathComponent
            var allRows: [ChecklistTemplateRow] = []
            for chapterURL in chapters {
                let doc: TeachingMarkdownLabDocument?
                if chapterURL.standardizedFileURL == session.originalPlanURL {
                    doc = stagedDoc
                } else {
                    doc = try? readDocument(chapterURL)
                }
                guard let doc else { continue }
                allRows.append(contentsOf: doc.checklistRows(sourcePath: sourcePath(for: chapterURL), completedIDs: []))
            }
            targetChecklistURL = try lessonPlanTemplateRootURL().appendingPathComponent("教案_\(lessonName)_模板.csv")
            let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: targetChecklistURL))?.1
            checklistMeta = existingMeta ?? ChecklistDocumentMeta(
                id: UUID().uuidString,
                title: "教案_\(lessonName)_模板",
                templateID: lessonName,
                createdAt: ISO8601DateFormatter().string(from: Date()),
                type: "workbook"
            )
            checklistRows = allRows
        } else {
            targetChecklistURL = lessonPlanChecklistTemplateURL(for: session.originalPlanURL)
            let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: targetChecklistURL))?.1
            checklistMeta = existingMeta ?? ChecklistDocumentMeta(
                id: UUID().uuidString,
                title: "\(TeachingMarkdownFileName.stem(session.originalPlanURL))·完成清单模板",
                templateID: session.originalPlanURL.lastPathComponent,
                createdAt: ISO8601DateFormatter().string(from: Date()),
                type: "workbook"
            )
            checklistRows = stagedDoc.checklistRows(sourcePath: sourcePath(for: session.originalPlanURL), completedIDs: [])
        }
        try ArchiveStorage.writeChecklistDocument(fileURL: session.stagedChecklistURL, rows: checklistRows, meta: checklistMeta)
        let stagedChecklistData = try Data(contentsOf: session.stagedChecklistURL)

        // 2. 备份原有教案与原有完成清单
        try fm.createDirectory(at: session.backupDirectoryURL, withIntermediateDirectories: true)
        let originalPlanData = try TeachingCloudFileAccess.read(session.originalPlanURL)
        try originalPlanData.write(to: session.backupPlanURL, options: .atomic)
        let hadOriginalChecklist = fm.fileExists(atPath: targetChecklistURL.path)
        if hadOriginalChecklist {
            let originalChecklistData = try Data(contentsOf: targetChecklistURL)
            try originalChecklistData.write(to: session.backupChecklistURL, options: .atomic)
        }

        // 3. 更改原教案与完成清单；失败时从备份回滚并保留备份
        do {
            try TeachingCloudFileAccess.write(
                stagedPlanData, to: session.originalPlanURL,
                expectedDigest: session.originalPlanDigest, requiresExistingFile: true
            )
            try fm.createDirectory(at: targetChecklistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try stagedChecklistData.write(to: targetChecklistURL, options: .atomic)
        } catch {
            try? originalPlanData.write(to: session.originalPlanURL, options: .atomic)
            if hadOriginalChecklist, let backupChecklistData = try? Data(contentsOf: session.backupChecklistURL) {
                try? backupChecklistData.write(to: targetChecklistURL, options: .atomic)
            }
            throw error
        }

        // 4. 确认最终落盘与暂存完全一致后，才删除备份与暂存目录
        let finalPlanDigest = TeachingCloudFileAccess.digest(try TeachingCloudFileAccess.read(session.originalPlanURL))
        let finalChecklistDigest = TeachingCloudFileAccess.digest(try Data(contentsOf: targetChecklistURL))
        guard finalPlanDigest == TeachingCloudFileAccess.digest(stagedPlanData),
              finalChecklistDigest == TeachingCloudFileAccess.digest(stagedChecklistData) else {
            throw NSError(domain: "LessonPlanEditSession", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "教案或完成清单提交校验未通过，已保留备份。"
            ])
        }
        try? fm.removeItem(at: session.sessionDirectoryURL)
    }

    static func discardLessonPlanEditSession(_ session: LessonPlanEditSession) {
        try? FileManager.default.removeItem(at: session.sessionDirectoryURL)
    }

    /// 清理纯空行和只有标号的行，保留已登记题包身份、代码和块级公式。
    static func removingBlankLines(from text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var inFence = false
        var fenceChar: Character = "`"
        var fenceLength = 0
        var inMathBlock = false
        var mathEndMarker = "$$"
        var syntax: NormalMarkdownSyntax.Snapshot?

        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, _, lineRange, _ in
            guard let line else { return }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inMathBlock {
                if !inFence, let first = trimmed.first, (first == "`" || first == "~") {
                    let count = trimmed.prefix { $0 == first }.count
                    if count >= 3 {
                        inFence = true
                        fenceChar = first
                        fenceLength = count
                        result.append(contentsOf: text[lineRange])
                        return
                    }
                } else if inFence, let first = trimmed.first, first == fenceChar {
                    let count = trimmed.prefix { $0 == first }.count
                    if count >= fenceLength && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                        inFence = false
                        result.append(contentsOf: text[lineRange])
                        return
                    }
                }
            }
            if !inFence {
                if !inMathBlock {
                    if trimmed == "$$" {
                        inMathBlock = true
                        mathEndMarker = "$$"
                        result.append(contentsOf: text[lineRange])
                        return
                    } else if trimmed == "\\[" {
                        inMathBlock = true
                        mathEndMarker = "\\]"
                        result.append(contentsOf: text[lineRange])
                        return
                    }
                } else if trimmed == mathEndMarker {
                    inMathBlock = false
                    result.append(contentsOf: text[lineRange])
                    return
                }
            }
            if !inFence && !inMathBlock {
                if trimmed.isEmpty { return }
                if trimmed.wholeMatch(of: #/(?:#{1,6}(?:[ \t]+#+)?|[-+*]|[0-9]{1,9}[.)])/#) != nil {
                    let indentation = line.prefix { $0 == " " || $0 == "\t" }
                    if indentation.count >= 4 || indentation.contains("\t") {
                        if syntax == nil { syntax = NormalMarkdownSyntax.parse(text) }
                        let markerOffset = lineRange.lowerBound.utf16Offset(in: text) + indentation.utf16.count
                        if syntax?.isLiteral(at: markerOffset) == true {
                            result.append(contentsOf: text[lineRange])
                            return
                        }
                    }
                    // 已登记 H3 的下一行是身份注释，不能让注释失去所属标题。
                    let nextLine = text[lineRange.upperBound...].prefix(while: { !$0.isNewline })
                    let hasPackageIdentity = trimmed.prefix(while: { $0 == "#" }).count == 3
                        && nextLine.trimmingCharacters(in: .whitespaces).hasPrefix("<!-- ateaching-h3:")
                    if !hasPackageIdentity { return }
                }
            }
            result.append(contentsOf: text[lineRange])
        }
        return result
    }

    /// 下课时将随堂笔记中未入库的新包自动收集到「系统/教案/上课收集/上课收集.教案.MD」。
    @discardableResult
    static func collectUnupdatedNewPackages(
        in notebookURL: URL,
        plans: [URL],
        defaultPlan: URL?,
        baseline: [UUID: String],
        document: TeachingMarkdownLabDocument? = nil
    ) throws -> Int {
        let notebookDoc = try document ?? readDocument(notebookURL)
        let fallbackPlan = defaultPlan ?? plans.first
        let collectionFolder = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent(ArchiveStorage.teachingPlanFolderName, isDirectory: true)
            .appendingPathComponent("上课收集", isDirectory: true)
        let collectionURL = collectionFolder.appendingPathComponent("上课收集.教案.MD")
        let effectiveDefault = fallbackPlan ?? collectionURL
        let context = ClassroomUpdateContext(plans: plans, defaultPlan: effectiveDefault, baseline: baseline)
        guard let update = try context.prepare(notebook: notebookDoc, at: notebookURL) else { return 0 }
        let newIDs = Set(update.items.filter(\.isNew).map(\.id))
        guard !newIDs.isEmpty else { return 0 }

        try FileManager.default.createDirectory(at: collectionFolder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: collectionURL.path) {
            try Data("# 上课收集\n".utf8).write(to: collectionURL, options: .atomic)
        }
        let targetPlanDoc = try readDocument(collectionURL)
        let result = try update.applying(
            newItems: newIDs,
            targetPlan: targetPlanDoc,
            targetPlanURL: collectionURL,
            targetLinkedSourcePath: sourcePath(for: collectionURL)
        )
        try commitUpdate(update, notebook: result.notebook, plan: result.plan)
        if result.targetPlan != targetPlanDoc.source {
            try writeAssignedIDs(
                Data(result.targetPlan.utf8),
                replacing: Data(targetPlanDoc.source.utf8),
                in: collectionURL
            )
        }
        let updatedCollection = try TeachingMarkdownLabDocument(source: result.targetPlan)
        _ = try? syncLessonPlanChecklistTemplate(document: updatedCollection, planURL: collectionURL)
        return result.inserted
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
        return folder.appendingPathComponent("上课信息·\(stamp).表格.MD")
    }

    @discardableResult
    static func ensureTodayClassInfo(for student: Int, on date: Date = Date()) throws -> URL {
        let url = try todayClassInfoURL(for: student, on: date)
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let stem = TeachingMarkdownFileName.stem(url)
        let legacy = directory.appendingPathComponent(stem + ".md")
        if FileManager.default.fileExists(atPath: legacy.path) {
            try TeachingSingleListMigration.copyLegacyReflection(legacy, to: url)
        } else {
            let rows = [SingleListDocumentRow(id: UUID().uuidString, keyName: "课程内容", content: "")]
            let meta = SingleListDocumentMeta(id: UUID().uuidString, title: stem, templateID: "",
                                              createdAt: ISO8601DateFormatter().string(from: date), type: "singlelist")
            try ArchiveStorage.writeSingleListDocument(fileURL: url, rows: rows, meta: meta)
        }
        return url
    }

    static func appendTitlesToTodayClassInfo(_ titles: [String], for student: Int) throws {
        guard !titles.isEmpty else { return }
        let url = try ensureTodayClassInfo(for: student)
        let (existingRows, meta) = try ArchiveStorage.readSingleListDocument(fileURL: url)
        var rows = existingRows
        guard let index = rows.firstIndex(where: { $0.keyName == "课程内容" }) else { return }
        rows[index].content = TeachingCourseWorkflowService.appendedClassInfoContent(
            existing: rows[index].content, titles: titles
        )
        try ArchiveStorage.writeSingleListDocument(fileURL: url, rows: rows, meta: meta)
    }

    static func syncStudentCompletionChecklist(for student: Int, planURL explicitPlanURL: URL? = nil) throws {
        let notebookURL = try notebook(for: student)
        let planURL = try explicitPlanURL ?? lessonPlan()
        let sourcePath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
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

    /// Export into the selected student's sync folder using the NodeMarkdown layout.
    @MainActor
    static func exportClassroomOutputs(
        source: String,
        notebookURL: URL,
        style: MarkdownDocumentStyle,
        student: TeachingStudentItem,
        diagnostic: TeachingClassEndDiagnostic
    ) async throws -> Int {
        let syncPath = try await Task.detached(priority: .utility) {
            diagnostic.stage("读取学生绑定目录")
            let profile = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id)
            guard let path = profile?.syncBaseFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty else {
                throw NSError(domain: "TeachingMarkdownClassroomExport", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "请先在学生设置中选择同步文件夹，再下课导出。"
                ])
            }
            diagnostic.note("绑定目录：\(path)")
            diagnostic.note("文稿 UTF-16 长度：\(source.utf16.count)")
            return path
        }.value
        let baseURL = notebookURL.deletingLastPathComponent()
        diagnostic.stage("解析按天拆分")
        let sections = await Task.detached(priority: .utility) {
            classroomPDFSections(source, defaultTitle: TeachingMarkdownFileName.stem(notebookURL))
        }.value
        diagnostic.note("按天份数：\(sections.count)")
        let qualityPreset = TeachingPDFSettingsStore.load().qualityPreset
        let styleData = (try? JSONSerialization.data(
            withJSONObject: style.immersiveWebStyleArguments(dark: false),
            options: [.sortedKeys]
        )) ?? Data()
        let styleFingerprint = SHA256.hash(data: styleData).map { String(format: "%02x", $0) }.joined()
        let sectionPlans: [(index: Int, fileName: String, content: String, hash: String)] = sections.enumerated().map { index, section in
            let safeTitle = sanitizeExportFilename(section.title)
            let prefix = String(format: "%02d-%@", index + 1, safeTitle.isEmpty ? "第\(index + 1)部分" : safeTitle)
            let fileName = "\(prefix).PDF"
            let payload = Data("v6-vector-\(qualityPreset.rawValue)|\(styleFingerprint)|\(section.content)".utf8)
            let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
            return (index + 1, fileName, section.content, hash)
        }
        let fullPDFHash = SHA256.hash(
            data: Data("v6-vector-full-pdf-\(qualityPreset.rawValue)|\(styleFingerprint)|\(source)".utf8)
        ).map { String(format: "%02x", $0) }.joined()
        let fullHTMLHash = SHA256.hash(
            data: Data("v4-immersive-html-fonts|\(styleFingerprint)|\(source)".utf8)
        ).map { String(format: "%02x", $0) }.joined()
        var reusableNames: Set<String> = []
        var fullPDFReusable = false
        var fullHTMLReusable = false
        try? await writeClassroomExport(to: syncPath, studentName: student.name, diagnostic: diagnostic) { target in
            let fm = FileManager.default
            let oldManifest = TeachingCourseWorkflowService.readNotebookSplitManifest(at: target.split)
            var matched: Set<String> = []
            for plan in sectionPlans {
                let url = target.split.appendingPathComponent(plan.fileName)
                guard oldManifest[plan.fileName] == plan.hash,
                      let attrs = try? fm.attributesOfItem(atPath: url.path),
                      let size = (attrs[.size] as? NSNumber)?.int64Value,
                      size > 0 else {
                    continue
                }
                matched.insert(plan.fileName)
            }
            reusableNames = matched
            if matched.count == sectionPlans.count,
               oldManifest["__full_pdf__"] == fullPDFHash,
               let attrs = try? fm.attributesOfItem(atPath: target.pdf.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value,
               size > 0 {
                fullPDFReusable = true
            }
            if oldManifest["__full_html__"] == fullHTMLHash,
               let attrs = try? fm.attributesOfItem(atPath: target.html.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value,
               size > 0 {
                fullHTMLReusable = true
            }
        }
        diagnostic.note("按天增量（\(qualityPreset.title)）：跳过 \(reusableNames.count)/\(sectionPlans.count) 份，需重导 \(sectionPlans.count - reusableNames.count) 份｜整份 PDF：\(fullPDFReusable ? "跳过" : "重拼")｜整份 HTML：\(fullHTMLReusable ? "跳过" : "重导")")
        if reusableNames.count == sectionPlans.count && fullPDFReusable && fullHTMLReusable {
            return sectionPlans.count
        }
        var updatedFiles: [TeachingNotebookExportFile] = []
        var newManifest: [String: String] = [
            "__full_pdf__": fullPDFHash,
            "__full_html__": fullHTMLHash
        ]
        for plan in sectionPlans {
            newManifest[plan.fileName] = plan.hash
            if reusableNames.contains(plan.fileName) {
                continue
            }
            let sectionPDF = try await (MarkdownExportRenderer.renderLesson(
                source: plan.content, style: style, baseURL: baseURL, lightweight: true
            ) {
                diagnostic.stage("按天 PDF \(plan.index)/\(sectionPlans.count) / \($0)")
            }).pdf
            diagnostic.note("按天 PDF \(plan.index)：\(sectionPDF.count) 字节")
            guard sectionPDF.starts(with: Data("%PDF-".utf8)) else { throw CocoaError(.fileWriteUnknown) }
            updatedFiles.append(TeachingNotebookExportFile(fileName: plan.fileName, data: sectionPDF))
        }
        let splitUpdates = updatedFiles
        let orderedFileNames = sectionPlans.map(\.fileName)
        let expectedFileNames = Set(orderedFileNames)
        let finalManifest = newManifest
        let html: Data?
        if fullHTMLReusable {
            html = nil
        } else {
            html = try await MarkdownExportRenderer.renderLessonHTML(
                source: source, style: style, baseURL: baseURL, lightweight: true, htmlTitle: "随堂笔记·\(student.name)"
            ) {
                diagnostic.stage("整份 HTML / \($0)")
            }
        }
        let shouldRebuildFullPDF = !fullPDFReusable || !splitUpdates.isEmpty
        diagnostic.stage("访问学生同步目录")
        try await writeClassroomExport(to: syncPath, studentName: student.name, diagnostic: diagnostic) { target in
            diagnostic.note("实际导出目录：\(target.folder.path)")
            diagnostic.stage("写入按天 PDF")
            try TeachingCourseWorkflowService.updateNotebookSplitExport(
                at: target.split,
                updatedFiles: splitUpdates,
                expectedFileNames: expectedFileNames,
                manifest: finalManifest
            )
            if shouldRebuildFullPDF {
                diagnostic.stage("拼合整份 PDF")
                let mergedPDF = try TeachingCourseWorkflowService.mergeNotebookSplitPDFs(
                    at: target.split,
                    orderedFileNames: orderedFileNames
                )
                diagnostic.note("整份 PDF：\(mergedPDF.count) 字节")
                diagnostic.stage("写入整份 PDF")
                try TeachingCoursePDFExporter.writeNotebookPDFData(
                    sourceFileURL: notebookURL, destinationURL: target.pdf, pdfData: mergedPDF
                )
            }
            if let html {
                diagnostic.stage("写入 HTML")
                try html.write(to: target.html, options: .atomic)
                diagnostic.note("HTML：\(html.count) 字节")
            }
        }
        return sectionPlans.count
    }

    @MainActor
    private static func writeClassroomExport(
        to syncPath: String, studentName: String, diagnostic: TeachingClassEndDiagnostic,
        _ operation: @escaping @Sendable (TeachingNotebookExportDestination) throws -> Void
    ) async throws {
        let write: @Sendable () throws -> Void = {
            try TeachingSecurityScopedAccess.withWritableAccess(toPath: syncPath) { folder in
                try operation(TeachingNotebookExportDestination(syncFolder: folder, studentName: studentName))
            }
        }
        do {
            return try await Task.detached(priority: .utility, operation: write).value
        } catch {
            #if os(macOS)
            guard TeachingSecurityScopedAccess.isPermissionError(error) else { throw error }
            diagnostic.stage("等待授权同步目录")
            try TeachingSecurityScopedAccess.authorizeStudentFolder(
                URL(fileURLWithPath: TeachingSecurityScopedAccess.canonicalPath(syncPath), isDirectory: true),
                actionDescription: "下课自动导出"
            )
            return try await Task.detached(priority: .utility, operation: write).value
            #else
            throw error
            #endif
        }
    }

    private static func classroomPDFSections(_ source: String, defaultTitle: String) -> [(title: String, content: String)] {
        let syntax = NormalMarkdownSyntax.parse(source)
        let topLevel = Dictionary(uniqueKeysWithValues: syntax.units.lazy.filter { $0.kind == .heading }
            .map { ($0.range.location, $0.range) })
        let headings = syntax.headings.compactMap { heading -> (title: String, range: NSRange)? in
            guard heading.level == 1, let range = topLevel[heading.offset] else { return nil }
            return (heading.title, range)
        }
        guard let first = headings.first else { return [(defaultTitle, source)] }
        let text = source as NSString
        var sections: [(title: String, content: String)] = []
        let introduction = text.substring(to: first.range.location)
        if !introduction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append((defaultTitle, introduction))
        }
        for (index, heading) in headings.enumerated() {
            let end = index + 1 < headings.count ? headings[index + 1].range.location : text.length
            let bodyStart = NSMaxRange(heading.range)
            let body = text.substring(with: NSRange(location: bodyStart, length: end - bodyStart))
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let start = heading.range.location
            let content = text.substring(with: NSRange(location: start, length: end - start))
            sections.append((heading.title, content))
        }
        return sections.isEmpty ? [(defaultTitle, source)] : sections
    }

    /// Exports full PDF, full HTML, and per-H1 (daily) split PDF & HTML files on class finish.
    @MainActor
    static func exportLessonOutputs(
        source: String,
        notebookURL: URL,
        style: MarkdownDocumentStyle
    ) async throws -> (pdfURL: URL, htmlURL: URL, splitCount: Int) {
        let baseURL = notebookURL.deletingLastPathComponent()
        let (pdfData, htmlData) = try await MarkdownExportRenderer.renderLesson(
            source: source, style: style, baseURL: baseURL, htmlTitle: TeachingMarkdownFileName.stem(notebookURL)
        )
        guard let html = htmlData, pdfData.starts(with: Data("%PDF-".utf8)) else { throw CocoaError(.fileWriteUnknown) }
        let pdfURL = notebookURL.deletingLastPathComponent().appendingPathComponent(TeachingMarkdownFileName.stem(notebookURL) + ".pdf")
        try pdfData.write(to: pdfURL, options: .atomic)

        let htmlURL = notebookURL.deletingLastPathComponent().appendingPathComponent(TeachingMarkdownFileName.stem(notebookURL) + ".html")
        try html.write(to: htmlURL, options: .atomic)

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
            let (sectionPDF, sectionHTML) = try await MarkdownExportRenderer.renderLesson(
                source: section.content, style: style, baseURL: baseURL, htmlTitle: section.title
            )
            if sectionPDF.starts(with: Data("%PDF-".utf8)) {
                try sectionPDF.write(to: splitFolder.appendingPathComponent("\(prefix).pdf"), options: .atomic)
            }
            if let sectionHTML {
                try sectionHTML.write(to: splitFolder.appendingPathComponent("\(prefix).html"), options: .atomic)
            }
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
        let sourcePath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
        let planDoc = try readDocument(planURL)
        let notebookDoc = try readDocument(notebookURL)

        let templateRows = try syncLessonPlanChecklistTemplate(document: planDoc, planURL: planURL)

        let (rebuiltDoc, updatedCount, removedCount) = try notebookDoc.rebuildingFromPlan(planDoc, sourcePath: sourcePath)
        let notebookSource = addingTodayDateHeading(to: rebuiltDoc.source)
        if notebookSource != notebookDoc.source {
            try writeAssignedIDs(
                Data(notebookSource.utf8),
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

        let classInfoCreated = try createClassInfo && !FileManager.default.fileExists(atPath: todayClassInfoURL(for: student).path)
        if createClassInfo { try ensureTodayClassInfo(for: student) }

        return (notebookURL, updatedCount, removedCount, completedUUIDs.count, classInfoCreated)
    }

    /// 刚上课时参考 NodeMarkdown 规则自动追加当天日期 H1（格式 `yyMMdd`，整篇唯一不重复）。
    private static func addingTodayDateHeading(to current: String, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyMMdd"
        let dateText = formatter.string(from: date)
        let lines = current.components(separatedBy: "\n")
        let alreadyExists = lines.contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("# ") else { return false }
            return trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces) == dateText
        }
        guard !alreadyExists else { return current }
        let trimmedEnd = current.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return trimmedEnd.isEmpty ? "# \(dateText)\n" : "\(trimmedEnd)\n# \(dateText)\n"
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


nonisolated final class TeachingClassEndDiagnostic: @unchecked Sendable {
    private static let reportQueue = DispatchQueue(label: "ATeaching.class-end-diagnostic", qos: .utility)
    private let lock = NSLock()
    private let clock = ContinuousClock()
    private let started = ContinuousClock.now
    private let timestamp = ISO8601DateFormatter().string(from: Date())
    private let notebook: URL
    private var currentStage: (name: String, start: ContinuousClock.Instant)?
    private var summaryEntries: [String] = []
    private var entries: [String] = []

    init(notebook: URL) {
        self.notebook = notebook
    }

    func stage(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock.now
        completeStage(at: now)
        currentStage = (name, now)
        append("开始：\(name)", at: now)
        write(result: "进行中", mirror: entries.count == 1)
    }

    func note(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock.now
        append(message, at: now)
        appendSummary(message, at: now)
        write(result: "进行中")
    }

    func finish(error: Error? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock.now
        completeStage(at: now, failure: error != nil)
        currentStage = nil
        if let error {
            var failures = [error as NSError]
            while !failures.isEmpty {
                let failure = failures.removeFirst()
                append("\(failure.domain) (\(failure.code))：\(failure.localizedDescription)", at: now)
                if let path = failure.userInfo[NSFilePathErrorKey] as? String { append("出错路径：\(path)", at: now) }
                if let attempts = failure.userInfo["BookmarkAttempts"] as? [String] {
                    for attempt in attempts { append(attempt, at: now) }
                }
                if let causes = failure.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] { failures += causes }
                if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError { failures.append(cause) }
            }
        }
        write(result: error == nil ? "完成" : "失败", mirror: true)
    }

    private func completeStage(at now: ContinuousClock.Instant, failure: Bool = false) {
        guard let stage = currentStage else { return }
        let elapsed = seconds(stage.start.duration(to: now))
        let line = "\(failure ? "失败" : "结束")：\(stage.name)（\(elapsed) 秒）"
        append(line, at: now)
        if failure || isSummaryStage(stage.name) {
            appendSummary(line, at: now)
        }
    }

    private func isSummaryStage(_ name: String) -> Bool {
        if name.contains("逐页渲染高清分页 PDF") || name.contains("完成第 ") { return false }
        if name.contains("初始化沉浸式 Web 导出引擎")
            || name.contains("加载同款样式与文档内容")
            || name.contains("计算自然分页边界") {
            return false
        }
        return true
    }

    private func seconds(_ duration: Duration) -> String {
        let parts = duration.components
        return String(format: "%.3f", Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }

    private func append(_ text: String, at now: ContinuousClock.Instant) {
        entries.append("[+\(seconds(started.duration(to: now))) 秒] \(text)")
        if entries.count > 240 { entries.remove(at: 1) }
    }

    private func appendSummary(_ text: String, at now: ContinuousClock.Instant) {
        summaryEntries.append("[+\(seconds(started.duration(to: now))) 秒] \(text)")
    }

    private func write(result: String, mirror: Bool = false) {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        var lines = ["# 检测·下课", "", timestamp, "构建：\(build)", "随堂笔记：\(notebook.path)",
                     "结果：\(result)"]
        if let currentStage { lines.append("当前阶段：\(currentStage.name)") }
        var sections = lines
        if !summaryEntries.isEmpty {
            sections += ["", "## 阶段摘要"] + summaryEntries
        }
        sections += ["", "## 详细日志"] + entries
        let report = sections.joined(separator: "\n") + "\n"
        Self.reportQueue.async {
            Self.persist(report, mirror: mirror)
        }
    }

    private static func persist(_ report: String, mirror: Bool) {
        func persist(in directory: URL) throws {
            try report.write(to: directory.appendingPathComponent("检测·下课.md"), atomically: true, encoding: .utf8)
            if mirror {
                try? report.write(to: directory.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)
            }
        }
        if let workspace = try? ArchiveStorage.ensureWorkspace(), (try? persist(in: workspace)) != nil { return }
        let manager = FileManager.default
        guard let fallback = try? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true).appendingPathComponent("ATeaching") else {
            return
        }
        try? manager.createDirectory(at: fallback, withIntermediateDirectories: true)
        try? persist(in: fallback)
    }
}

final class TeachingClassStartDiagnostic: @unchecked Sendable {
    private static let reportQueue = DispatchQueue(label: "ATeaching.classStartDiagnostic", qos: .utility)
    private static let activeLock = NSLock()
    private static var activeInstance: TeachingClassStartDiagnostic?

    static func recordActive(_ name: String) {
        activeLock.lock()
        let instance = activeInstance
        activeLock.unlock()
        guard let instance, Date().timeIntervalSince(instance.startedAt) < 180 else { return }
        instance.step(name)
    }

    private let lock = NSLock()
    private let studentName: String
    private let createClassInfo: Bool
    private let startedAt = Date()
    private let timestamp = ISO8601DateFormatter().string(from: Date())
    private var entries: [String] = []
    private var currentStep = "初始化"

    init(studentName: String, createClassInfo: Bool) {
        self.studentName = studentName
        self.createClassInfo = createClassInfo
        Self.activeLock.lock()
        Self.activeInstance = self
        Self.activeLock.unlock()
    }

    func step(_ name: String) {
        lock.lock()
        let elapsed = String(format: "%.3f", Date().timeIntervalSince(startedAt))
        currentStep = name
        entries.append("[+\(elapsed) 秒] \(name)")
        let report = buildReport(result: "进行中")
        lock.unlock()
        Self.reportQueue.async { Self.persist(report) }
    }

    func finish(_ result: String) {
        lock.lock()
        let elapsed = String(format: "%.3f", Date().timeIntervalSince(startedAt))
        entries.append("[+\(elapsed) 秒] 结束：\(result)")
        let report = buildReport(result: result)
        lock.unlock()
        Self.reportQueue.async { Self.persist(report) }
    }

    private func buildReport(result: String) -> String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        let header = [
            "# 检测·上课",
            "",
            timestamp,
            "构建：\(build)",
            "学生：\(studentName)",
            "模式：\(createClassInfo ? "开课" : "随堂笔记")",
            "结果：\(result)",
            "当前步骤：\(currentStep)"
        ]
        return (header + [""] + entries).joined(separator: "\n") + "\n"
    }

    private static func persist(_ report: String) {
        if let workspace = try? ArchiveStorage.ensureWorkspace(),
           (try? report.write(to: workspace.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)) != nil {
            return
        }
        let manager = FileManager.default
        guard let fallback = try? manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true).appendingPathComponent("ATeaching") else {
            return
        }
        try? manager.createDirectory(at: fallback, withIntermediateDirectories: true)
        try? report.write(to: fallback.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)
    }
}

// MARK: - Folder-Level Transaction Lock

actor TeachingMarkdownFolderLock {
    static let shared = TeachingMarkdownFolderLock()
    private var activeKeys = Set<String>()
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func withLock<T>(folderURL: URL, operation: () throws -> T) async rethrows -> T {
        let key = folderURL.standardizedFileURL.path
        while activeKeys.contains(key) {
            await withCheckedContinuation { continuation in
                waiters[key, default: []].append(continuation)
            }
        }
        activeKeys.insert(key)
        defer {
            activeKeys.remove(key)
            if var queue = waiters[key], !queue.isEmpty {
                let next = queue.removeFirst()
                waiters[key] = queue.isEmpty ? nil : queue
                next.resume()
            }
        }
        return try operation()
    }
}

// MARK: - Real Student Storage Extensions

extension TeachingMarkdownLabStorage {
    nonisolated static func realStudentFolder(for student: TeachingStudentItem) throws -> URL {
        let folder = try ArchiveStorage.ensureArchiveRoot()
            .appendingPathComponent("学生", isDirectory: true)
            .appendingPathComponent(student.name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func realLessonPlans() throws -> [URL] {
        guard let root = try? LessonPlanStorage.lessonPlanRootURL(),
              let items = try? FileManager.default.contentsOfDirectory(
                  at: root,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        var chapters: [URL] = []
        for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                chapters.append(contentsOf: chapterFiles(in: item))
            } else if item.pathExtension.lowercased() == "md" {
                chapters.append(item)
            }
        }
        return chapters
    }

    nonisolated static func notebook(in folder: URL, studentName: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try TeachingSingleListMigration.adoptNotebookIfNeeded(in: folder, studentName: studentName)
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try Data("# \(studentName) 随堂笔记\n\n".utf8).write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // Already created.
            }
        }
        return url
    }

    nonisolated static func completionChecklistURL(in folder: URL, studentName: String, planURL: URL? = nil) -> URL {
        if let planURL {
            let lessonName = lessonPlanName(for: planURL)
            return folder.appendingPathComponent("教案_\(lessonName)_完成情况_\(studentName).csv")
        }
        return folder.appendingPathComponent("完成情况清单·\(studentName).csv")
    }

    nonisolated static func syncStudentCompletionChecklist(in folder: URL, studentName: String, planURL: URL) throws {
        let notebookURL = try notebook(in: folder, studentName: studentName)
        let planDoc = try readDocument(planURL)
        let notebookDoc = try readDocument(notebookURL)
        let templateRows = try syncLessonPlanChecklistTemplate(document: planDoc, planURL: planURL)
        let lessonName = lessonPlanName(for: planURL)
        let completedUUIDs = Set(notebookDoc.packages.compactMap { $0.source?.id.uuidString })
        let completionRows = templateRows.map { row -> ChecklistTemplateRow in
            var next = row
            if row.level == 3, !row.sourceID.isEmpty {
                next.status = completedUUIDs.contains(row.sourceID) ? 1 : 0
            } else {
                next.status = 0
            }
            return next
        }
        let checklistURL = completionChecklistURL(in: folder, studentName: studentName, planURL: planURL)
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: checklistURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "教案_\(lessonName)_完成情况_\(studentName)",
            templateID: lessonName,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "tablelist"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: checklistURL, rows: completionRows, meta: meta)
    }

    static func prepareForTeaching(
        in folder: URL,
        studentName: String,
        planURL: URL
    ) throws -> (notebook: URL, updatedCount: Int, removedCount: Int, completedCount: Int, baseline: [UUID: String]) {
        let notebookURL = try notebook(in: folder, studentName: studentName)
        let sourcePath = TeachingMarkdownLabStorage.sourcePath(for: planURL)
        let planDoc = try readDocument(planURL)
        let notebookDoc = try readDocument(notebookURL)

        let templateRows = try syncLessonPlanChecklistTemplate(document: planDoc, planURL: planURL)

        let (rebuiltDoc, updatedCount, removedCount) = try notebookDoc.rebuildingFromPlan(planDoc, sourcePath: sourcePath)
        let notebookSource = addingTodayDateHeading(to: rebuiltDoc.source)
        if notebookSource != notebookDoc.source {
            try writeAssignedIDs(
                Data(notebookSource.utf8),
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
        let checklistURL = completionChecklistURL(in: folder, studentName: studentName, planURL: planURL)
        let lessonName = lessonPlanName(for: planURL)
        let existingMeta = (try? ArchiveStorage.readChecklistDocument(fileURL: checklistURL))?.1
        let meta = existingMeta ?? ChecklistDocumentMeta(
            id: UUID().uuidString,
            title: "教案_\(lessonName)_完成情况_\(studentName)",
            templateID: lessonName,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            type: "tablelist"
        )
        try ArchiveStorage.writeChecklistDocument(fileURL: checklistURL, rows: completionRows, meta: meta)

        let finalDocument = notebookSource == rebuiltDoc.source ? rebuiltDoc : try TeachingMarkdownLabDocument(source: notebookSource)
        let baseline = TeachingMarkdownLabDocument.Update.packageBaseline(for: finalDocument)
        return (notebookURL, updatedCount, removedCount, completedUUIDs.count, baseline)
    }

    static func studentFiles(in folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let items = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return items.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    static func checkConsistency(in folder: URL, studentName: String, plans: [URL]) throws -> [ConsistencyIssue] {
        var issues: [ConsistencyIssue] = []
        let notebookURL = try notebook(in: folder, studentName: studentName)
        let notebookDoc = try readDocument(notebookURL)
        var planIDsByPath: [String: Set<UUID>] = [:]
        for planURL in plans {
            let path = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
            if let doc = try? readDocument(planURL) {
                planIDsByPath[path] = Set(doc.packages.compactMap(\.id))
            }
        }

        var seenUUIDs = Set<UUID>()
        for pkg in notebookDoc.packages {
            if let id = pkg.id, !seenUUIDs.insert(id).inserted {
                issues.append(ConsistencyIssue(
                    kind: .duplicateUUID,
                    title: pkg.title.isEmpty ? "空标题" : pkg.title,
                    detail: "随堂笔记中存在重复 UUID：\(id.uuidString)"
                ))
            }
            if let src = pkg.source {
                if let validIDs = planIDsByPath[src.path], validIDs.contains(src.id) {
                    continue
                }
                issues.append(ConsistencyIssue(
                    kind: .orphanPackage,
                    title: pkg.title.isEmpty ? "空标题" : pkg.title,
                    detail: "引用的母本 \(src.path) (\(src.id.uuidString)) 不存在"
                ))
            }
        }

        let checklistURL = completionChecklistURL(in: folder, studentName: studentName)
        if FileManager.default.fileExists(atPath: checklistURL.path),
           let (rows, _) = try? ArchiveStorage.readChecklistDocument(fileURL: checklistURL) {
            let notebookLinks = Set(notebookDoc.packages.compactMap { pkg -> String? in
                guard let src = pkg.source else { return nil }
                return "\(src.path)#\(src.id.uuidString)"
            })
            for row in rows where row.level == 3 && !row.sourceID.isEmpty {
                let key = "\(row.sourceFile)#\(row.sourceID)"
                let inNotebook = notebookLinks.contains(key)
                let markedDone = row.status == 1
                if inNotebook != markedDone {
                    issues.append(ConsistencyIssue(
                        kind: .checklistMismatch,
                        title: row.task,
                        detail: markedDone ? "清单标记已完成，但随堂笔记中不存在" : "随堂笔记已包含，但清单未标记完成"
                    ))
                }
            }
        }

        return issues
    }

    @discardableResult
    static func fixConsistency(in folder: URL, studentName: String, plans: [URL]) throws -> Int {
        let issuesBefore = try checkConsistency(in: folder, studentName: studentName, plans: plans)
        let notebookURL = try notebook(in: folder, studentName: studentName)
        let notebookDoc = try readDocument(notebookURL)
        var planIDsByPath: [String: Set<UUID>] = [:]
        for planURL in plans {
            let path = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(planURL))"
            if let doc = try? readDocument(planURL) {
                planIDsByPath[path] = Set(doc.packages.compactMap(\.id))
                _ = try? syncLessonPlanChecklistTemplate(document: doc, planURL: planURL)
            }
        }

        var seenUUIDs = Set<UUID>()
        var rangesToRemove: [NSRange] = []
        for pkg in notebookDoc.packages {
            var shouldRemove = false
            if let id = pkg.id, !seenUUIDs.insert(id).inserted {
                shouldRemove = true
            }
            if let src = pkg.source {
                if planIDsByPath[src.path]?.contains(src.id) != true {
                    shouldRemove = true
                }
            }
            if shouldRemove {
                rangesToRemove.append(pkg.range)
            }
        }

        if !rangesToRemove.isEmpty {
            let output = NSMutableString(string: notebookDoc.source)
            for range in rangesToRemove.sorted(by: { $0.location > $1.location }) {
                output.deleteCharacters(in: range)
            }
            try writeAssignedIDs(
                Data((output as String).utf8),
                replacing: Data(notebookDoc.source.utf8),
                in: notebookURL
            )
        }

        if let defaultPlan = plans.first {
            try syncStudentCompletionChecklist(in: folder, studentName: studentName, planURL: defaultPlan)
        }
        return issuesBefore.count
    }

    static func moveLessonPackage(
        sourceID: UUID,
        fromPlan: URL,
        toPlan: URL,
        afterHeadingTitle: String?,
        relativeToPackage: UUID? = nil,
        studentFolder: URL,
        studentName: String
    ) throws {
        if let relativeToPackage {
            guard fromPlan.standardizedFileURL == toPlan.standardizedFileURL else {
                throw TeachingMarkdownLabDocument.DocumentError.invalidInsertion
            }
            try reorderLessonPackage(sourceID, relativeTo: relativeToPackage, in: fromPlan)
            try syncStudentCompletionChecklist(in: studentFolder, studentName: studentName, planURL: toPlan)
            return
        }
        let fromDoc = try readDocument(fromPlan)
        let (newFromSource, rawPackage) = try fromDoc.removingPackage(id: sourceID)
        let rebasedRaw = TeachingMarkdownLabDocument.rebasingInlineLinks(
            in: rawPackage,
            from: fromPlan,
            to: toPlan
        )
        let samePlan = fromPlan.standardizedFileURL == toPlan.standardizedFileURL
        let toDoc = samePlan ? try TeachingMarkdownLabDocument(source: newFromSource) : try readDocument(toPlan)
        let newToSource = try toDoc.insertingRawPackage(rebasedRaw, afterHeadingTitle: afterHeadingTitle)

        if samePlan {
            try writeAssignedIDs(Data(newToSource.utf8), replacing: Data(fromDoc.source.utf8), in: fromPlan)
        } else {
            let oldFromData = Data(fromDoc.source.utf8)
            let oldToData = Data(toDoc.source.utf8)
            let newFromData = Data(newFromSource.utf8)
            let newToData = Data(newToSource.utf8)
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(
                writingItemAt: toPlan, options: .forReplacing,
                writingItemAt: fromPlan, options: .forReplacing, error: &coordinationError
            ) { destURL, srcURL in
                result = Result {
                    guard try Data(contentsOf: destURL) == oldToData else {
                        throw TeachingCloudFileAccess.AccessError.changed(destURL.lastPathComponent)
                    }
                    guard try Data(contentsOf: srcURL) == oldFromData else {
                        throw TeachingCloudFileAccess.AccessError.changed(srcURL.lastPathComponent)
                    }
                    try newToData.write(to: destURL, options: .atomic)
                    do {
                        try newFromData.write(to: srcURL, options: .atomic)
                    } catch {
                        try oldToData.write(to: destURL, options: .atomic)
                        throw error
                    }
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw TeachingCloudFileAccess.AccessError.coordination }
            try result.get()
        }

        if !samePlan {
            let notebookURL = try notebook(in: studentFolder, studentName: studentName)
            let notebookDoc = try readDocument(notebookURL)
            let fromPath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(fromPlan))"
            let toPath = "教案/\(TeachingMarkdownFileName.legacyPlanFilename(toPlan))"
            let relinked = try notebookDoc.relinkingSource(id: sourceID, fromPath: fromPath, toPath: toPath)
            if relinked != notebookDoc.source {
                try writeAssignedIDs(Data(relinked.utf8), replacing: Data(notebookDoc.source.utf8), in: notebookURL)
            }
        }

        let updatedFromDoc = try readDocument(fromPlan)
        try syncLessonPlanChecklistTemplate(document: updatedFromDoc, planURL: fromPlan)
        if !samePlan {
            let updatedToDoc = try readDocument(toPlan)
            try syncLessonPlanChecklistTemplate(document: updatedToDoc, planURL: toPlan)
        }
        try syncStudentCompletionChecklist(in: studentFolder, studentName: studentName, planURL: toPlan)
    }
}

// MARK: - Production Markdown Course View

struct TeachingMarkdownCourseView: View {
    private static let exportPendingStatus = "该学生上次下课仍在后台导出，请稍后再打开。"
    private static let exportStartedStatus = "随堂笔记已保存，正在后台导出。"

    let student: TeachingStudentItem
    var initialMode: TeachingCoursePageView.CourseMode = .teaching
    var isEmbedded: Bool = false
    var onClose: (() -> Void)? = nil
    var startsTeachingOnAppear = false
    var onStudentRenamed: ((UUID, String) -> Void)? = nil

    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #else
    @State private var showsClassroom = false
    #endif
    @Environment(\.colorScheme) private var systemColorScheme
    private var courseAppearancePreferences = MarkdownCourseAppearancePreferences()

    @State private var notebookURL: URL?
    @State private var currentPlanURL: URL?
    @State private var availablePlans: [URL] = []
    @State private var notebookEdit: MarkdownEditorView.SourceEdit?
    @State private var lessonSelection: CourseLessonSelection?
    @State private var lessonInsertionLine: Int?
    @State private var pendingUpdate: CourseUpdatePresentation?
    @State private var previewFileURL: URL?
    @State private var reflectionDate: Date?
    @State private var nextClassReminder: TeachingCourseWorkflowService.ClassReminder?
    @State private var reflectionCSVURL: URL?
    @State private var studentInfoCSVURL: URL?
    @State private var reflectionShowStudentInfo = false
    @State private var lastInsertBackup: (notebook: URL, previousSource: String)?
    @State private var lessonUpdateRefresh = 0
    @State private var sessionPackageBaseline: [UUID: String] = [:]
    @State private var updateStatus: String?
    @State private var errorMessage: String?
    @State private var isLoadingLessonPackages = false
    @State private var isPreparingClass = false
    @State private var classroomPreparationAttempt = 0
    @State private var isFinishing = false
    @State private var isShowingStudentSettings = false
    @State private var didApplyInitialMode = false
    @State private var studentFilesRootURL: URL?
    @State private var studentCurrentDirectoryURL: URL?
    @State private var studentFileEntries: [ArchiveEntry] = []
    @State private var renamingFile: URL?
    @State private var renameDraft = ""
    @State private var markdownNavigationTarget: MarkdownNavigationTarget?
    @State private var singleListNavigationTarget: SingleListNavigationTarget?
    @State private var autoFillNavigationTarget: AutoFillNavigationTarget?
    @State private var checklistNavigationTarget: ChecklistNavigationTarget?
    @State private var studentFileNodeMarkdownTarget: NodeMarkdownNavigationTarget?

    private struct MarkdownNavigationTarget: Identifiable, Hashable {
        let id: String
    }

    private struct SingleListNavigationTarget: Identifiable, Hashable {
        let id: String
    }

    private struct AutoFillNavigationTarget: Identifiable, Hashable {
        let id: String
    }

    private struct ChecklistNavigationTarget: Identifiable, Hashable {
        let id: String
        let mode: ChecklistDocumentEditorMode
    }

    private struct NodeMarkdownNavigationTarget: Identifiable, Hashable {
        let id: String
    }

    private struct CourseLessonSelection: Identifiable {
        let id = UUID()
        let plan: URL
        let availablePlans: [URL]
        let notebook: URL
        let document: TeachingMarkdownLabDocument
        let sourcePath: String
        let completed: Set<UUID>
    }

    private struct CourseUpdatePresentation: Identifiable {
        let id = UUID()
        let update: TeachingMarkdownLabDocument.Update
        let availablePlans: [URL]
    }

    private var courseAppearance: Binding<MarkdownCourseAppearance> { courseAppearancePreferences.binding }

    private var pageTitle: String {
        if notebookURL != nil { return "随堂笔记" }
        return isShowingStudentSettings ? "设置学生" : "上课准备"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: notebookURL == nil ? 12 : 0) {
            if notebookURL == nil {
                HStack {
                    if let onClose {
                        Button {
                            onClose()
                        } label: {
                            Label(startsTeachingOnAppear ? "返回学生页" : "返回名单", systemImage: "chevron.left")
                        }
                        .appGlassButtonStyle()
                    }
                    Text("\(student.name) · \(pageTitle)")
                        .font(.headline)
                    Spacer()
                }
                .disabled(isFinishing)
                .padding(.horizontal)
                .padding(.top, 8)
            }

            if let notebook = notebookURL {
                MarkdownEditorView(
                    fileURL: notebook,
                    isEmbedded: true,
                    sourceEdit: notebookEdit,
                    isLessonLab: true,
                    deletesLessonPackageOnHeadingRemoval: true,
                    allowsClassroomMotherDeletion: reflectionDate != nil,
                    courseAppearance: courseAppearance,
                    onSaveLessonPackages: { saveDirtyLessonPackages(notebook) },
                    lessonUpdateContext: currentPlanURL.map {
                        TeachingMarkdownLabStorage.ClassroomUpdateContext(
                            plans: availablePlans, defaultPlan: $0, baseline: sessionPackageBaseline
                        )
                    },
                    lessonUpdateRefresh: lessonUpdateRefresh,
                    lessonTrailingActions: { hasPendingUpdate, editorBridge in
                        let floating = AppBackgroundSettingsStore.load().designStyle == .floatingLight
                        return AnyView(HStack(spacing: floating ? 2 : 6) {
                            Button("随堂", systemImage: "list.bullet.rectangle") {
                                Task {
                                    editorBridge.commitPendingText()
                                    lessonInsertionLine = await editorBridge.readInsertionLine?()
                                    await chooseLessonPackages(for: notebook)
                                }
                            }
                            .help("随堂")
                            .disabled(isLoadingLessonPackages)
                            Button("更新", systemImage: "arrow.clockwise") { previewUpdate(notebook) }
                                .help(hasPendingUpdate ? "检查并更新教案" : "没有检测到题包改动")
                                .opacity(floating && !hasPendingUpdate ? 0.36 : 1)
                                .disabled(floating && !hasPendingUpdate)
                            Button("上课信息", systemImage: "doc.text") { openTodayClassInfo() }.help("上课信息")
                            if lastInsertBackup?.notebook == notebook {
                                Button("撤销插入", systemImage: "arrow.uturn.backward") { undoLastInsertion() }.help("撤销插入")
                            }
                            Button("退出", systemImage: "rectangle.portrait.and.arrow.right") {
                                exitClass(notebook)
                            }
                            .help("退出")
                            Button(isFinishing ? "正在下课…" : "下课", systemImage: "stop.fill") {
                                finishClass(notebook)
                            }
                            .help("下课")
                            .disabled(isFinishing)
                        }
                        .labelStyle(.iconOnly)
                        .markdownLessonToolbarButtons(compact: floating)
                        .focusEffectDisabled()
                        .disabled(isFinishing))
                    }
                )
                .id(notebook)
            } else if startsTeachingOnAppear {
                VStack(spacing: 12) {
                    if isPreparingClass || !didApplyInitialMode {
                        ProgressView("正在准备上课…")
                    } else {
                        Button("重新准备上课", systemImage: "arrow.clockwise") {
                            didApplyInitialMode = false
                            classroomPreparationAttempt += 1
                        }
                        .appGlassButtonStyle(.prominent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        Button {
                            isShowingStudentSettings = false
                            openClassroom()
                        } label: {
                            Label("开始上课", systemImage: "play.fill")
                        }
                        .appGlassButtonStyle(.prominent)
                        .disabled(isPreparingClass)

                        Button {
                            isShowingStudentSettings = false
                            Task { await startClass(createClassInfo: false) }
                        } label: {
                            Label("编辑笔记", systemImage: "square.and.pencil")
                        }
                        .appGlassButtonStyle()

                        Button {
                            isShowingStudentSettings.toggle()
                        } label: {
                            Label("设置学生", systemImage: "slider.horizontal.3")
                        }
                        .appGlassButtonStyle(isShowingStudentSettings ? .prominent : .regular)
                    }
                    .padding(.horizontal, 1)
                }
                .padding(.horizontal)

                if isShowingStudentSettings {
                    TeachingStudentProfileSettingsView(student: student, onStudentRenamed: onStudentRenamed)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal)
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            if canNavigateToParentDirectory {
                                Button {
                                    navigateToParentDirectory()
                                } label: {
                                    Image(systemName: "chevron.left")
                                }
                                .appGlassButtonStyle()
                                .help("返回上级")
                                .accessibilityLabel("返回上级")
                            }

                            Label(studentCurrentDirectoryURL?.lastPathComponent ?? "学生文件", systemImage: "folder")
                                .font(.headline)
                                .lineLimit(1)
                                .accessibilityAddTraits(.isHeader)

                            Spacer()

                            Button {
                                reloadStudentFiles()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .appGlassButtonStyle()
                            .help("刷新")
                            .accessibilityLabel("刷新学生文件")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                        if studentFileEntries.isEmpty {
                            ContentUnavailableView("暂无文件", systemImage: "folder")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(studentFileEntries) { entry in
                                Button {
                                    openStudentFileEntry(entry)
                                } label: {
                                    HStack(spacing: 10) {
                                        ArchiveEntryLabel(entry: entry)
                                        if entry.isDirectory {
                                            Image(systemName: "chevron.right")
                                                .font(.title3)
                                                .foregroundStyle(.tertiary)
                                                .frame(width: 24)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .frame(minHeight: 44)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .contextMenu {
                                    Button("重命名") {
                                        renamingFile = entry.url
                                        renameDraft = entry.name
                                    }
                                    Button("删除", role: .destructive) {
                                        trashStudentFile(entry.url)
                                    }
                                }
                            }
                            .listStyle(.plain)
                            .scrollContentBackground(.hidden)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }

            if let updateStatus {
                Text(updateStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, notebookURL == nil ? systemColorScheme : (courseAppearance.wrappedValue.colorScheme.colorScheme ?? systemColorScheme))
        .preference(key: MainWindowSubpages.self, value: [student.name])
        .onAppear {
            if !startsTeachingOnAppear { reloadStudentFiles() }
        }
        .task(id: classroomPreparationAttempt) {
            guard !didApplyInitialMode else { return }
            didApplyInitialMode = true
            if startsTeachingOnAppear {
                await startClass(createClassInfo: true)
            } else if initialMode == .initialize {
                isShowingStudentSettings = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingClassSessionDidChange)) { _ in
            let sessions = TeachingClassSessionCenter.shared
            if !startsTeachingOnAppear, notebookURL == nil, sessions.session == nil,
               !sessions.isExportPending(for: student.id) {
                reloadStudentFiles()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingClassExportDidFinish)) { event in
            guard event.object as? UUID == student.id else { return }
            if updateStatus == Self.exportPendingStatus || updateStatus == Self.exportStartedStatus {
                updateStatus = nil
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showsClassroom) {
            NavigationStack {
                TeachingMarkdownCourseView(
                    student: student,
                    onClose: { showsClassroom = false },
                    startsTeachingOnAppear: true
                )
            }
            .interactiveDismissDisabled()
        }
        #endif
        .onDisappear {
            if let notebookURL, TeachingClassSessionCenter.shared.isActive(for: notebookURL.path) {
                TeachingClassSessionCenter.shared.end()
            }
        }
        .sheet(item: $lessonSelection) { selection in
            TeachingMarkdownLabLessonPicker(
                currentPlan: selection.plan,
                availablePlans: selection.availablePlans,
                rows: selection.document.checklistRows(sourcePath: selection.sourcePath, completedIDs: selection.completed),
                canUndoLastInsert: lastInsertBackup?.notebook == selection.notebook,
                onSelectPlan: { nextPlan in
                    Task { await chooseLessonPackages(for: selection.notebook, plan: nextPlan) }
                },
                onMovePackage: { sourceID, targetPlan, afterHeading in
                    moveLessonPackage(
                        sourceID: sourceID,
                        fromPlan: selection.plan,
                        toPlan: targetPlan,
                        afterHeadingTitle: afterHeading,
                        notebook: selection.notebook
                    )
                },
                onReorder: { sourceID, targetID in
                    moveLessonPackage(
                        sourceID: sourceID,
                        fromPlan: selection.plan,
                        toPlan: selection.plan,
                        afterHeadingTitle: nil,
                        relativeToPackage: targetID,
                        notebook: selection.notebook
                    )
                },
                onInsert: { ids, moveInserted in
                    lessonSelection = nil
                    requestInsertion(ids, moveInserted: moveInserted, selection: selection)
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
            TeachingMarkdownLabUpdatePicker(
                items: presentation.update.items,
                currentPlanURL: presentation.update.planURL,
                availablePlans: presentation.availablePlans
            ) { selected, targetPlanURL, afterHeadingTitle, afterNode, resolutions in
                pendingUpdate = nil
                applyUpdate(
                    presentation.update,
                    selected: selected,
                    targetPlanURL: targetPlanURL,
                    afterHeadingTitle: afterHeadingTitle,
                    afterNode: afterNode,
                    resolutions: resolutions
                )
            }
        }
        .navigationDestination(item: $markdownNavigationTarget) { target in
            MarkdownEditorView(fileURL: URL(fileURLWithPath: target.id))
        }
        .navigationDestination(item: $singleListNavigationTarget) { target in
            SingleListDocumentEditorView(fileURL: URL(fileURLWithPath: target.id))
        }
        .navigationDestination(item: $autoFillNavigationTarget) { target in
            AutoFillDocumentEditorView(fileURL: URL(fileURLWithPath: target.id))
        }
        .navigationDestination(item: $checklistNavigationTarget) { target in
            ChecklistDocumentEditorView(fileURL: URL(fileURLWithPath: target.id), mode: target.mode)
        }
        .navigationDestination(item: $studentFileNodeMarkdownTarget) { target in
            NodeMarkdownEditorView(fileURL: URL(fileURLWithPath: target.id))
        }
        .sheet(isPresented: Binding(
            get: { previewFileURL != nil },
            set: { if !$0 { previewFileURL = nil } }
        )) {
            if let url = previewFileURL {
                VStack(spacing: 0) {
                    HStack {
                        Text(TeachingMarkdownFileName.stem(url)).font(.headline)
                        Spacer()
                        Button("完成") { previewFileURL = nil }
                    }
                    .padding()
                    Divider()
                    MarkdownEditorView(fileURL: url, isEmbedded: true)
                        .id(url)
                }
                .frame(minWidth: 520, minHeight: 420)
            }
        }
        .sheet(isPresented: Binding(
            get: { reflectionCSVURL != nil },
            set: { if !$0 { reflectionCSVURL = nil; reflectionShowStudentInfo = false } }
        )) {
            if let currentURL = (reflectionShowStudentInfo ? studentInfoCSVURL : reflectionCSVURL) ?? reflectionCSVURL {
                SingleListDocumentEditorView(
                    fileURL: currentURL,
                    showsReflectionSiblingNavigation: true,
                    onCurrentFileChange: { url in
                        if !reflectionShowStudentInfo {
                            reflectionCSVURL = url
                        }
                    },
                    navigationTitleOverride: "课反",
                    onRequestToggleStudentInfo: { reflectionShowStudentInfo.toggle() },
                    studentInfoToggleTitle: reflectionShowStudentInfo ? "课反" : "学生信息",
                    studentInfoToggleDisabled: studentInfoCSVURL == nil,
                    onClose: {
                        reflectionCSVURL = nil
                        reflectionShowStudentInfo = false
                    }
                )
                .id(currentURL.path)
                .singleListAdaptivePresentation()
            }
        }
        .alert("重命名文件", isPresented: Binding(
            get: { renamingFile != nil },
            set: { if !$0 { renamingFile = nil } }
        )) {
            TextField("新文件名", text: $renameDraft)
            Button("取消", role: .cancel) { renamingFile = nil }
            Button("确定") { commitRename() }
        } message: {
            Text("输入新的文件名（保留扩展名）。")
        }
        .alert("下节提醒", isPresented: Binding(
            get: { nextClassReminder != nil },
            set: { if !$0 { nextClassReminder = nil } }
        )) {
            Button("知道了") {
                if let nextClassReminder {
                    TeachingCourseWorkflowService.acknowledgeClassReminder(nextClassReminder, studentID: student.id)
                }
                nextClassReminder = nil
            }
        } message: {
            Text(nextClassReminder?.message ?? "")
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func resolvePlansAndDefault() throws -> (plans: [URL], active: URL) {
        let allPlans = try TeachingMarkdownLabStorage.realLessonPlans()
        let selectedFolders = TeachingCourseWorkflowService.selectedLessonPlanFolderNames(for: student)
        let plans: [URL]
        if selectedFolders.isEmpty {
            plans = allPlans
        } else {
            let allowedSet = Set(selectedFolders + ["上课收集"])
            let filtered = allPlans.filter { allowedSet.contains(TeachingMarkdownLabStorage.lessonPlanName(for: $0)) }
            let orderMap = Dictionary(uniqueKeysWithValues: selectedFolders.enumerated().map { ($1, $0) })
            plans = filtered.sorted { lhs, rhs in
                let lName = TeachingMarkdownLabStorage.lessonPlanName(for: lhs)
                let rName = TeachingMarkdownLabStorage.lessonPlanName(for: rhs)
                let lOrder = orderMap[lName] ?? (lName == "上课收集" ? Int.max : Int.max - 1)
                let rOrder = orderMap[rName] ?? (rName == "上课收集" ? Int.max : Int.max - 1)
                if lOrder != rOrder { return lOrder < rOrder }
                return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
        }
        availablePlans = plans
        let active: URL
        if let current = currentPlanURL, plans.contains(current) {
            active = current
        } else if let firstSelected = plans.first(where: { TeachingMarkdownLabStorage.lessonPlanName(for: $0) != "上课收集" }) {
            active = firstSelected
        } else if let first = plans.first {
            active = first
        } else {
            active = try TeachingMarkdownLabStorage.lessonPlan()
        }
        currentPlanURL = active
        return (plans, active)
    }

    private func openClassroom() {
        guard !TeachingClassSessionCenter.shared.isExportPending(for: student.id) else {
            updateStatus = Self.exportPendingStatus
            return
        }
        #if os(macOS)
        openWindow(id: "teaching-classroom", value: student.id.uuidString)
        #else
        showsClassroom = true
        #endif
    }

    private func startClass(createClassInfo: Bool) async {
        let diag = TeachingClassStartDiagnostic(studentName: student.name, createClassInfo: createClassInfo)
        diag.step("进入 startClass（isPreparing=\(isPreparingClass) / hasSession=\(TeachingClassSessionCenter.shared.session != nil) / exportPending=\(TeachingClassSessionCenter.shared.isExportPending(for: student.id))）")
        guard !isPreparingClass else {
            diag.finish("拦截：isPreparingClass == true")
            return
        }
        guard TeachingClassSessionCenter.shared.session == nil else {
            updateStatus = "已有课堂或笔记打开，请先退出当前会话。"
            diag.finish("拦截：已有课堂或笔记打开")
            return
        }
        guard !TeachingClassSessionCenter.shared.isExportPending(for: student.id) else {
            updateStatus = Self.exportPendingStatus
            diag.finish("拦截：正在导出中")
            return
        }
        isPreparingClass = true
        updateStatus = nil
        defer { isPreparingClass = false }
        do {
            diag.step("1.读取学生目录 realStudentFolder")
            let folder = try TeachingMarkdownLabStorage.realStudentFolder(for: student)
            diag.step("2.解析教案列表 resolvePlansAndDefault（folder=\(folder.lastPathComponent)）")
            let (_, activePlan) = try resolvePlansAndDefault()
            diag.step("3.等待目录锁 withLock（plan=\(activePlan.lastPathComponent)）")
            let result = try await TeachingMarkdownFolderLock.shared.withLock(folderURL: folder) {
                diag.step("4.已拿锁，执行 prepareForTeaching")
                return try TeachingMarkdownLabStorage.prepareForTeaching(
                    in: folder,
                    studentName: student.name,
                    planURL: activePlan
                )
            }
            diag.step("5.prepareForTeaching 完成（completed=\(result.completedCount) updated=\(result.updatedCount) removed=\(result.removedCount)）")
            try Task.checkCancellation()
            guard TeachingClassSessionCenter.shared.session == nil else {
                updateStatus = "已有课堂或笔记打开，请先退出当前会话。"
                diag.finish("拦截：prepare 后已有会话")
                return
            }
            let classDate = createClassInfo ? Date() : nil
            if let reflectionDate = classDate {
                diag.step("6.读取上次课反与准备当日课反")
                nextClassReminder = try? TeachingCourseWorkflowService.previousClassReminder(
                    student: student, before: reflectionDate
                )
                _ = try TeachingCourseWorkflowService.classInfoFileURL(student: student, on: reflectionDate)
                TeachingReflectionTrackingStore.start(student.id, at: reflectionDate)
            }
            diag.step("7.设置 notebookURL 并启动课堂会话（\(result.notebook.lastPathComponent)）")
            reflectionDate = classDate
            notebookEdit = nil
            sessionPackageBaseline = result.baseline
            notebookURL = result.notebook
            TeachingClassSessionCenter.shared.start(
                kind: createClassInfo ? .teaching : .notes,
                notebookPath: result.notebook.path,
                studentName: student.name,
                onOpenLessonChecklist: {
                    lessonInsertionLine = nil
                    Task { await chooseLessonPackages(for: result.notebook) }
                },
                onUpdate: {
                    previewUpdate(result.notebook)
                },
                onOpenReflection: {
                    openTodayClassInfo()
                },
                onFinishClass: {
                    finishClass(result.notebook)
                },
                onExitSession: {
                    exitClass(result.notebook)
                }
            )
            var parts = ["完成清单 \(result.completedCount) 项"]
            if result.updatedCount > 0 { parts.append("同步 \(result.updatedCount) 题") }
            if result.removedCount > 0 { parts.append("清理已删母本 \(result.removedCount) 题") }
            if createClassInfo { parts.append("已准备当日课反") }
            updateStatus = (createClassInfo ? "开课就绪：" : "已刷新并打开随堂笔记：") + parts.joined(separator: "，") + "。"
            diag.finish("成功")
        } catch is CancellationError {
            diag.finish("取消：CancellationError")
            return
        } catch {
            diag.finish("失败：\(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
    }

    private func chooseLessonPackages(for notebook: URL, plan explicitPlan: URL? = nil) async {
        guard !isLoadingLessonPackages else { return }
        isLoadingLessonPackages = true
        defer { isLoadingLessonPackages = false }
        do {
            let (plans, activeDefault) = try resolvePlansAndDefault()
            let plan = explicitPlan ?? activeDefault
            currentPlanURL = plan
            let sourcePath = TeachingMarkdownLabStorage.sourcePath(for: plan)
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
            guard notebookURL == notebook else { return }
            lessonSelection = CourseLessonSelection(
                plan: plan,
                availablePlans: plans,
                notebook: notebook,
                document: document,
                sourcePath: sourcePath,
                completed: completed
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func moveLessonPackage(
        sourceID: UUID,
        fromPlan: URL,
        toPlan: URL,
        afterHeadingTitle: String?,
        relativeToPackage: UUID? = nil,
        notebook: URL
    ) {
        Task {
            do {
                let folder = try TeachingMarkdownLabStorage.realStudentFolder(for: student)
                try await TeachingMarkdownFolderLock.shared.withLock(folderURL: folder) {
                    try TeachingMarkdownLabStorage.moveLessonPackage(
                        sourceID: sourceID,
                        fromPlan: fromPlan,
                        toPlan: toPlan,
                        afterHeadingTitle: afterHeadingTitle,
                        relativeToPackage: relativeToPackage,
                        studentFolder: folder,
                        studentName: student.name
                    )
                }
                updateStatus = relativeToPackage == nil
                    ? "已将题目移至「\(TeachingMarkdownFileName.stem(toPlan))」并同步清单。"
                    : "已调整教案题目顺序并同步清单。"
                await chooseLessonPackages(for: notebook, plan: fromPlan)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func requestInsertion(_ ids: [UUID], moveInserted: Bool = false, selection: CourseLessonSelection) {
        let classDate = reflectionDate
        let insertionLine = lessonInsertionLine
        var insertedTitles: [String] = []
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { source in
            let diskData = try TeachingCloudFileAccess.read(selection.plan)
            guard diskData == Data(selection.document.source.utf8) else {
                throw TeachingCloudFileAccess.AccessError.changed(selection.plan.lastPathComponent)
            }
            let baseSource: String
            var adjustedInsertionLine = insertionLine
            if moveInserted {
                let idSet = Set(ids)
                let originalDoc = try TeachingMarkdownLabDocument(source: source)
                let output = NSMutableString(string: source)
                let nsSource = source as NSString
                for pkg in originalDoc.packages.reversed() where pkg.source?.path == selection.sourcePath && pkg.source.map({ idSet.contains($0.id) }) == true {
                    if let targetLine = adjustedInsertionLine {
                        let prefix = nsSource.substring(to: pkg.range.location)
                        let pkgStartLine = prefix.reduce(into: 1) { if $1 == "\n" { $0 += 1 } }
                        let deletedText = nsSource.substring(with: pkg.range)
                        let deletedNewlines = deletedText.reduce(into: 0) { if $1 == "\n" { $0 += 1 } }
                        if pkgStartLine <= targetLine {
                            adjustedInsertionLine = max(1, targetLine - deletedNewlines)
                        }
                    }
                    output.deleteCharacters(in: pkg.range)
                }
                baseSource = output as String
            } else {
                baseSource = source
            }
            let before = try TeachingMarkdownLabDocument(source: baseSource)
            let updated = try before.inserting(
                packageIDs: ids, from: selection.document, sourcePath: selection.sourcePath, afterEditorLine: adjustedInsertionLine
            ) {
                TeachingMarkdownLabDocument.rebasingInlineLinks(
                    in: $0, from: selection.plan, to: selection.notebook
                )
            }
            let existingIDs = Set(before.packages.compactMap(\.id))
            let planTitles = Dictionary(uniqueKeysWithValues: selection.document.packages.compactMap { package in
                package.id.map { ($0, package.title) }
            })
            var newIDs = Set<UUID>()
            insertedTitles = ids.compactMap { id in
                guard !existingIDs.contains(id), newIDs.insert(id).inserted else { return nil }
                return planTitles[id]
            }
            if updated != source { lastInsertBackup = (selection.notebook, source) }
            return updated
        }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            if let savedDoc = try? TeachingMarkdownLabStorage.readDocument(selection.notebook) {
                let latestBaseline = TeachingMarkdownLabDocument.Update.packageBaseline(for: savedDoc)
                for id in ids {
                    if let snap = latestBaseline[id] {
                        sessionPackageBaseline[id] = snap
                    }
                }
            }
            if let folder = try? TeachingMarkdownLabStorage.realStudentFolder(for: student) {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder,
                    studentName: student.name,
                    planURL: selection.plan
                )
            }
            guard !insertedTitles.isEmpty else {
                updateStatus = "所选题目已在随堂笔记中。"
                return
            }
            updateStatus = "已插入 \(insertedTitles.count) 题。"
            guard let classDate else { return }
            do {
                _ = try TeachingCourseWorkflowService.classInfoFileURL(student: student, on: classDate)
                if try TeachingCourseWorkflowService.appendInsertedH3TitlesToClassInfoIfExists(
                    student: student, on: classDate, titles: insertedTitles
                ) {
                    updateStatus = "已插入 \(insertedTitles.count) 题并填写课反。"
                } else {
                    errorMessage = "随堂笔记已保存，课反未填写。请检查上课信息模板中的内容栏。"
                }
            } catch {
                errorMessage = "随堂笔记已保存，课反填写失败：\(error.localizedDescription)"
            }
        })
    }

    private func requestRemoval(_ sourceID: UUID, selection: CourseLessonSelection) {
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
            if let folder = try? TeachingMarkdownLabStorage.realStudentFolder(for: student) {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder,
                    studentName: student.name,
                    planURL: selection.plan
                )
            }
            updateStatus = "已从随堂笔记移除该题并恢复为未完成。"
        })
    }

    private func undoLastInsertion() {
        guard let backup = lastInsertBackup else { return }
        let restored = backup.previousSource
        lastInsertBackup = nil
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { _ in
            restored
        }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            if let folder = try? TeachingMarkdownLabStorage.realStudentFolder(for: student),
               let plan = currentPlanURL {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder,
                    studentName: student.name,
                    planURL: plan
                )
            }
            updateStatus = "已撤销上次插入并同步完成清单。"
        })
    }

    private func saveDirtyLessonPackages(_ notebook: URL) {
        do {
            let (plans, _) = try resolvePlansAndDefault()
            let folder = try TeachingMarkdownLabStorage.realStudentFolder(for: student)
            let result = try TeachingMarkdownLabStorage.updateDirtyLinkedPackages(
                in: notebook, plans: plans, baseline: sessionPackageBaseline
            ) { plan in
                try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder, studentName: student.name, planURL: plan
                )
            }
            sessionPackageBaseline = result.baseline
            if result.count > 0 { updateStatus = "已保存并回写 \(result.count) 题。" }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func previewUpdate(_ notebook: URL) {
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { errorMessage = $0.localizedDescription }, afterSave: { _ in
            let (plans, defaultPlan) = try resolvePlansAndDefault()
            let context = TeachingMarkdownLabStorage.ClassroomUpdateContext(
                plans: plans, defaultPlan: defaultPlan, baseline: sessionPackageBaseline
            )
            let notebookDoc = try TeachingMarkdownLabStorage.readDocument(notebook)
            guard let update = try context.prepare(notebook: notebookDoc, at: notebook) else {
                lessonUpdateRefresh += 1
                return
            }
            pendingUpdate = CourseUpdatePresentation(update: update, availablePlans: plans)
        })
    }

    private func applyUpdate(
        _ update: TeachingMarkdownLabDocument.Update,
        selected: Set<Int>,
        targetPlanURL: URL,
        afterHeadingTitle: String?,
        afterNode: TeachingMarkdownLabDocument.InsertionNode?,
        resolutions: [Int: TeachingMarkdownLabDocument.Update.ConflictResolution]
    ) {
        notebookEdit = MarkdownEditorView.SourceEdit(apply: { $0 }, onError: { errorMessage = $0.localizedDescription }, afterSave: { _ in
            let folder = try TeachingMarkdownLabStorage.realStudentFolder(for: student)
            let samePlan = targetPlanURL.standardizedFileURL == update.planURL.standardizedFileURL
            if samePlan {
                let result = try update.applying(
                    newItems: selected,
                    afterHeadingTitle: afterHeadingTitle,
                    afterNode: afterNode,
                    resolutions: resolutions
                )
                try TeachingMarkdownLabStorage.commitUpdate(update, notebook: result.notebook, plan: result.plan)
                if let syncedDoc = try? TeachingMarkdownLabDocument(source: result.notebook) {
                    sessionPackageBaseline = update.baselineAfterApplying(
                        to: syncedDoc, selected: selected, preserving: sessionPackageBaseline
                    )
                }
                let updatedPlan = try TeachingMarkdownLabDocument(source: result.plan)
                try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedPlan, planURL: update.planURL)
                try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder,
                    studentName: student.name,
                    planURL: update.planURL
                )
                updateStatus = "已回写 \(result.updated) 题，新入库 \(result.inserted) 题。"
            } else {
                let targetPlanDoc = try TeachingMarkdownLabStorage.readDocument(targetPlanURL)
                let result = try update.applying(
                    newItems: selected,
                    targetPlan: targetPlanDoc,
                    targetPlanURL: targetPlanURL,
                    targetLinkedSourcePath: TeachingMarkdownLabStorage.sourcePath(for: targetPlanURL),
                    afterHeadingTitle: afterHeadingTitle,
                    afterNode: afterNode,
                    resolutions: resolutions
                )
                try TeachingMarkdownLabStorage.commitUpdate(update, notebook: result.notebook, plan: result.plan)
                if result.targetPlan != targetPlanDoc.source {
                    try TeachingMarkdownLabStorage.writeAssignedIDs(
                        Data(result.targetPlan.utf8),
                        replacing: Data(targetPlanDoc.source.utf8),
                        in: targetPlanURL
                    )
                }
                if let syncedDoc = try? TeachingMarkdownLabDocument(source: result.notebook) {
                    sessionPackageBaseline = update.baselineAfterApplying(
                        to: syncedDoc, selected: selected, preserving: sessionPackageBaseline
                    )
                }
                let updatedPlan = try TeachingMarkdownLabDocument(source: result.plan)
                try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedPlan, planURL: update.planURL)
                let updatedTargetPlan = try TeachingMarkdownLabDocument(source: result.targetPlan)
                try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updatedTargetPlan, planURL: targetPlanURL)
                try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder,
                    studentName: student.name,
                    planURL: targetPlanURL
                )
                updateStatus = "已回写 \(result.updated) 题，新入库 \(result.inserted) 题至「\(TeachingMarkdownFileName.stem(targetPlanURL))」。"
            }
        }, reloadAfterSave: true)
    }

    private func openTodayClassInfo() {
        do {
            let todayCSV = try TeachingCourseWorkflowService.classInfoFileURL(student: student, on: reflectionDate ?? Date())
            let infoURL = try? TeachingCourseWorkflowService.studentInfoFileURL(student: student)
            if let infoURL, FileManager.default.fileExists(atPath: infoURL.path) {
                studentInfoCSVURL = infoURL
            } else {
                studentInfoCSVURL = nil
            }
            reflectionShowStudentInfo = false
            reflectionCSVURL = todayCSV
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func exitClass(_ notebook: URL) {
        notebookEdit = MarkdownEditorView.SourceEdit(apply: {
            TeachingMarkdownLabStorage.removingBlankLines(from: $0)
        }, onError: { error in
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            saveDirtyLessonPackages(notebook)
            if let folder = try? TeachingMarkdownLabStorage.realStudentFolder(for: student),
               let plan = currentPlanURL {
                try? TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                    in: folder,
                    studentName: student.name,
                    planURL: plan
                )
            }
            TeachingClassSessionCenter.shared.end()
            lastInsertBackup = nil
            notebookURL = nil
            notebookEdit = nil
            if startsTeachingOnAppear {
                onClose?()
            } else {
                reloadStudentFiles()
                updateStatus = "已保存随堂笔记并退出上课。"
            }
        })
    }

    private func finishClass(_ notebook: URL) {
        guard !isFinishing else { return }
        isFinishing = true
        let diagnostic = TeachingClassEndDiagnostic(notebook: notebook)
        diagnostic.stage("提交编辑、去空行并保存随堂笔记")
        notebookEdit = MarkdownEditorView.SourceEdit(apply: {
            TeachingMarkdownLabStorage.removingBlankLines(from: $0)
        }, onError: { error in
            isFinishing = false
            notebookEdit = nil
            diagnostic.finish(error: error)
            errorMessage = error.localizedDescription
        }, afterSave: { _ in
            let student = self.student
            let plans = availablePlans
            let activePlan = currentPlanURL
            let baseline = sessionPackageBaseline
            #if os(macOS)
            let style = MarkdownEditorSettingsCenter.shared.lessonPDFExportStyle
            #endif
            let sessions = TeachingClassSessionCenter.shared
            Task { @MainActor in
                #if os(macOS)
                let latestText: String
                #endif
                do {
                    let allPlans = try TeachingMarkdownLabStorage.realLessonPlans()
                    let finishWork = Task.detached(priority: .utility) {
                        diagnostic.stage("回写教案")
                        let folder = try TeachingMarkdownLabStorage.realStudentFolder(for: student)
                        let result = try TeachingMarkdownLabStorage.updateDirtyLinkedPackages(
                            in: notebook, plans: allPlans, baseline: baseline
                        ) { plan in
                            try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                                in: folder, studentName: student.name, planURL: plan
                            )
                        }
                        diagnostic.note("已回写 \(result.count) 个题包")
                        diagnostic.stage("收集未入库题包")
                        let collected = try TeachingMarkdownLabStorage.collectUnupdatedNewPackages(
                            in: notebook, plans: allPlans, defaultPlan: activePlan ?? plans.first, baseline: result.baseline,
                            document: result.document
                        )
                        #if os(macOS)
                        guard collected > 0 else { return result.document.source }
                        diagnostic.stage("读取已保存随堂笔记")
                        return try String(contentsOf: notebook, encoding: .utf8)
                        #else
                        _ = collected
                        if let activePlan {
                            diagnostic.stage("更新完成清单")
                            do {
                                try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                                    in: folder, studentName: student.name, planURL: activePlan
                                )
                            } catch {
                                diagnostic.note("更新完成清单失败：\(error.localizedDescription)")
                            }
                        }
                        #endif
                    }
                    #if os(macOS)
                    latestText = try await finishWork.value
                    #else
                    try await finishWork.value
                    #endif
                } catch {
                    diagnostic.finish(error: error)
                    errorMessage = error.localizedDescription
                    isFinishing = false
                    notebookEdit = nil
                    return
                }
                #if os(macOS)
                sessions.enqueueExport(for: student.id) {
                    let jobs = TeachingCourseJobCenter.shared
                    let job = await jobs.createJob(title: "\(student.name) · 下课自动导出", totalUnits: 1)
                    await jobs.markRunning(job, message: "正在导出随堂笔记")
                    do {
                        let splitCount = try await TeachingMarkdownLabStorage.exportClassroomOutputs(
                            source: latestText, notebookURL: notebook, style: style, student: student, diagnostic: diagnostic
                        )
                        await Task.detached(priority: .utility) {
                            diagnostic.stage("更新完成清单")
                            if let activePlan {
                                do {
                                    let folder = try TeachingMarkdownLabStorage.realStudentFolder(for: student)
                                    try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                                        in: folder, studentName: student.name, planURL: activePlan
                                    )
                                } catch {
                                    diagnostic.note("更新完成清单失败：\(error.localizedDescription)")
                                }
                            }
                            diagnostic.finish()
                        }.value
                        await jobs.markSucceeded(job, message: "已导出整份 PDF、HTML 和 \(splitCount) 份按天 PDF")
                    } catch {
                        diagnostic.finish(error: error)
                        await jobs.markFailed(job, message: error.localizedDescription, failedStudentNames: [student.name])
                    }
                }
                #else
                diagnostic.finish()
                #endif
                sessions.end()
                lastInsertBackup = nil
                notebookURL = nil
                isFinishing = false
                notebookEdit = nil
                if startsTeachingOnAppear {
                    onClose?()
                } else {
                    #if os(macOS)
                    updateStatus = Self.exportStartedStatus
                    #else
                    reloadStudentFiles()
                    updateStatus = "已保存随堂笔记并下课。"
                    #endif
                }
            }
        })
    }

    private var canNavigateToParentDirectory: Bool {
        guard let root = studentFilesRootURL?.standardizedFileURL,
              let current = studentCurrentDirectoryURL?.standardizedFileURL else {
            return false
        }
        return current.path != root.path && current.path.hasPrefix(root.path)
    }

    private func navigateToParentDirectory() {
        guard canNavigateToParentDirectory, let current = studentCurrentDirectoryURL else { return }
        let parent = current.deletingLastPathComponent().standardizedFileURL
        studentCurrentDirectoryURL = parent
        reloadStudentFiles()
    }

    private func reloadStudentFiles() {
        guard let folder = try? TeachingMarkdownLabStorage.realStudentFolder(for: student) else {
            studentFilesRootURL = nil
            studentCurrentDirectoryURL = nil
            studentFileEntries = []
            return
        }
        let root = folder.standardizedFileURL
        studentFilesRootURL = root
        let targetDir: URL
        if let current = studentCurrentDirectoryURL?.standardizedFileURL,
           current.path.hasPrefix(root.path),
           FileManager.default.fileExists(atPath: current.path) {
            targetDir = current
        } else {
            targetDir = root
            studentCurrentDirectoryURL = root
        }
        studentFileEntries = (try? ArchiveStorage.loadEntries(in: targetDir)) ?? []
    }

    private func openStudentFileEntry(_ entry: ArchiveEntry) {
        if entry.isDirectory {
            studentCurrentDirectoryURL = entry.url.standardizedFileURL
            reloadStudentFiles()
            return
        }

        let fileExtension = entry.url.pathExtension.lowercased()
        let metaType = (ArchiveStorage.readMetaType(fileURL: entry.url) ?? "").lowercased()
        let fileName = entry.url.lastPathComponent

        if fileExtension == "md", !TeachingMarkdownFileName.isKind(entry.url, .table) {
            markdownNavigationTarget = MarkdownNavigationTarget(id: entry.url.path)
            return
        }

        if metaType == "singlelist" || TeachingMarkdownFileName.isReflection(entry.url) {
            singleListNavigationTarget = SingleListNavigationTarget(id: entry.url.path)
            return
        }

        if metaType == "autosinglelist" {
            autoFillNavigationTarget = AutoFillNavigationTarget(id: entry.url.path)
            return
        }

        if fileExtension == "csv", metaType == "checklist" || metaType == "workbook" || fileName.contains("完成情况") {
            checklistNavigationTarget = ChecklistNavigationTarget(id: entry.url.path, mode: .standard)
            return
        }

        if (fileExtension == "csv" && (metaType == "nodemarkdown" || metaType == "nodesmarkdown" || metaType == "lessonplan"))
            || fileExtension == "nodemarkdown"
            || fileExtension == "nmd" {
            studentFileNodeMarkdownTarget = NodeMarkdownNavigationTarget(id: entry.url.path)
            return
        }

        #if os(macOS)
        NSWorkspace.shared.open(entry.url)
        #endif
    }

    private func commitRename() {
        guard let sourceURL = renamingFile else { return }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingFile = nil
        guard !trimmed.isEmpty, trimmed != sourceURL.lastPathComponent else { return }
        let targetURL = sourceURL.deletingLastPathComponent().appendingPathComponent(trimmed)
        do {
            try FileManager.default.moveItem(at: sourceURL, to: targetURL)
            reloadStudentFiles()
            updateStatus = "已重命名为「\(trimmed)」。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func trashStudentFile(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            reloadStudentFiles()
            updateStatus = "已将「\(url.lastPathComponent)」移入废纸篓。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Legacy NodeMarkdown Lab Entry (Swapped to 5th Tab)

struct NodeMarkdownLabEntryView: View {
    @State private var students: [TeachingStudentItem] = []
    @State private var selectedStudent: TeachingStudentItem?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let student = selectedStudent {
                TeachingCoursePageView(
                    student: student,
                    initialMode: .teaching,
                    isEmbedded: true,
                    onClose: { selectedStudent = nil }
                )
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("NodeMarkdown 对照入口").font(.headline)
                        Spacer()
                        Button("刷新", systemImage: "arrow.clockwise") { loadStudents() }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)

                    if let loadError {
                        ContentUnavailableView("无法加载学生名单", systemImage: "exclamationmark.triangle", description: Text(loadError))
                    } else if students.isEmpty {
                        ContentUnavailableView("暂无学生", systemImage: "person.2")
                    } else {
                        List(students) { student in
                            Button {
                                selectedStudent = student
                            } label: {
                                Label(student.name, systemImage: student.iconName)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { loadStudents() }
    }

    private func loadStudents() {
        do {
            students = try TeachingStudentSettingsStore.loadStudents()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}
