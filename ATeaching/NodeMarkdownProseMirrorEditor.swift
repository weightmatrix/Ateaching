// PIPELINE MARKER: NodeMarkdown ProseMirror-style block pipeline.
import SwiftUI

#if os(macOS)
import AppKit

/// A viewport made of independent Node blocks. TextKit never owns ranges that cross
/// Node boundaries; the document model is changed only through transactions.
struct NodeMarkdownProseMirrorRepresentable: NSViewRepresentable {
    @Binding var text: String
    let workingDirectoryURL: URL?
    let documentStyle: NodeMarkdownDocumentStyle
    let activeRowIndex: Int?
    let navigationRequestToken: Int
    let activeMatchLocationInRow: Int?
    let editingRowIndex: Int?
    let searchQuery: NodeMarkdownEditorSearch
    let rowMetadata: [NodeMarkdownTextKitRowMetadata]
    let externalTextSyncToken: Int
    let quickInputSettings: MarkdownQuickInputSettings
    let draftCommitController: NodeMarkdownLegacyDraftCommitController?
    var inPlaceEditRequest: NodeMarkdownInPlaceEditRequest? = nil
    var onTextChange: ((String) -> Void)?
    var onTextChangeWithRowMetadata: ((String, [NodeMarkdownTextKitRowMetadata]) -> Void)?
    var onRequestInsertImageAtRow: ((Int) -> String?)?
    var onRequestDeleteNodePackageAtRow: ((Int) -> Void)?
    var onRequestCutNodePackageAtRow: ((Int) -> Void)?
    var onRequestPasteNodePackageAfterRow: ((Int) -> Void)?
    var canPasteNodePackage: (() -> Bool)?
    var onRequestDeleteProtectedH3AtRow: ((Int) -> Void)?
    var onRequestOpenDrawingBoardAtRow: ((Int) -> Void)?
    var onActiveRowChange: ((Int?) -> Void)?
    var onFocusLocationChange: ((NodeMarkdownTextFocusLocation?) -> Void)?
    var structuralBaseline: (() -> UUID?)?
    var onStructuralDelta: ((NodeMarkdownStructuralDelta) -> UUID?)?
    var onDocumentSnapshot: ((NodeMarkdownLegacyDocumentSnapshot) -> Void)?
    var onCommitEditingNode: ((NodeMarkdownLegacyEditingNodeDraft) -> Void)?
    var onEditingDraftDirtyChange: ((Bool) -> Void)?
    var onRequestSave: (() -> Void)?
    var onInputSessionStateChange: ((Bool) -> Void)?
    var onBeginEditing: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> NodeMarkdownProseMirrorContainerView {
        context.coordinator.makeView()
    }

    func updateNSView(_ containerView: NodeMarkdownProseMirrorContainerView, context: Context) {
        context.coordinator.update(owner: self, scrollView: containerView.scrollView)
    }

    static func dismantleNSView(_ containerView: NodeMarkdownProseMirrorContainerView, coordinator: Coordinator) {
        coordinator.recordLayoutCrashContext("编辑器关闭")
        coordinator.commitActiveNode(reason: "关闭编辑器")
        coordinator.cancelPendingPublish()
        coordinator.cancelRuntimeTasks()
        coordinator.flushDiagnostic114(reason: "关闭编辑器")
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {
        private var owner: NodeMarkdownProseMirrorRepresentable
        private let state: NodeMarkdownTextKit2DocumentState
        // Node views are recycled and deleted. History belongs to the editor,
        // so moving focus or removing a Node must not change the undo stack.
        private let editorUndoManager = UndoManager()
        private var lastNativeEditWasDeletion = false
        private var lastNativeEditNodeID: UUID?
        private weak var tableView: NSTableView?
        private var textViewsByNodeID: [UUID: WeakTextView] = [:]
        private var nodeIDByTextView: [ObjectIdentifier: UUID] = [:]
        private var activeNodeID: UUID?
        private var baselineNode: NodeMarkdownTextKit2Node?
        private let exactLayoutEngine = NodeMarkdownExactLayoutEngine()
        private var exactGeometries: [UUID: NodeMarkdownExactGeometry] = [:]
        private var readyRowCount = 0
        // 每次插入最多追踪8个H3及首个后继；两分钟后停止滚动/配置采样。
        private struct SplitStyleTrace {
            let id = UUID()
            let original: UUID
            let inserted: UUID
            var events: [String] = []
            var reported: Set<UUID> = []
        }

        private var splitStyleTrace: SplitStyleTrace?
        private var fontDiagnosticWindow: TimeInterval = 0
        private var fontDiagnosticCount = 0
        private var fontDiagnosticLast: [UUID: (String, TimeInterval)] = [:]
        private var crashDiagnosticLast: [String: TimeInterval] = [:]
        private var crashDiagnosticSequence: UInt64 = 0
        private var crashDiagnosticSuppressed = 0
        private var diagnostic123Operation = "-"
        private var diagnostic123Token = UUID()
        private var diagnostic123IDs: [UUID] = []
        private var diagnostic123Until: TimeInterval = 0
        private var diagnostic123Counts: [String: Int] = [:]
        private var exactLayoutTask: Task<Void, Never>?
        private var exactLayoutGeneration: UInt64 = 0
        private var exactLayoutWidth: CGFloat = 0
        private var exactLayoutScale: CGFloat = 0
        private var initialViewportIsReady = false
        private var viewportWidthTransitionPending = false
        private var exactLayoutRecoveryScheduled = false
        private let renderCache = NodeMarkdownTextKit2RenderCache<NodeMarkdownBlockRenderRecord>(capacity: 4_096)
        private var flickerWindow: TimeInterval = 0
        private var flickerCount = 0
        private var flickerSuppressed = 0
        private var flickerSequence = 0
        private var lastDiagnosticViewport: NSRect?
        private struct ViewportWidthSample {
            let outerWidth: CGFloat
            let clipWidth: CGFloat
            let clipHeight: CGFloat
            let documentHeight: CGFloat
            let scrollerStyle: NSScroller.Style
            let scrollerHidden: Bool?
            let scrollerWidth: CGFloat?
        }

        private var previousWidthSample: ViewportWidthSample?
        private var lastWidthTrace: [Bool: TimeInterval] = [:]
        private var widthTraceSequence = 0
        private var viewportObserver: NSObjectProtocol?
        private var lastExternalToken: Int
        private var lastNavigationToken: Int
        private var lastVisualState: VisualState
        private var appliedInPlaceEditRequestID: UUID?
        private var documentStyleRevision = 1
        private var publishWorkItem: DispatchWorkItem?
        private var isApplyingModel = false
        private var pendingFocusNodeID: UUID?
        private var pendingFocusOffset: Int?
        private var structuralEditInProgress = false
        private var structuralEditGeneration: UInt64 = 0
        private var structuralViewportOrigin: NSPoint?
        private var pendingNavigationRow: Int?
        private var transientMeasurementGeneration: UInt64 = 0
        private var caretVisibilityWorkItem: DispatchWorkItem?
        private var pendingViewportAnchor: ViewportAnchor?
        private let rowIdentifier = NSUserInterfaceItemIdentifier("NodeMarkdownProseMirrorRow")
        private let bottomPageMarginIdentifier = NSUserInterfaceItemIdentifier("NodeMarkdownBottomPageMargin")
        private let bottomPageMarginHeight: CGFloat = 15
        private var structuralBaseline: (token: UUID, revision: UInt64, count: Int)?
        private var pendingBaselineDraft: (id: UUID, revision: UInt64)?
        private let sessionID: UUID
        private let diagnostic114: NodeMarkdownDiagnostic114

        init(owner: NodeMarkdownProseMirrorRepresentable) {
            let initializationStart = NodeMarkdownDiagnostic114.now()
            let sessionID = UUID()
            self.owner = owner
            self.sessionID = sessionID
            state = NodeMarkdownTextKit2DocumentState(text: owner.text, rowMetadata: owner.rowMetadata)
            diagnostic114 = NodeMarkdownDiagnostic114(
                sessionID: sessionID,
                documentRows: owner.rowMetadata.count,
                documentUTF16: (owner.text as NSString).length
            )
            lastExternalToken = owner.externalTextSyncToken
            lastNavigationToken = owner.navigationRequestToken
            lastVisualState = VisualState(owner: owner)
            super.init()
            installDraftController(owner.draftCommitController)
            diagnostic114.recordDuration(
                "DocumentState初始化",
                since: initializationStart,
                slowThresholdMilliseconds: 8
            )
        }

        func makeView() -> NodeMarkdownProseMirrorContainerView {
            recordLayoutCrashContext("编辑器建立")
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            let table = NodeMarkdownProseMirrorTableView()
            table.headerView = nil
            table.backgroundColor = .clear
            table.gridStyleMask = []
            table.intercellSpacing = .zero
            table.selectionHighlightStyle = .none
            table.usesAutomaticRowHeights = false
            table.dataSource = self
            table.delegate = self
            table.onWidthWillChange = { [weak self] width in
                guard let self else { return }
                self.prepareForViewportWidthChange(to: width)
            }
            table.onWidthChange = { [weak self] in self?.handleViewportWidthChange() }
            let column = NSTableColumn(identifier: .init("Node"))
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.borderType = .noBorder
            scroll.hasVerticalScroller = true
            MarkdownDragClipView.install(in: scroll, clipView: MarkdownDragClipView())
            scroll.hasHorizontalScroller = false
            // Keep the legacy scroller gutter reserved while measured rows grow.
            // Otherwise a height change can toggle the gutter and invalidate the row measurements.
            scroll.autohidesScrollers = false
            scroll.scrollerStyle = .overlay
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            scroll.documentView = table
            scroll.contentView.postsBoundsChangedNotifications = true
            viewportObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.viewportDidChange() }
            }
            tableView = table
            DispatchQueue.main.async { [weak self] in self?.scheduleExactLayout() }
            diagnostic114.recordDuration("makeView", since: diagnosticStart, slowThresholdMilliseconds: 8)
            diagnostic114.flushIfNeeded(reason: "编辑器建立", readyRows: readyRowCount, force: true)
            return NodeMarkdownProseMirrorContainerView(
                scrollView: scroll,
                bottomFrameHeight: 35
            )
        }

        func update(owner: NodeMarkdownProseMirrorRepresentable, scrollView: NSScrollView) {
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            defer {
                diagnostic114.recordDuration("SwiftUI update", since: diagnosticStart)
                diagnostic114.recordCount("SwiftUI update次数")
                diagnostic114.flushIfNeeded(reason: "SwiftUI更新", readyRows: readyRowCount)
            }
            let previousStyle = self.owner.documentStyle.renderIdentity
            let visualState = VisualState(owner: owner)
            self.owner = owner
            recordLayoutCrashContext("SwiftUI更新")
            installDraftController(owner.draftCommitController)
            if let request = owner.inPlaceEditRequest,
               request.id != appliedInPlaceEditRequestID {
                appliedInPlaceEditRequestID = request.id
                TeachingCourseDiagnostic116.record(
                    "op=\(request.diagnosticID ?? "-") TextKit2收到inPlaceRequest request=\(String(request.id.uuidString.prefix(8))) currentNodes=\(state.snapshot.nodes.count) ready=\(readyRowCount)"
                )
                applyInPlaceEditCommand(request.command, diagnosticID: request.diagnosticID)
            }
            if owner.externalTextSyncToken != lastExternalToken {
                diagnostic114.recordCount("外部同步次数")
                lastExternalToken = owner.externalTextSyncToken
                defer {
                    diagnostic114.updateDocument(
                        rows: state.snapshot.nodes.count,
                        utf16: (owner.text as NSString).length
                    )
                }
                let compareStart = NodeMarkdownDiagnostic114.now()
                let matchesDocument = matchesCurrentDocument(text: owner.text, rowMetadata: owner.rowMetadata)
                diagnostic114.recordDuration("外部同步全文比较", since: compareStart)
                if !matchesDocument {
                    diagnostic114.recordCount("外部全文重装次数")
                    captureViewportAnchor()
                    commitActiveNode(reason: "外部文档更新")
                    let replaceStart = NodeMarkdownDiagnostic114.now()
                    let replaced = state.replace(text: owner.text, rowMetadata: owner.rowMetadata)
                    diagnostic114.recordDuration("外部同步全文解析", since: replaceStart)
                    guard replaced else {
                        lastVisualState = visualState
                        return
                    }
                    editorUndoManager.removeAllActions()
                    invalidateExactLayout()
                    renderCache.removeAll()
                    activeNodeID = nil
                    baselineNode = nil
                    tableView?.reloadData()
                    scheduleExactLayout()
                }
            } else if owner.documentStyle.renderIdentity != previousStyle {
                diagnostic114.recordCount("样式全文重排次数")
                captureViewportAnchor()
                documentStyleRevision &+= 1
                invalidateExactLayout()
                renderCache.removeAll()
                tableView?.reloadData()
                scheduleExactLayout()
            } else if visualState != lastVisualState {
                diagnostic114.recordCount("可见状态刷新次数")
                refreshVisibleNodesForStateOnly()
            }
            lastVisualState = visualState

            if owner.navigationRequestToken != lastNavigationToken {
                lastNavigationToken = owner.navigationRequestToken
                if let row = owner.activeRowIndex, state.snapshot.nodes.indices.contains(row) {
                    navigate(to: row, in: scrollView)
                }
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            readyRowCount + (showsBottomPageMargin ? 1 : 0)
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if isBottomPageMarginRow(row) {
                return bottomPageMarginHeight
            }
            let width = viewportLayoutWidth()
            let node = state.node(at: row)
            let geometry = node.flatMap { exactGeometries[$0.id] }
            let keyMatches = node.map { geometry?.key == exactLayoutKey(for: $0.id, width: width) } ?? false
            if keyMatches, let height = geometry?.height, height.isFinite, height > 0 {
                return height
            }
            let fallback = NodeMarkdownSafeRowHeight.resolve(cached: geometry?.height, defaultHeight: tableView.rowHeight)
            recordLayoutCrashContext("行高保护", details: "row=\(row) node=\(String(describing: node?.id)) level=\(String(describing: node?.level)) cachedHeight=\(String(describing: geometry?.height)) cacheKey=\(String(describing: geometry?.key)) keyMatches=\(keyMatches) fallback=\(fallback)", stack: true)
            diagnostic123Event(nodeID: node?.id, stage: "行高缓存未命中")
            // 回调内不重入布局；恢复任务将刷新表格并发布新的精确高度。
            requestExactLayoutRecovery()
            return fallback
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            if isBottomPageMarginRow(row) {
                let view = tableView.makeView(withIdentifier: bottomPageMarginIdentifier, owner: self) ?? NSView()
                view.identifier = bottomPageMarginIdentifier
                return view
            }
            guard let node = state.node(at: row) else { return nil }
            let cell = (tableView.makeView(withIdentifier: rowIdentifier, owner: self) as? NodeMarkdownProseMirrorCellView)
                ?? NodeMarkdownProseMirrorCellView(identifier: rowIdentifier)
            configure(cell: cell, node: node, row: row, width: viewportLayoutWidth())
            return cell
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            diagnostic123Event(nodeID: state.node(at: row)?.id, stage: "行视图加入表格")
        }

        private var showsBottomPageMargin: Bool {
            readyRowCount > 0 && readyRowCount == state.snapshot.nodes.count
        }

        private func isBottomPageMarginRow(_ row: Int) -> Bool {
            showsBottomPageMargin && row == readyRowCount
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            pruneDeadTextViews()
        }

        func textDidBeginEditing(_ notification: Notification) {
            guard let textView = notification.object as? NodeMarkdownTextKit2TextView,
                  let nodeID = nodeIDByTextView[ObjectIdentifier(textView)],
                  let row = state.row(for: nodeID),
                  let node = state.node(at: row) else { return }
            activateNode(node: node, row: row, in: textView, origin: "textDidBeginEditing")
            scheduleCaretVisibility(textView: textView, nodeID: nodeID, onlyIfOutsideViewport: true)
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard let replacementString,
                  let nodeTextView = textView as? NodeMarkdownTextKit2TextView,
                  let nodeID = nodeIDByTextView[ObjectIdentifier(nodeTextView)] else { return true }
            if !editorUndoManager.isUndoing, !editorUndoManager.isRedoing,
               !nodeTextView.hasActiveInputMethodComposition {
                let isDeletion = replacementString.isEmpty && affectedCharRange.length > 0
                if lastNativeEditNodeID != nodeID
                    || isDeletion != lastNativeEditWasDeletion
                    || nodeTextView.selectedRange().length > 0 {
                    nodeTextView.breakUndoCoalescing()
                }
                lastNativeEditNodeID = nodeID
                lastNativeEditWasDeletion = isDeletion
            }
            if replacementString.isEmpty, affectedCharRange.length > 0 {
                let source = nodeTextView.documentString() as NSString
                let deletedText = affectedCharRange.exact(toLength: source.length).map { source.substring(with: $0) } ?? "<range越界>"
                NodeMarkdownDiagnostic117.record(
                    operationID: nodeTextView.diagnostic117OperationID,
                    "分块管线shouldChange node=\(short(nodeID)) row=\(state.row(for: nodeID).map(String.init) ?? "nil") affected=\(NSStringFromRange(affectedCharRange)) selection=\(NSStringFromRange(nodeTextView.selectedRange())) fullNode=\(affectedCharRange.location == 0 && affectedCharRange.length == source.length) deleted=\(NodeMarkdownDiagnostic117.textSummary(deletedText))"
                )
            }
            if let protectedEdit = NodeMarkdownImageEditProtection.protectedEdit(
                sourceText: nodeTextView.documentString(),
                affectedRange: affectedCharRange,
                replacement: replacementString
            ) {
                replaceNodeText(
                    nodeID: nodeID,
                    in: nodeTextView,
                    range: protectedEdit.replacementRange,
                    replacement: protectedEdit.replacement
                )
                return false
            }
            guard replacementString.contains("\n") else { return true }
            return !replaceWithNodeSequence(
                nodeID: nodeID,
                affectedRange: affectedCharRange,
                replacement: replacementString,
                undoManager: textView.undoManager
            )
        }

        func textDidChange(_ notification: Notification) {
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            guard !isApplyingModel,
                  let textView = notification.object as? NodeMarkdownTextKit2TextView,
                  let nodeID = nodeIDByTextView[ObjectIdentifier(textView)],
                  let row = state.row(for: nodeID),
                  let oldNode = state.node(at: row) else { return }
            guard !textView.isApplyingQuickInputReplacement,
                  !textView.hasActiveInputMethodComposition else { return }
            let hasPendingLayout = readyRowCount < state.snapshot.nodes.count
            defer {
                diagnostic114.recordDuration(
                    hasPendingLayout ? "输入回调（布局未完成）" : "输入回调（布局完成）",
                    since: diagnosticStart,
                    slowThresholdMilliseconds: 8,
                    details: "row=\(row)"
                )
                diagnostic114.flushIfNeeded(reason: "输入", readyRows: readyRowCount)
            }
            recordFontDiagnostic(textView, nodeID: nodeID, stage: "输入后")
            let isHistoryReplay = editorUndoManager.isUndoing || editorUndoManager.isRedoing
            defer {
                if isHistoryReplay {
                    let revision = state.revision
                    // AppKit restores its selection after textDidChange. Collapse
                    // that restored range only after the undo command finishes.
                    DispatchQueue.main.async { [weak self, weak textView] in
                        guard let self, let textView,
                              self.state.revision == revision,
                              self.nodeIDByTextView[ObjectIdentifier(textView)] == nodeID else { return }
                        let selection = textView.selectedRange()
                        let caret = min(NSMaxRange(selection), textView.nodeSourceTextSnapshot.utf16.count)
                        textView.setSelectedRange(NSRange(location: caret, length: 0))
                        textView.setNeedsDisplay(textView.bounds)
                    }
                    lastNativeEditNodeID = nil
                }
            }
            let typedContent = textView.string
            if let operationID = textView.diagnostic117OperationID {
                NodeMarkdownDiagnostic117.record(
                    operationID: operationID,
                    "分块管线textDidChange前 node=\(short(nodeID)) row=\(row) old=\(NodeMarkdownDiagnostic117.textSummary(oldNode.content)) typed=\(NodeMarkdownDiagnostic117.textSummary(typedContent)) selection=\(NSStringFromRange(textView.selectedRange()))"
                )
            }
            textView.commitProjectedSourceText(typedContent)

            // 快捷输入只作用于当前 Node 文本，检查与替换都在单块内完成；未命中时不再重复读正文。
            let quickInputEdit: NodeMarkdownTextKit2QuickInputEdit?
            let quickInputStart = NodeMarkdownDiagnostic114.now()
            if !isHistoryReplay {
                textView.quickInputSettings = owner.quickInputSettings
                quickInputEdit = textView.applyQuickInputIfNeeded(documentStyle: owner.documentStyle)
            } else {
                quickInputEdit = nil
            }
            diagnostic114.recordDuration("快捷输入检查", since: quickInputStart)

            let content: String
            if quickInputEdit != nil {
                content = textView.string
            } else {
                content = typedContent
            }
            guard content != oldNode.content else { return }
            var replacement = oldNode
            replacement.content = content
            let selection = NodeMarkdownNodeSelection(
                anchor: .init(nodeID: nodeID, utf16Offset: textView.selectedRange().location),
                head: .init(nodeID: nodeID, utf16Offset: NSMaxRange(textView.selectedRange()))
            )
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.replaceNode(nodeID: nodeID, node: replacement)],
                selectionBefore: selection,
                selectionAfter: selection,
                recordsHistory: false,
                label: "Type in Node"
            )
            let dispatchStart = NodeMarkdownDiagnostic114.now()
            guard let result = state.dispatch(transaction) else {
                diagnostic114.recordDuration("输入事务dispatch", since: dispatchStart)
                reinstall(node: oldNode, in: textView, row: row)
                return
            }
            if structuralBaseline?.revision == result.revisionBefore
                || (pendingBaselineDraft?.id == nodeID && pendingBaselineDraft?.revision == result.revisionBefore) {
                pendingBaselineDraft = (nodeID, result.revisionAfter)
                if baselineNode == replacement {
                    structuralBaseline?.revision = result.revisionAfter
                    pendingBaselineDraft = nil
                }
            }
            if let operationID = textView.diagnostic117OperationID {
                NodeMarkdownDiagnostic117.record(
                    operationID: operationID,
                    "分块管线文字事务成功 node=\(short(nodeID)) row=\(row) new=\(NodeMarkdownDiagnostic117.textSummary(state.node(at: row)?.content ?? "<missing>")) rows=\(state.snapshot.nodes.count)"
                )
            }
            diagnostic114.recordDuration("输入事务dispatch", since: dispatchStart)
            consume(result: result, refresh: false)
            textView.nodeMarkdownRowLayouts = [localLayout(for: replacement, row: row).replacingSpacingBefore(0)]
            owner.onEditingDraftDirtyChange?(true)
            reportFocus(textView: textView, row: row)
            measure(textView: textView, nodeID: nodeID, row: row)
            scheduleCaretVisibility(textView: textView, nodeID: nodeID)
            textView.setNeedsDisplay(textView.bounds)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NodeMarkdownTextKit2TextView,
                  let nodeID = nodeIDByTextView[ObjectIdentifier(textView)],
                  let row = state.row(for: nodeID) else { return }
            recordFontDiagnostic(textView, nodeID: nodeID, stage: "选择变化")
            reportFocus(textView: textView, row: row)
            if !isApplyingModel, !structuralEditInProgress, activeNodeID == nodeID,
               textView.window?.firstResponder === textView {
                scheduleCaretVisibility(textView: textView, nodeID: nodeID, onlyIfOutsideViewport: true)
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let textView = notification.object as? NodeMarkdownTextKit2TextView,
                  let nodeID = nodeIDByTextView[ObjectIdentifier(textView)] else { return }
            guard activeNodeID == nodeID else { return }
            commitActiveNode(reason: "Node失焦")
            if !structuralEditInProgress {
                owner.onInputSessionStateChange?(false)
            }
        }

        func commitActiveNode(reason: String) {
            let trace = NodeMarkdownPerformanceTrace("commitActiveNode")
            defer { trace.mark("remaining"); trace.finish(rows: state.snapshot.nodes.count) }
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            defer {
                diagnostic114.recordDuration("提交活动Node", since: diagnosticStart, slowThresholdMilliseconds: 8, details: "reason=\(reason)")
            }
            guard let nodeID = activeNodeID,
                  let row = state.row(for: nodeID),
                  let node = state.node(at: row) else { return }
            let isStructuralTransition = structuralEditInProgress
            if let textView = textViewsByNodeID[nodeID]?.value {
                let selection = textView.selectedRange()
                if selection.length > 0 {
                    let caret = min(NSMaxRange(selection), (textView.nodeSourceTextSnapshot as NSString).length)
                    textView.setSelectedRange(NSRange(location: caret, length: 0))
                }
            }
            trace.mark("selection")
            if let baselineNode, baselineNode != node {
                if let onCommitEditingNode = owner.onCommitEditingNode {
                    commitNodeToParent(node, action: onCommitEditingNode)
                } else {
                    publishProjectionFallback()
                }
            }
            trace.mark("parentCommit")
            activeNodeID = nil
            baselineNode = nil
            owner.onEditingDraftDirtyChange?(false)
            guard !isStructuralTransition else { return }
            trace.mark("dirtyCallback")
            installExactStaticGeometry(at: row)
            trace.mark("staticGeometry")
            owner.onActiveRowChange?(nil)
            owner.onFocusLocationChange?(nil)
            trace.mark("focusCallbacks")
            if let textView = textViewsByNodeID[nodeID]?.value {
                reinstall(node: node, in: textView, row: row)
                trace.mark("reinstall")
                measure(textView: textView, nodeID: nodeID, row: row)
                trace.mark("measure")
                textView.setNeedsDisplay(textView.bounds)
            } else {
                refreshRows([row])
            }
            _ = reason
        }

        private func flushActiveNodeForSave() {
            guard let nodeID = activeNodeID,
                  let row = state.row(for: nodeID),
                  let node = state.node(at: row) else { return }
            if baselineNode != node {
                if let onCommitEditingNode = owner.onCommitEditingNode {
                    commitNodeToParent(node, action: onCommitEditingNode)
                } else {
                    publishProjectionFallback()
                }
                baselineNode = node
            }
            owner.onEditingDraftDirtyChange?(false)
        }

        private func commitNodeToParent(
            _ node: NodeMarkdownTextKit2Node,
            action: (NodeMarkdownLegacyEditingNodeDraft) -> Void
        ) {
            let wasAligned = structuralBaseline?.token == owner.structuralBaseline?()
                && structuralBaseline?.count == state.nodes.count
                && (structuralBaseline?.revision == state.revision
                    || (pendingBaselineDraft?.id == node.id && pendingBaselineDraft?.revision == state.revision))
            action(draft(for: node))
            pendingBaselineDraft = nil
            if wasAligned, let token = owner.structuralBaseline?() {
                structuralBaseline = (token, state.revision, state.nodes.count)
            }
        }

        func cancelPendingPublish() {
            publishWorkItem?.cancel()
            publishWorkItem = nil
        }

        func cancelRuntimeTasks() {
            cancelExactLayout()
            caretVisibilityWorkItem?.cancel()
            caretVisibilityWorkItem = nil
            if let viewportObserver {
                NotificationCenter.default.removeObserver(viewportObserver)
                self.viewportObserver = nil
            }
        }

        func flushDiagnostic114(reason: String) {
            diagnostic114.flushIfNeeded(reason: reason, readyRows: readyRowCount, force: true)
        }

