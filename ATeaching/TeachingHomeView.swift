import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - 授课主页 - v6 - 重构为五页面顶栏并统一选中高亮与下方面板切换
struct TeachingHomeView: View {
    private enum TeachingPage {
        case teaching
        case lessonPlan
        case workbook
        case students
        case schedule
        case sync
    }

    @State private var statusMessage = ""
    @AppStorage("teaching.schedule.showToday") private var showsToday = true
    @State private var scheduleRoster: TeachingScheduleRoster?
    @State private var todaySchedule: TeachingScheduleSession.TodaySchedule?
    @State private var todayRefreshToken = UUID()
    @State private var todayRequestID = UUID()
    @State private var todayLoading = false
    @State private var todayLoadError: String?
    @State private var scheduleInboxStudents: [TeachingScheduleRoster.Student] = []
    @Environment(\.scenePhase) private var scenePhase
    @State private var scheduleSyncRunning = false
    @State private var scheduleSyncRequested = false
    @State private var scheduleFullRefreshRequested = false
    @State private var scheduleRosterNeedsApply = false
    @State private var scheduleInboxDeferred = false
    @State private var showsScheduleMatches = false
    private enum ScheduleMatchChoice: Hashable {
        case local
        case remote(UUID)
    }
    @State private var manualScheduleMatches: [UUID: ScheduleMatchChoice] = [:]
    @State private var scheduleLocalOnlyIDs: Set<UUID> = []
    @State private var scheduleMatchError: String?
    @State private var applyingScheduleMatch = false
    @AppStorage(TeachingReflectionTrackingPreference.key) private var isReflectionTrackingEnabled = true
    @AppStorage(TeachingReflectionTrackingStore.tasksKey) private var reflectionTaskData = Data()
    @State private var students: [TeachingStudentItem] = []
    @State private var loadedStudentsBaseline: [TeachingStudentItem] = []
    @State private var hasLoadedStudentsSnapshot = false
    @State private var draggingStudentID: UUID?
    @State private var selectedPage: TeachingPage = .teaching
    @State private var showsStudentSearch = false
    @State private var studentSearch = ""
    @FocusState private var isStudentSearchFocused: Bool
    @State private var didLoadStudents = false
    @State private var studentSettingsRetryTask: Task<Void, Never>?
    @State private var showStudentSystemSettings = false
    @State private var showAddStudentSheet = false
    @State private var editingProfileStudent: TeachingStudentItem?
    @State private var showDiagnosticsSheet = false
    @State private var selectedCourseStudent: TeachingStudentItem?
    @State private var selectedCourseInitialMode: TeachingCoursePageView.CourseMode = .teaching
    @State private var presentedHomeStudentDocument: TeachingHomeStudentDocument?
    @State private var showStudentBackupSheet = false
    @State private var backupStudent: TeachingStudentItem?
    @State private var showStudentRestoreSheet = false
    @State private var isRunningStudentBackup = false
    @State private var pendingInitializationStudentIDs: Set<UUID> = []
    @State private var finishingClassStudentIDs: Set<UUID> = TeachingClassSessionCenter.shared.pendingExportStudentIDs
    @State private var lessonPlanCreateToken = 0
    @State private var workbookToggleMultiSelectToken = 0
    @State private var workbookCreateToken = 0
    @State private var syncPrepareToken = 0
    @State private var syncExportToken = 0
    @State private var syncCheckToken = 0
    @State private var syncReadinessToken = 0
    @State private var syncAuditToken = 0
    @State private var syncStressToken = 0
    @State private var syncCancelToken = 0
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var designStyle: AppBackgroundSettings.DesignStyle {
        AppBackgroundSettingsStore.load().designStyle
    }

    private var isSoftGold: Bool { designStyle == .softGold }
    private var isFloatingLight: Bool { designStyle == .floatingLight }
    private var usesIconNavigation: Bool { isSoftGold || isFloatingLight }

    private var windowSubpages: [String] {
        switch selectedPage {
        case .teaching: return [selectedCourseStudent?.name ?? "名单"]
        case .lessonPlan: return ["教案"]
        case .workbook: return ["教辅"]
        case .students: return ["学生"]
        case .schedule: return ["排课"]
        case .sync: return ["同步"]
        }
    }

