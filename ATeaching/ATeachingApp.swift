import SwiftUI
import AppIntents
#if os(macOS)
import AppKit
import Carbon
#endif

// MARK: - 应用入口
@main
struct ATeachingApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(ATeachingMacApplicationDelegate.self) private var macApplicationDelegate
    #endif

    var body: some Scene {
        #if !os(macOS)
        WindowGroup(AppDisplayTitle.defaultMainWindowTitle, id: ATeachingWindowID.main) {
            ATeachingRootWindowView()
                .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
                .task {
                    await ATeachingLaunchBootstrapper.bootstrapIfNeeded()
                }
        }
        #else
        Settings {
            NavigationStack {
                AppSettingsView()
            }
            .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            .frame(minWidth: 640, minHeight: 560)
        }
        .defaultSize(width: 900, height: 720)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        WindowGroup(id: "markdown-editor", for: String.self) { $filePath in
            if let filePath {
                let fileURL = URL(fileURLWithPath: filePath)
                let isLessonPlan = {
                    guard let lessonRoot = try? LessonPlanStorage.lessonPlanRootURL().standardizedFileURL.path else {
                        return false
                    }
                    let target = fileURL.standardizedFileURL.path
                    return target == lessonRoot || target.hasPrefix(lessonRoot + "/")
                }()
                MarkdownEditorView(fileURL: fileURL, isLessonLab: isLessonPlan)
                    .background(TeachingDockWindows.Accessor(
                        kind: isLessonPlan ? .lessonPlan : .markdown, name: fileURL.lastPathComponent
                    ))
                    .environment(\.font, .system(size: 14, weight: .regular))
                    .modifier(TeachingSkinAppearance())
            } else {
                Text("未选择Markdown文件")
            }
        }
        .defaultSize(width: 1080, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .systemServices) { }
        }

        WindowGroup("教案", id: "lesson-plan-markdown-editor", for: String.self) { $filePath in
            if let filePath {
                let fileURL = URL(fileURLWithPath: filePath)
                MarkdownEditorView(fileURL: fileURL, isLessonLab: true)
                    .background(TeachingDockWindows.Accessor(kind: .lessonPlan, name: fileURL.lastPathComponent))
                    .environment(\.font, .system(size: 14, weight: .regular))
                    .modifier(TeachingSkinAppearance())
            } else {
                Text("未选择教案文件")
            }
        }
        .defaultSize(width: 1080, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .systemServices) { }
        }

        WindowGroup(id: "nodemarkdown-editor", for: String.self) { $filePath in
            if let filePath {
                NodeMarkdownEditorView(fileURL: URL(fileURLWithPath: filePath), isDedicatedWindow: true)
                    .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            } else {
                Text("未选择NodeMarkdown文件")
            }
        }
        .defaultSize(width: 1080, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .systemServices) { }
        }

        WindowGroup(id: ArchiveTableWindowDocument.sceneID, for: ArchiveTableWindowDocument.self) { $document in
            if let document {
                NavigationStack {
                    switch document.kind {
                    case .singleList:
                        SingleListDocumentEditorView(fileURL: document.url)
                    case .checklist:
                        ChecklistDocumentEditorView(fileURL: document.url)
                    }
                }
                .background(TeachingDockWindows.Accessor(
                    kind: document.kind == .singleList ? .singleList : .checklist,
                    name: document.url.lastPathComponent
                ))
                .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            }
        }
        .defaultSize(width: 980, height: 720)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        WindowGroup("上课", id: "teaching-classroom", for: String.self) { $studentID in
            if let studentID {
                TeachingCoursePageWindowHostView(studentID: studentID, startsTeaching: true)
                    .environment(\.font, .system(size: 14, weight: .regular))
                    .modifier(TeachingSkinAppearance())
            }
        }
        .defaultSize(width: 1080, height: 760)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        WindowGroup(id: "teaching-course-page", for: String.self) { $studentID in
            if let studentID {
                TeachingCoursePageWindowHostView(studentID: studentID)
                    .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            } else {
                Text("未选择学生")
            }
        }
        .defaultSize(width: 980, height: 720)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        #endif
    }
}

private enum ATeachingWindowID {
    static let main = "main-window"
}

private struct ATeachingRootWindowView: View {
    var body: some View {
        content
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        if #available(macOS 14.0, *) {
            ContentView()
                .focusEffectDisabled()
        } else {
            ContentView()
        }
        #else
        ContentView()
        #endif
    }

}

@MainActor
private enum ATeachingLaunchBootstrapper {
    private static var didBootstrap = false

    static func bootstrapIfNeeded() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        TeachingCloudSyncStatus.shared.start()