        private func configure(cell: NodeMarkdownProseMirrorCellView, node: NodeMarkdownTextKit2Node, row: Int, width: CGFloat) {
            defer {
                diagnostic123Event(nodeID: node.id, stage: "Cell配置结束")
                recordFontDiagnostic(cell.textView, nodeID: node.id, stage: "Cell配置结束")
            }
            cell.textView.onDiagnosticFontDraw = { [weak self, weak textView = cell.textView] in
                guard let self, let textView else { return }
                self.recordFontDiagnostic(textView, nodeID: node.id, stage: "绘制后")
            }
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            defer {
                diagnostic114.recordDuration(
                    "可见Cell配置",
                    since: diagnosticStart,
                    details: "row=\(row) nodeUTF16=\(node.content.utf16.count)"
                )
                diagnostic114.recordCount("Cell配置次数")
            }
            let textView = cell.textView
            if let previousNodeID = cell.nodeID, previousNodeID != node.id {
                textView.onSplitStyleDiagnostic?("rebind", "to=\(node.id)")
            }
            bindSplitStyleTrace(to: textView, nodeID: node.id)
            textView.onSplitStyleDiagnostic?("configure", "row=\(row) previousNode=\(String(describing: cell.nodeID))")
            var record = renderRecord(for: node, row: row, width: width)
            if record == nil, structuralEditInProgress {
                diagnostic114.recordCount("结构编辑同步补测次数")
                // A structural edit may invalidate one visible Node. Repair that
                // exact Node synchronously; never escalate a local miss into a
                // document-wide geometry reset.
                installExactStaticGeometry(at: row, notifyTable: false)
                record = renderRecord(for: node, row: row, width: width)
            }
            guard let record else {
                textView.onSplitStyleDiagnostic?("configure", "missingRenderRecord")
                diagnostic114.recordCount("Cell缺失几何次数")
                if let previousNodeID = cell.nodeID {
                    textViewsByNodeID.removeValue(forKey: previousNodeID)
                }
                nodeIDByTextView.removeValue(forKey: ObjectIdentifier(textView))
                cell.nodeID = nil
                cell.renderedKey = nil
                cell.isHidden = true
                diagnostic123Event(nodeID: node.id, stage: "Cell缺失渲染记录被隐藏")
                requestExactLayoutRecovery()
                return
            }
            cell.isHidden = false
            cell.setContentTopInset(record.layout.spacingBefore)
            if let previousNodeID = cell.nodeID, previousNodeID != node.id {
                textViewsByNodeID.removeValue(forKey: previousNodeID)
            }
            cell.nodeID = node.id
            textView.delegate = self
            textView.drawsBackground = false
            textView.isRichText = true
            textView.importsGraphics = false
            textView.isEditable = true
            textView.isSelectable = true
            textView.allowsUndo = true
            textView.isHorizontallyResizable = false
            textView.isVerticallyResizable = false
            textView.textContainerInset = NSSize(
                width: 16,
                height: NodeMarkdownTextKit2TextView.blockVerticalInset(for: record.layout)
            )
            textView.nodeTextContainer.widthTracksTextView = true
            textView.nodeTextContainer.containerSize = NSSize(width: max(1, width - 32), height: .greatestFiniteMagnitude)
            textView.quickInputSettings = owner.quickInputSettings
            textView.suppressesAutomaticSelectionScrolling = !(
                activeNodeID == node.id && textView.window?.firstResponder === textView
            )
            textView.onRequestSave = { [weak self] in
                self?.flushActiveNodeForSave()
                self?.owner.onRequestSave?()
            }
            textView.onInputMethodCommit = { [weak self, weak textView] _ in
                guard let self, let textView,
                      self.nodeIDByTextView[ObjectIdentifier(textView)] == node.id else { return }
                // Native change notifications can arrive before the IME transaction closes.
                self.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
            }
            textView.onTransientLayoutChange = { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.scheduleTransientMeasurement(textView: textView, nodeID: node.id)
            }
            textView.onHandleInsertNewline = { [weak self, weak textView] in
                guard let self, let textView else { return false }
                return self.splitNode(nodeID: node.id, textView: textView)
            }
            textView.onHandleTabCommand = { [weak self, weak textView] increaseLevel in
                guard let self, let textView,
                      let currentID = self.nodeIDByTextView[ObjectIdentifier(textView)] else { return false }
                return self.changeLevel(nodeID: currentID, increaseLevel: increaseLevel)
            }
            textView.onHandleDeleteBackward = { [weak self, weak textView] in
                guard let self, let textView else { return false }
                let selection = textView.selectedRange()
                let sourceLength = (textView.documentString() as NSString).length
                if selection.length > 0 {
                    if selection.location == 0, selection.length == sourceLength {
                        return self.deleteFullySelectedNode(nodeID: node.id, textView: textView)
                    }
                    return false
                }
                let atStart = selection.location == 0
                NodeMarkdownDiagnostic117.record(
                    operationID: textView.diagnostic117OperationID,
                    "分块管线Backspace判定 node=\(self.short(node.id)) row=\(self.state.row(for: node.id).map(String.init) ?? "nil") selection=\(NSStringFromRange(selection)) nodeUTF16=\((textView.documentString() as NSString).length) atStart=\(atStart) decision=\(atStart ? "尝试向上合并" : "交给系统删除")"
                )
                guard atStart else { return false }
                return self.joinWithPrevious(nodeID: node.id)
            }
            textView.onHandleDeleteForward = { [weak self, weak textView] in
                guard let self, let textView,
                      textView.selectedRange().length == 0,
                      textView.selectedRange().location == (textView.string as NSString).length else { return false }
                return self.joinWithNext(nodeID: node.id)
            }
            textView.onHandleVerticalMove = { [weak self, weak textView] direction in
                guard let self, let textView else { return false }
                return self.moveVertically(from: node.id, direction: direction, selection: textView.selectedRange())
            }
            textView.onRequestInsertImage = { [weak self, weak textView] in
                guard let self, let textView else { return }
                let firstResponder = textView.window?.firstResponder as? NodeMarkdownTextKit2TextView
                let targetTextView = firstResponder ?? textView
                let targetID = self.activeNodeID ?? self.nodeIDByTextView[ObjectIdentifier(targetTextView)]
                guard let targetID else { return }
                self.insertImage(at: targetID, in: targetTextView)
            }
            textView.onRequestDeleteNodePackage = { [weak self] in
                guard let self, let row = self.state.row(for: node.id) else { return }
                self.commitActiveNode(reason: "删除包前")
                self.owner.onRequestDeleteNodePackageAtRow?(row)
            }
            textView.onRequestCutNodePackage = { [weak self] in
                guard let self, let row = self.state.row(for: node.id) else { return }
                self.commitActiveNode(reason: "剪切包前")
                self.owner.onRequestCutNodePackageAtRow?(row)
            }
            textView.onRequestPasteNodePackage = { [weak self] in
                guard let self, let row = self.state.row(for: node.id) else { return }
                self.commitActiveNode(reason: "粘贴包前")
                self.owner.onRequestPasteNodePackageAfterRow?(row)
            }
            textView.canPasteNodePackage = { [weak self] in self?.owner.canPasteNodePackage?() ?? false }
            textView.canCutNodePackage = { true }
            textView.canDeleteNodePackage = { true }
            textView.canDeleteProtectedH3 = { node.isProtectedH3 }
            textView.onRequestDeleteProtectedH3 = { [weak self] in
                guard let self, let row = self.state.row(for: node.id) else { return }
                self.owner.onRequestDeleteProtectedH3AtRow?(row)
            }
            textView.onRequestOpenDrawingBoard = { [weak self] in
                guard let self, let row = self.state.row(for: node.id) else { return }
                self.owner.onRequestOpenDrawingBoardAtRow?(row)
            }
            textView.onHandleCancelOperation = { [weak self] in
                self?.commitActiveNode(reason: "ESC")
                self?.tableView?.window?.makeFirstResponder(nil)
                return true
            }
            textView.onHandlePrimaryClick = { [weak self, weak textView] in
                guard let self, let textView,
                      let row = self.state.row(for: node.id),
                      let currentNode = self.state.node(at: row) else { return }
                self.activateNode(node: currentNode, row: row, in: textView, origin: "mouseDown主点击")
            }

            nodeIDByTextView[ObjectIdentifier(textView)] = node.id
            textViewsByNodeID[node.id] = WeakTextView(textView)
            if activeNodeID != node.id || textView.window?.firstResponder !== textView {
                if cell.renderedKey != record.key {
                    reinstall(record: record, in: textView)
                    cell.renderedKey = record.key
                } else {
                    textView.onSplitStyleDiagnostic?("configure", "skip=sameRenderKey")
                }
            } else {
                textView.onSplitStyleDiagnostic?("configure", "skip=activeResponder")
            }
            if pendingFocusNodeID == node.id {
                // `configure` runs inside NSTableView's row update. Changing the
                // first responder here re-enters table layout and can bind the
                // editor to the wrong row. `focus` claims it after the update.
            }
        }

        private func reinstall(node: NodeMarkdownTextKit2Node, in textView: NodeMarkdownTextKit2TextView, row: Int) {
            let width = viewportLayoutWidth(fallback: textView.bounds.width)
            if let record = renderRecord(for: node, row: row, width: width) {
                reinstall(record: record, in: textView)
                return
            }
            // renderRecord 暂缺时也要保证可见文本、行布局和编号同步，不丢标记。
            let layout = localLayout(for: node, row: row).replacingSpacingBefore(0)
            textView.replaceDocumentText(node.content, documentStyle: owner.documentStyle)
            textView.nodeMarkdownRowLayouts = [layout]
            textView.applyNodeMarkdownStyles(
                rowLayouts: [layout],
                documentStyle: owner.documentStyle,
                baseDirectoryURL: owner.workingDirectoryURL,
                searchQuery: owner.searchQuery,
                activeRowIndex: owner.activeRowIndex == row ? 0 : nil,
                activeMatchLocationInRow: owner.activeRowIndex == row ? owner.activeMatchLocationInRow : nil,
                editingRowIndex: activeNodeID == node.id ? 0 : nil
            )
        }

        private func reinstall(record: NodeMarkdownBlockRenderRecord, in textView: NodeMarkdownTextKit2TextView) {
            let node = record.node
            let row = record.row
            let selection = textView.selectedRange()
            isApplyingModel = true
            textView.replaceDocumentText(node.content, documentStyle: owner.documentStyle)
            let layout = record.layout.replacingSpacingBefore(0)
            textView.nodeMarkdownRowLayouts = [layout]
            textView.applyNodeMarkdownStyles(
                rowLayouts: [layout],
                documentStyle: owner.documentStyle,
                baseDirectoryURL: owner.workingDirectoryURL,
                searchQuery: owner.searchQuery,
                activeRowIndex: owner.activeRowIndex == row ? 0 : nil,
                activeMatchLocationInRow: owner.activeRowIndex == row ? owner.activeMatchLocationInRow : nil,
                editingRowIndex: activeNodeID == node.id ? 0 : nil
            )
            let attributes = textView.typingAttributes(for: layout, documentStyle: owner.documentStyle)
            textView.nodeMarkdownTypingAttributes = attributes
            textView.typingAttributes = attributes
            if activeNodeID == node.id,
               selection.exact(toLength: node.content.utf16.count) != nil {
                textView.setSelectedRange(selection)
            }
            _ = textView.exactNodeMarkdownVisualBounds()
            recordFontDiagnostic(textView, nodeID: node.id, stage: "样式安装后")
            isApplyingModel = false
        }

        private func activateNode(
            node: NodeMarkdownTextKit2Node,
            row: Int,
            in textView: NodeMarkdownTextKit2TextView,
            origin: String
        ) {
            let isNewActivation = activeNodeID != node.id
            if isNewActivation {
                commitActiveNode(reason: "切换到另一Node")
                activeNodeID = node.id
                baselineNode = node
                reinstall(node: node, in: textView, row: row)
                measure(textView: textView, nodeID: node.id, row: row)
                owner.onBeginEditing?()
                owner.onInputSessionStateChange?(true)
                owner.onActiveRowChange?(row)
            }
            recordFontDiagnostic(textView, nodeID: node.id, stage: "激活后")
            textView.suppressesAutomaticSelectionScrolling = false
            reportFocus(textView: textView, row: row)
            _ = origin
        }

        private func localLayout(for node: NodeMarkdownTextKit2Node, row: Int) -> NodeMarkdownTextKit2RowLayout {
            let style = NodeMarkdownRenderContract.default.lineStyle(
                level: node.level,
                prefix: "",
                documentStyle: owner.documentStyle
            )
            let previousLayout = state.node(at: row - 1).map { previous -> NodeMarkdownTextKit2RowLayout in
                let previousStyle = NodeMarkdownRenderContract.default.lineStyle(
                    level: previous.level,
                    prefix: "",
                    documentStyle: owner.documentStyle
                )
                return NodeMarkdownTextKit2RowLayout(
                    rowIndex: 0,
                    range: NSRange(location: 0, length: 0),
                    contentRange: NSRange(location: 0, length: 0),
                    prefix: "",
                    level: previous.level,
                    lineStyle: previousStyle,
                    spacingBefore: 0,
                    isProtectedH3: previous.isProtectedH3
                )
            }
            let length = (node.content as NSString).length
            return NodeMarkdownTextKit2RowLayout(
                rowIndex: 0,
                range: NSRange(location: 0, length: length),
                contentRange: NSRange(location: 0, length: length),
                prefix: "",
                level: node.level,
                lineStyle: style,
                spacingBefore: NodeMarkdownTextKit2Coordinator.spacingBeforeRow(
                    previousLayout: previousLayout,
                    currentLevel: node.level,
                    currentLineStyle: style
                ),
                isProtectedH3: node.isProtectedH3
            )
        }

