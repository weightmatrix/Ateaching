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
            }

            AppSettingsCard(title: "数据迁移与清洗", systemImage: "arrow.triangle.2.circlepath") {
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
                    subtitle: "合并图片、重链随堂笔记与教案并重建高中物理完成清单模板",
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

private struct TeachingHighSchoolPhysicsFinalizeActionView: View {
    @State private var statusMessage = ""
    @State private var isRunning = false
    @State private var showConfirmation = false
    @State private var reportLines: [String] = []

    var body: some View {
        AppSettingsPage(title: "高中物理收尾", subtitle: "图片合并、随堂笔记重链与完成清单模板重建") {
            AppSettingsCard(title: "一键收尾", systemImage: "checkmark.seal") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("1. 将「教案/高中物理」内所有图片合并至「高中物理/Pic」并改写图片链接；\n2. 将所有学生随堂笔记中的高中物理 H3 节点重新链接到「教案/高中物理.md」；\n3. 重新生成「教案_高中物理_模板.csv」并刷新所有学生的完成情况清单。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        guard TeachingClassSessionCenter.shared.session == nil else {
                            statusMessage = "正在上课或笔记中，不能执行收尾。请先关闭当前会话。"
                            return
                        }
                        showConfirmation = true
                    } label: {
                        Label("执行高中物理收尾", systemImage: "checkmark.seal")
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
            Text("将合并高中物理全部图片至 高中物理/Pic，重新链接所有学生随堂笔记到 教案/高中物理.md，并重建高中物理完成清单模板与学生完成情况清单。")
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
                    "合并图片数：\(report.mergedImageCount)",
                    "更新随堂笔记数：\(report.updatedNotebookCount)",
                    "重链 H3 引用数：\(report.relinkedH3Count)",
                    "重建完成清单模板行数：\(report.templateRowCount)",
                    "刷新学生完成清单数：\(report.syncedStudentChecklistCount)"
                ]
                if !report.skippedOrFailedItems.isEmpty {
                    lines.append("—— 跳过/失败明细 ——")
                    lines.append(contentsOf: report.skippedOrFailedItems.prefix(50))
                }
                DispatchQueue.main.async {
                    reportLines = lines
                    statusMessage = "高中物理收尾完成。"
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
            Text("将扫描全部学生目录下的「随堂笔记_*.csv」，生成同目录「随堂笔记·<学生名>.md」并保留原 CSV 文件不删。")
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
                    try Data(converted.markdown.utf8).write(to: destURL, options: .atomic)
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
                    let destURL = folder.appendingPathComponent("随堂笔记·\(studentName).md", isDirectory: false)
                    try Data(converted.markdown.utf8).write(to: destURL, options: .atomic)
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
        let lessonRoot = try LessonPlanStorage.lessonPlanRootURL(fileManager: fm)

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
            let mergedURL = folder.appendingPathComponent("\(lessonName).md", isDirectory: false)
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
        let mergedImageCount: Int
        let updatedNotebookCount: Int
        let relinkedH3Count: Int
        let templateRowCount: Int
        let syncedStudentChecklistCount: Int
        let skippedOrFailedItems: [String]
    }

    static func finalizeHighSchoolPhysics() throws -> HighSchoolPhysicsFinalizeReport {
        let fm = FileManager.default
        let lessonRoot = try LessonPlanStorage.lessonPlanRootURL(fileManager: fm)
        let lessonName = "高中物理"
        let folder = lessonRoot.appendingPathComponent(lessonName, isDirectory: true)
        guard fm.fileExists(atPath: folder.path) else {
            throw NSError(
                domain: "TeachingNodeToMarkdownMigrationService",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "未找到教案目录：\(folder.path)"]
            )
        }

        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "svg", "bmp", "tif", "tiff"]
        let mergedPicDir = folder
            .appendingPathComponent(lessonName, isDirectory: true)
            .appendingPathComponent("Pic", isDirectory: true)
        let mergedPicStdPath = mergedPicDir.standardizedFileURL.path
        let folderPrefix = folder.standardizedFileURL.path + "/"

        var mergedImageCount = 0
        var imageRewriteByRelPath: [String: String] = [:]
        var imageRewriteByFileName: [String: String] = [:]
        var movedSourceImages: [URL] = []
        var skippedOrFailedItems: [String] = []

        // 1. 合并高中物理目录下所有图片至 高中物理/高中物理/Pic
        if let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let itemURL as URL in enumerator {
                let isDir = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir { continue }
                let stdPath = itemURL.standardizedFileURL.path
                if stdPath.hasPrefix(mergedPicStdPath + "/") {
                    let existingName = itemURL.lastPathComponent
                    if imageRewriteByFileName[existingName] == nil {
                        imageRewriteByFileName[existingName] = "\(lessonName)/Pic/\(existingName)"
                    }
                    continue
                }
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
                        if existingData == incomingData { break }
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

        // 改写高中物理文件夹内全部 .md 的图片链接并收集 H3 UUID
        let chapters = TeachingMarkdownLabStorage.chapterFiles(in: folder)
        var physicsH3UUIDs: Set<String> = []
        for mdURL in chapters {
            do {
                var content = try String(contentsOf: mdURL, encoding: .utf8)
                if !imageRewriteByRelPath.isEmpty || !imageRewriteByFileName.isEmpty {
                    let rewritten = rewriteMergedImageLinks(
                        in: content,
                        byRelPath: imageRewriteByRelPath,
                        byFileName: imageRewriteByFileName
                    )
                    if rewritten != content {
                        try Data(rewritten.utf8).write(to: mdURL, options: .atomic)
                        content = rewritten
                    }
                }
                if let doc = try? TeachingMarkdownLabDocument(source: content) {
                    for pkg in doc.packages {
                        if let id = pkg.id {
                            physicsH3UUIDs.insert(id.uuidString.lowercased())
                        }
                    }
                }
            } catch {
                skippedOrFailedItems.append("处理教案失败（\(mdURL.lastPathComponent)）：\(error.localizedDescription)")
            }
        }

        for oldImageURL in movedSourceImages {
            try? fm.removeItem(at: oldImageURL)
        }

        // 2. 重建高中物理完成清单模板（写入系统/模板/教案模板/教案_高中物理_模板.csv）
        let templateRows = try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(for: folder)

        // 3. 重新链接所有学生随堂笔记中的高中物理 H3 节点与图片链接，并刷新学生完成情况清单
        let canonicalSource = "教案/\(lessonName).md"
        let mainPlanURL = folder.appendingPathComponent("\(lessonName).md", isDirectory: false)
        let activePlanURL = fm.fileExists(atPath: mainPlanURL.path) ? mainPlanURL : (chapters.first ?? mainPlanURL)

        var updatedNotebookCount = 0
        var relinkedH3Count = 0
        var syncedStudentChecklistCount = 0

        if let archiveRoot = try? ArchiveStorage.ensureArchiveRoot() {
            let studentsRoot = archiveRoot.appendingPathComponent("学生", isDirectory: true)
            let studentFolders = ((try? fm.contentsOfDirectory(
                at: studentsRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []).filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            }

            let commentRegex = try? NSRegularExpression(pattern: #"<!--\s*teaching:([^>]+?)-->"#)

            for studentFolder in studentFolders {
                let studentName = studentFolder.lastPathComponent
                let files = (try? fm.contentsOfDirectory(
                    at: studentFolder,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                let mdNotebooks = files.filter {
                    $0.pathExtension.lowercased() == "md" && $0.lastPathComponent.hasPrefix("随堂笔记")
                }

                for notebookURL in mdNotebooks {
                    guard let original = try? String(contentsOf: notebookURL, encoding: .utf8),
                          let commentRegex else {
                        continue
                    }
                    let nsOriginal = original as NSString
                    let matches = commentRegex.matches(in: original, range: NSRange(location: 0, length: nsOriginal.length))
                    var updated = original
                    var fileChanges = 0

                    for match in matches.reversed() {
                        let fullRange = match.range(at: 0)
                        let body = nsOriginal.substring(with: match.range(at: 1))
                        let pairs = body.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        var idValue: String?
                        var sourceValue: String?
                        for pair in pairs {
                            if pair.hasPrefix("id=") {
                                idValue = String(pair.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                            } else if pair.hasPrefix("source=") {
                                sourceValue = String(pair.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                        guard let idValue, let uuid = UUID(uuidString: idValue) else { continue }
                        let shouldRelinkToPhysics = (sourceValue == nil || sourceValue?.isEmpty == true)
                            || (sourceValue?.contains(lessonName) == true)
                            || physicsH3UUIDs.contains(uuid.uuidString.lowercased())
                        if shouldRelinkToPhysics, sourceValue != canonicalSource {
                            let newComment = TeachingMarkdownLabDocument.comment(
                                id: uuid,
                                source: TeachingMarkdownLabDocument.Source(path: canonicalSource, id: uuid)
                            )
                            if let swiftRange = Range(fullRange, in: updated) {
                                updated.replaceSubrange(swiftRange, with: newComment)
                                fileChanges += 1
                            }
                        }
                    }

                    // 同步改写学生随堂笔记中的图片链接，指向合并后的 高中物理/高中物理/Pic/<文件名>
                    var studentImageByFileName: [String: String] = [:]
                    if let picItems = try? fm.contentsOfDirectory(at: mergedPicDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for picURL in picItems {
                            let rel = relativePath(from: studentFolder, to: picURL)
                            studentImageByFileName[picURL.lastPathComponent] = rel
                        }
                    }
                    if !studentImageByFileName.isEmpty {
                        let imageRewritten = rewriteMergedImageLinks(
                            in: updated,
                            byRelPath: [:],
                            byFileName: studentImageByFileName
                        )
                        if imageRewritten != updated {
                            updated = imageRewritten
                            fileChanges += 1
                        }
                    }

                    if fileChanges > 0 {
                        do {
                            try Data(updated.utf8).write(to: notebookURL, options: .atomic)
                            updatedNotebookCount += 1
                            relinkedH3Count += fileChanges
                        } catch {
                            skippedOrFailedItems.append("重链失败（\(studentName)/\(notebookURL.lastPathComponent)）：\(error.localizedDescription)")
                        }
                    }
                }

                if fm.fileExists(atPath: activePlanURL.path), !mdNotebooks.isEmpty {
                    do {
                        try TeachingMarkdownLabStorage.syncStudentCompletionChecklist(
                            in: studentFolder,
                            studentName: studentName,
                            planURL: activePlanURL
                        )
                        syncedStudentChecklistCount += 1
                    } catch {
                        skippedOrFailedItems.append("刷新完成清单失败（\(studentName)）：\(error.localizedDescription)")
                    }
                }
            }
        }

        return HighSchoolPhysicsFinalizeReport(
            lessonFolderURL: folder,
            mergedImageCount: mergedImageCount,
            updatedNotebookCount: updatedNotebookCount,
            relinkedH3Count: relinkedH3Count,
            templateRowCount: templateRows.count,
            syncedStudentChecklistCount: syncedStudentChecklistCount,
            skippedOrFailedItems: skippedOrFailedItems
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
                    .appendingPathComponent("\(lessonName).md", isDirectory: false)
                if FileManager.default.fileExists(atPath: mergedInFolder.path) {
                    return "教案/\(lessonName).md"
                }
            }
        }
        return path
    }
}
