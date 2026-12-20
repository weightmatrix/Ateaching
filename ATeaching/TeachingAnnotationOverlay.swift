import SwiftUI
import Combine

#if os(macOS)
import AppKit
#endif

struct TeachingAnnotationInk {
    static let colorKey = "teaching.annotation.inkColor"
    static let widthKey = "teaching.annotation.inkWidth"
    static let defaultWidth = 3.0
    static let widthRange = 1.0...16.0

    var color: Color
    var width: Double

    static func color(from data: Data) -> Color {
        (try? JSONDecoder().decode(NodeMarkdownColorRecord.self, from: data))?.styleColor.0 ?? .red
    }

    static func encode(_ color: Color) -> Data {
        (try? JSONEncoder().encode(NodeMarkdownColorRecord(color: color, semanticColor: nil))) ?? Data()
    }
}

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
    @AppStorage(TeachingAnnotationInk.colorKey) private var inkColor = Data()
    @AppStorage(TeachingAnnotationInk.widthKey) private var inkWidth = TeachingAnnotationInk.defaultWidth

    var body: some View {
        let range = TeachingAnnotationInk.widthRange
        let width = inkWidth.isFinite ? min(range.upperBound, max(range.lowerBound, inkWidth))
            : TeachingAnnotationInk.defaultWidth
        let ink = TeachingAnnotationInk(color: TeachingAnnotationInk.color(from: inkColor), width: width)
        #if os(macOS)
        AnnotationCanvasRepresentable(controller: controller, ink: ink)
        #else
        TeachingMobileAnnotationCanvas(controller: controller, ink: ink)
        #endif
    }
}

#if os(iOS)
private struct TeachingMobileAnnotationCanvas: View {
    @ObservedObject var controller: TeachingAnnotationController
    let ink: TeachingAnnotationInk
    @State private var strokes: [TeachingAnnotationStroke] = []
    @State private var isDrawing = false