        private func splitNode(nodeID: UUID, textView: NodeMarkdownTextKit2TextView) -> Bool {
            guard let row = state.row(for: nodeID), let node = state.node(at: row) else { return false }
            guard ownsStructuralInput(nodeID: nodeID, textView: textView) else { return true }
            let selection = textView.selectedRange()
            let newID = UUID()
            let trace = SplitStyleTrace(original: nodeID, inserted: newID)
            splitStyleTrace = trace
            bindSplitStyleTrace(to: textView, nodeID: nodeID)
            textView.onSplitStyleDiagnostic?("split", "beforeResign selection=\(selection)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, traceID = trace.id] in
                self?.finishSplitStyleTrace(id: traceID)
            }
            guard beginStructuralEdit(nodeID: nodeID, textView: textView) else {
                splitStyleTrace = nil
                textView.onSplitStyleDiagnostic = nil
                return true
            }
            let newLevel = node.isProtectedH3 ? 4 : node.level
            var steps: [NodeMarkdownTransactionStep] = []
            if selection.length > 0 {
                steps.append(.replaceText(nodeID: nodeID, range: selection, replacement: ""))
            }
            steps.append(.splitNode(nodeID: nodeID, offset: selection.location, newNodeID: newID, newLevel: newLevel))
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: steps,
                selectionBefore: NodeMarkdownNodeSelection(anchor: .init(nodeID: nodeID, utf16Offset: selection.location)),
                selectionAfter: NodeMarkdownNodeSelection(anchor: .init(nodeID: newID, utf16Offset: 0)),
                label: "Split Node"
            )
            guard let result = state.dispatch(transaction) else {
                cancelStructuralEdit()
                return true
            }
            registerStructuralUndo(from: textView)
            finishStructuralEdit(
                result: result,
                targetNodeID: newID,
                targetRow: row + 1,
                targetOffset: 0,
                insertedRows: IndexSet(integer: row + 1),
                removedRows: [],
                rowsToReload: IndexSet(integersIn: row..<min(row + 3, state.snapshot.nodes.count))
            )
            return true
        }

        private func deleteFullySelectedNode(nodeID: UUID, textView: NodeMarkdownTextKit2TextView) -> Bool {
            guard let row = state.row(for: nodeID),
                  let node = state.node(at: row) else { return true }
            // Preserve the existing protected-heading rules. The final Node stays
            // editable as an empty paragraph through the native text deletion.
            guard !node.isProtectedH3 else { return true }
            guard state.snapshot.nodes.count > 1 else { return false }
            let selection = textView.selectedRange()
            guard ownsStructuralInput(nodeID: nodeID, textView: textView),
                  beginStructuralEdit(nodeID: nodeID, textView: textView) else { return true }
            let targetRow = row > 0 ? row - 1 : 0
            guard let target = state.node(at: row > 0 ? row - 1 : row + 1) else {
                cancelStructuralEdit()
                return true
            }
            let offset = row > 0 ? target.content.utf16.count : 0
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.deleteNodes(nodeIDs: [nodeID])],
                selectionBefore: NodeMarkdownNodeSelection(
                    anchor: .init(nodeID: nodeID, utf16Offset: selection.location),
                    head: .init(nodeID: nodeID, utf16Offset: NSMaxRange(selection))
                ),
                selectionAfter: NodeMarkdownNodeSelection(anchor: .init(nodeID: target.id, utf16Offset: offset)),
                label: "Delete Selected Node"
            )
            guard let result = state.dispatch(transaction) else {
                cancelStructuralEdit()
                return true
            }
            registerStructuralUndo(from: textView)
            finishStructuralEdit(
                result: result,
                targetNodeID: target.id,
                targetRow: targetRow,
                targetOffset: offset,
                insertedRows: [],
                removedRows: IndexSet(integer: row),
                rowsToReload: IndexSet(integersIn: targetRow..<min(row + 1, state.snapshot.nodes.count))
            )
            return true
        }

        private func joinWithPrevious(nodeID: UUID) -> Bool {
            guard let row = state.row(for: nodeID), row > 0,
                  let previous = state.node(at: row - 1),
                  let node = state.node(at: row),
                  !node.isProtectedH3 else { return false }
            guard let textView = textViewsByNodeID[nodeID]?.value,
                  ownsStructuralInput(nodeID: nodeID, textView: textView) else { return true }
            NodeMarkdownDiagnostic117.record(
                operationID: textView.diagnostic117OperationID,
                "向上合并开始 left=\(short(previous.id)) right=\(short(node.id)) row=\(row) selection=\(NSStringFromRange(textView.selectedRange())) leftText=\(NodeMarkdownDiagnostic117.textSummary(previous.content)) rightText=\(NodeMarkdownDiagnostic117.textSummary(node.content))"
            )
            guard beginStructuralEdit(nodeID: nodeID, textView: textView) else { return true }
            let offset = (previous.content as NSString).length
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.joinNodes(leftID: previous.id, rightID: node.id)],
                selectionBefore: NodeMarkdownNodeSelection(anchor: .init(nodeID: node.id, utf16Offset: 0)),
                selectionAfter: NodeMarkdownNodeSelection(anchor: .init(nodeID: previous.id, utf16Offset: offset)),
                label: "Join Nodes"
            )
            guard let result = state.dispatch(transaction) else {
                NodeMarkdownDiagnostic117.record(
                    operationID: textView.diagnostic117OperationID,
                    "向上合并事务失败 row=\(row) revision=\(state.revision)"
                )
                cancelStructuralEdit()
                return true
            }
            NodeMarkdownDiagnostic117.record(
                operationID: textView.diagnostic117OperationID,
                "向上合并事务成功 targetRow=\(row - 1) target=\(short(previous.id)) merged=\(NodeMarkdownDiagnostic117.textSummary(state.node(at: row - 1)?.content ?? "<missing>")) rows=\(state.snapshot.nodes.count)"
            )
            registerStructuralUndo(from: textView)
            finishStructuralEdit(
                result: result,
                targetNodeID: previous.id,
                targetRow: row - 1,
                targetOffset: offset,
                insertedRows: [],
                removedRows: IndexSet(integer: row),
                rowsToReload: IndexSet(integersIn: (row - 1)..<min(row + 1, state.snapshot.nodes.count))
            )
            return true
        }

        private func joinWithNext(nodeID: UUID) -> Bool {
            guard let row = state.row(for: nodeID),
                  let node = state.node(at: row),
                  let next = state.node(at: row + 1),
                  !next.isProtectedH3 else { return false }
            guard let textView = textViewsByNodeID[nodeID]?.value,
                  ownsStructuralInput(nodeID: nodeID, textView: textView) else { return true }
            guard beginStructuralEdit(nodeID: nodeID, textView: textView) else { return true }
            let offset = (node.content as NSString).length
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.joinNodes(leftID: node.id, rightID: next.id)],
                selectionBefore: NodeMarkdownNodeSelection(anchor: .init(nodeID: node.id, utf16Offset: offset)),
                selectionAfter: NodeMarkdownNodeSelection(anchor: .init(nodeID: node.id, utf16Offset: offset)),
                label: "Join Next Node"
            )
            guard let result = state.dispatch(transaction) else {
                cancelStructuralEdit()
                return true
            }
            registerStructuralUndo(from: textView)
            finishStructuralEdit(
                result: result,
                targetNodeID: nodeID,
                targetRow: row,
                targetOffset: offset,
                insertedRows: [],
                removedRows: IndexSet(integer: row + 1),
                rowsToReload: IndexSet(integersIn: row..<min(row + 2, state.snapshot.nodes.count))
            )
            return true
        }

        private func moveVertically(from nodeID: UUID, direction: Int, selection: NSRange) -> Bool {
            guard selection.length == 0,
                  let row = state.row(for: nodeID),
                  let node = state.node(at: row) else { return false }
            if direction < 0, selection.location == 0, let previous = state.node(at: row - 1) {
                focus(nodeID: previous.id, offset: (previous.content as NSString).length)
                return true
            }
            if direction > 0,
               selection.location == (node.content as NSString).length,
               let next = state.node(at: row + 1) {
                focus(nodeID: next.id, offset: 0)
                return true
            }
            return false
        }

        private func replaceWithNodeSequence(
            nodeID: UUID,
            affectedRange: NSRange,
            replacement: String,
            undoManager: UndoManager?
        ) -> Bool {
            guard let row = state.row(for: nodeID), let node = state.node(at: row) else { return false }
            guard let textView = textViewsByNodeID[nodeID]?.value,
                  ownsStructuralInput(nodeID: nodeID, textView: textView) else { return true }
            guard beginStructuralEdit(nodeID: nodeID, textView: textView) else { return true }
            let source = node.content as NSString
            guard let safeRange = affectedRange.exact(toLength: source.length) else { return false }
            let resulting = source.replacingCharacters(in: safeRange, with: replacement)
            let lines = resulting.components(separatedBy: "\n")
            guard lines.count > 1 else { return false }

            var first = node
            first.content = lines[0]
            let childLevel = node.isProtectedH3 ? 4 : node.level
            let inserted = lines.dropFirst().map {
                NodeMarkdownTextKit2Node(id: UUID(), level: childLevel, content: $0, sourceID: "", sourceFile: "")
            }
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [
                    .replaceNode(nodeID: nodeID, node: first),
                    .insertNodes(row: row + 1, nodes: inserted)
                ],
                label: "Paste Node Sequence"
            )
            guard let result = state.dispatch(transaction), let last = inserted.last else {
                cancelStructuralEdit()
                return true
            }
            undoManager?.registerUndo(withTarget: self) { target in
                target.performStructuralUndo(using: undoManager)
            }
            finishStructuralEdit(
                result: result,
                targetNodeID: last.id,
                targetRow: row + inserted.count,
                targetOffset: (last.content as NSString).length,
                insertedRows: IndexSet(integersIn: (row + 1)..<(row + inserted.count + 1)),
                removedRows: [],
                rowsToReload: IndexSet(integersIn: row..<min(row + inserted.count + 2, state.snapshot.nodes.count))
            )
            return true
        }

        private func ownsStructuralInput(
            nodeID: UUID,
            textView: NodeMarkdownTextKit2TextView
        ) -> Bool {
            let ownsInput = !structuralEditInProgress
                && activeNodeID == nodeID
                && nodeIDByTextView[ObjectIdentifier(textView)] == nodeID
                && textView.window?.firstResponder === textView
            return ownsInput
        }

        private func beginStructuralEdit(
            nodeID: UUID,
            textView: NodeMarkdownTextKit2TextView
        ) -> Bool {
            guard !structuralEditInProgress,
                  activeNodeID == nodeID,
                  textView.window?.firstResponder === textView,
                  let tableView,
                  let window = textView.window else { return false }

            structuralEditInProgress = true
            structuralEditGeneration &+= 1
            structuralViewportOrigin = tableView.enclosingScrollView?.contentView.bounds.origin
            pendingFocusNodeID = nil
            pendingFocusOffset = nil

            // A structural command must stop the old field editor before the
            // document changes. Otherwise subsequent keys can reach a view whose
            // captured Node identity no longer matches the model.
            guard window.makeFirstResponder(tableView) else {
                structuralEditInProgress = false
                structuralViewportOrigin = nil
                return false
            }
            activeNodeID = nil
            baselineNode = nil
            return true
        }

        private func finishStructuralEdit(
            result: NodeMarkdownTransactionResult,
            targetNodeID: UUID,
            targetRow: Int,
            targetOffset: Int,
            insertedRows: IndexSet,
            removedRows: IndexSet,
            rowsToReload: IndexSet
        ) {
            let generation = structuralEditGeneration
            applyStructuralTableDelta(
                result: result,
                insertedRows: insertedRows,
                removedRows: removedRows,
                rowsToReload: rowsToReload
            )
            pendingFocusNodeID = targetNodeID
            pendingFocusOffset = targetOffset
            publishNow(structuralResult: result)

            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.structuralEditInProgress,
                      self.structuralEditGeneration == generation,
                      self.state.row(for: targetNodeID) == targetRow else { return }
                self.fulfillPendingFocusIfPossible()
            }
        }

        private func applyStructuralTableDelta(
            result: NodeMarkdownTransactionResult,
            insertedRows: IndexSet,
            removedRows: IndexSet,
            rowsToReload: IndexSet
        ) {
            guard let tableView else { return }
            cancelExactLayout()

            for id in result.impact.deletedNodeIDs {
                renderCache.invalidate(nodeID: id)
                exactGeometries[id] = nil
                textViewsByNodeID.removeValue(forKey: id)
            }
            let livingIDs = Set(state.snapshot.nodes.map(\.id))
            renderCache.retain(nodeIDs: livingIDs)
            exactGeometries = exactGeometries.filter { livingIDs.contains($0.key) }

            // The current row is visible, therefore it is inside the measured
            // prefix. Preserve every existing geometry and measure only Nodes
            // whose content or predecessor changed.
            for id in result.impact.layoutNodeIDs {
                guard let row = state.row(for: id) else { continue }
                installExactStaticGeometry(at: row, notifyTable: false)
            }
            let oldReadyCount = readyRowCount
            let hadBottomMargin = tableView.numberOfRows > oldReadyCount
            let visibleRemovedRows = IndexSet(removedRows.filter { $0 >= 0 && $0 < oldReadyCount })
            let newReadyCount = max(
                0,
                min(
                    state.snapshot.nodes.count,
                    oldReadyCount + insertedRows.count - visibleRemovedRows.count
                )
            )
            readyRowCount = newReadyCount
            initialViewportIsReady = readyRowCount > 0

            var tableRemovals = visibleRemovedRows
            var tableInsertions = insertedRows
            if hadBottomMargin && !showsBottomPageMargin { tableRemovals.insert(oldReadyCount) }
            if !hadBottomMargin && showsBottomPageMargin { tableInsertions.insert(newReadyCount) }
            tableView.beginUpdates()
            if !tableRemovals.isEmpty {
                tableView.removeRows(at: tableRemovals, withAnimation: [])
            }
            if !tableInsertions.isEmpty {
                tableView.insertRows(at: tableInsertions, withAnimation: [])
            }
            tableView.endUpdates()
            let validReloads = IndexSet(rowsToReload.filter { $0 >= 0 && $0 < readyRowCount })
            if !validReloads.isEmpty {
                tableView.reloadData(
                    forRowIndexes: validReloads,
                    columnIndexes: IndexSet(integer: 0)
                )
                tableView.noteHeightOfRows(withIndexesChanged: validReloads)
            }
            if readyRowCount < state.snapshot.nodes.count {
                scheduleExactLayout()
            }
        }

        private func cancelStructuralEdit() {
            structuralEditInProgress = false
            pendingFocusNodeID = nil
            pendingFocusOffset = nil
            restoreStructuralViewport()
            structuralViewportOrigin = nil
        }

        private func restoreStructuralViewport() {
            guard let origin = structuralViewportOrigin,
                  let scrollView = tableView?.enclosingScrollView else { return }
            var bounds = scrollView.contentView.bounds
            bounds.origin = origin
            scrollView.contentView.setBoundsOrigin(scrollView.contentView.constrainBoundsRect(bounds).origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private func changeLevel(nodeID: UUID, increaseLevel: Bool) -> Bool {
            guard let row = state.row(for: nodeID), let node = state.node(at: row), !node.isProtectedH3 else { return false }
            let level = max(1, min(12, node.level + (increaseLevel ? 1 : -1)))
            guard level != node.level else { return true }
            let diagnosticID = String(UUID().uuidString.prefix(8))
            recordDiagnostic123(operationID: diagnosticID, stage: "改级前", anchorID: nodeID)
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.setLevel(nodeID: nodeID, level: level)],
                label: increaseLevel ? "Sink Node" : "Lift Node"
            )
            guard let result = state.dispatch(transaction) else { return false }
            registerStructuralUndo(from: textViewsByNodeID[nodeID]?.value)
            consume(result: result, refresh: false)
            if let updated = state.node(at: row), let textView = textViewsByNodeID[nodeID]?.value {
                reinstall(node: updated, in: textView, row: row)
                measure(textView: textView, nodeID: nodeID, row: row)
            }
            publishNow(structuralResult: result)
            recordDiagnostic123(operationID: diagnosticID, stage: "改级后", anchorID: nodeID)
            DispatchQueue.main.async { [weak self] in
                self?.recordDiagnostic123(operationID: diagnosticID, stage: "下一轮", anchorID: nodeID)
            }
            return true
        }

        private func recordDiagnostic123(operationID: String, stage: String, anchorID: UUID) {
            guard let tableView, let anchorRow = state.row(for: anchorID) else { return }
            for row in anchorRow...min(anchorRow + 1, state.snapshot.nodes.count - 1) {
                guard let node = state.node(at: row) else { continue }
                let expectedInset = localLayout(for: node, row: row).spacingBefore
                let geometry = exactGeometries[node.id]
                let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeMarkdownProseMirrorCellView
                let message = "[诊断·123·背景裁剪] op=\(operationID) stage=\(stage) row=\(row) node=\(node.id) level=\(node.level) expectedInset=\(expectedInset) actualInset=\(String(describing: cell?.diagnosticTopInset)) geometryHeight=\(String(describing: geometry?.height)) visualBounds=\(String(describing: geometry?.visualBounds)) cellFrame=\(String(describing: cell?.frame)) textFrame=\(String(describing: cell?.textView.frame)) textBounds=\(String(describing: cell?.textView.bounds))"
                TeachingDebugLogStore.append(message, category: "诊断·123·背景裁剪", force: true)
            }
        }

        private func insertImage(at nodeID: UUID, in targetTextView: NodeMarkdownTextKit2TextView) {
            flushActiveNodeForSave()
            guard let row = state.row(for: nodeID),
                  let preparedContent = owner.onRequestInsertImageAtRow?(row),
                  let node = state.node(at: row) else { return }
            var replacement = node
            replacement.content = preparedContent
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.replaceNode(nodeID: nodeID, node: replacement)],
                selectionAfter: NodeMarkdownNodeSelection(anchor: .init(nodeID: nodeID, utf16Offset: replacement.content.utf16.count)),
                label: "Insert Image"
            )
            guard let result = state.dispatch(transaction) else { return }
            registerStructuralUndo(from: targetTextView)
            consume(result: result, refresh: false)
            if let updated = state.node(at: row) {
                let textView = targetTextView
                textViewsByNodeID[nodeID] = WeakTextView(textView)
                nodeIDByTextView[ObjectIdentifier(textView)] = nodeID
                // The open panel temporarily resigns first responder. Reclaim this exact
                // Node before installing text so the inserted link is immediately shown
                // as editable source instead of waiting for another click/blur cycle.
                activeNodeID = nodeID
                baselineNode = node
                owner.onInputSessionStateChange?(true)
                owner.onActiveRowChange?(row)
                reinstall(node: updated, in: textView, row: row)
                _ = textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(
                    NSRange(location: (updated.content as NSString).length, length: 0)
                )
                measure(textView: textView, nodeID: nodeID, row: row)
                reportFocus(textView: textView, row: row)
                pendingFocusNodeID = nil
                pendingFocusOffset = nil
            } else {
                focus(nodeID: nodeID, offset: (replacement.content as NSString).length)
            }
            owner.onEditingDraftDirtyChange?(true)
            publishNow()
        }

        private func replaceNodeText(
            nodeID: UUID,
            in textView: NodeMarkdownTextKit2TextView,
            range: NSRange,
            replacement: String
        ) {
            guard let row = state.row(for: nodeID),
                  let node = state.node(at: row),
                  let safeRange = range.exact(toLength: (node.content as NSString).length) else { return }
            let content = (node.content as NSString).replacingCharacters(in: safeRange, with: replacement)
            var updated = node
            updated.content = content
            let caret = safeRange.location + (replacement as NSString).length
            let selection = NodeMarkdownNodeSelection(anchor: .init(nodeID: nodeID, utf16Offset: caret))
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.replaceNode(nodeID: nodeID, node: updated)],
                selectionAfter: selection,
                label: "Protect Image Link"
            )
            guard let result = state.dispatch(transaction) else { return }
            registerStructuralUndo(from: textView)
            consume(result: result, refresh: false)
            reinstall(node: updated, in: textView, row: row)
            textView.setSelectedRange(NSRange(location: caret, length: 0))
            measure(textView: textView, nodeID: nodeID, row: row)
            owner.onEditingDraftDirtyChange?(true)
            reportFocus(textView: textView, row: row)
            publishNow()
        }

        private func applyInPlaceEditCommand(_ command: NodeMarkdownInPlaceEditCommand, diagnosticID: String?) {
            switch command {
            case let .replaceNodeText(nodeID, content):
                applyReplaceNodeTextInPlace(nodeID: nodeID, content: content)
            case let .synchronize(nodes):
                applySynchronizeInPlace(targetNodes: nodes, diagnosticID: diagnosticID)
            }
        }

        /// 画图插入：只替换单个 Node 的正文，随后发布快照，让父页面重建 document。
        private func applyReplaceNodeTextInPlace(nodeID: UUID, content: String) {
            flushActiveNodeForSave()
            guard let row = state.row(for: nodeID),
                  let node = state.node(at: row),
                  node.content != content else { return }
            var replacement = node
            replacement.content = content
            let selection = NodeMarkdownNodeSelection(
                anchor: .init(nodeID: nodeID, utf16Offset: content.utf16.count)
            )
            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: [.replaceNode(nodeID: nodeID, node: replacement)],
                selectionAfter: selection,
                label: "In-Place Drawing"
            )
            guard let result = state.dispatch(transaction) else { return }
            registerStructuralUndo(from: textViewsByNodeID[nodeID]?.value)
            consume(result: result, refresh: false)
            if let textView = textViewsByNodeID[nodeID]?.value {
                nodeIDByTextView[ObjectIdentifier(textView)] = nodeID
                reinstall(node: replacement, in: textView, row: row)
                measure(textView: textView, nodeID: nodeID, row: row)
            } else {
                refreshRows([row])
            }
            // 该命令在 updateNSView 内触发，把快照发布推迟到下一轮 runloop，
            // 避免在 SwiftUI 视图更新过程中同步修改 @State。
            DispatchQueue.main.async { [weak self] in
                self?.publishNow()
            }
        }

        /// 随堂插入H3包：将 ProseMirror 状态就地同步到父页面已更新好的目标序列。
        /// 父页面已经处理了 document、textKitDraft 与磁盘，因此这里只做结构事务，不发布快照。
        private func applySynchronizeInPlace(targetNodes: [NodeMarkdownTextKit2Node], diagnosticID: String?) {
            let diagnosticID = diagnosticID ?? "-"
            let diagnosticStart = TeachingCourseDiagnostic116.now()
            let current = state.snapshot.nodes
            guard current != targetNodes else {
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) TextKit2同步跳过 reason=当前与目标相同 nodes=\(current.count)"
                )
                return
            }

            guard let delta = NodeMarkdownExternalRowDelta(current: current, target: targetNodes, readyCount: readyRowCount) else {
                TeachingCourseDiagnostic116.record("op=\(diagnosticID) TextKit2结构差分回退 reason=保留节点发生变化")
                fallBackToFullExternalReload()
                return
            }
            let inserted = delta.insertedRows.map { targetNodes[$0] }
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) TextKit2结构差分 current=\(current.count) target=\(targetNodes.count) removed=\(delta.removedRows.count) inserted=\(inserted.count) ready=\(readyRowCount)"
            )

            beginDiagnostic123(inserted: inserted, operation: diagnosticID)
            diagnostic123Snapshot(stage: "结构事务前")
            defer {
                diagnostic123Snapshot(stage: "结构事务返回")
                let token = diagnostic123Token
                for delay in [0.0, 0.3, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self, self.diagnostic123Token == token else { return }
                        self.diagnostic123Snapshot(stage: "延迟\(delay)秒")
                    }
                }
            }
            applyExternalInPlaceStructuralEdit(
                delta: delta,
                diagnosticID: diagnosticID
            )
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) TextKit2同步命令返回 duration=\(String(format: "%.2f", TeachingCourseDiagnostic116.elapsedMilliseconds(since: diagnosticStart)))ms stateNodes=\(state.snapshot.nodes.count) ready=\(readyRowCount)"
            )
        }

        private func applyExternalInPlaceStructuralEdit(
            delta: NodeMarkdownExternalRowDelta,
            diagnosticID: String
        ) {
            guard let tableView else {
                TeachingCourseDiagnostic116.record("op=\(diagnosticID) TextKit2结构应用回退 reason=tableView不存在")
                fallBackToFullExternalReload()
                return
            }
            let anchor = viewportAnchor(excluding: delta.removedRows)
            let originalOrigin = tableView.enclosingScrollView?.contentView.bounds.origin
            caretVisibilityWorkItem?.cancel()
            pendingNavigationRow = nil
            structuralEditGeneration &+= 1
            structuralViewportOrigin = nil
            structuralEditInProgress = true
            pendingFocusNodeID = nil
            pendingFocusOffset = nil
            let losesActiveNode = activeNodeID.flatMap { state.row(for: $0) }.map { delta.removedRows.contains($0) } ?? false
            if losesActiveNode {
                commitActiveNode(reason: "就地移除活动节点")
                tableView.window?.makeFirstResponder(tableView)
            }
            defer { structuralEditInProgress = false }

            let transaction = NodeMarkdownTransaction(
                baseRevision: state.revision,
                steps: delta.steps,
                recordsHistory: !delta.insertedRows.isEmpty,
                label: "In-Place External Structural Edit"
            )
            guard let result = state.dispatch(transaction) else {
                TeachingCourseDiagnostic116.record("op=\(diagnosticID) TextKit2结构事务失败 reason=dispatch返回nil")
                if pendingViewportAnchor == nil { pendingViewportAnchor = anchor }
                fallBackToFullExternalReload()
                return
            }
            if transaction.recordsHistory {
                registerStructuralUndo(from: nil)
            }
            let removedRows = IndexSet(delta.removedRows.filter { $0 < readyRowCount })
            let insertedRows = IndexSet(delta.insertedRows.filter { $0 < delta.targetReadyCount })
            if removedRows.isEmpty, insertedRows.isEmpty {
                TeachingCourseDiagnostic116.record(
                    "op=\(diagnosticID) TextKit2结构应用尾部路径 ready=\(readyRowCount) removed=\(delta.removedRows.count) inserted=\(delta.insertedRows.count) stateNodes=\(state.snapshot.nodes.count)"
                )
                // 插入/删除落在尚未测量的尾部，可见行完全不变。只推进精确布局即可，
                // 不触碰当前表格行，避免把 readyRowCount 清空造成视野跳动。
                cancelExactLayout()
                for id in result.impact.deletedNodeIDs {
                    renderCache.invalidate(nodeID: id)
                    exactGeometries[id] = nil
                    textViewsByNodeID.removeValue(forKey: id)
                }
                for id in result.impact.layoutNodeIDs {
                    guard let row = state.row(for: id) else { continue }
                    installExactStaticGeometry(at: row, notifyTable: false)
                }
                scheduleExactLayout()
                if tableView.numberOfRows != numberOfRows(in: tableView) {
                    tableView.noteNumberOfRowsChanged()
                }
                return
            }

            let rowsToReload = IndexSet(result.impact.layoutNodeIDs.compactMap { id in
                guard id != activeNodeID, let row = state.row(for: id), !insertedRows.contains(row) else { return nil }
                return row
            })

            applyStructuralTableDelta(
                result: result,
                insertedRows: insertedRows,
                removedRows: removedRows,
                rowsToReload: rowsToReload
            )
            TeachingCourseDiagnostic116.record(
                "op=\(diagnosticID) TextKit2表格增删完成 removed=\(removedRows.count) inserted=\(insertedRows.count) ready=\(readyRowCount) stateNodes=\(state.snapshot.nodes.count)"
            )
            tableView.layoutSubtreeIfNeeded()
            restoreViewport(anchor: anchor, fallback: originalOrigin)
        }

        private func bindSplitStyleTrace(to view: NodeMarkdownTextKit2TextView, nodeID: UUID) {
            guard let trace = splitStyleTrace, nodeID == trace.original || nodeID == trace.inserted else {
                view.onSplitStyleDiagnostic = nil
                return
            }
            let traceID = trace.id
            view.onSplitStyleDiagnostic = { [weak self, weak view] stage, detail in
                guard let self, let view, self.splitStyleTrace?.id == traceID else {
                    view?.onSplitStyleDiagnostic = nil
                    return
                }
                self.recordSplitStyle(view, nodeID: nodeID, stage: stage, detail: detail)
            }
        }

        private func recordSplitStyle(
            _ view: NodeMarkdownTextKit2TextView, nodeID: UUID, stage: String, detail: String
        ) {
            guard var trace = splitStyleTrace else { return }
            let storage = view.nodeTextStorage
            let count = storage.length
            let font = count > 0 ? storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
            let attachment = count > 0 && storage.attribute(.attachment, at: 0, effectiveRange: nil) != nil
            let missingFont = count > 0 && font == nil && !attachment
            if stage == "draw", !missingFont || trace.reported.contains(nodeID) { return }
            let role = nodeID == trace.original ? "original" : "inserted"
            let event = "role=\(role) node=\(nodeID) view=\(ObjectIdentifier(view)) stage=\(stage) chars=\(count) font=\(font.map { "\($0.fontName)@\($0.pointSize)" } ?? "nil") \(detail)"
            if trace.events.count == 40 { trace.events.removeFirst() }
            trace.events.append(event)
            let shouldReport = (stage == "draw" || stage == "settled")
                && missingFont && trace.reported.insert(nodeID).inserted
            splitStyleTrace = trace
            if shouldReport {
                TeachingDebugLogStore.append(
                    "editor=\(sessionID) split=\(trace.id) " + trace.events.joined(separator: " | "),
                    category: "NodeMarkdown.SplitStyle", force: true
                )
            }
        }

        private func finishSplitStyleTrace(id: UUID) {
            guard let trace = splitStyleTrace, trace.id == id else { return }
            for nodeID in [trace.original, trace.inserted] {
                guard let view = textViewsByNodeID[nodeID]?.value,
                      nodeIDByTextView[ObjectIdentifier(view)] == nodeID else { continue }
                recordSplitStyle(view, nodeID: nodeID, stage: "settled", detail: "")
                view.onSplitStyleDiagnostic = nil
            }
            splitStyleTrace = nil
        }

        /// 有界属性采样；字体差异可能来自合法行内样式，只作为线索，不自动纠正。
        private func recordFontDiagnostic(_ view: NodeMarkdownTextKit2TextView, nodeID: UUID, stage: String) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - fontDiagnosticWindow >= 60 {
                fontDiagnosticWindow = now
                fontDiagnosticCount = 0
            }
            guard fontDiagnosticCount < 32,
                  let row = state.row(for: nodeID), let node = state.node(at: row) else { return }
            let layout = localLayout(for: node, row: row)
            let expected = view.typingAttributes(for: layout, documentStyle: owner.documentStyle)[.font] as? NSFont
            func font(_ value: NSFont?) -> String {
                value.map { "\($0.fontName)@\($0.pointSize)" } ?? "nil"
            }
            let storage = view.nodeTextStorage
            var samples: [String] = []
            var mismatch = false
            // 首部/中部/尾部/光标附近，每段最多512 UTF16、最多四个属性run。
            let caret = min(max(0, view.selectedRange().location), max(0, storage.length - 1))
            let offsets = Set([0, storage.length / 2, max(0, storage.length - 512), caret]).sorted()
            for offset in offsets where offset < storage.length {
                var runs = 0
                storage.enumerateAttributes(in: NSRange(location: offset, length: min(512, storage.length - offset))) { attributes, range, stop in
                    let actual = attributes[.font] as? NSFont
                    let attachment = attributes[.attachment] != nil
                    if !attachment && (actual?.fontName != expected?.fontName || actual?.pointSize != expected?.pointSize) { mismatch = true }
                    samples.append("\(range.location):\(range.length)=\(font(actual)),attachment=\(attachment),baseline=\(String(describing: attributes[.baselineOffset]))")
                    runs += 1
                    if runs >= 4 { stop.pointee = true }
                }
            }
            let typing = view.typingAttributes[.font] as? NSFont
            let canonical = view.nodeMarkdownTypingAttributes[.font] as? NSFont
            let binding = nodeIDByTextView[ObjectIdentifier(view)]
            let signature = "configured=\(layout.lineStyle.roleStyle.fontName)@\(layout.lineStyle.roleStyle.fontSize) bold=\(layout.lineStyle.roleStyle.isBold) expected=\(font(expected)) typing=\(font(typing)) canonical=\(font(canonical)) viewFont=\(font(view.font)) bound=\(String(describing: binding)) runs=[\(samples.joined(separator: ";"))]"
            let suspicious = mismatch || typing?.fontName != expected?.fontName || typing?.pointSize != expected?.pointSize || binding != nodeID
            // 少量正常基线；异常不变时五秒一条，避免绘制/输入刷屏。
            guard suspicious || fontDiagnosticCount < 4 else { return }
            if let last = fontDiagnosticLast[nodeID], last.0 == signature, now - last.1 < 5 { return }
            if fontDiagnosticLast.count >= 128 { fontDiagnosticLast.removeAll(keepingCapacity: true) }
            fontDiagnosticLast[nodeID] = (signature, now)
            fontDiagnosticCount += 1
            TeachingDebugLogStore.append(
                "editor=\(sessionID) stage=\(stage) node=\(nodeID) row=\(row) level=\(node.level) suspicious=\(suspicious) active=\(activeNodeID == nodeID) responder=\(view.window?.firstResponder === view) marked=\(view.hasMarkedText()) chars=\(storage.length) styleRevision=\(documentStyleRevision) view=\(ObjectIdentifier(view)) frame=\(view.frame) bounds=\(view.bounds) \(signature)",
                category: "NodeMarkdown.FontMismatch", force: true
            )
        }

        /// 只在宽度失效、恢复和视口尺寸突变时采集；不触发布局或读取正文。
        private func recordFlickerContext(_ stage: String, details: String = "", stack: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - flickerWindow >= 60 {
                flickerWindow = now
                flickerCount = 0
            }
            guard flickerCount < 80 else {
                flickerSuppressed += 1
                return
            }
            flickerCount += 1
            flickerSequence += 1
            let scroll = tableView?.enclosingScrollView
            let vertical = scroll?.verticalScroller
            let anchor = pendingViewportAnchor.map {
                "node=\($0.nodeID) offset=\($0.offsetFromRowTop) fallback=\($0.fallbackOrigin)"
            } ?? "nil"
            let dimensions = "scrollFrame=\(String(describing: scroll?.frame)) scrollBounds=\(String(describing: scroll?.bounds)) clipFrame=\(String(describing: scroll?.contentView.frame)) clipBounds=\(String(describing: scroll?.contentView.bounds)) tableFrame=\(String(describing: tableView?.frame))"
            let scrollers = "style=\(scroll?.scrollerStyle.rawValue ?? -1) preferredStyle=\(NSScroller.preferredScrollerStyle.rawValue) autoHide=\(scroll?.autohidesScrollers ?? false) hasVertical=\(scroll?.hasVerticalScroller ?? false) verticalHidden=\(vertical?.isHidden ?? true) verticalFrame=\(String(describing: vertical?.frame)) knob=\(vertical?.knobProportion ?? -1) insets=\(String(describing: scroll?.contentInsets))"
            let context = "editor=\(sessionID) seq=\(flickerSequence) stage=\(stage) uptime=\(now) suppressed=\(flickerSuppressed) generation=\(exactLayoutGeneration) nodes=\(state.snapshot.nodes.count) ready=\(readyRowCount) rows=\(tableView?.numberOfRows ?? 0) measuredWidth=\(exactLayoutWidth) liveWidth=\(viewportLayoutWidth()) transition=\(viewportWidthTransitionPending) recovery=\(exactLayoutRecoveryScheduled) anchor=[\(anchor)] windowFrame=\(String(describing: tableView?.window?.frame)) liveResize=\(tableView?.inLiveResize ?? false)"
            flickerSuppressed = 0
            TeachingDebugLogStore.append("\(context) \(dimensions) \(scrollers) \(details)", category: "诊断·124·闪烁链路", force: true)
            if stack {
                TeachingDebugLogStore.append("editor=\(sessionID) seq=\(flickerSequence) stack=\(Thread.callStackSymbols.prefix(8).joined(separator: " | "))", category: "诊断·124·闪烁链路", force: true)
            }
        }

        func recordLayoutCrashContext(_ stage: String, details: String = "", stack: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            if let last = crashDiagnosticLast[stage], now - last < 1 {
                crashDiagnosticSuppressed += 1
                return
            }
            crashDiagnosticLast[stage] = now
            crashDiagnosticSequence &+= 1
            let scroll = tableView?.enclosingScrollView
            let window = tableView?.window
            let line = "editor=\(sessionID) seq=\(crashDiagnosticSequence) stage=\(stage) suppressed=\(crashDiagnosticSuppressed) generation=\(exactLayoutGeneration) structural=\(structuralEditInProgress) recovery=\(exactLayoutRecoveryScheduled) nodes=\(state.snapshot.nodes.count) ready=\(readyRowCount) tableRows=\(tableView?.numberOfRows ?? 0) layoutWidth=\(exactLayoutWidth) liveWidth=\(viewportLayoutWidth()) layoutScale=\(exactLayoutScale) liveScale=\(actualBackingScale()) window=\(window?.windowNumber ?? -1) screen=\(String(describing: window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")])) viewport=\(String(describing: scroll?.contentView.bounds)) tableFrame=\(String(describing: tableView?.frame)) \(details)"
            crashDiagnosticSuppressed = 0
            TeachingDebugLogStore.append(line, category: "NodeMarkdown.LayoutCrash", force: true)
            if stack {
                TeachingDebugLogStore.append("editor=\(sessionID) seq=\(crashDiagnosticSequence) stack=\(Thread.callStackSymbols.prefix(10).joined(separator: " | "))", category: "NodeMarkdown.LayoutCrash", force: true)
            }
        }

        private func beginDiagnostic123(inserted: [NodeMarkdownTextKit2Node], operation: String) {
            diagnostic123Operation = operation
            diagnostic123Token = UUID()
            diagnostic123Counts.removeAll(keepingCapacity: true)
            diagnostic123IDs = []
            let headings = inserted.enumerated().filter { $0.element.level == 3 }
            for (offset, node) in headings.prefix(8) {
                diagnostic123IDs.append(node.id)
                if offset + 1 < inserted.count { diagnostic123IDs.append(inserted[offset + 1].id) }
            }
            diagnostic123Until = ProcessInfo.processInfo.systemUptime + 120
            TeachingH3InsertDiagnostic123.record("op=\(operation) stage=同步目标 inserted=\(inserted.count) H3=\(headings.count) tracked=\(diagnostic123IDs.count) limitH3=8")
            for node in inserted.lazy.filter({ $0.level == 3 }).prefix(8) {
                TeachingH3InsertDiagnostic123.record("op=\(operation) stage=目标H3 node=\(node.id) sourceID=\(node.sourceID) level=\(node.level) chars=\(node.content.utf16.count)")
            }
        }

        private func diagnostic123Event(nodeID: UUID?, stage: String) {
            guard let nodeID, diagnostic123IDs.contains(nodeID),
                  ProcessInfo.processInfo.systemUptime < diagnostic123Until else { return }
            let key = "\(stage)/\(nodeID)"
            let count = diagnostic123Counts[key, default: 0]
            guard count < 2 else { return }
            diagnostic123Counts[key] = count + 1
            diagnostic123Snapshot(stage: stage, only: nodeID)
        }

        /// 只观察已有缓存与已有Cell；不创建Cell、不触发测量或布局、不移动视口。
        private func diagnostic123Snapshot(stage: String, only: UUID? = nil) {
            guard !diagnostic123IDs.isEmpty else { return }
            let width = viewportLayoutWidth()
            for id in diagnostic123IDs where only == nil || only == id {
                guard let row = state.row(for: id), let node = state.node(at: row) else {
                    TeachingH3InsertDiagnostic123.record("op=\(diagnostic123Operation) stage=\(stage) node=\(id) stateMissing=true")
                    continue
                }
                let geometry = exactGeometries[id]
                let valid = geometry?.key == exactLayoutKey(for: id, width: width)
                let tableRows = tableView?.numberOfRows ?? 0
                let cell = row < tableRows
                    ? tableView?.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeMarkdownProseMirrorCellView : nil
                let rowRect = row < tableRows ? tableView?.rect(ofRow: row) : nil
                let visible = rowRect.map { tableView?.visibleRect.intersects($0) == true } ?? false
                TeachingH3InsertDiagnostic123.record(
                    "op=\(diagnostic123Operation) stage=\(stage) node=\(id) row=\(row) level=\(node.level) chars=\(node.content.utf16.count) stateNodes=\(state.snapshot.nodes.count) ready=\(readyRowCount) tableRows=\(tableRows) cacheValid=\(valid) cachedHeight=\(String(describing: geometry?.height)) rowRect=\(String(describing: rowRect)) visible=\(visible) cell=\(cell != nil) cellNode=\(String(describing: cell?.nodeID)) hidden=\(String(describing: cell?.isHidden)) cellFrame=\(String(describing: cell?.frame)) textFrame=\(String(describing: cell?.textView.frame)) inset=\(String(describing: cell?.diagnosticTopInset)) renderedChars=\(String(describing: cell?.textView.string.utf16.count))"
                )
            }
        }

        private func fallBackToFullExternalReload() {
            captureViewportAnchor()
            commitActiveNode(reason: "就地同步回退")
            guard state.replace(text: owner.text, rowMetadata: owner.rowMetadata) else { return }
            editorUndoManager.removeAllActions()
            invalidateExactLayout()
            renderCache.removeAll()
            activeNodeID = nil
            baselineNode = nil
            tableView?.reloadData()
            scheduleExactLayout()
        }

        private func focus(nodeID: UUID, offset: Int) {
            guard let row = state.row(for: nodeID), let tableView else { return }
            pendingFocusNodeID = nodeID
            pendingFocusOffset = offset
            guard row < readyRowCount else {
                scheduleExactLayout()
                return
            }
            tableView.layoutSubtreeIfNeeded()
            let rowRect = tableView.rect(ofRow: row)
            let visibleRect = tableView.visibleRect
            if !visibleRect.intersects(rowRect)
                || (structuralEditInProgress && rowRect.height <= visibleRect.height && !visibleRect.contains(rowRect)) {
                tableView.scrollRowToVisible(row)
            }
            tableView.layoutSubtreeIfNeeded()
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? NodeMarkdownProseMirrorCellView {
                let textView = cell.textView
                guard textView.window?.makeFirstResponder(textView) == true,
                      textView.window?.firstResponder === textView,
                      nodeIDByTextView[ObjectIdentifier(textView)] == nodeID,
                      let node = state.node(at: row) else {
                    scheduleExactLayout()
                    return
                }

                // AppKit does not guarantee another textDidBeginEditing callback when
                // focus moves directly between row editors. Establish editing ownership
                // explicitly before setting the caret, so the complete trailing source
                // receives this Node's editing typography before the next keystroke.
                activateNode(
                    node: node,
                    row: row,
                    in: textView,
                    origin: "程序化焦点接管"
                )
                let sourceLength = (textView.nodeSourceTextSnapshot as NSString).length
                let selection = NSRange(location: min(max(0, offset), sourceLength), length: 0)
                textView.setSelectedRange(selection)
                pendingFocusNodeID = nil
                pendingFocusOffset = nil
                if structuralEditInProgress {
                    structuralEditInProgress = false
                    structuralViewportOrigin = nil
                    caretVisibilityWorkItem?.cancel()
                    scrollCaretIntoComfortZone(textView: textView, nodeID: nodeID,
                                               allowsActiveComposition: false, onlyIfOutsideViewport: false)
                } else {
                    scheduleCaretVisibility(textView: textView, nodeID: nodeID, onlyIfOutsideViewport: true)
                }
            }
        }

        /// 像文字处理器一样，让输入光标始终停留在上下边界内侧。
        /// 普通输入、软换行、拼音组合态和回车后的新Node共用这一条路径。
        private func scheduleCaretVisibility(
            textView: NodeMarkdownTextKit2TextView,
            nodeID: UUID,
            allowsActiveComposition: Bool = false,
            onlyIfOutsideViewport: Bool = false
        ) {
            caretVisibilityWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.scrollCaretIntoComfortZone(
                    textView: textView,
                    nodeID: nodeID,
                    allowsActiveComposition: allowsActiveComposition,
                    onlyIfOutsideViewport: onlyIfOutsideViewport
                )
            }
            caretVisibilityWorkItem = workItem
            if onlyIfOutsideViewport {
                DispatchQueue.main.async(execute: workItem)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: workItem)
            }
        }

        private func scrollCaretIntoComfortZone(
            textView: NodeMarkdownTextKit2TextView,
            nodeID: UUID,
            allowsActiveComposition: Bool,
            onlyIfOutsideViewport: Bool
        ) {
            guard textView.window?.firstResponder === textView,
                  nodeIDByTextView[ObjectIdentifier(textView)] == nodeID,
                  let row = state.row(for: nodeID),
                  row < readyRowCount,
                  let tableView,
                  let scrollView = tableView.enclosingScrollView else { return }

            let selection = textView.selectedRange()
            guard selection.length == 0 else { return }
            _ = allowsActiveComposition

            textView.suppressesAutomaticSelectionScrolling = false
            tableView.layoutSubtreeIfNeeded()
            let rowRect = tableView.rect(ofRow: row)
            let viewport = scrollView.contentView.bounds
            let comfortMargin = bottomPageMarginHeight
            var caretRect = rowRect
            let screenRect = textView.firstRect(forCharacterRange: selection, actualRange: nil)
            if !screenRect.isNull,
               screenRect.height > 0,
               let window = textView.window {
                let converted = tableView.convert(window.convertFromScreen(screenRect), from: nil)
                if converted.minY.isFinite, converted.maxY.isFinite,
                   converted.maxY > rowRect.minY, converted.minY < rowRect.maxY {
                    caretRect = converted
                }
            }
            if onlyIfOutsideViewport,
               caretRect.minY >= viewport.minY, caretRect.maxY <= viewport.maxY { return }

            let scrollDelta: CGFloat
            if caretRect.minY < viewport.minY + comfortMargin {
                scrollDelta = caretRect.minY - (viewport.minY + comfortMargin)
            } else if caretRect.maxY > viewport.maxY - comfortMargin {
                scrollDelta = caretRect.maxY - (viewport.maxY - comfortMargin)
            } else {
                return
            }
            guard abs(scrollDelta) > 0.5 else { return }

            var bounds = viewport
            bounds.origin.y += scrollDelta
            let target = scrollView.contentView.constrainBoundsRect(bounds).origin
            scrollView.contentView.setBoundsOrigin(target)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private func navigate(to row: Int, in scrollView: NSScrollView) {
            guard let tableView else { return }
            guard row < readyRowCount else {
                pendingNavigationRow = row
                scheduleExactLayout()
                return
            }
            pendingNavigationRow = nil
            tableView.scrollRowToVisible(row)
            tableView.layoutSubtreeIfNeeded()
            let rowRect = tableView.rect(ofRow: row)
            var bounds = scrollView.contentView.bounds
            bounds.origin.y = max(0, rowRect.minY - NodeMarkdownTextKit2NavigationPolicy.targetTopPadding)
            scrollView.contentView.setBoundsOrigin(scrollView.contentView.constrainBoundsRect(bounds).origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private func measure(
            textView: NodeMarkdownTextKit2TextView,
            nodeID: UUID,
            row: Int,
            transient: Bool = false
        ) {
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            defer {
                diagnostic114.recordDuration(
                    transient ? "编辑态瞬时测量" : "可见Node测量",
                    since: diagnosticStart,
                    details: "row=\(row)"
                )
            }
            guard state.row(for: nodeID) == row,
                  let node = state.node(at: row) else { return }
            let width = viewportLayoutWidth(fallback: textView.bounds.width)
            textView.nodeTextContainer.containerSize = NSSize(
                width: max(1, width - textView.textContainerInset.width * 2),
                height: .greatestFiniteMagnitude
            )
            guard let bounds = textView.exactNodeMarkdownVisualBounds() else { return }
            let contentHeight = ceil(max(0, bounds.maxY) + textView.textContainerInset.height)
            guard contentHeight.isFinite, contentHeight > 0 else { return }
            let previous = exactGeometries[nodeID]?.height
            let key = exactLayoutKey(for: nodeID, width: width)
            let layout = localLayout(for: node, row: row)
            let geometry = NodeMarkdownExactGeometry.block(
                key: key,
                contentHeight: contentHeight,
                spacingBefore: layout.spacingBefore,
                fragmentCount: textView.exactNodeMarkdownLayoutFragmentCount(),
                contentVisualBounds: bounds
            )
            exactGeometries[nodeID] = geometry
            synchronizeVisibleCellInset(nodeID: nodeID, row: row, inset: layout.spacingBefore)
            if !transient {
                renderCache.invalidate(nodeID: nodeID)
            }
            guard row < readyRowCount, previous == nil || abs(previous! - geometry.height) > 0.5 else { return }
            tableView?.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }

        private func scheduleTransientMeasurement(
            textView: NodeMarkdownTextKit2TextView,
            nodeID: UUID
        ) {
            transientMeasurementGeneration &+= 1
            let generation = transientMeasurementGeneration
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView,
                      self.transientMeasurementGeneration == generation,
                      self.nodeIDByTextView[ObjectIdentifier(textView)] == nodeID,
                      let row = self.state.row(for: nodeID) else { return }
                self.measure(
                    textView: textView,
                    nodeID: nodeID,
                    row: row,
                    transient: true
                )
                self.scheduleCaretVisibility(
                    textView: textView,
                    nodeID: nodeID,
                    allowsActiveComposition: true
                )
            }
        }

        private func exactLayoutKey(for nodeID: UUID, width: CGFloat) -> NodeMarkdownExactLayoutKey {
            let scale = actualBackingScale()
            return NodeMarkdownExactLayoutKey(
                documentID: state.documentID,
                nodeID: nodeID,
                nodeRevision: state.nodeRevision(for: nodeID),
                styleRevision: documentStyleRevision,
                widthPixels: Int((width * scale).rounded()),
                scaleMilli: Int((scale * 1_000).rounded())
            )
        }

        private func cacheKey(for nodeID: UUID, row: Int, width: CGFloat) -> NodeMarkdownTextKit2RenderCacheKey {
            let scale = actualBackingScale()
            return NodeMarkdownTextKit2RenderCacheKey(
                documentID: state.documentID,
                nodeID: nodeID,
                nodeRevision: state.nodeRevision(for: nodeID),
                styleRevision: documentStyleRevision,
                visualRevision: presentationRevision(for: nodeID, row: row),
                width: Int((width * scale).rounded()),
                scaleMilli: Int((scale * 1_000).rounded())
            )
        }

        private func actualBackingScale() -> CGFloat {
            guard let tableView else { return 1 }
            let converted = tableView.convertToBacking(NSSize(width: 1, height: 1)).width
            return converted.isFinite && converted > 0 ? converted : 1
        }

        /// One width authority for measurement, cache keys and live TextKit containers.
        /// Overlay scrollers do not subtract from this viewport, and NSTableView's own
        /// document-frame adjustments are deliberately excluded.
        private func viewportLayoutWidth(fallback: CGFloat = 1) -> CGFloat {
            let width = tableView?.enclosingScrollView?.contentView.bounds.width ?? fallback
            return width.isFinite && width > 0 ? width : max(1, fallback)
        }

        private func presentationRevision(for nodeID: UUID, row: Int) -> UInt64 {
            var hasher = Hasher()
            hasher.combine(owner.searchQuery)
            let isSearchTarget = owner.activeRowIndex == row
            hasher.combine(isSearchTarget)
            if isSearchTarget { hasher.combine(owner.activeMatchLocationInRow) }
            hasher.combine(owner.editingRowIndex == row)
            hasher.combine(activeNodeID == nodeID)
            return UInt64(bitPattern: Int64(hasher.finalize()))
        }

        private func renderRecord(
            for node: NodeMarkdownTextKit2Node,
            row: Int,
            width: CGFloat
        ) -> NodeMarkdownBlockRenderRecord? {
            let key = cacheKey(for: node.id, row: row, width: width)
            if let cached = renderCache[key], cached.node == node, cached.row == row {
                diagnostic114.recordCount("渲染缓存命中")
                return cached
            }
            guard let geometry = exactGeometries[node.id],
                  geometry.key == exactLayoutKey(for: node.id, width: width) else {
                diagnostic114.recordCount("渲染缓存缺失几何")
                return nil
            }
            diagnostic114.recordCount("渲染缓存重建")
            let record = NodeMarkdownBlockRenderRecord(
                key: key,
                node: node,
                row: row,
                layout: localLayout(for: node, row: row),
                height: geometry.height,
                isMeasured: true
            )
            renderCache[key] = record
            return record
        }

        private func refreshRows(_ rows: Set<Int>) {
            guard let tableView else { return }
            guard activeNodeID == nil else { return }
            let valid = IndexSet(rows.filter { state.snapshot.nodes.indices.contains($0) })
            guard !valid.isEmpty else { return }
            tableView.reloadData(forRowIndexes: valid, columnIndexes: IndexSet(integer: 0))
        }

        private func refreshVisibleNodesForStateOnly() {
            guard let tableView else { return }
            // NSTableView may terminate its field editor even when a different visible row
            // is reloaded. While a Node owns focus, all other Node views stay immutable.
            guard activeNodeID == nil else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            if visible.location != NSNotFound {
                let rows = IndexSet(integersIn: visible.location..<NSMaxRange(visible))
                guard !rows.isEmpty else { return }
                tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
            }
        }

        private func prepareForViewportWidthChange(to width: CGFloat) {
            guard width.isFinite, width > 0 else { return }
            let scale = actualBackingScale()
            let oldPixels = Int((exactLayoutWidth * exactLayoutScale).rounded())
            let newPixels = Int((width * scale).rounded())
            let oldScaleMilli = Int((exactLayoutScale * 1_000).rounded())
            let newScaleMilli = Int((scale * 1_000).rounded())
            guard oldPixels != newPixels || oldScaleMilli != newScaleMilli else { return }
            diagnostic114.recordCount("宽度全文重排次数")

            recordFlickerContext("宽度失效前", details: "requestedWidth=\(width)", stack: true)
            recordLayoutCrashContext("宽度变化", details: "requestedWidth=\(width)")
            captureViewportAnchor()
            cancelExactLayout()
            exactLayoutWidth = width
            exactLayoutScale = scale
            exactGeometries.removeAll(keepingCapacity: true)
            renderCache.removeAll()
            readyRowCount = 0
            initialViewportIsReady = false
            viewportWidthTransitionPending = true
            recordFlickerContext("宽度缓存清空后")
        }

        private func handleViewportWidthChange() {
            guard let tableView else { return }
            let width = viewportLayoutWidth()
            guard width > 0 else { return }
            if !viewportWidthTransitionPending {
                let scale = actualBackingScale()
                let oldPixels = Int((exactLayoutWidth * exactLayoutScale).rounded())
                let newPixels = Int((width * scale).rounded())
                let oldScaleMilli = Int((exactLayoutScale * 1_000).rounded())
                let newScaleMilli = Int((scale * 1_000).rounded())
                if oldPixels == newPixels, oldScaleMilli == newScaleMilli {
                    scheduleExactLayout()
                    return
                }
                prepareForViewportWidthChange(to: width)
            }
            viewportWidthTransitionPending = false
            recordFlickerContext("宽度重载前")
            tableView.reloadData()
            recordFlickerContext("宽度重载后")
            scheduleExactLayout()
        }

        private func requestExactLayoutRecovery() {
            guard !exactLayoutRecoveryScheduled else { return }
            diagnostic114.recordCount("布局恢复次数")
            exactLayoutRecoveryScheduled = true
            recordFlickerContext("恢复排队", stack: true)
            recordLayoutCrashContext("恢复已排队")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.exactLayoutRecoveryScheduled = false
                guard let tableView = self.tableView else { return }
                let width = self.viewportLayoutWidth()
                guard width > 0 else { return }
                self.recordLayoutCrashContext("恢复开始")
                self.cancelExactLayout()
                self.exactLayoutWidth = width
                self.exactLayoutScale = self.actualBackingScale()
                self.exactGeometries.removeAll(keepingCapacity: true)
                self.renderCache.removeAll()
                self.readyRowCount = 0
                self.initialViewportIsReady = false
                self.viewportWidthTransitionPending = false
                tableView.reloadData()
                self.scheduleExactLayout()
                self.recordLayoutCrashContext("恢复返回")
                self.recordFlickerContext("恢复重载返回")
            }
        }

        private func consume(result: NodeMarkdownTransactionResult, refresh: Bool) {
            for id in result.impact.deletedNodeIDs {
                renderCache.invalidate(nodeID: id)
                exactGeometries[id] = nil
            }
            if result.impact.isStructural {
                cancelExactLayout()
                let livingIDs = Set(state.snapshot.nodes.map(\.id))
                renderCache.retain(nodeIDs: livingIDs)
                exactGeometries = exactGeometries.filter { livingIDs.contains($0.key) }
                for id in result.impact.layoutNodeIDs {
                    guard let row = state.row(for: id) else { continue }
                    installExactStaticGeometry(at: row)
                }
                recomputeReadyPrefix()
                tableView?.noteNumberOfRowsChanged()
                scheduleExactLayout()
            } else {
                for id in result.impact.layoutNodeIDs where id != activeNodeID {
                    guard let row = state.row(for: id) else { continue }
                    installExactStaticGeometry(at: row)
                }
            }
            if refresh, activeNodeID == nil {
                let rows = Set(result.impact.layoutNodeIDs.compactMap { state.row(for: $0) })
                refreshRows(rows)
            }
        }

        /// 在宽度重排之前记录实际 ClipView 变化，保留触发通知的调用栈。
        private func traceViewportWidthChange(in scroll: NSScrollView) {
            let clip = scroll.contentView.bounds
            let scroller = scroll.verticalScroller
            let current = ViewportWidthSample(
                outerWidth: scroll.bounds.width,
                clipWidth: clip.width,
                clipHeight: clip.height,
                documentHeight: scroll.documentView?.frame.height ?? 0,
                scrollerStyle: scroll.scrollerStyle,
                scrollerHidden: scroller?.isHidden,
                scrollerWidth: scroller?.frame.width
            )
            let previous = previousWidthSample
            previousWidthSample = current
            guard let previous,
                  abs(current.clipWidth - previous.clipWidth) >= 0.5,
                  abs(current.outerWidth - previous.outerWidth) < 0.5,
                  !scroll.inLiveResize else { return }

            let narrowed = current.clipWidth < previous.clipWidth
            let now = ProcessInfo.processInfo.systemUptime
            if let last = lastWidthTrace[narrowed], now - last < 30 { return }
            lastWidthTrace[narrowed] = now
            widthTraceSequence += 1
            let trace = "editor=\(sessionID) trace=\(widthTraceSequence)"
            let dimensions = "outerWidth=\(current.outerWidth) clipWidth=\(previous.clipWidth)→\(current.clipWidth) clipHeight=\(previous.clipHeight)→\(current.clipHeight) documentHeight=\(previous.documentHeight)→\(current.documentHeight)"
            let vertical = "style=\(previous.scrollerStyle.rawValue)→\(current.scrollerStyle.rawValue) preferredStyle=\(NSScroller.preferredScrollerStyle.rawValue) autoHide=\(scroll.autohidesScrollers) hasVertical=\(scroll.hasVerticalScroller) hidden=\(String(describing: previous.scrollerHidden))→\(String(describing: current.scrollerHidden)) scrollerWidth=\(String(describing: previous.scrollerWidth))→\(String(describing: current.scrollerWidth))"
            let category = "NodeMarkdown.ViewportWidthSource"
            TeachingDebugLogStore.append(
                "\(trace) \(dimensions) \(vertical) window=\(scroll.window?.windowNumber ?? -1) generation=\(exactLayoutGeneration) ready=\(readyRowCount)",
                category: category, force: true
            )
            let frames = Array(Thread.callStackSymbols.prefix(36))
            for start in stride(from: 0, to: frames.count, by: 4) {
                let end = min(start + 4, frames.count)
                let chunk = frames[start..<end].map { String($0.prefix(700)) }.joined(separator: " | ")
                TeachingDebugLogStore.append(
                    "\(trace) frames=\(start)..<\(end) \(chunk)",
                    category: category, force: true
                )
            }
        }

        private func viewportDidChange() {
            let start = NodeMarkdownDiagnostic114.now()
            if let scroll = tableView?.enclosingScrollView {
                traceViewportWidthChange(in: scroll)
                let viewport = scroll.contentView.bounds
                if let previous = lastDiagnosticViewport,
                   previous.size != viewport.size || abs(previous.minY - viewport.minY) > max(1, viewport.height) {
                    recordFlickerContext("视口突变", details: "previous=\(previous)")
                }
                lastDiagnosticViewport = viewport
            }
            diagnostic114.recordCount("视口变化次数")
            scheduleExactLayout()
            diagnostic114.recordDuration("滚动视口回调", since: start)
            diagnostic114.flushIfNeeded(reason: "滚动", readyRows: readyRowCount)
        }

        private func matchesCurrentDocument(
            text: String,
            rowMetadata: [NodeMarkdownTextKitRowMetadata]
        ) -> Bool {
            let snapshot = state.snapshot
            return snapshot.plainText == text && snapshot.rowMetadata == rowMetadata
        }

        private func captureViewportAnchor() {
            guard pendingViewportAnchor == nil else { return }
            pendingViewportAnchor = viewportAnchor()
        }

        private func viewportAnchor(excluding removedRows: IndexSet = []) -> ViewportAnchor? {
            guard let tableView,
                  let scrollView = tableView.enclosingScrollView else { return nil }
            let visibleRect = scrollView.contentView.bounds
            let visibleRows = tableView.rows(in: visibleRect)
            guard visibleRows.location != NSNotFound,
                  visibleRows.location < readyRowCount else { return nil }
            let first = visibleRows.location
            let row = (first..<readyRowCount).first { !removedRows.contains($0) }
                ?? (0..<first).last { !removedRows.contains($0) }
            guard let row, let node = state.node(at: row) else { return nil }
            let rowRect = tableView.rect(ofRow: row)
            return ViewportAnchor(
                nodeID: node.id,
                offsetFromRowTop: row == first ? visibleRect.minY - rowRect.minY : 0,
                fallbackOrigin: visibleRect.origin
            )
        }

        private func restoreViewport(anchor: ViewportAnchor?, fallback: NSPoint?) {
            guard let tableView, let scrollView = tableView.enclosingScrollView,
                  var origin = anchor?.fallbackOrigin ?? fallback else { return }
            if let anchor, let row = state.row(for: anchor.nodeID), row < readyRowCount {
                origin.y = tableView.rect(ofRow: row).minY + anchor.offsetFromRowTop
            }
            let clip = scrollView.contentView
            var bounds = clip.bounds
            bounds.origin = origin
            let target = clip.constrainBoundsRect(bounds).origin
            guard target != clip.bounds.origin else { return }
            clip.setBoundsOrigin(target)
            scrollView.reflectScrolledClipView(clip)
        }

        private func restorePendingViewportAnchorIfPossible() {
            guard let anchor = pendingViewportAnchor,
                  let tableView,
                  let scrollView = tableView.enclosingScrollView else { return }
            var requestedOrigin = anchor.fallbackOrigin
            if let row = state.row(for: anchor.nodeID) {
                guard row < readyRowCount else { return }
                requestedOrigin.y = tableView.rect(ofRow: row).minY + anchor.offsetFromRowTop
            } else {
                guard readyRowCount == state.snapshot.nodes.count else { return }
            }
            recordFlickerContext("锚点恢复前", details: "requested=\(requestedOrigin)")
            var bounds = scrollView.contentView.bounds
            bounds.origin = requestedOrigin
            scrollView.contentView.setBoundsOrigin(
                scrollView.contentView.constrainBoundsRect(bounds).origin
            )
            scrollView.reflectScrolledClipView(scrollView.contentView)
            pendingViewportAnchor = nil
            recordFlickerContext("锚点恢复后", details: "requested=\(requestedOrigin)")
        }

        private func invalidateExactLayout(startingAt row: Int = 0) {
            diagnostic114.recordCount("布局失效次数")
            cancelExactLayout()
            let start = max(0, min(row, state.snapshot.nodes.count))
            if start == 0 {
                exactGeometries.removeAll(keepingCapacity: true)
                initialViewportIsReady = false
            } else {
                for node in state.snapshot.nodes[start...] { exactGeometries[node.id] = nil }
            }
            readyRowCount = min(readyRowCount, start)
            tableView?.noteNumberOfRowsChanged()
        }

        private func cancelExactLayout() {
            if exactLayoutTask != nil {
                diagnostic114.recordCount("布局任务取消次数")
            }
            exactLayoutTask?.cancel()
            exactLayoutTask = nil
            exactLayoutGeneration &+= 1
        }

        private func scheduleExactLayout() {
            guard exactLayoutTask == nil else { return }
            guard let tableView,
                  viewportLayoutWidth() > 0,
                  (tableView.enclosingScrollView?.contentView.bounds.height ?? 0) > 0 else {
                return
            }
            guard readyRowCount < state.snapshot.nodes.count else { return }
            exactLayoutWidth = viewportLayoutWidth()
            exactLayoutScale = actualBackingScale()
            exactLayoutGeneration &+= 1
            let generation = exactLayoutGeneration
            exactLayoutTask = Task { [weak self] in
                guard let self else { return }
                await self.buildExactLayout(generation: generation)
            }
        }

        private func installExactStaticGeometry(at row: Int, notifyTable: Bool = true) {
            guard let tableView, let node = state.node(at: row) else { return }
            let width = viewportLayoutWidth()
            let key = exactLayoutKey(for: node.id, width: width)
            guard let geometry = exactLayoutEngine.measure(
                key: key,
                documentRow: row,
                node: node,
                layout: localLayout(for: node, row: row),
                width: width,
                documentStyle: owner.documentStyle,
                baseDirectoryURL: owner.workingDirectoryURL,
                diagnostic114: diagnostic114
            ) else { return }
            let oldHeight = exactGeometries[node.id]?.height
            exactGeometries[node.id] = geometry
            synchronizeVisibleCellInset(
                nodeID: node.id,
                row: row,
                inset: localLayout(for: node, row: row).spacingBefore
            )
            renderCache.invalidate(nodeID: node.id)
            if notifyTable,
               row < readyRowCount,
               oldHeight == nil || abs(oldHeight! - geometry.height) > 0.5 {
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
            }
        }

        /// Geometry includes spacingBefore; the existing cell must reserve that
        /// same amount before its height changes, without replacing its editor.
        private func synchronizeVisibleCellInset(nodeID: UUID, row: Int, inset: CGFloat) {
            guard let tableView,
                  row >= 0, row < tableView.numberOfRows,
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeMarkdownProseMirrorCellView,
                  cell.nodeID == nodeID else { return }
            cell.setContentTopInset(inset)
        }

        private func recomputeReadyPrefix() {
            guard tableView != nil else {
                readyRowCount = 0
                return
            }
            let width = viewportLayoutWidth()
            var count = 0
            for node in state.snapshot.nodes {
                guard let geometry = exactGeometries[node.id],
                      geometry.key == exactLayoutKey(for: node.id, width: width) else { break }
                count += 1
            }
            readyRowCount = count
            initialViewportIsReady = count > 0
        }

        private func fulfillPendingNavigationIfPossible() {
            guard let row = pendingNavigationRow,
                  row < readyRowCount,
                  let scroll = tableView?.enclosingScrollView else { return }
            navigate(to: row, in: scroll)
        }

        private func fulfillPendingFocusIfPossible() {
            guard let nodeID = pendingFocusNodeID,
                  let row = state.row(for: nodeID),
                  row < readyRowCount else { return }
            focus(nodeID: nodeID, offset: pendingFocusOffset ?? 0)
        }

        private func publishReadyRows(_ count: Int, in tableView: NSTableView) {
            let previousReady = readyRowCount
            // The previous trailing spacer may now occupy the first appended node's row.
            // Row-count notification alone retains NSTableView's cached 15pt height/view.
            let reusedSpacer = previousReady < count && tableView.numberOfRows > previousReady
            readyRowCount = count
            initialViewportIsReady = true
            let rowCountStart = NodeMarkdownDiagnostic114.now()
            tableView.noteNumberOfRowsChanged()
            diagnostic114.recordDuration("布局发布通知行数", since: rowCountStart)
            if reusedSpacer {
                let rows = IndexSet(integer: previousReady)
                let spacerStart = NodeMarkdownDiagnostic114.now()
                tableView.noteHeightOfRows(withIndexesChanged: rows)
                tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
                diagnostic114.recordDuration("布局发布刷新占位行", since: spacerStart)
            }
        }

        private func buildExactLayout(generation: UInt64) async {
            guard let tableView else { return }
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            defer {
                diagnostic114.recordDuration(
                    "精确布局墙钟（含让步）",
                    since: diagnosticStart,
                    slowThresholdMilliseconds: .infinity
                )
                if generation == exactLayoutGeneration {
                    diagnostic114.flushIfNeeded(reason: "布局任务结束", readyRows: readyRowCount, force: true)
                }
            }
            let width = exactLayoutWidth
            let viewportHeight = tableView.enclosingScrollView?.contentView.bounds.height ?? 0
            var accumulatedHeight: CGFloat = 0
            var unpublishedStart = readyRowCount
            var row = readyRowCount
            while row < state.snapshot.nodes.count, !Task.isCancelled, generation == exactLayoutGeneration {
                let mainWorkStart = NodeMarkdownDiagnostic114.now()
                guard let node = state.node(at: row) else { break }
                let key = exactLayoutKey(for: node.id, width: width)
                let layout = localLayout(for: node, row: row)
                let nodeMeasureStart = NodeMarkdownDiagnostic114.now()
                guard let geometry = exactLayoutEngine.measure(
                    key: key,
                    documentRow: row,
                    node: node,
                    layout: layout,
                    width: width,
                    documentStyle: owner.documentStyle,
                    baseDirectoryURL: owner.workingDirectoryURL,
                    diagnostic114: diagnostic114
                ) else { break }
                diagnostic114.recordDuration(
                    "精确布局单Node",
                    since: nodeMeasureStart,
                    details: "row=\(row) nodeUTF16=\(node.content.utf16.count) fragments=\(geometry.fragmentCount)"
                )
                diagnostic114.recordCount("精确布局Node数")
                exactGeometries[node.id] = geometry
                accumulatedHeight += geometry.height
                row += 1

                let completedDocument = row == state.snapshot.nodes.count
                let completedInitialViewport = !initialViewportIsReady
                    && (accumulatedHeight >= viewportHeight || completedDocument)
                let completedBatch = initialViewportIsReady && row - unpublishedStart >= 12
                let published = completedInitialViewport || completedBatch || completedDocument
                if published {
                    let publishStart = NodeMarkdownDiagnostic114.now()
                    recordLayoutCrashContext("布局发布前", details: "taskGeneration=\(generation) measuredRow=\(row)")
                    publishReadyRows(row, in: tableView)
                    restorePendingViewportAnchorIfPossible()
                    fulfillPendingNavigationIfPossible()
                    fulfillPendingFocusIfPossible()
                    recordLayoutCrashContext("布局发布后", details: "taskGeneration=\(generation) measuredRow=\(row)")
                    unpublishedStart = row
                    diagnostic114.recordDuration("布局批次发布", since: publishStart)
                    if completedInitialViewport {
                        diagnostic114.recordDuration(
                            "布局启动至首屏（含让步）",
                            since: diagnosticStart,
                            slowThresholdMilliseconds: .infinity
                        )
                    }
                    diagnostic114.recordCount("布局批次数")
                }
                diagnostic114.recordDuration(
                    "布局单步主线程",
                    since: mainWorkStart,
                    slowThresholdMilliseconds: 16,
                    details: "row=\(row - 1) published=\(published)"
                )
                if published {
                    diagnostic114.flushIfNeeded(
                        reason: completedDocument ? "全文布局完成" : (completedInitialViewport ? "首屏就绪" : "布局批次"),
                        readyRows: readyRowCount,
                        force: completedInitialViewport || completedDocument
                    )
                }
                await Task.yield()
            }
            if generation == exactLayoutGeneration {
                if readyRowCount < row {
                    recordLayoutCrashContext("布局发布前", details: "taskGeneration=\(generation) measuredRow=\(row)")
                    publishReadyRows(row, in: tableView)
                    restorePendingViewportAnchorIfPossible()
                    fulfillPendingNavigationIfPossible()
                    fulfillPendingFocusIfPossible()
                    recordLayoutCrashContext("布局发布后", details: "taskGeneration=\(generation) measuredRow=\(row)")
                }
                exactLayoutTask = nil
            }
        }

        private func schedulePublish() {
            publishWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.publishNow() }
            publishWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        }

        private func publishNow(structuralResult: NodeMarkdownTransactionResult? = nil) {
            let diagnosticStart = NodeMarkdownDiagnostic114.now()
            defer {
                diagnostic114.recordDuration("发布文档快照", since: diagnosticStart, slowThresholdMilliseconds: 8)
                diagnostic114.flushIfNeeded(reason: "发布快照", readyRows: readyRowCount)
            }
            cancelPendingPublish()
            let pendingDraft = pendingBaselineDraft
            pendingBaselineDraft = nil
            if let result = structuralResult, result.structural,
               result.revisionAfter == state.revision,
               let baseline = structuralBaseline,
               baseline.revision == result.revisionBefore
                   || pendingDraft.map({ $0.revision == result.revisionBefore && result.affectedNodeIDs.contains($0.id) }) == true,
               baseline.token == owner.structuralBaseline?(),
               let onStructuralDelta = owner.onStructuralDelta {
                let delta = state.structuralDelta(for: result, baseline: baseline.token, oldCount: baseline.count)
                if let token = onStructuralDelta(delta) {
                    structuralBaseline = (token, state.revision, state.nodes.count)
                    return
                }
            }
            structuralBaseline = nil
            let snapshot = state.snapshot
            if let onDocumentSnapshot = owner.onDocumentSnapshot {
                let projectionStart = NodeMarkdownDiagnostic114.now()
                let publishedSnapshot = NodeMarkdownLegacyDocumentSnapshot(
                    sessionID: sessionID,
                    revision: snapshot.revision,
                    rows: snapshot.nodes.map(\.legacySnapshotRow)
                )
                diagnostic114.recordDuration("快照构建全部行", since: projectionStart)
                let callbackStart = NodeMarkdownDiagnostic114.now()
                onDocumentSnapshot(publishedSnapshot)
                if let token = owner.structuralBaseline?() {
                    structuralBaseline = (token, snapshot.revision, snapshot.nodes.count)
                }
                diagnostic114.recordDuration("快照提交外层", since: callbackStart)
            } else {
                publishProjectionFallback()
            }
        }

        private func publishProjectionFallback() {
            let snapshot = state.snapshot
            if let onTextChangeWithRowMetadata = owner.onTextChangeWithRowMetadata {
                onTextChangeWithRowMetadata(snapshot.plainText, snapshot.rowMetadata)
            } else {
                owner.text = snapshot.plainText
                owner.onTextChange?(snapshot.plainText)
            }
        }

        private func installDraftController(_ controller: NodeMarkdownLegacyDraftCommitController?) {
            controller?.install(
                commit: { [weak self] in
                    self?.flushActiveNodeForSave()
                },
                focusRowEnd: { [weak self] row in
                    guard let self, let node = self.state.node(at: row) else { return }
                    self.focus(nodeID: node.id, offset: node.content.utf16.count)
                }
            )
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            editorUndoManager
        }

        private func registerStructuralUndo(from textView: NSTextView?) {
            let undoManager = editorUndoManager
            textView?.breakUndoCoalescing()
            lastNativeEditNodeID = nil
            undoManager.registerUndo(withTarget: self) { target in
                target.performStructuralUndo(using: undoManager)
            }
        }

        private func performStructuralUndo(using undoManager: UndoManager?) {
            guard applyHistoryChange(redo: false) else { return }
            undoManager?.registerUndo(withTarget: self) { target in
                target.performStructuralRedo(using: undoManager)
            }
        }

        private func performStructuralRedo(using undoManager: UndoManager?) {
            guard applyHistoryChange(redo: true) else { return }
            undoManager?.registerUndo(withTarget: self) { target in
                target.performStructuralUndo(using: undoManager)
            }
        }

        @discardableResult
        private func applyHistoryChange(redo: Bool) -> Bool {
            guard !structuralEditInProgress,
                  redo ? state.canRedo : state.canUndo else { return false }
            let oldIDs = state.snapshot.nodes.map(\.id)
            // End the current field editor before replacing table rows. Otherwise
            // its stale source projection can conceal (or overwrite) restored text.
            if let nodeID = activeNodeID,
               let textView = textViewsByNodeID[nodeID]?.value {
                guard beginStructuralEdit(nodeID: nodeID, textView: textView) else { return false }
            } else {
                structuralEditInProgress = true
                structuralEditGeneration &+= 1
                structuralViewportOrigin = tableView?.enclosingScrollView?.contentView.bounds.origin
            }
            guard let result = redo ? state.redo() : state.undo() else {
                cancelStructuralEdit()
                return false
            }
            let newIDs = state.snapshot.nodes.map(\.id)
            let oldSet = Set(oldIDs)
            let newSet = Set(newIDs)
            let removed = IndexSet(oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) })
            let inserted = IndexSet(newIDs.indices.filter { !oldSet.contains(newIDs[$0]) })
            let affectedRows = IndexSet(result.impact.layoutNodeIDs.compactMap { state.row(for: $0) })
            let selection = result.mappedSelection
            let targetID = selection?.anchor.nodeID
                ?? affectedRows.first.flatMap { state.node(at: $0)?.id }
                ?? newIDs.first
            guard let targetID, let targetRow = state.row(for: targetID) else {
                cancelStructuralEdit()
                return false
            }
            finishStructuralEdit(
                result: result,
                targetNodeID: targetID,
                targetRow: targetRow,
                targetOffset: selection.map { max($0.anchor.utf16Offset, $0.head.utf16Offset) } ?? 0,
                insertedRows: inserted,
                removedRows: removed,
                rowsToReload: affectedRows
            )
            // Restore focus immediately when the affected row is already visible.
            // finishStructuralEdit also retries after AppKit completes row updates.
            fulfillPendingFocusIfPossible()
            if let selection,
               selection.anchor.nodeID == selection.head.nodeID,
               let textView = textViewsByNodeID[targetID]?.value {
                let end = max(selection.anchor.utf16Offset, selection.head.utf16Offset)
                let range = NSRange(location: end, length: 0)
                if range.exact(toLength: textView.nodeSourceTextSnapshot.utf16.count) != nil {
                    textView.setSelectedRange(range)
                }
                textView.needsLayout = true
                textView.setNeedsDisplay(textView.bounds)
            }
            return true
        }

        private func reportFocus(textView: NSTextView, row: Int) {
            let selection = textView.selectedRange()
            owner.onFocusLocationChange?(
                NodeMarkdownTextFocusLocation(rowIndex: row, location: selection.location, length: selection.length, column: selection.location)
            )
        }

        private func draft(for node: NodeMarkdownTextKit2Node) -> NodeMarkdownLegacyEditingNodeDraft {
            NodeMarkdownLegacyEditingNodeDraft(
                nodeID: node.id.uuidString,
                level: node.level,
                content: node.content,
                sourceID: node.sourceID,
                sourceFile: node.sourceFile
            )
        }

        private func pruneDeadTextViews() {
            textViewsByNodeID = textViewsByNodeID.filter { $0.value.value != nil }
            let living = Set(textViewsByNodeID.values.compactMap { $0.value }.map(ObjectIdentifier.init))
            nodeIDByTextView = nodeIDByTextView.filter { living.contains($0.key) }
        }

        private func short(_ id: UUID?) -> String {
            id.map { String($0.uuidString.prefix(8)) } ?? "nil"
        }

        private func containsImageSource(_ text: String) -> Bool {
            text.contains("![") || text.contains("🌼[图片]") || text.contains("{图片}")
        }
    }
}

