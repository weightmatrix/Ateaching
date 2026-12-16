import SwiftUI

struct TeachingDebugSettingsView: View {
    @State private var persistLogsEnabled = false
    @State private var layoutJitterLogsEnabled = false
    @State private var nodeMarkdownEditorPipeline: NodeMarkdownEditorPipeline = .textKit2
    @State private var textKit2FocusLocationOverlayEnabled = false
    @State private var lessonStatisticsEnabled = false
    @State private var statusMessage = ""
    @State private var didLoad = false
    @State private var isExportingFrequentTiming = false
    @State private var frequentTimingMessage = ""
    @State private var lessonPlanTimingMessage = ""

    var body: some View {
        AppSettingsPage(
            title: "Debug",
            subtitle: "管理调试日志与编辑器诊断"
        ) {
            AppSettingsCard(title: "调试日志", systemImage: "doc.text") {
                settingsToggle("保存调试日志", isOn: $persistLogsEnabled)
                    .onChange(of: persistLogsEnabled) { _, newValue in
                        save(
                            persistEnabled: newValue,
                            jitterEnabled: layoutJitterLogsEnabled,
                            editorPipeline: nodeMarkdownEditorPipeline,
                            textKit2FocusLocationOverlayEnabled: textKit2FocusLocationOverlayEnabled,
                            lessonStatisticsEnabled: lessonStatisticsEnabled
                        )
                    }
                AppSettingsDivider()
                settingsToggle("NodeMarkdown 输入抖动日志", isOn: $layoutJitterLogsEnabled)
                    .onChange(of: layoutJitterLogsEnabled) { _, newValue in
                        save(
                            persistEnabled: persistLogsEnabled,
                            jitterEnabled: newValue,
                            editorPipeline: nodeMarkdownEditorPipeline,
                            textKit2FocusLocationOverlayEnabled: textKit2FocusLocationOverlayEnabled,
                            lessonStatisticsEnabled: lessonStatisticsEnabled
                        )
                    }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "查看调试日志",
                    subtitle: "查看或清空已记录的日志",
                    systemImage: "doc.text.magnifyingglass"
                ) {
                    TeachingDebugLogViewerView()
                }
            }

            AppSettingsCard(title: "常用", systemImage: "star") {
                HStack(spacing: 10) {
                    Button("检测·常用", systemImage: "stopwatch") {
                        Task { await exportFrequentTiming() }
                    }
                    .appGlassButtonStyle()
                    .disabled(isExportingFrequentTiming)
                    if isExportingFrequentTiming { ProgressView().controlSize(.small) }
                }
                if !frequentTimingMessage.isEmpty {
                    Text(frequentTimingMessage)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }

            AppSettingsCard(title: "教案", systemImage: "book") {
                Button("检测·教案", systemImage: "stopwatch") {
                    do {
                        let url = try LessonPlanOpenDiagnostics.export()
                        lessonPlanTimingMessage = "已覆盖导出：\(url.path)"
                    } catch {
                        lessonPlanTimingMessage = error.localizedDescription
                    }
                }
                .appGlassButtonStyle()
                if !lessonPlanTimingMessage.isEmpty {
                    Text(lessonPlanTimingMessage).font(.footnote).textSelection(.enabled)
                }
            }

            AppSettingsCard(title: "NodeMarkdown 编辑器", systemImage: "slider.horizontal.3") {
                settingsRow("编辑管线") {
                    Picker("编辑管线", selection: $nodeMarkdownEditorPipeline) {
                        ForEach(NodeMarkdownEditorPipeline.allCases) { pipeline in
                            Text(pipeline.displayName).tag(pipeline)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
                .onChange(of: nodeMarkdownEditorPipeline) { _, newValue in
                    save(
                        persistEnabled: persistLogsEnabled,
                        jitterEnabled: layoutJitterLogsEnabled,
                        editorPipeline: newValue,
                        textKit2FocusLocationOverlayEnabled: textKit2FocusLocationOverlayEnabled,
                        lessonStatisticsEnabled: lessonStatisticsEnabled
                    )
                }
                AppSettingsDivider()
                settingsToggle("TextKit2 焦点位置大字显示", isOn: $textKit2FocusLocationOverlayEnabled)
                    .onChange(of: textKit2FocusLocationOverlayEnabled) { _, newValue in
                        save(
                            persistEnabled: persistLogsEnabled,
                            jitterEnabled: layoutJitterLogsEnabled,
                            editorPipeline: nodeMarkdownEditorPipeline,
                            textKit2FocusLocationOverlayEnabled: newValue,
                            lessonStatisticsEnabled: lessonStatisticsEnabled
                        )
                    }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "Markdown 试验",
                    subtitle: "NodeMarkdown 对照入口",
                    systemImage: "flask"
                ) {
                    NodeMarkdownLabEntryView()
                }
            }

            AppSettingsCard(title: "数据迁移与清洗", systemImage: "arrow.triangle.2.circlepath") {
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "图片管理",
                    subtitle: "查看工作区所有图片的使用情况并安全清理未使用图片",
                    systemImage: "photo.stack"
                ) {
                    TeachingImageManagementView()
                }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "洗教案",
                    subtitle: "将旧 NodeMarkdown 教案移至 node教案 并转换为 MD 教案",
                    systemImage: "sparkles"
                ) {
                    TeachingLessonWashActionView()
                }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "高中物理收尾",
                    subtitle: "修复教案和随堂笔记的图片链接",
                    systemImage: "checkmark.seal"
                ) {
                    TeachingHighSchoolPhysicsFinalizeActionView()
                }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "随堂笔记MD化",
                    subtitle: "将全部学生随堂笔记 CSV 转换为 MD（保留原文件）",
                    systemImage: "doc.richtext"
                ) {
                    TeachingNotebookMarkdownMigrationActionView()
                }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "随堂笔记SSC修改",
                    subtitle: "整理随堂笔记的来源字段",
                    systemImage: "arrow.triangle.2.circlepath"
                ) {
                    TeachingNotebookSSCActionView()
                }
            }
            AppSettingsStatusMessage(message: statusMessage)
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            load()
        }
    }

    private func exportFrequentTiming() async {
        guard !isExportingFrequentTiming else { return }
        isExportingFrequentTiming = true
        defer { isExportingFrequentTiming = false }
        frequentTimingMessage = ""
        let requested = ContinuousClock.now
        do {
            let url = try await Task.detached(priority: .userInitiated) {
                try FrequentDocumentUsage.exportTiming(requested: requested)
            }.value
            frequentTimingMessage = "已覆盖导出：\(url.path)"
        } catch {
            frequentTimingMessage = "检测导出失败：\(error.localizedDescription)"
        }
    }

    private func settingsToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        settingsRow(title) {
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private func settingsRow<Control: View>(
        _ title: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack {
            Text(title)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            control()
                .fixedSize()
        }
    }

    private func load() {
        do {
            let flags = try TeachingStudentSettingsStore.loadFeatureFlags()
            persistLogsEnabled = flags.persistDebugLogs
            let debugSettings = TeachingDebugLogStore.loadSettings()
            layoutJitterLogsEnabled = debugSettings.layoutJitterLogsEnabled
            nodeMarkdownEditorPipeline = debugSettings.nodeMarkdownEditorPipeline
            textKit2FocusLocationOverlayEnabled = debugSettings.textKit2FocusLocationOverlayEnabled
            lessonStatisticsEnabled = debugSettings.lessonStatisticsEnabled
            try TeachingDebugLogStore.saveSettings(
                .init(
                    persistLogsEnabled: flags.persistDebugLogs,
                    layoutJitterLogsEnabled: debugSettings.layoutJitterLogsEnabled,
                    nodeMarkdownEditorPipeline: debugSettings.nodeMarkdownEditorPipeline,
                    textKit2FocusLocationOverlayEnabled: debugSettings.textKit2FocusLocationOverlayEnabled,
                    lessonStatisticsEnabled: debugSettings.lessonStatisticsEnabled
                )
            )
        } catch {
            statusMessage = "读取Debug设置失败：\(error.localizedDescription)"
        }
    }

    private func save(
        persistEnabled: Bool,
        jitterEnabled: Bool,
        editorPipeline: NodeMarkdownEditorPipeline,
        textKit2FocusLocationOverlayEnabled: Bool,
        lessonStatisticsEnabled: Bool
    ) {
        do {
            var flags = try TeachingStudentSettingsStore.loadFeatureFlags()
            flags.persistDebugLogs = persistEnabled
            try TeachingStudentSettingsStore.saveFeatureFlags(flags)
            try TeachingDebugLogStore.saveSettings(
                .init(
                    persistLogsEnabled: persistEnabled,
                    layoutJitterLogsEnabled: jitterEnabled,
                    nodeMarkdownEditorPipeline: editorPipeline,
                    textKit2FocusLocationOverlayEnabled: textKit2FocusLocationOverlayEnabled,
                    lessonStatisticsEnabled: lessonStatisticsEnabled
                )
            )
            statusMessage = "已保存。"
        } catch {
            statusMessage = "保存Debug设置失败：\(error.localizedDescription)"
        }
    }
}

