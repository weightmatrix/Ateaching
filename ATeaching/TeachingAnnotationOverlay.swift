import SwiftUI
import Combine

#if os(macOS)
import AppKit
#endif

// MARK: - 上课批注 - v1 - 临时图层：批注/橡皮/清除，批注内容跟随页面滚动，属于上层临时内容
// 895：上课时在左上角按键组右端加批注按钮群；屏蔽点击编辑、可滚动、内容跟随页面、临时、清除清空、颜色红色
// 896：批注/橡皮按钮激活时高亮；激活状态下再次点击关闭批注状态；笔/橡皮状态互相切换

enum TeachingAnnotationTool: Equatable {
    case pen
    case eraser
}

struct TeachingAnnotationStroke {
    var points: [CGPoint]
    let color: Color
    let lineWidth: CGFloat
}

@MainActor
final class TeachingAnnotationController: ObservableObject {
    @Published var isActive = false
    @Published var tool: TeachingAnnotationTool = .pen
    @Published var strokeCount = 0
    var followsDocument = true
    private(set) var clearToken = 0

    func handlePenTap() {
        if isActive && tool == .pen {
            isActive = false
        } else {
            isActive = true
            tool = .pen
        }
    }

    func handleEraserTap() {
        if isActive && tool == .eraser {
            isActive = false
        } else {
            isActive = true
            tool = .eraser
        }
    }

    func clearAll() {
        clearToken += 1
        strokeCount = 0
    }

    func handleStrokesDidChange(_ count: Int) {
        guard strokeCount != count else { return }
        strokeCount = count
    }
}

extension View {
    /// 必须用于Button的label内部，令透明留白也参与命中，而非仅命中图标笔画。
    func teachingToolbarHitTarget() -> some View {
        #if os(macOS)
        frame(minWidth: 32, minHeight: 28)
            .contentShape(Rectangle())
        #else
        frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        #endif
    }
}

// MARK: - 工具栏按钮群 - 批注（笔）/ 橡皮 / 清除
struct TeachingAnnotationToolbarControl: View {
    @ObservedObject var controller: TeachingAnnotationController

    var body: some View {
        Button {
            controller.handlePenTap()
        } label: {
            Label("批注", systemImage: "pencil.tip")
                .teachingToolbarHitTarget()
        }
        .buttonStyle(.plain)
        .foregroundStyle(penHighlighted ? appHighlightBlue : .primary)
        .help("批注")

        Button {
            controller.handleEraserTap()
        } label: {
            Label("橡皮", systemImage: "eraser")
                .teachingToolbarHitTarget()
        }
        .buttonStyle(.plain)
        .foregroundStyle(eraserHighlighted ? appHighlightBlue : .primary)
        .help("橡皮")

        Button {
            controller.clearAll()
        } label: {
            Label("全删除", systemImage: "trash")
                .teachingToolbarHitTarget()
        }
        .buttonStyle(.plain)
        .disabled(controller.strokeCount == 0)
        .foregroundStyle(controller.strokeCount == 0 ? .secondary : .primary)
    }

    private var penHighlighted: Bool {
        controller.isActive && controller.tool == .pen
    }

    private var eraserHighlighted: Bool {
        controller.isActive && controller.tool == .eraser
    }
}

// MARK: - 批注画布宿主 - SwiftUI 挂载层；macOS 提供原生覆盖画布，iOS 为空视图
struct TeachingAnnotationCanvasHost: View {
    @ObservedObject var controller: TeachingAnnotationController

    var body: some View {
        #if os(macOS)
        AnnotationCanvasRepresentable(controller: controller)
        #else
        TeachingMobileAnnotationCanvas(controller: controller)
        #endif
    }
}

#if os(iOS)
private struct TeachingMobileAnnotationCanvas: View {
    @ObservedObject var controller: TeachingAnnotationController
    @State private var strokes: [[CGPoint]] = []
    @State private var isDrawing = false

    var body: some View {
        Canvas { context, _ in
            for points in strokes {
                guard let first = points.first else { continue }
                var path = Path()
                path.move(to: first)
                if points.count == 1 {
                    path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y))
                } else {
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(.red), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard controller.isActive else { return }
                if controller.tool == .eraser {
                    strokes.removeAll { points in
                        points.contains { hypot($0.x - value.location.x, $0.y - value.location.y) < 14 }
                    }
                } else {
                    if !isDrawing { strokes.append([]); isDrawing = true }
                    strokes[strokes.count - 1].append(value.location)
                }
                controller.handleStrokesDidChange(strokes.count)
            }
            .onEnded { _ in isDrawing = false })
        .onChange(of: controller.clearToken) { _, _ in
            strokes.removeAll()
            isDrawing = false
        }
    }
}
#endif

#if os(macOS)
private struct AnnotationCanvasRepresentable: NSViewRepresentable {
    @ObservedObject var controller: TeachingAnnotationController

    func makeNSView(context: Context) -> TeachingAnnotationCanvasView {
        let view = TeachingAnnotationCanvasView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: TeachingAnnotationCanvasView, context: Context) {
        nsView.controller = controller
        nsView.updateInput(active: controller.isActive, tool: controller.tool)
        if nsView.lastAppliedClearToken != controller.clearToken {
            nsView.lastAppliedClearToken = controller.clearToken
            nsView.removeAllStrokes()
        }
    }
}
#endif

#if os(macOS)

@MainActor
final class TeachingInkMouseSampling {
    private static var activeCount = 0
    private static var previousCoalescing = true
    private var isActive = false

    func begin() {
        guard !isActive else { return }
        if Self.activeCount == 0 {
            Self.previousCoalescing = NSEvent.isMouseCoalescingEnabled
            NSEvent.isMouseCoalescingEnabled = false
        }
        Self.activeCount += 1
        isActive = true
    }

    func end() {
        guard isActive else { return }
        isActive = false
        Self.activeCount -= 1
        if Self.activeCount == 0 {
            NSEvent.isMouseCoalescingEnabled = Self.previousCoalescing
        }
    }
}

func teachingSmoothedInkPath(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    guard let first = points.first else { return path }
    if points.count == 1 || (points.count == 2 && points[1] == first) {
        path.addEllipse(in: CGRect(x: first.x - 0.5, y: first.y - 0.5, width: 1, height: 1))
        return path
    }
    path.move(to: first)
    for i in 1..<points.count {
        let previous = points[max(0, i - 2)]
        let start = points[i - 1]
        let end = points[i]
        let next = points[min(i + 1, points.count - 1)]
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x + (end.x - previous.x) / 6, y: start.y + (end.y - previous.y) / 6),
            control2: CGPoint(x: end.x - (next.x - start.x) / 6, y: end.y - (next.y - start.y) / 6)
        )
    }
    return path
}

// MARK: - 批注覆盖画布 - 覆盖在编辑器上方，拦截鼠标（屏蔽点击编辑）、转发滚动（可滚动），批注跟随页面
final class TeachingAnnotationCanvasView: NSView {
    weak var controller: TeachingAnnotationController?
    private var tool: TeachingAnnotationTool = .pen
    private var isInputActive = false
    var lastAppliedClearToken = 0

    private var strokes: [TeachingAnnotationStroke] = []
    private var activeStrokeIndex: Int?
    private var finishedPaths: [(path: CGPath, bounds: CGRect)] = []
    private let mouseSampling = TeachingInkMouseSampling()
    private weak var scrollView: NSScrollView?
    private weak var observedClipView: NSClipView?

