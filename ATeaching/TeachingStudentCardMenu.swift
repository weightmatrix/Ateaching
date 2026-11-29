import SwiftUI
#if os(macOS)
import AppKit
#endif

struct TeachingStudentCardMenu<Actions: View>: ViewModifier {
    @ViewBuilder let actions: (@escaping () -> Void) -> Actions
    @State private var isPresented = false

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .background {
                StudentCardSecondaryClick {
                    isPresented = true
                }
                .allowsHitTesting(false)
            }
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 7) {
                    actions { isPresented = false }
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderless)
                .menuStyle(.borderlessButton)
                .frame(minWidth: 158, alignment: .leading)
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        #else
        content.contextMenu { actions {} }
        #endif
    }
}

#if os(macOS)
private struct StudentCardSecondaryClick: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onClick = onClick
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onClick: (() -> Void)?
        private var monitor: Any?

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard let self, let window, event.window === window,
                      event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                      !isHiddenOrHasHiddenAncestor,
                      visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return event }
                onClick?()
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif
