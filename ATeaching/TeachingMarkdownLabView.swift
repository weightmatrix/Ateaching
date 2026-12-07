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
    @State private var isLoadingLessonPackages = false

    private struct LessonSelection: Identifiable {
        let id = UUID()
        let plan: URL
        let notebook: URL
        let document: TeachingMarkdownLabDocument
        let sourcePath: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("名单", systemImage: "person.2") { showingLessonPlan = false }
                    .tint(showingLessonPlan ? .secondary : .accentColor)
                Button("教案", systemImage: "book.closed", action: openLessonPlan)
                    .tint(showingLessonPlan ? .accentColor : .secondary)
                Spacer()
                if classroom.notebook != nil {
                    Button("下课", systemImage: "stop.fill") {
                        classroom.notebook = nil
                        showingLessonPlan = false
                        notebookEdit = nil
                    }
                }
            }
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
                    } label: {
                        Label("学生\(student)", systemImage: "person.crop.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .preference(key: MainWindowSubpages.self, value: [pageTitle])
        .sheet(item: $lessonSelection) { selection in
            TeachingMarkdownLabLessonPicker(packages: selection.document.packages) { ids in
                lessonSelection = nil
                requestInsertion(ids, selection: selection)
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
                }
            }
            .padding(.horizontal)

            if let notebook = classroom.notebook {
                MarkdownEditorView(fileURL: notebook, isEmbedded: true, sourceEdit: notebookEdit)
                    .id(notebook)
            } else {
                Button("开课", systemImage: "play.fill") { startClass(for: student) }
                    .padding(.horizontal)
            }
        }
    }

    private func editor(for url: URL) -> some View {
        MarkdownEditorView(fileURL: url, isEmbedded: true)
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
            classroom.notebook = try TeachingMarkdownLabStorage.newNotebook(for: student)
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
            let document = try await Task.detached(priority: .userInitiated) {
                let data = try TeachingCloudFileAccess.read(plan)
                guard let source = String(data: data, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                let document = try TeachingMarkdownLabDocument(source: source)
                let ready = try document.assigningMissingIDs()
                guard ready != source else { return document }
                try TeachingMarkdownLabStorage.writeAssignedIDs(Data(ready.utf8), replacing: data, in: plan)
                return try TeachingMarkdownLabDocument(source: ready)
            }.value
            guard classroom.notebook == notebook, !showingLessonPlan else { return }
            lessonSelection = LessonSelection(
                plan: plan,
                notebook: notebook,
                document: document,
                sourcePath: "教案/\(plan.lastPathComponent)"
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func requestInsertion(_ ids: [UUID], selection: LessonSelection) {
        let alertMessage = $errorMessage
        notebookEdit = MarkdownEditorView.SourceEdit { source in
            let diskData = try TeachingCloudFileAccess.read(selection.plan)
            guard diskData == Data(selection.document.source.utf8) else {
                throw TeachingCloudFileAccess.AccessError.changed(selection.plan.lastPathComponent)
            }
            return try TeachingMarkdownLabDocument(source: source)
                .inserting(packageIDs: ids, from: selection.document, sourcePath: selection.sourcePath) {
                    TeachingMarkdownLabDocument.rebasingInlineLinks(
                        in: $0, from: selection.plan, to: selection.notebook
                    )
                }
        } onError: { error in
            alertMessage.wrappedValue = error.localizedDescription
        }
    }
}

private struct TeachingMarkdownLabLessonPicker: View {
    let packages: [TeachingMarkdownLabDocument.Package]
    let onInsert: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [UUID] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("随堂").font(.headline)
            if packages.isEmpty {
                ContentUnavailableView("教案没有三级标题", systemImage: "book.closed")
            } else {
                List(packages.compactMap { package in package.id.map { (id: $0, title: package.title) } }, id: \.id) { package in
                    Button {
                        if let index = selected.firstIndex(of: package.id) {
                            selected.remove(at: index)
                        } else {
                            selected.append(package.id)
                        }
                    } label: {
                        Label(package.title, systemImage: selected.contains(package.id) ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.plain)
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
        .frame(minWidth: 320, minHeight: 280)
    }
}

enum TeachingMarkdownLabStorage {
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
                try Data(sample.utf8).write(to: url, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                // Another window has already created the sample.
            }
        }
        return url
    }

    static func newNotebook(for student: Int) throws -> URL {
        let folder = try directory("随堂笔记/学生\(student)")
        let url = folder.appendingPathComponent("随堂笔记-\(UUID().uuidString).md")
        try Data("# 学生\(student) 随堂笔记\n\n".utf8).write(to: url, options: .withoutOverwriting)
        return url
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