    var body: some View {
        Canvas { context, _ in
            for stroke in strokes {
                let points = stroke.points
                guard let first = points.first else { continue }
                var path = Path()
                path.move(to: first)
                if points.count == 1 {
                    path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y))
                } else {
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(stroke.color), style: StrokeStyle(lineWidth: stroke.lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard controller.isActive else { return }
                if controller.tool == .eraser {
                    strokes.removeAll { points in
                        points.points.contains { hypot($0.x - value.location.x, $0.y - value.location.y) < 14 }
                    }
                } else {
                    if !isDrawing || strokes.isEmpty {
                        strokes.append(TeachingAnnotationStroke(points: [], color: ink.color, lineWidth: ink.width))
                        isDrawing = true
                    }
                    strokes[strokes.count - 1].points.append(value.location)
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
    let ink: TeachingAnnotationInk

    func makeNSView(context: Context) -> TeachingAnnotationCanvasView {
        let view = TeachingAnnotationCanvasView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: TeachingAnnotationCanvasView, context: Context) {
        nsView.controller = controller
        nsView.ink = ink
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
    private var cursorTrackingArea: NSTrackingArea?
    var lastAppliedClearToken = 0

    private var strokes: [TeachingAnnotationStroke] = []
    private var activeStrokeIndex: Int?
    private var finishedPaths: [(path: CGPath, bounds: CGRect)] = []
    private let mouseSampling = TeachingInkMouseSampling()
    private weak var scrollView: NSScrollView?
    private weak var observedClipView: NSClipView?

    var ink = TeachingAnnotationInk(color: .red, width: TeachingAnnotationInk.defaultWidth)
    private let documentMask = CAShapeLayer()
    private var lastDrawingRect: NSRect?
    private var contentLayoutObservation: NSKeyValueObservation?
    private var gestureNumber: Int?
    private var receivedDrags = 0
    private static let penCursor = makeCursor(eraser: false)
    private static let eraserCursor = makeCursor(eraser: true)
    static let eraserHitRadius: CGFloat = 10
    private static let strayStartJump: CGFloat = 80
    private static let strayMidJump: CGFloat = 160
    private static let strayEndJump: CGFloat = 80

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isInputActive }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInputActive }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInputActive, let superview,
              drawingRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    // Same viewport for cursor, drawing and the layer mask; the latter hides already cached ink.
    private var drawingRect: NSRect {
        guard let window else { return .zero }
        return convert(window.contentLayoutRect, from: nil).intersection(visibleRect)
    }

    private func refreshDrawingClip() {
        let rect = drawingRect
        guard lastDrawingRect != rect else { return }
        lastDrawingRect = rect
        // The AppKit backing layer may use the opposite Y-axis from this flipped NSView.
        let layerPath = rect.isEmpty ? nil : CGPath(rect: convertToLayer(rect), transform: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        documentMask.frame = layer?.bounds ?? bounds
        documentMask.path = layerPath
        layer?.mask = documentMask
        CATransaction.commit()
        setNeedsDisplay(bounds)
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        guard isInputActive, drawingRect.contains(convert(event.locationInWindow, from: nil)) else {
            super.cursorUpdate(with: event)
            return
        }
        (tool == .pen ? Self.penCursor : Self.eraserCursor).set()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = drawingRect
        guard isInputActive, !rect.isEmpty else { return }
        addCursorRect(rect, cursor: tool == .pen ? Self.penCursor : Self.eraserCursor)
    }

    private static func makeCursor(eraser: Bool) -> NSCursor {
        let size = NSSize(width: 13, height: 13)
        let image = NSImage(size: size, flipped: false) { _ in
            if eraser {
                let shape = NSBezierPath()
                shape.move(to: NSPoint(x: 2.6, y: 5.1))
                shape.line(to: NSPoint(x: 7.3, y: 10.4))
                shape.line(to: NSPoint(x: 10.8, y: 7.3))
                shape.line(to: NSPoint(x: 6.1, y: 2))
                shape.close()
                NSColor.white.setFill()
                shape.fill()
                NSColor.black.setStroke()
                shape.lineWidth = 0.9
                shape.stroke()
            } else {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: NSRect(x: 4, y: 4, width: 5, height: 5)).fill()
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: 5, width: 3, height: 3)).fill()
            }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }

    private func reportInput(_ phase: String) {
        TeachingDebugLogStore.append(
            "canvas=\(phase) window=\(window?.windowNumber ?? -1) tool=\(tool) active=\(isInputActive) down=\(gestureNumber ?? -1) drags=\(receivedDrags) strokes=\(strokes.count) canvas=\(bounds) clip=\(drawingRect)",
            category: "诊断·批注", force: true
        )
    }

    func updateInput(active: Bool, tool: TeachingAnnotationTool) {
        let changed = isInputActive != active || self.tool != tool
        if !active || self.tool != tool {
            if gestureNumber != nil { reportInput("interrupted") }
            gestureNumber = nil
            finishStroke()
            mouseSampling.end()
        }
        self.tool = tool
        isInputActive = active
        if changed {
            window?.invalidateCursorRects(for: self)
            reportInput(active ? "enabled" : "disabled")
        }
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
        contentLayoutObservation = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshDrawingClip() }
        }
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.ensureScrollViewAttached()
            self?.refreshDrawingClip()
        }
    }

    override func layout() {
        super.layout()
        ensureScrollViewAttached()
        refreshDrawingClip()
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
        let visibleDirtyRect = dirtyRect.intersection(drawingRect)
        guard !visibleDirtyRect.isEmpty else { return }
        let origin = scrollOrigin
        let documentDirtyRect = visibleDirtyRect.offsetBy(dx: origin.x, dy: origin.y)
        context.saveGState()
        context.clip(to: visibleDirtyRect)
        context.translateBy(x: -origin.x, y: -origin.y)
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
            context.setStrokeColor(NSColor(stroke.color).cgColor)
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
        guard isInputActive, drawingRect.contains(convert(event.locationInWindow, from: nil)) else {
            reportInput("down-rejected")
            return
        }
        if gestureNumber != nil { reportInput("missing-up") }
        gestureNumber = event.eventNumber
        receivedDrags = 0
        reportInput("down")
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
        receivedDrags += 1
        let screenPoint = convert(event.locationInWindow, from: nil)
        switch tool {
        case .pen:
            appendStrokePoint(at: screenPoint)
        case .eraser:
            eraseStroke(at: screenPoint)
        }
    }

    override func mouseUp(with event: NSEvent) {
        reportInput("up")
        gestureNumber = nil
        if activeStrokeIndex != nil {
            appendStrokePoint(at: convert(event.locationInWindow, from: nil), isEnd: true)
            finishStroke()
        }
        mouseSampling.end()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            if gestureNumber != nil { reportInput("detached") }
            gestureNumber = nil
            lastDrawingRect = nil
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

    private func appendStrokePoint(at screenPoint: CGPoint, isEnd: Bool = false) {
        guard let index = activeStrokeIndex else { return }
        let point = documentPoint(for: screenPoint)
        let points = strokes[index].points
        guard let last = points.last, last != point else { return }
        let distance = hypot(point.x - last.x, point.y - last.y)
        if isEnd && distance > Self.strayEndJump { return }
        let padding = strokes[index].lineWidth / 2 + 2
        let origin = scrollOrigin
        if points.count == 1 && distance > Self.strayStartJump {
            let oldRect = CGRect(x: last.x - origin.x, y: last.y - origin.y, width: 1, height: 1)
                .insetBy(dx: -padding, dy: -padding)
            let newRect = CGRect(x: screenPoint.x, y: screenPoint.y, width: 1, height: 1)
                .insetBy(dx: -padding, dy: -padding)
            strokes[index].points = [point]
            setNeedsDisplay(oldRect.union(newRect))
            return
        }
        if distance > Self.strayMidJump {
            finishStroke()
            if !isEnd { beginStroke(at: screenPoint) }
            return
        }
        let updatedTail = Array(points.suffix(3)) + [point]
        let oldTailBounds = teachingSmoothedInkPath(Array(points.suffix(3))).boundingBox
        let newTailBounds = teachingSmoothedInkPath(updatedTail).boundingBox
        strokes[index].points.append(point)
        setNeedsDisplay(oldTailBounds.union(newTailBounds)
            .insetBy(dx: -padding, dy: -padding)
            .offsetBy(dx: -origin.x, dy: -origin.y))
    }

    private func beginStroke(at screenPoint: CGPoint) {
        let stroke = TeachingAnnotationStroke(
            points: [documentPoint(for: screenPoint)],
            color: ink.color,
            lineWidth: ink.width
        )
        strokes.append(stroke)
        activeStrokeIndex = strokes.count - 1
        let padding = stroke.lineWidth / 2 + 2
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
        let removed = strokes.remove(at: hitIndex)
        let erased = finishedPaths.remove(at: hitIndex)
        let padding = removed.lineWidth / 2 + 2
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
