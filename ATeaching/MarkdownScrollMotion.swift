import Foundation

/// A critically damped position follower for manual scroll-thumb dragging.
nonisolated struct MarkdownScrollMotion {
    // Time constant in seconds. Lower values favor following the pointer.
    static let responseTime = 0.018

    private(set) var position: Double
    private(set) var velocity = 0.0

    init(position: Double) {
        self.position = position
    }

    mutating func advance(toward target: Double, elapsed: TimeInterval) -> Double {
        guard elapsed > 0, target.isFinite, position.isFinite else { return position }
        let dt = min(elapsed, 1.0 / 30)
        let frequency = 1 / Self.responseTime
        let error = position - target
        let change = velocity + frequency * error
        let decay = exp(-frequency * dt)
        let nextError = (error + change * dt) * decay
        if abs(nextError) < 0.2 || (nextError > 0) != (error > 0) {
            position = target
            velocity = 0
        } else {
            position = target + nextError
            velocity = (velocity - frequency * change * dt) * decay
        }
        return position
    }
}

#if os(macOS)
import AppKit
import QuartzCore

/// AppKit keeps ownership of scroller hit testing, track clicks and drag tracking.
final class MarkdownDragScroller: NSScroller {
    weak var dragClipView: MarkdownDragClipView?

    override func trackKnob(with event: NSEvent) {
        dragClipView?.beginTracking()
        defer { dragClipView?.finishTracking() }
        super.trackKnob(with: event)
    }
}

class MarkdownDragClipView: NSClipView {
    private var motion: MarkdownScrollMotion?
    private var target: NSPoint?
    private var frameLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var drivingScroll = false
    private var trackingThumb = false

    static func install(in scrollView: NSScrollView, clipView: MarkdownDragClipView) {
        clipView.drawsBackground = scrollView.contentView.drawsBackground
        clipView.backgroundColor = scrollView.contentView.backgroundColor
        scrollView.contentView = clipView
        guard let original = scrollView.verticalScroller else { return }
        let scroller = MarkdownDragScroller(frame: original.frame)
        scroller.dragClipView = clipView
        scrollView.verticalScroller = scroller
    }

    func beginTracking() {
        trackingThumb = true
        motion = MarkdownScrollMotion(position: bounds.minY)
    }

    func finishTracking() {
        trackingThumb = false
        if let target { present(target) }
        resetMotion()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            trackingThumb = false
            resetMotion()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func scroll(to newOrigin: NSPoint) {
        guard trackingThumb, !drivingScroll else {
            super.scroll(to: newOrigin)
            return
        }
        target = newOrigin
        guard frameLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        // NSScroller runs its drag in the event-tracking run-loop mode.
        link.add(to: .main, forMode: .eventTracking)
        link.add(to: .main, forMode: .default)
        frameLink = link
    }

    private func resetMotion() {
        frameLink?.invalidate()
        frameLink = nil
        lastTimestamp = nil
        motion = nil
        target = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let target, var motion else { return }
        let timestamp = link.targetTimestamp
        let dt = lastTimestamp.map { timestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
        lastTimestamp = timestamp
        let y = motion.advance(toward: target.y, elapsed: dt)
        self.motion = motion
        if abs(bounds.minY - y) >= 0.1 {
            present(NSPoint(x: target.x, y: y))
        }
        if motion.position == target.y {
            frameLink?.invalidate()
            frameLink = nil
            lastTimestamp = nil
        }
    }

    private func present(_ point: NSPoint) {
        drivingScroll = true
        scroll(to: point)
        enclosingScrollView?.reflectScrolledClipView(self)
        drivingScroll = false
    }
}
#endif

#if os(macOS)
import WebKit

/// WebKit owns its scroll offset. Resolve at most one motion sample for each requested display frame.
final class MarkdownWebScrollMotion: NSObject, WKScriptMessageHandlerWithReply {
    private var dragID: Int?
    private var motion: MarkdownScrollMotion?
    private var lastTimestamp = 0.0

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame,
              let input = message.body as? [String: Any],
              let id = input["drag"] as? Int,
              let current = input["current"] as? Double, current.isFinite,
              let target = input["target"] as? Double, target.isFinite,
              let timestamp = input["time"] as? Double, timestamp.isFinite else {
            replyHandler(nil, "Invalid scroll sample")
            return
        }
        if dragID != id {
            dragID = id
            motion = MarkdownScrollMotion(position: current)
            lastTimestamp = timestamp - 1.0 / 60
        }
        let next = motion?.advance(toward: target, elapsed: timestamp - lastTimestamp)
        lastTimestamp = timestamp
        replyHandler(next, nil)
    }
}
#endif
