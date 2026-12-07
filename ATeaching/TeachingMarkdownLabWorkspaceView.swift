import SwiftUI

struct TeachingMarkdownLabWorkspaceView: View {
    @Binding var baselineClassroom: TeachingMarkdownLabClassroom
    @State private var showingLessons = false
    @State private var showingBaseline = false
    @State private var selectedStudent: TeachingStudentItem?
    @State private var chapters: [URL] = []
    @State private var target: EditorTarget?
    @State private var reflectionTarget: EditorTarget?
    @State private var isWorking = false
    @State private var statusMessage = ""
    @AppStorage(TeachingReflectionTrackingPreference.key) private var tracksReflections = false
    @AppStorage(TeachingReflectionTrackingStore.markdownLabTasksKey) private var reflectionTasksData = Data()
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    private struct EditorTarget: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("名单", systemImage: "person.2") { showingLessons = false }
                Button("教案", systemImage: "book.closed", action: openLessons)
                Spacer()
                Button("Markdown 对照", systemImage: "doc.plaintext") { showingBaseline = true }
            }
            .padding(.horizontal)
            .padding(.top, 8)

            if showingLessons {
                List(chapters, id: \.self) { chapter in
                    Button {
                        openEditor(chapter)
                    } label: {
                        Label(chapter.deletingPathExtension().lastPathComponent, systemImage: "doc.text")
                    }
                    .buttonStyle(.plain)
                }
                .scrollContentBackground(.hidden)
            } else if let selectedStudent {
                HStack {
                    Button("返回名单", systemImage: "chevron.left") { self.selectedStudent = nil }
                    Text(selectedStudent.name).font(.headline)
                    Button("开课", systemImage: "play.fill") { prepare(selectedStudent, kind: .teaching) }
                    Button("笔记", systemImage: "note.text") { prepare(selectedStudent, kind: .notes) }
                    Button("课反", systemImage: "square.and.pencil") { openReflection(selectedStudent) }
                }
                .padding(.horizontal)
            } else {
                List(TeachingMarkdownLabScope.students) { student in
                    HStack {
                        Button {
                            selectedStudent = student
                        } label: {
                            Label(student.name, systemImage: "person.crop.circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        if tracksReflections {
                            let task = TeachingReflectionTrackingStore.decode(reflectionTasksData)[student.id]
                            Button {
                                openReflection(student)
                            } label: {
                                TeachingReflectionBrushMark(isComplete: task?.isComplete ?? true, isSubtle: false)
                                    .frame(width: 30, height: 30)
                            }
                            .disabled(task == nil)
                            .accessibilityLabel(task?.isComplete == false ? "打开待完成课反" : "课反已完成")
                            .contextMenu {
                                Button("标为完成") { TeachingReflectionTrackingStore.completeStudent(student.id) }
                                    .disabled(task?.isComplete != false)
                                Button("标为未完成") { TeachingReflectionTrackingStore.reopen(student.id) }
                                    .disabled(task?.isComplete == false)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .scrollContentBackground(.hidden)
            }

            if !statusMessage.isEmpty {
                Text(statusMessage).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal)
            }
            Spacer(minLength: 0)
        }
        .disabled(isWorking)
        .preference(key: MainWindowSubpages.self, value: [showingLessons ? "教案" : selectedStudent?.name ?? "名单"])
        .sheet(isPresented: $showingBaseline) {
            NavigationStack {
                TeachingMarkdownLabView(classroom: $baselineClassroom)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭对照") { showingBaseline = false }
                        }
                    }
            }
            .singleListAdaptivePresentation(minWidth: 850, minHeight: 630)
        }
        .sheet(item: $reflectionTarget) { target in
            NavigationStack {
                SingleListDocumentEditorView(
                    fileURL: target.url,
                    showsReflectionSiblingNavigation: true,
                    navigationTitleOverride: "课反",
                    onClose: { reflectionTarget = nil }
                )
            }
            .singleListAdaptivePresentation(minWidth: 800, minHeight: 600)
        }
        #if os(iOS)
        .fullScreenCover(item: $target) { target in editor(target) }
        #endif
    }

    private func editor(_ target: EditorTarget) -> some View {
        NavigationStack {
            NodeMarkdownEditorView(fileURL: target.url)
                .id(target.url)
        }
    }

    private func openEditor(_ url: URL) {
        #if os(macOS)
        openWindow(id: "nodemarkdown-editor", value: url.path)
        #else
        target = EditorTarget(url: url)
        #endif
    }

    private func openLessons() {
        do {
            chapters = try TeachingMarkdownLabWorkspaceStorage.prepareChapters()
            showingLessons = true
            statusMessage = ""
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func openReflection(_ student: TeachingStudentItem) {
        do {
            guard let url = try TeachingCourseWorkflowService.latestClassInfoFileURL(student: student) else {
                statusMessage = "尚无课反。"
                return
            }
            statusMessage = ""
            reflectionTarget = EditorTarget(url: url)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func prepare(_ student: TeachingStudentItem, kind: TeachingClassSessionCenter.SessionKind) {
        guard !isWorking else { return }
        guard TeachingClassSessionCenter.markdownLab.session == nil else {
            statusMessage = "已有试验课堂正在保存或同步。"
            return
        }
        isWorking = true
        statusMessage = "正在准备课堂…"
        Task {
            defer { isWorking = false }
            do {
                let notebook = try TeachingMarkdownLabWorkspaceStorage.prepareStudent(student)
                switch kind {
                case .teaching:
                    _ = try await TeachingCourseWorkflowService.prepareForTeaching(student: student)
                    TeachingReflectionTrackingStore.start(student.id)
                case .notes:
                    _ = try await TeachingCourseWorkflowService.prepareForNotes(student: student)
                }
                TeachingClassSessionCenter.markdownLab.start(
                    kind: kind,
                    notebookPath: notebook.path,
                    studentName: student.name,
                    onOpenLessonChecklist: {},
                    onUpdate: {},
                    onOpenReflection: {},
                    onFinishClass: { finish(student) },
                    onExitSession: {}
                )
                statusMessage = ""
                openEditor(notebook)
            } catch {
                statusMessage = "准备课堂失败：\(error.localizedDescription)"
            }
        }
    }

    private func finish(_ student: TeachingStudentItem) {
        isWorking = true
        statusMessage = "正在下课并导出…"
        Task {
            defer { isWorking = false }
            do {
                let summary = try await TeachingCourseWorkflowService.finishClass(student: student)
                statusMessage = summary.exportedPDFPath.map { "已下课 · \($0)" } ?? "已下课"
            } catch {
                statusMessage = "下课处理失败：\(error.localizedDescription)"
            }
        }
    }
}

private enum TeachingMarkdownLabWorkspaceStorage {
    static func prepareChapters() throws -> [URL] {
        let workspace = try TeachingMarkdownLabScope.workspace()
        let folder = TeachingMarkdownLabScope.lessonRoot(in: workspace)
            .appendingPathComponent(TeachingMarkdownLabScope.lessonFolder, isDirectory: true)
        guard TeachingMarkdownLabScope.contains(folder) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = folder.appendingPathComponent("01 第一课.md")
        let second = folder.appendingPathComponent("02 第二课.md")
        if !FileManager.default.fileExists(atPath: first.path) {
            let baseline = try TeachingMarkdownLabStorage.lessonPlan()
            let text = try Data(contentsOf: baseline)
            try writeNew(text, to: first)
        }
        if !FileManager.default.fileExists(atPath: second.path) {
            try writeNew(Data("# 测试教案\n\n## 第二课\n\n### 练习题\n\n解方程 $4x - 1 = 11$。\n".utf8), to: second)
        }
        return try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        )
        .filter { NodeMarkdownFileManager.isMarkdownLabFile($0) && TeachingMarkdownLabScope.contains($0) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func prepareStudent(_ student: TeachingStudentItem) throws -> URL {
        _ = try prepareChapters()
        let workspace = try TeachingMarkdownLabScope.workspace()
        let folder = TeachingMarkdownLabScope.studentFolder(student, in: workspace)
        let notebook = TeachingMarkdownLabScope.notebook(for: student, in: workspace)
        guard TeachingMarkdownLabScope.contains(notebook) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("导出"), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: notebook.path) {
            try writeNew(Data(), to: notebook)
        }
        let studentInfo = folder.appendingPathComponent("学生信息_\(student.name).CSV")
        if !FileManager.default.fileExists(atPath: studentInfo.path) {
            try ArchiveStorage.writeSingleListDocument(
                fileURL: studentInfo,
                rows: [SingleListDocumentRow(id: UUID().uuidString, keyName: "姓名", content: student.name)],
                meta: SingleListDocumentMeta(
                    id: UUID().uuidString,
                    title: "学生信息",
                    templateID: "",
                    createdAt: ISO8601DateFormatter().string(from: Date()),
                    type: "singlelist"
                )
            )
        }
        return notebook
    }

    private static func writeNew(_ data: Data, to url: URL) throws {
        guard TeachingMarkdownLabScope.contains(url) else { throw CocoaError(.fileWriteInvalidFileName) }
        do {
            try data.write(to: url, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            // Another lab window already created the file.
        }
    }
}