private struct VisualState: Equatable {
    let styleIdentity: NodeMarkdownDocumentStyleRecord
    let activeRow: Int?
    let match: Int?
    let editingRow: Int?
    let query: NodeMarkdownEditorSearch

    init(owner: NodeMarkdownProseMirrorRepresentable) {
        styleIdentity = owner.documentStyle.renderIdentity
        activeRow = owner.activeRowIndex
        match = owner.activeMatchLocationInRow
        editingRow = owner.editingRowIndex
        query = owner.searchQuery
    }
}

struct NodeMarkdownExternalRowDelta {
    let removedRows: IndexSet
    let insertedRows: IndexSet
    let targetReadyCount: Int
    let steps: [NodeMarkdownTransactionStep]

    init?(current: [NodeMarkdownTextKit2Node], target: [NodeMarkdownTextKit2Node], readyCount: Int) {
        let currentIDs = Set(current.map(\.id))
        let targetIDs = Set(target.map(\.id))
        guard currentIDs.count == current.count, targetIDs.count == target.count else { return nil }
        let survivors = current.filter { targetIDs.contains($0.id) }
        guard !survivors.isEmpty, survivors == target.filter({ currentIDs.contains($0.id) }) else { return nil }
        let removed = IndexSet(current.indices.filter { !targetIDs.contains(current[$0].id) })
        let inserted = IndexSet(target.indices.filter { !currentIDs.contains(target[$0].id) })
        let publishedIDs = Set(current.prefix(readyCount).map(\.id))
        let firstUnpublished = target.firstIndex { currentIDs.contains($0.id) && !publishedIDs.contains($0.id) }
        let lastPublished = target.lastIndex { publishedIDs.contains($0.id) }
        targetReadyCount = min(firstUnpublished ?? target.count, lastPublished.map { $0 + 1 } ?? 0)
        removedRows = removed
        insertedRows = inserted
        steps = removed.rangeView.map { .deleteNodes(nodeIDs: current[$0].map(\.id)) }
            + inserted.rangeView.map { .insertNodes(row: $0.lowerBound, nodes: Array(target[$0])) }
    }
}

