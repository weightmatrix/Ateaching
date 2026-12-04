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
    private var target: NSPoint?
    private var frameLink: CADisplayLink?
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
    }

    func finishTracking() {
        trackingThumb = false
        flushTarget()
        resetTracking()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            trackingThumb = false
            resetTracking()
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

    private func resetTracking() {
        frameLink?.invalidate()
        frameLink = nil
        target = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        flushTarget()
    }

    private func flushTarget() {
        guard let point = target else { return }
        target = nil
        if bounds.origin != point { present(point) }
    }

    private func present(_ point: NSPoint) {
        drivingScroll = true
        scroll(to: point)
        enclosingScrollView?.reflectScrolledClipView(self)
        drivingScroll = false
    }
}
#endif
