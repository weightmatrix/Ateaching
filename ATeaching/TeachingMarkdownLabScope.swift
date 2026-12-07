import Foundation

nonisolated enum TeachingMarkdownLabScope {
    static let lessonFolder = "测试教案"

    static let students = (1...4).map { number in
        let identifier = UUID(uuid: (0x41, 0x54, 0x4d, 0x44, 0x4c, 0x41, 0x42, 0x00, 0x80, 0, 0, 0, 0, 0, 0, UInt8(number)))
        return TeachingStudentItem(id: identifier, name: "学生\(number)")
    }

    static func contains(_ student: TeachingStudentItem) -> Bool {
        students.contains { $0.id == student.id && $0.name == student.name }
    }

    static func workspace() throws -> URL {
        guard let root = NodeMarkdownFileManager.markdownLabRootURL else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let workspace = root.appendingPathComponent("课堂", isDirectory: true)
        guard NodeMarkdownFileManager.isInMarkdownLab(workspace),
              workspace.resolvingSymlinksInPath().standardizedFileURL.path == workspace.path else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return workspace
    }

    static func contains(_ url: URL) -> Bool {
        guard NodeMarkdownFileManager.isInMarkdownLab(url), let root = try? workspace() else { return false }
        return url.resolvingSymlinksInPath().standardizedFileURL.path
            .hasPrefix(root.path + "/")
    }

    static func lessonRoot(in workspace: URL) -> URL {
        workspace.appendingPathComponent("系统/教案", isDirectory: true)
    }

    static func sourceURL(_ relative: String, in workspace: URL) -> URL? {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !relative.contains(":"), !relative.contains("\\") else { return nil }
        let root = lessonRoot(in: workspace).resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        guard contains(url), url.path.hasPrefix(root.path + "/"), url.pathExtension.lowercased() == "md" else { return nil }
        return url
    }

    static func studentFolder(_ student: TeachingStudentItem, in workspace: URL) -> URL {
        workspace.appendingPathComponent("档案/学生/\(student.name)", isDirectory: true)
    }

    static func notebook(for student: TeachingStudentItem, in workspace: URL) -> URL {
        studentFolder(student, in: workspace).appendingPathComponent("随堂笔记_\(student.name).md")
    }
}
