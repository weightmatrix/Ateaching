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
        .alert("无法打开试验文件", isPresented: Binding(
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
            }
            .padding(.horizontal)

            if let notebook = classroom.notebook {
                editor(for: notebook)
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
            classroom.notebook = try TeachingMarkdownLabStorage.newNotebook(for: student)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

enum TeachingMarkdownLabStorage {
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
