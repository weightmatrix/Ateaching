import SwiftUI

nonisolated struct TeachingScheduledLesson: Codable, Identifiable, Equatable {
    var id = UUID()
    var studentID: UUID
    var start: Date
    var minutes = 60
    var repeatsWeekly = false
    var endsBefore: Date?
    var skippedDays: Set<Date> = []
    var deleted = false

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt
        return calendar
    }

    func occurrence(on date: Date) -> Date? {
        let calendar = Self.calendar
        let day = calendar.startOfDay(for: date)
        let firstDay = calendar.startOfDay(for: start)
        guard !deleted, day >= firstDay, !skippedDays.contains(day),
              endsBefore.map({ day < $0 }) ?? true else { return nil }
        if day == firstDay { return start }
        guard repeatsWeekly, calendar.component(.weekday, from: day) == calendar.component(.weekday, from: start)
        else { return nil }
        let time = calendar.dateComponents([.hour, .minute], from: start)
        return calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day)
    }
}

nonisolated enum TeachingBuiltInScheduleStore {
    private static func folder() throws -> URL {
        let url = try ArchiveStorage.ensureWorkspace()
            .appendingPathComponent(ArchiveStorage.settingsFolderName, isDirectory: true)
            .appendingPathComponent("内置课表", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func load() throws -> [TeachingScheduledLesson] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder(), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        return try urls.filter { $0.pathExtension == "json" }.map { url in
            try JSONDecoder().decode(TeachingScheduledLesson.self, from: TeachingCloudFileAccess.read(url))
        }.filter { !$0.deleted }
    }

    static func save(_ lesson: TeachingScheduledLesson) throws {
        let url = try folder().appendingPathComponent(lesson.id.uuidString).appendingPathExtension("json")
        try TeachingCloudFileAccess.write(JSONEncoder().encode(lesson), to: url, expectedDigest: nil)
    }
}

struct TeachingBuiltInScheduleView: View {
    let students: [TeachingStudentItem]
    let lessons: [TeachingScheduledLesson]
    let blendsWithWindow: Bool
    let loadError: String?
    let onReload: () -> Void
    let onSave: (TeachingScheduledLesson) throws -> Void

    @State private var showsWebsite = false
    @State private var day = Date()
    @State private var draft: TeachingScheduledLesson?
    @State private var actionError: String?

    private var calendar: Calendar { TeachingScheduledLesson.calendar }

    private var occurrences: [(lesson: TeachingScheduledLesson, time: Date)] {
        lessons.compactMap { lesson in
            lesson.occurrence(on: day).map { (lesson, $0) }
        }.sorted { lhs, rhs in
            lhs.time == rhs.time ? lhs.lesson.id.uuidString < rhs.lesson.id.uuidString : lhs.time < rhs.time
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("排课来源", selection: $showsWebsite) {
                Text("内置课表").tag(false)
                Text("排课网站").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 300)

            if showsWebsite {
                TeachingScheduleWebView(blendsWithWindow: blendsWithWindow)
            } else {
                schedule
            }
        }
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .sheet(item: $draft) { lesson in
            TeachingScheduledLessonEditor(lesson: lesson, students: students, onSave: onSave)
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
        }
        .alert("课表操作失败", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("关闭", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private var schedule: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { dayControls; Spacer(minLength: 8); scheduleActions }
                VStack(alignment: .leading, spacing: 8) { dayControls; scheduleActions }
            }
            if let loadError {
                ContentUnavailableView("课表未载入", systemImage: "calendar.badge.exclamationmark", description: Text(loadError))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if occurrences.isEmpty {
                ContentUnavailableView("当天无课", systemImage: "calendar")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(occurrences, id: \.lesson.id) { occurrence in
                        lessonRow(occurrence.lesson, at: occurrence.time)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var dayControls: some View {
        HStack(spacing: 8) {
            Button("前一天", systemImage: "chevron.left") { step(-1) }.labelStyle(.iconOnly)
            DatePicker("日期", selection: $day, displayedComponents: .date).labelsHidden()
            Button("后一天", systemImage: "chevron.right") { step(1) }.labelStyle(.iconOnly)
            Button("今天") { day = Date() }
        }
        .appGlassButtonStyle()
    }

    private var scheduleActions: some View {
        HStack {
            Button("刷新", systemImage: "arrow.clockwise", action: onReload).labelStyle(.iconOnly)
                .appGlassButtonStyle()
            Button("添加课程", systemImage: "plus") {
                guard let student = students.first else { return }
                let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
                draft = TeachingScheduledLesson(studentID: student.id, start: start)
            }
            .appGlassButtonStyle(.prominent)
            .disabled(students.isEmpty || loadError != nil)
        }
    }

    private func lessonRow(_ lesson: TeachingScheduledLesson, at time: Date) -> some View {
        HStack(spacing: 12) {
            Text(time, format: Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone))
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 4) {
                Text(students.first { $0.matchesBuiltInScheduleID(lesson.studentID) }?.name ?? "学生已移除")
                    .font(.headline)
                Text(lesson.repeatsWeekly ? "\(lesson.minutes) 分钟 · 每周" : "\(lesson.minutes) 分钟")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu("课程操作", systemImage: "ellipsis.circle") {
                Button(lesson.repeatsWeekly ? "编辑每周课程" : "编辑课程") {
                    var updated = lesson
                    updated.studentID = students.first { $0.matchesBuiltInScheduleID(lesson.studentID) }?.id ?? lesson.studentID
                    draft = updated
                }
                if lesson.repeatsWeekly {
                    Button("取消当天课程", role: .destructive) {
                        update(lesson) { $0.skippedDays.insert(calendar.startOfDay(for: time)) }
                    }
                    Button("从当天起停止重复", role: .destructive) {
                        update(lesson) { $0.endsBefore = calendar.startOfDay(for: time) }
                    }
                } else {
                    Button("删除课程", role: .destructive) {
                        update(lesson) { $0.deleted = true }
                    }
                }
            }
            .labelStyle(.iconOnly)
        }
        .padding(.vertical, 5)
        .listRowBackground(Color.clear)
    }

    private func step(_ offset: Int) {
        day = calendar.date(byAdding: .day, value: offset, to: day) ?? day
    }

    private func update(_ lesson: TeachingScheduledLesson, change: (inout TeachingScheduledLesson) -> Void) {
        var updated = lesson
        change(&updated)
        do { try onSave(updated) }
        catch { actionError = error.localizedDescription }
    }
}

private struct TeachingScheduledLessonEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var lesson: TeachingScheduledLesson
    let students: [TeachingStudentItem]
    let onSave: (TeachingScheduledLesson) throws -> Void
    @State private var errorMessage: String?

    var body: some View {
        MarkdownPopupPanel(title: "课程设置") {
            Form {
                Picker("学生", selection: $lesson.studentID) {
                    if !students.contains(where: { $0.id == lesson.studentID }) {
                        Text("学生已移除").tag(lesson.studentID)
                    }
                    ForEach(students) { Text($0.name).tag($0.id) }
                }
                DatePicker("开始时间", selection: $lesson.start)
                Stepper("时长 \(lesson.minutes) 分钟", value: $lesson.minutes, in: 5...480, step: 5)
                Toggle("每周重复", isOn: $lesson.repeatsWeekly)
                if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        } actions: {
            Button("取消") { dismiss() }.appGlassButtonStyle()
            Button("保存") {
                do {
                    try onSave(lesson)
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .appGlassButtonStyle(.prominent)
            .disabled(!students.contains { $0.id == lesson.studentID })
        }
        .singleListAdaptivePresentation(minWidth: 460, minHeight: 300)
    }
}
