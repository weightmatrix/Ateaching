import SwiftUI

struct TeachingLessonChecklistPickingTarget: Identifiable, Hashable {
    let id: String
}

struct TeachingLessonChecklistPickerView: View {
    let lessonCompletionFiles: [URL]
    let courseStudent: TeachingStudentItem?
    let prepareNotebookMutation: (() async throws -> Void)?
    let onPick: ([ChecklistTemplateRow], String) -> Void
    let onClose: () -> Void

    @State private var courseChecklistPickingTarget: TeachingLessonChecklistPickingTarget?

    var body: some View {
        MarkdownPopupPanel(title: "教案插入") {
            Group {
                if lessonCompletionFiles.isEmpty {
                    ContentUnavailableView(
                        "暂无可用完成清单",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("请先执行上课准备，生成“教案_*_完成情况_*”文件。")
                    )
                } else {
                    List(lessonCompletionFiles, id: \.path) { fileURL in
                        Button {
                            courseChecklistPickingTarget = TeachingLessonChecklistPickingTarget(id: fileURL.path)
                        } label: {
                            Text(fileURL.deletingPathExtension().lastPathComponent)
                                .font(.body)
                                .lineLimit(1)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        } actions: {
            Button("关闭", action: onClose)
                .markdownGlassButton()
        }
        .nodeMarkdownAdaptiveSheetSize(width: 520, height: 340)
        .onAppear {
            if lessonCompletionFiles.count == 1, let onlyFile = lessonCompletionFiles.first {
                courseChecklistPickingTarget = TeachingLessonChecklistPickingTarget(id: onlyFile.path)
            }
        }
        .sheet(item: $courseChecklistPickingTarget) { target in
            ChecklistDocumentEditorView(
                fileURL: URL(fileURLWithPath: target.id),
                mode: .coursePicking,
                courseStudent: courseStudent,
                prepareNotebookMutation: prepareNotebookMutation,
                onCoursePick: { rows in
                    onPick(rows, target.id)
                }
            )
            .nodeMarkdownAdaptiveSheetSize(width: 720, height: 520)
        }
    }
}
