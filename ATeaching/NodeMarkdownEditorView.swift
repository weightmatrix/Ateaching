import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
import ImageIO
import WebKit
#elseif os(iOS)
import UIKit
import WebKit
#endif

extension Notification.Name {
    nonisolated static let teachingNotebookDidPersistChange = Notification.Name("TeachingNotebookDidPersistChange")
    nonisolated static let teachingRequestCloseNotebook = Notification.Name("TeachingRequestCloseNotebook")
    nonisolated static let nodeMarkdownCutPackageConsumed = Notification.Name("NodeMarkdownCutPackageConsumed")
}

/// 只在当前应用进程内共享，供两个同时打开的教案窗口完成剪切粘贴。
/// Node UUID与包内顺序原样保留，不经过普通文本剪贴板重新解析。
@MainActor
private final class NodeMarkdownPackageCutClipboard {
    struct Payload {
        let sourceFileURL: URL
        let sourceEditorID: String
        let sourceOriginalIndex: Int
        let nodes: [NodeMarkdownNode]
    }

    static let shared = NodeMarkdownPackageCutClipboard()
    private(set) var payload: Payload?

    func store(_ payload: Payload) {
        self.payload = payload
    }

    func clear() {
        payload = nil
    }
}

@MainActor
private final class NodeMarkdownPersistFlight {
    let id = UUID()
    let document: NodeMarkdownDocument
    let meta: NodeMarkdownFileMeta
    let task: Task<Result<NodeMarkdownPersistResult, Error>, Never>

    init(document: NodeMarkdownDocument, meta: NodeMarkdownFileMeta, url: URL) {
        self.document = document
        self.meta = meta
        task = Task { await NodeMarkdownFileManager.persistToDiskAndPrepare(document: document, meta: meta, to: url) }
    }
}

// MARK: - NodeMarkdown编辑器页面 - v1 - 独立Web渲染骨架并预留后续原生编辑覆盖层
struct NodeMarkdownEditorView: View {
    @State private var deletionProgress: (done: Int, total: Int)?

    private struct ReflectionPresentation: Identifiable {
        let id = UUID()
        let fileURL: URL
    }
    let fileURL: URL
    var isReadOnlyRendered = false
    var isDedicatedWindow = false
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var structuralBaseline: UUID?
    @State private var document = NodeMarkdownDocument() {
        didSet { structuralBaseline = nil }
    }
    @State private var documentIndex = NodeMarkdownDocumentIndex()
    @State private var fileMeta = NodeMarkdownFileMeta()
    @State private var isLoading = false
    @State private var diskLoadSucceeded = false
    @State private var statusMessage = ""
    @State private var rowsSnapshot = ""
    @State private var showsHTMLPreview = false
    @State private var isLargeFileMode = false
    @State private var loadedFileSizeBytes: Int64 = 0
    @State private var saveState: MarkdownSaveState = .clean
    @State private var documentRevision: UInt64 = 0
    @State private var persistedDocumentRevision: UInt64 = 0
    @State private var isSaveTaskRunning = false
    @State private var pendingLatestCloudReload = false
    @State private var showSettingsSheet = false
    @State private var showTOCPopover = false
    @State private var showExportActionDialog = false
    @State private var tocExpandMode: NodeMarkdownTOCExpandMode = .l3
    @State private var preferredSchemeOverride: NodeMarkdownPreferredScheme?
    @AppStorage("teachingNotebookBodySearchScope") private var notebookBodySearchScope = NodeMarkdownSearchScope.l3
    @State private var searchText = ""
    @State private var committedSearchText = ""
    @State private var showSearchPopover = false
    @State private var searchResults: [NodeMarkdownSearchResult] = []
    @State private var activeSearchResultIndex: Int?
    @State private var activeSearchRowIndex: Int?
    @State private var textKit2NavigationRequestToken = 0
    @State private var pendingExportFormat: NodeMarkdownExportFormat = .pdf
    @State private var showScaledPDFSheet = false
    @AppStorage("nodeMarkdownScaledPDFMultiplier") private var scaledPDFMultiplier = 1.0
    @State private var pendingRebuildTask: Task<Void, Never>?
    @State private var pendingScreenCastPublishTask: Task<Void, Never>?
    @State private var pendingTextKitParseTask: Task<Void, Never>?
    @State private var textKitParseGeneration: UInt64 = 0
    @State private var diskLoadGeneration: UInt64 = 0
    @State private var pendingRealtimeCoursePushTask: Task<Void, Never>?
    @State private var textKitDraft = ""
    @State private var textKitDraftRowMetadata: [NodeMarkdownTextKitRowMetadata] = []
    @State private var latestLegacyDocumentSnapshot: NodeMarkdownLegacyDocumentSnapshot?
    @State private var activeEditorRowIndex: Int?
    @State private var textKit2FocusLocation: NodeMarkdownTextFocusLocation?
    @State private var bottomEditorText = ""
    @State private var isUpdatingBottomEditorText = false
    #if os(macOS)
    @State private var drawingBoardWindow: NodeMarkdownDrawingBoardWindow?
    #endif
    @State private var showLessonChecklistSheet = false
    @State private var lessonCompletionFiles: [URL] = []
    @State private var courseChecklistPickingTarget: TeachingLessonChecklistPickingTarget?
    @State private var pendingCourseInsertAnchor: TeachingCourseInsertAnchor?
    @State private var pendingClassUpdateCount = 0
    @State private var dirtyPackageItems: [TeachingCoursePackageChangeTracker.PackageDisplayItem] = []
    @State private var newPackageItems: [TeachingCoursePackageChangeTracker.PackageDisplayItem] = []
    @State private var pendingCutPackageNodes: [NodeMarkdownNode] = []
    @State private var pendingCutPackageOriginalIndex: Int?
    @State private var showPendingCutGuardAlert = false
    @State private var pendingCutGuardMessage = ""
    @State private var packageChangeTracker = TeachingCoursePackageChangeTracker()
    @State private var persistFlight: NodeMarkdownPersistFlight?
    @State private var imageReferenceIndex: NodeMarkdownImageReferenceIndex?
    @State private var pendingCloudCheckTask: Task<Void, Never>?
    @State private var isPackageSyncRunning = false
    @State private var pendingPackageSync = false

    @State private var classUpdatePresentation: NodeMarkdownClassUpdatePresentation?
    @State private var reflectionPresentation: ReflectionPresentation?
    @State private var reflectionFiles: [URL] = []
    @State private var reflectionIndex = 0
    @State private var reflectionShowStudentInfo = false
    @State private var reflectionExportImageToken = 0
    @State private var showSyncFailureSheet = false
    @State private var syncFailureMessages: [String] = []
    @State private var isTextInputSessionActive = false
    @State private var isClosingClassSessionWithSync = false
    @State private var didRestoreImageUndoStashForSession = false
    @State private var externalTextSyncToken = 0
    @State private var inPlaceEditRequest: NodeMarkdownInPlaceEditRequest?
    @State private var classSessionRefreshToken = 0
    @State private var isNotebookWriteOperationInProgress = false
    @State private var legacyDraftCommitController = NodeMarkdownLegacyDraftCommitController()
    @State private var hasUncommittedLegacyDraft = false
    @StateObject private var annotationController = TeachingAnnotationController()
    @StateObject private var whiteboardController = TeachingAnnotationController()
    @State private var isWhiteboardPresented = false
    @ObservedObject private var screenCastAnnotationHub = ScreenCastAnnotationHub.shared
    private let editorInstanceID = UUID().uuidString

    @ObservedObject private var settingsCenter = NodeMarkdownSettingsCenter.shared
    private let phase150FeatureEnabled = NodeMarkdownFeatureFlags.phase150PackEnabled
    private var editorChrome: some View {
        ZStack(alignment: .topLeading) {
            editorBackgroundColor
                .ignoresSafeArea()

            editorSurface
                .disabled(isNotebookWriteOperationInProgress || isClosingClassSessionWithSync || !diskLoadSucceeded)
            if isLoading {
                ProgressView()
                    .padding(8)
            }
            searchFloatingPanel
            textKit2FocusLocationPanel
            if isNotebookWriteOperationInProgress {
                Rectangle()
                    .fill(.black.opacity(0.001))
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .overlay { ProgressView() }
            }
            TeachingAnnotationCanvasHost(controller: annotationController)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .allowsHitTesting(annotationController.isActive && !isWhiteboardPresented)
            if isWhiteboardPresented {
                editorBackgroundColor
                    .contentShape(Rectangle())
                    .onTapGesture { }
                TeachingAnnotationCanvasHost(controller: whiteboardController)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            ScreenCastStrokeOverlay(strokes: screenCastAnnotationHub.strokes)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if horizontalSizeClass == .compact {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if isClassSessionEditor {
                            classSessionToolbar
                        }
                        documentToolbar
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .background(.bar)
            }
        }
        .navigationTitle(nodeWindowTitle)
        #if os(macOS)
        .background(WindowTitleSetter(title: nodeWindowTitle).frame(width: 0, height: 0))
        .background {
            if isDedicatedWindow {
                TeachingDockWindows.Accessor(
                    kind: isClassSessionEditor ? .classroom : (isLessonPlanEditor ? .lessonPlan : .nodeMarkdown),
                    name: fileURL.lastPathComponent
                )
            }
        }
        #endif
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .cancellationAction) {
                Button("返回") {
                    closeNotebookFromToolbar()
                }
            }
            #endif
            if horizontalSizeClass != .compact {
                if isClassSessionEditor {
                    ToolbarItemGroup(placement: .navigation) {
                        classSessionToolbar
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    documentToolbar
                }
            }
        }
    }

    @ViewBuilder
    private var documentToolbar: some View {
        searchButton
        colorSchemeButton
        styleButton
        tocButton
        if !isReadOnlyRendered {
            Button {
                commitPendingDraftBeforeSyncIfNeeded()
                rowsSnapshot = NodeMarkdownHTMLBuilder.buildRows(document: document, style: settingsCenter.documentStyle)
                showsHTMLPreview = true
            } label: {
                Label("HTML 预览", systemImage: "eye")
            }
            .appGlassControlChrome(.prominent)
            .help("HTML 预览")
            exportMenu
            saveButton
        }
    }

