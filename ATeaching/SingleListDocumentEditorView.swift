import SwiftUI
import UniformTypeIdentifiers
import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - 课反工具栏诊断·81 - 只记录课反编辑器与工具栏可见性，不修改行为
// MARK: - 单列表格编辑器 - v2 - Content专注编辑 + 工具栏对齐 + 图片导出
struct SingleListDocumentEditorView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject private var markdownSettings = MarkdownEditorSettingsCenter.shared

    let fileURL: URL
    var externalExportImageToken: Int = 0
    var showsReflectionSiblingNavigation: Bool = true
    var showsInlineReflectionNavigation: Bool = false
    var onCurrentFileChange: ((URL) -> Void)?
    var navigationTitleOverride: String?
    var onRequestClose: (() -> Void)?
    var onRequestToggleStudentInfo: (() -> Void)?
    var studentInfoToggleTitle: String = "主"
    var studentInfoToggleDisabled: Bool = false
    var onClose: (() -> Void)?
    var onSaveCourseExport: (() -> Void)?
    @State private var courseExport: CourseReflectionImage?
    @State private var showingCourseExporter = false
    @State private var confirmsReflectionRecycle = false
    @State private var didRecycleFile = false

    @State private var currentFileURL: URL
    @State private var reflectionSiblingFiles: [URL] = []

    @State private var rows: [SingleListDocumentRow] = []
    @State private var meta = SingleListDocumentMeta(id: UUID().uuidString, title: "", templateID: "", createdAt: "", type: "singlelist")
    @State private var styleMap: [String: SingleListRowConfig] = [:]
    @State private var titleStyle: SingleListTextStyle = .titleDefault
    @State private var isLoading = true
    @State private var statusMessage = ""
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var saveState: SaveState = .clean
    @AppStorage("SingleList.colorScheme") private var tableColorScheme: NodeMarkdownPreferredScheme = .system

    @State private var showSearchPopover = false
    @State private var searchText = ""
    @State private var searchMatchRanges: [NSRange] = []
    @State private var activeSearchMatchIndex = 0
    @State private var showTOCPopover = false
    @State private var showTableSettings = false
    @State private var editorSource = MarkdownEditorSource()
    @State private var targetOffset: Int?
    @StateObject private var commitBridge: MarkdownTextKit2CommitBridge

    init(
        fileURL: URL,
        externalExportImageToken: Int = 0,
        showsReflectionSiblingNavigation: Bool = true,
        showsInlineReflectionNavigation: Bool = false,
        onCurrentFileChange: ((URL) -> Void)? = nil,
        navigationTitleOverride: String? = nil,
        onRequestClose: (() -> Void)? = nil,
        onRequestToggleStudentInfo: (() -> Void)? = nil,
        studentInfoToggleTitle: String = "主",
        studentInfoToggleDisabled: Bool = false,
        onClose: (() -> Void)? = nil,
        onSaveCourseExport: (() -> Void)? = nil
    ) {
        let fileURL = ArchiveStorage.preferredSingleListDocument(fileURL)
        self.fileURL = fileURL
        self.externalExportImageToken = externalExportImageToken
        self.showsReflectionSiblingNavigation = showsReflectionSiblingNavigation
        self.showsInlineReflectionNavigation = showsInlineReflectionNavigation
        self.onCurrentFileChange = onCurrentFileChange
        self.navigationTitleOverride = navigationTitleOverride
        self.onRequestClose = onRequestClose
        self.onRequestToggleStudentInfo = onRequestToggleStudentInfo
        self.studentInfoToggleTitle = studentInfoToggleTitle
        self.studentInfoToggleDisabled = studentInfoToggleDisabled
        self.onClose = onClose
        self.onSaveCourseExport = onSaveCourseExport
        _currentFileURL = State(initialValue: fileURL)
        _commitBridge = StateObject(wrappedValue: MarkdownTextKit2CommitBridge(fileURL: fileURL))
    }

    private enum SaveState {
        case clean
        case dirty
        case saving
        case failed
    }

    var body: some View {
        editorBody.fileExporter(
            isPresented: $showingCourseExporter,
            document: courseExport,
            contentType: .png,
            defaultFilename: sanitizedExportFilename()
        ) { result in
            switch result {
            case .success:
                onSaveCourseExport?()
                statusMessage = "课反已导出"
            case .failure(let error):
                statusMessage = "导出失败：\(error.localizedDescription)"
            }
            courseExport = nil
        }
    }

    private var editorBody: some View {
        ZStack {
            SingleListVisualStyle.pageBackground

            VStack(spacing: 0) {
                if let onClose {
                    modalActionBar(onClose: onClose)
                }

                Text(meta.title.isEmpty ? TeachingMarkdownFileName.stem(currentFileURL) : meta.title)
                    .font(.custom(titleStyle.fontName, size: titleStyle.fontSize))
                    .foregroundStyle(colorFromHex(titleStyle.colorHex))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, editorHorizontalPadding)
                    .padding(.top, isCompactEditor ? 8 : 14)

                if showsInlineReflectionNavigation && showsReflectionNavigation {
                    HStack(spacing: 10) {
                        Button {
                            stepReflectionFile(delta: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(SingleListFloatingButtonStyle())
                        .disabled(reflectionSiblingFiles.count < 2)

                        Button {
                            stepReflectionFile(delta: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(SingleListFloatingButtonStyle())
                        .disabled(reflectionSiblingFiles.count < 2)

                        Spacer()

                        Button {
                            exportAsImage()
                        } label: {
                            Label("导出", systemImage: "square.and.arrow.up.on.square")
                        }
                        .buttonStyle(SingleListFloatingButtonStyle())
                    }
                    .padding(.horizontal, editorHorizontalPadding)
                    .padding(.bottom, 8)
                }

                ImmersiveMarkdownEditor(
                    source: $editorSource,
                    targetOffset: $targetOffset,
                    quickInputSettings: markdownSettings.quickInputSettings,
                    style: tableEditorStyle,
                    colorScheme: tableColorScheme.colorScheme ?? systemColorScheme,
                    activeSearchRange: activeSearchRange,
                    commitBridge: commitBridge,
                    documentURL: currentFileURL,
                    initialLine: 0,
                    isSingleListTable: true,
                    onScroll: { _ in }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, isCompactEditor ? 4 : 12)
                .padding(.top, 4)

                if !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: isCompactEditor ? 18 : 28, style: .continuous))
            .padding(isCompactEditor ? 4 : 12)
        }
        .navigationTitle(
            navigationTitleOverride
                ?? (meta.title.isEmpty ? currentFileURL.lastPathComponent : meta.title)
        )
        .toolbar {
            if let onRequestClose {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: onRequestClose)
                }
            }
            if onClose == nil {
                if showsReflectionNavigation {
                    ToolbarItemGroup(placement: .secondaryAction) {
                        Button {
                            stepReflectionFile(delta: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help("上一个课反")
                        .disabled(reflectionSiblingFiles.count < 2)

                        Button {
                            stepReflectionFile(delta: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .help("下一个课反")
                        .disabled(reflectionSiblingFiles.count < 2)
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    Button { showSearchPopover.toggle() } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(SingleListFloatingButtonStyle())
                    .help("搜索")
                    .popover(isPresented: $showSearchPopover) {
                        searchPanel
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    tableSettingsButton
                }

                ToolbarItem(placement: .primaryAction) {
                    tableColorSchemeButton
                }

                ToolbarItem(placement: .primaryAction) {
                    Button { showTOCPopover.toggle() } label: {
                        Image(systemName: "list.bullet.rectangle")
                    }
                    .buttonStyle(SingleListFloatingButtonStyle())
                    .help("TOC")
                    .popover(isPresented: $showTOCPopover) {
                        tocPanel
                    }
                }

                ToolbarItem(placement: .primaryAction) {
                    Button { exportAsImage() } label: {
                        Image(systemName: "square.and.arrow.up.on.square")
                    }
                    .buttonStyle(SingleListFloatingButtonStyle(prominent: true))
                    .help("导出图片")
                }

                ToolbarItem(placement: .primaryAction) {
                    Button { saveAfterCommittingEditor() } label: {
                        Image(systemName: saveIconName)
                    }
                    .buttonStyle(SingleListFloatingButtonStyle(prominent: true))
                    .help("保存")
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
            if onClose == nil, let onRequestToggleStudentInfo {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: onRequestToggleStudentInfo) {
                        Label(
                            studentInfoToggleTitle,
                            systemImage: studentInfoToggleTitle == "课反" ? "doc.text" : "person.text.rectangle"
                        )
                    }
                    .disabled(studentInfoToggleDisabled)
                }
            }
        }
        .sheet(isPresented: $showTableSettings) {
            SingleListParagraphSettings(
                spacing: Binding(get: { markdownSettings.tableParagraphSpacing }, set: markdownSettings.updateTableParagraphSpacing)
            )
            .markdownAdaptiveSheetSize(width: 500, height: 480)
        }
        .task { load() }
        .onChange(of: fileURL) { _, newURL in
            guard newURL.standardizedFileURL != currentFileURL.standardizedFileURL else { return }
            switchToFile(newURL)
        }
        .onChange(of: editorSource.text) { _, newText in
            guard !isLoading else { return }
            rows = TeachingSingleListMarkdown.applyEditableDocument(newText, to: rows)
            saveState = .dirty
            rebuildSearchMatches()
            scheduleAutoSave()
        }
        .onChange(of: searchText) { _, _ in
            rebuildSearchMatches()
        }
        .onChange(of: externalExportImageToken) { _, _ in
            exportAsImage()
        }
        .onDisappear {
            autoSaveTask?.cancel()
            if !didRecycleFile { saveBeforeClose() }
        }
        .alert("将上课信息移入回收站？", isPresented: $confirmsReflectionRecycle) {
            Button("取消", role: .cancel) {}
            Button("移入回收站", role: .destructive) { recycleReflectionFile() }
        } message: {
            Text(currentFileURL.lastPathComponent)
        }
        .onAppear {
            commitBridge.publishesChangesImmediately = true
        }
        .preferredColorScheme(tableColorScheme.colorScheme)
    }

    private var isCompactEditor: Bool {
        horizontalSizeClass == .compact
    }

    private var editorHorizontalPadding: CGFloat {
        isCompactEditor ? 10 : 18
    }

    private func modalActionBar(onClose: @escaping () -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button {
                    closeAfterSaving(onClose)
                } label: {
                    Label("关闭", systemImage: "xmark")
                }
                .buttonStyle(SingleListFloatingButtonStyle())

                if let onRequestToggleStudentInfo {
                    Button(action: onRequestToggleStudentInfo) {
                        Label(
                            studentInfoToggleTitle,
                            systemImage: studentInfoToggleTitle == "课反" ? "doc.text" : "person.text.rectangle"
                        )
                    }
                    .buttonStyle(SingleListFloatingButtonStyle())
                    .disabled(studentInfoToggleDisabled)
                }

                if showsReflectionNavigation {
                    Button {
                        stepReflectionFile(delta: -1)
                    } label: {
                        Label("上一个", systemImage: "chevron.left")
                    }
                    .buttonStyle(SingleListFloatingButtonStyle())
                    .disabled(reflectionSiblingFiles.count < 2)

                    Button {
                        stepReflectionFile(delta: 1)
                    } label: {
                        Label("下一个", systemImage: "chevron.right")
                    }
                    .buttonStyle(SingleListFloatingButtonStyle())
                    .disabled(reflectionSiblingFiles.count < 2)
                }

                if isReflectionFile(currentFileURL) {
                    Button(role: .destructive) {
                        confirmsReflectionRecycle = true
                    } label: {
                        Label("回收", systemImage: "trash")
                    }
                    .buttonStyle(SingleListFloatingButtonStyle())
                    .disabled(isLoading)
                }

                Spacer(minLength: 12)

                Button { showSearchPopover.toggle() } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(SingleListFloatingButtonStyle())
                .help("搜索")
                .popover(isPresented: $showSearchPopover) {
                    searchPanel
                }

                tableSettingsButton

                tableColorSchemeButton

                Button { showTOCPopover.toggle() } label: {
                    Image(systemName: "list.bullet.rectangle")
                }
                .buttonStyle(SingleListFloatingButtonStyle())
                .help("目录")
                .popover(isPresented: $showTOCPopover) {
                    tocPanel
                }

                Button { exportAsImage() } label: {
                    Label("导出", systemImage: "square.and.arrow.up.on.square")
                }
                .buttonStyle(SingleListFloatingButtonStyle(prominent: true))

                Button { saveAfterCommittingEditor() } label: {
                    Label("保存", systemImage: saveIconName)
                }
                .buttonStyle(SingleListFloatingButtonStyle(prominent: true))
                .keyboardShortcut("s", modifiers: .command)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.primary.opacity(0.035))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var tableSettingsButton: some View {
        Button {
            showTableSettings = true
        } label: {
            Image(systemName: "textformat")
        }
        .buttonStyle(SingleListFloatingButtonStyle())
        .help("表格文档设置")
        .accessibilityLabel("表格文档设置")
    }

    private var tableEditorStyle: MarkdownDocumentStyle {
        var style = MarkdownDocumentStyle()
        let firstConfig = rows.first.flatMap { styleMap[$0.id] } ?? .default
        let keyStyle = MarkdownRoleStyle(
            fontName: firstConfig.keyNameStyle.fontName,
            fontSize: firstConfig.keyNameStyle.fontSize,
            color: colorFromHex(firstConfig.keyNameStyle.colorHex),
            semanticColor: nil
        )
        let contentStyle = MarkdownRoleStyle(
            fontName: firstConfig.contentStyle.fontName,
            fontSize: firstConfig.contentStyle.fontSize,
            color: colorFromHex(firstConfig.contentStyle.colorHex),
            semanticColor: nil
        )
        for role in MarkdownStyleRole.structuredDisplayRoles {
            style.update(role == .h2 ? keyStyle : contentStyle, for: role)
        }
        style.immersiveLayouts = markdownSettings.tableParagraphSpacing.map(\.layout)
        style.immersiveShowsLineNumbers = false
        return style
    }

    private var activeSearchRange: NSRange? {
        guard searchMatchRanges.indices.contains(activeSearchMatchIndex) else { return nil }
        return searchMatchRanges[activeSearchMatchIndex]
    }

    private func load() {
        do {
            let loaded = try ArchiveStorage.readSingleListDocument(fileURL: currentFileURL)
            rows = loaded.0
            meta = loaded.1
            styleMap = meta.fieldStyles.merging(ArchiveStorage.singleListTemplateStyleMap(templateID: meta.templateID)) { _, current in current }
            titleStyle = meta.titleStyle ?? ArchiveStorage.singleListTemplateTitleStyle(templateID: meta.templateID)
            var nextSource = MarkdownEditorSource()
            nextSource.text = TeachingSingleListMarkdown.editableDocument(rows: loaded.0)
            editorSource = nextSource
            targetOffset = nil
            commitBridge.publishesChangesImmediately = true
            refreshReflectionSiblingFiles()
            saveState = .clean
            rebuildSearchMatches()
            isLoading = false
        } catch {
            statusMessage = error.localizedDescription
            saveState = .failed
            isLoading = false
            TeachingRuntimeLog.record("读取失败 \(currentFileURL.lastPathComponent)：\(error.localizedDescription)", category: "单列表格")
        }
    }

    @discardableResult
    private func saveCurrentDocument() -> Bool {
        guard !isLoading, !didRecycleFile else { return false }
        do {
            saveState = .saving
            rows = TeachingSingleListMarkdown.applyEditableDocument(editorSource.text, to: rows)
            let currentTitle = TeachingMarkdownFileName.stem(currentFileURL)
            meta.title = currentTitle
            try ArchiveStorage.writeSingleListDocument(fileURL: currentFileURL, rows: rows, meta: meta)
            statusMessage = "已保存"
            saveState = .clean
            return true
        } catch {
            statusMessage = error.localizedDescription
            saveState = .failed
            TeachingRuntimeLog.record("保存失败 \(currentFileURL.lastPathComponent)：\(error.localizedDescription)", category: "单列表格")
            return false
        }
    }

    private func save() {
        _ = saveCurrentDocument()
    }

    private func saveAfterCommittingEditor() {
        commitActiveEditorThen {
            save()
        }
    }

    private func recycleReflectionFile() {
        guard let onClose, isReflectionFile(currentFileURL) else { return }
        autoSaveTask?.cancel()
        commitActiveEditorThen {
            guard saveCurrentDocument() else { return }
            do {
                try RecycleBinManager.moveToRecycleBin(itemURL: currentFileURL)
                didRecycleFile = true
                onClose()
            } catch {
                statusMessage = "移入回收站失败：\(error.localizedDescription)"
            }
        }
    }

    private func closeAfterSaving(_ close: @escaping () -> Void) {
        autoSaveTask?.cancel()
        commitActiveEditorThen {
            guard saveCurrentDocument() else { return }
            close()
        }
    }

    private func saveBeforeClose() {
        commitBridge.commitPendingText()
        endCurrentEditing()
        _ = saveCurrentDocument()
    }

    private func endCurrentEditing() {
        #if os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #else
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        #endif
    }

    /// NSTextView/TextField结束编辑时才会提交仍在输入法或活动控件中的最后内容。
    /// 下一轮主线程再读取rows，保证保存、导出和切换文件使用同一份最新数据。
    private func commitActiveEditorThen(_ action: @escaping () -> Void) {
        commitBridge.commitPendingText()
        endCurrentEditing()
        DispatchQueue.main.async(execute: action)
    }

    private func scheduleAutoSave() {
        guard !isLoading else { return }
        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            await MainActor.run { save() }
        }
    }

    private var showsReflectionNavigation: Bool {
        // fileURL 是父视图当前选中文件的事实来源。弹窗首次展示时，SwiftUI 可能仍在
        // 恢复 currentFileURL 的旧 State，若用它判断会让课反导航按钮首帧缺失。
        showsReflectionSiblingNavigation && isReflectionFile(fileURL)
    }

    private func isReflectionFile(_ url: URL) -> Bool {
        TeachingMarkdownFileName.isReflection(url)
    }

    private func refreshReflectionSiblingFiles() {
        guard isReflectionFile(currentFileURL) else {
            reflectionSiblingFiles = []
            return
        }
        let siblings = ((try? FileManager.default.contentsOfDirectory(
            at: currentFileURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? [])
        .filter(isReflectionFile)
        reflectionSiblingFiles = TeachingMarkdownFileName.preferredCopies(siblings, kind: .table, legacyExtension: "csv")
            .sorted { TeachingMarkdownFileName.stem($0) < TeachingMarkdownFileName.stem($1) }
    }

    private func stepReflectionFile(delta: Int) {
        guard reflectionSiblingFiles.count > 1 else { return }
        let currentPath = currentFileURL.standardizedFileURL.path
        let currentIndex = reflectionSiblingFiles.firstIndex {
            $0.standardizedFileURL.path == currentPath
        } ?? 0
        let nextIndex = (currentIndex + delta + reflectionSiblingFiles.count) % reflectionSiblingFiles.count
        switchToFile(reflectionSiblingFiles[nextIndex])
    }

    private func switchToFile(_ url: URL) {
        guard url.standardizedFileURL != currentFileURL.standardizedFileURL else { return }
        autoSaveTask?.cancel()
        commitActiveEditorThen {
            guard saveCurrentDocument() else {
                return
            }
            currentFileURL = url
            rows = []
            styleMap = [:]
            titleStyle = .titleDefault
            editorSource = MarkdownEditorSource()
            targetOffset = nil
            statusMessage = ""
            isLoading = true
            onCurrentFileChange?(url)
            load()
        }
    }

    private var saveIconName: String {
        switch saveState {
        case .clean: return "checkmark.circle"
        case .dirty: return "circle.fill"
        case .saving: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var tableColorSchemeButton: some View {
        let appearance: (label: String, icon: String, next: NodeMarkdownPreferredScheme) = switch tableColorScheme {
        case .system: ("自动", "circle.lefthalf.filled", .dark)
        case .dark: ("恒深", "moon.fill", .light)
        case .light: ("恒浅", "sun.max.fill", .system)
        }
        return Button {
            tableColorScheme = appearance.next
        } label: {
            Image(systemName: appearance.icon)
        }
        .buttonStyle(SingleListFloatingButtonStyle())
        .help(appearance.label)
        .accessibilityLabel("表格深浅色")
        .accessibilityValue(appearance.label)
    }

    private var tocPanel: some View {
        List(Array(rows.enumerated()), id: \.element.id) { index, row in
            Button {
                if let offset = TeachingSingleListMarkdown.headerUTF16Offset(
                    forRowIndex: index,
                    in: editorSource.text,
                    rows: rows
                ) {
                    targetOffset = offset
                }
                showTOCPopover = false
            } label: {
                Text(row.keyName.isEmpty ? "词条 \(index + 1)" : row.keyName)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        }
        .frame(width: isCompactEditor ? 280 : 320, height: isCompactEditor ? 360 : 320)
    }

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("搜索词条/内容", text: $searchText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("命中 \(searchMatchRanges.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("上一个") { jumpSearchMatch(step: -1) }
                    .disabled(searchMatchRanges.isEmpty)
                Button("下一个") { jumpSearchMatch(step: 1) }
                    .disabled(searchMatchRanges.isEmpty)
            }
        }
        .padding(12)
        .frame(width: isCompactEditor ? 280 : 320)
    }

    private func rebuildSearchMatches() {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            searchMatchRanges = []
            activeSearchMatchIndex = 0
            return
        }
        let nsText = editorSource.text as NSString
        var ranges: [NSRange] = []
        var searchStart = 0
        while searchStart < nsText.length {
            let found = nsText.range(
                of: keyword,
                options: [.caseInsensitive],
                range: NSRange(location: searchStart, length: nsText.length - searchStart)
            )
            guard found.location != NSNotFound else { break }
            ranges.append(found)
            searchStart = found.location + max(1, found.length)
        }
        searchMatchRanges = ranges
        if activeSearchMatchIndex >= searchMatchRanges.count {
            activeSearchMatchIndex = 0
        }
    }

    private func jumpSearchMatch(step: Int) {
        guard !searchMatchRanges.isEmpty else { return }
        activeSearchMatchIndex = (activeSearchMatchIndex + step + searchMatchRanges.count) % searchMatchRanges.count
        targetOffset = searchMatchRanges[activeSearchMatchIndex].location
    }

    private func exportAsImage() {
        commitActiveEditorThen {
            guard saveCurrentDocument() else { return }
            performImageExport()
        }
    }

    private func performImageExport() {
        if onSaveCourseExport != nil {
            guard let data = makeExportImageData() else { return }
            courseExport = CourseReflectionImage(data: data)
            showingCourseExporter = true
            return
        }
        guard let data = makeExportImageData() else { return }
        let exportedURL = currentFileURL
        let requestedAt = Date()
        #if os(macOS)
        let suggestedName = sanitizedExportFilename()
        #else
        let suggestedName: String? = nil
        #endif
        do {
            try TeachingDocumentExportService.exportToWeChat(
                sourceFileURL: exportedURL,
                descriptor: TeachingDocumentExportDescriptor(
                    displayName: "PNG图片",
                    fileExtension: "png",
                    contentType: .png,
                    suggestedFileName: suggestedName
                ),
                onCompleted: {
                    TeachingReflectionTrackingStore.completeExport(of: exportedURL, requestedAt: requestedAt)
                },
                dataProvider: { data }
            )
            statusMessage = "已打开系统导出菜单"
        } catch {
            statusMessage = "导出失败：\(error.localizedDescription)"
            TeachingRuntimeLog.record("导出图片失败 \(exportedURL.lastPathComponent)：\(error.localizedDescription)", category: "单列表格")
        }
    }

    private func makeExportImageData() -> Data? {
        let uniformConfig = rows.first.flatMap { styleMap[$0.id] } ?? .default
        let exportView = SingleListExportSnapshotView(
            rows: rows,
            styleMap: styleMap,
            title: meta.title.isEmpty ? TeachingMarkdownFileName.stem(currentFileURL) : meta.title,
            titleStyle: titleStyle,
            uniformConfig: uniformConfig,
            paragraphSpacing: markdownSettings.tableParagraphSpacing
        )
        guard let data = TeachingTableImageExport.png(exportView, width: 1200) else {
            statusMessage = "导出失败：无法生成图片。"
            return nil
        }
        return data
    }

    private func sanitizedExportFilename() -> String {
        let rawTitle = meta.title.isEmpty ? TeachingMarkdownFileName.stem(currentFileURL) : meta.title
        let fallback = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "单列表格" : rawTitle
        let invalidCharacters = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let sanitized = fallback.components(separatedBy: invalidCharacters).joined(separator: "-")
        let trimmed = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "单列表格" : trimmed
    }
}

extension View {
    /// 表格和课反弹窗的统一尺寸边界：Mac保留可工作的最小窗口，
    /// iPhone/iPad只占系统实际提供的区域，禁止桌面尺寸把内容裁死。
    @ViewBuilder
    func singleListAdaptivePresentation(
        minWidth: CGFloat = 760,
        minHeight: CGFloat = 560
    ) -> some View {
        #if os(macOS)
        self.frame(minWidth: minWidth, minHeight: minHeight)
        #else
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        #endif
    }
}

func colorFromHex(_ hex: String) -> Color {
    let normalized = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalized == SingleListRowConfig.adaptiveColorToken || normalized == "#111111" || normalized == "111111" {
        return .primary
    }
    let value = normalized.replacingOccurrences(of: "#", with: "")
    guard let int = Int(value, radix: 16) else { return .primary }
    let r = Double((int >> 16) & 0xFF) / 255.0
    let g = Double((int >> 8) & 0xFF) / 255.0
    let b = Double(int & 0xFF) / 255.0
    return Color(red: r, green: g, blue: b)
}

private struct SingleListParagraphSettings: View {
    @Binding var spacing: [MarkdownTableParagraphSpacing]
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = MarkdownEditorSettingsCenter.shared

    var body: some View {
        NavigationStack {
            Form {
                MarkdownNamedPresetPicker(
                    titles: settings.tableBook.entries.map(\.name),
                    selected: settings.tableSelected,
                    onSelect: settings.selectTablePreset,
                    onCopy: settings.copyTablePreset,
                    onRename: settings.renameTablePreset,
                    onDelete: settings.deleteTablePreset
                )
                Section {
                    ForEach(MarkdownStyleRole.structuredDisplayRoles) { role in
                        if let index = MarkdownStyleRole.layoutRoles.firstIndex(of: role) {
                            DisclosureGroup(role.settingsLabel) {
                                HStack(alignment: .top, spacing: 12) {
                                    MarkdownStyleNumberField(title: "段前", unit: "pt", value: $spacing[index].before,
                                                             range: 0...60, presets: [0, 3, 6, 12, 18, 24])
                                    MarkdownStyleNumberField(title: "段后", unit: "pt", value: $spacing[index].after,
                                                             range: 0...60, presets: [0, 3, 6, 12, 18, 24])
                                    MarkdownStyleNumberField(title: "行间距", unit: "×", value: $spacing[index].lineHeight,
                                                             range: 0.5...3, presets: [1, 1.25, 1.5, 1.62, 2, 3])
                                    MarkdownStyleNumberField(title: "缩进", unit: "pt",
                                                             value: Binding(get: { spacing[index].indent ?? 0 }, set: { spacing[index].indent = $0 }),
                                                             range: 0...600, presets: [0, 12, 24, 36, 48, 60])
                                }
                            }
                        }
                    }
                } header: {
                    Text("分级样式")
                } footer: {
                    Text("Tab 降级：H3–H6 → 正文 1–5 → 引用（> ）；Shift+Tab 逐级回升")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("表格文档设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct SingleListFloatingButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .background(appHighlightBlue.opacity(prominent ? 0.20 : 0), in: shape)
            .floatingLightGlass(in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct SingleListMarkdownContentEditor: View {
    @Binding var text: String
    let documentURL: URL
    let title: String
    let fontSize: Double
    let textColorHex: String
    let fontName: String
    let shouldFocus: Bool
    let onBecameActive: () -> Void

    @State private var measuredHeight: CGFloat = 32
    @State private var showsMarkdownEditor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            #if os(macOS)
            SingleListMacContentTextView(
                text: $text,
                fontSize: fontSize,
                textColorHex: textColorHex,
                fontName: fontName,
                shouldFocus: shouldFocus && !showsMarkdownEditor,
                onBecameActive: onBecameActive,
                measuredHeight: $measuredHeight
            )
            .frame(height: max(32, measuredHeight))
            #else
            SingleListMobileContentTextView(
                text: $text,
                font: UIFont(name: fontName, size: fontSize) ?? .systemFont(ofSize: fontSize),
                color: UIColor(colorFromHex(textColorHex)),
                shouldFocus: shouldFocus && !showsMarkdownEditor,
                onBecameActive: onBecameActive
            )
            .frame(minHeight: 32)
            #endif
            Button("Markdown 编辑", systemImage: "pencil") {
                #if os(macOS)
                NSApp.keyWindow?.makeFirstResponder(nil)
                #else
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                #endif
                showsMarkdownEditor = true
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .sheet(isPresented: $showsMarkdownEditor) {
            SingleListFullMarkdownEditor(
                text: $text, documentURL: documentURL, title: title,
                contentStyle: MarkdownRoleStyle(fontName: fontName, fontSize: fontSize,
                                                color: colorFromHex(textColorHex), semanticColor: nil)
            )
        }
    }
}

private struct SingleListFullMarkdownEditor: View {
    @Binding var text: String
    let documentURL: URL
    let title: String
    let contentStyle: MarkdownRoleStyle

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var settings = MarkdownEditorSettingsCenter.shared
    @StateObject private var commitBridge: MarkdownTextKit2CommitBridge

    init(text: Binding<String>, documentURL: URL, title: String, contentStyle: MarkdownRoleStyle) {
        _text = text
        self.documentURL = documentURL
        self.title = title
        self.contentStyle = contentStyle
        _commitBridge = StateObject(wrappedValue: MarkdownTextKit2CommitBridge(fileURL: documentURL))
    }

    private var source: Binding<MarkdownEditorSource> {
        Binding {
            var source = MarkdownEditorSource()
            source.text = text
            return source
        } set: { text = TeachingSingleListMarkdown.constrainedContent($0.text) }
    }

    private var style: MarkdownDocumentStyle {
        var style = settings.documentStyle(isLessonLab: false)
        style.body = contentStyle
        style.body2 = contentStyle
        style.body3 = contentStyle
        style.body4 = contentStyle
        style.body5 = contentStyle
        style.immersiveShowsLineNumbers = false
        return style
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title.isEmpty ? "Markdown" : title).font(.headline)
                Spacer()
                Button("完成") {
                    commitBridge.commitPendingText()
                    dismiss()
                }
            }
            .padding(12)
            Divider()
            ImmersiveMarkdownEditor(
                source: source, targetOffset: .constant(nil),
                quickInputSettings: settings.quickInputSettings, style: style, colorScheme: scheme,
                activeSearchRange: nil, commitBridge: commitBridge, documentURL: documentURL, initialLine: 0,
                isSingleListTable: true,
                onScroll: { _ in }
            )
        }
        .singleListAdaptivePresentation(minWidth: 660, minHeight: 480)
        .onAppear { commitBridge.publishesChangesImmediately = true }
        .onDisappear { commitBridge.commitPendingText() }
    }
}

#if os(macOS)
private typealias SingleListContentFont = NSFont
#else
private typealias SingleListContentFont = UIFont
#endif

private final class SingleListHangingIndent {
    private static let marker = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-+*]|[0-9]{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)
    private var lastText: String?
    private var lastFont: SingleListContentFont?

    func apply(to storage: NSTextStorage, font: SingleListContentFont) {
        guard lastText != storage.string || lastFont != font else { return }
        lastText = storage.string
        lastFont = font
        let source = storage.string as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        guard fullRange.length > 0 else { return }
        storage.beginEditing()
        storage.removeAttribute(.paragraphStyle, range: fullRange)
        source.enumerateSubstrings(in: fullRange, options: .byLines) { line, _, fullLine, _ in
            guard let line,
                  let prefix = Self.marker.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) else {
                return
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.headIndent = (line as NSString).substring(with: prefix.range)
                .size(withAttributes: [.font: font]).width
            storage.addAttribute(.paragraphStyle, value: paragraph, range: fullLine)
        }
        storage.endEditing()
    }
}

#if os(iOS)
private struct SingleListMobileContentTextView: UIViewRepresentable {
    @Binding var text: String
    let font: UIFont
    let color: UIColor
    let shouldFocus: Bool
    let onBecameActive: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.smartInsertDeleteType = .no
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.markedTextRange == nil {
            if view.font != font { view.font = font }
            if view.textColor != color { view.textColor = color }
            if view.text != text { view.text = text }
            context.coordinator.indent.apply(to: view.textStorage, font: font)
        }
        if shouldFocus, view.window != nil, !view.isFirstResponder { view.becomeFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SingleListMobileContentTextView
        let indent = SingleListHangingIndent()

        init(parent: SingleListMobileContentTextView) { self.parent = parent }

        func textViewDidBeginEditing(_ view: UITextView) { parent.onBecameActive() }

        func textViewDidChange(_ view: UITextView) {
            guard view.markedTextRange == nil else { return }
            indent.apply(to: view.textStorage, font: parent.font)
            view.invalidateIntrinsicContentSize()
            parent.text = view.text
        }

        func textViewDidEndEditing(_ view: UITextView) {
            parent.text = view.text
        }
    }
}
#endif

#if os(macOS)
private struct SingleListMacContentTextView: NSViewRepresentable {
    @Binding var text: String
    let fontSize: Double
    let textColorHex: String
    let fontName: String
    let shouldFocus: Bool
    let onBecameActive: () -> Void
    @Binding var measuredHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            measuredHeight: $measuredHeight,
            onBecameActive: onBecameActive
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = SingleListForwardingScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = SingleListAutoContinueTextView()
        textView.onMouseActivation = {
            context.coordinator.notifyBecameActive()
        }
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        textView.string = text
        applyBaseTypography(to: textView)

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.applyHangingIndent(to: textView)
        scrollView.onLayout = { [weak coordinator = context.coordinator, weak scrollView] in
            guard let coordinator, let scrollView else { return }
            coordinator.updateMeasuredHeight(in: scrollView)
        }
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else { return }
        context.coordinator.update(
            text: $text,
            measuredHeight: $measuredHeight,
            onBecameActive: onBecameActive
        )
        context.coordinator.syncExternalTextIfNeeded(text, into: textView)
        applyBaseTypography(to: textView)
        context.coordinator.applyHangingIndent(to: textView)
        if shouldFocus, let window = textView.window, window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        }
        DispatchQueue.main.async { [weak coordinator = context.coordinator, weak nsView] in
            guard let coordinator, let nsView else { return }
            coordinator.updateMeasuredHeight(in: nsView)
        }
    }

    private func applyBaseTypography(to textView: NSTextView) {
        let font = NSFont(name: fontName, size: fontSize) ?? .systemFont(ofSize: fontSize)
        let color = NSColor(colorFromHex(textColorHex))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        textView.font = font
        textView.textColor = color
        textView.defaultParagraphStyle = paragraph
        var attrs = textView.typingAttributes
        attrs[.font] = font
        attrs[.foregroundColor] = color
        attrs[.paragraphStyle] = paragraph
        textView.typingAttributes = attrs
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private var textBinding: Binding<String>
        private var measuredHeightBinding: Binding<CGFloat>
        weak var textView: NSTextView?
        private var onBecameActive: () -> Void
        private var currentText: String
        private var isEditing = false
        private let indent = SingleListHangingIndent()

        init(
            text: Binding<String>,
            measuredHeight: Binding<CGFloat>,
            onBecameActive: @escaping () -> Void
        ) {
            textBinding = text
            measuredHeightBinding = measuredHeight
            currentText = text.wrappedValue
            self.onBecameActive = onBecameActive
        }

        func update(
            text: Binding<String>,
            measuredHeight: Binding<CGFloat>,
            onBecameActive: @escaping () -> Void
        ) {
            textBinding = text
            measuredHeightBinding = measuredHeight
            self.onBecameActive = onBecameActive
        }

        func notifyBecameActive() {
            onBecameActive()
        }

        func syncExternalTextIfNeeded(_ externalText: String, into textView: NSTextView) {
            if textView.markedRange().location != NSNotFound {
                currentText = textView.string
                return
            }

            if textView.string == externalText {
                currentText = externalText
                return
            }

            if isEditing, externalText != currentText {
                return
            }

            textView.string = externalText
            currentText = externalText
        }

        func applyHangingIndent(to textView: NSTextView) {
            guard textView.markedRange().location == NSNotFound,
                  let font = textView.font, let storage = textView.textStorage else { return }
            indent.apply(to: storage, font: font)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            currentText = textView.string
            applyHangingIndent(to: textView)
            if let scrollView = textView.enclosingScrollView {
                updateMeasuredHeight(in: scrollView)
            }
            guard textView.markedRange().location == NSNotFound else { return }
            commitCurrentText(from: textView)
        }

        func textDidBeginEditing(_ notification: Notification) {
            if let textView {
                currentText = textView.string
            }
            isEditing = true
            onBecameActive()
        }

        func textShouldEndEditing(_ textObject: NSText) -> Bool {
            if let textView = textObject as? NSTextView {
                commitCurrentText(from: textView, acceptingMarkedText: true)
            }
            return true
        }

        func textDidEndEditing(_ notification: Notification) {
            if let textView {
                commitCurrentText(from: textView)
            }
            isEditing = false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView, let font = textView.font else { return }
            var attrs = textView.typingAttributes
            attrs[.font] = font
            if let color = textView.textColor {
                attrs[.foregroundColor] = color
            }
            if let paragraph = textView.defaultParagraphStyle {
                attrs[.paragraphStyle] = paragraph
            }
            textView.typingAttributes = attrs
        }

        private func commitCurrentText(from textView: NSTextView, acceptingMarkedText: Bool = false) {
            if acceptingMarkedText, textView.markedRange().location != NSNotFound {
                textView.unmarkText()
            }
            currentText = textView.string
            if textBinding.wrappedValue != currentText {
                textBinding.wrappedValue = currentText
            }
        }

        func updateMeasuredHeight(in scrollView: NSScrollView) {
            guard let textView,
                  let textContainer = textView.textContainer,
                  let layoutManager = textView.layoutManager else { return }
            let availableWidth = max(1, scrollView.contentSize.width - textView.textContainerInset.width * 2)
            if abs(textContainer.containerSize.width - availableWidth) > 0.5 {
                textContainer.containerSize = NSSize(width: availableWidth, height: CGFloat.greatestFiniteMagnitude)
            }
            layoutManager.ensureLayout(for: textContainer)
            var usedHeight = layoutManager.usedRect(for: textContainer).height
            if let font = textView.font, textView.string.hasSuffix("\n") {
                let expectedExtraHeight = layoutManager.defaultLineHeight(for: font)
                let extraHeight = layoutManager.extraLineFragmentRect.height
                if extraHeight < expectedExtraHeight - 0.5 {
                    usedHeight += (expectedExtraHeight - extraHeight)
                }
            }
            let verticalInsets = textView.textContainerInset.height * 2
            let nextHeight = ceil(max(32, usedHeight + verticalInsets + 4))
            if abs(textView.frame.height - nextHeight) > 0.5 {
                textView.frame.size.height = nextHeight
            }
            if scrollView.contentView.bounds.origin != .zero {
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            if abs(measuredHeightBinding.wrappedValue - nextHeight) > 0.5 {
                measuredHeightBinding.wrappedValue = nextHeight
            }
        }
    }
}

private final class SingleListForwardingScrollView: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        if let textView = documentView as? NSTextView {
            textView.frame.size.width = contentSize.width
        }
        if contentView.bounds.origin != .zero {
            contentView.scroll(to: .zero)
            reflectScrolledClipView(contentView)
        }
        onLayout?()
    }

    override func scrollWheel(with event: NSEvent) {
        if let parentScrollView = firstParentScrollView() {
            parentScrollView.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }

    private func firstParentScrollView() -> NSScrollView? {
        var current = superview
        while let view = current {
            if let scrollView = view as? NSScrollView {
                return scrollView
            }
            if let enclosing = view.enclosingScrollView, enclosing !== self {
                return enclosing
            }
            current = view.superview
        }
        return nil
    }
}

private final class SingleListAutoContinueTextView: NSTextView {
    var onMouseActivation: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseActivation?()
        super.mouseDown(with: event)
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        // 高度由外层 measuredHeight 完整撑开，禁止内层 NSScrollView 局部滚动引起外层 List 跳动
    }

    override func insertNewline(_ sender: Any?) {
        if applyAutoContinueRule() {
            return
        }
        super.insertNewline(sender)
    }

    private func applyAutoContinueRule() -> Bool {
        let nsText = string as NSString
        let selection = selectedRange()
        guard selection.length == 0 else { return false }

        let baseLocation = max(0, min(selection.location, nsText.length))
        let lineAnchor = max(0, min(baseLocation > 0 ? baseLocation - 1 : baseLocation, nsText.length))
        let lineRange = nsText.lineRange(for: NSRange(location: lineAnchor, length: 0))

        var line = nsText.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }

        guard baseLocation == lineRange.location + (line as NSString).length else { return false }
        guard let marker = parseMarker(in: line) else { return false }

        if marker.hasContent {
            let insertion = "\n\(marker.nextMarker)"
            textStorage?.replaceCharacters(in: selection, with: insertion)
            setSelectedRange(NSRange(location: baseLocation + (insertion as NSString).length, length: 0))
            didChangeText()
            return true
        }

        let markerRange = NSRange(location: lineRange.location, length: marker.markerLength)
        textStorage?.replaceCharacters(in: markerRange, with: "")
        let adjustedLocation = baseLocation - marker.markerLength
        textStorage?.replaceCharacters(in: NSRange(location: adjustedLocation, length: 0), with: "\n")
        setSelectedRange(NSRange(location: adjustedLocation + 1, length: 0))
        didChangeText()
        return true
    }

    private func parseMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        if let numbered = parseNumberedMarker(in: line) {
            return numbered
        }
        if let bullet = parseFixedMarker(in: line, markerBody: "- ") {
            return bullet
        }
        if let quote = parseFixedMarker(in: line, markerBody: "> ") {
            return quote
        }
        if let comment = parseCommentMarker(in: line) {
            return comment
        }
        return nil
    }

    private func parseNumberedMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        let chars = Array(line)
        var index = 0

        while index < chars.count, chars[index] == " " { index += 1 }
        let numberStart = index
        while index < chars.count, chars[index].isNumber { index += 1 }
        guard index > numberStart else { return nil }
        guard index < chars.count, chars[index] == "." else { return nil }
        guard index + 1 < chars.count, chars[index + 1] == " " else { return nil }

        let number = Int(String(chars[numberStart..<index])) ?? 1
        let content = String(chars[(index + 2)...]).trimmingCharacters(in: .whitespaces)
        let indent = String(chars[0..<numberStart])
        let next = "\(indent)\(number + 1). "
        return (next, index + 2, !content.isEmpty)
    }

    private func parseFixedMarker(in line: String, markerBody: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        let indentCount = line.prefix { $0 == " " }.count
        let indent = String(repeating: " ", count: indentCount)
        let remaining = String(line.dropFirst(indentCount))
        guard remaining.hasPrefix(markerBody) else { return nil }
        let markerLength = indentCount + markerBody.count
        let content = String(remaining.dropFirst(markerBody.count)).trimmingCharacters(in: .whitespaces)
        return (indent + markerBody, markerLength, !content.isEmpty)
    }

    private func parseCommentMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        let indentCount = line.prefix { $0 == " " }.count
        let indent = String(repeating: " ", count: indentCount)
        let remaining = String(line.dropFirst(indentCount))
        guard remaining.hasPrefix("注释") else { return nil }

        var marker = "注释"
        var offset = 2
        let chars = Array(remaining)
        if offset < chars.count, [":", "：", ".", "。"].contains(chars[offset]) {
            marker.append(chars[offset])
            offset += 1
        }
        if offset < chars.count, chars[offset] == " " {
            marker.append(" ")
            offset += 1
        } else {
            marker.append(" ")
        }

        let content = String(chars.dropFirst(offset)).trimmingCharacters(in: .whitespaces)
        let markerLength = indentCount + marker.count
        return (indent + marker, markerLength, !content.isEmpty)
    }
}
#endif


private struct CourseReflectionImage: FileDocument {
    static var readableContentTypes: [UTType] { [.png] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
