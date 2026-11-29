import SwiftUI
import UniformTypeIdentifiers

struct TeachingStudentsSubpageView: View {
    @Binding var students: [TeachingStudentItem]
    @Binding var draggingStudentID: UUID?
    let isRunningStudentBackup: Bool
    let onAdd: () -> Void
    let onBackup: () -> Void
    let onRestore: () -> Void
    let onSettings: () -> Void
    let onRefresh: () -> Void
    let onBackupStudent: (TeachingStudentItem) -> Void
    let onConfigureProfile: (TeachingStudentItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("学生")
                .font(.headline)

            HStack(spacing: 10) {
                Menu {
                    Button("添加学生", action: onAdd)
                    Button("学生系统设置", action: onSettings)
                    Button("从档案刷新", action: onRefresh)
                } label: {
                    Label("设置", systemImage: "slider.horizontal.3")
                }
                .appGlassControlChrome()

                Menu {
                    Button("备份学生", action: onBackup).disabled(students.isEmpty)
                    Button("恢复学生", action: onRestore)
                } label: {
                    Label("备份", systemImage: "archivebox")
                }
                .appGlassControlChrome()
                .disabled(isRunningStudentBackup)

                Spacer()
            }

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(students) { student in
                        studentRow(student)
                            .onDrag {
                                draggingStudentID = student.id
                                return NSItemProvider(object: student.id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [UTType.text],
                                delegate: TeachingStudentDropDelegate(
                                    target: student,
                                    students: $students,
                                    draggingStudentID: $draggingStudentID
                                )
                            )
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

    private func studentRow(_ student: TeachingStudentItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: student.iconName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(student.displayColor)
                .frame(width: 26, height: 26)
            Text(student.name)
                .font(.system(size: 15, weight: .medium))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.03))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                )
        )
        .contextMenu {
            Button {
                onConfigureProfile(student)
            } label: {
                Label("设置", systemImage: "slider.horizontal.3")
            }
            Button {
                onBackupStudent(student)
            } label: {
                Label("备份", systemImage: "archivebox")
            }
            .disabled(isRunningStudentBackup)
        }
    }
}

private struct TeachingStudentDropDelegate: DropDelegate {
    let target: TeachingStudentItem
    @Binding var students: [TeachingStudentItem]
    @Binding var draggingStudentID: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggingStudentID,
              let fromIndex = students.firstIndex(where: { $0.id == draggingStudentID }),
              let toIndex = students.firstIndex(of: target),
              fromIndex != toIndex else {
            return
        }
        withAnimation(.easeOut(duration: 0.12)) {
            let moved = students.remove(at: fromIndex)
            students.insert(moved, at: toIndex)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingStudentID = nil
        return true
    }
}
