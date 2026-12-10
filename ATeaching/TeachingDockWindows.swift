#if os(macOS)
import SwiftUI
import AppKit

@MainActor
enum TeachingDockWindows {
    enum Kind {
        case markdown, singleList, classroom, checklist, lessonPlan, nodeMarkdown, course, other

        var label: String {
            switch self {
            case .markdown: "MD文档"
            case .singleList: "单列表格"
            case .classroom: "上课中"
            case .checklist: "完成清单"
            case .lessonPlan: "教案"
            case .nodeMarkdown: "NodeMarkdown"
            case .course: "课程页"
            case .other: "窗口"
            }
        }

        // Dock renders item titles but does not display custom menu item images.
        var glyph: String {
            switch self {
            case .markdown: "▤"
            case .singleList: "▦"
            case .classroom: "▷"
            case .checklist: "☑︎"
            case .lessonPlan: "◫"
            case .nodeMarkdown: "≡"
            case .course: "▣"
            case .other: "□"
            }
        }
    }

    private final class Entry {
        let kind: Kind
        let name: String?

        init(kind: Kind, name: String?) {
            self.kind = kind
            self.name = name
        }
    }

    private static let entries = NSMapTable<NSWindow, Entry>.weakToStrongObjects()

    static func register(_ window: NSWindow, kind: Kind, name: String? = nil) {
        guard !window.isSheet, window.parent == nil else { return }
        entries.setObject(Entry(kind: kind, name: name), forKey: window)
        window.isExcludedFromWindowsMenu = true
    }

    static func registerOtherWindowIfNeeded(_ window: NSWindow) {
        guard !window.isExcludedFromWindowsMenu,
              window.canBecomeMain, window.styleMask.contains(.titled),
              !window.title.isEmpty else { return }
        register(window, kind: .other)
    }

    static func items(for app: NSApplication, target: AnyObject, action: Selector) -> [NSMenuItem] {
        let ordered = app.orderedWindows
        let windows = ordered + app.windows.filter { window in
            window.isMiniaturized && !ordered.contains(window)
        }
        return windows.compactMap { window in
            guard window.isVisible || window.isMiniaturized,
                  let entry = entries.object(forKey: window) else { return nil }
            let name = entry.name ?? window.title
            guard !name.isEmpty else { return nil }
            let item = NSMenuItem(title: "\(entry.kind.glyph)  \(entry.kind.label) | \(name)", action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = window
            if window == app.keyWindow { item.state = .on }
            return item
        }
    }

    struct Accessor: NSViewRepresentable {
        let kind: Kind
        let name: String

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            updateNSView(view, context: context)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            DispatchQueue.main.async {
                guard let window = view.window else { return }
                register(window, kind: kind, name: name)
            }
        }
    }
}
#endif