    static let strokeColor = Color.red
    static let strokeLineWidth: CGFloat = 3
    static let eraserHitRadius: CGFloat = 10

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isInputActive }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInputActive }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInputActive, let window, let superview,
              window.contentLayoutRect.contains(superview.convert(point, to: nil)) else { return nil }
        return super.hitTest(point)
    }

    func updateInput(active: Bool, tool: TeachingAnnotationTool) {
        if !active || self.tool != tool {
            finishStroke()
            mouseSampling.end()
        }
        self.tool = tool
        isInputActive = active
        if !active, window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
    }

    override func keyDown(with event: NSEvent) {
        if isInputActive, event.keyCode == 53, let controller, controller.followsDocument {
            controller.isActive = false
            updateInput(active: false, tool: tool)
        } else {
            super.keyDown(with: event)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.ensureScrollViewAttached()
        }
    }

    override func layout() {
        super.layout()
        ensureScrollViewAttached()
    }

    private func ensureScrollViewAttached() {
        guard controller?.followsDocument != false else { return }
        guard let window else { return }
        let foundScrollView: NSScrollView
        if let scrollView {
            foundScrollView = scrollView
        } else {
            guard let contentView = window.contentView,
                  let candidate = Self.findEditorScrollView(in: contentView) else {
                return
            }
            scrollView = candidate
            foundScrollView = candidate
        }
        let clipView = foundScrollView.contentView
        guard observedClipView !== clipView else { return }
        if let observedClipView {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.boundsDidChangeNotification,
                object: observedClipView
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: observedClipView
            )
        }
        observedClipView = clipView
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleClipViewDidScroll),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleClipViewFrameDidChange),
            name: NSView.frameDidChangeNotification,
            object: clipView
        )
        setNeedsDisplay(bounds)
    }

    private static func findEditorScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView,
           scrollView.documentView is NSTextView || scrollView.documentView is NSTableView {
            return scrollView
        }
        for subview in view.subviews {
            if let found = findEditorScrollView(in: subview) {
                return found
            }
        }
        return nil
    }

    @objc private func handleClipViewDidScroll() {
        setNeedsDisplay(bounds)
    }

    @objc private func handleClipViewFrameDidChange() {
        setNeedsDisplay(bounds)
    }

    // MARK: 滚动事件转发 - 批注激活时仍可滚动页面

    override func scrollWheel(with event: NSEvent) {
        guard controller?.followsDocument != false else { return }
        ensureScrollViewAttached()
        if let scrollView {
            scrollView.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        guard controller?.followsDocument != false else { return }
        ensureScrollViewAttached()
        if let scrollView {
            scrollView.magnify(with: event)
        } else {
            super.magnify(with: event)
        }
    }

    // MARK: 绘制 - 批注点在文档坐标系，按当前滚动偏移换算到屏幕坐标

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let origin = scrollOrigin
        let documentDirtyRect = dirtyRect.offsetBy(dx: origin.x, dy: origin.y)
        context.saveGState()
        context.translateBy(x: -origin.x, y: -origin.y)
        context.setStrokeColor(NSColor(Self.strokeColor).cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (index, stroke) in strokes.enumerated() {
            let path: CGPath
            let pathBounds: CGRect
            if index < finishedPaths.count {
                (path, pathBounds) = finishedPaths[index]
            } else {
                path = teachingSmoothedInkPath(stroke.points)
                pathBounds = path.boundingBox
            }
            let padding = stroke.lineWidth / 2 + 1
            guard pathBounds.insetBy(dx: -padding, dy: -padding).intersects(documentDirtyRect) else { continue }
            context.setLineWidth(stroke.lineWidth)
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }

    private var scrollOrigin: NSPoint {
        scrollView?.contentView.bounds.origin ?? .zero
    }

    private func documentPoint(for screenPoint: CGPoint) -> CGPoint {
        let origin = scrollOrigin
        return CGPoint(x: screenPoint.x + origin.x, y: screenPoint.y + origin.y)
    }

    // MARK: 鼠标事件 - 拦截点击编辑；笔拖拽画线，橡皮按笔画擦除

    override func mouseDown(with event: NSEvent) {
        guard isInputActive, window?.contentLayoutRect.contains(event.locationInWindow) == true else { return }
        ensureScrollViewAttached()
        finishStroke()
        let screenPoint = convert(event.locationInWindow, from: nil)
        switch tool {
        case .pen:
            mouseSampling.begin()
            beginStroke(at: screenPoint)
        case .eraser:
            activeStrokeIndex = nil
            eraseStroke(at: screenPoint)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInputActive else { return }
        let screenPoint = convert(event.locationInWindow, from: nil)
        switch tool {
        case .pen:
            appendStrokePoint(at: screenPoint)
        case .eraser:
            eraseStroke(at: screenPoint)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if activeStrokeIndex != nil {
            appendStrokePoint(at: convert(event.locationInWindow, from: nil))
            finishStroke()
        }
        mouseSampling.end()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            mouseSampling.end()
            finishStroke()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func finishStroke() {
        guard let index = activeStrokeIndex else { return }
        let path = teachingSmoothedInkPath(strokes[index].points)
        finishedPaths.append((path, path.boundingBox))
        activeStrokeIndex = nil
    }

    private func appendStrokePoint(at screenPoint: CGPoint) {
        guard let index = activeStrokeIndex else { return }
        let point = documentPoint(for: screenPoint)
        let points = strokes[index].points
        guard points.last != point else { return }
        let updatedTail = Array(points.suffix(3)) + [point]
        let oldTailBounds = teachingSmoothedInkPath(Array(points.suffix(3))).boundingBox
        let newTailBounds = teachingSmoothedInkPath(updatedTail).boundingBox
        let padding = strokes[index].lineWidth / 2 + 2
        let origin = scrollOrigin
        strokes[index].points.append(point)
        setNeedsDisplay(oldTailBounds.union(newTailBounds)
            .insetBy(dx: -padding, dy: -padding)
            .offsetBy(dx: -origin.x, dy: -origin.y))
    }

    private func beginStroke(at screenPoint: CGPoint) {
        let stroke = TeachingAnnotationStroke(
            points: [documentPoint(for: screenPoint)],
            color: Self.strokeColor,
            lineWidth: Self.strokeLineWidth
        )
        strokes.append(stroke)
        activeStrokeIndex = strokes.count - 1
        let padding = Self.strokeLineWidth + 2
        setNeedsDisplay(CGRect(x: screenPoint.x, y: screenPoint.y, width: 1, height: 1)
            .insetBy(dx: -padding, dy: -padding))
        controller?.handleStrokesDidChange(strokes.count)
    }

    private func eraseStroke(at screenPoint: CGPoint) {
        let origin = scrollOrigin
        let hitRadius = Self.eraserHitRadius
        let hitIndex = strokes.firstIndex { stroke in
            stroke.points.contains { point in
                let screen = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                return hypot(screen.x - screenPoint.x, screen.y - screenPoint.y) <= hitRadius
            }
        }
        guard let hitIndex else { return }
        strokes.remove(at: hitIndex)
        let erased = finishedPaths.remove(at: hitIndex)
        let padding = Self.strokeLineWidth + 2
        setNeedsDisplay(erased.bounds.insetBy(dx: -padding, dy: -padding)
            .offsetBy(dx: -origin.x, dy: -origin.y))
        controller?.handleStrokesDidChange(strokes.count)
    }

    func removeAllStrokes() {
        guard !strokes.isEmpty else { return }
        strokes.removeAll()
        finishedPaths.removeAll()
        mouseSampling.end()
        activeStrokeIndex = nil
        setNeedsDisplay(bounds)
        controller?.handleStrokesDidChange(0)
    }
}

#endif