struct TeachingDebugActionToolsView: View {
    var body: some View {
        AppSettingsPage(
            title: "功能按键",
            subtitle: "集中运行数据检查、清洗和整理工具"
        ) {
            AppSettingsCard(title: "维护工具", systemImage: "switch.2") {
                AppSettingsNavigationRow(
                    title: "排课网初始化",
                    subtitle: "刷新名单并关联学生",
                    systemImage: "person.2"
                ) {
                    TeachingScheduleInitializationView()
                }
                AppSettingsDivider()
                AppSettingsNavigationRow(
                    title: "H3查重",
                    subtitle: "扫描正式教案中的同名H3包",
                    systemImage: "text.magnifyingglass"
                ) {
                    TeachingH3DuplicateReportView()
                }
            }
        }
    }
}

private struct TeachingInstitutionColorOrganizerView: View {
    @State private var statusMessage = ""
    @State private var showConfirmation = false

    var body: some View {
        Form {
            Section("机构颜色") {
                Button("重新整理全部机构颜色") {
                    showConfirmation = true
                }
                Text("按高区分度色板重新分配颜色；机构名称、价格、备注、图标和既有成课快照不变。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            TeachingStatusMessageSection(message: statusMessage)
        }
        .navigationTitle("颜色整理")
        .confirmationDialog("确认重新分配所有机构颜色？", isPresented: $showConfirmation) {
            Button("整理颜色") { reorganize() }
            Button("取消", role: .cancel) {}
        }
    }

    private func reorganize() {
        do {
            var institutions = try TeachingLessonStatisticsStore.loadInstitutions()
            let colors = TeachingInstitutionVisualPlanner.reorganizedColors(count: institutions.count)
            for index in institutions.indices {
                institutions[index].colorHex = colors[index]
            }
            try TeachingLessonStatisticsStore.saveInstitutions(institutions)
            statusMessage = "已重新整理 \(institutions.count) 个机构的颜色。"
        } catch {
            statusMessage = "颜色整理失败：\(error.localizedDescription)"
        }
    }
}

private struct TeachingLessonWashActionView: View {
    @State private var statusMessage = ""
    @State private var isRunning = false
    @State private var showConfirmation = false
    @State private var showMergeConfirmation = false
    @State private var reportLines: [String] = []
    @State private var mergeableFolders: [URL] = []
    @State private var selectedFolderPaths: Set<String> = []

    var body: some View {
        AppSettingsPage(title: "洗教案", subtitle: "教案格式迁移与多章合并工具") {
            AppSettingsCard(title: "洗教案（Node教案 → MD教案）", systemImage: "sparkles") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("将旧 NodeMarkdown 教案移至「node教案」并批量转换为标准 .md 教案，同时清理教案目录残留 CSV。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        guard TeachingClassSessionCenter.shared.session == nil else {
                            statusMessage = "正在上课或笔记中，不能洗教案。请先关闭当前会话。"
                            return
                        }
                        showConfirmation = true
                    } label: {
                        Label("开始洗教案", systemImage: "sparkles")
                    }
                    .appGlassButtonStyle(.prominent)
                    .disabled(isRunning)
                }
            }

            AppSettingsCard(title: "合并教案", systemImage: "doc.on.doc") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("选择要合并的教案文件夹，将旗下全部章 .md 合并为一份 .md（章文件名作为 H1），并同步更新所有随堂笔记的 SourceFile。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            reloadMergeableFolders()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .appGlassButtonStyle()
                        .help("刷新教案列表")
                        .disabled(isRunning)
                    }

                    if mergeableFolders.isEmpty {
                        Text("当前「教案」目录下暂无可合并的教案文件夹。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(mergeableFolders, id: \.path) { folder in
                                let isSelected = selectedFolderPaths.contains(folder.path)
                                let chapterCount = TeachingMarkdownLabStorage.chapterFiles(in: folder).count
                                Button {
                                    if isSelected {
                                        selectedFolderPaths.remove(folder.path)
                                    } else {
                                        selectedFolderPaths.insert(folder.path)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                        Text(folder.lastPathComponent)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(chapterCount) 章")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                guard TeachingClassSessionCenter.shared.session == nil else {
                                    statusMessage = "正在上课或笔记中，不能合并教案。请先关闭当前会话。"
                                    return
                                }
                                showMergeConfirmation = true
                            } label: {
                                Label("合并所选教案（\(selectedFolderPaths.count)）", systemImage: "doc.on.doc")
                            }
                            .appGlassButtonStyle(.prominent)
                            .disabled(isRunning || selectedFolderPaths.isEmpty)

                            Button {
                                if selectedFolderPaths.count == mergeableFolders.count {
                                    selectedFolderPaths.removeAll()
                                } else {
                                    selectedFolderPaths = Set(mergeableFolders.map(\.path))
                                }
                            } label: {
                                Text(selectedFolderPaths.count == mergeableFolders.count ? "取消全选" : "全选")
                            }
                            .appGlassButtonStyle()
                            .disabled(isRunning)
                        }
                    }
                }
            }

            if !reportLines.isEmpty {
                AppSettingsCard(title: "执行结果", systemImage: "list.bullet.rectangle") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(reportLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            AppSettingsStatusMessage(message: statusMessage)
        }
        .onAppear {
            reloadMergeableFolders()
        }
        .confirmationDialog(
            "确认将旧 NodeMarkdown 教案转换为 MD 教案？",
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始洗教案", role: .destructive) {
                runWash()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("若尚未备份，将把原「教案」目录改名为「node教案」并新建「教案」，再将 node教案 中的全部 NodeMarkdown CSV 教案转换为标准 .md 教案并同步完成清单模板；非 CSV 附件保持相对路径复制。")
        }
        .confirmationDialog(
            "确认合并选中的 \(selectedFolderPaths.count) 个教案？",
            isPresented: $showMergeConfirmation,
            titleVisibility: .visible
        ) {
            Button("确认合并", role: .destructive) {
                runMerge()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("每个教案文件夹中的 .md 章将按顺序合并为一个同名 .md 文件（章文件名作为 H1），原分章 .md 将被移除，所有引用这些章的随堂笔记将自动更新 SourceFile。")
        }
    }

    private func reloadMergeableFolders() {
        mergeableFolders = TeachingNodeToMarkdownMigrationService.listMergeableLessonFolders()
        let validPaths = Set(mergeableFolders.map(\.path))
        selectedFolderPaths = selectedFolderPaths.intersection(validPaths)
    }

    private func runWash() {
        isRunning = true
        statusMessage = "正在转换教案，请勿编辑教案或随堂笔记…"
        reportLines = []

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let report = try TeachingNodeToMarkdownMigrationService.convertLessonPlans()
                var lines = [
                    "源目录（node教案）：\(report.sourceRootURL.path)",
                    "目标目录（教案）：\(report.targetRootURL.path)",
                    "转换教案数：\(report.convertedPlanCount)",
                    "H3 包总数：\(report.h3PackageCount)",
                    "复制资源数：\(report.copiedAssetCount)",
                    "跳过/失败数：\(report.skippedOrFailedItems.count)"
                ]
                if !report.skippedOrFailedItems.isEmpty {
                    lines.append("—— 跳过/失败明细 ——")
                    lines.append(contentsOf: report.skippedOrFailedItems.prefix(50))
                }
                DispatchQueue.main.async {
                    reportLines = lines
                    statusMessage = "洗教案完成。"
                    isRunning = false
                    reloadMergeableFolders()
                }
            } catch {
                DispatchQueue.main.async {
                    statusMessage = "洗教案失败：\(error.localizedDescription)"
                    isRunning = false
                }
            }
        }
    }

    private func runMerge() {
        let targets = mergeableFolders.filter { selectedFolderPaths.contains($0.path) }
        guard !targets.isEmpty else { return }
        isRunning = true
        statusMessage = "正在合并教案并更新随堂笔记 SourceFile…"
        reportLines = []

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let report = try TeachingNodeToMarkdownMigrationService.mergeLessonPlanFolders(targets)
                var lines = [
                    "合并教案数：\(report.mergedLessonCount)",
                    "合并章总数：\(report.mergedChapterCount)",
                    "合并图片数：\(report.mergedImageCount)",
                    "更新随堂笔记数：\(report.updatedNotebookCount)",
                    "更新 SourceFile 引用数：\(report.updatedSourceRefCount)"
                ]
                if !report.skippedOrFailedItems.isEmpty {
                    lines.append("—— 跳过/失败明细 ——")
                    lines.append(contentsOf: report.skippedOrFailedItems.prefix(50))
                }
                DispatchQueue.main.async {
                    reportLines = lines
                    statusMessage = "合并教案完成。"
                    isRunning = false
                    reloadMergeableFolders()
                }
            } catch {
                DispatchQueue.main.async {
                    statusMessage = "合并教案失败：\(error.localizedDescription)"
                    isRunning = false
                }
            }
        }
    }
}

