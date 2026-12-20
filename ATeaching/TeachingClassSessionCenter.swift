import Foundation

extension Notification.Name {
    static let teachingClassExportDidFinish = Notification.Name("TeachingClassExportDidFinish")
    static let teachingClassExportStateDidChange = Notification.Name("TeachingClassExportStateDidChange")
    static let teachingClassSessionDidChange = Notification.Name("TeachingClassSessionDidChange")
}

@MainActor
final class TeachingClassSessionCenter {
    static let shared = TeachingClassSessionCenter()

    enum SessionKind {
        case teaching
        case notes

        var shouldAutoFinishOnDisappear: Bool {
            switch self {
            case .teaching:
                return true
            case .notes:
                return false
            }
        }
    }

    final class Session {
        let kind: SessionKind
        let notebookPath: String
        let studentName: String
        let onOpenLessonChecklist: () -> Void
        let onUpdate: () -> Void
        let onOpenReflection: () -> Void
        let onFinishClass: () -> Void
        let onExitSession: () -> Void

        init(
            kind: SessionKind,
            notebookPath: String,
            studentName: String,
            onOpenLessonChecklist: @escaping () -> Void,
            onUpdate: @escaping () -> Void,
            onOpenReflection: @escaping () -> Void,
            onFinishClass: @escaping () -> Void,
            onExitSession: @escaping () -> Void
        ) {
            self.kind = kind
            self.notebookPath = notebookPath
            self.studentName = studentName
            self.onOpenLessonChecklist = onOpenLessonChecklist
            self.onUpdate = onUpdate
            self.onOpenReflection = onOpenReflection
            self.onFinishClass = onFinishClass
            self.onExitSession = onExitSession
        }
    }

    private(set) var session: Session?
    private var isFinishingFromToolbar = false

    private var exportQueue: Task<Void, Never>?
    private var pendingExports = Set<UUID>()

    var pendingExportStudentIDs: Set<UUID> {
        pendingExports
    }

    func isExportPending(for studentID: UUID) -> Bool {
        pendingExports.contains(studentID)
    }

    func enqueueExport(for studentID: UUID, operation: @escaping @MainActor () async -> Void) {
        pendingExports.insert(studentID)
        NotificationCenter.default.post(name: .teachingClassExportStateDidChange, object: studentID)
        let previous = exportQueue
        exportQueue = Task(priority: .utility) {
            await previous?.value
            await operation()
            pendingExports.remove(studentID)
            if pendingExports.isEmpty { exportQueue = nil }
            NotificationCenter.default.post(name: .teachingClassExportStateDidChange, object: studentID)
            NotificationCenter.default.post(name: .teachingClassExportDidFinish, object: studentID)
        }
    }

    func start(
        kind: SessionKind = .teaching,
        notebookPath: String,
        studentName: String,
        onOpenLessonChecklist: @escaping () -> Void,
        onUpdate: @escaping () -> Void,
        onOpenReflection: @escaping () -> Void,
        onFinishClass: @escaping () -> Void,
        onExitSession: @escaping () -> Void
    ) {
        let standardizedPath = URL(fileURLWithPath: notebookPath).standardizedFileURL.path
        session = Session(
            kind: kind,
            notebookPath: standardizedPath,
            studentName: studentName,
            onOpenLessonChecklist: onOpenLessonChecklist,
            onUpdate: onUpdate,
            onOpenReflection: onOpenReflection,
            onFinishClass: onFinishClass,
            onExitSession: onExitSession
        )
        isFinishingFromToolbar = false
        postSessionChange(for: standardizedPath)
    }

    func end() {
        let notebookPath = session?.notebookPath
        session = nil
        isFinishingFromToolbar = false
        postSessionChange(for: notebookPath)
    }

    func isActive(for notebookPath: String) -> Bool {
        guard let session else { return false }
        return session.notebookPath == URL(fileURLWithPath: notebookPath).standardizedFileURL.path
    }

    func shouldAutoFinishOnDisappear(for notebookPath: String) -> Bool {
        guard let session, isActive(for: notebookPath) else { return false }
        return session.kind.shouldAutoFinishOnDisappear && !isFinishingFromToolbar
    }

    func markToolbarFinishing() {
        isFinishingFromToolbar = true
    }

    private func postSessionChange(for notebookPath: String?) {
        var userInfo: [String: Any] = [:]
        if let notebookPath {
            userInfo["filePath"] = notebookPath
        }
        NotificationCenter.default.post(
            name: .teachingClassSessionDidChange,
            object: nil,
            userInfo: userInfo
        )
    }
}