        Task.detached(priority: .utility) {
            do {
                let root = try ArchiveStorage.ensureWorkspace()
                let report = TeachingSingleListMigration.run(in: root)
                if report.reflections + report.tables + report.templates + report.plans + report.notebooks > 0
                    || !report.failures.isEmpty {
                    let counts = "课反 \(report.reflections)，模板文档 \(report.tables)，模板 \(report.templates)，教案 \(report.plans)，随堂笔记 \(report.notebooks)。"
                    try TeachingSingleListMigration.writeReport(counts + "\n\n" + report.failures.joined(separator: "\n"), root: root)
                }
            } catch {
                try? TeachingSingleListMigration.writeReport(error.localizedDescription, root: nil)
                TeachingDebugLogStore.append(error.localizedDescription, category: "Markdown 迁移", force: true)
            }
        }
        MarkdownFontCatalog.shared.prewarmIfNeeded()
        TeachingBackupScheduler.shared.bootstrapIfNeeded()
        TeachingCourseConsistencyScheduler.shared.bootstrapIfNeeded()
    }
}

#if os(macOS)
struct ArchiveTableWindowDocument: Codable, Hashable {
    enum Kind: String, Codable {
        case singleList, checklist
    }

    static let sceneID = "archive-table"
    let url: URL
    let kind: Kind
}

@MainActor
private final class ATeachingMacApplicationDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    private var screenCastListenerProbe: ScreenCastService?
    #endif

    private var inputDiagnosticMonitor: Any?
    private var inputDiagnosticLastSample: TimeInterval = 0
    private var inputDiagnosticDowns = 0
    private var inputDiagnosticDrags = 0
    private var inputDiagnosticUps = 0

    private func installInputDiagnostics() {
        inputDiagnosticMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown, .scrollWheel]
        ) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown: self.inputDiagnosticDowns += 1
            case .leftMouseDragged: self.inputDiagnosticDrags += 1
            case .leftMouseUp: self.inputDiagnosticUps += 1
            default: break
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.inputDiagnosticLastSample >= 1 {
                self.inputDiagnosticLastSample = now
                let window = event.window ?? NSApp.keyWindow
                let hit = event.window?.contentView.map { $0.hitTest($0.convert(event.locationInWindow, from: nil)) }
                let area = event.window?.contentLayoutRect.contains(event.locationInWindow) == true ? "content" : "chrome"
                let mouseCounts = "downs=\(self.inputDiagnosticDowns) drags=\(self.inputDiagnosticDrags) ups=\(self.inputDiagnosticUps)"
                self.inputDiagnosticDowns = 0
                self.inputDiagnosticDrags = 0
                self.inputDiagnosticUps = 0
                let annotationInput = (hit ?? nil) is TeachingAnnotationCanvasView
                    || window?.firstResponder is TeachingAnnotationCanvasView
                let category = annotationInput ? "诊断·批注" : "App.InputRoute"
                TeachingDebugLogStore.append("routeEvent=\(event.type) area=\(area) \(mouseCounts) window=\(window?.windowNumber ?? -1) key=\(window?.isKeyWindow ?? false) modal=\(NSApp.modalWindow?.windowNumber ?? -1) sheet=\(window?.attachedSheet?.windowNumber ?? -1) responder=\(String(describing: window?.firstResponder.map { type(of: $0) })) hit=\(String(describing: hit.flatMap { $0 }.map { type(of: $0) }))", category: category, force: true)
            }
            return event
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        guard !ProcessInfo.processInfo.arguments.contains("--screen-cast-listener-probe") else { return }
        #endif
        // AppKit sends this event for a direct launch. File launches arrive through application(_:open:).
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(openApplication(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenApplication)
        )
    }

    @objc private func openApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        ATeachingMacMainWindowPresenter.ensureMainWindowVisible()
    }

    private var titlebarDoubleClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installInputDiagnostics()
        installTitlebarDoubleClickZoom()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--screen-cast-listener-probe") {
            runScreenCastListenerProbe()
            return
        }
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeMain(_:)),
            name: NSWindow.didBecomeMainNotification, object: nil
        )
        TeachingAppearanceIcon.shared.start()
        Task { await ATeachingLaunchBootstrapper.bootstrapIfNeeded() }
    }

    #if DEBUG
    private func runScreenCastListenerProbe() {
        let service = ScreenCastService()
        screenCastListenerProbe = service
        service.startCasting(pin: "4040", name: "ATeaching Listener Probe")

        Task { @MainActor [weak self] in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(100))
                if service.statusMessage == "投屏中，等待接收端" || service.mode == .idle {
                    break
                }
            }
            service.stopAll(reason: "自动自检完成")
            self?.screenCastListenerProbe = nil
            NSApplication.shared.terminate(nil)
        }
    }
    #endif

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            _ = openMarkdown(url)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        openMarkdown(URL(fileURLWithPath: filename))
    }

    private func openMarkdown(_ url: URL) -> Bool {
        guard url.isFileURL, ["md", "markdown"].contains(url.pathExtension.lowercased()) else { return false }
        ExternalMarkdownWindowPresenter.presentSingleMarkdownWindow(fileURL: url)
        return true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        ATeachingMacMainWindowPresenter.ensureMainWindowVisible()
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard flag else {
            ATeachingMacMainWindowPresenter.ensureMainWindowVisible()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        for window in NSApp.windows where window is ExternalMarkdownDocumentWindow {
            window.close()
        }
    }

    @objc private func windowDidBecomeMain(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        TeachingDockWindows.registerOtherWindowIfNeeded(window)
    }

    private func installTitlebarDoubleClickZoom() {
        guard titlebarDoubleClickMonitor == nil else { return }
        titlebarDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard event.clickCount == 2,
                  let window = event.window,
                  window.styleMask.contains(.resizable),
                  !window.styleMask.contains(.fullScreen),
                  !window.isSheet else {
                return event
            }
            let topBarMinY = min(window.contentLayoutRect.maxY, window.frame.height - 38)
            guard event.locationInWindow.y >= topBarMinY else { return event }
            let rootView = window.contentView?.superview ?? window.contentView
            var current = rootView?.hitTest(event.locationInWindow)
            while let view = current {
                if view is NSControl || view is NSText {
                    return event
                }
                let typeName = String(describing: type(of: view))
                if typeName.contains("ToolbarItemViewer") || typeName.contains("TabBar") || typeName.contains("WKWebView") {
                    return event
                }
                current = view.superview
            }
            window.zoom(nil)
            return nil
        }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let windows = TeachingDockWindows.items(
            for: sender, target: self, action: #selector(showWindowFromDockMenu(_:))
        )
        windows.forEach { menu.addItem($0) }
        if !windows.isEmpty { menu.addItem(.separator()) }

        let item = NSMenuItem(
            title: "主页",
            action: #selector(showMainWindowFromDockMenu(_:)),
            keyEquivalent: ""
        )
        item.target = self
        menu.addItem(item)

        let pinned = FrequentDocumentUsage.pinnedDocumentURLs()
        if !pinned.isEmpty {
            menu.addItem(.separator())
            let frequentItem = NSMenuItem(title: "常用", action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: "常用")
            for entry in pinned {
                let docItem = NSMenuItem(
                    title: entry.title,
                    action: #selector(openPinnedDocumentFromDockMenu(_:)),
                    keyEquivalent: ""
                )
                docItem.target = self
                docItem.representedObject = entry.url
                submenu.addItem(docItem)
            }
            frequentItem.submenu = submenu
            menu.addItem(frequentItem)
        }
        return menu
    }

    @objc private func showWindowFromDockMenu(_ sender: NSMenuItem) {
        guard let window = sender.representedObject as? NSWindow else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func showMainWindowFromDockMenu(_ sender: Any?) {
        ATeachingMacMainWindowPresenter.ensureMainWindowVisible()
    }

    @objc private func openPinnedDocumentFromDockMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSApp.activate(ignoringOtherApps: true)
        if !openMarkdown(url) {
            NSWorkspace.shared.open(url)
        }
        FrequentDocumentUsage.record(url)
    }
}