    var body: some View {
        observedHome
            .sheet(isPresented: $showStudentSystemSettings) {
                TeachingStudentSystemSettingsView()
            }
            .sheet(isPresented: $showAddStudentSheet) {
                TeachingAddStudentSheet(existingStudents: students) { student, profile, warning in
                    try await Task.detached(priority: .utility) {
                        try TeachingStudentSettingsStore.insertStudent(student, profile: profile)
                    }.value
                    loadStudentsFromSettings()
                    statusMessage = warning ?? "学生已创建。"
                }
            }
            .sheet(item: $editingProfileStudent) { student in
                Group {
                    if AppBackgroundSettingsStore.load().designStyle == .floatingLight {
                        MarkdownPopupPanel(title: "修改学生") {
                            TeachingStudentProfileSettingsView(student: student).padding(.top, 8)
                        } actions: {
                            Button("关闭") { editingProfileStudent = nil }.appGlassButtonStyle()
                        }
                    } else {
                        NavigationStack {
                            TeachingStudentProfileSettingsView(student: student)
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button("关闭") { editingProfileStudent = nil }
                                    }
                                }
                        }
                    }
                }
                .singleListAdaptivePresentation(minWidth: 600, minHeight: 620)
            }
            .sheet(isPresented: $showsScheduleMatches) {
                scheduleMatchesSheet
            }
            .sheet(isPresented: $showDiagnosticsSheet) {
                TeachingSystemDiagnosticsView()
            }
            .sheet(isPresented: $showStudentBackupSheet) {
                TeachingStudentBackupSheet(students: backupStudent.map { [$0] } ?? students) { selectedIDs in
                    runStudentBackup(selectedIDs: selectedIDs)
                }
            }
            .sheet(isPresented: $showStudentRestoreSheet) {
                TeachingStudentRestoreSheet { entries in
                    runStudentRestore(entries)
                }
            }
            .sheet(item: $presentedHomeStudentDocument) { document in
                NavigationStack {
                    SingleListDocumentEditorView(
                        fileURL: document.fileURL,
                        showsReflectionSiblingNavigation: document.reflectionTaskID == nil,
                        navigationTitleOverride: document.title,
                        onClose: { presentedHomeStudentDocument = nil },
                        onSaveCourseExport: document.reflectionTaskID.map { taskID in
                            { TeachingReflectionTrackingStore.complete(taskID) }
                        }
                    )
                }
                .singleListAdaptivePresentation()
            }
    }

    private var homeContent: some View {
        let subpages = windowSubpages
        return VStack(spacing: 12) {
            topButtons
            panelContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
            if scheduleRoster != nil, selectedCourseStudent == nil, selectedPage == .teaching || selectedPage == .students {
                let count = scheduleMatchSuggestions.count
                Button(count == 0 ? "匹配排课学生" : "待确认匹配 · \(count)", systemImage: "person.2.badge.key") {
                    manualScheduleMatches = [:]
                    scheduleMatchError = nil
                    showsScheduleMatches = true
                }
                .appGlassButtonStyle()
            }
            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transformPreference(MainWindowSubpages.self) { $0.insert(contentsOf: subpages, at: 0) }
        .padding(.horizontal, usesCompactIconOnlyButtons ? 10 : (usesIconNavigation ? 24 : 16))
        .padding(.vertical, usesCompactIconOnlyButtons ? 10 : 16)
    }

    private var scheduleObservedHome: some View {
        homeContent
            .task {
                guard !didLoadStudents else { return }
                didLoadStudents = true
                loadStudentsFromSettings()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await syncScheduleRoster()
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return }
                }
            }
            .task(id: todayRefreshToken) {
                while !Task.isCancelled {
                    await refreshTodaySchedule()
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { todayRefreshToken = UUID() }
            }
            .onChange(of: showsToday) { _, enabled in
                if enabled { todayRefreshToken = UUID() }
            }
            .onChange(of: selectedPage) { previous, current in
                if current == .teaching { todayRefreshToken = UUID() }
                if previous == .schedule && current == .teaching {
                    Task { await syncScheduleRoster() }
                }
            }
            .onChange(of: scheduleRoster?.teacherID, initial: true) { _, teacherID in
                let saved = teacherID.flatMap { UserDefaults.standard.stringArray(forKey: scheduleLocalOnlyKey($0)) } ?? []
                scheduleLocalOnlyIDs = Set(saved.compactMap(UUID.init(uuidString:)))
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingScheduleConnectionChanged)) { _ in
                todaySchedule = nil
                todayLoadError = nil
                todayRefreshToken = UUID()
                scheduleRoster = nil
                scheduleInboxStudents = []
                scheduleRosterNeedsApply = false
                if statusMessage.hasPrefix("排课：") { statusMessage = "" }
                Task { await syncScheduleRoster() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingScheduleStudentsChanged)) { _ in
                Task { await syncScheduleRoster() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingScheduleInboxChanged)) { _ in
                Task { await syncScheduleRoster(fullRefresh: false) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingCourseJobsBecameIdle)) { _ in
                Task { @MainActor in
                    if scheduleInboxDeferred { await syncScheduleRoster(fullRefresh: false) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingClassSessionDidChange)) { _ in
                if scheduleInboxDeferred, TeachingClassSessionCenter.shared.session == nil {
                    Task { await syncScheduleRoster(fullRefresh: false) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingClassExportStateDidChange)) { _ in
                let pending = TeachingClassSessionCenter.shared.pendingExportStudentIDs
                finishingClassStudentIDs = pending
                if let current = selectedCourseStudent, pending.contains(current.id) {
                    selectedCourseStudent = nil
                }
            }
            .onChange(of: isRunningStudentBackup) { _, isRunning in
                if scheduleInboxDeferred, !isRunning { Task { await syncScheduleRoster(fullRefresh: false) } }
            }
            .onChange(of: showAddStudentSheet) { _, isOpen in
                if !isOpen { Task { await syncScheduleRoster(fullRefresh: false) } }
            }
    }

    private var observedHome: some View {
        scheduleObservedHome
            .onChange(of: selectedCourseStudent?.id) { _, currentID in
                if currentID == nil { Task { await syncScheduleRoster() } }
            }
            .onChange(of: editingProfileStudent?.id) { _, currentID in
                if currentID == nil { Task { await syncScheduleRoster() } }
            }
            .onChange(of: students) { _, _ in
                guard students != loadedStudentsBaseline else { return }
                saveStudentsToSettings()
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingCloudFileChanged)) { notification in
                guard let path = notification.userInfo?["filePath"] as? String,
                      URL(fileURLWithPath: path).lastPathComponent == "setting-students" else { return }
                loadStudentsFromSettings()
            }
            .onReceive(NotificationCenter.default.publisher(for: .teachingStudentsDidChange)) { _ in
                loadStudentsFromSettings()
            }
            .onDisappear {
                studentSettingsRetryTask?.cancel()
            }
    }

    private var scheduleMatchesSheet: some View {
        let locals = unmatchedScheduleLocals
        let remotes = unmatchedScheduleRemotes
        let suggested = scheduleMatchSuggestions
        return MarkdownPopupPanel(title: "匹配排课学生") {
            VStack(alignment: .leading) {
                if let scheduleMatchError {
                    Text(scheduleMatchError).foregroundStyle(.red)
                }
                List {
                    Section("授课中尚未匹配") {
                        if locals.isEmpty { Text("没有待匹配的授课学生").foregroundStyle(.secondary) }
                        ForEach(locals) { local in
                            let recommendation = suggested[local.id]
                            let selection = Binding<ScheduleMatchChoice>(
                                get: {
                                    if let choice = manualScheduleMatches[local.id] {
                                        if case let .remote(id) = choice, !remotes.contains(where: { $0.id == id }) {
                                            return .local
                                        }
                                        return choice
                                    }
                                    return recommendation.map(ScheduleMatchChoice.remote) ?? .local
                                },
                                set: { manualScheduleMatches[local.id] = $0 }
                            )
                            HStack {
                                Text(local.name)
                                Picker("排课学生", selection: selection) {
                                    Text("保留为本地学生").tag(ScheduleMatchChoice.local)
                                    ForEach(remotes) { remote in
                                        Text(remote.id == recommendation ? remote.name + "（建议）" : remote.name)
                                            .tag(ScheduleMatchChoice.remote(remote.id))
                                    }
                                }
                                .labelsHidden()
                                Button(selection.wrappedValue == .local ? "保留本地" : "确认匹配") {
                                    switch selection.wrappedValue {
                                    case .local: setScheduleLocalOnly(local.id, keepLocal: true)
                                    case let .remote(remoteID):
                                        Task { await confirmScheduleMatch(local: local, remoteID: remoteID) }
                                    }
                                }
                                .disabled(applyingScheduleMatch || (selection.wrappedValue == .local && scheduleLocalOnlyIDs.contains(local.id)))
                            }
                        }
                    }
                    Section("从排课添加学生") {
                        ForEach(remotes) { remote in
                            HStack {
                                Text(remote.name)
                                Spacer()
                                Button("添加到授课") {
                                    Task { await confirmScheduleMatch(local: nil, remoteID: remote.id) }
                                }
                                .disabled(applyingScheduleMatch)
                            }
                        }
                        if remotes.isEmpty { Text("没有可添加的排课学生").foregroundStyle(.secondary) }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        } actions: {
            Button("关闭") { showsScheduleMatches = false }.appGlassButtonStyle()
        }
        .singleListAdaptivePresentation()
    }

    @ViewBuilder
    private var topButtons: some View {
        if usesCompactIconOnlyButtons {
            ScrollView(.horizontal, showsIndicators: false) {
                topButtonsRow
                    .padding(.vertical, 2)
            }
        } else {
            topButtonsRow
        }
    }

    private var topButtonsRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                pageButton(title: "授课", systemImage: "play.rectangle", page: .teaching)
                pageButton(title: "教案", systemImage: "book.closed", page: .lessonPlan)
                pageButton(title: "教辅", systemImage: "books.vertical", page: .workbook)
                pageButton(title: "学生", systemImage: "person.2", page: .students)
                pageButton(title: "排课", systemImage: "calendar", page: .schedule)
                pageButton(title: "同步", systemImage: "arrow.triangle.2.circlepath", page: .sync)
            }
            .padding(isSoftGold ? 0 : 4)
            .background {
                if !usesIconNavigation {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(.thinMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                        }
                }
            }
            .floatingLightGlass(in: Capsule(), enabled: isFloatingLight)
            Spacer()
            if isFloatingLight && selectedPage == .teaching && selectedCourseStudent == nil {
                Button {
                    showsStudentSearch.toggle()
                    isStudentSearchFocused = showsStudentSearch
                    if !showsStudentSearch { studentSearch = "" }
                } label: {
                    Label("搜索学生", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                        .frame(width: 38, height: 38)
                        .floatingLightGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("搜索学生")
            }
            topActionButtons
        }
        .overlay(alignment: .bottom) {
            if isSoftGold {
                Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var topActionButtons: some View {
        if selectedPage == .lessonPlan {
            Button {
                lessonPlanCreateToken += 1
            } label: {
                actionLabel("新建", systemImage: "plus")
            }
            .appGlassButtonStyle(.prominent)
        } else if selectedPage == .workbook {
            Button {
                workbookToggleMultiSelectToken += 1
            } label: {
                actionLabel("多选", systemImage: "checklist")
            }
            .appGlassButtonStyle()

            Button {
                workbookCreateToken += 1
            } label: {
                actionLabel("新建", systemImage: "plus")
            }
            .appGlassButtonStyle(.prominent)
        } else if selectedPage == .sync {
            Button {
                syncExportToken += 1
            } label: {
                actionLabel("PDF", systemImage: "doc.richtext")
            }
            .appGlassButtonStyle(.prominent)

            Button {
                syncPrepareToken += 1
            } label: {
                actionLabel("整理", systemImage: "sparkles")
            }
            .appGlassButtonStyle()

            Button {
                syncReadinessToken += 1
            } label: {
                actionLabel("验收", systemImage: "checkmark.shield")
            }
            .appGlassButtonStyle()

            Button(role: .destructive) {
                syncCancelToken += 1
            } label: {
                actionLabel("取消", systemImage: "xmark.circle")
            }
            .appGlassButtonStyle(.danger)
        }
    }

    private func pageButton(title: String, systemImage: String, page: TeachingPage) -> some View {
        Button {
            selectedPage = page
            if page != .workbook && page != .sync {
                statusMessage = ""
            }
        } label: {
            actionLabel(title, systemImage: systemImage)
                .font(usesIconNavigation ? .system(size: 17, weight: selectedPage == page ? .semibold : .medium) : nil)
                .foregroundStyle(selectedPage == page ? (usesIconNavigation ? Color.primary : .accentColor) : .secondary)
                .padding(.horizontal, usesIconNavigation ? 0 : 12)
                .frame(width: usesIconNavigation ? 44 : nil, height: usesIconNavigation ? 38 : 32)
                .background {
                    if isFloatingLight && selectedPage == page {
                        Capsule().fill(Color.primary.opacity(0.10))
                    } else if !usesIconNavigation && selectedPage == page {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                    }
                }
                .overlay(alignment: .bottom) {
                    if isSoftGold && selectedPage == page {
                        Capsule().fill(designStyle.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 10)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selectedPage == page ? .isSelected : [])
    }

    private var usesCompactIconOnlyButtons: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    @ViewBuilder
    private func actionLabel(_ title: String, systemImage: String) -> some View {
        if usesIconNavigation || usesCompactIconOnlyButtons {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .help(title)
        } else {
            Label(title, systemImage: systemImage)
        }
    }

    @ViewBuilder
    private var panelContent: some View {
        switch selectedPage {
        case .teaching:
            if let student = selectedCourseStudent {
                coursePage(for: student)
                    .id(student.id)
            } else {
                TimelineView(.everyMinute) { context in
                    teachingMainPanel(now: context.date)
                }
            }
        case .lessonPlan:
            LessonPlanManagementView(
                showRootBackButton: false,
                showTopActionButtons: false,
                externalCreateToken: lessonPlanCreateToken
            )
        case .students:
            studentsPanel
        case .schedule:
            TeachingScheduleWebView(blendsWithWindow: isFloatingLight)
        case .workbook:
            TeachingWorkbookManagementView(
                showTopActionToolbar: false,
                externalToggleMultiSelectToken: workbookToggleMultiSelectToken,
                externalCreateToken: workbookCreateToken
            )
        case .sync:
            TeachingSyncPanelView(
                students: students,
                showTopActionButtons: false,
                externalPrepareToken: syncPrepareToken,
                externalExportToken: syncExportToken,
                externalCheckToken: syncCheckToken,
                externalReadinessToken: syncReadinessToken,
                externalAuditToken: syncAuditToken,
                externalStressToken: syncStressToken,
                externalCancelToken: syncCancelToken
            )
        }
    }

    private func panelPlaceholder(message: String) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.secondary.opacity(0.08))
            .frame(maxWidth: .infinity, minHeight: 180)
            .overlay {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
    }

    private func refreshTodaySchedule() async {
        guard showsToday, scenePhase != .background, let session = TeachingScheduleSession.load() else { return }
        let requestID = UUID()
        todayRequestID = requestID
        todayLoading = true
        defer {
            if todayRequestID == requestID { todayLoading = false }
        }
        do {
            let schedule = try await session.todaySchedule()
            guard !Task.isCancelled, todayRequestID == requestID,
                  TeachingScheduleSession.load()?.code == session.code else { return }
            guard schedule.teacherID == session.teacherID, schedule.today?.isCurrent(on: Date()) == true else {
                throw TeachingScheduleStudentSync.failure("排课网未返回本账号当天的课表。")
            }
            todaySchedule = schedule
            todayLoadError = nil
        } catch {
            guard !Task.isCancelled, todayRequestID == requestID,
                  TeachingScheduleSession.load()?.code == session.code else { return }
            todayLoadError = error.localizedDescription
        }
    }

    private func websiteTodayStudents(
        from visibleStudents: [TeachingStudentItem], now: Date
    ) -> (students: [TeachingStudentItem], heading: String?) {
        guard showsToday else { return ([], nil) }
        guard let session = TeachingScheduleSession.load() else {
            return ([], "今日 · \(TeachingScheduleSession.signInNotice ?? "请登录排课教师账号")")
        }
        if todayLoadError != nil { return ([], "今日 · 课表加载失败") }
        guard let schedule = todaySchedule, session.teacherID == schedule.teacherID,
              let today = schedule.today, today.isCurrent(on: now) else {
            return ([], todayLoading ? "今日 · 正在载入课表" : "今日 · 等待刷新课表")
        }
        guard !today.studentIDs.isEmpty else { return ([], "今日 · 暂无课程") }
        let linked = visibleStudents.compactMap { student -> (UUID, TeachingStudentItem)? in
            guard student.scheduleTeacherID == schedule.teacherID, let id = student.scheduleStudentID else { return nil }
            return (id, student)
        }
        let byID = Dictionary(linked, uniquingKeysWith: { first, _ in first })
        var seen = Set<UUID>()
        let matches = today.studentIDs.compactMap { id -> TeachingStudentItem? in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }
        return (matches, matches.isEmpty ? "今日 · 暂无匹配学生" : "今日")
    }

    private func teachingMainPanel(now: Date) -> some View {
        let query = isFloatingLight ? studentSearch.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let visibleStudents = query.isEmpty ? students : students.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                if usesIconNavigation {
                    Text(isFloatingLight ? "名单" : "授课")
                        .font(.system(size: 30, weight: .bold))
                    if !students.isEmpty {
                        Text("\(students.count) 位学生")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(students.isEmpty ? (hasLoadedStudentsSnapshot ? "添加学生后，即可从这里进入课堂" : "学生设置尚未加载，请查看下方提示") : "选择一位学生进入课堂 · 共 \(students.count) 位")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !students.isEmpty {
                    Text("最近更新")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            if isFloatingLight && showsStudentSearch {
                TextField("搜索学生", text: $studentSearch)
                    .textFieldStyle(.roundedBorder)
                    .focused($isStudentSearchFocused)
            }

            let (today, todayHeading) = websiteTodayStudents(from: visibleStudents, now: now)
            if showsToday, let todayLoadError {
                HStack {
                    Text(todayLoadError).font(.footnote).foregroundStyle(.secondary)
                    Button("重试今日课表") { todayRefreshToken = UUID() }
                        .disabled(todayLoading)
                }
            }
            if visibleStudents.isEmpty {
                if let todayHeading {
                    Text(todayHeading)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                Text(students.isEmpty ? (hasLoadedStudentsSnapshot ? "暂无学生" : "尚未读取到学生设置") : "未找到学生")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                let tasks = isReflectionTrackingEnabled ? reflectionTasks : [:]
                let spacing: CGFloat = usesIconNavigation ? 12 : 14
                let columns = [GridItem(.adaptive(minimum: isFloatingLight ? 175 : (isSoftGold ? 195 : 220), maximum: usesIconNavigation ? 270 : 320), spacing: spacing, alignment: .top)]
                let todayIDs = Set(today.map(\.id))
                let others = visibleStudents.filter { !todayIDs.contains($0.id) }
                ScrollView {
                    LazyVGrid(columns: columns, spacing: spacing) {
                        Section {
                            ForEach(today) { student in
                                rosterCard(student, tasks: tasks)
                            }
                        } header: {
                            if let todayHeading {
                                Text(todayHeading)
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                        Section {
                            ForEach(others) { student in
                                rosterCard(student, tasks: tasks)
                            }
                        } header: {
                            if !today.isEmpty && !others.isEmpty {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: isFloatingLight ? 880 : (isSoftGold ? 1100 : .infinity), alignment: .leading)
        .frame(maxWidth: .infinity, alignment: isFloatingLight ? .top : .topLeading)
    }

    private func rosterCard(_ student: TeachingStudentItem, tasks: [UUID: TeachingReflectionTask]) -> some View {
        Button {
            let needsInitialize = pendingInitializationStudentIDs.contains(student.id) || !isStudentInitialized(student)
            selectedCourseInitialMode = needsInitialize ? .initialize : .teaching
            selectedCourseStudent = student
        } label: {
            HStack(spacing: 8) {
                TeachingStudentAvatar(symbol: student.iconName, color: student.displayColor)
                Text(student.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isReflectionTrackingEnabled {
                    Color.clear.frame(width: 30, height: 30)
                }
            }
            .frame(maxWidth: .infinity, minHeight: usesIconNavigation ? 48 : 58)
            .padding(usesIconNavigation ? 10 : 14)
            .background {
                if isSoftGold {
                    TeachingSoftGoldCardBackground()
                } else if !isFloatingLight {
                    RoundedRectangle(cornerRadius: designStyle == .minimal ? 8 : 16, style: .continuous)
                        .fill(designStyle == .apple ? Color.primary.opacity(0.045) : Color.primary.opacity(designStyle == .vibrant ? 0.07 : 0.025))
                        .shadow(color: designStyle == .apple ? Color.black.opacity(0.08) : .clear, radius: 12, y: 6)
                }
            }
            .floatingLightGlass(in: RoundedRectangle(cornerRadius: 14), enabled: isFloatingLight, interactive: true)
            .overlay {
                if finishingClassStudentIDs.contains(student.id) {
                    TeachingRosterFinishingProgressOverlay(
                        cornerRadius: isFloatingLight ? 14 : (designStyle == .minimal ? 8 : 16),
                        tint: student.displayColor
                    )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(student.name)
        .accessibilityValue(isReflectionTrackingEnabled && tasks[student.id] == nil ? "课反已完成" : "")
        .help(student.name)
        .overlay(alignment: .trailing) {
            if isReflectionTrackingEnabled {
                Group {
                    if let task = tasks[student.id] {
                        Button {
                            openReflection(student: student, task: task)
                        } label: {
                            TeachingReflectionBrushMark(isComplete: task.isComplete, isSubtle: usesIconNavigation)
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(task.isComplete ? "课反已完成" : "打开待完成课反")
                    } else {
                        TeachingReflectionBrushMark(isComplete: true, isSubtle: usesIconNavigation)
                            .frame(width: 30, height: 30)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.trailing, usesIconNavigation ? 10 : 14)
            }
        }
        .contextMenu {
            if isReflectionTrackingEnabled {
                let isPending = tasks[student.id]?.isComplete == false
                Button {
                    TeachingReflectionTrackingStore.completeStudent(student.id)
                } label: {
                    Label("标为完成", systemImage: "checkmark.square")
                }
                .disabled(!isPending)

                Button {
                    TeachingReflectionTrackingStore.reopen(student.id)
                } label: {
                    Label("标为未完成", systemImage: "square")
                }
                .disabled(isPending)
                Divider()
            }

            Button {
                openStudentInformation(student)
            } label: {
                Label("学生信息", systemImage: "person.text.rectangle")
            }

            Button {
                openLatestClassInformation(student)
            } label: {
                Label("上课记录", systemImage: "clock")
            }

            Divider()
            Button {
                editingProfileStudent = student
            } label: {
                Label("设置", systemImage: "slider.horizontal.3")
            }
        }
    }

    private func coursePage(for student: TeachingStudentItem) -> some View {
        TeachingMarkdownCourseView(
            student: student,
            initialMode: selectedCourseInitialMode,
            isEmbedded: true,
            onClose: { selectedCourseStudent = nil }
        ) { studentID, newName in
            guard let index = students.firstIndex(where: { $0.id == studentID }) else { return }
            var updated = students[index]
            updated.name = newName
            students[index] = updated
            if selectedCourseStudent?.id == studentID {
                selectedCourseStudent = updated
            }
        }
    }

    private var reflectionTasks: [UUID: TeachingReflectionTask] {
        TeachingReflectionTrackingStore.decode(reflectionTaskData)
    }

    private func openReflection(student: TeachingStudentItem, task: TeachingReflectionTask) {
        do {
            let file = try TeachingCourseWorkflowService.classInfoFileURL(student: student, on: task.startedAt)
            presentedHomeStudentDocument = TeachingHomeStudentDocument(
                title: "课反", fileURL: file, reflectionTaskID: task.id
            )
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private var unmatchedScheduleLocals: [TeachingStudentItem] {
        students.filter { $0.scheduleStudentID == nil && $0.scheduleTeacherID == nil }
    }

    private var unmatchedScheduleRemotes: [TeachingScheduleRoster.Student] {
        guard let roster = scheduleRoster else { return [] }
        let claimed = Set(students.filter { $0.scheduleTeacherID == roster.teacherID }.compactMap(\.scheduleStudentID))
        return roster.students.filter { !$0.recycled && !claimed.contains($0.id) }
    }

    private var scheduleMatchSuggestions: [UUID: UUID] {
        TeachingScheduleNameMatching.suggestions(
            local: unmatchedScheduleLocals.map { ($0.id, $0.name) },
            remote: unmatchedScheduleRemotes.map { ($0.id, $0.name) }
        ).filter { !scheduleLocalOnlyIDs.contains($0.key) }
    }

    private func scheduleLocalOnlyKey(_ teacherID: UUID) -> String {
        "teaching.schedule.localOnly.\(teacherID.uuidString)"
    }

    private func setScheduleLocalOnly(_ localID: UUID, keepLocal: Bool) {
        guard let teacherID = scheduleRoster?.teacherID else { return }
        if keepLocal { scheduleLocalOnlyIDs.insert(localID) }
        else { scheduleLocalOnlyIDs.remove(localID) }
        UserDefaults.standard.set(scheduleLocalOnlyIDs.map(\.uuidString).sorted(), forKey: scheduleLocalOnlyKey(teacherID))
    }

    private func confirmScheduleMatch(local: TeachingStudentItem?, remoteID: UUID) async {
        guard !applyingScheduleMatch, let roster = scheduleRoster,
              let connection = TeachingScheduleSession.load() else { return }
        applyingScheduleMatch = true
        scheduleMatchError = nil
        defer { applyingScheduleMatch = false }
        do {
            let fresh = try await connection.roster()
            guard fresh.teacherID == roster.teacherID,
                  TeachingScheduleSession.load()?.code == connection.code,
                  let remote = fresh.students.first(where: { $0.id == remoteID && !$0.recycled }),
                  roster.students.first(where: { $0.id == remoteID })?.name == remote.name else {
                throw TeachingScheduleStudentSync.failure("排课名单已变化，请刷新后确认。")
            }
            try await TeachingScheduleStudentSync.adopt(remote, teacherID: fresh.teacherID, localID: local?.id, interactive: true)
            if let local {
                manualScheduleMatches.removeValue(forKey: local.id)
                setScheduleLocalOnly(local.id, keepLocal: false)
            }
            loadStudentsFromSettings()
            await syncScheduleRoster(fullRefresh: true)
        } catch {
            scheduleMatchError = "匹配失败：\(error.localizedDescription)"
        }
    }

    private var canProcessScheduleInbox: Bool {
        scenePhase == .active && selectedCourseStudent == nil && editingProfileStudent == nil &&
            !showAddStudentSheet && !isRunningStudentBackup &&
            TeachingClassSessionCenter.shared.session == nil
    }

    private func syncScheduleRoster(fullRefresh: Bool = true) async {
        guard scenePhase == .active else { return }
        scheduleSyncRequested = true
        scheduleFullRefreshRequested = scheduleFullRefreshRequested || fullRefresh
        guard !scheduleSyncRunning else { return }
        scheduleSyncRunning = true
        defer {
            scheduleSyncRunning = false
            if scheduleSyncRequested, scenePhase == .active {
                Task { await syncScheduleRoster(fullRefresh: false) }
            }
        }
        while scheduleSyncRequested, !Task.isCancelled, scenePhase == .active {
            scheduleSyncRequested = false
            let refreshRoster = scheduleFullRefreshRequested || scheduleRoster == nil
            scheduleFullRefreshRequested = false
            guard let connection = TeachingScheduleSession.load() else {
                scheduleRoster = nil
                scheduleInboxStudents = []
                scheduleRosterNeedsApply = false
                return
            }
            do {
                let changeIDs = try await connection.pendingStudentChangeIDs()
                if refreshRoster || !changeIDs.isEmpty {
                    let roster = try await connection.roster()
                    guard !Task.isCancelled, scenePhase == .active,
                          TeachingScheduleSession.load()?.code == connection.code else { return }
                    if scheduleRoster?.teacherID != roster.teacherID { scheduleInboxStudents = [] }
                    scheduleRoster = roster
                    scheduleRosterNeedsApply = true
                    try? await connection.publishCatalog()
                }
                guard canProcessScheduleInbox, let roster = scheduleRoster,
                      !(await TeachingCourseJobCenter.shared.hasActiveJobs()) else {
                    scheduleInboxDeferred = true
                    continue
                }
                guard TeachingScheduleSession.load()?.code == connection.code else { continue }
                scheduleInboxDeferred = false
                let teacherID = roster.teacherID
                var firstFailure: Error?
                if scheduleRosterNeedsApply {
                    do {
                        let applied = try await TeachingScheduleStudentSync.pull(roster)
                        guard TeachingScheduleSession.load()?.code == connection.code else { continue }
                        scheduleRosterNeedsApply = !applied
                    } catch {
                        firstFailure = error
                    }
                    if scheduleRosterNeedsApply { scheduleInboxDeferred = true }
                }
                guard canProcessScheduleInbox, TeachingScheduleSession.load()?.code == connection.code else {
                    scheduleInboxDeferred = true
                    continue
                }
                let pending = try await connection.archiveInbox()
                guard TeachingScheduleSession.load()?.code == connection.code else { continue }
                scheduleInboxStudents = pending
                for remote in pending {
                    await Task.yield()
                    guard canProcessScheduleInbox, !Task.isCancelled,
                          !(await TeachingCourseJobCenter.shared.hasActiveJobs()),
                          TeachingScheduleSession.load()?.code == connection.code else {
                        scheduleInboxDeferred = true
                        break
                    }
                    do {
                        if try await TeachingScheduleStudentSync.processArchive(remote, teacherID: teacherID) {
                            guard TeachingScheduleSession.load()?.code == connection.code else { break }
                            try await connection.acknowledgeArchive(remote.id)
                            scheduleInboxStudents.removeAll { $0.id == remote.id }
                        }
                    } catch {
                        if firstFailure == nil { firstFailure = error }
                    }
                }
                if let firstFailure { throw firstFailure }
                if !scheduleRosterNeedsApply, TeachingScheduleSession.load()?.code == connection.code {
                    try await connection.acknowledgeStudentChanges(changeIDs)
                    if changeIDs.count == 200 { scheduleSyncRequested = true }
                }
                if statusMessage.hasPrefix("排课：") { statusMessage = "" }
            } catch {
                if !Task.isCancelled, TeachingScheduleSession.load()?.code == connection.code {
                    statusMessage = "排课：\(error.localizedDescription)"
                }
            }
        }
    }

    private var studentsPanel: some View {
        TeachingStudentsSubpageView(
            students: $students,
            draggingStudentID: $draggingStudentID,
            isRunningStudentBackup: isRunningStudentBackup,
            onAdd: {
                showAddStudentSheet = true
            },
            onBackup: {
                backupStudent = nil
                showStudentBackupSheet = true
            },
            onRestore: {
                showStudentRestoreSheet = true
            },
            onSettings: {
                showStudentSystemSettings = true
            },
            onRefresh: { refreshStudentsFromArchive() },
            onBackupStudent: { student in
                backupStudent = student
                showStudentBackupSheet = true
            },
            onConfigureProfile: { student in
                editingProfileStudent = student
            }
        )
    }

    private func openStudentInformation(_ student: TeachingStudentItem) {
        do {
            let defaults = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            let profile = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id)
            try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                for: student,
                defaultSettings: defaults,
                profileOverride: profile
            )
            let url = try TeachingCourseWorkflowService.studentInfoFileURL(student: student)
            presentedHomeStudentDocument = TeachingHomeStudentDocument(
                title: "学生信息·\(student.name)",
                fileURL: url
            )
        } catch {
            statusMessage = "打开学生信息失败：\(error.localizedDescription)"
        }
    }

    private func openLatestClassInformation(_ student: TeachingStudentItem) {
        do {
            guard let url = try TeachingCourseWorkflowService
                .latestClassInfoFileURLPreparingScheduledToday(student: student) else {
                statusMessage = "\(student.name)还没有上课记录。"
                return
            }
            presentedHomeStudentDocument = TeachingHomeStudentDocument(
                title: "上课记录·\(student.name)",
                fileURL: url
            )
        } catch {
            statusMessage = "打开上课记录失败：\(error.localizedDescription)"
        }
    }

    private func loadStudentsFromSettings() {
        do {
            let snapshot = try TeachingStudentSettingsStore.loadSnapshot()
            studentSettingsRetryTask?.cancel()
            studentSettingsRetryTask = nil
            statusMessage = snapshot.hasCloudConflict
                ? "学生设置存在历史 iCloud 冲突，已读取当前文件（\(snapshot.students.count)位学生）。写入仍受保护，请到设置→iCloud同步与恢复处理。"
                : ""
            hasLoadedStudentsSnapshot = true
            loadedStudentsBaseline = snapshot.students
            students = snapshot.students
        } catch {
            statusMessage = error.localizedDescription
            scheduleStudentSettingsRetryIfNeeded(for: error)
        }
    }

    private func scheduleStudentSettingsRetryIfNeeded(for error: Error) {
        guard let storeError = error as? TeachingStudentSettingsStore.StoreError else { return }
        switch storeError {
        case .synchronizationPending, .fileMissing:
            studentSettingsRetryTask?.cancel()
            studentSettingsRetryTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                loadStudentsFromSettings()
            }
        case .invalidData:
            break
        }
    }

    private func saveStudentsToSettings() {
        do {
            try TeachingStudentSettingsStore.saveStudents(students, expectedStudents: loadedStudentsBaseline)
            loadedStudentsBaseline = students
        } catch {
            statusMessage = "学生设置保存失败：\(error.localizedDescription)"
        }
    }

    private func runStudentBackup(selectedIDs: [UUID]) {
        guard !isRunningStudentBackup else { return }
        let selectedSet = Set(selectedIDs)
        let selectedStudents = students.filter { selectedSet.contains($0.id) }
        guard !selectedStudents.isEmpty else {
            statusMessage = "未选择需要备份的学生。"
            return
        }

        isRunningStudentBackup = true
        statusMessage = "正在迁移学生到系统备份..."
        Task(priority: .userInitiated) {
            do {
                let linked = selectedStudents.filter { $0.scheduleStudentID != nil }
                if !linked.isEmpty {
                    guard let connection = TeachingScheduleSession.load() else {
                        throw TeachingScheduleStudentSync.failure("请先在项目设置登录对应的排课教师账号。")
                    }
                    let roster = try await connection.roster()
                    guard linked.allSatisfy({ $0.scheduleTeacherID == roster.teacherID }) else {
                        throw TeachingScheduleStudentSync.failure("选中的学生属于其他教师账号。")
                    }
                    for student in linked {
                        if let id = student.scheduleStudentID {
                            try await connection.writeStudent(id: id, method: "DELETE")
                        }
                    }
                }
                let result = try TeachingStudentBackupService.backupStudents(selectedStudents)
                await MainActor.run {
                    if !result.movedStudentIDs.isEmpty {
                        students.removeAll { result.movedStudentIDs.contains($0.id) }
                        saveStudentsToSettings()
                    }
                    isRunningStudentBackup = false
                    if result.skippedNames.isEmpty {
                        statusMessage = "备份完成：\(result.movedCount) 人，路径：\(result.backupRootPath)"
                    } else {
                        statusMessage = "备份完成：\(result.movedCount) 人；跳过：\(result.skippedNames.joined(separator: "、"))"
                    }
                }
            } catch {
                await MainActor.run {
                    isRunningStudentBackup = false
                    statusMessage = "备份失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func runStudentRestore(_ entries: [TeachingStudentBackupEntry]) {
        guard !isRunningStudentBackup, !entries.isEmpty else { return }
        isRunningStudentBackup = true
        statusMessage = "正在恢复学生..."
        Task(priority: .userInitiated) {
            defer { isRunningStudentBackup = false }
            do {
                let linked = entries.filter { $0.student.scheduleTeacherID != nil }
                let connection: TeachingScheduleSession?
                if linked.isEmpty {
                    connection = nil
                } else {
                    guard let active = TeachingScheduleSession.load() else {
                        throw TeachingScheduleStudentSync.failure("请先在项目设置登录对应的排课教师账号。")
                    }
                    let roster = try await active.roster()
                    guard linked.allSatisfy({
                        $0.student.scheduleTeacherID == roster.teacherID && $0.student.scheduleStudentID != nil
                    }) else {
                        throw TeachingScheduleStudentSync.failure("选中的备份属于其他教师账号。")
                    }
                    connection = active
                }

                var restoredCount = 0
                var failures: [String] = []
                for entry in entries {
                    do {
                        let snapshot = try TeachingStudentSettingsStore.loadSnapshot()
                        guard !snapshot.hasCloudConflict else {
                            throw TeachingScheduleStudentSync.failure("学生设置存在 iCloud 冲突。")
                        }
                        guard !snapshot.students.contains(where: { $0.id == entry.student.id }) else {
                            throw TeachingScheduleStudentSync.failure("学生档案已存在。")
                        }
                        let destination = try ArchiveStorage.ensureArchiveRoot()
                            .appendingPathComponent("学生", isDirectory: true)
                            .appendingPathComponent(entry.student.name, isDirectory: true)
                        guard !FileManager.default.fileExists(atPath: destination.path) else {
                            throw TeachingScheduleStudentSync.failure("已有同名档案。")
                        }
                        if let connection, entry.student.scheduleTeacherID != nil, let id = entry.student.scheduleStudentID {
                            try await connection.writeStudent(id: id, method: "POST")
                        }
                        let result = try TeachingStudentBackupService.restoreBackups([entry]) { student, profile in
                            var current = try TeachingStudentSettingsStore.loadSnapshot()
                            guard !current.hasCloudConflict,
                                  !current.students.contains(where: { $0.id == student.id }) else {
                                throw TeachingScheduleStudentSync.failure("学生设置已变更，请重试。")
                            }
                            current.students.append(student)
                            current.studentProfiles[student.id.uuidString] = profile
                            try TeachingStudentSettingsStore.saveSnapshot(current)
                        }
                        guard !result.restoredStudents.isEmpty else {
                            throw TeachingScheduleStudentSync.failure("本地档案未能恢复。")
                        }
                        restoredCount += 1
                    } catch {
                        failures.append("\(entry.student.name)（\(error.localizedDescription)）")
                    }
                }
                loadStudentsFromSettings()
                statusMessage = "恢复完成：\(restoredCount) 人。"
                if !failures.isEmpty {
                    statusMessage += "未恢复：\(failures.joined(separator: "、"))"
                }
            } catch {
                statusMessage = "恢复失败：\(error.localizedDescription)"
            }
        }
    }

    private func refreshStudentsFromArchive() {
        do {
            let studentsRoot = try ArchiveStorage.ensureArchiveRoot()
                .appendingPathComponent("学生", isDirectory: true)
            let existingStudents = (try? TeachingStudentSettingsStore.loadStudents()) ?? students
            let existingByName = Dictionary(
                existingStudents.map { ($0.name.trimmingCharacters(in: .whitespacesAndNewlines), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let folderURLs = try FileManager.default.contentsOfDirectory(
                at: studentsRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            let discovered = folderURLs.compactMap { url -> TeachingStudentItem? in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                guard values?.isDirectory == true else { return nil }
                let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                if var existing = existingByName[name] {
                    existing.name = name
                    return existing
                }
                return TeachingStudentItem(name: name)
            }
            let discoveredByID = Dictionary(discovered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let retained = existingStudents.compactMap { discoveredByID[$0.id] }
            let existingIDs = Set(existingStudents.map(\.id))
            let added = discovered.filter { !existingIDs.contains($0.id) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let rebuilt = retained + added
            students = rebuilt
            saveStudentsToSettings()
            let failedInjection = batchInjectStudentInitialization(for: rebuilt)
            pendingInitializationStudentIDs = Set(failedInjection.map(\.id))
            saveStudentsToSettings()
            if failedInjection.isEmpty {
                statusMessage = "已按档案目录刷新并完成灌注。"
            } else {
                statusMessage = "已刷新；需初始化：\(failedInjection.map(\.name).joined(separator: "、"))"
            }
        } catch {
            statusMessage = "刷新失败：\(error.localizedDescription)"
        }
    }

    private func batchInjectStudentInitialization(for items: [TeachingStudentItem]) -> [TeachingStudentItem] {
        do {
            let defaults = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            var failed: [TeachingStudentItem] = []
            for student in items {
                do {
                    let profile = try TeachingStudentSettingsStore.loadStudentProfile(studentID: student.id) ?? TeachingStudentProfileSettings()
                    let effectiveProfile = try bindSyncFolderIfNeeded(for: student, defaults: defaults, profile: profile)
                    try TeachingStudentProvisioningService.provisionArchiveSkeleton(
                        for: student,
                        defaultSettings: defaults,
                        profileOverride: effectiveProfile
                    )
                    if !isStudentInitialized(student) {
                        failed.append(student)
                    }
                } catch {
                    failed.append(student)
                }
            }
            return failed
        } catch {
            return items
        }
    }

    private func bindSyncFolderIfNeeded(
        for student: TeachingStudentItem,
        defaults: TeachingStudentSystemSettings,
        profile: TeachingStudentProfileSettings
    ) throws -> TeachingStudentProfileSettings? {
        let path = try TeachingStudentSyncFolderFactory.ensureStudentSyncFolder(
            studentName: student.name, linkedPath: profile.syncBaseFolderPath,
            defaultBasePath: defaults.syncBaseFolderPath
        )
        guard let path, path != profile.syncBaseFolderPath else { return profile }
        var updated = profile
        updated.syncBaseFolderPath = path
        let normalized = updated.normalized()
        try TeachingStudentSettingsStore.saveStudentProfile(normalized, studentID: student.id)
        return normalized
    }

    private func isStudentInitialized(_ student: TeachingStudentItem) -> Bool {
        do {
            let studentFolder = try ArchiveStorage.ensureArchiveRoot()
                .appendingPathComponent("学生", isDirectory: true)
                .appendingPathComponent(student.name, isDirectory: true)
            let notebook = studentFolder.appendingPathComponent("随堂笔记_\(student.name).CSV", isDirectory: false)
            let studentInfo = ArchiveStorage.preferredSingleListDocument(
                studentFolder.appendingPathComponent("学生信息_\(student.name).表格.MD")
            )
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: studentFolder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            let hasClassInfo = entries.contains {
                TeachingMarkdownFileName.isReflection($0) && $0.lastPathComponent.hasPrefix("上课信息_\(student.name)_")
            }
            let markdownNotebook = studentFolder.appendingPathComponent("随堂笔记·\(student.name).随堂.MD")
            return (FileManager.default.fileExists(atPath: notebook.path)
                    || FileManager.default.fileExists(atPath: markdownNotebook.path))
                && FileManager.default.fileExists(atPath: studentInfo.path)
                && hasClassInfo
        } catch {
            return false
        }
    }
}

private struct TeachingSoftGoldCardBackground: View {
    @State private var isHovered = false

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(isHovered ? 0.06 : 0.022))
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.15), value: isHovered)
    }
}

private struct TeachingReflectionBrushMark: View {
    let isComplete: Bool
    var isSubtle = false

    var body: some View {
        Canvas { context, _ in
            if isSubtle {
                context.translateBy(x: 6, y: 6)
                context.scaleBy(x: 0.6, y: 0.6)
            }
            let ink: Color = isComplete ? (isSubtle ? .green.opacity(0.65) : .green) : .orange
            let box = Path { path in
                path.move(to: CGPoint(x: 5, y: 6))
                path.addQuadCurve(to: CGPoint(x: 24, y: 5), control: CGPoint(x: 14, y: 4))
                path.addQuadCurve(to: CGPoint(x: 25, y: 24), control: CGPoint(x: 26, y: 14))
                path.addQuadCurve(to: CGPoint(x: 6, y: 25), control: CGPoint(x: 15, y: 26))
                path.addQuadCurve(to: CGPoint(x: 5, y: 6), control: CGPoint(x: 4, y: 16))
                path.closeSubpath()
            }
            context.stroke(box, with: .color(ink), style: StrokeStyle(lineWidth: 3, lineJoin: .round))

            if isComplete {
                let check = Path { path in
                    path.move(to: CGPoint(x: 7, y: 14))
                    path.addQuadCurve(to: CGPoint(x: 13, y: 17), control: CGPoint(x: 9, y: 12))
                    path.addQuadCurve(to: CGPoint(x: 29, y: 2), control: CGPoint(x: 21, y: 7))
                    path.addQuadCurve(to: CGPoint(x: 15, y: 22), control: CGPoint(x: 19, y: 14))
                    path.addQuadCurve(to: CGPoint(x: 11, y: 23), control: CGPoint(x: 13, y: 25))
                    path.addQuadCurve(to: CGPoint(x: 7, y: 14), control: CGPoint(x: 8, y: 18))
                    path.closeSubpath()
                }
                context.fill(check, with: .color(ink))
            }
        }
        .accessibilityHidden(true)
    }
}

struct TeachingReflectionTask: Codable, Equatable {
    var id = UUID()
    var startedAt = Date()
    var isComplete = false
}

@MainActor
enum TeachingReflectionTrackingStore {
    static let tasksKey = "teaching.reflectionTasks"

    static func decode(_ data: Data) -> [UUID: TeachingReflectionTask] {
        (try? JSONDecoder().decode([UUID: TeachingReflectionTask].self, from: data)) ?? [:]
    }

    static func start(_ studentID: UUID, at date: Date = Date()) {
        update { $0[studentID] = TeachingReflectionTask(startedAt: date) }
    }

    static func reopen(_ studentID: UUID) {
        update { tasks in
            var task = tasks[studentID] ?? TeachingReflectionTask()
            task.id = UUID()
            task.isComplete = false
            tasks[studentID] = task
        }
    }

    static func completeStudent(_ studentID: UUID) {
        update { $0[studentID]?.isComplete = true }
    }

    static func complete(_ taskID: UUID) {
        update { tasks in
            guard let studentID = tasks.first(where: { $0.value.id == taskID })?.key else { return }
            tasks[studentID]?.isComplete = true
        }
    }

    static func completeExport(of url: URL, requestedAt: Date) {
        guard TeachingReflectionTrackingPreference.isEnabled,
              let students = try? TeachingStudentSettingsStore.loadStudents(),
              let student = students.first(where: { $0.name == url.deletingLastPathComponent().lastPathComponent }) else { return }
        update { tasks in
            guard let task = tasks[student.id], !task.isComplete, task.startedAt <= requestedAt,
                  let expected = try? TeachingCourseWorkflowService.expectedClassInfoFileURL(student: student, on: task.startedAt),
                  TeachingMarkdownFileName.replacingSuffix(of: url, with: .table).resolvingSymlinksInPath()
                    == expected.resolvingSymlinksInPath() else { return }
            tasks[student.id]?.isComplete = true
        }
    }

    private static func update(_ change: (inout [UUID: TeachingReflectionTask]) -> Void) {
        let defaults = UserDefaults.standard
        guard TeachingReflectionTrackingPreference.isEnabled else { return }
        var tasks = decode(defaults.data(forKey: tasksKey) ?? Data())
        let before = tasks
        change(&tasks)
        if tasks != before, let data = try? JSONEncoder().encode(tasks) {
            defaults.set(data, forKey: tasksKey)
        }
    }
}

private struct TeachingHomeStudentDocument: Identifiable {
    let id = UUID()
    let title: String
    let fileURL: URL
    var reflectionTaskID: UUID? = nil
}

nonisolated struct TeachingStudentItem: Identifiable, Equatable, Codable {
    static let supportedIcons: [String] = [
        "person.fill",
        "star.fill",
        "heart.fill",
        "bolt.fill",
        "leaf.fill",
        "flame.fill",
        "moon.fill",
        "sun.max.fill",
        "cloud.fill",
        "umbrella.fill",
        "snowflake",
        "drop.fill",
        "book.fill",
        "graduationcap.fill",
        "pencil",
        "paintbrush.fill",
        "music.note",
        "gamecontroller.fill",
        "camera.fill",
        "globe"
    ]

    static func displayName(forIcon iconName: String) -> String {
        switch iconName {
        case "person.fill": return "人物"
        case "star.fill": return "星星"
        case "heart.fill": return "爱心"
        case "bolt.fill": return "闪电"
        case "leaf.fill": return "树叶"
        case "flame.fill": return "火焰"
        case "moon.fill": return "月亮"
        case "sun.max.fill": return "太阳"
        case "cloud.fill": return "云朵"
        case "umbrella.fill": return "雨伞"
        case "snowflake": return "雪花"
        case "drop.fill": return "水滴"
        case "book.fill": return "书本"
        case "graduationcap.fill": return "学士帽"
        case "pencil": return "铅笔"
        case "paintbrush.fill": return "画笔"
        case "music.note": return "音符"
        case "gamecontroller.fill": return "手柄"
        case "camera.fill": return "相机"
        case "globe": return "地球"
        default: return "图标"
        }
    }

    var id: UUID = UUID()
    var name: String
    var iconName: String = "person.fill"
    var color: TeachingStudentColor = .blue
    var isSelected: Bool = true
    var scheduleColorHex: String?
    var scheduleStudentID: UUID?
    var scheduleTeacherID: UUID?
    var scheduleProfile: TeachingScheduleProfile?
    var scheduleArchivePending: Bool?

    @MainActor var displayColor: Color {
        scheduleColorHex.flatMap(TeachingScheduleStudentColors.color) ?? color.value
    }
}

enum TeachingStudentColor: String, CaseIterable, Identifiable, Codable {
    case red
    case orange
    case yellow
    case green
    case mint
    case teal
    case cyan
    case blue
    case indigo
    case purple
    case pink
    case brown

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .mint: return "薄荷色"
        case .teal: return "青色"
        case .cyan: return "青蓝色"
        case .blue: return "蓝色"
        case .indigo: return "靛蓝色"
        case .purple: return "紫色"
        case .pink: return "粉色"
        case .brown: return "棕色"
        }
    }

    var value: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .cyan: return .cyan
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .brown: return .brown
        }
    }
}

// Matches the student palette and distance rule in 李知本·排课.
nonisolated enum TeachingScheduleStudentColors {
    static let presets = [
        "#E53935", "#D81B60", "#AD1457", "#8E24AA", "#6A1B9A", "#5E35B1",
        "#3949AB", "#283593", "#1E88E5", "#039BE5", "#00ACC1", "#00897B",
        "#00695C", "#43A047", "#2E7D32", "#7CB342", "#C0CA33", "#FDD835",
        "#F9A825", "#FB8C00", "#F4511E", "#6D4C41", "#757575", "#546E7A"
    ]

    static func color(_ hex: String) -> Color? {
        guard let rgb = rgb(hex) else { return nil }
        return Color(red: Double(rgb.0) / 255, green: Double(rgb.1) / 255, blue: Double(rgb.2) / 255)
    }

    static func next(used: Set<String>) -> String {
        let used = Set(used.map { $0.uppercased() })
        let occupied = used.compactMap(rgb)
        var candidates = presets.filter { !used.contains($0) }
        if candidates.isEmpty {
            candidates = (0..<720).map { index in
                let hue = (Double(index) * 137.507764).truncatingRemainder(dividingBy: 360) / 60
                let saturation = 0.54 + Double(index % 4) * 0.10
                let value = 0.64 + Double(index % 3) * 0.12
                let chroma = value * saturation
                let secondary = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
                let channels = [
                    (chroma, secondary, 0), (secondary, chroma, 0), (0, chroma, secondary),
                    (0, secondary, chroma), (secondary, 0, chroma), (chroma, 0, secondary)
                ][Int(hue)]
                let offset = value - chroma
                return String(
                    format: "#%02X%02X%02X",
                    Int(((channels.0 + offset) * 255).rounded()),
                    Int(((channels.1 + offset) * 255).rounded()),
                    Int(((channels.2 + offset) * 255).rounded())
                )
            }.filter { !used.contains($0) }
        }
        return candidates.map { candidate in
            (candidate, closestDistance(to: candidate, occupied: occupied))
        }.max { $0.1 < $1.1 }?.0 ?? presets[0]
    }

    private static func closestDistance(to hex: String, occupied: [(Int, Int, Int)]) -> Int {
        guard let (r, g, b) = rgb(hex) else { return 0 }
        return occupied.map { other in
            let red = r - other.0
            let green = g - other.1
            let blue = b - other.2
            return red * red + green * green + blue * blue
        }.min() ?? 0
    }

    private static func rgb(_ hex: String) -> (Int, Int, Int)? {
        guard hex.count == 7, hex.first == "#", let value = Int(hex.dropFirst(), radix: 16) else {
            return nil
        }
        return (value >> 16, value >> 8 & 255, value & 255)
    }
}

private struct TeachingRosterFinishingProgressOverlay: View {
    let cornerRadius: CGFloat
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let cycle = 1.6
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
            GeometryReader { proxy in
                let width = proxy.size.width
                let barWidth = max(width * 0.42, 48)
                let offset = -barWidth + (width + barWidth) * phase
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(
                        colors: [.clear, tint.opacity(0.14), tint.opacity(0.24), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: barWidth)
                    .offset(x: offset)

                    Rectangle()
                        .fill(tint.opacity(0.18))
                        .frame(height: 3)

                    Capsule()
                        .fill(tint.opacity(0.85))
                        .frame(width: barWidth, height: 3)
                        .offset(x: offset)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