private struct ViewportAnchor {
    let nodeID: UUID
    let offsetFromRowTop: CGFloat
    let fallbackOrigin: NSPoint
}

private struct NodeMarkdownBlockRenderRecord {
    let key: NodeMarkdownTextKit2RenderCacheKey
    let node: NodeMarkdownTextKit2Node
    let row: Int
    let layout: NodeMarkdownTextKit2RowLayout
    let height: CGFloat
    let isMeasured: Bool
}

private final class NodeMarkdownProseMirrorTableView: NSTableView {
    var onWidthWillChange: ((CGFloat) -> Void)?
    var onWidthChange: (() -> Void)?
    private var lastReportedWidth: CGFloat = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        enclosingScrollView?.contentView.postsBoundsChangedNotifications = true
        DispatchQueue.main.async { [weak self] in self?.reportViewportWidthIfNeeded() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        var constrainedSize = newSize
        if let viewportWidth = stableViewportWidth(), viewportWidth > 0 {
            constrainedSize.width = viewportWidth
        }
        super.setFrameSize(constrainedSize)
        synchronizeColumnWidth(to: constrainedSize.width)
        reportViewportWidthIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reportViewportWidthIfNeeded(force: true)
    }

    private func stableViewportWidth() -> CGFloat? {
        guard let width = enclosingScrollView?.contentView.bounds.width,
              width.isFinite,
              width > 0 else { return nil }
        return width
    }