private struct TeachingImageManagementView: View {
    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部"
        case unused = "未使用"
        case used = "已使用"
        var id: String { rawValue }
    }

    @State private var items: [NodeMarkdownImageResourceManager.ManagedImageUsageItem] = []
    @State private var isLoading = false
    @State private var isCleaning = false
    @State private var filter: FilterMode = .all
    @State private var searchText = ""
    @State private var statusMessage: String?
    @State private var showCleanConfirm = false

    private var filteredItems: [NodeMarkdownImageResourceManager.ManagedImageUsageItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            switch filter {
            case .all: break
            case .unused: if item.isReferenced { return false }
            case .used: if !item.isReferenced { return false }
            }
            if q.isEmpty { return true }
            return item.fileName.localizedCaseInsensitiveContains(q)
                || item.relativePath.localizedCaseInsensitiveContains(q)
                || item.referencedBy.contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
    }

    private var unusedCount: Int { items.filter { !$0.isReferenced }.count }
    private var usedCount: Int { items.filter(\.isReferenced).count }

    var body: some View {
        AppSettingsPage(title: "图片管理", subtitle: "扫描工作区所有受管图片的引用情况，仅允许清理零引用图片") {
            AppSettingsCard(title: "总览与操作", systemImage: "photo.stack") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("总计 \(items.count) 张 · 已使用 \(usedCount) · 未使用 \(unusedCount)")
                            .font(.subheadline.weight(.medium))
                        if let statusMessage {
                            Text(statusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        reload()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .appGlassButtonStyle(.regular)
                    .disabled(isLoading || isCleaning)

                    Button {
                        showCleanConfirm = true
                    } label: {
                        Label("清理未使用(\(unusedCount))", systemImage: "trash")
                    }
                    .appGlassButtonStyle(.danger)
                    .disabled(isLoading || isCleaning || unusedCount == 0)
                }

                HStack(spacing: 10) {
                    Picker("筛选", selection: $filter) {
                        ForEach(FilterMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)

                    TextField("搜索图片名或引用文档…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                }
            }

            AppSettingsCard(title: "图片列表（\(filteredItems.count)）", systemImage: "list.bullet.rectangle") {
                if isLoading {
                    ProgressView("正在扫描工作区图片引用…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                } else if filteredItems.isEmpty {
                    Text("没有符合条件的图片。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredItems) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.fileName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(item.isReferenced ? "使用中（\(item.referencedBy.count)）" : "未使用")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(item.isReferenced ? appHighlightBlue : .orange)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background((item.isReferenced ? appHighlightBlue : Color.orange).opacity(0.14), in: Capsule())
                                }
                                Text(item.relativePath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if !item.referencedBy.isEmpty {
                                    Text("引用：" + item.referencedBy.joined(separator: "、"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(10)
                            .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
        .task { reload() }
        .alert("确认清理未使用图片？", isPresented: $showCleanConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清理", role: .destructive) { cleanUnused() }
        } message: {
            Text("系统会在删除前再次全量校验所有教案与笔记引用，仅删除确认没有任何地方使用的图片。")
        }
    }

    private func reload() {
        isLoading = true
        Task.detached(priority: .userInitiated) {
            do {
                let scanned = try NodeMarkdownImageResourceManager.scanManagedImageUsageInWorkspace()
                await MainActor.run {
                    items = scanned
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    statusMessage = "扫描失败：\(error.localizedDescription)"
                    isLoading = false
                }
            }
        }
    }

    private func cleanUnused() {
        isCleaning = true
        Task.detached(priority: .userInitiated) {
            do {
                let result = try NodeMarkdownImageResourceManager.removeUnreferencedManagedImagesInWorkspace()
                let scanned = try NodeMarkdownImageResourceManager.scanManagedImageUsageInWorkspace()
                await MainActor.run {
                    items = scanned
                    statusMessage = "已安全清理 \(result.deletedImageCount) 张未使用图片（保留 \(result.referencedImageCount) 张在用图片）。"
                    isCleaning = false
                }
            } catch {
                await MainActor.run {
                    statusMessage = "清理失败：\(error.localizedDescription)"
                    isCleaning = false
                }
            }
        }
    }
}

private struct TeachingHighSchoolPhysicsFinalizeActionView: View {
    @State private var statusMessage = ""
    @State private var isRunning = false
    @State private var showConfirmation = false
    @State private var reportLines: [String] = []

    var body: some View {
        AppSettingsPage(title: "高中物理收尾", subtitle: "修复教案和随堂笔记的图片链接") {
            AppSettingsCard(title: "一键收尾", systemImage: "checkmark.seal") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("按文件名将旧图片链接指向合并后的图片目录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        guard TeachingClassSessionCenter.shared.session == nil else {
                            statusMessage = "正在上课或笔记中，不能执行收尾。请先关闭当前会话。"
                            return
                        }
                        showConfirmation = true
                    } label: {
                        Label("修复图片链接", systemImage: "checkmark.seal")
                    }
                    .appGlassButtonStyle(.prominent)
                    .disabled(isRunning)
                }
            }

            if !reportLines.isEmpty {
                AppSettingsCard(title: "执行结果", systemImage: "list.bullet.rectangle") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(reportLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            AppSettingsStatusMessage(message: statusMessage)
        }
        .confirmationDialog(
            "确认执行高中物理收尾？",
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button("确认执行", role: .destructive) {
                runFinalize()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将修复高中物理教案和学生随堂笔记中指向旧目录的图片链接。")
        }
    }

    private func runFinalize() {
        isRunning = true
        statusMessage = "正在执行高中物理收尾，请勿编辑教案或随堂笔记…"
        reportLines = []

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let report = try TeachingNodeToMarkdownMigrationService.finalizeHighSchoolPhysics()
                var lines = [
                    "教案目录：\(report.lessonFolderURL.path)",
                    "更新 Markdown 文件数：\(report.updatedFileCount)",
                    "修复图片链接数：\(report.repairedLinkCount)"
                ]
                if !report.issues.isEmpty {
                    lines.append("—— 待核对明细（\(report.issues.count) 项）——")
                    lines.append(contentsOf: report.issues.prefix(50))
                }
                DispatchQueue.main.async {
                    reportLines = lines
                    statusMessage = report.issues.isEmpty ? "图片链接修复完成。" : "图片链接修复结束，有待核对项目。"
                    isRunning = false
                }
            } catch {
                DispatchQueue.main.async {
                    statusMessage = "高中物理收尾失败：\(error.localizedDescription)"
                    isRunning = false
                }
            }
        }
    }
}

private struct TeachingNotebookMarkdownMigrationActionView: View {
    @State private var statusMessage = ""
    @State private var isRunning = false
    @State private var showConfirmation = false
    @State private var reportLines: [String] = []

    var body: some View {
        Form {
            Section("随堂笔记MD化") {
                Button(role: .destructive) {
                    guard TeachingClassSessionCenter.shared.session == nil else {
                        statusMessage = "正在上课或笔记中，不能执行随堂笔记MD化。请先关闭当前会话。"
                        return
                    }
                    showConfirmation = true
                } label: {
                    Label("随堂笔记MD化", systemImage: "doc.richtext")
                }
                .disabled(isRunning)

                if !reportLines.isEmpty {
                    ForEach(Array(reportLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            TeachingStatusMessageSection(message: statusMessage)
        }
        .navigationTitle("随堂笔记MD化")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            "确认将全部学生随堂笔记 CSV 转换为 MD？",
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始转换", role: .destructive) {
                runMigration()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将扫描全部学生目录下的「随堂笔记_*.csv」，生成同目录「随堂笔记·<学生名>.随堂.MD」并保留原 CSV 文件不删。")
        }
    }

    private func runMigration() {
        isRunning = true
        statusMessage = "正在转换全部学生随堂笔记…"
        reportLines = []

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let report = try TeachingNodeToMarkdownMigrationService.convertAllStudentNotebooks()
                var lines = [
                    "转换学生数：\(report.convertedStudentCount)",
                    "H3 包总数：\(report.h3PackageCount)",
                    "跳过/失败数：\(report.skippedOrFailedItems.count)"
                ]
                if !report.skippedOrFailedItems.isEmpty {
                    lines.append("—— 跳过/失败明细 ——")
                    lines.append(contentsOf: report.skippedOrFailedItems.prefix(50))
                }
                DispatchQueue.main.async {
                    reportLines = lines
                    statusMessage = "随堂笔记MD化完成。"
                    isRunning = false
                }
            } catch {
                DispatchQueue.main.async {
                    statusMessage = "随堂笔记MD化失败：\(error.localizedDescription)"
                    isRunning = false
                }
            }
        }
    }
}

private struct TeachingNotebookSSCActionView: View {
    @State private var statusMessage = ""
    @State private var isRunning = false
    @State private var reportLines: [String] = []

    var body: some View {
        Form {
            Section("随堂笔记SSC修改") {
                Button {
                    runMigration()
                } label: {
                    Label("随堂笔记SSC修改", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isRunning)

                if !reportLines.isEmpty {
                    ForEach(reportLines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 12, design: .monospaced))
                    }
                }
            }
            TeachingStatusMessageSection(message: statusMessage)
        }
        .navigationTitle("随堂笔记SSC修改")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func runMigration() {
        isRunning = true
        statusMessage = "处理中…"
        reportLines = []

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let report = try TeachingNotebookSSCMigrationService.run()
                let lines = [
                    "教案文件：\(report.lessonPlanFileCount)",
                    "随堂文件：\(report.notebookFileCount)",
                    "清空字段次数：\(report.clearedNonH3FieldCount)",
                    "修复链接次数：\(report.repairedH3LinkCount)",
                    "未修复H3：\(report.unresolvedH3LinkCount)",
                    "删除上课收集包：\(report.removedCollectorPackageCount)"
                ] + report.repairedSamples.prefix(20).map { "样例: \($0)" }
                    + report.issueMessages.prefix(30)

                DispatchQueue.main.async {
                    reportLines = lines
                    statusMessage = "迁移完成。"
                    isRunning = false
                }
            } catch {
                DispatchQueue.main.async {
                    statusMessage = "迁移失败：\(error.localizedDescription)"
                    isRunning = false
                }
            }
        }
    }
}

private struct TeachingDebugLogViewerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var content = ""
    @State private var statusMessage = ""

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                Text(content.isEmpty ? "暂无调试日志" : content)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            TeachingStatusMessageSection(message: statusMessage)
        }
        .padding(.horizontal, 12)
        .navigationTitle("调试日志")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("刷新") { reload() }
                Button("清空") { clear() }
                Button("关闭") { dismiss() }
            }
        }
        .task {
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: TeachingDebugLogStore.didAppendNotification)) { _ in
            reload()
        }
    }

    private func reload() {
        content = TeachingDebugLogStore.readLog()
    }

    private func clear() {
        do {
            try TeachingDebugLogStore.clearLog()
            reload()
            statusMessage = "已清空。"
        } catch {
            statusMessage = "清空失败：\(error.localizedDescription)"
        }
    }
}


// MARK: - NodeMarkdown -> Standard Markdown Migration Service

nonisolated enum TeachingNodeToMarkdownMigrationService {
    struct LessonPlanMigrationReport {
        let sourceRootURL: URL
        let targetRootURL: URL
        let convertedPlanCount: Int
        let h3PackageCount: Int
        let copiedAssetCount: Int
        let skippedOrFailedItems: [String]
    }

    struct NotebookMigrationReport {
        let convertedStudentCount: Int
        let h3PackageCount: Int
        let skippedOrFailedItems: [String]
    }

    static func convertLessonPlans() throws -> LessonPlanMigrationReport {
        let fm = FileManager.default
        let targetRoot = try LessonPlanStorage.lessonPlanRootURL(fileManager: fm)
        let sourceRoot = targetRoot.deletingLastPathComponent().appendingPathComponent("node教案", isDirectory: true)

        if !fm.fileExists(atPath: sourceRoot.path) {
            if fm.fileExists(atPath: targetRoot.path) {
                try fm.moveItem(at: targetRoot, to: sourceRoot)
            } else {
                try fm.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
            }
            try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        } else if !fm.fileExists(atPath: targetRoot.path) {
            try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        }

        // node教案 已备份存在时，清理 教案 目录下残留的旧 NodeMarkdown CSV 文件
        if fm.fileExists(atPath: sourceRoot.path),
           let targetEnum = fm.enumerator(
               at: targetRoot,
               includingPropertiesForKeys: [.isDirectoryKey],
               options: [.skipsHiddenFiles]
           ) {
            for case let fileURL as URL in targetEnum {
                let isDirectory = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if !isDirectory, fileURL.pathExtension.lowercased() == "csv" {
                    try? fm.removeItem(at: fileURL)
                }
            }
        }

        var convertedPlanCount = 0
        var h3PackageCount = 0
        var copiedAssetCount = 0
        var skippedOrFailedItems: [String] = []
        var touchedLessonFolders: Set<URL> = []

        guard let enumerator = fm.enumerator(
            at: sourceRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            for folder in touchedLessonFolders.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            _ = try? TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(for: folder)
        }

        return LessonPlanMigrationReport(
                sourceRootURL: sourceRoot,
                targetRootURL: targetRoot,
                convertedPlanCount: 0,
                h3PackageCount: 0,
                copiedAssetCount: 0,
                skippedOrFailedItems: []
            )
        }

        let sourcePrefix = sourceRoot.standardizedFileURL.path + "/"
        for case let fileURL as URL in enumerator {
            let isDirectory = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory { continue }
            let standardizedPath = fileURL.standardizedFileURL.path
            guard standardizedPath.hasPrefix(sourcePrefix) else { continue }
            let relativePath = String(standardizedPath.dropFirst(sourcePrefix.count))

            if fileURL.pathExtension.lowercased() == "csv" {
                do {
                    let (doc, _) = try NodeMarkdownFileManager.read(fileURL: fileURL)
                    let converted = renderMarkdown(from: doc, includeSourceLink: false)
                    let relativeMD = replaceCSVExtensionWithMD(relativePath)
                    let destURL = targetRoot.appendingPathComponent(relativeMD, isDirectory: false)
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard !fm.fileExists(atPath: destURL.path) else { continue }
                    try Data(converted.markdown.utf8).write(to: destURL, options: .withoutOverwriting)
                    if let folder = TeachingMarkdownLabStorage.lessonPlanFolder(for: destURL) {
                        touchedLessonFolders.insert(folder)
                    } else if let labDoc = try? TeachingMarkdownLabDocument(source: converted.markdown) {
                        _ = try? TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: labDoc, planURL: destURL)
                    }
                    convertedPlanCount += 1
                    h3PackageCount += converted.h3Count
                } catch {
                    skippedOrFailedItems.append("跳过 CSV（\(relativePath)）：\(error.localizedDescription)")
                }
            } else {
                let destURL = targetRoot.appendingPathComponent(relativePath, isDirectory: false)
                if fm.fileExists(atPath: destURL.path) {
                    continue
                }
                do {
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: fileURL, to: destURL)
                    copiedAssetCount += 1
                } catch {
                    skippedOrFailedItems.append("复制失败（\(relativePath)）：\(error.localizedDescription)")
                }
            }
        }

        for folder in touchedLessonFolders.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            _ = try? TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(for: folder)
        }

        return LessonPlanMigrationReport(
            sourceRootURL: sourceRoot,
            targetRootURL: targetRoot,
            convertedPlanCount: convertedPlanCount,
            h3PackageCount: h3PackageCount,
            copiedAssetCount: copiedAssetCount,
            skippedOrFailedItems: skippedOrFailedItems
        )
    }

    static func convertAllStudentNotebooks() throws -> NotebookMigrationReport {
        let fm = FileManager.default
        let studentsRoot = try ArchiveStorage.ensureArchiveRoot().appendingPathComponent("学生", isDirectory: true)
        guard fm.fileExists(atPath: studentsRoot.path) else {
            return NotebookMigrationReport(convertedStudentCount: 0, h3PackageCount: 0, skippedOrFailedItems: [])
        }

        let studentFolders = try fm.contentsOfDirectory(
            at: studentsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }

        var convertedStudentCount = 0
        var h3PackageCount = 0
        var skippedOrFailedItems: [String] = []

        for folder in studentFolders {
            let files = (try? fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []

            let csvNotebooks = files.filter {
                $0.lastPathComponent.hasPrefix("随堂笔记_") && $0.pathExtension.lowercased() == "csv"
            }

            for csvURL in csvNotebooks {
                do {
                    let (doc, _) = try NodeMarkdownFileManager.read(fileURL: csvURL)
                    let converted = renderMarkdown(from: doc, includeSourceLink: true)
                    let stem = csvURL.deletingPathExtension().lastPathComponent
                    let extractedName = stem.hasPrefix("随堂笔记_")
                        ? String(stem.dropFirst("随堂笔记_".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        : ""
                    let studentName = extractedName.isEmpty ? folder.lastPathComponent : extractedName
                    let destURL = folder.appendingPathComponent("随堂笔记·\(studentName).随堂.MD", isDirectory: false)
                    guard !fm.fileExists(atPath: destURL.path) else { continue }
                    try Data(converted.markdown.utf8).write(to: destURL, options: .withoutOverwriting)
                    convertedStudentCount += 1
                    h3PackageCount += converted.h3Count
                } catch {
                    skippedOrFailedItems.append("转换失败（\(folder.lastPathComponent)/\(csvURL.lastPathComponent)）：\(error.localizedDescription)")
                }
            }
        }

        return NotebookMigrationReport(
            convertedStudentCount: convertedStudentCount,
            h3PackageCount: h3PackageCount,
            skippedOrFailedItems: skippedOrFailedItems
        )
    }

    private static func renderMarkdown(
        from document: NodeMarkdownDocument,
        includeSourceLink: Bool
    ) -> (markdown: String, h3Count: Int) {
        var lines: [String] = []
        var h3Count = 0

        for node in document.nodes {
            let text = node.text
            switch node.level {
            case 1...6:
                let hashes = String(repeating: "#", count: node.level)
                lines.append("\(hashes) \(text)")
                if node.level == 3 {
                    h3Count += 1
                    if includeSourceLink {
                        let sourceUUID = UUID(uuidString: node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)) ?? node.id
                        let mappedPath = normalizedLessonSourcePath(node.sourceFile)
                        let link = TeachingMarkdownLabDocument.Source(path: mappedPath, id: sourceUUID)
                        lines.append(TeachingMarkdownLabDocument.comment(id: sourceUUID, source: link))
                    } else {
                        lines.append(TeachingMarkdownLabDocument.comment(id: node.id, source: nil))
                    }
                }
            case 7...11:
                let indent = String(repeating: "  ", count: node.level - 7)
                lines.append("\(indent)- \(text)")
            case 12:
                lines.append("> \(text)")
            default:
                lines.append(text)
            }
        }

        let joined = lines.joined(separator: "\n")
        return (joined.hasSuffix("\n") || joined.isEmpty ? joined : joined + "\n", h3Count)
    }

    private static func replaceCSVExtensionWithMD(_ path: String) -> String {
        let lower = path.lowercased()
        if lower.hasSuffix(".csv") {
            return String(path.dropLast(4)) + ".md"
        }
        return path
    }

    struct MergeLessonPlansReport {
        let mergedLessonCount: Int
        let mergedChapterCount: Int
        let mergedImageCount: Int
        let updatedNotebookCount: Int
        let updatedSourceRefCount: Int
        let skippedOrFailedItems: [String]
    }

    static func listMergeableLessonFolders() -> [URL] {
        let fm = FileManager.default
        guard let root = try? LessonPlanStorage.lessonPlanRootURL(fileManager: fm),
              let items = try? fm.contentsOfDirectory(
                  at: root,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        return items
            .filter { url in
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return isDir && !TeachingMarkdownLabStorage.chapterFiles(in: url).isEmpty
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func mergeLessonPlanFolders(_ folders: [URL]) throws -> MergeLessonPlansReport {
        let fm = FileManager.default
        _ = try LessonPlanStorage.lessonPlanRootURL(fileManager: fm)

        var mergedLessonCount = 0
        var mergedChapterCount = 0
        var mergedImageCount = 0
        var sourceRewriteMap: [String: String] = [:]
        var skippedOrFailedItems: [String] = []
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "svg", "bmp", "tif", "tiff"]

        for folder in folders {
            let lessonName = folder.lastPathComponent
            let chapters = TeachingMarkdownLabStorage.chapterFiles(in: folder)
            guard !chapters.isEmpty else { continue }

            var sections: [String] = []
            let newSourcePath = "教案/\(lessonName).md"

            for chapterURL in chapters {
                do {
                    let raw = try String(contentsOf: chapterURL, encoding: .utf8)
                    let chapterTitle = chapterURL.deletingPathExtension().lastPathComponent
                    let body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if body.isEmpty {
                        sections.append("# \(chapterTitle)")
                    } else {
                        sections.append("# \(chapterTitle)\n\n\(body)")
                    }

                    let chapterFileName = chapterURL.lastPathComponent
                    let chapterCSVName = chapterTitle + ".csv"
                    let oldCandidates = [
                        "教案/\(lessonName)/\(chapterFileName)",
                        "\(lessonName)/\(chapterFileName)",
                        "教案/\(chapterFileName)",
                        chapterFileName,
                        "教案/\(lessonName)/\(chapterCSVName)",
                        "\(lessonName)/\(chapterCSVName)",
                        "教案/\(chapterCSVName)",
                        chapterCSVName
                    ]
                    for oldPath in oldCandidates {
                        sourceRewriteMap[oldPath] = newSourcePath
                    }
                } catch {
                    skippedOrFailedItems.append("读取失败（\(lessonName)/\(chapterURL.lastPathComponent)）：\(error.localizedDescription)")
                }
            }

            guard !sections.isEmpty else { continue }
            let mergedURL = folder.appendingPathComponent("\(lessonName).教案.MD", isDirectory: false)
            var mergedContent = sections.joined(separator: "\n\n") + "\n"

            // 合并图片：在 <教案文件夹>/<教案名>/Pic 下收集所有图片并改写引用路径
            let mergedAssetSubdir = folder.appendingPathComponent(lessonName, isDirectory: true)
            let mergedPicDir = mergedAssetSubdir.appendingPathComponent("Pic", isDirectory: true)
            let mergedPicStdPath = mergedPicDir.standardizedFileURL.path
            let folderPrefix = folder.standardizedFileURL.path + "/"
            var imageRewriteByRelPath: [String: String] = [:]
            var imageRewriteByFileName: [String: String] = [:]
            var movedSourceImages: [URL] = []

            if let enumerator = fm.enumerator(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let itemURL as URL in enumerator {
                    let isDir = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir { continue }
                    let stdPath = itemURL.standardizedFileURL.path
                    if stdPath.hasPrefix(mergedPicStdPath + "/") { continue }
                    guard imageExtensions.contains(itemURL.pathExtension.lowercased()) else { continue }

                    do {
                        try fm.createDirectory(at: mergedPicDir, withIntermediateDirectories: true)
                        let originalName = itemURL.lastPathComponent
                        let stem = itemURL.deletingPathExtension().lastPathComponent
                        let ext = itemURL.pathExtension
                        var finalName = originalName
                        var destURL = mergedPicDir.appendingPathComponent(finalName, isDirectory: false)
                        var suffix = 1
                        while fm.fileExists(atPath: destURL.path) {
                            let existingData = try? Data(contentsOf: destURL)
                            let incomingData = try? Data(contentsOf: itemURL)
                            if existingData == incomingData {
                                break
                            }
                            finalName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                            destURL = mergedPicDir.appendingPathComponent(finalName, isDirectory: false)
                            suffix += 1
                        }
                        if !fm.fileExists(atPath: destURL.path) {
                            try fm.copyItem(at: itemURL, to: destURL)
                        }
                        let newRelPath = "\(lessonName)/Pic/\(finalName)"
                        if stdPath.hasPrefix(folderPrefix) {
                            let oldRelPath = String(stdPath.dropFirst(folderPrefix.count))
                            imageRewriteByRelPath[oldRelPath] = newRelPath
                        }
                        if imageRewriteByFileName[originalName] == nil {
                            imageRewriteByFileName[originalName] = newRelPath
                        }
                        movedSourceImages.append(itemURL)
                        mergedImageCount += 1
                    } catch {
                        skippedOrFailedItems.append("合并图片失败（\(itemURL.lastPathComponent)）：\(error.localizedDescription)")
                    }
                }
            }

            if !imageRewriteByRelPath.isEmpty || !imageRewriteByFileName.isEmpty {
                mergedContent = rewriteMergedImageLinks(
                    in: mergedContent,
                    byRelPath: imageRewriteByRelPath,
                    byFileName: imageRewriteByFileName
                )
            }

            do {
                try Data(mergedContent.utf8).write(to: mergedURL, options: .atomic)
                if let mergedDoc = try? TeachingMarkdownLabDocument(source: mergedContent) {
                    _ = try? TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: mergedDoc, planURL: mergedURL)
                }
                for chapterURL in chapters where chapterURL.standardizedFileURL != mergedURL.standardizedFileURL {
                    try? fm.removeItem(at: chapterURL)
                }
                for oldImageURL in movedSourceImages {
                    try? fm.removeItem(at: oldImageURL)
                }
                mergedLessonCount += 1
                mergedChapterCount += chapters.count
            } catch {
                skippedOrFailedItems.append("写入失败（\(lessonName)/\(lessonName).md）：\(error.localizedDescription)")
            }
        }

        // 同步更新所有学生随堂笔记中的 SourceFile 引用
        var updatedNotebookCount = 0
        var updatedSourceRefCount = 0
        if !sourceRewriteMap.isEmpty,
           let archiveRoot = try? ArchiveStorage.ensureArchiveRoot() {
            let studentsRoot = archiveRoot.appendingPathComponent("学生", isDirectory: true)
            if let enumerator = fm.enumerator(
                at: studentsRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                let pattern = #"(<!--\s*teaching:[^>]*?\bsource=)([^;\s>]+)"#
                let regex = try? NSRegularExpression(pattern: pattern)
                for case let fileURL as URL in enumerator {
                    let isDir = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    guard !isDir,
                          fileURL.pathExtension.lowercased() == "md",
                          fileURL.lastPathComponent.hasPrefix("随堂笔记") else {
                        continue
                    }
                    guard let original = try? String(contentsOf: fileURL, encoding: .utf8),
                          let regex else {
                        continue
                    }
                    let nsOriginal = original as NSString
                    let matches = regex.matches(in: original, range: NSRange(location: 0, length: nsOriginal.length))
                    guard !matches.isEmpty else { continue }

                    var updated = original
                    var fileChanges = 0
                    for match in matches.reversed() {
                        let sourceRange = match.range(at: 2)
                        let oldSource = nsOriginal.substring(with: sourceRange)
                        if let newSource = sourceRewriteMap[oldSource], newSource != oldSource {
                            if let swiftRange = Range(sourceRange, in: updated) {
                                updated.replaceSubrange(swiftRange, with: newSource)
                                fileChanges += 1
                            }
                        }
                    }
                    if fileChanges > 0 {
                        do {
                            try Data(updated.utf8).write(to: fileURL, options: .atomic)
                            updatedNotebookCount += 1
                            updatedSourceRefCount += fileChanges
                        } catch {
                            skippedOrFailedItems.append("更新随堂笔记失败（\(fileURL.lastPathComponent)）：\(error.localizedDescription)")
                        }
                    }
                }
            }
        }

        return MergeLessonPlansReport(
            mergedLessonCount: mergedLessonCount,
            mergedChapterCount: mergedChapterCount,
            mergedImageCount: mergedImageCount,
            updatedNotebookCount: updatedNotebookCount,
            updatedSourceRefCount: updatedSourceRefCount,
            skippedOrFailedItems: skippedOrFailedItems
        )
    }

    private static func relativePath(from baseDir: URL, to targetFile: URL) -> String {
        let baseComponents = baseDir.standardizedFileURL.pathComponents
        let targetComponents = targetFile.standardizedFileURL.pathComponents
        var common = 0
        while common < baseComponents.count && common < targetComponents.count
                && baseComponents[common] == targetComponents[common] {
            common += 1
        }
        let upCount = baseComponents.count - common
        var parts = Array(repeating: "..", count: max(0, upCount))
        parts.append(contentsOf: targetComponents.dropFirst(common))
        return parts.joined(separator: "/")
    }

    private static func rewriteMergedImageLinks(
        in markdown: String,
        byRelPath: [String: String],
        byFileName: [String: String]
    ) -> String {
        var byLowerFileName: [String: String] = [:]
        for (k, v) in byFileName {
            byLowerFileName[k.lowercased()] = v
        }

        let encodePath: (String) -> String = { path in
            path.replacingOccurrences(of: " ", with: "%20")
        }

        let resolveTarget: (String) -> String? = { raw in
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasPrefix("<"), cleaned.hasSuffix(">") {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            // 去掉可能的 Markdown 图片 title（例如 path "title"）
            if let quoteIdx = cleaned.firstIndex(where: { $0 == "\"" || $0 == "'" }) {
                cleaned = String(cleaned[..<quoteIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let decoded = cleaned.removingPercentEncoding ?? cleaned
            var normalized = decoded.replacingOccurrences(of: "\\", with: "/")
            while normalized.hasPrefix("./") {
                normalized = String(normalized.dropFirst(2))
            }
            if let mapped = byRelPath[normalized] {
                return encodePath(mapped)
            }
            let fileName = (normalized as NSString).lastPathComponent
            if !fileName.isEmpty {
                if let mapped = byFileName[fileName] {
                    return encodePath(mapped)
                }
                if let mapped = byLowerFileName[fileName.lowercased()] {
                    return encodePath(mapped)
                }
            }
            return nil
        }

        var result = markdown
        // 1. Markdown 图片：![alt](url)
        if let mdRegex = try? NSRegularExpression(pattern: #"(!\[[^\]]*\]\()([^)\n]+)(\))"#) {
            let nsText = result as NSString
            let matches = mdRegex.matches(in: result, range: NSRange(location: 0, length: nsText.length))
            for match in matches.reversed() {
                let urlRange = match.range(at: 2)
                let rawURL = nsText.substring(with: urlRange)
                if let replacement = resolveTarget(rawURL), let swiftRange = Range(urlRange, in: result) {
                    result.replaceSubrange(swiftRange, with: replacement)
                }
            }
        }
        // 2. HTML 图片：<img ... src="url">
        if let htmlRegex = try? NSRegularExpression(pattern: #"(<img\b[^<>]*?\bsrc\s*=\s*["'])([^"']+)(["'])"#, options: [.caseInsensitive]) {
            let nsText = result as NSString
            let matches = htmlRegex.matches(in: result, range: NSRange(location: 0, length: nsText.length))
            for match in matches.reversed() {
                let urlRange = match.range(at: 2)
                let rawURL = nsText.substring(with: urlRange)
                if let replacement = resolveTarget(rawURL), let swiftRange = Range(urlRange, in: result) {
                    result.replaceSubrange(swiftRange, with: replacement)
                }
            }
        }
        return result
    }

    struct HighSchoolPhysicsFinalizeReport {
        let lessonFolderURL: URL
        let updatedFileCount: Int
        let repairedLinkCount: Int
        let issues: [String]
    }

    static func finalizeHighSchoolPhysics() throws -> HighSchoolPhysicsFinalizeReport {
        let lessonRoot = try LessonPlanStorage.lessonPlanRootURL()
        let studentsRoot = try ArchiveStorage.ensureArchiveRoot().appendingPathComponent("学生", isDirectory: true)
        return try repairHighSchoolPhysicsImageLinks(lessonRoot: lessonRoot, studentsRoot: studentsRoot)
    }

    static func repairHighSchoolPhysicsImageLinks(
        lessonRoot: URL,
        studentsRoot: URL
    ) throws -> HighSchoolPhysicsFinalizeReport {
        let fm = FileManager.default
        let folder = lessonRoot.appendingPathComponent("高中物理", isDirectory: true)
        let plan = folder.appendingPathComponent("高中物理.教案.MD")
        let assetFolder = folder.appendingPathComponent("高中物理", isDirectory: true)
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
        let assetEntries = try fm.contentsOfDirectory(at: assetFolder, includingPropertiesForKeys: [.isDirectoryKey], options: options)
        guard let pictures = try assetEntries.first(where: {
            try $0.lastPathComponent.lowercased() == "pic" && $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        }) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: assetFolder.appendingPathComponent("pic").path])
        }
        let images = try fm.contentsOfDirectory(at: pictures, includingPropertiesForKeys: [.isRegularFileKey], options: options)
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        let byName = Dictionary(uniqueKeysWithValues: images.map { ($0.lastPathComponent, $0) })
        let byLowerName = Dictionary(grouping: images) { $0.lastPathComponent.lowercased() }
        let markdownImage = try NSRegularExpression(pattern: #"(!\[(?:\\.|[^\]\\\r\n])*\])\\?\([ \t]*(<[^>\r\n]+>|[^\r\n)]+?)([ \t]+(?:"[^"\r\n]*"|'[^'\r\n]*'))?[ \t]*\\?\)"#)
        let htmlImage = try NSRegularExpression(pattern: #"(<img\b[^<>]*?\s+src\s*=\s*["'])([^"'\r\n]+)(["'])"#, options: [.caseInsensitive])
        let pathCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "%()'"))
        let folderPrefix = folder.standardizedFileURL.path + "/"
        let studentFolders = try fm.fileExists(atPath: studentsRoot.path)
            ? fm.contentsOfDirectory(at: studentsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: options)
                .filter { try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
            : []

        var updatedFileCount = 0
        var repairedLinkCount = 0
        var issues: [String] = []

        func repair(_ document: URL) throws {
            let original = try String(contentsOf: document, encoding: .utf8)
            let directory = document.deletingLastPathComponent()
            var updated = original
            var changes = 0
            var missingPaths: Set<String> = []
            for (regex, isMarkdown) in [(markdownImage, true), (htmlImage, false)] {
                let source = updated as NSString
                for match in regex.matches(in: updated, range: NSRange(location: 0, length: source.length)).reversed() {
                    let raw = source.substring(with: match.range(at: 2))
                    let angled = raw.hasPrefix("<") && raw.hasSuffix(">")
                    let path = angled ? String(raw.dropFirst().dropLast()) : raw
                    let decoded = path.removingPercentEncoding ?? path
                    let normalized = decoded.replacingOccurrences(of: "\\", with: "/")
                    guard !normalized.hasPrefix("/"), URLComponents(string: path)?.scheme == nil else { continue }
                    let oldURL = directory.appendingPathComponent(normalized).standardizedFileURL
                    let parts = normalized.split(separator: "/")
                    let namesPhysicsFolder = zip(parts, parts.dropFirst()).contains { $0 == "教案" && $1 == "高中物理" }
                    guard parts.dropLast().contains(where: { $0.lowercased() == "pic" }),
                          namesPhysicsFolder || oldURL.path.hasPrefix(folderPrefix) else { continue }

                    let name = oldURL.lastPathComponent
                    let candidates = byLowerName[name.lowercased()] ?? []
                    guard let image = byName[name] ?? (candidates.count == 1 ? candidates.first : nil) else {
                        missingPaths.insert(path)
                        continue
                    }
                    let relative = relativePath(from: directory, to: image)
                    let encoded = relative.unicodeScalars.map { scalar in
                        scalar.isASCII && !pathCharacters.contains(scalar)
                            ? String(format: "%%%02X", scalar.value)
                            : String(scalar)
                    }.joined()
                    guard let range = Range(match.range, in: updated) else { continue }
                    let prefix = source.substring(with: match.range(at: 1))
                    let suffix = match.range(at: 3).location == NSNotFound ? "" : source.substring(with: match.range(at: 3))
                    let destination = angled ? "<\(encoded)>" : encoded
                    let replacement = isMarkdown ? "\(prefix)(\(destination)\(suffix))" : "\(prefix)\(destination)\(suffix)"
                    guard updated[range] != replacement else { continue }
                    updated.replaceSubrange(range, with: replacement)
                    changes += 1
                }
            }
            if changes > 0 {
                try Data(updated.utf8).write(to: document, options: .atomic)
                updatedFileCount += 1
                repairedLinkCount += changes
            }
            issues.append(contentsOf: missingPaths.sorted().map { "\(document.path)：未找到唯一同名图片 \($0)" })
        }

        try repair(plan)
        for studentFolder in studentFolders {
            do {
                let notebooks = try fm.contentsOfDirectory(at: studentFolder, includingPropertiesForKeys: nil, options: options)
                    .filter { $0.pathExtension.lowercased() == "md" && $0.lastPathComponent.hasPrefix("随堂笔记") }
                for notebook in notebooks {
                    do {
                        try repair(notebook)
                    } catch {
                        issues.append("\(notebook.path)：\(error.localizedDescription)")
                    }
                }
            } catch {
                issues.append("\(studentFolder.path)：\(error.localizedDescription)")
            }
        }
        return HighSchoolPhysicsFinalizeReport(
            lessonFolderURL: folder,
            updatedFileCount: updatedFileCount,
            repairedLinkCount: repairedLinkCount,
            issues: issues
        )
    }

    private static func normalizedLessonSourcePath(_ rawSourceFile: String) -> String {
        var path = rawSourceFile
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        if path.isEmpty || path.contains("高中物理") {
            return "教案/高中物理.md"
        }
        path = replaceCSVExtensionWithMD(path)
        if !path.hasPrefix("教案/") {
            path = "教案/\(path)"
        }
        // 若对应教案文件夹已合并为同名 <教案名>.md，自动指向 教案/<教案名>.md
        let components = path.split(separator: "/").map(String.init)
        if components.count >= 3, components[0] == "教案" {
            let lessonName = components[1]
            if let root = try? LessonPlanStorage.lessonPlanRootURL() {
                let mergedInFolder = root
                    .appendingPathComponent(lessonName, isDirectory: true)
                    .appendingPathComponent("\(lessonName).教案.MD", isDirectory: false)
                if FileManager.default.fileExists(atPath: mergedInFolder.path) {
                    return "教案/\(lessonName).md"
                }
            }
        }
        return path
    }
}


@MainActor
enum LessonPlanOpenDiagnostics {
    private struct Trace {
        let fileName: String
        var events: [String] = []
    }

    private static var traces: [UUID: Trace] = [:]
    private static var order: [UUID] = []

    static func record(_ id: UUID, file: URL, stage: String, detail: String = "", since: ContinuousClock.Instant? = nil) {
        if traces[id] == nil {
            if order.count == 5 { traces.removeValue(forKey: order.removeFirst()) }
            order.append(id)
            traces[id] = Trace(fileName: file.lastPathComponent)
        }
        let duration = since.map { start in
            let value = start.duration(to: .now).components
            return String(format: " %.1f ms", Double(value.seconds) * 1_000 + Double(value.attoseconds) / 1e15)
        } ?? ""
        let summary = detail.isEmpty ? "" : " · " + detail
        guard var trace = traces[id], trace.events.count < 80 else { return }
        trace.events.append("- \(Date().formatted(.iso8601)) · \(stage)\(duration)\(summary)")
        traces[id] = trace
    }

    static func errorDetails(_ error: Error) -> String {
        let error = error as NSError
        let line = (error.userInfo["WKJavaScriptExceptionLineNumber"] as? NSNumber)
            .map { " · JavaScript 行 \($0)" } ?? ""
        return "\(error.domain) (\(error.code))" + line
    }

    private static let reportWriter = DispatchQueue(label: "teaching.lesson-plan-diagnostics")

    static func exportAutomatically(_ id: UUID) {
        guard let report = report(for: id) else { return }
        reportWriter.async {
            do {
                _ = try write(report)
            } catch {
                TeachingDebugLogStore.append("教案检测自动导出失败：\(error.localizedDescription)",
                                             category: "LessonPlanOpen", force: true)
            }
        }
    }

    static func export() throws -> URL {
        guard let id = order.last, let report = report(for: id) else {
            throw NSError(domain: "LessonPlanOpenDiagnostics", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "请先从「教案」打开一个 Markdown 文件，再导出检测。"
            ])
        }
        return try reportWriter.sync { try write(report) }
    }

    private static func report(for id: UUID) -> String? {
        guard let trace = traces[id] else { return nil }
        let body = trace.events.joined(separator: "\n")
        return "# 检测·教案\n\n文件 \(trace.fileName)\n\n\(body)\n"
    }

    private nonisolated static func write(_ report: String) throws -> URL {
        do {
            let url = try ArchiveStorage.ensureWorkspace().appendingPathComponent("检测.md")
            try report.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            let fallback = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
                .appendingPathComponent("ATeaching", isDirectory: true)
            try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            let url = fallback.appendingPathComponent("检测.md")
            try report.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
    }
}