    private var editorLifecycle: some View {
        editorChrome
        .task {
            TeachingDebugLogStore.append("open file=\(fileURL.lastPathComponent) pipeline=\(TeachingDebugLogStore.nodeMarkdownEditorPipeline().rawValue)", category: "NodeMarkdown.Lifecycle")
            tocExpandMode = NodeMarkdownTOCExpandMode(rawValue: NodeMarkdownSettingsStore.loadTOCExpandModeRawValue()) ?? .l3
            loadFromDiskIfNeeded()
            refreshPendingClassUpdateCount()
        }
        .task {
            await autoSaveLoop()
        }
        .onChange(of: settingsCenter.documentStyle) { _, _ in
            refreshTextKitDraftFromDocument(forceExternalSync: true)
            scheduleSnapshotRebuild()
        }
        .onChange(of: tocExpandMode) { _, newValue in
            NodeMarkdownSettingsStore.saveTOCExpandModeRawValue(newValue.rawValue)
        }
        .onChange(of: showSettingsSheet) { _, isPresented in
            guard !isPresented else { return }
            refreshTextKitDraftFromDocument(forceExternalSync: true)
            scheduleSnapshotRebuild()
            TeachingDebugLogStore.append("settings sheet dismissed, applied latest style", category: "NodeMarkdown.Settings")
        }
        .onChange(of: saveState, handleSaveStateChange)
        .onChange(of: isTextInputSessionActive, handleTextInputSessionChange)
        .onReceive(NotificationCenter.default.publisher(for: .teachingCloudFileChanged)) { notification in
            guard let path = notification.userInfo?["filePath"] as? String,
                  path == fileURL.standardizedFileURL.path else { return }
            pendingLatestCloudReload = true
            applyLatestCloudReloadIfReady()
        }
        .onChange(of: isSaveTaskRunning) { _, running in
            if !running { applyLatestCloudReloadIfReady() }
        }
        .onChange(of: persistFlight?.id) { _, flightID in
            if flightID == nil { applyLatestCloudReloadIfReady() }
        }
        .onChange(of: isNotebookWriteOperationInProgress) { _, running in
            TeachingDebugLogStore.append("writeLock=\(running) loading=\(isLoading) whiteboard=\(isWhiteboardPresented) annotation=\(annotationController.isActive)", category: "NodeMarkdown.InputGate", force: true)
            if !running { applyLatestCloudReloadIfReady() }
        }
        .onChange(of: isLoading) { _, loading in
            if !loading { applyLatestCloudReloadIfReady() }
        }
        .overlay {
            if let progress = deletionProgress {
                VStack(spacing: 12) {
                    Text("正在清理全部随堂笔记")
                    ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                    Text("\(progress.done) / \(progress.total)")
                }
                .padding(24)
                .frame(width: 320)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingClassSessionDidChange)) { notification in
            if let changedPath = notification.userInfo?["filePath"] as? String {
                let standardizedChangedPath = URL(fileURLWithPath: changedPath).standardizedFileURL.path
                guard standardizedChangedPath == fileURL.standardizedFileURL.path else { return }
            }
            classSessionRefreshToken &+= 1
            refreshPendingClassUpdateCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingNotebookDidPersistChange)) { notification in
            guard let changedPath = notification.userInfo?["filePath"] as? String else { return }
            guard URL(fileURLWithPath: changedPath).standardizedFileURL.path == fileURL.standardizedFileURL.path else { return }
            if let sourceID = notification.userInfo?["sourceEditorID"] as? String,
               sourceID == editorInstanceID {
                return
            }
            pendingLatestCloudReload = true
            applyLatestCloudReloadIfReady()
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingRequestCloseNotebook)) { notification in
            guard let targetPath = notification.userInfo?["filePath"] as? String else { return }
            guard URL(fileURLWithPath: targetPath).standardizedFileURL.path == fileURL.standardizedFileURL.path else { return }
            guard pendingCutPackageNodes.isEmpty else {
                presentPendingCutGuard(message: "存在未粘贴的剪切包，不能关闭。请先粘贴或回退剪切。")
                return
            }
            if isClassSessionEditor {
                closeClassSessionAfterSync(finishClass: false)
                return
            }
            dismiss()
        }
        .onReceive(NotificationCenter.default.publisher(for: .nodeMarkdownCutPackageConsumed)) { notification in
            guard let sourceEditorID = notification.userInfo?["sourceEditorID"] as? String,
                  sourceEditorID == editorInstanceID else { return }
            pendingCutPackageNodes = []
            pendingCutPackageOriginalIndex = nil
            statusMessage = "剪切包已在另一个教案中粘贴"
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenCastRequestedKindsDidChange)) { _ in
            guard isClassSessionEditor,
                  ScreenCastContentHub.shared.isRequested(.teaching) else { return }
            scheduleSnapshotRebuild()
        }
        .onDisappear {
            TeachingDebugLogStore.append("disappear file=\(fileURL.lastPathComponent)", category: "NodeMarkdown.Lifecycle")
            pendingScreenCastPublishTask?.cancel()
            pendingScreenCastPublishTask = nil
            legacyDraftCommitController.commitPendingEditing()
            guard !isClosingClassSessionWithSync else {
                Task {
                    await TeachingCourseEditingAnchorStore.shared.setActiveRow(filePath: fileURL.path, rowIndex: nil)
                }
                return
            }
            if isClassSessionEditor {
                _ = packageChangeTracker.finishTrackingPreviousRow(
                    newRowIndex: nil,
                    document: document,
                    structuralIndex: documentIndex
                )
                refreshLocalPackageListsAndLight()
            }
            guard pendingCutPackageNodes.isEmpty else {
                presentPendingCutGuard(message: "存在未粘贴的剪切包，不能关闭。请先粘贴或回退剪切。")
                return
            }
            if !isReadOnlyRendered,
               TeachingClassSessionCenter.shared.shouldAutoFinishOnDisappear(for: fileURL.path) {
                saveAndSyncClassSessionForWindowClose(finishClass: true)
            } else if isClassSessionEditor {
                saveAndSyncClassSessionForWindowClose(finishClass: false)
            } else {
                // 普通编辑器由这里落盘；上课编辑器已由上面的保存同步事务负责，
                // 不得再并发启动第二次整文档写入。
                saveBeforeClosing()
            }
            Task {
                await TeachingCourseEditingAnchorStore.shared.setActiveRow(filePath: fileURL.path, rowIndex: nil)
            }
        }
    }

    var body: some View {
        editorLifecycle
        .confirmationDialog("选择导出方式", isPresented: $showExportActionDialog, titleVisibility: .visible) {
            Button("导出到微信") {
                exportToWeChat(format: pendingExportFormat)
            }
            Button("保存到文件") {
                exportToFiles(format: pendingExportFormat)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前格式：\(pendingExportFormat.rawValue)")
        }
        .preferredColorScheme(preferredColorScheme)
        .sheet(isPresented: $showsHTMLPreview) {
            NavigationStack {
                readOnlyRenderSurface
                    .navigationTitle("HTML 预览")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showsHTMLPreview = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 640, minHeight: 500)
            #endif
        }
        .sheet(isPresented: $showSettingsSheet) {
            NodeMarkdownSettingsSheet(
                documentStyle: Binding(
                    get: { settingsCenter.documentStyle },
                    set: { settingsCenter.updateDocumentStyle($0) }
                ),
                quickInputSettings: Binding(
                    get: { settingsCenter.quickInputSettings },
                    set: { settingsCenter.updateQuickInputSettings($0) }
                )
            )
            .nodeMarkdownAdaptiveSheetSize(width: 620, height: 700)
        }
        .sheet(isPresented: $showScaledPDFSheet) {
            NodeMarkdownScaledPDFExportSheet(multiplier: $scaledPDFMultiplier) { multiplier in
                exportScaledPDF(multiplier: multiplier)
            }
        }
        .sheet(isPresented: $showLessonChecklistSheet) {
            TeachingLessonChecklistPickerView(
                lessonCompletionFiles: lessonCompletionFiles,
                courseStudent: resolveStudentForNotebook(),
                prepareNotebookMutation: prepareNotebookForChecklistMutation,
                onPick: { rows, checklistPath in
                    showLessonChecklistSheet = false
                    applyCoursePickedRows(rows, completionChecklistPath: checklistPath)
                },
                onClose: {
                    showLessonChecklistSheet = false
                    pendingCourseInsertAnchor = nil
                }
            )
        }
        .sheet(
            item: $courseChecklistPickingTarget,
            onDismiss: {
                pendingCourseInsertAnchor = nil
            }
        ) { target in
            ChecklistDocumentEditorView(
                fileURL: URL(fileURLWithPath: target.id),
                mode: .coursePicking,
                courseStudent: resolveStudentForNotebook(),
                prepareNotebookMutation: prepareNotebookForChecklistMutation,
                onCoursePick: { rows in
                    courseChecklistPickingTarget = nil
                    applyCoursePickedRows(rows, completionChecklistPath: target.id)
                }
            )
            .nodeMarkdownAdaptiveSheetSize(width: 720, height: 520)
        }
        .sheet(item: $classUpdatePresentation) { presentation in
            NodeMarkdownClassUpdatePanel(presentation: presentation) { selectedIDs, placement in
                classUpdatePresentation = nil
                runClassUpdate(selectedNewPackageIDs: selectedIDs ?? [], placementTarget: placement)
            }
            .nodeMarkdownAdaptiveSheetSize(width: 540, height: 530)
        }
        .sheet(item: $reflectionPresentation) { presentation in
            reflectionSheetContent(openingURL: presentation.fileURL)
        }
        .sheet(isPresented: $showSyncFailureSheet) {
            MarkdownPopupPanel(title: "更新失败明细") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(syncFailureMessages, id: \.self) { message in
                            Text(message).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .markdownStyleSurface(radius: 14)
                    .padding(12)
                }
            } actions: {
                Button("关闭") { showSyncFailureSheet = false }
                    .markdownGlassButton()
            }
            .nodeMarkdownAdaptiveSheetSize(width: 540, height: 360)
        }
        .alert("剪切包未处理", isPresented: $showPendingCutGuardAlert) {
            Button("回退剪切") {
                rollbackPendingCutPackageToOriginalLocation()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(pendingCutGuardMessage)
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

    private var saveIconColor: Color {
        switch saveState {
        case .clean:
            return .secondary
        case .dirty, .failed:
            return appHighlightBlue
        case .saving:
            return appHighlightBlue.opacity(0.75)
        }
    }

    private var saveButtonTier: AppButtonTier {
        saveState == .clean ? .regular : .prominent
    }

    private var editorColorScheme: NodeMarkdownPreferredScheme? {
        let style = settingsCenter.documentStyle
        return style.fixedColorScheme ?? preferredSchemeOverride
    }

    private var preferredColorScheme: ColorScheme? {
        editorColorScheme.map { $0 == .dark ? .dark : .light }
    }

    private var displayDocumentStyle: NodeMarkdownDocumentStyle {
        let style = settingsCenter.documentStyle
        guard let scheme = editorColorScheme else { return style }
        return style.resolvingAdaptiveText(for: scheme)
    }

    private var editorBackgroundColor: Color {
        if settingsCenter.documentStyle.useSystemBackground {
            #if os(macOS)
            return Color(nsColor: .textBackgroundColor)
            #else
            return Color(uiColor: .systemBackground)
            #endif
        }
        return settingsCenter.documentStyle.editorBackgroundColor
    }

    private func loadFromDiskIfNeeded() {
        guard !isLoading else { return }
        reloadFromDisk()
    }

    /// 普通字符输入保持UUID、level和行序不变，可以直接复用索引。
    /// 只有无法证明是单行内容变化时，才比较结构并按需重建。
    private func synchronizeDocumentIndex(
        previousDocument: NodeMarkdownDocument,
        currentDocument: NodeMarkdownDocument,
        activeRowIndex: Int?,
        force: Bool = false
    ) {
        if force
            || documentIndex.nodeCount != previousDocument.nodes.count
            || previousDocument.nodes.count != currentDocument.nodes.count {
            documentIndex.rebuild(from: currentDocument.nodes)
            return
        }

        if let activeRowIndex,
           previousDocument.nodes.indices.contains(activeRowIndex),
           currentDocument.nodes.indices.contains(activeRowIndex) {
            let previous = previousDocument.nodes[activeRowIndex]
            let current = currentDocument.nodes[activeRowIndex]
            if previous.id == current.id, previous.level == current.level {
                return
            }
        }

        let structureChanged = zip(previousDocument.nodes, currentDocument.nodes).contains { previous, current in
            previous.id != current.id || previous.level != current.level
        }
        if structureChanged {
            documentIndex.rebuild(from: currentDocument.nodes)
        }
    }

    private func applyLatestCloudReloadIfReady() {
        guard pendingLatestCloudReload, pendingCloudCheckTask == nil,
              !isLoading, !isSaveTaskRunning, persistFlight == nil, !isNotebookWriteOperationInProgress,
              !isPackageSyncRunning, saveState == .clean,
              documentRevision == persistedDocumentRevision, !hasUncommittedLegacyDraft else { return }
        pendingLatestCloudReload = false
        let targetURL = fileURL
        let checkedRevision = documentRevision
        let checkedGeneration = diskLoadGeneration
        let checkedDigest = fileMeta.diskDigest
        pendingCloudCheckTask = Task {
            var allowsImmediateRetry = true
            defer {
                pendingCloudCheckTask = nil
                if pendingLatestCloudReload && allowsImmediateRetry { applyLatestCloudReloadIfReady() }
            }
            let result = await Task.detached(priority: .utility) {
                Result { try NodeMarkdownFileManager.read(fileURL: targetURL) }
            }.value
            guard diskLoadGeneration == checkedGeneration, documentRevision == checkedRevision, fileMeta.diskDigest == checkedDigest,
                  !isLoading, !isSaveTaskRunning, persistFlight == nil, !isNotebookWriteOperationInProgress,
                  !isPackageSyncRunning, saveState == .clean,
                  documentRevision == persistedDocumentRevision, !hasUncommittedLegacyDraft else {
                pendingLatestCloudReload = true
                return
            }
            switch result {
            case .success(let loaded):
                let changed = loaded.1.diskDigest != fileMeta.diskDigest
                TeachingDebugLogStore.append("changed=\(changed) rows=\(loaded.0.nodes.count) action=comparePersistedNotification", category: "NodeMarkdown.ReloadTrigger", force: true)
                guard changed else { return }
                var parsed = loaded.0
                _ = parsed.ensureTrailingBlankLine(defaultLevel: 1)
                if documentsHaveSameEditorLayout(document, parsed) {
                    let activeID = activeEditorRowIndex.flatMap { document.nodes.indices.contains($0) ? document.nodes[$0].id : nil }
                    applyMetadataOnlyNotebookReload(parsedDocument: parsed, parsedMeta: loaded.1,
                                                    previousDocument: document, preserveActiveNodeID: activeID)
                } else {
                    reloadFromDisk(reason: "externalContentChanged")
                }
                refreshPendingClassUpdateCount()
            case .failure(let error):
                // Keep the request for a later readiness/state event; do not busy-loop.
                pendingLatestCloudReload = true
                allowsImmediateRetry = false
                statusMessage = "最新文件尚未就绪：\(error.localizedDescription)"
            }
        }
    }

    private func reloadFromDisk(reason: String = #function) {
        TeachingDebugLogStore.append("trigger=\(reason) reload row=\(String(describing: activeEditorRowIndex)) saving=\(isSaveTaskRunning) pendingCloud=\(pendingLatestCloudReload)", category: "诊断·124·保存视野", force: true)
        invalidatePendingTextKitParsing()
        // 磁盘加载和编辑器文本解析是两种不同事务。样式刷新、
        // 输入回调或草稿提交可以废弃旧解析，但绝不能把正在进行的
        // 首次磁盘加载一起废弃，否则isLoading没有收尾机会。
        diskLoadGeneration &+= 1
        let loadGeneration = diskLoadGeneration
        let diagnosticStart = ProcessInfo.processInfo.systemUptime
        func loadDiagnostic(_ stage: String) {
            TeachingDebugLogStore.append("file=\(fileURL.lastPathComponent) generation=\(loadGeneration) stage=\(stage) elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - diagnosticStart) * 1000))", category: "NodeMarkdown.LoadStage", force: true)
        }
        loadDiagnostic("begin")
        diskLoadSucceeded = false
        isLoading = true
        statusMessage = ""
        let targetURL = fileURL
        let styleSnapshot = settingsCenter.documentStyle
        let fileSizeBytes = ((try? FileManager.default.attributesOfItem(atPath: targetURL.path)[.size] as? NSNumber)?.int64Value) ?? 0
        let largeFileThreshold: Int64 = 2 * 1024 * 1024

        Task(priority: .userInitiated) {
            let loaded: (NodeMarkdownDocument, NodeMarkdownFileMeta)
            do {
                loadDiagnostic("readBegin")
                loaded = try NodeMarkdownFileManager.read(fileURL: targetURL)
                loadDiagnostic("readEnd nodes=\(loaded.0.nodes.count)")
            } catch {
                loadDiagnostic("readError \(error.localizedDescription)")
                guard loadGeneration == diskLoadGeneration else { return }
                isLoading = false
                statusMessage = "读取失败，未创建空白替代文件：\(error.localizedDescription)"
                return
            }
            var parsedDocument = loaded.0
            _ = parsedDocument.ensureTrailingBlankLine(defaultLevel: 1)
            loadDiagnostic("restoreImageUndoBegin")
            restoreImageUndoStashForOpeningIfNeeded(document: parsedDocument)
            loadDiagnostic("htmlBegin")
            let rows = NodeMarkdownHTMLBuilder.buildRows(document: parsedDocument, style: styleSnapshot)
            loadDiagnostic("htmlEnd anchorBegin")
            let openingAnchorRowIndex = await TeachingCourseEditingAnchorStore.shared.activeRow(filePath: targetURL.path)
            if openingAnchorRowIndex != nil {
                await TeachingCourseEditingAnchorStore.shared.setActiveRow(filePath: targetURL.path, rowIndex: nil)
            }

            guard loadGeneration == diskLoadGeneration else {
                // 只有更新的磁盘加载才能使本次结果失效。旧任务
                // 退出时不改动新任务的loading状态。
                return
            }

            loadDiagnostic("installBegin")
            imageReferenceIndex = nil
            document = parsedDocument
            documentIndex.rebuild(from: parsedDocument.nodes)
            fileMeta = loaded.1
            rowsSnapshot = rows
            if isClassSessionEditor && ScreenCastContentHub.shared.isRequested(.teaching) {
                scheduleNodeScreenCastPublish(
                    rows,
                    title: loaded.1.title.isEmpty ? targetURL.deletingPathExtension().lastPathComponent : loaded.1.title,
                    baseURL: targetURL.deletingLastPathComponent()
                )
            }
            textKitDraft = NodeMarkdownPlainTextCodec.serialize(document: parsedDocument)
            textKitDraftRowMetadata = makeTextKitRowMetadata(for: parsedDocument)
            // 编辑器通常先于异步磁盘读取创建。正文与Node身份装载完成后必须同时
            // 推进外部同步版本，否则TextKit会把这次真实载入误判成“没有新文档”。
            externalTextSyncToken &+= 1
            let safeOpeningRowIndex = openingAnchorRowIndex.flatMap { rowIndex in
                parsedDocument.nodes.indices.contains(rowIndex) ? rowIndex : nil
            }
            activeSearchRowIndex = safeOpeningRowIndex
            activeEditorRowIndex = safeOpeningRowIndex
            preferredSchemeOverride = nil
            loadedFileSizeBytes = fileSizeBytes
            isLargeFileMode = fileSizeBytes >= largeFileThreshold
            diskLoadSucceeded = true
            isLoading = false
            loadDiagnostic("installed nodes=\(document.nodes.count)")
            documentRevision = 0
            persistedDocumentRevision = 0
            saveState = .clean
            if isLargeFileMode {
                statusMessage = "已启用大文件模式（\(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))）"
            }
            rebuildSearchResults()
            packageChangeTracker.establishBaseline(document: document)
            if isClassSessionEditor {
                packageChangeTracker.beginTrackingRow(
                    rowIndex: activeEditorRowIndex,
                    document: document,
                    structuralIndex: documentIndex
                )
                refreshLocalPackageListsAndLight()
            } else {
                dirtyPackageItems = []
                newPackageItems = []
            }
        }
    }

    @ViewBuilder
    private var editorSurface: some View {
        Group {
            if isReadOnlyRendered {
                readOnlyRenderSurface
            } else {
                #if os(iOS)
                textKit2EditorSurface
                #else
                if NodeMarkdownFeatureFlags.textKit2EditorEnabled {
                    textKit2EditorSurface
                } else {
                    textKitEditorSurface
                }
                #endif
            }
        }
    }

    private var readOnlyRenderSurface: some View {
        NodeMarkdownReadOnlyRenderView(
            rowsHTML: rowsSnapshot,
            baseURL: fileURL.deletingLastPathComponent()
        )
        .ignoresSafeArea(edges: .bottom)
    }

    private var textKit2EditorSurface: some View {
        NodeMarkdownTextKit2Editor(
            text: $textKitDraft,
            workingDirectoryURL: fileURL.deletingLastPathComponent(),
            documentStyle: displayDocumentStyle,
            activeRowIndex: activeSearchRowIndex,
            navigationRequestToken: textKit2NavigationRequestToken,
            activeMatchLocationInRow: activeSearchMatchLocationInRow,
            editingRowIndex: activeEditorRowIndex,
            searchQuery: editorSearch,
            rowMetadata: textKitDraftRowMetadata,
            externalTextSyncToken: externalTextSyncToken,
            quickInputSettings: settingsCenter.quickInputSettings,
            draftCommitController: legacyDraftCommitController,
            inPlaceEditRequest: inPlaceEditRequest,
            onTextChange: { newText in
                queueTextKitParse(with: newText)
            },
            onTextChangeWithRowMetadata: { newText, rowMetadata in
                queueTextKitParse(with: newText, rowMetadataSnapshot: rowMetadata)
            },
            onRequestInsertImageAtRow: { rowIndex in
                prepareImageTextAtRow(rowIndex)
            },
            onRequestDeleteNodePackageAtRow: { rowIndex in
                deleteNodePackageAtRow(rowIndex)
            },
            onRequestCutNodePackageAtRow: { rowIndex in
                cutNodePackageAtRow(rowIndex)
            },
            onRequestPasteNodePackageAfterRow: { rowIndex in
                pasteNodePackageAfterRow(rowIndex)
            },
            canPasteNodePackage: {
                !pendingCutPackageNodes.isEmpty
                    || (isLessonPlanEditor && NodeMarkdownPackageCutClipboard.shared.payload != nil)
            },
            onRequestDeleteProtectedH3AtRow: { rowIndex in
                deleteProtectedH3PackageAtRow(rowIndex)
            },
            onRequestOpenDrawingBoardAtRow: { rowIndex in
                openDrawingBoardAtRow(rowIndex)
            },
            onActiveRowChange: { rowIndex in
                enqueueEditorStateUpdate {
                    handleActiveEditorRowChange(rowIndex)
                }
            },
            onFocusLocationChange: TeachingDebugLogStore.isTextKit2FocusLocationOverlayEnabled()
                ? { location in
                    enqueueEditorStateUpdate {
                        textKit2FocusLocation = location
                    }
                }
                : nil,
            structuralBaseline: { structuralBaseline },
            onStructuralDelta: { delta in applyStructuralDelta(delta) },
            onDocumentSnapshot: { snapshot in
                applyTextKit2DocumentSnapshot(snapshot)
            },
            onCommitEditingNode: { draft in
                commitLegacyEditingNode(draft)
            },
            onEditingDraftDirtyChange: { isDirty in
                handleLegacyEditingDraftDirtyChange(isDirty)
            },
            onRequestSave: {
                saveToDisk()
            },
            onInputSessionStateChange: { isActive in
                #if os(iOS)
                enqueueEditorStateUpdate { isTextInputSessionActive = isActive }
                #else
                isTextInputSessionActive = isActive
                #endif
            },
            onBeginEditing: {
                finishSearchForEditing()
            }
        )
    }

    private var textKitEditorSurface: some View {
        NodeMarkdownTextKitEditor(
            text: $textKitDraft,
            workingDirectoryURL: fileURL.deletingLastPathComponent(),
            documentStyle: displayDocumentStyle,
            activeRowIndex: activeSearchRowIndex,
            navigationRequestToken: textKit2NavigationRequestToken,
            activeMatchLocationInRow: activeSearchMatchLocationInRow,
            editingRowIndex: activeEditorRowIndex,
            searchQuery: editorSearch,
            rowMetadata: textKitDraftRowMetadata,
            externalTextSyncToken: externalTextSyncToken,
            quickInputSettings: settingsCenter.quickInputSettings,
            legacyDraftCommitController: legacyDraftCommitController,
            onTextChange: { newText in
                queueTextKitParse(with: newText)
            },
            onRequestInsertImageAtRow: { rowIndex in
                prepareImageTextAtRow(rowIndex)
            },
            onRequestDeleteNodePackageAtRow: { rowIndex in
                deleteNodePackageAtRow(rowIndex)
            },
            onRequestCutNodePackageAtRow: { rowIndex in
                cutNodePackageAtRow(rowIndex)
            },
            onRequestPasteNodePackageAfterRow: { rowIndex in
                pasteNodePackageAfterRow(rowIndex)
            },
            canPasteNodePackage: {
                !pendingCutPackageNodes.isEmpty
                    || (isLessonPlanEditor && NodeMarkdownPackageCutClipboard.shared.payload != nil)
            },
            onRequestDeleteProtectedH3AtRow: { rowIndex in
                deleteProtectedH3PackageAtRow(rowIndex)
            },
            onRequestOpenDrawingBoardAtRow: { rowIndex in
                openDrawingBoardAtRow(rowIndex)
            },
            onActiveRowChange: { rowIndex in
                enqueueEditorStateUpdate {
                    handleActiveEditorRowChange(rowIndex)
                }
            },
            onTextChangeWithRowMetadata: nil,
            onLegacyDocumentSnapshot: { snapshot in
                queueLegacyDocumentSnapshot(snapshot)
            },
            onCommitEditingNode: { draft in
                commitLegacyEditingNode(draft)
            },
            onEditingDraftDirtyChange: { isDirty in
                handleLegacyEditingDraftDirtyChange(isDirty)
            },
            onInputSessionStateChange: { isActive in
                isTextInputSessionActive = isActive
            }
        )
    }

    @ViewBuilder
    private var searchFloatingPanel: some View {
        if shouldShowSearchFloatingPanel {
            NodeMarkdownSearchFloatingPanelView(
                query: searchQuery,
                results: searchResults,
                activeIndex: activeSearchResultIndex,
                documentStyle: displayDocumentStyle,
                onSelect: { index in
                    selectSearchResult(at: index)
                },
                onClose: {
                    clearSearchState()
                    showSearchPopover = false
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, 10)
            .padding(.top, 10)
        }
    }

    @ViewBuilder
    private var textKit2FocusLocationPanel: some View {
        if shouldShowTextKit2FocusLocationOverlay {
            textKit2FocusLocationOverlay
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .allowsHitTesting(false)
        }
    }

    private func reflectionSheetContent(openingURL: URL) -> some View {
        NavigationStack {
            reflectionEditorContent(openingURL: openingURL)
        }
        .onAppear {
        }
        .singleListAdaptivePresentation(minWidth: 900, minHeight: 620)
    }

    @ViewBuilder
    private func reflectionEditorContent(openingURL: URL) -> some View {
        if let currentURL = currentReflectionFileURL ?? Optional(openingURL) {
            SingleListDocumentEditorView(
                fileURL: currentURL,
                externalExportImageToken: reflectionExportImageToken,
                showsReflectionSiblingNavigation: true,
                onCurrentFileChange: { url in
                    if let index = reflectionFiles.firstIndex(where: {
                        $0.standardizedFileURL == url.standardizedFileURL
                    }) {
                        reflectionIndex = index
                    }
                },
                navigationTitleOverride: "课反",
                onRequestToggleStudentInfo: { reflectionShowStudentInfo.toggle() },
                studentInfoToggleTitle: reflectionShowStudentInfo ? "课反" : "学生信息",
                studentInfoToggleDisabled: studentInfoReflectionURL == nil,
                onClose: {
                    reflectionPresentation = nil
                }
            )
                .onAppear {
                }
                .id(currentURL.path)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
                .frame(minHeight: 520)
            #endif
        } else {
            ContentUnavailableView("无可用文件", systemImage: "doc")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
                .frame(minHeight: 520)
            #endif
        }
    }

    private func handleSaveStateChange(oldValue: MarkdownSaveState, newValue: MarkdownSaveState) {
        if newValue == .clean { applyLatestCloudReloadIfReady() }
        guard newValue == .dirty else { return }
        scheduleRealtimeCourseUpdatePush()
    }

    private func handleTextInputSessionChange(oldValue: Bool, newValue isActive: Bool) {
        guard !isActive else { return }
        guard saveState == .dirty else { return }
        scheduleRealtimeCourseUpdatePush()
    }

    private func markDocumentDirty() {
        documentRevision &+= 1
        saveState = .dirty
        scheduleRealtimeCourseUpdatePush()
    }

    private func handleLegacyEditingDraftDirtyChange(_ isDirty: Bool) {
        guard hasUncommittedLegacyDraft != isDirty else { return }
        hasUncommittedLegacyDraft = isDirty
        if isDirty {
            // 活动行已经和落盘文档不同，不等失焦就进入未保存状态。
            markDocumentDirty()
        }
    }

    private func beginExclusiveNotebookOperation() {
        isNotebookWriteOperationInProgress = true
        // 外部插包期间用透明遮罩阻止继续输入，但保留活动行、第一响应者和视野。
        // 清空焦点会让TextKit重新滚到文首或活动行，是此前“随堂一插入就跳”的根因。
    }

    private func endExclusiveNotebookOperation() {
        isNotebookWriteOperationInProgress = false
    }

    private func saveToDisk() {
        TeachingDebugLogStore.append("save start row=\(String(describing: activeEditorRowIndex)) revision=\(documentRevision)", category: "诊断·124·保存视野", force: true)
        guard !isSaveTaskRunning else { return }
        isSaveTaskRunning = true
        saveState = .saving
        Task {
            let trace = NodeMarkdownPerformanceTrace("commandSave")
            defer { trace.mark("remaining"); trace.finish(rows: document.nodes.count) }
            defer { isSaveTaskRunning = false }
            await commitPendingDraftForSaveAsync()
            trace.mark("draftCommitIncludingWait")
            while documentRevision != persistedDocumentRevision {
                guard canPersistCurrentDocument() else {
                    saveState = .dirty
                    return
                }
                saveState = .saving
                let targetURL = fileURL
                let documentSnapshot = document
                let revisionSnapshot = documentRevision
                var metaSnapshot = fileMeta
                if metaSnapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    metaSnapshot.title = targetURL.deletingPathExtension().lastPathComponent
                }
                if metaSnapshot.type.lowercased() == "nodesmarkdown" {
                    metaSnapshot.type = "nodemarkdown"
                }
                if metaSnapshot.type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    metaSnapshot.type = "nodemarkdown"
                }

                trace.mark("prepare")
                let result = await persistSnapshot(documentSnapshot, meta: metaSnapshot)
                trace.mark("diskPersistIncludingWait")
                switch result {
                case .success(let persist):
                    fileMeta.diskDigest = persist.diskDigest
                    fileMeta.diskPath = targetURL.standardizedFileURL.path
                    metaSnapshot.diskDigest = persist.diskDigest
                    metaSnapshot.diskPath = targetURL.standardizedFileURL.path
                    persistedDocumentRevision = revisionSnapshot
                    guard revisionSnapshot == documentRevision else {
                        saveState = .dirty
                        continue
                    }
                    imageReferenceIndex = nil
                    document = persist.document
                    saveState = .clean
                    statusMessage = ""
                    fileMeta = metaSnapshot
                    if persist.restoredH3SourceLinkCount > 0 {
                        textKitDraftRowMetadata = textKitRowMetadata
                    }
                    if !persist.touchedH3IDs.isEmpty {
                        _ = packageChangeTracker.recordTouchedH3Packages(h3NodeIDs: persist.touchedH3IDs, document: persist.document)
                    }
                    postNotebookPersistedChangeIfNeeded()
                    if isClassSessionEditor {
                        syncDirtyPackagesAfterClassSave()
                    }
                case .failure(let error):
                    saveState = .failed
                    statusMessage = error.localizedDescription
                    return
                }
            }
            saveState = .clean
        }
    }

    private func persistSnapshot(
        _ snapshot: NodeMarkdownDocument, meta: NodeMarkdownFileMeta
    ) async -> Result<NodeMarkdownPersistResult, Error> {
        var effectiveMeta = meta
        while let flight = persistFlight {
            if flight.document == snapshot && flight.meta == effectiveMeta {
                return await flight.task.value
            }
            let previousResult = await flight.task.value
            if case .success(let persist) = previousResult,
               effectiveMeta.diskDigest == flight.meta.diskDigest {
                effectiveMeta.diskDigest = persist.diskDigest
                effectiveMeta.diskPath = fileURL.standardizedFileURL.path
            }
            if persistFlight?.id == flight.id { persistFlight = nil }
        }
        let flight = NodeMarkdownPersistFlight(document: snapshot, meta: effectiveMeta, url: fileURL)
        persistFlight = flight
        defer { if persistFlight?.id == flight.id { persistFlight = nil } }
        return await flight.task.value
    }

    private func persistCurrentDocumentToDiskForSync(cleanForFinalization: Bool = false) async throws {
        let trace = NodeMarkdownPerformanceTrace("syncSave")
        defer { trace.mark("remaining"); trace.finish(rows: document.nodes.count) }
        await commitPendingDraftForSaveAsync()
        trace.mark("draftCommitIncludingWait")
        guard canPersistCurrentDocument() else {
            let message = pendingCutGuardMessage.isEmpty
                ? "当前Node身份检查未通过，禁止保存"
                : pendingCutGuardMessage
            throw NSError(domain: "NodeMarkdown", code: 9001, userInfo: [NSLocalizedDescriptionKey: message])
        }
        if cleanForFinalization {
            cleanEmptyNodesBeforePersist()
        }
        var metaSnapshot = fileMeta
        if metaSnapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metaSnapshot.title = fileURL.deletingPathExtension().lastPathComponent
        }
        if metaSnapshot.type.lowercased() == "nodesmarkdown" {
            metaSnapshot.type = "nodemarkdown"
        }
        if metaSnapshot.type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metaSnapshot.type = "nodemarkdown"
        }
        let revisionSnapshot = documentRevision
        let documentSnapshot = document

        trace.mark("prepare")
        let result = await persistSnapshot(documentSnapshot, meta: metaSnapshot)
        trace.mark("diskPersistIncludingWait")
        if case .success(let persist) = result {
            metaSnapshot.diskDigest = persist.diskDigest
            metaSnapshot.diskPath = fileURL.standardizedFileURL.path
            fileMeta.diskDigest = persist.diskDigest
            fileMeta.diskPath = fileURL.standardizedFileURL.path
        }
        guard revisionSnapshot == documentRevision else {
            // 旧快照已过期：用最新文档重试一次。
            try await persistCurrentDocumentToDiskForSync(cleanForFinalization: cleanForFinalization)
            return
        }
        switch result {
        case .success(let persist):
            if documentRevision == revisionSnapshot {
                imageReferenceIndex = nil
                document = persist.document
            }
            persistedDocumentRevision = revisionSnapshot
            if documentRevision == revisionSnapshot {
                saveState = .clean
            }
            fileMeta = metaSnapshot
            if persist.restoredH3SourceLinkCount > 0 {
                textKitDraftRowMetadata = textKitRowMetadata
            }
            if !persist.touchedH3IDs.isEmpty {
                _ = packageChangeTracker.recordTouchedH3Packages(h3NodeIDs: persist.touchedH3IDs, document: persist.document)
            }
            postNotebookPersistedChangeIfNeeded()
        case .failure(let error):
            throw error
        }
    }

    private func cleanEmptyNodesBeforePersist() {
        let previousDocument = document
        let previousActiveRowIndex = activeEditorRowIndex
        let activeNodeID = previousActiveRowIndex.flatMap { rowIndex in
            document.nodes.indices.contains(rowIndex) ? document.nodes[rowIndex].id : nil
        }
        let precedingNodeID = previousActiveRowIndex.flatMap { rowIndex -> UUID? in
            guard rowIndex > 0 else { return nil }
            return document.nodes[rowIndex - 1].id
        }
        let removedCount = NodeMarkdownPackageCleaner.cleanDocument(&document)
        guard removedCount > 0 else { return }
        synchronizeDocumentIndex(
            previousDocument: previousDocument,
            currentDocument: document,
            activeRowIndex: nil,
            force: true
        )
        let activeNodeRow = activeNodeID.flatMap { documentIndex.row(for: $0) }
        let precedingNodeRow = precedingNodeID.flatMap { documentIndex.row(for: $0) }
        activeEditorRowIndex = activeNodeRow ?? precedingNodeRow
        if activeEditorRowIndex == nil {
            textKit2FocusLocation = nil
        }
        #if os(macOS)
        if NodeMarkdownFeatureFlags.textKit2EditorEnabled, !isReadOnlyRendered, !document.nodes.isEmpty {
            refreshTextKitDraftFromDocument()
            requestInPlaceDocumentSynchronization(document)
            scheduleSnapshotRebuild()
            return
        }
        #endif
        if activeNodeID != nil, activeNodeRow == nil, let precedingNodeRow {
            legacyDraftCommitController.focusAtEnd(ofRow: precedingNodeRow)
        }
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        scheduleSnapshotRebuild()
        // 若被清掉的正是焦点空行，保留第一响应者。旧管线的绝对选择位置会
        // 在外部文本替换时收紧到上一行末尾；新管线按保留下来的上一Node恢复。
    }

    private func syncDirtyPackagesAfterClassSave() {
        guard let student = resolveStudentForNotebook() else { return }
        guard !isPackageSyncRunning else { pendingPackageSync = true; return }
        isPackageSyncRunning = true
        Task(priority: .userInitiated) {
            defer {
                isPackageSyncRunning = false
                if pendingPackageSync {
                    pendingPackageSync = false
                    syncDirtyPackagesAfterClassSave()
                } else {
                    applyLatestCloudReloadIfReady()
                }
            }
            do {
                // Command+S只落盘当前Node快照，不清洗并重载整篇随堂笔记。
                // 同步引擎在每个H3包写回母本前已经统一调用cleanPackage，
                // 因此这里再执行cleanDocument只会改变编辑器行布局并使视野跳动。
                // 下课和关闭仍走cleanForFinalization=true，负责最终整篇整理。
                let summary = try await Task.detached(priority: .userInitiated) {
                    try await TeachingCoursePackageSyncExecutor.syncDirtyPackages(
                        student: student,
                        placementTarget: nil,
                        allowedNewPackageIDs: []
                    )
                }.value
                let syncedDirtyIDs = Set(
                    summary.packageResults
                        .filter {
                            $0.success
                                && !$0.isNewPackage
                                && $0.reason != "mother-source update pending; active notebook preserved"
                        }
                        .map(\.sourceID)
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                )
                let revisionBeforeSync = documentRevision
                let documentSnapshot = document
                let baselineUpdates = await Task.detached(priority: .utility) {
                    var updates: [String: String] = [:]
                    let nodes = documentSnapshot.nodes
                    for sourceID in syncedDirtyIDs {
                        let trimmedSourceID = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedSourceID.isEmpty else { continue }
                        guard let node = nodes.first(where: {
                            $0.level == 3
                                && ($0.id.uuidString.caseInsensitiveCompare(trimmedSourceID) == .orderedSame
                                    || $0.sourceID.caseInsensitiveCompare(trimmedSourceID) == .orderedSame)
                        }) else { continue }
                        guard let range = TeachingCoursePackageContentSignature.packageRange(
                            in: nodes,
                            rootID: node.id
                        ) else { continue }
                        updates[node.id.uuidString] = TeachingCoursePackageContentSignature.digest(
                            Array(nodes[range.start..<range.end])
                        )
                    }
                    return updates
                }.value
                await MainActor.run {
                    if documentRevision == revisionBeforeSync {
                        structuralBaseline = nil
                        packageChangeTracker.applySuccessfulSyncBaselines(
                            baselineUpdates,
                            removeSourceIDs: syncedDirtyIDs,
                            removeNodeIDs: Set(baselineUpdates.keys)
                        )
                    }
                    refreshLocalPackageListsAndLight()
                    refreshPendingClassUpdateCount()
                    if dirtyPackageItems.isEmpty {
                        pendingClassUpdateCount = newPackageItems.count
                    }
                    if statusMessage.isEmpty {
                        statusMessage = "已保存并同步脏包。"
                    }
                }
            } catch {
                await MainActor.run {
                    statusMessage = "已保存，脏包同步失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func syncAllClassSessionPackagesForClose(student: TeachingStudentItem) async throws -> TeachingCourseSyncSummary {
        try await TeachingCoursePackageSyncExecutor.syncDirtyPackages(
            student: student,
            placementTarget: nil,
            allowedNewPackageIDs: nil
        )
    }

    private func saveAndSyncClassSessionForClose() async throws {
        commitPendingDraftBeforeSyncIfNeeded()
        try await persistCurrentDocumentToDiskForSync(cleanForFinalization: true)
        saveState = .clean
        guard let student = resolveStudentForNotebook() else { return }
        let summary = try await syncAllClassSessionPackagesForClose(student: student)
        let failed = summary.packageResults.filter { !$0.success }
        if failed.isEmpty {
            structuralBaseline = nil
            packageChangeTracker.resetLocalQueues()
            dirtyPackageItems = []
            newPackageItems = []
            pendingClassUpdateCount = packageChangeTracker.resetPendingCount()
            statusMessage = "同步完成：回传\(summary.updatedSourcePackageCount) 新收集\(summary.collectedNewPackageCount) 冲突\(summary.conflictPackageCount)"
        } else {
            syncFailureMessages = failed.map { item in
                let title = item.packageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = title.isEmpty ? "(空标题H3)" : title
                return "\(displayTitle)：\(item.reason)"
            }
            showSyncFailureSheet = true
            throw NSError(
                domain: "NodeMarkdown",
                code: 9102,
                userInfo: [NSLocalizedDescriptionKey: "同步部分失败：失败\(failed.count)个包"]
            )
        }
    }

    private func saveAndSyncClassSessionForWindowClose(finishClass: Bool) {
        guard pendingCutPackageNodes.isEmpty else { return }
        guard let student = resolveStudentForNotebook() else { return }
        let session = TeachingClassSessionCenter.shared.session
        Task(priority: .userInitiated) {
            do {
                try await persistCurrentDocumentToDiskForSync(cleanForFinalization: true)
                _ = try await syncAllClassSessionPackagesForClose(student: student)
                if finishClass {
                    session?.onFinishClass()
                } else {
                    session?.onExitSession()
                }
                TeachingClassSessionCenter.shared.end()
            } catch {
                await MainActor.run {
                    statusMessage = "关闭前同步失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func commitPendingDraftBeforeSyncIfNeeded() {
        legacyDraftCommitController.commitPendingEditing()
        pendingTextKitParseTask?.cancel()
        let serialized = NodeMarkdownPlainTextCodec.serialize(document: document)
        guard textKitDraft != serialized else { return }
        let previousDocument = document
        let parsed = parsePendingDraft(previousDocument: previousDocument)
        applyPendingDraftCommit(previousDocument: previousDocument, parsed: parsed)
    }

    /// 保存路径专用：把待提交草稿的全文解析放到后台，主线程只负责应用结果。
    private func commitPendingDraftForSaveAsync() async {
        let trace = NodeMarkdownPerformanceTrace("saveDraft")
        defer { trace.mark("remaining"); trace.finish(rows: document.nodes.count) }
        legacyDraftCommitController.commitPendingEditing()
        trace.mark("editorCommit")
        pendingTextKitParseTask?.cancel()
        let serialized = NodeMarkdownPlainTextCodec.serialize(document: document)
        trace.mark("serializeAndCompare")
        guard textKitDraft != serialized else {
            return
        }
        let previousDocument = document
        let draft = textKitDraft
        let rowMetadata = textKitDraftRowMetadata
        let legacySnapshot = latestLegacyDocumentSnapshot
        let usesTextKit2 = NodeMarkdownFeatureFlags.textKit2EditorEnabled
        let parsed = await Task.detached(priority: .utility) {
            if !usesTextKit2,
               let snapshot = legacySnapshot,
               snapshot.plainText == draft {
                return NodeMarkdownPlainTextCodec.parse(
                    snapshot: snapshot,
                    previousNodes: previousDocument.nodes
                )
            }
            return NodeMarkdownPlainTextCodec.parse(
                text: draft,
                previousNodes: previousDocument.nodes,
                rowMetadata: rowMetadata
            )
        }.value
        trace.mark("backgroundParseIncludingWait")
        applyPendingDraftCommit(previousDocument: previousDocument, parsed: parsed)
    }

    private func parsePendingDraft(previousDocument: NodeMarkdownDocument) -> NodeMarkdownDocument {
        if !NodeMarkdownFeatureFlags.textKit2EditorEnabled,
           let snapshot = latestLegacyDocumentSnapshot,
           snapshot.plainText == textKitDraft {
            return NodeMarkdownPlainTextCodec.parse(
                snapshot: snapshot,
                previousNodes: previousDocument.nodes
            )
        }
        return NodeMarkdownPlainTextCodec.parse(
            text: textKitDraft,
            previousNodes: previousDocument.nodes,
            rowMetadata: textKitDraftRowMetadata
        )
    }

    private func applyPendingDraftCommit(previousDocument: NodeMarkdownDocument, parsed: NodeMarkdownDocument) {
        var parsed = parsed
        _ = parsed.restoreMissingH3SourceLinks(from: previousDocument)
        let touchedH3IDs = parsed.touchChangedH3Packages(comparedTo: previousDocument)
        parsed.propagateChildMtimeToH3Roots()
        imageReferenceIndex = nil
        document = parsed
        synchronizeDocumentIndex(
            previousDocument: previousDocument,
            currentDocument: parsed,
            activeRowIndex: activeEditorRowIndex
        )
        cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: parsed)
        _ = packageChangeTracker.recordTouchedH3Packages(h3NodeIDs: touchedH3IDs, document: parsed)
        if isClassSessionEditor {
            _ = packageChangeTracker.recordParseMutation(
                previousDocument: previousDocument,
                currentDocument: parsed,
                activeRowIndex: activeEditorRowIndex
            )
            refreshLocalPackageListsAndLight()
        }
        markDocumentDirty()
        scheduleSnapshotRebuild()
        rebuildSearchResults()
    }

    private func queueTextKitParse(with newText: String) {
        queueTextKitParse(with: newText, rowMetadataSnapshot: textKitDraftRowMetadata)
    }

    /// TextKit2结构操作必须在当前事件中立即安装到外层文档。
    /// 如果像旧管线那样防抖，新行的UUID会在第一次输入和离行时尚未存在，
    /// 进而丢失焦点、脏包和新包归属。
    private func applyStructuralDelta(_ delta: NodeMarkdownStructuralDelta) -> UUID? {
        guard !isNotebookWriteOperationInProgress, structuralBaseline == delta.baseline,
              documentIndex.nodeCount == delta.oldCount, delta.newCount > 0,
              textKitDraftRowMetadata.count == delta.oldCount else { return nil }
        let trace = NodeMarkdownPerformanceTrace("parentStructuralDelta")
        defer { trace.finish(rows: document.nodes.count) }
        let previous = document
        let previousIndex = documentIndex
        guard let applied = delta.applying(to: previous, index: previousIndex, rowMetadata: textKitDraftRowMetadata, now: Date())
        else { return nil }
        var updated = applied.document
        trace.mark("splice")
        let index = NodeMarkdownDocumentIndex(nodes: updated.nodes)
        trace.mark("index")
        let impacted = updated.maintainH3AfterStructuralEdit(
            previous: previous, changedIDs: delta.affectedIDs, previousIndex: previousIndex,
            currentIndex: index, at: Date()
        )
        trace.mark("H3Maintenance")

        invalidatePendingTextKitParsing()
        imageReferenceIndex = nil
        document = updated
        documentIndex = index
        textKitDraft = updated.nodes.map(\.text).joined(separator: "\n")
        textKitDraftRowMetadata = applied.metadata
        if structuralEditChangesImageReferences(
            from: previous, to: updated, affectedIDs: delta.affectedIDs,
            previousIndex: previousIndex, currentIndex: index
        ) {
            cleanupUnusedImageAssets(previousDocument: previous, currentDocument: updated)
        }
        trace.mark("imageCleanup")
        if isClassSessionEditor {
            packageChangeTracker.recordStructuralMutation(
                previous: previous, current: updated, affectedH3IDs: impacted,
                previousIndex: previousIndex, currentIndex: index
            )
            trace.mark("packageMutation")
            refreshLocalPackageListsAndLight(affectedH3IDs: impacted)
            trace.mark("packageListRefresh")
        }
        markDocumentDirty()
        scheduleSnapshotRebuild()
        rebuildSearchResults()
        trace.mark("remaining")
        let token = UUID()
        structuralBaseline = token
        return token
    }

    private func hasNormalizedPackageMtime(at row: Int) -> Bool {
        guard let rootRow = documentIndex.owningH3Row(for: row),
              let range = documentIndex.packageRange(rootID: document.nodes[rootRow].id),
              range.upperBound == document.nodes.count || document.nodes[range.upperBound].level == 3 else {
            return true
        }
        let rootTime = document.nodes[rootRow].mtimeCache
        return range.dropFirst().allSatisfy { document.nodes[$0].mtimeCache <= rootTime }
    }

    private func applyTextKit2DocumentSnapshot(_ snapshot: NodeMarkdownLegacyDocumentSnapshot) {
        let trace = NodeMarkdownPerformanceTrace("parentSnapshot")
        defer { trace.mark("remaining"); trace.finish(rows: document.nodes.count) }
        structuralBaseline = nil
        guard !isNotebookWriteOperationInProgress else { return }
        pendingTextKitParseTask?.cancel()
        textKitParseGeneration &+= 1
        latestLegacyDocumentSnapshot = snapshot

        let previousDocument = document
        var parsed = NodeMarkdownPlainTextCodec.parse(
            snapshot: snapshot,
            previousNodes: previousDocument.nodes
        )
        trace.mark("parse")
        let previousIndex = documentIndex.matchesStructure(of: previousDocument.nodes)
            ? documentIndex : NodeMarkdownDocumentIndex(nodes: previousDocument.nodes)
        let currentIndex = previousIndex.matchesStructure(of: parsed.nodes)
            ? previousIndex : NodeMarkdownDocumentIndex(nodes: parsed.nodes)
        trace.mark("index")

        _ = parsed.restoreMissingH3SourceLinks(from: previousDocument)
        _ = parsed.touchChangedH3Packages(
            comparedTo: previousDocument,
            currentStructuralIndex: currentIndex,
            previousStructuralIndex: previousIndex
        )
        parsed.propagateChildMtimeToH3Roots()
        trace.mark("H3Maintenance")

        imageReferenceIndex = nil
        document = parsed
        documentIndex = currentIndex
        textKitDraft = snapshot.plainText
        textKitDraftRowMetadata = makeTextKitRowMetadata(for: parsed)
        trace.mark("projection")
        if structuralEditChangesImageReferences(from: previousDocument, to: parsed) {
            cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: parsed)
        }
        trace.mark("imageCleanup")
        if isClassSessionEditor {
            _ = packageChangeTracker.recordDocumentMutation(
                previousDocument: previousDocument,
                currentDocument: parsed,
                collectNewPackages: false,
                previousStructuralIndex: previousIndex,
                currentStructuralIndex: currentIndex
            )
            trace.mark("packageMutation")
            refreshLocalPackageListsAndLight()
            trace.mark("packageListRefresh")
        }
        markDocumentDirty()
        scheduleSnapshotRebuild()
        trace.mark("dirtyAndSchedule")
        rebuildSearchResults()
        trace.mark("search")
        if snapshot.rows.count == parsed.nodes.count,
           zip(snapshot.rows, parsed.nodes).allSatisfy({ $0.matches($1) }) {
            structuralBaseline = UUID()
        }
    }

    /// 旧管线结构操作的唯一入口。正文和Node身份已经封装在同一份带版本快照中，
    /// 父页不得再分别读取`textKitDraft`和`textKitDraftRowMetadata`来拼装一次修改。
    private func queueLegacyDocumentSnapshot(_ snapshot: NodeMarkdownLegacyDocumentSnapshot) {
        guard !isNotebookWriteOperationInProgress else { return }
        latestLegacyDocumentSnapshot = snapshot
        textKitDraft = snapshot.plainText
        textKitDraftRowMetadata = snapshot.rowMetadata
        if snapshot.plainText == NodeMarkdownPlainTextCodec.serialize(document: document),
           snapshot.rowMetadata == textKitRowMetadata {
            return
        }

        let previousDocument = document
        let activeRowIndexSnapshot = activeEditorRowIndex
        pendingTextKitParseTask?.cancel()
        textKitParseGeneration &+= 1
        let parseGeneration = textKitParseGeneration
        pendingTextKitParseTask = Task {
            let parseDelay: UInt64 = isLargeFileMode ? 180_000_000 : 50_000_000
            try? await Task.sleep(nanoseconds: parseDelay)
            guard !Task.isCancelled,
                  parseGeneration == textKitParseGeneration,
                  latestLegacyDocumentSnapshot?.sessionID == snapshot.sessionID,
                  latestLegacyDocumentSnapshot?.revision == snapshot.revision else { return }

            var parsed = NodeMarkdownPlainTextCodec.parse(
                snapshot: snapshot,
                previousNodes: previousDocument.nodes
            )
            _ = parsed.restoreMissingH3SourceLinks(from: previousDocument)
            let touchedH3IDs = parsed.touchChangedH3Packages(comparedTo: previousDocument)
            guard !Task.isCancelled,
                  parseGeneration == textKitParseGeneration,
                  latestLegacyDocumentSnapshot?.sessionID == snapshot.sessionID,
                  latestLegacyDocumentSnapshot?.revision == snapshot.revision else { return }

            imageReferenceIndex = nil

            document = parsed
            synchronizeDocumentIndex(
                previousDocument: previousDocument,
                currentDocument: parsed,
                activeRowIndex: activeRowIndexSnapshot
            )
            textKitDraft = snapshot.plainText
            textKitDraftRowMetadata = makeTextKitRowMetadata(for: parsed)
            cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: parsed)
            _ = packageChangeTracker.recordTouchedH3Packages(h3NodeIDs: touchedH3IDs, document: parsed)
            if isClassSessionEditor {
                _ = packageChangeTracker.recordParseMutation(
                    previousDocument: previousDocument,
                    currentDocument: parsed,
                    activeRowIndex: activeRowIndexSnapshot
                )
                refreshLocalPackageListsAndLight()
            }
            markDocumentDirty()
            scheduleSnapshotRebuild()
            rebuildSearchResults()
        }
    }

    /// 旧管线失焦提交只按UUID更新一个Node。正文已经不含`### `等层级前缀，
    /// 因此level和Source信息必须来自编辑暂存，不能再从Content反推。
    private func commitLegacyEditingNode(_ draft: NodeMarkdownLegacyEditingNodeDraft) {
        let trace = NodeMarkdownPerformanceTrace("parentNodeCommit")
        defer { trace.mark("remaining"); trace.finish(rows: document.nodes.count) }
        let priorStructuralBaseline = structuralBaseline
        structuralBaseline = nil
        guard let nodeID = UUID(uuidString: draft.nodeID),
              let rowIndex = documentIndex.row(for: nodeID),
              document.nodes.indices.contains(rowIndex) else {
            NodeMarkdownDiagnostic26.log(
                "外层提交失败 Node=\(NodeMarkdownDiagnostic26.shortID(draft.nodeID)) 原因=文档中找不到UUID"
            )
            statusMessage = "编辑行身份已失效，本次内容未写入。"
            return
        }

        trace.mark("lookup")
        let previousDocument = document
        let previousNode = previousDocument.nodes[rowIndex]
        let previousOwnerID = previousDocument.owningH3Index(
            for: rowIndex,
            structuralIndex: documentIndex
        ).flatMap { ownerRow in
            previousDocument.nodes.indices.contains(ownerRow)
                ? previousDocument.nodes[ownerRow].id.uuidString
                : nil
        }
        let requestedLevel = max(1, min(12, draft.level))
        let level = previousNode.level == 3
            && !previousNode.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !previousNode.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? 3
            : requestedLevel
        let sourceID: String
        let sourceFile: String
        if level == 3 {
            sourceID = draft.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? previousNode.sourceID
                : draft.sourceID
            sourceFile = draft.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? previousNode.sourceFile
                : draft.sourceFile
        } else {
            sourceID = ""
            sourceFile = ""
        }

        defer {
            if priorStructuralBaseline != nil,
               previousNode.level == level,
               level == draft.level, sourceID == draft.sourceID, sourceFile == draft.sourceFile,
               hasNormalizedPackageMtime(at: rowIndex),
               NodeMarkdownLegacyAttachmentSourceRepair.repair(draft.content).utf8.elementsEqual(draft.content.utf8) {
                structuralBaseline = UUID()
            }
        }

        let nodeChanged = previousNode.level != level
            || previousNode.text != draft.content
            || previousNode.sourceID != sourceID
            || previousNode.sourceFile != sourceFile
        NodeMarkdownDiagnostic26.log(
            "外层提交 Node=\(NodeMarkdownDiagnostic26.shortID(draft.nodeID)) row=\(rowIndex) "
                + "所属H3=\(previousOwnerID.map(NodeMarkdownDiagnostic26.shortID) ?? "nil") "
                + "changed=\(nodeChanged) level \(previousNode.level)->\(level) "
                + "Source \(!previousNode.sourceID.isEmpty && !previousNode.sourceFile.isEmpty)->\(!sourceID.isEmpty && !sourceFile.isEmpty) "
                + "文字 \(NodeMarkdownDiagnostic26.textSummary(previousNode.text)) -> "
                + "\(NodeMarkdownDiagnostic26.textSummary(draft.content))"
        )
        guard nodeChanged else {
            // 新建H3可能在结构事务中已经写入文档，离行时根本没有文字差异。
            // 会话边界仍要扫描这个无来源H3，而不是在Tab或回车的中间状态收集。
            if isClassSessionEditor,
               level == 3,
               sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = packageChangeTracker.recordNodeMutation(
                    previousDocument: previousDocument, currentDocument: previousDocument,
                    row: rowIndex, structuralIndex: documentIndex
                )
                refreshLocalPackageListsAndLight()
            }
            return
        }

        trace.mark("compareAndOwnership")
        pendingTextKitParseTask?.cancel()
        latestLegacyDocumentSnapshot = nil
        var updatedDocument = previousDocument
        updatedDocument.nodes[rowIndex].level = level
        updatedDocument.nodes[rowIndex].text = draft.content
        updatedDocument.nodes[rowIndex].sourceID = sourceID
        updatedDocument.nodes[rowIndex].sourceFile = sourceFile
        var updatedIndex = documentIndex
        if previousNode.level != level {
            updatedIndex.rebuild(from: updatedDocument.nodes)
        }
        updatedDocument.touchMutation(
            at: rowIndex,
            changedLevelOrText: true,
            structuralIndex: updatedIndex
        )
        _ = updatedDocument.touchChangedH3Packages(
            comparedTo: previousDocument,
            affectedRowIndex: rowIndex,
            currentStructuralIndex: updatedIndex,
            previousStructuralIndex: documentIndex
        )
        trace.mark("mutationAndH3Touch")
        document = updatedDocument
        documentIndex = updatedIndex
        trace.mark("assignDocument")
        textKitDraft = NodeMarkdownPlainTextCodec.serialize(document: updatedDocument)
        trace.mark("serialize")
        textKitDraftRowMetadata = makeTextKitRowMetadata(for: updatedDocument)
        trace.mark("rowMetadata")
        if previousNode.level == level && previousNode.sourceID == sourceID && previousNode.sourceFile == sourceFile {
            NodeMarkdownImageResourceManager.reconcileNodeImages(
                previousNode: previousNode, currentNode: updatedDocument.nodes[rowIndex],
                previousDocument: previousDocument, currentDocument: updatedDocument,
                notebookFileURL: fileURL, index: &imageReferenceIndex
            )
        } else {
            cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: updatedDocument)
        }
        trace.mark("imageCleanup")
        if isClassSessionEditor {
            if previousNode.level == level {
                _ = packageChangeTracker.recordNodeMutation(
                    previousDocument: previousDocument, currentDocument: updatedDocument,
                    row: rowIndex, structuralIndex: updatedIndex
                )
            } else {
                _ = packageChangeTracker.recordDocumentMutation(
                    previousDocument: previousDocument, currentDocument: updatedDocument
                )
            }
            trace.mark("packageMutation")
            NodeMarkdownDiagnostic26.log(
                "外层追踪结果 Node=\(NodeMarkdownDiagnostic26.shortID(draft.nodeID)) "
                    + "脏包=\(packageChangeTracker.dirtyPackageIDList().map(NodeMarkdownDiagnostic26.shortID).sorted()) "
                    + "新包=\(packageChangeTracker.newPackageIDList().map(NodeMarkdownDiagnostic26.shortID))"
            )
            refreshLocalPackageListsAndLight()
        }
        trace.mark("packageListRefresh")
        markDocumentDirty()
        scheduleSnapshotRebuild()
        trace.mark("dirtyAndSchedule")
        rebuildSearchResults()
        trace.mark("search")
    }

    private func queueTextKitParse(
        with newText: String,
        rowMetadataSnapshot: [NodeMarkdownTextKitRowMetadata]
    ) {
        guard !isNotebookWriteOperationInProgress else { return }
        latestLegacyDocumentSnapshot = nil
        // 正文与行身份必须在同一次主线程事务中发布，禁止出现新正文配旧元数据。
        textKitDraft = newText
        textKitDraftRowMetadata = rowMetadataSnapshot
        if newText == NodeMarkdownPlainTextCodec.serialize(document: document),
           rowMetadataSnapshot == textKitRowMetadata {
            return
        }
        let previousDocument = document
        let activeRowIndexSnapshot = activeEditorRowIndex
        pendingTextKitParseTask?.cancel()
        textKitParseGeneration &+= 1
        let parseGeneration = textKitParseGeneration
        pendingTextKitParseTask = Task {
            let parseDelay: UInt64 = isLargeFileMode ? 180_000_000 : 50_000_000
            try? await Task.sleep(nanoseconds: parseDelay)
            guard !Task.isCancelled, parseGeneration == textKitParseGeneration else { return }
            var parsed = NodeMarkdownPlainTextCodec.parse(
                text: newText,
                previousNodes: previousDocument.nodes,
                rowMetadata: rowMetadataSnapshot
            )
            _ = parsed.restoreMissingH3SourceLinks(from: previousDocument)
            let touchedH3IDs = parsed.touchChangedH3Packages(comparedTo: previousDocument)
            parsed.propagateChildMtimeToH3Roots()
            await MainActor.run {
                guard !Task.isCancelled, parseGeneration == textKitParseGeneration else { return }
                imageReferenceIndex = nil
                document = parsed
                synchronizeDocumentIndex(
                    previousDocument: previousDocument,
                    currentDocument: parsed,
                    activeRowIndex: activeRowIndexSnapshot
                )
                textKitDraftRowMetadata = textKitRowMetadata
                cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: parsed)
                _ = packageChangeTracker.recordTouchedH3Packages(h3NodeIDs: touchedH3IDs, document: parsed)
                if isClassSessionEditor {
                    _ = packageChangeTracker.recordParseMutation(
                        previousDocument: previousDocument,
                        currentDocument: parsed,
                        activeRowIndex: activeRowIndexSnapshot
                    )
                    refreshLocalPackageListsAndLight()
                }
                markDocumentDirty()
                scheduleSnapshotRebuild()
                rebuildSearchResults()
            }
        }
    }

    private func scheduleSnapshotRebuild() {
        let documentSnapshot = document
        let styleSnapshot = settingsCenter.documentStyle
        pendingRebuildTask?.cancel()
        pendingRebuildTask = Task {
            let rebuildDelay: UInt64 = isLargeFileMode ? 220_000_000 : 60_000_000
            try? await Task.sleep(nanoseconds: rebuildDelay)
            guard !Task.isCancelled else { return }
            // HTML整篇构建是纯计算，放到后台线程，避免保存后主线程卡顿。
            let rows = await Task.detached(priority: .utility) {
                let started = ProcessInfo.processInfo.systemUptime
                let rows = NodeMarkdownHTMLBuilder.buildRows(document: documentSnapshot, style: styleSnapshot)
                let elapsed = (ProcessInfo.processInfo.systemUptime - started) * 1000
                if elapsed >= 16 {
                    TeachingDebugLogStore.append("operation=backgroundHTML rows=\(documentSnapshot.nodes.count) wallMs=\(String(format: "%.2f", elapsed))", category: "NodeMarkdown.Performance", force: true)
                }
                return rows
            }.value
            guard !Task.isCancelled else { return }
            rowsSnapshot = rows
            if isClassSessionEditor && ScreenCastContentHub.shared.isRequested(.teaching) {
                scheduleNodeScreenCastPublish(
                    rows,
                    title: fileMeta.title.isEmpty ? fileURL.deletingPathExtension().lastPathComponent : fileMeta.title,
                    baseURL: fileURL.deletingLastPathComponent()
                )
            }
            rebuildSearchResults()
        }
    }

    private func scheduleNodeScreenCastPublish(_ rows: String, title: String, baseURL: URL) {
        pendingScreenCastPublishTask?.cancel()
        pendingScreenCastPublishTask = Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled,
                  ScreenCastContentHub.shared.isRequested(.teaching) else { return }
            ScreenCastContentHub.shared.publishNodeMarkdownRows(rows, title: title, baseURL: baseURL)
        }
    }

    private func saveBeforeClosing() {
        if !pendingCutPackageNodes.isEmpty {
            statusMessage = "存在未粘贴的剪切包，请先粘贴或撤销后再退出"
            return
        }
        commitPendingDraftBeforeSyncIfNeeded()
        guard documentRevision != persistedDocumentRevision else { return }
        saveToDisk()
    }

    private func autoSaveLoop() async {
        while !Task.isCancelled {
            let autoSaveInterval: UInt64 = isLargeFileMode ? 120_000_000_000 : 60_000_000_000
            try? await Task.sleep(nanoseconds: autoSaveInterval)
            guard !Task.isCancelled else { return }
            guard saveState == .dirty else { continue }
            guard !isTextInputSessionActive else { continue }
            saveToDisk()
        }
    }

    private func scheduleRealtimeCourseUpdatePush() {
        guard isTeachingNotebookFile else { return }
        pendingRealtimeCoursePushTask?.cancel()
        pendingRealtimeCoursePushTask = Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard saveState == .dirty else { return }
                guard !isTextInputSessionActive else { return }
                saveToDisk()
            }
        }
    }

    private var isTeachingNotebookFile: Bool {
        let name = fileURL.lastPathComponent.lowercased()
        return name.hasPrefix("随堂笔记_") && name.hasSuffix(".csv")
    }

    private func postNotebookPersistedChangeIfNeeded() {
        guard isTeachingNotebookFile else { return }
        NotificationCenter.default.post(
            name: .teachingNotebookDidPersistChange,
            object: nil,
            userInfo: [
                "filePath": fileURL.path,
                "sourceEditorID": editorInstanceID
            ]
        )
    }

    private func refreshTextKitDraftFromDocument(forceExternalSync: Bool = false) {
        imageReferenceIndex = nil
        invalidatePendingTextKitParsing()
        textKitDraft = NodeMarkdownPlainTextCodec.serialize(document: document)
        textKitDraftRowMetadata = textKitRowMetadata
        if forceExternalSync {
            externalTextSyncToken &+= 1
        }
    }

    /// 外部插包、结构操作和磁盘重载会更换整份Node快照；旧编辑回调从这一刻起永久失效。
    private func invalidatePendingTextKitParsing() {
        structuralBaseline = nil
        pendingTextKitParseTask?.cancel()
        pendingTextKitParseTask = nil
        latestLegacyDocumentSnapshot = nil
        textKitParseGeneration &+= 1
    }

    private func headings(includingBody: Bool) -> [NodeMarkdownHeading] {
        document.nodes.enumerated().compactMap { index, node in
            guard includingBody || (1...6).contains(node.level) else { return nil }
            let title = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            return NodeMarkdownHeading(nodeID: node.id, level: node.level, title: title, rowIndex: index)
        }
    }

    private var textKitRowMetadata: [NodeMarkdownTextKitRowMetadata] {
        makeTextKitRowMetadata(for: document)
    }

    private func makeTextKitRowMetadata(
        for sourceDocument: NodeMarkdownDocument
    ) -> [NodeMarkdownTextKitRowMetadata] {
        sourceDocument.nodes.map { node in
            NodeMarkdownTextKitRowMetadata(
                nodeID: node.id.uuidString,
                level: node.level,
                sourceID: node.sourceID,
                sourceFile: node.sourceFile
            )
        }
    }

    private var editorSearch: NodeMarkdownEditorSearch {
        NodeMarkdownEditorSearch(
            text: committedSearchText,
            scope: isTeachingNotebookFile ? notebookBodySearchScope : .all
        )
    }

    private var searchQuery: String { editorSearch.text }

    private var activeSearchMatchLocationInRow: Int? {
        guard let activeSearchResultIndex,
              searchResults.indices.contains(activeSearchResultIndex) else { return nil }
        return searchResults[activeSearchResultIndex].matchLocationInRow
    }

    private var shouldShowSearchFloatingPanel: Bool {
        !searchResults.isEmpty
    }

    private var shouldShowTextKit2FocusLocationOverlay: Bool {
        NodeMarkdownFeatureFlags.textKit2EditorEnabled
            && TeachingDebugLogStore.isTextKit2FocusLocationOverlayEnabled()
            && textKit2FocusLocation != nil
    }

    private var isClassSessionEditor: Bool {
        activeClassSession != nil
    }

    private var isLessonPlanEditor: Bool {
        let type = fileMeta.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if type == "lessonplan" { return true }
        guard let workspace = try? ArchiveStorage.ensureWorkspace() else { return false }
        let lessonRoot = workspace
            .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
            .appendingPathComponent(ArchiveStorage.teachingPlanFolderName, isDirectory: true)
            .standardizedFileURL.path
        return fileURL.standardizedFileURL.path.hasPrefix(lessonRoot + "/")
    }

    private var activeClassSession: TeachingClassSessionCenter.Session? {
        _ = classSessionRefreshToken
        guard let session = TeachingClassSessionCenter.shared.session else { return nil }
        let currentPath = fileURL.standardizedFileURL.path
        guard session.notebookPath == currentPath else { return nil }
        return session
    }

    private var nodeWindowTitle: String {
        if let session = activeClassSession {
            return "🧑‍🏫·上课中·\(session.studentName)"
        }
        let name = fileURL.deletingPathExtension().lastPathComponent
        return isLessonPlanEditor ? "📚·教案·\(name)" : "🧩·NodeMarkdown·\(name)"
    }

    private func closeNotebookFromToolbar() {
        if isClassSessionEditor {
            closeClassSessionAfterSync(finishClass: false)
            return
        }
        dismiss()
    }

    private func closeClassSessionAfterSync(finishClass: Bool) {
        guard !isClosingClassSessionWithSync else { return }
        guard pendingCutPackageNodes.isEmpty else {
            presentPendingCutGuard(message: "存在未粘贴的剪切包，不能关闭。请先粘贴或回退剪切。")
            return
        }
        isClosingClassSessionWithSync = true
        TeachingClassSessionCenter.shared.markToolbarFinishing()
        statusMessage = finishClass ? "正在保存并同步后下课..." : "正在保存并同步后退出..."
        let session = activeClassSession
        Task(priority: .userInitiated) {
            do {
                try await saveAndSyncClassSessionForClose()
                await MainActor.run {
                    if finishClass {
                        session?.onFinishClass()
                    } else {
                        session?.onExitSession()
                    }
                    finalizeImageUndoStashAfterSuccessfulClose()
                    TeachingClassSessionCenter.shared.end()
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isClosingClassSessionWithSync = false
                    statusMessage = "关闭前同步失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private var classSessionToolbarVerticalPadding: CGFloat {
        #if os(macOS)
        2
        #else
        6
        #endif
    }

    private var classSessionToolbar: some View {
        HStack(spacing: 4) {
            HStack(spacing: 8) {
            Button {
                loadLessonCompletionFiles()
            } label: {
                Label("随堂", systemImage: "book.closed")
                    .teachingToolbarHitTarget()
            }
            .buttonStyle(.plain)
            .focusable(false)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        freezeCourseInsertAnchorIfNeeded()
                    }
            )

            Button {
                requestClassUpdatePreview()
            } label: {
                Label("更新", systemImage: "arrow.clockwise")
                    .teachingToolbarHitTarget()
                    .overlay(alignment: .topTrailing) {
                        if hasPendingCutPackage {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 8, height: 8)
                                .offset(x: 4, y: -4)
                                .accessibilityLabel("剪切包待处理")
                                .allowsHitTesting(false)
                        }
                    }
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(pendingClassUpdateCount > 0 ? appHighlightBlue : .clear)
            )
            .foregroundStyle(pendingClassUpdateCount > 0 ? .white : .primary)

            if activeClassSession?.kind == .teaching {
                Button {
                    openReflectionInNode()
                } label: {
                    Label("课反", systemImage: "square.and.pencil")
                        .teachingToolbarHitTarget()
                }
                .buttonStyle(.plain)
            }

            if !isReadOnlyRendered {
                Button {
                    closeClassSessionAfterSync(finishClass: true)
                } label: {
                    Label("下课", systemImage: "stop.fill")
                        .teachingToolbarHitTarget()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
            }

            Button {
                closeNotebookFromToolbar()
            } label: {
                Label("关闭", systemImage: "xmark")
                    .teachingToolbarHitTarget()
            }
            .buttonStyle(.plain)

            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 6)
            .padding(.vertical, classSessionToolbarVerticalPadding)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 9))

            Divider()
                .frame(height: 24)

            HStack(spacing: 12) {
                TeachingAnnotationToolbarControl(
                    controller: isWhiteboardPresented ? whiteboardController : annotationController
                )
                if NodeMarkdownFeatureFlags.textKit2EditorEnabled {
                    Button {
                        toggleWhiteboard()
                    } label: {
                        Label(isWhiteboardPresented ? "清空白板" : "白板", systemImage: "rectangle.and.pencil.and.ellipsis")
                            .teachingToolbarHitTarget()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isWhiteboardPresented ? appHighlightBlue : .primary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, classSessionToolbarVerticalPadding)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func toggleWhiteboard() {
        whiteboardController.clearAll()
        if isWhiteboardPresented {
            isWhiteboardPresented = false
        } else {
            #if os(macOS)
            NSApp.keyWindow?.makeFirstResponder(nil)
            #endif
            whiteboardController.followsDocument = false
            whiteboardController.tool = .pen
            whiteboardController.isActive = true
            isWhiteboardPresented = true
        }
    }

    private func loadLessonCompletionFiles() {
        do {
            // 手势按下阶段应当已经冻结；键盘快捷触发等路径在这里补一次。
            freezeCourseInsertAnchorIfNeeded()
            let storedActiveRow: Int? = {
                guard case let .node(nodeID) = pendingCourseInsertAnchor else { return nil }
                return documentIndex.row(for: nodeID)
            }()
            Task {
                await TeachingCourseEditingAnchorStore.shared.setActiveRow(
                    filePath: fileURL.path,
                    rowIndex: storedActiveRow
                )
            }
            guard let student = resolveStudentForNotebook() else {
                pendingCourseInsertAnchor = nil
                statusMessage = "无法识别当前学生，无法加载完成清单。"
                showLessonChecklistSheet = true
                return
            }
            lessonCompletionFiles = try TeachingCourseWorkflowService
                .lessonCompletionChecklistFiles(student: student)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if lessonCompletionFiles.isEmpty {
                statusMessage = "未找到完成清单，请先执行上课准备。"
                showLessonChecklistSheet = true
            } else if lessonCompletionFiles.count == 1, let onlyFile = lessonCompletionFiles.first {
                courseChecklistPickingTarget = TeachingLessonChecklistPickingTarget(id: onlyFile.path)
                statusMessage = "已自动进入唯一完成清单。"
            } else {
                showLessonChecklistSheet = true
            }
        } catch {
            pendingCourseInsertAnchor = nil
            statusMessage = "读取教案清单失败：\(error.localizedDescription)"
        }
    }

    /// toolbar按钮会在action之前让NSTextView失焦，因此必须在按下阶段冻结。
    /// 活动行只是历史位置；只有输入会话仍然有效时，它才是插入锚点。
    /// ESC或其他失焦已经结束输入会话，即使活动行回调尚未清空，也必须使用文末。
    private func freezeCourseInsertAnchorIfNeeded() {
        guard pendingCourseInsertAnchor == nil else { return }
        let activeNodeID = activeEditorRowIndex.flatMap { rowIndex in
            document.nodes.indices.contains(rowIndex) ? document.nodes[rowIndex].id : nil
        }
        pendingCourseInsertAnchor = TeachingCourseInsertAnchor.resolve(
            isEditing: isTextInputSessionActive,
            activeNodeID: activeNodeID
        )
        NodeMarkdownDiagnostic33.record(
            "随堂锚点冻结 editing=\(isTextInputSessionActive) activeNode=\(activeNodeID?.uuidString ?? "nil") result=\(String(describing: pendingCourseInsertAnchor))"
        )
    }

    private func prepareNotebookForChecklistMutation() async throws {
        commitPendingDraftBeforeSyncIfNeeded()
        try await persistCurrentDocumentToDiskForSync()
    }

    private func applyCoursePickedRows(_ rows: [ChecklistTemplateRow], completionChecklistPath: String?) {
        let diagnosticID = String(UUID().uuidString.prefix(8))
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) 编辑器收到清单 "
                + TeachingCourseDiagnostic116.rowSummary(rows)
                + " checklist=\(completionChecklistPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "nil")"
        )
        guard !rows.isEmpty else {
            pendingCourseInsertAnchor = nil
            statusMessage = "未选择可插入的H3包。"
            TeachingCourseDiagnostic116.record("op=\(diagnosticID) 编辑器终止 reason=rows为空")
            return
        }
        guard let student = resolveStudentForNotebook() else {
            statusMessage = "无法识别当前学生，插入失败。"
            TeachingCourseDiagnostic116.record("op=\(diagnosticID) 编辑器终止 reason=无法识别学生")
            return
        }
        commitPendingDraftBeforeSyncIfNeeded()
        let insertionAnchor = pendingCourseInsertAnchor ?? .documentEnd
        let insertionActiveNodeID: UUID? = {
            guard case let .node(nodeID) = insertionAnchor else { return nil }
            return nodeID
        }()
        pendingCourseInsertAnchor = nil
        beginExclusiveNotebookOperation()
        statusMessage = "正在插入教案内容..."
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) 准备异步插入 student=\(student.name) anchor=\(String(describing: insertionAnchor)) memoryNodes=\(document.nodes.count) revision=\(documentRevision)/\(persistedDocumentRevision)"
        )
        Task(priority: .userInitiated) {
            let operationStart = TeachingCourseDiagnostic116.now()
            do {
                let persistStart = TeachingCourseDiagnostic116.now()
                try await persistCurrentDocumentToDiskForSync()
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) 插入前保存完成 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: persistStart)))ms"
                )
                let workflowStart = TeachingCourseDiagnostic116.now()
                let summary = try await TeachingCourseWorkflowService.insertLessonPackagesIntoNotebook(
                    student: student,
                    pickedRows: rows,
                    completionChecklistFileURL: completionChecklistPath.flatMap { URL(fileURLWithPath: $0) },
                    insertionAnchorOverride: insertionAnchor,
                    usesStoredActiveRow: false,
                    diagnosticID: diagnosticID
                )
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) workflow返回 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: workflowStart)))ms insertedPackages=\(summary.insertedPackageCount) skipped=\(summary.skippedPackageCount) insertedNodes=\(summary.insertedNodes.count) firstRow=\(summary.firstInsertedRowIndex.map(String.init) ?? "nil")"
                )
                await MainActor.run {
                    let undoHint = summary.canUndo ? "（可撤销）" : ""
                    statusMessage = "插入完成：成功\(summary.insertedPackageCount) 跳过\(summary.skippedPackageCount)\(undoHint)"
                    NodeMarkdownDiagnostic33.record(
                        "随堂插入 anchor=\(String(describing: insertionAnchor)) inserted=\(summary.insertedPackageCount) skipped=\(summary.skippedPackageCount) firstRow=\(summary.firstInsertedRowIndex.map(String.init) ?? "nil") preserveNode=\(insertionActiveNodeID?.uuidString ?? "nil")"
                    )
                    applyNotebookInsertInPlace(
                        summary: summary,
                        preserveActiveNodeID: insertionActiveNodeID,
                        diagnosticID: diagnosticID
                    )
                    endExclusiveNotebookOperation()
                    TeachingCourseDiagnostic116.record(
                        "op=\(diagnosticID) UI回放完成 totalDuration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: operationStart)))ms memoryNodes=\(document.nodes.count)"
                    )
                }
            } catch {
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) 插入异常 type=\(String(reflecting: type(of: error))) message=\(error.localizedDescription) totalDuration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: operationStart)))ms"
                )
                await MainActor.run {
                    endExclusiveNotebookOperation()
                    statusMessage = "插入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 随堂插入H3包的就地应用：磁盘已由服务写入，父页面直接在本内存 document 上
    /// 重放同一插入，并让 ProseMirror 就地同步，不再整篇重载。
    private func applyNotebookInsertInPlace(
        summary: TeachingCourseInsertSummary,
        preserveActiveNodeID: UUID?,
        diagnosticID: String
    ) {
        guard let newDocument = summary.writtenDocument, let writtenDigest = summary.writtenDigest else { return }
        let applyStart = TeachingCourseDiagnostic116.now()
        let previousDocument = document
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) UI回放开始 previousNodes=\(previousDocument.nodes.count) insertedNodes=\(summary.insertedNodes.count) firstRow=\(summary.firstInsertedRowIndex.map(String.init) ?? "nil")"
        )
        for node in summary.insertedNodes.lazy.filter({ $0.level == 3 }).prefix(8) {
            TeachingH3InsertDiagnostic123.record("op=\(diagnosticID) stage=父页面回放H3 node=\(node.id) level=\(node.level) chars=\(node.text.utf16.count)")
        }
        imageReferenceIndex = nil
        document = newDocument
        fileMeta.diskDigest = writtenDigest
        fileMeta.diskPath = fileURL.standardizedFileURL.path
        synchronizeDocumentIndex(
            previousDocument: previousDocument,
            currentDocument: newDocument,
            activeRowIndex: nil,
            force: true
        )
        rowsSnapshot = NodeMarkdownHTMLBuilder.buildRows(
            document: newDocument,
            style: settingsCenter.documentStyle
        )
        documentRevision = 0
        persistedDocumentRevision = 0
        saveState = .clean
        activeEditorRowIndex = preserveActiveNodeID.flatMap { documentIndex.row(for: $0) }
        if activeEditorRowIndex == nil {
            textKit2FocusLocation = nil
        }
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) UI回放内存更新结束 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: applyStart)))ms newNodes=\(newDocument.nodes.count) inPlaceRequest准备"
        )
        textKitDraft = NodeMarkdownPlainTextCodec.serialize(document: newDocument)
        textKitDraftRowMetadata = makeTextKitRowMetadata(for: newDocument)
        requestInPlaceDocumentSynchronization(newDocument, diagnosticID: diagnosticID)
        TeachingCourseDiagnostic116.record(
            "op=\(diagnosticID) inPlaceRequest已发布 totalDuration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: applyStart)))ms draftUTF16=\((textKitDraft as NSString).length) metadata=\(textKitDraftRowMetadata.count)"
        )
        rebuildSearchResults()
        _ = packageChangeTracker.reconcileAfterExternalReload(
            previousDocument: previousDocument,
            currentDocument: document
        )
        if isClassSessionEditor {
            packageChangeTracker.beginTrackingRow(
                rowIndex: activeEditorRowIndex,
                document: document,
                structuralIndex: documentIndex
            )
        }
        refreshLocalPackageListsAndLight()
    }

    private func requestInPlaceDocumentSynchronization(_ document: NodeMarkdownDocument, diagnosticID: String? = nil) {
        inPlaceEditRequest = NodeMarkdownInPlaceEditRequest(
            command: .synchronize(nodes: document.nodes.map {
                NodeMarkdownTextKit2Node(
                    id: $0.id,
                    level: $0.level,
                    content: NodeMarkdownLegacyAttachmentSourceRepair.repair($0.text),
                    sourceID: $0.sourceID,
                    sourceFile: $0.sourceFile
                )
            }),
            diagnosticID: diagnosticID
        )
    }

    private func refreshNotebookFromDiskAfterExternalWrite(
        preserveActiveNodeID: UUID?,
        failureMessagePrefix: String,
        avoidsTextReplacementWhenLayoutIsUnchanged: Bool = false
    ) {
        do {
            let previousDocument = document
            let loaded = try NodeMarkdownFileManager.read(fileURL: fileURL)
            var parsedDocument = loaded.0
            _ = parsedDocument.ensureTrailingBlankLine(defaultLevel: 1)
            if avoidsTextReplacementWhenLayoutIsUnchanged,
               documentsHaveSameEditorLayout(previousDocument, parsedDocument) {
                applyMetadataOnlyNotebookReload(
                    parsedDocument: parsedDocument,
                    parsedMeta: loaded.1,
                    previousDocument: previousDocument,
                    preserveActiveNodeID: preserveActiveNodeID
                )
                return
            }
            imageReferenceIndex = nil
            document = parsedDocument
            synchronizeDocumentIndex(
                previousDocument: previousDocument,
                currentDocument: parsedDocument,
                activeRowIndex: nil,
                force: true
            )
            fileMeta = loaded.1
            rowsSnapshot = NodeMarkdownHTMLBuilder.buildRows(
                document: parsedDocument,
                style: settingsCenter.documentStyle
            )
            documentRevision = 0
            persistedDocumentRevision = 0
            saveState = .clean
            activeEditorRowIndex = preserveActiveNodeID.flatMap { documentIndex.row(for: $0) }
            if activeEditorRowIndex == nil {
                textKit2FocusLocation = nil
            }
            // 先按UUID恢复活动Node，再发布整篇外部文本。两套TextKit管线由此在
            // 同一次刷新中拿到正确行身份，不会先用旧行号滚动、再二次纠正。
            refreshTextKitDraftFromDocument(forceExternalSync: true)
            rebuildSearchResults()
            _ = packageChangeTracker.reconcileAfterExternalReload(
                previousDocument: previousDocument,
                currentDocument: document
            )
            if isClassSessionEditor {
                packageChangeTracker.beginTrackingRow(
                    rowIndex: activeEditorRowIndex,
                    document: document,
                    structuralIndex: documentIndex
                )
            }
            refreshLocalPackageListsAndLight()
        } catch {
            statusMessage = "\(failureMessagePrefix)：\(error.localizedDescription)"
            reloadFromDisk()
        }
    }

    /// 保存与更新不能因为Cache或Source字段变化而替换整篇NSTextStorage。
    /// UUID、层级和正文均相同时，屏幕上的文字布局就是同一份文档。
    private func documentsHaveSameEditorLayout(
        _ lhs: NodeMarkdownDocument,
        _ rhs: NodeMarkdownDocument
    ) -> Bool {
        lhs.nodes.count == rhs.nodes.count && zip(lhs.nodes, rhs.nodes).allSatisfy { current, other in
            current.id == other.id
                && current.level == other.level
                && current.text == other.text
        }
    }

    private func applyMetadataOnlyNotebookReload(
        parsedDocument: NodeMarkdownDocument,
        parsedMeta: NodeMarkdownFileMeta,
        previousDocument: NodeMarkdownDocument,
        preserveActiveNodeID: UUID?
    ) {
        imageReferenceIndex = nil
        document = parsedDocument
        // 正文和结构没有变化，索引与textKitDraft保持原样；只发布不可见的同步元数据。
        textKitDraftRowMetadata = makeTextKitRowMetadata(for: parsedDocument)
        fileMeta = parsedMeta
        documentRevision = 0
        persistedDocumentRevision = 0
        saveState = .clean
        activeEditorRowIndex = preserveActiveNodeID.flatMap { documentIndex.row(for: $0) }
        if activeEditorRowIndex == nil {
            textKit2FocusLocation = nil
        }
        _ = packageChangeTracker.reconcileAfterExternalReload(
            previousDocument: previousDocument,
            currentDocument: parsedDocument
        )
        if isClassSessionEditor {
            packageChangeTracker.beginTrackingRow(
                rowIndex: activeEditorRowIndex,
                document: parsedDocument,
                structuralIndex: documentIndex
            )
        }
        refreshLocalPackageListsAndLight()
        rebuildSearchResults()
    }

    private func resolveStudentForNotebook() -> TeachingStudentItem? {
        guard fileURL.lastPathComponent.hasPrefix("随堂笔记_") else { return nil }
        guard let students = try? TeachingStudentSettingsStore.loadStudents() else { return nil }
        let folderName = fileURL.deletingLastPathComponent().lastPathComponent
        return students.first(where: { $0.name == folderName })
    }

    private func refreshPendingClassUpdateCount() {
        guard isClassSessionEditor else {
            pendingClassUpdateCount = 0
            dirtyPackageItems = []
            newPackageItems = []
            return
        }
        let student = (isClassSessionEditor ? resolveStudentForNotebook() : nil)
        packageChangeTracker.schedulePendingRefresh(student: student) { count in
            pendingClassUpdateCount = max(count, packageChangeTracker.localPendingCount())
        }
    }

    private func refreshLocalPackageListsAndLight(affectedH3IDs: Set<UUID>? = nil) {
        let index = affectedH3IDs == nil ? nil : documentIndex
        dirtyPackageItems = packageChangeTracker.dirtyPackageDisplayItems(document: document, structuralIndex: index)
        newPackageItems = packageChangeTracker.newPackageDisplayItems(
            document: document, structuralIndex: index, affectedH3IDs: affectedH3IDs
        )
        pendingClassUpdateCount = packageChangeTracker.localPendingCount()
    }

    private func requestClassUpdatePreview() {
        commitPendingDraftBeforeSyncIfNeeded()
        guard let student = resolveStudentForNotebook() else {
            statusMessage = "无法识别当前学生，更新失败。"
            return
        }
        statusMessage = "正在分析更新包..."
        Task(priority: .userInitiated) {
            do {
                try await persistCurrentDocumentToDiskForSync()
                let preview = try await packageChangeTracker.loadPreview(student: student)
                await MainActor.run {
                    refreshLocalPackageListsAndLight()
                    let localDirtyCount = dirtyPackageItems.count
                    let localNewCount = newPackageItems.count
                    let previewDirtyCount = preview.dirtyPackageCount
                    let previewNewCount = preview.newPackageCount
                    let displayDirtyCount = max(previewDirtyCount, localDirtyCount)
                    let displayNewCount = max(previewNewCount, localNewCount)
                    pendingClassUpdateCount = max(
                        pendingClassUpdateCount,
                        preview.totalPendingCount
                    )
                    TeachingDebugLogStore.append(
                        "open update sheet counts | local(dirty:\(localDirtyCount),new:\(localNewCount)) preview(dirty:\(previewDirtyCount),new:\(previewNewCount),source:\(preview.sourceUpdatePackageCount),conflict:\(preview.conflictPackageCount)) display(dirty:\(displayDirtyCount),new:\(displayNewCount)) pending:\(pendingClassUpdateCount)",
                        category: "TeachingCourse.UpdatePreview"
                    )
                    classUpdatePresentation = NodeMarkdownClassUpdatePresentation(
                        preview: preview, dirtyItems: dirtyPackageItems, newItems: newPackageItems
                    )
                    statusMessage = "更新预览就绪。"
                }
            } catch {
                await MainActor.run {
                    statusMessage = "更新预览失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func runClassUpdate(
        selectedNewPackageIDs: Set<String>, placementTarget: TeachingCourseUpdatePlacementTarget?
    ) {
        commitPendingDraftBeforeSyncIfNeeded()
        guard let student = resolveStudentForNotebook() else {
            statusMessage = "无法识别当前学生，更新失败。"
            return
        }
        let preservedActiveNodeID = activeEditorRowIndex.flatMap { rowIndex in
            document.nodes.indices.contains(rowIndex) ? document.nodes[rowIndex].id : nil
        }
        beginExclusiveNotebookOperation()
        statusMessage = "正在回传更新..."
        Task(priority: .userInitiated) {
            do {
                // 更新只清洗实际回传的H3包。整篇空行整理属于下课/关闭，
                // 在这里执行会改变焦点上方布局并造成不必要的视野跳动。
                try await persistCurrentDocumentToDiskForSync(cleanForFinalization: false)
                let summary = try await TeachingCoursePackageSyncExecutor.syncDirtyPackages(
                    student: student,
                    placementTarget: placementTarget,
                    allowedNewPackageIDs: selectedNewPackageIDs
                )
                await MainActor.run {
                    pendingClassUpdateCount = packageChangeTracker.resetPendingCount()
                    structuralBaseline = nil
                    packageChangeTracker.acceptSuccessfulSyncResults(
                        summary.packageResults,
                        document: document
                    )
                    let failed = summary.packageResults.filter { !$0.success }
                    refreshNotebookFromDiskAfterExternalWrite(
                        preserveActiveNodeID: preservedActiveNodeID,
                        failureMessagePrefix: "更新完成，但刷新失败",
                        avoidsTextReplacementWhenLayoutIsUnchanged: true
                    )
                    endExclusiveNotebookOperation()
                    if failed.isEmpty {
                        statusMessage = "更新完成：回传\(summary.updatedSourcePackageCount) 新收集\(summary.collectedNewPackageCount) 冲突\(summary.conflictPackageCount)"
                    } else {
                        syncFailureMessages = failed.map { item in
                            let title = item.packageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            let displayTitle = title.isEmpty ? "(空标题H3)" : title
                            return "\(displayTitle)：\(item.reason)"
                        }
                        showSyncFailureSheet = true
                        statusMessage = "更新部分失败：成功\(summary.packageResults.count - failed.count)，失败\(failed.count)"
                    }
                }
            } catch {
                await MainActor.run {
                    endExclusiveNotebookOperation()
                    statusMessage = "更新失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func openReflectionInNode() {
        do {
            reflectionShowStudentInfo = false
            let studentFolder = fileURL.deletingLastPathComponent()
            let documents = try FileManager.default.contentsOfDirectory(
                at: studentFolder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            .filter(TeachingMarkdownFileName.isReflection)
            reflectionFiles = TeachingMarkdownFileName.preferredCopies(documents, kind: .table, legacyExtension: "csv")
                .sorted { TeachingMarkdownFileName.stem($0) < TeachingMarkdownFileName.stem($1) }
            reflectionIndex = reflectionFiles.firstIndex {
                TeachingMarkdownFileName.reflectionDate($0) == Self.reflectionDateToken()
            } ?? max(0, reflectionFiles.count - 1)
            guard reflectionFiles.indices.contains(reflectionIndex) else {
                statusMessage = "未找到当天课反文件。"
                return
            }
            reflectionPresentation = ReflectionPresentation(fileURL: reflectionFiles[reflectionIndex])
        } catch {
            statusMessage = "读取上课信息失败：\(error.localizedDescription)"
        }
    }

    private var studentInfoReflectionURL: URL? {
        let studentFolder = fileURL.deletingLastPathComponent()
        let studentName = studentFolder.lastPathComponent
        let direct = ArchiveStorage.preferredSingleListDocument(
            studentFolder.appendingPathComponent("学生信息_\(studentName).表格.MD")
        )
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        return try? FileManager.default.contentsOfDirectory(
            at: studentFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .first(where: {
            (TeachingMarkdownFileName.isKind($0, .table) || $0.pathExtension.lowercased() == "csv")
                && $0.lastPathComponent.hasPrefix("学生信息_")
        })
    }

    private static func reflectionDateToken(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyMMdd"
        return formatter.string(from: date)
    }

    private var currentReflectionFileURL: URL? {
        if reflectionShowStudentInfo {
            return studentInfoReflectionURL
        }
        guard reflectionFiles.indices.contains(reflectionIndex) else { return nil }
        return reflectionFiles[reflectionIndex]
    }

    private var searchButton: some View {
        Button {
            showSearchPopover.toggle()
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .appGlassButtonStyle()
        .help("搜索")
        .keyboardShortcut("f", modifiers: .command)
        .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("搜索")
                    .font(.headline)
                TextField("输入关键词", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        performSearch()
                    }
                if isTeachingNotebookFile {
                    NodeMarkdownSearchScopePicker(scope: $notebookBodySearchScope)
                        .onChange(of: notebookBodySearchScope) { _, _ in rebuildSearchResults() }
                }
                Text("共 \(searchResults.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button {
                        findPrevious()
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .appGlassButtonStyle()
                    .disabled(searchResults.isEmpty)
                    Button {
                        findNext()
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .appGlassButtonStyle()
                    .disabled(searchResults.isEmpty)
                    Spacer()
                    Button {
                        performSearch()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .keyboardShortcut(.return, modifiers: [])
                    .appGlassButtonStyle(.prominent)
                    .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(12)
            .frame(width: 240)
        }
    }

    private var colorSchemeButton: some View {
        Button {
            toggleColorScheme()
        } label: {
            Image(systemName: effectiveIsDarkMode ? "moon.stars.fill" : "sun.max.fill")
        }
        .appGlassButtonStyle()
        .disabled(settingsCenter.documentStyle.fixedColorScheme != nil)
        .help("深浅切换")
    }

    private var styleButton: some View {
        Button {
            showSettingsSheet = true
        } label: {
            Image(systemName: "textformat")
        }
        .appGlassButtonStyle()
        .help("文档样式")
    }

    private var tocButton: some View {
        Button {
            showTOCPopover = true
        } label: {
            Image(systemName: "list.bullet.indent")
        }
        .appGlassButtonStyle()
        .help("TOC")
        .popover(isPresented: $showTOCPopover, arrowEdge: .bottom) {
            NodeMarkdownTOCPanelView(
                headings: headings(includingBody: isTeachingNotebookFile),
                usesNotebookSearchScope: isTeachingNotebookFile,
                expandMode: $tocExpandMode,
                allowsReordering: !isReadOnlyRendered,
                onMove: moveNodePackageFromTOC
            ) { selected in
                activeSearchRowIndex = selected.rowIndex
                let requestToken = textKit2NavigationRequestToken &+ 1
                textKit2NavigationRequestToken = requestToken
                showTOCPopover = false
            }
            .frame(width: 330, height: 390)
        }
    }

    private var exportMenu: some View {
        Menu {
            Button("导出为PDF") { beginExport(format: .pdf) }
            Button("导出PDF分H1") { beginExport(format: .h1PDF) }
            Button("导出PDF分文件") { beginExport(format: .splitPDF) }
            Button("导出为黑白PDF") { beginExport(format: .monochromePDF) }
            Button("导出黑白PDF分H1") { beginExport(format: .monochromeH1PDF) }
            Button("导出PDF黑白分文件") { beginExport(format: .monochromeSplitPDF) }
            Button("导出为HTML") { beginExport(format: .html) }
            Button("导出为MD") { beginExport(format: .markdown) }
            Button("导出为Word") { beginExport(format: .word) }
            Button("导出PDF（可调字体大小）") { showScaledPDFSheet = true }
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .appGlassControlChrome(.prominent)
        .help("导出")
    }

    private var saveButton: some View {
        Button {
            saveToDisk()
        } label: {
            Image(systemName: saveIconName)
                .foregroundStyle(saveIconColor)
                .overlay(alignment: .topTrailing) {
                    if hasPendingCutPackage {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8, height: 8)
                            .offset(x: 4, y: -4)
                            .accessibilityLabel("剪切包待处理")
                    }
                }
        }
        .appGlassButtonStyle(saveButtonTier)
        .help(hasPendingCutPackage ? "保存（存在未粘贴剪切包）" : "保存")
        .keyboardShortcut("s", modifiers: .command)
    }

    private var hasPendingCutPackage: Bool {
        !pendingCutPackageNodes.isEmpty
    }

    private var cleanupButton: some View {
        Button {
            cleanEmptyNodes()
        } label: {
            Image(systemName: "trash.slash")
        }
        .appGlassButtonStyle()
        .help("清理空节点")
    }

    private var effectiveIsDarkMode: Bool {
        switch preferredColorScheme {
        case .dark:
            return true
        case .light:
            return false
        case .none:
            return systemColorScheme == .dark
        case .some:
            return false
        }
    }

    private func toggleColorScheme() {
        guard settingsCenter.documentStyle.fixedColorScheme == nil else { return }
        if preferredSchemeOverride == nil {
            preferredSchemeOverride = systemColorScheme == .dark ? .light : .dark
            return
        }
        preferredSchemeOverride = preferredSchemeOverride == .dark ? .light : .dark
    }

    private func findNext() {
        guard !searchResults.isEmpty else { return }
        let nextIndex: Int
        if let activeSearchResultIndex {
            nextIndex = (activeSearchResultIndex + 1) % searchResults.count
        } else {
            nextIndex = 0
        }
        selectSearchResult(at: nextIndex)
    }

    private func findPrevious() {
        guard !searchResults.isEmpty else { return }
        let previousIndex: Int
        if let activeSearchResultIndex {
            previousIndex = (activeSearchResultIndex - 1 + searchResults.count) % searchResults.count
        } else {
            previousIndex = max(0, searchResults.count - 1)
        }
        selectSearchResult(at: previousIndex)
    }

    private func selectSearchResult(at index: Int) {
        guard searchResults.indices.contains(index) else { return }
        let result = searchResults[index]
        activeSearchResultIndex = index
        activeSearchRowIndex = result.rowIndex
        let requestToken = textKit2NavigationRequestToken &+ 1
        textKit2NavigationRequestToken = requestToken
    }

    private func performSearch() {
        committedSearchText = searchText
        rebuildSearchResults()
    }

    private func rebuildSearchResults() {
        let query = searchQuery
        guard !query.isEmpty else {
            searchResults = []
            activeSearchResultIndex = nil
            activeSearchRowIndex = nil
            return
        }

        let previousMatch: (rowIndex: Int, location: Int)? = {
            guard let activeSearchResultIndex, searchResults.indices.contains(activeSearchResultIndex) else { return nil }
            let previous = searchResults[activeSearchResultIndex]
            return (previous.rowIndex, previous.matchLocationInRow)
        }()

        searchResults = nodeMarkdownBuildSearchResults(
            in: document.nodes,
            query: query,
            scope: editorSearch.scope
        )
        guard !searchResults.isEmpty else {
            activeSearchResultIndex = nil
            activeSearchRowIndex = nil
            return
        }

        if let previousMatch,
           let matchedIndex = searchResults.firstIndex(where: {
               $0.rowIndex == previousMatch.rowIndex && $0.matchLocationInRow == previousMatch.location
           }) {
            activeSearchResultIndex = matchedIndex
            activeSearchRowIndex = previousMatch.rowIndex
        } else if let previousMatch,
                  let matchedIndex = searchResults.firstIndex(where: { $0.rowIndex == previousMatch.rowIndex }) {
            activeSearchResultIndex = matchedIndex
            activeSearchRowIndex = previousMatch.rowIndex
        } else {
            activeSearchResultIndex = 0
            activeSearchRowIndex = searchResults[0].rowIndex
        }
    }

    private func clearSearchState() {
        searchText = ""
        committedSearchText = ""
        searchResults = []
        activeSearchResultIndex = nil
        activeSearchRowIndex = nil
    }

    private func finishSearchForEditing() {
        guard showSearchPopover || !searchText.isEmpty || !committedSearchText.isEmpty || !searchResults.isEmpty else {
            return
        }
        clearSearchState()
        showSearchPopover = false
    }

    @ViewBuilder
    private var bottomEditorPanel: some View {
        if let activeEditorRowIndex, document.nodes.indices.contains(activeEditorRowIndex) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("行内编辑（3行）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("L\(document.nodes[activeEditorRowIndex].level)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                NodeMarkdownThreeLineEditor(text: $bottomEditorText)
                    .frame(height: 78)
                    .padding(6)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                if containsFormula(bottomEditorText) {
                    NodeMarkdownFormulaPreviewView(source: bottomEditorText)
                        .frame(height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private var textKit2FocusLocationOverlay: some View {
        if let textKit2FocusLocation {
            HStack(spacing: 18) {
                Text("行 \(textKit2FocusLocation.rowIndex.map { String($0 + 1) } ?? "-")")
                if let column = textKit2FocusLocation.column {
                    Text("列 \(column + 1)")
                }
                Text("offset \(textKit2FocusLocation.location)")
                if textKit2FocusLocation.length > 0 {
                    Text("选中 \(textKit2FocusLocation.length)")
                }
            }
            .font(.system(size: 34, weight: .bold, design: .monospaced))
            .foregroundStyle(.primary)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 5)
        }
    }

    private func cleanEmptyNodes() {
        let previousDocument = document
        let removed = document.removeEmptyNodes(keepProtectedH3: true)
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        if removed > 0 {
            documentIndex.rebuild(from: document.nodes)
            if isClassSessionEditor {
                _ = packageChangeTracker.recordParseMutation(
                    previousDocument: previousDocument,
                    currentDocument: document,
                    activeRowIndex: activeEditorRowIndex
                )
                refreshLocalPackageListsAndLight()
            }
            markDocumentDirty()
            scheduleSnapshotRebuild()
            rebuildSearchResults()
            statusMessage = "已清理空节点：\(removed)"
        }
    }

    private func handleActiveEditorRowChange(_ rowIndex: Int?) {
        guard activeEditorRowIndex != rowIndex else { return }
        if isClassSessionEditor {
            _ = packageChangeTracker.finishTrackingPreviousRow(
                newRowIndex: rowIndex,
                document: document,
                structuralIndex: documentIndex
            )
            packageChangeTracker.beginTrackingRow(
                rowIndex: rowIndex,
                document: document,
                structuralIndex: documentIndex
            )
            refreshLocalPackageListsAndLight()
        }
        activeEditorRowIndex = rowIndex
        Task {
            await TeachingCourseEditingAnchorStore.shared.setActiveRow(filePath: fileURL.path, rowIndex: rowIndex)
        }
        guard let rowIndex, document.nodes.indices.contains(rowIndex) else { return }
        isUpdatingBottomEditorText = true
        bottomEditorText = document.nodes[rowIndex].text
        isUpdatingBottomEditorText = false
    }

    /// AppKit编辑器可能在SwiftUI执行updateNSView期间同步报告焦点和活动行。
    /// 该调用栈内禁止修改@State；统一推迟到本轮视图更新结束后，再以原顺序
    /// 执行完整状态事务。不能把refreshLocalPackageListsAndLight中的多个赋值
    /// 分别异步化，否则脏包列表、选择集合和计数会短暂属于不同版本。
    private func enqueueEditorStateUpdate(_ update: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            update()
        }
    }

    private func applyBottomEditorTextChange(_ newValue: String) {
        guard !isUpdatingBottomEditorText else { return }
        guard let rowIndex = activeEditorRowIndex, document.nodes.indices.contains(rowIndex) else { return }
        guard document.nodes[rowIndex].text != newValue else { return }
        let previousDocument = document
        document.updateText(at: rowIndex, to: newValue, structuralIndex: documentIndex)
        if isClassSessionEditor {
            _ = packageChangeTracker.recordDocumentMutation(
                previousDocument: previousDocument,
                currentDocument: document
            )
            refreshLocalPackageListsAndLight()
        }
        cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: document)
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        markDocumentDirty()
        scheduleSnapshotRebuild()
        rebuildSearchResults()
    }

    private func containsFormula(_ text: String) -> Bool {
        text.contains("$")
    }

    private func deleteNodePackageAtRow(_ rowIndex: Int) {
        commitPendingDraftBeforeSyncIfNeeded()
        guard document.nodes.indices.contains(rowIndex) else { return }
        if isLessonPlanEditor, document.nodes[rowIndex].level == 3 {
            deleteProtectedH3PackageAtRow(rowIndex)
            return
        }
        guard let packageRange = packageRangeForNodePackage(at: rowIndex) else { return }
        let previousDocument = document
        let removedNodes = Array(document.nodes[packageRange])

        let removedRoot = document.nodes[packageRange.lowerBound]
        document.nodes.removeSubrange(packageRange)
        if document.nodes.isEmpty {
            document.nodes = [NodeMarkdownNode(level: 1, text: "")]
        }
        _ = document.ensureTrailingBlankLine(defaultLevel: min(12, max(1, document.nodes.last?.level ?? 1)))
        documentIndex.rebuild(from: document.nodes)
        clearEditorFocusAfterPackageDeletion()
        cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: document)

        if isClassSessionEditor {
            _ = packageChangeTracker.recordRemovedNodePackage(
                removedNodes: removedNodes,
                previousDocument: previousDocument,
                currentDocument: document
            )
        } else if removedRoot.level == 3,
                  removedRoot.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = packageChangeTracker.recordNewPackageDeletion(h3NodeID: removedRoot.id.uuidString)
        }

        refreshTextKitDraftFromDocument(forceExternalSync: true)
        markDocumentDirty()
        scheduleSnapshotRebuild()
        rebuildSearchResults()
        refreshLocalPackageListsAndLight()
        let completionReset = resetCompletionRowsForRemovedPackages(
            removedNodes,
            remainingDocument: document
        )
        NodeMarkdownDiagnostic33.record(
            "包删除 rootRow=\(rowIndex) removedNodes=\(removedNodes.count) removedH3=\(removedNodes.filter { $0.level == 3 }.map { $0.id.uuidString }) resetChecklist=\(completionReset.count) error=\(completionReset.error ?? "none")"
        )
        if let error = completionReset.error {
            statusMessage = "已删除节点包，但完成清单回退失败：\(error)"
        } else if completionReset.count > 0 {
            statusMessage = "已删除节点包，完成清单退回\(completionReset.count)项未完成"
        } else {
            statusMessage = "已删除节点包"
        }
    }

    /// 一次包删除可以同时包含多个H3。只对真正从文档消失的非空已入库H3回退完成状态；
    /// 如果同一母本包仍在随堂笔记中，完成清单保持完成。
    private func resetCompletionRowsForRemovedPackages(
        _ removedNodes: [NodeMarkdownNode],
        remainingDocument: NodeMarkdownDocument
    ) -> (count: Int, error: String?) {
        guard isClassSessionEditor, let student = resolveStudentForNotebook() else { return (0, nil) }
        let remainingKeys = Set(remainingDocument.nodes.compactMap { node -> String? in
            guard node.level == 3 else { return nil }
            let sourceFile = node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let sourceID = node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !sourceFile.isEmpty, !sourceID.isEmpty else { return nil }
            return "\(sourceFile)#\(sourceID)"
        })
        let removedRoots = removedNodes.filter { node in
            guard node.level == 3,
                  !node.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let sourceFile = node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let sourceID = node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !sourceFile.isEmpty, !sourceID.isEmpty else { return false }
            return !remainingKeys.contains("\(sourceFile)#\(sourceID)")
        }
        guard !removedRoots.isEmpty else { return (0, nil) }
        do {
            let count = try TeachingCourseWorkflowService.markLessonPackagesIncomplete(
                student: student,
                removedH3Roots: removedRoots
            )
            return (count, nil)
        } catch {
            TeachingDebugLogStore.append(
                "2-33 包删除已完成，但完成清单回退失败：\(error.localizedDescription)",
                category: "NodeMarkdown.2-33"
            )
            return (0, error.localizedDescription)
        }
    }

    private func cutNodePackageAtRow(_ rowIndex: Int) {
        commitPendingDraftBeforeSyncIfNeeded()
        guard let packageRange = packageRangeForNodePackage(at: rowIndex) else { return }
        if isClassSessionEditor, document.nodes[packageRange].contains(where: { $0.level == 3 }) {
            statusMessage = "上课时不能剪切包含 H3 的节点包。"
            return
        }
        if isLessonPlanEditor,
           let existing = NodeMarkdownPackageCutClipboard.shared.payload,
           existing.sourceEditorID != editorInstanceID {
            statusMessage = "另一个教案还有未粘贴的剪切包，请先处理。"
            return
        }
        let previousDocument = document
        pendingCutPackageNodes = Array(document.nodes[packageRange])
        pendingCutPackageOriginalIndex = packageRange.lowerBound
        document.nodes.removeSubrange(packageRange)
        if document.nodes.isEmpty {
            document.nodes = [NodeMarkdownNode(level: 1, text: "")]
        }
        _ = document.ensureTrailingBlankLine(defaultLevel: min(12, max(1, document.nodes.last?.level ?? 1)))
        documentIndex.rebuild(from: document.nodes)

        if isLessonPlanEditor {
            do {
                try NodeMarkdownIdentityPolicy.validateForPersistence(document)
                guard diskLoadSucceeded, !isLoading else {
                    presentPendingCutGuard(message: "文档尚未成功读取，禁止覆盖原文件。")
                    return
                }
                try NodeMarkdownFileManager.write(document: document, meta: fileMeta, to: fileURL)
                fileMeta.diskDigest = TeachingCloudFileAccess.digest(Data(NodeMarkdownFileManager.serialize(document: document, meta: fileMeta).utf8))
                fileMeta.diskPath = fileURL.standardizedFileURL.path
                NodeMarkdownPackageCutClipboard.shared.store(
                    .init(
                        sourceFileURL: fileURL.standardizedFileURL,
                        sourceEditorID: editorInstanceID,
                        sourceOriginalIndex: packageRange.lowerBound,
                        nodes: pendingCutPackageNodes
                    )
                )
                NodeMarkdownDiagnostic33.record(
                    "教案剪切 source=\(fileURL.path) range=\(packageRange) nodes=\(pendingCutPackageNodes.count) h3=\(pendingCutPackageNodes.filter { $0.level == 3 }.map { $0.id.uuidString })"
                )
            } catch {
                imageReferenceIndex = nil
                document = previousDocument
                documentIndex.rebuild(from: document.nodes)
                pendingCutPackageNodes = []
                pendingCutPackageOriginalIndex = nil
                statusMessage = "剪切失败，源教案未改动：\(error.localizedDescription)"
                return
            }
        }

        refreshTextKitDraftFromDocument(forceExternalSync: true)
        if isClassSessionEditor {
            _ = packageChangeTracker.recordRemovedNodePackage(
                removedNodes: pendingCutPackageNodes,
                previousDocument: previousDocument,
                currentDocument: document
            )
        }
        markDocumentDirty()
        if isLessonPlanEditor {
            persistedDocumentRevision = documentRevision
            saveState = .clean
        }
        scheduleSnapshotRebuild()
        rebuildSearchResults()
        refreshLocalPackageListsAndLight()
        statusMessage = "已剪切节点包"
    }

    private func pasteNodePackageAfterRow(_ rowIndex: Int) {
        let sharedPayload = isLessonPlanEditor ? NodeMarkdownPackageCutClipboard.shared.payload : nil
        let nodesToPaste = sharedPayload?.nodes ?? pendingCutPackageNodes
        guard !nodesToPaste.isEmpty else {
            statusMessage = "没有可粘贴的节点包"
            return
        }
        commitPendingDraftBeforeSyncIfNeeded()
        guard document.nodes.indices.contains(rowIndex) else { return }
        let insertIndex: Int
        if isClassSessionEditor {
            insertIndex = rowIndex + 1
        } else {
            guard let packageRange = packageRangeForNodePackage(at: rowIndex) else { return }
            insertIndex = packageRange.upperBound
        }
        if let collision = NodeMarkdownIdentityPolicy.firstCollision(
            inserting: nodesToPaste,
            into: document
        ) {
            statusMessage = "粘贴已停止：目标文档已存在UUID \(collision.uuidString)"
            return
        }
        let previousDocument = document
        document.nodes.insert(contentsOf: nodesToPaste, at: insertIndex)
        _ = document.ensureTrailingBlankLine(defaultLevel: min(12, max(1, document.nodes.last?.level ?? 1)))
        documentIndex.rebuild(from: document.nodes)

        var relinkedNotebookCount = 0
        if let sharedPayload {
            do {
                try NodeMarkdownIdentityPolicy.validateForPersistence(document)
                guard diskLoadSucceeded, !isLoading else {
                    presentPendingCutGuard(message: "文档尚未成功读取，禁止覆盖原文件。")
                    return
                }
                try NodeMarkdownFileManager.write(document: document, meta: fileMeta, to: fileURL)
                fileMeta.diskDigest = TeachingCloudFileAccess.digest(Data(NodeMarkdownFileManager.serialize(document: document, meta: fileMeta).utf8))
                fileMeta.diskPath = fileURL.standardizedFileURL.path
                if sharedPayload.sourceFileURL.standardizedFileURL.path != fileURL.standardizedFileURL.path {
                    let movedH3IDs = Set(nodesToPaste.lazy.filter { $0.level == 3 }.map(\.id))
                    relinkedNotebookCount = try TeachingCourseWorkflowService.relinkNotebookPackagesAfterLessonMove(
                        h3RootIDs: movedH3IDs,
                        destinationLessonFileURL: fileURL
                    )
                }
            } catch {
                imageReferenceIndex = nil
                document = previousDocument
                documentIndex.rebuild(from: document.nodes)
                try? NodeMarkdownFileManager.write(document: previousDocument, meta: fileMeta, to: fileURL)
                statusMessage = "粘贴失败，目标教案已回退：\(error.localizedDescription)"
                return
            }

            NodeMarkdownPackageCutClipboard.shared.clear()
            NotificationCenter.default.post(
                name: .nodeMarkdownCutPackageConsumed,
                object: nil,
                userInfo: ["sourceEditorID": sharedPayload.sourceEditorID]
            )
            NodeMarkdownDiagnostic33.record(
                "教案粘贴 source=\(sharedPayload.sourceFileURL.path) target=\(fileURL.path) nodes=\(nodesToPaste.count) relinkedNotebooks=\(relinkedNotebookCount)"
            )
        }
        pendingCutPackageNodes = []
        pendingCutPackageOriginalIndex = nil
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        if isClassSessionEditor {
            _ = packageChangeTracker.recordParseMutation(
                previousDocument: previousDocument,
                currentDocument: document,
                activeRowIndex: activeEditorRowIndex
            )
        }
        markDocumentDirty()
        if sharedPayload != nil {
            persistedDocumentRevision = documentRevision
            saveState = .clean
        }
        scheduleSnapshotRebuild()
        rebuildSearchResults()
        refreshLocalPackageListsAndLight()
        statusMessage = relinkedNotebookCount > 0
            ? "已粘贴节点包，并重连\(relinkedNotebookCount)个随堂H3包"
            : "已粘贴节点包"
    }

    /// 移动目录项和它的全部下级节点。
    private func moveNodePackageFromTOC(sourceID: UUID, targetID: UUID, before: Bool) -> Bool {
        guard sourceID != targetID else { return false }
        commitPendingDraftBeforeSyncIfNeeded()
        guard let sourceRow = documentIndex.row(for: sourceID),
              let targetRow = documentIndex.row(for: targetID),
              document.nodes.indices.contains(sourceRow),
              document.nodes.indices.contains(targetRow),
              document.nodes[sourceRow].level <= 3,
              document.nodes[targetRow].level <= 3,
              let sourceRange = packageRangeForNodePackage(at: sourceRow),
              !sourceRange.contains(targetRow) else {
            statusMessage = "不能把节点包移动到自身内部。"
            return false
        }

        let previousDocument = document
        let movingNodes = Array(document.nodes[sourceRange])
        let targetLevel = document.nodes[targetRow].level
        document.nodes.removeSubrange(sourceRange)

        let reducedIndex = NodeMarkdownDocumentIndex(nodes: document.nodes)
        guard let reducedTargetRow = reducedIndex.row(for: targetID) else {
            imageReferenceIndex = nil
            document = previousDocument
            documentIndex.rebuild(from: document.nodes)
            statusMessage = "移动失败：找不到目标节点。"
            return false
        }
        let insertIndex: Int
        if targetLevel < 3 && movingNodes[0].level > targetLevel {
            // H1/H2 是章节标题而非叶子包：放到标题紧后面，作为其直接子内容，
            // 而不是插到整个章节的末尾。
            insertIndex = reducedTargetRow + 1
        } else {
            guard let reducedTargetRange = reducedIndex.subtreeRange(startingAt: reducedTargetRow) else {
                imageReferenceIndex = nil
                document = previousDocument
                documentIndex.rebuild(from: document.nodes)
                statusMessage = "移动失败：找不到目标节点。"
                return false
            }
            insertIndex = before ? reducedTargetRange.lowerBound : reducedTargetRange.upperBound
        }
        document.nodes.insert(contentsOf: movingNodes, at: insertIndex)
        guard document != previousDocument else { return false }

        documentIndex.rebuild(from: document.nodes)
        if isClassSessionEditor {
            _ = packageChangeTracker.recordParseMutation(
                previousDocument: previousDocument,
                currentDocument: document,
                activeRowIndex: nil
            )
        }
        activeEditorRowIndex = nil
        textKit2FocusLocation = nil
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        pendingRebuildTask?.cancel()
        pendingRebuildTask = nil
        rowsSnapshot = NodeMarkdownHTMLBuilder.buildRows(
            document: document,
            style: settingsCenter.documentStyle
        )
        markDocumentDirty()
        rebuildSearchResults()
        refreshLocalPackageListsAndLight()
        statusMessage = "已移动节点包"
        NodeMarkdownDiagnostic33.record(
            "目录拖动 file=\(fileURL.path) source=\(sourceID.uuidString) target=\(targetID.uuidString) movedNodes=\(movingNodes.count)"
        )
        return true
    }

    private func packageRangeForNodePackage(at rowIndex: Int) -> Range<Int>? {
        guard document.nodes.indices.contains(rowIndex),
              documentIndex.nodeCount == document.nodes.count else { return nil }
        return documentIndex.subtreeRange(startingAt: rowIndex)
    }

    private func isProtectedH3PackageRoot(at rowIndex: Int) -> Bool {
        guard document.nodes.indices.contains(rowIndex) else { return false }
        let node = document.nodes[rowIndex]
        return node.level == 3
            && !node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func deleteProtectedH3PackageAtRow(_ rowIndex: Int) {
        commitPendingDraftBeforeSyncIfNeeded()
        guard document.nodes.indices.contains(rowIndex) else { return }
        let node = document.nodes[rowIndex]
        guard node.level == 3 else {
            statusMessage = "母本删除仅支持H3节点"
            return
        }
        var sourceFile = node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLessonPlanEditor, let workspace = try? ArchiveStorage.ensureWorkspace() {
            let root = workspace.appendingPathComponent(ArchiveStorage.systemFolderName)
                .appendingPathComponent(ArchiveStorage.teachingPlanFolderName).standardizedFileURL.path + "/"
            if fileURL.standardizedFileURL.path.hasPrefix(root) {
                sourceFile = String(fileURL.standardizedFileURL.path.dropFirst(root.count))
            }
        }
        if sourceFile.isEmpty {
            let previousDocument = document
            let localRemoved = document.removeH3Package(startingAt: rowIndex)
            guard localRemoved > 0 else {
                statusMessage = "删除失败"
                return
            }
            documentIndex.rebuild(from: document.nodes)
            clearEditorFocusAfterPackageDeletion()
            cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: document)
            _ = packageChangeTracker.recordNewPackageDeletion(h3NodeID: node.id.uuidString)
            refreshTextKitDraftFromDocument(forceExternalSync: true)
            markDocumentDirty()
            scheduleSnapshotRebuild()
            rebuildSearchResults()
            refreshLocalPackageListsAndLight()
            statusMessage = pendingClassUpdateCount == 0 ? "" : "已删除新包"
            return
        }
        statusMessage = "该H3包已绑定母本，不允许直接删除"
        let sourceID = isLessonPlanEditor ? node.id.uuidString : node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceID.isEmpty else { return }

        #if os(macOS)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "母本删除"
        alert.informativeText = "将扫描全部随堂笔记（含备份），删除所有引用此母本的H3包，再删除母本对应H3包。"
        alert.addButton(withTitle: "确认删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        #endif

        guard !isNotebookWriteOperationInProgress else { return }
        beginExclusiveNotebookOperation()
        deletionProgress = (0, 0)
        Task {
            defer {
                deletionProgress = nil
                endExclusiveNotebookOperation()
            }
            do {
                let summary = try await TeachingCourseWorkflowService.deleteH3PackageEverywhere(
                    sourceFile: sourceFile,
                    sourceID: sourceID,
                    excludingNotebookURL: fileURL,
                    progress: { done, total in
                        Task { @MainActor in deletionProgress = (done, total) }
                    }
                )
                removeLocalH3PackageAfterMasterDeletion(rowIndex: rowIndex, summary: summary)
            } catch {
                statusMessage = "母本删除未完成（部分随堂笔记可能已清理，可重试）：\(error.localizedDescription)"
            }
        }
    }

    private func removeLocalH3PackageAfterMasterDeletion(
        rowIndex: Int,
        summary: TeachingH3PackageDeletionSummary
    ) {
        guard document.nodes.indices.contains(rowIndex) else {
            statusMessage = "母本已删除，但当前文档索引已变化"
            return
        }
        let previousDocument = document
        let localRemoved = document.removeH3Package(startingAt: rowIndex)
        guard localRemoved > 0 else {
            statusMessage = "母本已删除，但当前文档删除失败"
            return
        }
        documentIndex.rebuild(from: document.nodes)
        clearEditorFocusAfterPackageDeletion()
        cleanupUnusedImageAssets(previousDocument: previousDocument, currentDocument: document)
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        markDocumentDirty()
        scheduleSnapshotRebuild()
        rebuildSearchResults()
        refreshLocalPackageListsAndLight()
        statusMessage = "已删除母本、\(summary.updatedNotebookCount)份随堂笔记及当前文档的对应H3包"
    }

    private func clearEditorFocusAfterPackageDeletion() {
        activeEditorRowIndex = nil
        textKit2FocusLocation = nil
        #if os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #endif
    }

    private func deleteH3PackageInSourceFile(sourceID: String, sourceURL: URL) -> Bool {
        guard let loaded = try? NodeMarkdownFileManager.read(fileURL: sourceURL) else { return false }
        var sourceDocument = loaded.0
        let sourceMeta = loaded.1

        let targetIndex = sourceDocument.nodes.firstIndex {
            $0.level == 3 && $0.id.uuidString.caseInsensitiveCompare(sourceID) == .orderedSame
        }
        guard let targetIndex else { return false }
        guard sourceDocument.removeH3Package(startingAt: targetIndex) > 0 else { return false }

        do {
            try NodeMarkdownFileManager.write(document: sourceDocument, meta: sourceMeta, to: sourceURL)
            return true
        } catch {
            return false
        }
    }

    private func resolveSourceFileURL(_ rawSourceFile: String) -> URL? {
        let trimmed = rawSourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let asPath = NSString(string: trimmed)
        if asPath.isAbsolutePath {
            return URL(fileURLWithPath: trimmed)
        }
        if trimmed.hasPrefix("档案/") {
            let suffix = String(trimmed.dropFirst("档案/".count))
            if !suffix.isEmpty,
               let archiveRoot = try? ArchiveStorage.ensureArchiveRoot() {
                return archiveRoot.appendingPathComponent(suffix, isDirectory: false)
            }
        }
        if let workspace = try? ArchiveStorage.ensureWorkspace() {
            let lessonPlanURL = workspace
                .appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
                .appendingPathComponent(ArchiveStorage.teachingPlanFolderName, isDirectory: true)
                .appendingPathComponent(trimmed, isDirectory: false)
            if FileManager.default.fileExists(atPath: lessonPlanURL.path) {
                return lessonPlanURL
            }
        }
        return fileURL.deletingLastPathComponent().appendingPathComponent(trimmed, isDirectory: false)
    }

    private func imageInsertScope(for h3Node: NodeMarkdownNode) -> NodeMarkdownImageScope {
        let sourceFile = h3Node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sourceFile.isEmpty {
            return NodeMarkdownImageResourceManager.formalScope(
                sourceFile: sourceFile,
                notebookFileURL: fileURL
            )
        }
        if let lessonChapterScope = NodeMarkdownImageResourceManager.formalScopeForCurrentLessonChapter(fileURL: fileURL) {
            return lessonChapterScope
        }
        let packageID = h3Node.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? h3Node.id.uuidString
            : h3Node.sourceID
        return NodeMarkdownImageResourceManager.temporaryScope(
            packageID: packageID,
            notebookFileURL: fileURL
        )
    }

    private func isTemporaryImageScope(_ scope: NodeMarkdownImageScope) -> Bool {
        if case .h3Temporary = scope { return true }
        return false
    }

    /// 图片文件由父页面按H3作用域落盘，但正文插入必须回到发起请求的TextKit管线执行。
    /// 这样图片粘贴仍是一次本行编辑，不需要父页面强制替换整篇文档。
    private func prepareImageTextAtRow(_ rowIndex: Int) -> String? {
        // 图片写入必须建立在编辑器刚刚提交的完整Node草稿上。
        // 这保证Tab/Shift+Tab更新过的level、UUID及来源字段不会被父文档旧值覆盖。
        commitPendingDraftBeforeSyncIfNeeded()
        guard document.nodes.indices.contains(rowIndex) else { return nil }
        guard let h3Index = documentIndex.owningH3Row(for: rowIndex), document.nodes.indices.contains(h3Index) else {
            statusMessage = "未定位到所属H3包"
            return nil
        }
        let h3Node = document.nodes[h3Index]
        guard h3Node.level == 3 else {
            statusMessage = "未定位到所属H3包"
            return nil
        }
        #if os(macOS)
        let selectedURL: URL
        if let pastedImageURL = NodeMarkdownImageAssetService.pastedImageURL() {
            selectedURL = pastedImageURL
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.image]
            guard panel.runModal() == .OK, let panelURL = panel.url else { return nil }
            selectedURL = panelURL
        }
        let shouldRemovePastedTemporaryImage = NodeMarkdownImageAssetService.isTemporaryPastedImageURL(selectedURL)
        defer {
            if shouldRemovePastedTemporaryImage {
                try? FileManager.default.removeItem(at: selectedURL)
            }
        }

        let imageScope = imageInsertScope(for: h3Node)
        guard let imageInsert = NodeMarkdownImageAssetService.insertImage(
            selectedURL: selectedURL,
            scope: imageScope
        ) else {
            statusMessage = "插入图片失败"
            return nil
        }

        let updatedText = appendingImageSnippet(
            imageInsert.htmlSnippet,
            to: document.nodes[rowIndex].text
        )
        statusMessage = isTemporaryImageScope(imageScope) ? "已插入图片到暂存区" : "已插入图片"
        return updatedText
        #else
        return nil
        #endif
    }

    private func openDrawingBoardAtRow(_ rowIndex: Int) {
        #if os(macOS)
        guard phase150FeatureEnabled, drawingBoardWindow == nil,
              document.nodes.indices.contains(rowIndex) else { return }
        guard !isRowInNewPackage(rowIndex) else {
            statusMessage = "新包不允许画图"
            return
        }
        let nodeID = document.nodes[rowIndex].id
        let board = NodeMarkdownDrawingBoardWindow { drawingURL in
            if let drawingURL {
                insertDrawingAsset(drawingURL: drawingURL, targetNodeID: nodeID)
            }
            drawingBoardWindow = nil
        }
        drawingBoardWindow = board
        board.present()
        #else
        statusMessage = "iOS 暂不支持画图板"
        #endif
    }

    private func insertDrawingAsset(drawingURL: URL, targetNodeID: UUID) {
        #if os(macOS)
        defer { try? FileManager.default.removeItem(at: drawingURL) }
        commitPendingDraftBeforeSyncIfNeeded()
        guard let rowIndex = document.nodes.firstIndex(where: { $0.id == targetNodeID }) else {
            statusMessage = "未定位到画图插入行"
            return
        }
        guard let h3Index = documentIndex.owningH3Row(for: rowIndex), document.nodes.indices.contains(h3Index) else {
            statusMessage = "未定位到所属H3包"
            return
        }
        let sourceFile = document.nodes[h3Index].sourceFile.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceFile.isEmpty else {
            statusMessage = "该包未绑定母本，不能插入画图"
            return
        }
        guard let imageInsert = NodeMarkdownImageAssetService.insertTransparentPNGImage(
            selectedURL: drawingURL,
            sourceFile: sourceFile,
            notebookFileURL: fileURL
        ) else {
            statusMessage = "插入画图失败"
            return
        }
        let updatedText = appendingImageSnippet(
            imageInsert.htmlSnippet,
            to: document.nodes[rowIndex].text
        )
        // 画图与图片粘贴一样是本行编辑：交给 ProseMirror 就地替换该 Node，
        // 由它发布快照回写父页面 document，避免整篇重载把视野甩回文首。
        let nodeID = document.nodes[rowIndex].id
        inPlaceEditRequest = NodeMarkdownInPlaceEditRequest(
            command: .replaceNodeText(nodeID: nodeID, content: updatedText)
        )
        statusMessage = "已插入画图"
        #else
        statusMessage = "iOS 暂不支持画图板"
        #endif
    }

    /// “洗教案”留下的图片占位只在行首有结构含义。真正插入图片或画图时，
    /// 用真实Markdown链接替换这个占位，不能把花朵标签继续写进正文。
    private func appendingImageSnippet(_ snippet: String, to source: String) -> String {
        let placeholder = "🌼{图片}🌼"
        let leadingWhitespaceCount = source.prefix { $0.isWhitespace }.count
        let contentStart = source.index(source.startIndex, offsetBy: leadingWhitespaceCount)
        var base = source
        if source[contentStart...].hasPrefix(placeholder) {
            let markerEnd = source.index(contentStart, offsetBy: placeholder.count)
            base = String(source[markerEnd...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !base.isEmpty else { return snippet }
        return "\(base) \(snippet)"
    }

    private func structuralEditChangesImageReferences(from previous: NodeMarkdownDocument, to current: NodeMarkdownDocument) -> Bool {
        var previousText = Dictionary(previous.nodes.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var oldPaths = Set<String>()
        var newPaths = Set<String>()
        for node in current.nodes {
            let old = previousText.removeValue(forKey: node.id)
            guard old != node.text else { continue }
            if let old {
                oldPaths.formUnion(NodeMarkdownImageResourceManager.imagePaths(in: old, notebookFileURL: fileURL))
            }
            newPaths.formUnion(NodeMarkdownImageResourceManager.imagePaths(in: node.text, notebookFileURL: fileURL))
        }
        for text in previousText.values {
            oldPaths.formUnion(NodeMarkdownImageResourceManager.imagePaths(in: text, notebookFileURL: fileURL))
        }
        return oldPaths != newPaths
    }

    private func structuralEditChangesImageReferences(
        from previous: NodeMarkdownDocument, to current: NodeMarkdownDocument, affectedIDs: Set<UUID>,
        previousIndex: NodeMarkdownDocumentIndex, currentIndex: NodeMarkdownDocumentIndex
    ) -> Bool {
        var oldPaths = Set<String>()
        var newPaths = Set<String>()
        for id in affectedIDs {
            let old = previousIndex.row(for: id).map { previous.nodes[$0].text }
            let new = currentIndex.row(for: id).map { current.nodes[$0].text }
            guard old != new else { continue }
            if let old {
                oldPaths.formUnion(NodeMarkdownImageResourceManager.imagePaths(in: old, notebookFileURL: fileURL))
            }
            if let new {
                newPaths.formUnion(NodeMarkdownImageResourceManager.imagePaths(in: new, notebookFileURL: fileURL))
            }
        }
        return oldPaths != newPaths
    }

    private func cleanupUnusedImageAssets(previousDocument: NodeMarkdownDocument, currentDocument: NodeMarkdownDocument) {
        imageReferenceIndex = nil
        _ = NodeMarkdownImageResourceManager.restoreReferencedStashedImages(
            currentDocument: currentDocument,
            notebookFileURL: fileURL
        )
        _ = NodeMarkdownImageResourceManager.deleteRemovedManagedImages(
            previousDocument: previousDocument,
            currentDocument: currentDocument,
            notebookFileURL: fileURL
        )
    }

    private func restoreImageUndoStashForOpeningIfNeeded(document: NodeMarkdownDocument) {
        guard !didRestoreImageUndoStashForSession else { return }
        didRestoreImageUndoStashForSession = true
        _ = NodeMarkdownImageResourceManager.restoreReferencedStashedImages(
            currentDocument: document,
            notebookFileURL: fileURL
        )
    }

    private func finalizeImageUndoStashAfterSuccessfulClose() {
        NodeMarkdownImageResourceManager.finalizeUndoImageStash(
            currentDocument: document,
            notebookFileURL: fileURL
        )
    }

    private func isRowInNewPackage(_ rowIndex: Int) -> Bool {
        guard let h3Index = documentIndex.owningH3Row(for: rowIndex), document.nodes.indices.contains(h3Index) else {
            return false
        }
        let h3Node = document.nodes[h3Index]
        guard h3Node.level == 3 else { return false }
        return h3Node.sourceFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func canPersistCurrentDocument() -> Bool {
        guard diskLoadSucceeded, !isLoading else {
            TeachingDebugLogStore.append("blocked file=\(fileURL.lastPathComponent) loaded=\(diskLoadSucceeded) loading=\(isLoading) nodes=\(document.nodes.count)", category: "NodeMarkdown.UnloadedWriteBlocked", force: true)
            presentPendingCutGuard(message: "随堂笔记尚未成功读取，禁止保存或同步，原文件未覆盖。请等待iCloud文件就绪后重新打开。")
            return false
        }
        TeachingDebugLogStore.append("file=\(fileURL.lastPathComponent) nodes=\(document.nodes.count) loading=\(isLoading) generation=\(diskLoadGeneration) revision=\(documentRevision)/\(persistedDocumentRevision) saving=\(isSaveTaskRunning)", category: "NodeMarkdown.PersistGate", force: true)
        guard pendingCutPackageNodes.isEmpty else {
            presentPendingCutGuard(message: "存在未粘贴的剪切包，不能保存。请先粘贴或回退剪切。")
            return false
        }
        do {
            try NodeMarkdownIdentityPolicy.validateForPersistence(document)
        } catch {
            presentPendingCutGuard(message: error.localizedDescription)
            return false
        }
        return true
    }

    private func presentPendingCutGuard(message: String) {
        pendingCutGuardMessage = message
        showPendingCutGuardAlert = true
        statusMessage = message
    }

    private func rollbackPendingCutPackageToOriginalLocation() {
        guard !pendingCutPackageNodes.isEmpty else { return }
        if let collision = NodeMarkdownIdentityPolicy.firstCollision(
            inserting: pendingCutPackageNodes,
            into: document
        ) {
            statusMessage = "剪切回退已停止：文档已存在UUID \(collision.uuidString)"
            return
        }
        let insertIndex = max(0, min(pendingCutPackageOriginalIndex ?? document.nodes.count, document.nodes.count))
        let previousDocument = document
        document.nodes.insert(contentsOf: pendingCutPackageNodes, at: insertIndex)
        pendingCutPackageNodes = []
        pendingCutPackageOriginalIndex = nil
        if NodeMarkdownPackageCutClipboard.shared.payload?.sourceEditorID == editorInstanceID {
            NodeMarkdownPackageCutClipboard.shared.clear()
        }
        _ = document.ensureTrailingBlankLine(defaultLevel: min(12, max(1, document.nodes.last?.level ?? 1)))
        documentIndex.rebuild(from: document.nodes)
        var lessonRollbackPersisted = !isLessonPlanEditor
        if isLessonPlanEditor {
            do {
                try NodeMarkdownIdentityPolicy.validateForPersistence(document)
                guard diskLoadSucceeded, !isLoading else {
                    presentPendingCutGuard(message: "文档尚未成功读取，禁止覆盖原文件。")
                    return
                }
                try NodeMarkdownFileManager.write(document: document, meta: fileMeta, to: fileURL)
                fileMeta.diskDigest = TeachingCloudFileAccess.digest(Data(NodeMarkdownFileManager.serialize(document: document, meta: fileMeta).utf8))
                fileMeta.diskPath = fileURL.standardizedFileURL.path
                lessonRollbackPersisted = true
            } catch {
                statusMessage = "剪切包已回到界面，但教案落盘失败：\(error.localizedDescription)"
            }
        }
        refreshTextKitDraftFromDocument(forceExternalSync: true)
        if isClassSessionEditor {
            _ = packageChangeTracker.recordParseMutation(
                previousDocument: previousDocument,
                currentDocument: document,
                activeRowIndex: activeEditorRowIndex
            )
            refreshLocalPackageListsAndLight()
        }
        markDocumentDirty()
        if isLessonPlanEditor, lessonRollbackPersisted {
            persistedDocumentRevision = documentRevision
            saveState = .clean
        }
        scheduleSnapshotRebuild()
        rebuildSearchResults()
        if lessonRollbackPersisted {
            statusMessage = "已回退剪切包"
        }
    }

    @MainActor
    private func beginExport(format: NodeMarkdownExportFormat) {
        commitPendingDraftBeforeSyncIfNeeded()
        pendingExportFormat = format
        exportToFiles(format: format)
    }

    @MainActor
    private func exportToWeChat(format: NodeMarkdownExportFormat) {
        do {
            try TeachingDocumentExportService.exportToWeChat(
                sourceFileURL: fileURL,
                descriptor: format.exportDescriptor
            ) {
                try renderExportData(format: format)
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func exportToFiles(format: NodeMarkdownExportFormat) {
        do {
            if format.isSplitFileExport {
                let count = try TeachingDocumentExportService.saveFilesToDirectory(
                    sourceFileURL: fileURL
                ) {
                    try renderSplitPDFExportFiles(monochrome: format == .monochromeSplitPDF)
                }
                if count > 0 {
                    statusMessage = "已导出\(count)个PDF文件"
                }
                return
            }
            try TeachingDocumentExportService.saveToFile(
                sourceFileURL: fileURL,
                descriptor: format.exportDescriptor
            ) {
                try renderExportData(format: format)
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func renderExportData(format: NodeMarkdownExportFormat) throws -> Data {
        switch format {
        case .markdown:
            let meta = normalizedFileMetaForExport()
            return Data(NodeMarkdownFileManager.serialize(document: document, meta: meta).utf8)
        case .html:
            return try NodeMarkdownHTMLExporter.renderData(
                sourceFileURL: fileURL,
                document: document,
                style: settingsCenter.documentStyle
            )
        case .word:
            return try WordExportRenderer.renderNodeMarkdown(
                document: document,
                style: settingsCenter.documentStyle
            )
        case .pdf, .h1PDF, .monochromePDF, .monochromeH1PDF:
            #if os(macOS)
            return try awaitPDFData(
                monochrome: format == .monochromePDF || format == .monochromeH1PDF,
                paginationMode: format == .h1PDF || format == .monochromeH1PDF
                    ? .h1StartsNewPage
                    : .natural
            )
            #else
            return Data()
            #endif
        case .splitPDF, .monochromeSplitPDF:
            throw NSError(
                domain: "NodeMarkdownExport",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "分文件PDF必须通过批量导出入口生成。"]
            )
        }
    }

    @MainActor
    private func exportScaledPDF(multiplier: Double) {
        do {
            let scale = min(2.0, max(0.1, NodeMarkdownScaledPDFExporter.defaultScale * multiplier))
            let descriptor = TeachingDocumentExportDescriptor(
                displayName: "PDF（可调字体大小）",
                fileExtension: "pdf",
                contentType: .pdf
            )
            try TeachingDocumentExportService.saveToFile(
                sourceFileURL: fileURL,
                descriptor: descriptor
            ) {
                #if os(macOS)
                return try NodeMarkdownScaledPDFExporter.renderData(
                    sourceFileURL: fileURL,
                    document: document,
                    style: settingsCenter.documentStyle,
                    scale: scale
                )
                #else
                throw CocoaError(.featureUnsupported)
                #endif
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func renderSplitPDFExportFiles(monochrome: Bool) throws -> [TeachingDocumentExportFile] {
        #if os(macOS)
        let sections = NodeMarkdownH1FileSectionBuilder.build(
            document: document,
            sourceBaseName: fileURL.deletingPathExtension().lastPathComponent
        )
        let style = monochrome
            ? settingsCenter.documentStyle.monochromeExportStyle
            : settingsCenter.documentStyle
        return try sections.map { section in
            let data = try NodeMarkdownPDFExporter.renderData(
                sourceFileURL: fileURL,
                document: section.document,
                style: style,
                paginationMode: .natural
            )
            return TeachingDocumentExportFile(
                fileName: (monochrome ? "黑白打印专用-" : "") + section.fileBaseName + ".pdf",
                data: data
            )
        }
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    private func normalizedFileMetaForExport() -> NodeMarkdownFileMeta {
        var meta = fileMeta
        if meta.title.isEmpty {
            meta.title = fileURL.deletingPathExtension().lastPathComponent
        }
        if meta.type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            meta.type.lowercased() == "nodesmarkdown" {
            meta.type = "nodemarkdown"
        }
        return meta
    }

    #if os(macOS)
    @MainActor
    private func awaitPDFData(
        monochrome: Bool = false,
        paginationMode: NodeMarkdownPDFPaginationMode = .natural
    ) throws -> Data {
        try NodeMarkdownPDFExporter.renderData(
            sourceFileURL: fileURL,
            document: document,
            style: monochrome
                ? settingsCenter.documentStyle.monochromeExportStyle
                : settingsCenter.documentStyle,
            paginationMode: paginationMode
        )
    }
    #endif
}

// MARK: - NodeMarkdown设置页 - v1 - 提供背景主题12层图标与共享快捷输入配置入口
struct NodeMarkdownClassUpdatePresentation: Identifiable {
    let id = UUID()
    let preview: TeachingCourseUpdatePreview
    let dirtyItems: [TeachingCoursePackageChangeTracker.PackageDisplayItem]
    let newItems: [TeachingCoursePackageChangeTracker.PackageDisplayItem]?
}

struct NodeMarkdownClassUpdatePanel: View {
    let presentation: NodeMarkdownClassUpdatePresentation
    let onApply: (Set<String>?, TeachingCourseUpdatePlacementTarget?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedNewPackageIDs: Set<String>
    @State private var selectedUpdateChapterPath: String
    @State private var selectedUpdateAnchorID = ""

    init(presentation: NodeMarkdownClassUpdatePresentation,
         onApply: @escaping (Set<String>?, TeachingCourseUpdatePlacementTarget?) -> Void) {
        self.presentation = presentation
        self.onApply = onApply
        _selectedNewPackageIDs = State(initialValue: Set((presentation.newItems ?? []).map(\.id)))
        _selectedUpdateChapterPath = State(initialValue: presentation.preview.chapterTargets.first?.relativePath ?? "")
    }

    private var classUpdatePreview: TeachingCourseUpdatePreview { presentation.preview }
    private var dirtyPackageItems: [TeachingCoursePackageChangeTracker.PackageDisplayItem] { presentation.dirtyItems }
    private var newPackageItems: [TeachingCoursePackageChangeTracker.PackageDisplayItem] { presentation.newItems ?? [] }
    private var hasNewPackages: Bool { classUpdatePreview.newPackageCount > 0 || !newPackageItems.isEmpty }
    private var selectedPackages: Set<String>? { presentation.newItems == nil ? nil : selectedNewPackageIDs }
    private var willWriteNewPackages: Bool { hasNewPackages && selectedPackages?.isEmpty != true }

    var body: some View {
        MarkdownPopupPanel(title: "更新") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        Label("脏包 \(max(classUpdatePreview.dirtyPackageCount, dirtyPackageItems.count))",
                              systemImage: "pencil")
                        Label("新包 \(max(classUpdatePreview.newPackageCount, newPackageItems.count))",
                              systemImage: "plus.circle")
                        if classUpdatePreview.conflictPackageCount > 0 {
                            Label("冲突 \(classUpdatePreview.conflictPackageCount)", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .markdownStyleSurface(radius: 14)
                    if hasNewPackages {
                        Group {
                            if classUpdatePreview.chapterTargets.isEmpty {
                                Text("没有可选章节。选中的新包将进入上课收集。")
                                    .foregroundStyle(.secondary)
                            } else {
                                newPackagePlacementControls
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .markdownStyleSurface(radius: 14)
                    }
                    if !newPackageItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("新包").font(.headline)
                                Text("已选 \(selectedNewPackageIDs.count) / \(newPackageItems.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("全选") { selectedNewPackageIDs = Set(newPackageItems.map(\.id)) }
                                    .markdownGlassButton()
                                Button("全不选") { selectedNewPackageIDs.removeAll() }
                                    .markdownGlassButton()
                            }
                            ForEach(newPackageItems) { item in
                                Toggle(item.title.isEmpty ? "空标题 H3" : item.title, isOn: Binding(
                                    get: { selectedNewPackageIDs.contains(item.id) },
                                    set: { checked in
                                        if checked { selectedNewPackageIDs.insert(item.id) }
                                        else { selectedNewPackageIDs.remove(item.id) }
                                    }
                                ))
                            }
                        }
                        .padding(12)
                        .markdownStyleSurface(radius: 14)
                    }
                    if !dirtyPackageItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("脏包").font(.headline)
                            ForEach(dirtyPackageItems) { item in
                                Text(item.title.isEmpty ? "空标题 H3" : item.title)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .markdownStyleSurface(radius: 14)
                    }
                }
                .padding(12)
            }
        } actions: {
            Button("取消") { dismiss() }
                .markdownGlassButton()
            Button("执行更新") {
                let placement = !willWriteNewPackages ? nil : selectedUpdateChapterTarget.map { target in
                    TeachingCourseUpdatePlacementTarget(
                        sourceFile: target.relativePath,
                        anchorSourceID: selectedUpdateAnchorID.isEmpty ? nil : selectedUpdateAnchorID
                    )
                }
                onApply(selectedPackages, placement)
            }
            .markdownGlassButton(prominent: true)
            .disabled(willWriteNewPackages && !classUpdatePreview.chapterTargets.isEmpty
                      && selectedUpdateChapterTarget == nil)
        }
    }

    private var selectedUpdateChapterTarget: TeachingCourseUpdateChapterTarget? {
        classUpdatePreview.chapterTargets.first(where: { $0.relativePath == selectedUpdateChapterPath })
    }

    private var newPackagePlacementControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("新包落位")
                .font(.subheadline.weight(.semibold))
            Picker("目标章", selection: Binding(
                get: { selectedUpdateChapterPath },
                set: { path in
                    selectedUpdateChapterPath = path
                    selectedUpdateAnchorID = ""
                }
            )) {
                ForEach(classUpdatePreview.chapterTargets) { target in
                    Text(target.displayName).tag(target.relativePath)
                }
            }
            .pickerStyle(.menu)

            Picker("插入位置", selection: $selectedUpdateAnchorID) {
                Text("章末").tag("")
                ForEach(selectedUpdateChapterTarget?.anchors ?? []) { anchor in
                    Text("跟在：\(anchor.displayName)").tag(anchor.sourceID)
                }
            }
            .pickerStyle(.menu)
        }
    }

}

private struct NodeMarkdownSettingsSheet: View {
    @Binding var documentStyle: NodeMarkdownDocumentStyle
    @Binding var quickInputSettings: MarkdownQuickInputSettings
    @State private var showQuickInputSheet = false
    @State private var selectedStyleRole = NodeMarkdownStyleRole.h1
    @State private var activeColorRole: NodeMarkdownStyleRole?
    @State private var activeFontRole: NodeMarkdownStyleRole?
    @State private var fontOptions: [MarkdownFontOption] = [
        MarkdownFontOption(postScriptName: appleSystemMonospacedFontName, displayName: "Apple 系统等宽", isChinese: false),
        MarkdownFontOption(postScriptName: "PingFangSC-Regular", displayName: "苹方-简 常规", isChinese: true)
    ]
    @AppStorage(TeachingAnnotationInk.colorKey) private var annotationColor = Data()
    @AppStorage(TeachingAnnotationInk.widthKey) private var annotationWidth = TeachingAnnotationInk.defaultWidth
    @Environment(\.dismiss) private var dismiss

    private let paletteItems = markdownPresetPalette()
    private let editableStyleRoles = NodeMarkdownStyleRole.orderedByLevel

    var body: some View {
        MarkdownPopupPanel(title: "文档设置") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("编辑器主题")
                        .font(.headline)
                    Toggle("背景跟随深浅色", isOn: Binding(
                        get: { documentStyle.useSystemBackground },
                        set: { documentStyle.useSystemBackground = $0 }
                    ))
                    ColorPicker("背景色", selection: Binding(
                        get: { documentStyle.editorBackgroundColor },
                        set: {
                            documentStyle.editorBackgroundColor = $0
                            documentStyle.useSystemBackground = false
                        }
                    ))
                    .disabled(documentStyle.useSystemBackground)
                    Button {
                        documentStyle.useSystemBackground = true
                    } label: {
                        Label("清除背景色", systemImage: "eraser")
                    }
                    .markdownGlassButton()
                    .help("恢复为跟随深浅色背景")
                    Picker("深浅模式", selection: Binding(
                        get: { documentStyle.preferredScheme },
                        set: { documentStyle.preferredScheme = $0 }
                    )) {
                        Text(documentStyle.useSystemBackground ? "跟随系统" : "按背景").tag(NodeMarkdownPreferredScheme.system)
                        Text("固定浅色").tag(NodeMarkdownPreferredScheme.light)
                        Text("固定深色").tag(NodeMarkdownPreferredScheme.dark)
                    }
                    .pickerStyle(.segmented)

                    Divider()

                    Text("批注笔迹").font(.headline)
                    ColorPicker("笔迹颜色", selection: Binding(
                        get: { TeachingAnnotationInk.color(from: annotationColor) },
                        set: { annotationColor = TeachingAnnotationInk.encode($0) }
                    ), supportsOpacity: false)
                    MarkdownStyleNumberField(title: "笔迹粗细", unit: "pt", value: $annotationWidth,
                                             range: TeachingAnnotationInk.widthRange,
                                             presets: [1, 2, 3, 4, 6, 8, 12, 16])
                        .frame(maxWidth: 160, alignment: .leading)

                    Divider()

                    Text("层级样式")
                        .font(.headline)

                    VStack(spacing: 6) {
                        ForEach(editableStyleRoles) { role in
                            Button {
                                selectedStyleRole = role
                            } label: {
                                HStack {
                                    Text(role.rawValue)
                                    Spacer()
                                    Text("\(Int(documentStyle.style(for: role).fontSize.rounded())) pt")
                                        .foregroundStyle(.secondary)
                                    Image(systemName: selectedStyleRole == role ? "chevron.down" : "chevron.right")
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selectedStyleRole == role ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        let editingRole = selectedStyleRole
                        let styleBinding = styleBinding(for: editingRole)

                        Button {
                            activeFontRole = editingRole
                        } label: {
                            HStack(spacing: 6) {
                                Text(selectedFontDisplayName(for: styleBinding.wrappedValue.fontName))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                            }
                            .frame(maxWidth: 320, alignment: .leading)
                        }
                        .markdownGlassButton()

                        HStack {
                            Text("字号")
                            Spacer()
                            Text("\(Int(styleBinding.wrappedValue.fontSize.rounded()))")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { styleBinding.wrappedValue.fontSize },
                                set: {
                                    var style = styleBinding.wrappedValue
                                    style.fontSize = max(1, min(100, $0))
                                    styleBinding.wrappedValue = style
                                }
                            ),
                            in: 1...100,
                            step: 1
                        )

                        HStack {
                            Text("段前间距")
                            Spacer()
                            Text("\(Int(styleBinding.wrappedValue.paragraphSpacingBefore.rounded()))")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { styleBinding.wrappedValue.paragraphSpacingBefore },
                                set: {
                                    var style = styleBinding.wrappedValue
                                    style.paragraphSpacingBefore = max(1, min(100, $0))
                                    styleBinding.wrappedValue = style
                                }
                            ),
                            in: 1...100,
                            step: 1
                        )

                        HStack {
                            Text("段后间距")
                            Spacer()
                            Text("\(Int(styleBinding.wrappedValue.paragraphSpacingAfter.rounded()))")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { styleBinding.wrappedValue.paragraphSpacingAfter },
                                set: {
                                    var style = styleBinding.wrappedValue
                                    style.paragraphSpacingAfter = max(1, min(100, $0))
                                    styleBinding.wrappedValue = style
                                }
                            ),
                            in: 1...100,
                            step: 1
                        )

                        HStack {
                            Text("同级行距")
                            Spacer()
                            Text("\(Int(styleBinding.wrappedValue.peerLineSpacing.rounded()))")
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { styleBinding.wrappedValue.peerLineSpacing },
                                set: {
                                    var style = styleBinding.wrappedValue
                                    style.peerLineSpacing = max(1, min(100, $0))
                                    styleBinding.wrappedValue = style
                                }
                            ),
                            in: 1...100,
                            step: 1
                        )

                        HStack(spacing: 8) {
                            ForEach(paletteItems) { palette in
                                let isSelected = isPaletteSelected(palette, style: styleBinding.wrappedValue)
                                Button {
                                    var style = styleBinding.wrappedValue
                                    style.color = palette.color
                                    if palette.semanticColor == .adaptiveBlackWhite {
                                        style.semanticColor = .adaptiveBlackWhite
                                    } else {
                                        style.semanticColor = nil
                                    }
                                    styleBinding.wrappedValue = style
                                } label: {
                                    Circle()
                                        .fill(palette.color)
                                        .frame(width: 18, height: 18)
                                        .overlay(
                                            Group {
                                                if isSelected {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 9, weight: .bold))
                                                        .foregroundStyle(.white)
                                                }
                                            }
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(palette.title)
                            }

                            Button {
                                activeColorRole = editingRole
                            } label: {
                                Image(systemName: "paintpalette")
                            }
                            .markdownGlassButton()
                            .help("自选颜色")
                        }

                        Toggle("加粗", isOn: Binding(
                            get: { styleBinding.wrappedValue.isBold },
                            set: {
                                var style = styleBinding.wrappedValue
                                style.isBold = $0
                                styleBinding.wrappedValue = style
                            }
                        ))

                        Toggle("下划线", isOn: Binding(
                            get: { styleBinding.wrappedValue.isUnderline },
                            set: {
                                var style = styleBinding.wrappedValue
                                style.isUnderline = $0
                                styleBinding.wrappedValue = style
                            }
                        ))

                        Toggle("背景条", isOn: Binding(
                            get: { styleBinding.wrappedValue.hasBackgroundBar },
                            set: {
                                var style = styleBinding.wrappedValue
                                style.hasBackgroundBar = $0
                                styleBinding.wrappedValue = style
                            }
                        ))
                    }
                    .id(selectedStyleRole)

                    Divider()

                    HStack {
                        Text("12层图标")
                            .font(.headline)
                        Spacer()
                        Button {
                            resetDefaultIcons()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .markdownGlassButton()
                        .help("重置图标")
                    }

                    ForEach(1...12, id: \.self) { level in
                        HStack(spacing: 12) {
                            Text(displayMarker(for: level))
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .frame(width: 22, alignment: .center)
                            Text("L\(level)")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .frame(width: 32, alignment: .leading)
                            TextField("行编号符号", text: Binding(
                                get: { symbol(for: level) },
                                set: { updateSymbol($0, for: level) }
                            ))
                            .textFieldStyle(.roundedBorder)
                        }
                    }

                    Divider()

                    HStack {
                        Text("共享快捷输入")
                            .font(.headline)
                        Spacer()
                        Button {
                            showQuickInputSheet = true
                        } label: {
                            Image(systemName: "bolt.circle")
                        }
                            .markdownGlassButton()
                        .help("编辑快捷输入")
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } actions: {
            Button("完成", systemImage: "checkmark") { dismiss() }
                .markdownGlassButton(prominent: true)
        }
        .sheet(isPresented: $showQuickInputSheet) {
            MarkdownQuickInputSettingsView(
                settings: $quickInputSettings,
                onFinish: { showQuickInputSheet = false }
            )
            .nodeMarkdownAdaptiveSheetSize(width: 560, height: 520)
        }
        .sheet(isPresented: Binding(
            get: { activeColorRole != nil },
            set: { if !$0 { activeColorRole = nil } }
        )) {
            if let role = activeColorRole {
                let style = styleBinding(for: role)
                MarkdownRoleCustomColorSheet(
                    roleTitle: role.rawValue,
                    selectedColor: Binding(
                        get: { style.wrappedValue.renderedColor },
                        set: { value in
                            var current = style.wrappedValue
                            current.color = value
                            current.semanticColor = nil
                            style.wrappedValue = current
                        }
                    )
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { activeFontRole != nil },
            set: { if !$0 { activeFontRole = nil } }
        )) {
            if let role = activeFontRole {
                let style = styleBinding(for: role)
                MarkdownFontSelectorView(
                    title: "\(role.rawValue) 字体",
                    fontOptions: nodeFontOptionsForSelector(currentFontName: style.wrappedValue.fontName),
                    selectedFontName: Binding(
                        get: { style.wrappedValue.fontName },
                        set: { newFont in
                            var current = style.wrappedValue
                            current.fontName = newFont
                            style.wrappedValue = current
                        }
                    )
                )
            }
        }
        .task {
            let resolved = markdownAvailableFontOptions()
            guard !resolved.isEmpty else { return }
            fontOptions = resolved
        }
    }

    private func symbol(for level: Int) -> String {
        let index = level - 1
        guard documentStyle.iconConfig.symbols.indices.contains(index) else { return "circle.fill" }
        return documentStyle.iconConfig.symbols[index]
    }

    private func updateSymbol(_ value: String, for level: Int) {
        let index = level - 1
        guard documentStyle.iconConfig.symbols.indices.contains(index) else { return }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        documentStyle.iconConfig.symbols[index] = trimmed.isEmpty ? "circle.fill" : trimmed
    }

    private func resetDefaultIcons() {
        documentStyle.iconConfig = NodeMarkdownLevelIconConfig()
    }

    private func displayMarker(for level: Int) -> String {
        let marker = symbol(for: level)
        return NodeMarkdownRenderStyleCache.markerDisplayText(from: marker)
    }

    private func isPaletteSelected(_ palette: MarkdownPaletteItem, style: NodeMarkdownRoleStyle) -> Bool {
        if palette.semanticColor == .adaptiveBlackWhite {
            return style.semanticColor == .adaptiveBlackWhite
        }
        if style.semanticColor != nil {
            return false
        }
        return NodeMarkdownHTMLBuilder.webHexColor(style.renderedColor) == NodeMarkdownHTMLBuilder.webHexColor(palette.color)
    }

    private func selectedFontDisplayName(for fontName: String) -> String {
        if let matched = fontOptions.first(where: { $0.postScriptName == fontName }) {
            return matched.displayName
        }
        return markdownLocalizedFontDisplayName(postScriptName: fontName)
    }

    private func nodeFontOptionsForSelector(currentFontName: String) -> [MarkdownFontOption] {
        var chineseOptions = fontOptions.filter(\.isChinese)
        let currentDisplay = selectedFontDisplayName(for: currentFontName)
        if !chineseOptions.contains(where: { $0.postScriptName == currentFontName }) {
            chineseOptions.insert(
                MarkdownFontOption(
                    postScriptName: currentFontName,
                    displayName: "\(currentDisplay)（当前）",
                    isChinese: markdownContainsChinese(currentDisplay)
                ),
                at: 0
            )
        }
        if chineseOptions.isEmpty {
            chineseOptions = fontOptions
        }
        return chineseOptions
    }

    private func styleBinding(for role: NodeMarkdownStyleRole) -> Binding<NodeMarkdownRoleStyle> {
        Binding(
            get: { documentStyle.style(for: role) },
            set: { newStyle in
                documentStyle.update(newStyle, for: role)
            }
        )
    }
}

private enum NodeMarkdownExportFormat: String {
    case pdf = "PDF"
    case h1PDF = "PDF分H1"
    case splitPDF = "PDF分文件"
    case monochromePDF = "黑白PDF"
    case monochromeH1PDF = "黑白PDF分H1"
    case monochromeSplitPDF = "PDF黑白分文件"
    case html = "HTML"
    case markdown = "MD"
    case word = "Word"

    var fileExtension: String {
        switch self {
        case .pdf, .h1PDF, .splitPDF, .monochromePDF, .monochromeH1PDF, .monochromeSplitPDF: return "pdf"
        case .html: return "html"
        case .markdown: return "md"
        case .word: return "doc"
        }
    }

    var contentType: UTType {
        switch self {
        case .pdf, .h1PDF, .splitPDF, .monochromePDF, .monochromeH1PDF, .monochromeSplitPDF: return .pdf
        case .html: return .html
        case .markdown: return .plainText
        case .word: return UTType(filenameExtension: "doc") ?? .data
        }
    }

    var isSplitFileExport: Bool {
        self == .splitPDF || self == .monochromeSplitPDF
    }

    var exportDescriptor: TeachingDocumentExportDescriptor {
        TeachingDocumentExportDescriptor(
            displayName: rawValue,
            fileExtension: fileExtension,
            contentType: contentType,
            suggestedFileNamePrefix: suggestedFileNamePrefix,
            suggestedFileNameSuffix: suggestedFileNameSuffix
        )
    }

    private var suggestedFileNameSuffix: String {
        switch self {
        case .pdf: return ""
        case .h1PDF: return "_分H1"
        case .splitPDF: return "_分文件"
        case .monochromePDF: return ""
        case .monochromeH1PDF: return "_分H1"
        case .monochromeSplitPDF: return "_分文件"
        case .html, .markdown: return ""
        case .word: return ""
        }
    }

    var suggestedFileNamePrefix: String {
        switch self {
        case .monochromePDF, .monochromeH1PDF, .monochromeSplitPDF:
            return "黑白打印专用-"
        default:
            return ""
        }
    }
}

private struct NodeMarkdownScaledPDFExportSheet: View {
    @Binding var multiplier: Double
    let onExport: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("PDF 字体/图片缩放")
                .font(.headline)
            Slider(value: $multiplier, in: 0.25...5.0, step: 0.05)
            Text("\(Int((multiplier * 100).rounded()))%")
                .font(.system(.title2, design: .monospaced))
                .monospacedDigit()
            HStack(spacing: 12) {
                Button("取消", role: .cancel) { dismiss() }
                Button("导出") {
                    onExport(multiplier)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 360)
    }
}

private struct NodeMarkdownHeading: Identifiable, Hashable {
    let nodeID: UUID
    let level: Int
    let title: String
    let rowIndex: Int
    var id: UUID { nodeID }
}

private enum NodeMarkdownTOCExpandMode: String, CaseIterable, Identifiable {
    case l1
    case l3

    var id: String { rawValue }

    var title: String {
        switch self {
        case .l1:
            return "L1"
        case .l3:
            return "L3"
        }
    }
}

private struct NodeMarkdownSearchResult: Identifiable, Hashable {
    let rowIndex: Int
    let level: Int
    let matchLocationInRow: Int
    let matchLength: Int
    let snippet: String
    var id: String { "\(rowIndex)-\(matchLocationInRow)-\(matchLength)" }
}

struct NodeMarkdownEditorSearch: Hashable {
    let text: String
    let scope: NodeMarkdownSearchScope

    init(text: String = "", scope: NodeMarkdownSearchScope = .all) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.scope = scope
    }
}

enum NodeMarkdownSearchScope: String, CaseIterable, Identifiable {
    case l1 = "L1"
    case l3 = "L3"
    case l6 = "L6"
    case all = "全部"

    var id: Self { self }

    func includes(_ level: Int) -> Bool {
        switch self {
        case .l1: return level == 1
        case .l3: return (1...3).contains(level)
        case .l6: return (1...6).contains(level)
        case .all: return true
        }
    }
}

private struct NodeMarkdownSearchScopePicker: View {
    @Binding var scope: NodeMarkdownSearchScope

    var body: some View {
        Picker("搜索范围", selection: $scope) {
            ForEach(NodeMarkdownSearchScope.allCases) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .pickerStyle(.segmented)
    }
}

private func nodeMarkdownBuildSearchResults(in nodes: [NodeMarkdownNode], query: String, scope: NodeMarkdownSearchScope) -> [NodeMarkdownSearchResult] {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { return [] }
    return nodes.enumerated().compactMap { index, node -> NodeMarkdownSearchResult? in
        guard scope.includes(node.level) else { return nil }
        let text = node.text
        guard !text.isEmpty else { return nil }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        let match = nsText.range(of: normalized, options: [.caseInsensitive], range: range)
        guard match.location != NSNotFound, match.length > 0 else { return nil }
        return NodeMarkdownSearchResult(
            rowIndex: index,
            level: node.level,
            matchLocationInRow: match.location,
            matchLength: match.length,
            snippet: text
        )
    }
}

private struct NodeMarkdownTOCPanelView: View {
    let headings: [NodeMarkdownHeading]
    let usesNotebookSearchScope: Bool
    @AppStorage("teachingNotebookTOCSearchScope") private var notebookTOCSearchScope = NodeMarkdownSearchScope.l3
    @Binding var expandMode: NodeMarkdownTOCExpandMode
    let allowsReordering: Bool
    let onMove: (UUID, UUID, Bool) -> Bool
    let onSelect: (NodeMarkdownHeading) -> Void
    @State private var searchText = ""
    @State private var expandedL1NodeIDs: Set<UUID> = []
    @State private var dropTargetNodeID: UUID?
    @State private var draggingNodeID: UUID?
    @State private var dragLocation: CGPoint?
    @State private var rowFrames: [UUID: CGRect] = [:]
    @State private var scrollViewportHeight: CGFloat = 0
    @State private var autoScrollTask: Task<Void, Never>?

    var body: some View {
        MarkdownPopupPanel(title: "目录") {
            outlineContent.padding(10)
        } actions: {
            Picker("展开层级", selection: $expandMode) {
                ForEach(NodeMarkdownTOCExpandMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 104)
        }
    }

    private var outlineContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("搜索", text: $searchText)
                    .textFieldStyle(.roundedBorder)
            }
            if usesNotebookSearchScope {
                NodeMarkdownSearchScopePicker(scope: $notebookTOCSearchScope)
            }
            if displayHeadings.isEmpty {
                Text(searchQuery.isEmpty ? "暂无目录" : "无匹配项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(displayHeadings) { heading in
                                headingRow(heading)
                                    .id(heading.nodeID)
                                    .background {
                                        GeometryReader { geometry in
                                            Color.clear.preference(
                                                key: NodeMarkdownTOCRowFramePreferenceKey.self,
                                                value: [heading.nodeID: geometry.frame(in: .named("NodeMarkdownTOCScroll"))]
                                            )
                                        }
                                    }
                            }
                        }
                    }
                    .coordinateSpace(name: "NodeMarkdownTOCScroll")
                    .background {
                        GeometryReader { geometry in
                            Color.clear
                                .onAppear { scrollViewportHeight = geometry.size.height }
                                .onChange(of: geometry.size.height) { _, height in
                                    scrollViewportHeight = height
                                }
                        }
                    }
                    .onPreferenceChange(NodeMarkdownTOCRowFramePreferenceKey.self) { frames in
                        rowFrames = frames
                        updateDropTarget()
                    }
                    .onChange(of: dragLocation) { _, _ in
                        updateDropTarget()
                        updateAutoScroll(using: proxy)
                    }
                    .onDisappear { clearDrag() }
                }
            }
        }
    }

    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayHeadings: [NodeMarkdownHeading] {
        if !searchQuery.isEmpty {
            let scope = usesNotebookSearchScope ? notebookTOCSearchScope : .all
            return headings.filter { scope.includes($0.level) && $0.title.localizedCaseInsensitiveContains(searchQuery) }
        }
        switch expandMode {
        case .l3:
            return headings.filter { $0.level <= 3 }
        case .l1:
            return headings.filter { heading in
                if heading.level == 1 { return true }
                guard heading.level > 1, heading.level <= 3 else { return false }
                guard let root = parentL1(for: heading) else { return false }
                return expandedL1NodeIDs.contains(root.nodeID)
            }
        }
    }

    private func parentL1(for heading: NodeMarkdownHeading) -> NodeMarkdownHeading? {
        guard heading.level > 1 else {
            return heading.level == 1 ? heading : nil
        }
        var found: NodeMarkdownHeading?
        for item in headings {
            guard item.rowIndex <= heading.rowIndex else { break }
            if item.level == 1 {
                found = item
            }
        }
        return found
    }

    private func hasChildren(in heading: NodeMarkdownHeading) -> Bool {
        guard heading.level == 1 else { return false }
        guard let index = headings.firstIndex(of: heading) else { return false }
        guard headings.indices.contains(index + 1) else { return false }
        for item in headings[(index + 1)...] {
            if item.level == 1 { return false }
            if item.level <= 6 { return true }
        }
        return false
    }

    private func showChevron(for heading: NodeMarkdownHeading) -> Bool {
        expandMode == .l1 && searchQuery.isEmpty && heading.level == 1 && hasChildren(in: heading)
    }

    private func toggleChildren(of heading: NodeMarkdownHeading) {
        if expandedL1NodeIDs.contains(heading.nodeID) {
            expandedL1NodeIDs.remove(heading.nodeID)
        } else {
            expandedL1NodeIDs.insert(heading.nodeID)
        }
    }

    @ViewBuilder
    private func headingRow(_ heading: NodeMarkdownHeading) -> some View {
        let canReorder = allowsReordering && heading.level <= 3 && searchQuery.isEmpty
        let row = HStack(spacing: 0) {
            if showChevron(for: heading) {
                let isExpanded = expandedL1NodeIDs.contains(heading.nodeID)
                Button {
                    toggleChildren(of: heading)
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "收起子目录" : "展开子目录")
            }

            Button {
                onSelect(heading)
            } label: {
                Text(heading.title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .padding(.leading, 6 + CGFloat(max(0, heading.level - 1)) * 10)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 30)
                    .contentShape(Rectangle())
                    .help("拖动节点包")
                    .accessibilityLabel("拖动 \(heading.title)")
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .named("NodeMarkdownTOCScroll"))
                            .onChanged { value in
                                draggingNodeID = heading.nodeID
                                dragLocation = value.location
                            }
                            .onEnded { value in
                                dragLocation = value.location
                                updateDropTarget()
                                defer { clearDrag() }
                                guard let targetID = dropTargetNodeID, let frame = rowFrames[targetID] else { return }
                                _ = onMove(heading.nodeID, targetID, value.location.y < frame.midY)
                            }
                    )
            }
        }
        .markdownStyleSurface(radius: 9)
        .background(
            dropTargetNodeID == heading.nodeID ? Color.accentColor.opacity(0.25) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9)
        )

        row
    }

    private func updateDropTarget() {
        guard let point = dragLocation, point.y >= 0, point.y <= scrollViewportHeight else {
            dropTargetNodeID = nil
            return
        }
        dropTargetNodeID = displayHeadings.first { heading in
            guard heading.nodeID != draggingNodeID, heading.level <= 3,
                  let frame = rowFrames[heading.nodeID] else { return false }
            return frame.insetBy(dx: 0, dy: -3).contains(point)
        }?.nodeID
    }

    private func clearDrag() {
        draggingNodeID = nil
        dragLocation = nil
        dropTargetNodeID = nil
        autoScrollTask?.cancel()
        autoScrollTask = nil
    }

    private enum ScrollDirection: Int { case up = -1, down = 1 }

    private var scrollDirection: ScrollDirection? {
        guard let point = dragLocation, scrollViewportHeight > 0 else { return nil }
        if point.y < 28 { return .up }
        if point.y > scrollViewportHeight - 28 { return .down }
        return nil
    }

    private func updateAutoScroll(using proxy: ScrollViewProxy) {
        guard scrollDirection != nil else {
            autoScrollTask?.cancel()
            autoScrollTask = nil
            return
        }
        guard autoScrollTask == nil else { return }
        autoScrollTask = Task { @MainActor in
            while !Task.isCancelled, let direction = scrollDirection {
                let visible = displayHeadings.indices.filter { index in
                    guard let frame = rowFrames[displayHeadings[index].nodeID] else { return false }
                    return frame.maxY > 0 && frame.minY < scrollViewportHeight
                }
                let edge = direction == .up ? visible.first : visible.last
                if let edge {
                    let next = edge + direction.rawValue
                    if displayHeadings.indices.contains(next) {
                        proxy.scrollTo(displayHeadings[next].nodeID, anchor: direction == .up ? .top : .bottom)
                    }
                }
                try? await Task.sleep(for: .milliseconds(85))
            }
        }
    }
}

private struct NodeMarkdownTOCRowFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct NodeMarkdownSearchFloatingPanelView: View {
    let query: String
    let results: [NodeMarkdownSearchResult]
    let activeIndex: Int?
    let documentStyle: NodeMarkdownDocumentStyle
    let onSelect: (Int) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 16, height: 16)
                }
                .appGlassButtonStyle(.danger)
                Spacer()
            }
            if results.isEmpty {
                Text("无匹配项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(results.enumerated()), id: \.offset) { item in
                            let index = item.offset
                            let result = item.element
                            let rowColor = documentStyle.style(forLevel: result.level).renderedColor
                            Button {
                                onSelect(index)
                            } label: {
                                Text(nodeMarkdownSearchHighlightedSnippet(
                                    result.snippet,
                                    query: query,
                                    color: rowColor
                                ))
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(index == activeIndex ? rowColor.opacity(0.16) : Color.clear)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(10)
        .frame(width: 300)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 2)
    }
}

private func nodeMarkdownSearchHighlightedSnippet(
    _ snippet: String,
    query: String,
    color: Color
) -> AttributedString {
    var attributed = AttributedString(snippet)
    attributed.foregroundColor = color
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty else { return attributed }

    var searchStart = attributed.startIndex
    while searchStart < attributed.endIndex,
          let range = attributed[searchStart...].range(of: normalizedQuery, options: [.caseInsensitive]) {
        attributed[range].foregroundColor = color
        attributed[range].font = .caption.bold()
        attributed[range].underlineStyle = Text.LineStyle(pattern: .solid, color: color)
        searchStart = range.upperBound
    }
    return attributed
}

nonisolated private enum NodeMarkdownWebAssets {
    static var baseURL: URL? {
        Bundle.main.resourceURL
    }

    static func scriptTag(fileName: String) -> String {
        markdownWebScriptTag(fileName: fileName)
    }

    static func inlineScriptTag(fileName: String) -> String {
        markdownWebInlineScriptTag(fileName: fileName)
    }

    static func katexStyleTag() -> String {
        let inlineStyle = markdownWebInlineKaTeXStyleTag()
        if !inlineStyle.isEmpty {
            return inlineStyle
        }
        if let url = markdownWebAssetURL(fileName: "katex.min.css") {
            return "<link rel=\"stylesheet\" href=\"\(url.absoluteString)\" />"
        }
        return ""
    }
}

// MARK: - NodeMarkdown HTML构建器 - v1 - 构建轻量静态HTML避免全量复杂脚本
nonisolated enum NodeMarkdownHTMLBuilder {
    nonisolated static func buildRows(
        document: NodeMarkdownDocument,
        style: NodeMarkdownDocumentStyle,
        exportScheme: NodeMarkdownPreferredScheme? = nil
    ) -> String {
        let displayStyle = style.platformDisplayStyle
        let styleCache = NodeMarkdownRenderStyleCache(style: displayStyle, exportScheme: exportScheme ?? style.fixedColorScheme)
        return document.nodes.enumerated().map { index, node in
            let previousNode = index > 0 ? document.nodes[index - 1] : nil
            let level = max(1, min(12, node.level))
            let previousLevel = previousNode.map { max(1, min(12, $0.level)) }
            let spacingBefore = NodeMarkdownRenderContract.interRowSpacing(
                previousLevel: previousLevel,
                previousRoleStyle: previousLevel.map { displayStyle.style(forLevel: $0) },
                currentLevel: level,
                currentRoleStyle: displayStyle.style(forLevel: level)
            )
            return buildRow(
                index: index,
                node: node,
                styleCache: styleCache,
                spacingBefore: spacingBefore
            )
        }
        .joined(separator: "\n")
    }

    static func documentHTML(
        initialRowsHTML: String,
        backgroundHex: String? = nil,
        baseURL: URL? = nil,
        inlineAssets: Bool = false
    ) -> String {
        let renderLayout = NodeMarkdownRenderContract.default.layout
        // TextKit2 lays its marker out from textContainerOrigin + markerX. The text
        // container itself has a 16pt inset, so HTML must reserve both distances.
        let containerLeading = renderLayout.leadingPadding + renderLayout.markerX(for: 1)
        let containerTrailing = renderLayout.leadingPadding
        let containerVertical = renderLayout.leadingPadding
        let bodyBackground = backgroundHex ?? "transparent"
        let baseTag = baseURL.map { "<base href=\"\(htmlAttributeEscape($0.absoluteString))\" />" } ?? ""
        let katexScriptTag = inlineAssets
            ? NodeMarkdownWebAssets.inlineScriptTag(fileName: "katex.min.js")
            : NodeMarkdownWebAssets.scriptTag(fileName: "katex.min.js")
        let chemistryScriptTag = inlineAssets
            ? NodeMarkdownWebAssets.inlineScriptTag(fileName: "mhchem.min.js")
            : NodeMarkdownWebAssets.scriptTag(fileName: "mhchem.min.js")
        let markedScriptTag = inlineAssets
            ? NodeMarkdownWebAssets.inlineScriptTag(fileName: "marked.min.js")
            : NodeMarkdownWebAssets.scriptTag(fileName: "marked.min.js")
        let contentScriptTag = inlineAssets
            ? NodeMarkdownWebAssets.inlineScriptTag(fileName: "markdown-content.js")
            : NodeMarkdownWebAssets.scriptTag(fileName: "markdown-content.js")
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        \(baseTag)
        \(NodeMarkdownWebAssets.katexStyleTag())
        <style>
        html, body {
            margin: 0;
            padding: 0;
            background: \(bodyBackground);
            font-family: -apple-system, BlinkMacSystemFont, "SF Mono", "Menlo", monospace;
            line-height: 1.4;
        }
        .container {
            padding: \(Int(containerVertical.rounded()))px \(Int(containerTrailing.rounded()))px;
            padding-left: \(Int(containerLeading.rounded()))px;
            box-sizing: border-box;
        }
        .row {
            position: relative;
            display: flex;
            align-items: baseline;
            min-height: 0;
            margin: 0;
            white-space: pre-wrap;
            word-break: break-word;
            line-height: var(--node-line-height, 1.4);
        }
        .row.has-bgbar::before {
            content: "";
            position: absolute;
            z-index: 0;
            left: var(--bgbar-left, 0px);
            right: 0;
            top: 0;
            bottom: 0;
            border-radius: var(--bgbar-radius-x, 1em) / var(--bgbar-radius-y, 50%);
            background: linear-gradient(90deg, var(--bgbar-start) 0%, var(--bgbar-end) 100%);
            border: var(--decoration-border, 0 solid transparent);
            box-sizing: border-box;
            pointer-events: none;
        }
        .icon {
            width: var(--marker-advance, 1em);
            margin-right: 0;
            opacity: 0.9;
            text-align: center;
            flex: 0 0 auto;
            user-select: none;
            -webkit-user-select: none;
            pointer-events: none;
            line-height: var(--node-line-height, 1.4);
            z-index: 1;
        }
        .text {
            flex: 1 1 auto;
            min-width: 0;
            z-index: 1;
            font-family: inherit;
        }
        .text p {
            display: inline;
            margin: 0;
            color: inherit;
            font-family: inherit;
            font-size: inherit;
        }
        .text img {
            vertical-align: middle;
        }
        .text > *:first-child {
            margin-top: 0;
        }
        .text > *:last-child {
            margin-bottom: 0;
        }
        .row:hover {
            opacity: 0.92;
        }
        .row.active-search {
            outline: 1px solid rgba(69, 140, 255, 0.70);
            background: rgba(69, 140, 255, 0.14) !important;
        }
        .text mark {
            background: #F0C847;
            border-radius: 8px;
            border: var(--decoration-border, 0 solid transparent);
            box-sizing: border-box;
            padding: 0 0.2em;
            color: inherit;
        }
        .text > :first-child { margin-top: 0; }
        .text > :last-child { margin-bottom: 0; }
        .text .katex {
            vertical-align: middle;
        }
        .text .katex-display {
            margin: 0 !important;
        }
        .icon {
            display: inline-flex;
            align-items: center;
            justify-content: center;
        }
        .row.editing .icon,
        .row.editing .text {
            opacity: 0;
        }
        </style>
        \(katexScriptTag)
        \(chemistryScriptTag)
        \(markedScriptTag)
        \(contentScriptTag)
        <script>
        window.__activeSearchIndex = null;
        window.__editingRowIndex = null;
        window.__schedulePostLayout = null;
        window.__layoutThrottleMs = 33;
        window.__layoutThrottleTimer = null;
        window.__lastLayoutEmitAt = 0;
        window.__needsFullLayoutSnapshot = true;
        window.__pendingLayoutOptions = { partial: false, targetIndex: null };
        window.__lastVisibleLayoutByIndex = {};
        window.__visibleRowMap = {};
        window.__visibleObserver = null;
        window.__scrollIdleTimer = null;
        window.__scrollIdleDelayMs = 120;
        window.__layoutRowEqual = function(lhs, rhs) {
            if (!lhs || !rhs) { return false; }
            return Math.abs(lhs.x - rhs.x) < 0.25 &&
                Math.abs(lhs.width - rhs.width) < 0.25 &&
                Math.abs(lhs.y - rhs.y) < 0.25 &&
                Math.abs(lhs.height - rhs.height) < 0.25;
        };
        window.__registerVisibleObserver = function(root) {
            if (!root) { return; }
            if (window.__visibleObserver) {
                window.__visibleObserver.disconnect();
                window.__visibleObserver = null;
            }
            window.__visibleRowMap = {};
            if (typeof window.IntersectionObserver !== 'function') {
                root.querySelectorAll('.row').forEach(function(row) {
                    const indexValue = Number(row.getAttribute('data-node-index'));
                    if (Number.isFinite(indexValue)) {
                        window.__visibleRowMap[String(indexValue)] = true;
                    }
                });
                return;
            }
            window.__visibleObserver = new IntersectionObserver(function(entries) {
                entries.forEach(function(entry) {
                    const row = entry.target;
                    const indexValue = Number(row.getAttribute('data-node-index'));
                    if (!Number.isFinite(indexValue)) { return; }
                    const key = String(indexValue);
                    if (entry.isIntersecting) {
                        window.__visibleRowMap[key] = true;
                    } else {
                        delete window.__visibleRowMap[key];
                    }
                });
            }, {
                root: null,
                rootMargin: '400px 0px 400px 0px',
                threshold: 0
            });
            root.querySelectorAll('.row').forEach(function(row) {
                window.__visibleObserver.observe(row);
            });
        };
        window.__layoutRowMapFromArray = function(rows) {
            const map = {};
            rows.forEach(function(row) {
                map[String(row.index)] = row;
            });
            return map;
        };
        window.__collectRowsForLayout = function(root, partial, targetIndex) {
            if (partial && targetIndex !== null) {
                const set = new Set();
                for (let index = targetIndex - 1; index <= targetIndex + 1; index += 1) {
                    const node = root.querySelector('.row[data-node-index="' + index + '"]');
                    if (node) {
                        set.add(node);
                    }
                }
                return Array.from(set);
            }
            const keys = Object.keys(window.__visibleRowMap || {});
            if (keys.length > 0) {
                const list = [];
                keys.forEach(function(key) {
                    const node = root.querySelector('.row[data-node-index="' + key + '"]');
                    if (node) {
                        list.push(node);
                    }
                });
                if (list.length > 0) {
                    return list;
                }
            }
            return Array.from(root.querySelectorAll('.row'));
        };
        window.__emitRowLayout = function(options) {
            const opts = options || {};
            const partial = opts.partial === true;
            const targetIndex = Number.isFinite(opts.targetIndex) ? Number(opts.targetIndex) : null;
            const root = document.getElementById('rows');
            if (!root) { return; }
            const rootRect = root.getBoundingClientRect();
            const payload = [];
            const layoutRows = window.__collectRowsForLayout(root, partial, targetIndex);
            layoutRows.forEach(function(row) {
                const indexValue = Number(row.getAttribute('data-node-index'));
                if (!Number.isFinite(indexValue)) { return; }
                const rowRect = row.getBoundingClientRect();
                const paddingLeft = parseFloat(row.getAttribute('data-padding-left') || '0') || 0;
                const barStartX = Math.max(0, rowRect.left - rootRect.left + paddingLeft);
                const barWidth = Math.max(0, rowRect.width - paddingLeft);
                payload.push({
                    index: indexValue,
                    x: barStartX,
                    width: barWidth,
                    y: rowRect.top,
                    height: rowRect.height
                });
            });
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.rowLayout) {
                const currentMap = window.__layoutRowMapFromArray(payload);
                const previousMap = window.__lastVisibleLayoutByIndex || {};
                if (!partial && window.__needsFullLayoutSnapshot) {
                    window.__needsFullLayoutSnapshot = false;
                    window.__lastVisibleLayoutByIndex = currentMap;
                    window.webkit.messageHandlers.rowLayout.postMessage({
                        partial: false,
                        rows: payload,
                        removed: []
                    });
                    return;
                }
                const isTargetPartial = partial && targetIndex !== null;
                const changedRows = [];
                payload.forEach(function(row) {
                    const previous = previousMap[String(row.index)];
                    if (!window.__layoutRowEqual(previous, row)) {
                        changedRows.push(row);
                    }
                });
                const removed = [];
                if (!isTargetPartial) {
                    Object.keys(previousMap).forEach(function(key) {
                        if (!(key in currentMap)) {
                            const indexValue = Number(key);
                            if (Number.isFinite(indexValue)) {
                                removed.push(indexValue);
                            }
                        }
                    });
                }
                if (changedRows.length === 0 && removed.length === 0) {
                    return;
                }
                if (isTargetPartial) {
                    const mergedMap = Object.assign({}, previousMap);
                    payload.forEach(function(row) {
                        mergedMap[String(row.index)] = row;
                    });
                    window.__lastVisibleLayoutByIndex = mergedMap;
                } else {
                    window.__lastVisibleLayoutByIndex = currentMap;
                }
                window.webkit.messageHandlers.rowLayout.postMessage({
                    partial: true,
                    rows: changedRows,
                    removed: removed
                });
            }
        };
        window.__queueRowLayout = function(options) {
            const opts = options || {};
            const nextPartial = opts.partial === true;
            const nextTargetIndex = Number.isFinite(opts.targetIndex) ? Number(opts.targetIndex) : null;
            if (!window.__pendingLayoutOptions) {
                window.__pendingLayoutOptions = { partial: false, targetIndex: null };
            }
            if (!nextPartial) {
                window.__pendingLayoutOptions = { partial: false, targetIndex: null };
            } else if (window.__pendingLayoutOptions.partial) {
                window.__pendingLayoutOptions.targetIndex = nextTargetIndex;
            } else {
                window.__pendingLayoutOptions = { partial: true, targetIndex: nextTargetIndex };
            }
            const now = (window.performance && typeof window.performance.now === 'function')
                ? window.performance.now()
                : Date.now();
            const elapsed = now - window.__lastLayoutEmitAt;
            const scheduleEmit = function() {
                if (window.__schedulePostLayout !== null) {
                    cancelAnimationFrame(window.__schedulePostLayout);
                }
                window.__schedulePostLayout = requestAnimationFrame(function() {
                    window.__schedulePostLayout = null;
                    window.__lastLayoutEmitAt = (window.performance && typeof window.performance.now === 'function')
                        ? window.performance.now()
                        : Date.now();
                    const emitOptions = window.__pendingLayoutOptions || { partial: false, targetIndex: null };
                    window.__pendingLayoutOptions = { partial: false, targetIndex: null };
                    window.__emitRowLayout(emitOptions);
                });
            };
            if (elapsed >= window.__layoutThrottleMs && window.__layoutThrottleTimer === null) {
                scheduleEmit();
                return;
            }
            if (window.__layoutThrottleTimer !== null) {
                return;
            }
            const delay = Math.max(0, window.__layoutThrottleMs - elapsed);
            window.__layoutThrottleTimer = setTimeout(function() {
                window.__layoutThrottleTimer = null;
                scheduleEmit();
            }, delay);
        };
        window.__escapeHTML = function(value) {
            return String(value || '')
                .replace(/&/g, '&amp;')
                .replace(/</g, '&lt;')
                .replace(/>/g, '&gt;')
                .replace(/"/g, '&quot;')
                .replace(/'/g, '&#39;');
        };
        window.__sanitizeRenderedSource = function(value) {
            return String(value || '').split(String.fromCharCode(0xFFFC)).join('');
        };
        window.__nodeMarkdownDisplayScale = \(nodeMarkdownHTMLDisplayScaleLiteral());
        window.__renderMarkdownInRows = function(root) {
            if (!root) { return; }
            root.querySelectorAll('.text').forEach(function(textElement) {
                const source = window.__sanitizeRenderedSource(textElement.getAttribute('data-markdown') || '');
                const fallback = window.__escapeHTML(source);
                if (!source) {
                    textElement.innerHTML = '';
                    return;
                }
                try {
                    textElement.innerHTML = window.markdownContent.parse(source, false);
                } catch (_) {
                    textElement.innerHTML = fallback;
                }
            });
        };
        window.__normalizeImagesInRows = function(root) {
            if (!root) { return; }
            const scale = Number(window.__nodeMarkdownDisplayScale || 1);
            root.querySelectorAll('img').forEach(function(img) {
                const next = img.nextSibling;
                if (next && next.nodeType === Node.TEXT_NODE) {
                    const widthText = String(next.nodeValue || '');
                    const trimmed = widthText.trimStart();
                    const leadingLength = widthText.length - trimmed.length;
                    if (trimmed.startsWith('{width=')) {
                        const endIndex = trimmed.indexOf('}');
                        const widthValue = endIndex > 7 ? trimmed.slice(7, endIndex) : '';
                        const rawWidth = Number(widthValue);
                        if (Number.isFinite(rawWidth) && rawWidth > 0 && String(Math.floor(rawWidth)) === widthValue) {
                            img.dataset.nodeMarkdownOriginalWidth = String(rawWidth);
                            img.setAttribute('width', String(Math.max(1, Math.round(rawWidth * scale))));
                            img.dataset.nodeMarkdownScaledWidth = '1';
                            next.nodeValue = widthText.slice(0, leadingLength) + trimmed.slice(endIndex + 1);
                        }
                    }
                }
                const widthAttr = Number(img.getAttribute('width'));
                if (Number.isFinite(widthAttr) && widthAttr > 0 && img.dataset.nodeMarkdownScaledWidth !== '1') {
                    img.dataset.nodeMarkdownOriginalWidth = String(widthAttr);
                    img.setAttribute('width', String(Math.max(1, Math.round(widthAttr * scale))));
                    img.dataset.nodeMarkdownScaledWidth = '1';
                }
                img.style.maxWidth = '100%';
                img.style.height = 'auto';
                img.style.display = img.style.display || 'inline-block';
            });
        };
        window.__postProcessRows = function() {
            const root = document.getElementById('rows');
            if (!root) { return; }
            window.__renderMarkdownInRows(root);
            window.__normalizeImagesInRows(root);
            window.__queueRowLayout();
        };
        window.__postProcessRowAtIndex = function(index) {
            const root = document.getElementById('rows');
            if (!root || !Number.isFinite(index)) { return; }
            const row = root.querySelector('.row[data-node-index="' + index + '"]');
            if (!row) { return; }
            window.__renderMarkdownInRows(row);
            window.__normalizeImagesInRows(row);
            window.__queueRowLayout({ partial: true, targetIndex: index });
        };
        window.__setActiveSearch = function(index) {
            const root = document.getElementById('rows');
            if (!root) { return; }
            root.querySelectorAll('.row.active-search').forEach(function(node) {
                node.classList.remove('active-search');
            });
            window.__activeSearchIndex = index;
            const target = root.querySelector('.row[data-node-index="' + index + '"]');
            if (target) {
                target.classList.add('active-search');
                target.scrollIntoView({behavior: 'smooth', block: 'center'});
            }
        };
        window.__clearActiveSearch = function() {
            const root = document.getElementById('rows');
            if (!root) { return; }
            root.querySelectorAll('.row.active-search').forEach(function(node) {
                node.classList.remove('active-search');
            });
            window.__activeSearchIndex = null;
        };
        window.__setEditingRow = function(index) {
            const root = document.getElementById('rows');
            if (!root) { return; }
            root.querySelectorAll('.row.editing').forEach(function(node) {
                node.classList.remove('editing');
            });
            window.__editingRowIndex = index;
            const target = root.querySelector('.row[data-node-index="' + index + '"]');
            if (target) {
                target.classList.add('editing');
            }
            window.__queueRowLayout({ partial: true, targetIndex: index });
        };
        window.__clearEditingRow = function() {
            const root = document.getElementById('rows');
            if (!root) { return; }
            root.querySelectorAll('.row.editing').forEach(function(node) {
                node.classList.remove('editing');
            });
            const previousIndex = window.__editingRowIndex;
            window.__editingRowIndex = null;
            if (Number.isFinite(previousIndex)) {
                window.__postProcessRowAtIndex(previousIndex);
            } else {
                window.__queueRowLayout();
            }
        };
        window.__updateRows = function(rowsHTML) {
            const root = document.getElementById('rows');
            if (root) {
                root.innerHTML = rowsHTML;
                window.__needsFullLayoutSnapshot = true;
                window.__lastVisibleLayoutByIndex = {};
                window.__registerVisibleObserver(root);
                window.__postProcessRows();
                if (window.__activeSearchIndex !== null) {
                    window.__setActiveSearch(window.__activeSearchIndex);
                }
                if (window.__editingRowIndex !== null) {
                    window.__setEditingRow(window.__editingRowIndex);
                }
            }
        };
        document.addEventListener('DOMContentLoaded', function() {
            const root = document.getElementById('rows');
            window.__registerVisibleObserver(root);
            window.__postProcessRows();
        });
        window.addEventListener('resize', function() {
            window.__queueRowLayout();
        });
        window.addEventListener('scroll', function() {
            window.__queueRowLayout({ partial: true, targetIndex: window.__editingRowIndex });
            if (window.__scrollIdleTimer !== null) {
                clearTimeout(window.__scrollIdleTimer);
            }
            window.__scrollIdleTimer = setTimeout(function() {
                window.__scrollIdleTimer = null;
                window.__queueRowLayout({ partial: false, targetIndex: null });
            }, window.__scrollIdleDelayMs);
        }, {passive: true});
        document.addEventListener('click', function(event) {
            let target = event.target;
            while (target && !target.classList.contains('row')) {
                target = target.parentElement;
            }
            if (!target) { return; }
            const index = target.getAttribute('data-node-index');
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.nodeTap) {
                window.webkit.messageHandlers.nodeTap.postMessage(index);
            }
        });
        </script>
        </head>
        <body>
            <div class="container" id="rows">\(initialRowsHTML)</div>
        </body>
        </html>
        """
    }

    private static func nodeMarkdownHTMLDisplayScaleLiteral() -> String {
        #if os(iOS)
        return "0.5"
        #else
        return "1"
        #endif
    }

    static func updateRowsScript(rowsHTML: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [rowsHTML], options: []),
              let arrayLiteral = String(data: data, encoding: .utf8),
              arrayLiteral.count >= 2 else {
            return nil
        }
        let valueLiteral = String(arrayLiteral.dropFirst().dropLast())
        return "window.__updateRows(\(valueLiteral));"
    }

    static func updateActiveSearchScript(rowIndex: Int?) -> String {
        guard let rowIndex else { return "window.__clearActiveSearch();" }
        return "window.__setActiveSearch(\(rowIndex));"
    }

    static func updateEditingRowScript(rowIndex: Int?) -> String {
        guard let rowIndex else { return "window.__clearEditingRow();" }
        return "window.__setEditingRow(\(rowIndex));"
    }

    private static func buildRow(
        index: Int,
        node: NodeMarkdownNode,
        styleCache: NodeMarkdownRenderStyleCache,
        spacingBefore: CGFloat
    ) -> String {
        let level = max(1, min(12, node.level))
        let cachedStyle = styleCache.style(for: level)
        let leftIndent = Int(
            NodeMarkdownRenderContract.default.layout.indentOffset(for: level).rounded()
        )
        let iconSymbol = htmlEscape(styleCache.iconSymbolGlyph(for: level))
        let escapedText = htmlEscape(node.text)
        let escapedMarkdown = htmlAttributeEscape(node.text)
        let fontFamily = htmlAttributeEscape(cachedStyle.fontFamily)
        let rowClass = cachedStyle.hasBackgroundBar ? "row has-bgbar" : "row"
        let bgbarAttr = cachedStyle.hasBackgroundBar ? "1" : "0"
        let spacingCSS = "margin-top:\(Int(max(0, spacingBefore).rounded()))px;"
        return """
        <div class="\(rowClass)" data-node-index="\(index)" data-padding-left="\(leftIndent)" data-pdf-bgbar="\(bgbarAttr)" data-pdf-bgcolor="\(cachedStyle.backgroundColorHex)" style="padding-left:\(leftIndent)px;cursor:text;--marker-advance:\(cachedStyle.markerAdvance)px;\(spacingCSS)\(cachedStyle.rowCSS)">
            <span class="icon" style="color:\(cachedStyle.colorHex);font-family:'\(fontFamily)',sans-serif;font-size:\(cachedStyle.iconFontSize)px">\(iconSymbol)</span>
            <div class="text" data-markdown="\(escapedMarkdown)" style="color:\(cachedStyle.colorHex);font-family:'\(fontFamily)',sans-serif;font-size:\(cachedStyle.fontSize)px;font-weight:\(cachedStyle.fontWeight);\(cachedStyle.textDecorationCSS)">\(escapedText)</div>
        </div>
        """
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func htmlAttributeEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "\n", with: "&#10;")
            .replacingOccurrences(of: "\r", with: "&#13;")
    }

    fileprivate static func webHexColor(
        _ color: Color,
        exportScheme: NodeMarkdownPreferredScheme? = nil
    ) -> String {
        #if os(macOS)
        let resolved: NSColor
        if let exportScheme,
           let appearance = NSAppearance(named: exportScheme == .dark ? .darkAqua : .aqua) {
            var exportResolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                exportResolved = NSColor(color).usingColorSpace(.sRGB)
            }
            resolved = exportResolved ?? NSColor(color).usingColorSpace(.sRGB) ?? NSColor.white
        } else {
            resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.white
        }
        let r = Int(round(resolved.redComponent * 255))
        let g = Int(round(resolved.greenComponent * 255))
        let b = Int(round(resolved.blueComponent * 255))
        #elseif os(iOS)
        let resolved: UIColor
        if let exportScheme {
            let traits = UITraitCollection(userInterfaceStyle: exportScheme == .dark ? .dark : .light)
            resolved = UIColor(color).resolvedColor(with: traits)
        } else {
            resolved = UIColor(color)
        }
        var red: CGFloat = 1
        var green: CGFloat = 1
        var blue: CGFloat = 1
        var alpha: CGFloat = 1
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let r = Int(round(red * 255))
        let g = Int(round(green * 255))
        let b = Int(round(blue * 255))
        #endif
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    static func exportBackgroundHex(for style: NodeMarkdownDocumentStyle) -> String {
        let exportScheme = style.exportColorScheme
        guard !style.useSystemBackground else {
            return exportScheme == .dark ? "#000000" : "#FFFFFF"
        }
        return webHexColor(style.editorBackgroundColor, exportScheme: exportScheme)
    }

}

// MARK: - NodeMarkdown渲染样式缓存 - v1 - 预计算12层字体颜色权重避免重复转换
nonisolated private struct NodeMarkdownRenderStyleCache {
    struct CachedStyle {
        var colorHex: String
        var fontFamily: String
        var fontSize: Int
        var iconFontSize: Int
        var fontWeight: String
        var textDecorationCSS: String
        var rowCSS: String
        var hasBackgroundBar: Bool
        var backgroundColorHex: String
        var markerAdvance: Int
    }

    private let iconConfig: NodeMarkdownLevelIconConfig
    private let renderContract = NodeMarkdownRenderContract.default
    private let cached: [Int: CachedStyle]

    init(style: NodeMarkdownDocumentStyle, exportScheme: NodeMarkdownPreferredScheme? = nil) {
        iconConfig = style.iconConfig
        var map: [Int: CachedStyle] = [:]
        for level in 1...12 {
            let roleStyle = style.style(forLevel: level)
            let colorHex = NodeMarkdownHTMLBuilder.webHexColor(roleStyle.renderedColor, exportScheme: exportScheme)
            let backgroundColorHex = NodeMarkdownRenderContract.backgroundWebHex(fromHex: colorHex)
            let fontSize = Int(roleStyle.fontSize.rounded())
            let lineStyle = renderContract.lineStyle(
                level: level,
                prefix: NodeMarkdownPrefixCodec.encode(level: level),
                documentStyle: style
            )
            map[level] = CachedStyle(
                colorHex: colorHex,
                fontFamily: roleStyle.fontName,
                fontSize: fontSize,
                iconFontSize: fontSize,
                fontWeight: roleStyle.isBold ? "700" : "500",
                textDecorationCSS: roleStyle.isUnderline ? "text-decoration-line:underline;text-decoration-color:#007AFF;" : "",
                rowCSS: Self.rowCSS(
                    for: roleStyle,
                    backgroundColorHex: backgroundColorHex,
                    usesMonochromeDecorationBorders: style.usesMonochromeDecorationBorders
                ),
                hasBackgroundBar: roleStyle.hasBackgroundBar,
                backgroundColorHex: backgroundColorHex,
                markerAdvance: Int(ceil(lineStyle.contentX - lineStyle.markerX))
            )
        }
        cached = map
    }

    func style(for level: Int) -> CachedStyle {
        cached[level] ?? cached[1] ?? CachedStyle(colorHex: "#FFFFFF", fontFamily: "-apple-system", fontSize: 15, iconFontSize: 15, fontWeight: "500", textDecorationCSS: "", rowCSS: "", hasBackgroundBar: false, backgroundColorHex: "#FFFFFF", markerAdvance: 22)
    }

    private static func rowCSS(
        for roleStyle: NodeMarkdownRoleStyle,
        backgroundColorHex: String,
        usesMonochromeDecorationBorders: Bool
    ) -> String {
        let fontSize = max(1, roleStyle.fontSize)
        let firstLineHeight = ceil(fontSize * 1.4)
        var css = "--node-line-height:1.4;--first-line-height:\(Int(firstLineHeight))px;"
        css += usesMonochromeDecorationBorders
            ? "--decoration-border:1px solid #000000;"
            : "--decoration-border:0 solid transparent;"
        guard roleStyle.hasBackgroundBar else { return css }
        let backgroundBar = NodeMarkdownRenderContract.default.backgroundBar
        let start = NodeMarkdownRenderContract.webRGBA(fromHex: backgroundColorHex, alpha: backgroundBar.startAlpha)
        let end = NodeMarkdownRenderContract.webRGBA(fromHex: backgroundColorHex, alpha: backgroundBar.endAlpha)
        css += "--bgbar-left:0px;--bgbar-radius-x:1em;--bgbar-radius-y:50%;--bgbar-start:\(start);--bgbar-end:\(end);"
        return css
    }

    func iconSymbol(for level: Int) -> String {
        iconConfig.symbol(for: level)
    }

    static func markerDisplayText(from raw: String) -> String {
        NodeMarkdownRenderContract.markerDisplayText(from: raw)
    }

    func iconSymbolGlyph(for level: Int) -> String {
        NodeMarkdownRenderContract.markerDisplayText(from: iconConfig.symbol(for: level))
    }
}

extension View {
    @ViewBuilder
    func nodeMarkdownAdaptiveSheetSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        #endif
    }
}

private struct NodeMarkdownReadOnlyRenderView {
    let rowsHTML: String
    let baseURL: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWebView(coordinator: Coordinator) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.navigationDelegate = coordinator
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        #else
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #endif
        return webView
    }

    func updateWebView(_ webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.loadedRows != rowsHTML || coordinator.loadedBaseURL != baseURL else { return }
        coordinator.loadedRows = rowsHTML
        coordinator.loadedBaseURL = baseURL
        webView.loadHTMLString(NodeMarkdownHTMLBuilder.documentHTML(initialRowsHTML: rowsHTML, inlineAssets: true), baseURL: baseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedRows: String?
        var loadedBaseURL: URL?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(markdownWebLinkPolicy(action, in: webView))
        }
    }
}

#if os(macOS)
extension NodeMarkdownReadOnlyRenderView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        updateWebView(webView, coordinator: context.coordinator)
    }
}
#else
extension NodeMarkdownReadOnlyRenderView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        updateWebView(webView, coordinator: context.coordinator)
    }
}
#endif

#if os(macOS)
private struct NodeMarkdownThreeLineEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.isRichText = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        textView.drawsBackground = false
        textView.delegate = context.coordinator
        textView.string = text
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.isVerticallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineBreakMode = .byWordWrapping
        textView.textContainer?.maximumNumberOfLines = 3
        textView.textContainer?.heightTracksTextView = false

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        if textView.string != text {
            context.coordinator.isProgrammatic = true
            textView.string = text
            context.coordinator.isProgrammatic = false
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        var isProgrammatic = false

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammatic, let textView = notification.object as? NSTextView else { return }
            text = textView.string
        }
    }
}

private struct NodeMarkdownFormulaPreviewView: NSViewRepresentable {
    let source: String

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let escaped = source
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8" />
        \(NodeMarkdownWebAssets.katexStyleTag())
        </head>
        <body style="margin:8px;background:transparent;font-family:-apple-system;">
        <div id="formula"></div>
        \(NodeMarkdownWebAssets.inlineScriptTag(fileName: "katex.min.js"))
        \(NodeMarkdownWebAssets.inlineScriptTag(fileName: "mhchem.min.js"))
        \(NodeMarkdownWebAssets.inlineScriptTag(fileName: "marked.min.js"))
        \(NodeMarkdownWebAssets.inlineScriptTag(fileName: "markdown-content.js"))
        <script>
        const source = '\(escaped)';
        const root = document.getElementById('formula');
        if (window.marked && root) {
            root.innerHTML = window.markdownContent.parse(source, false);
        } else if (root) {
            root.textContent = source;
        }
        </script>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: NodeMarkdownWebAssets.baseURL)
    }
}

#else

private struct NodeMarkdownThreeLineEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
    }
}

private struct NodeMarkdownFormulaPreviewView: View {
    let source: String

    var body: some View {
        ScrollView {
            Text(source)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
    }
}

#endif