    /// NSTableView 的 column autoresizing 并不总是把单列可靠地撑满 table 宽度，
    /// 一旦 column 比 table 窄，cell/textView 的实际宽度就会比测量用的 viewport
    /// 宽度小，进而让换行边界分叉。这里显式同步，保证渲染与测量用同一个宽度。
    private func synchronizeColumnWidth(to width: CGFloat) {
        guard width.isFinite, width > 0, let column = tableColumns.first else { return }
        if abs(column.width - width) > 0.5 {
            column.width = width
        }
    }

    private func reportViewportWidthIfNeeded(force: Bool = false) {
        guard let width = stableViewportWidth() else { return }
        let changed = force || abs(width - lastReportedWidth) > 0.5
        guard changed else { return }
        lastReportedWidth = width
        onWidthWillChange?(width)
        DispatchQueue.main.async { [weak self] in self?.onWidthChange?() }
    }
}

final class NodeMarkdownProseMirrorContainerView: NSView {
    let scrollView: NSScrollView
    private let bottomFrameView = NSView()

    init(scrollView: NSScrollView, bottomFrameHeight: CGFloat) {
        self.scrollView = scrollView
        super.init(frame: .zero)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        bottomFrameView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        addSubview(bottomFrameView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomFrameView.topAnchor),
            bottomFrameView.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomFrameView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomFrameView.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomFrameView.heightAnchor.constraint(equalToConstant: bottomFrameHeight)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class NodeMarkdownProseMirrorCellView: NSTableCellView {
    let textView = NodeMarkdownTextKit2TextView()
    var nodeID: UUID?
    var renderedKey: NodeMarkdownTextKit2RenderCacheKey?
    private var contentTopConstraint: NSLayoutConstraint!
    var diagnosticTopInset: CGFloat { contentTopConstraint.constant }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        contentTopConstraint = textView.topAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentTopConstraint,
            textView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    func setContentTopInset(_ inset: CGFloat) {
        let value = max(0, inset)
        guard contentTopConstraint.constant != value else { return }
        contentTopConstraint.constant = value
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class WeakTextView {
    weak var value: NodeMarkdownTextKit2TextView?
    init(_ value: NodeMarkdownTextKit2TextView) { self.value = value }
}
#endif