@MainActor
private enum ATeachingMacMainWindowPresenter {
    private static var mainWindow: NSWindow?

    static func ensureMainWindowVisible() {
        if let mainWindow {
            show(mainWindow)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(ATeachingWindowID.main)
        window.title = AppDisplayTitle.defaultMainWindowTitle
        window.isExcludedFromWindowsMenu = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()
        window.contentView = NSHostingView(rootView: MacMainWindowRoot())
        mainWindow = window
        show(window)
    }

    private static func show(_ window: NSWindow) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MacMainWindowRoot: View {
    @State private var scenePhase: ScenePhase = Self.currentScenePhase()

    var body: some View {
        ATeachingRootWindowView()
            .environment(\.font, .system(size: 14, weight: .regular))
            .environment(\.scenePhase, scenePhase)
            .modifier(TeachingSkinAppearance())
            .onAppear {
                scenePhase = Self.currentScenePhase()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                scenePhase = .active
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                scenePhase = NSApp.isHidden ? .background : .inactive
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
                scenePhase = .background
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
                scenePhase = Self.currentScenePhase()
            }
            .task {
                await ATeachingLaunchBootstrapper.bootstrapIfNeeded()
            }
    }

    private static func currentScenePhase() -> ScenePhase {
        if NSApp.isHidden { return .background }
        return NSApp.isActive ? .active : .inactive
    }
}

struct MacMainWindowAccessor: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            configure(window: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(window: nsView.window)
        }
    }

    private func configure(window: NSWindow?) {
        guard let window else { return }
        let minimumContentSize = NSSize(width: 720, height: 520)
        window.identifier = NSUserInterfaceItemIdentifier(ATeachingWindowID.main)
        if window.title != title { window.title = title }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.contentMinSize = minimumContentSize
        window.minSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: minimumContentSize)).size

        let currentContentSize = window.contentLayoutRect.size
        guard currentContentSize.width < minimumContentSize.width
                || currentContentSize.height < minimumContentSize.height else { return }
        window.setContentSize(
            NSSize(
                width: max(currentContentSize.width, minimumContentSize.width),
                height: max(currentContentSize.height, minimumContentSize.height)
            )
        )
    }
}
#endif
