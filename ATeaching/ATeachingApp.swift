import SwiftUI
import AppIntents
#if os(macOS)
import AppKit
#endif

// MARK: - 应用入口 - v4 - 启动主窗口并在退出前统一关闭子窗口
@main
struct ATeachingApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(ATeachingMacApplicationDelegate.self) private var macApplicationDelegate
    #endif

    var body: some Scene {
        WindowGroup(AppDisplayTitle.defaultMainWindowTitle, id: ATeachingWindowID.main) {
            ATeachingRootWindowView()
                .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
                .task {
                    await ATeachingLaunchBootstrapper.bootstrapIfNeeded()
                }
                .onOpenURL { url in
                    guard url.scheme == "zhiben-teaching", url.host == "sync-students" else { return }
                    NotificationCenter.default.post(name: .teachingScheduleConnectionChanged, object: nil)
                }
                #if os(macOS)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    closeChildWindowsBeforeTerminate()
                }
                #endif
        }
        #if os(macOS)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .systemServices) { }
        }
        #endif

        #if os(macOS)
        Settings {
            NavigationStack {
                AppSettingsView()
            }
            .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            .frame(minWidth: 640, minHeight: 560)
        }
        .defaultSize(width: 900, height: 720)

        WindowGroup(id: ATeachingExternalMarkdownWindowID.markdownEditor, for: String.self) { $filePath in
            if let filePath {
                MarkdownEditorView(fileURL: URL(fileURLWithPath: filePath))
                    .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            } else {
                Text("未选择Markdown文件")
            }
        }
        .defaultSize(width: 1080, height: 760)
        .restorationBehavior(.disabled)

        WindowGroup(id: "nodemarkdown-editor", for: String.self) { $filePath in
            if let filePath {
                NodeMarkdownEditorView(fileURL: URL(fileURLWithPath: filePath))
                    .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            } else {
                Text("未选择NodeMarkdown文件")
            }
        }
        .defaultSize(width: 1080, height: 760)
        .restorationBehavior(.disabled)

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
        #endif
    }

    #if os(macOS)
    private func closeChildWindowsBeforeTerminate() {
        for window in NSApplication.shared.windows {
            if window.title.hasPrefix("📝·Markdown") {
                window.close()
            }
        }
    }
    #endif
}

private enum ATeachingWindowID {
    static let main = "main-window"
}

enum ATeachingExternalMarkdownWindowID {
    static let markdownEditor = "markdown-editor"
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

        Task(priority: .utility) {
            _ = try? ArchiveStorage.ensureArchiveRoot()
        }
        MarkdownFontCatalog.shared.prewarmIfNeeded()
        TeachingBackupScheduler.shared.bootstrapIfNeeded()
        TeachingCourseConsistencyScheduler.shared.bootstrapIfNeeded()
    }
}

#if os(macOS)
@MainActor
private enum ATeachingExternalMarkdownOpenRouter {
    static let didReceiveMarkdownFilesNotification = Notification.Name("ATeachingExternalMarkdownOpenRouter.didReceiveMarkdownFiles")
    private(set) static var hasReceivedExternalMarkdownOpen = false

    static func enqueue(_ urls: [URL], forwarded: Bool = false) {
        let filePaths = urls
            .filter(isMarkdownFile(_:))
            .map(\.path)
        guard !filePaths.isEmpty else { return }
        if !forwarded, let peer = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "Han.ATeaching")
            .filter({ $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
                && ($0.launchDate ?? .distantFuture) < (NSRunningApplication.current.launchDate ?? .distantPast) })
            .min(by: { ($0.launchDate ?? .distantFuture) < ($1.launchDate ?? .distantFuture) }) {
            guard let applicationURL = peer.bundleURL else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = false
            configuration.activates = true
            NSWorkspace.shared.open(urls.filter(isMarkdownFile(_:)), withApplicationAt: applicationURL,
                                    configuration: configuration) { _, error in
                Task { @MainActor in
                    if let error {
                        TeachingDebugLogStore.append("MD转交失败：\(error.localizedDescription)", category: "Markdown.Open", force: true)
                        let alert = NSAlert()
                        alert.messageText = "无法向已运行的授课打开文件"
                        alert.informativeText = error.localizedDescription
                        alert.runModal()
                    } else {
                        NSApp.terminate(nil)
                    }
                }
            }
            return
        }
        hasReceivedExternalMarkdownOpen = true
        for path in filePaths {
            ExternalMarkdownWindowPresenter.presentSingleMarkdownWindow(fileURL: URL(fileURLWithPath: path))
        }
        NotificationCenter.default.post(name: didReceiveMarkdownFilesNotification, object: nil)
    }

    static func isMarkdownFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }
}

@MainActor
private final class ATeachingMacApplicationDelegate: NSObject, NSApplicationDelegate {
    #if DEBUG
    private var screenCastListenerProbe: ScreenCastService?
    #endif

    private var forwardedSecurityScopedURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receiveForwardedMarkdown(_:)),
            name: Notification.Name("Han.ATeaching.openMarkdownInExistingInstance"),
            object: nil
        )
    }

    @objc private func receiveForwardedMarkdown(_ notification: Notification) {
        guard let payload = notification.object as? String,
              payload.hasPrefix(String(ProcessInfo.processInfo.processIdentifier) + ":"),
              let separator = payload.firstIndex(of: ":"),
              let data = Data(base64Encoded: String(payload[payload.index(after: separator)...])),
              let bookmarks = try? JSONDecoder().decode([Data].self, from: data) else { return }
        let urls = bookmarks.compactMap { bookmark -> URL? in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            if url.startAccessingSecurityScopedResource() { forwardedSecurityScopedURLs.append(url) }
            return url
        }
        ATeachingExternalMarkdownOpenRouter.enqueue(urls, forwarded: true)
    }

    private var inputDiagnosticMonitor: Any?
    private var inputDiagnosticLastSample: TimeInterval = 0

    private func installInputDiagnostics() {
        inputDiagnosticMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.inputDiagnosticLastSample >= 1 {
                self.inputDiagnosticLastSample = now
                let window = event.window ?? NSApp.keyWindow
                let hit = event.window?.contentView.map { $0.hitTest($0.convert(event.locationInWindow, from: nil)) }
                TeachingDebugLogStore.append("event=\(event.type) window=\(window?.windowNumber ?? -1) key=\(window?.isKeyWindow ?? false) modal=\(NSApp.modalWindow?.windowNumber ?? -1) sheet=\(window?.attachedSheet?.windowNumber ?? -1) responder=\(String(describing: window?.firstResponder.map { type(of: $0) })) hit=\(String(describing: hit.flatMap { $0 }.map { type(of: $0) }))", category: "App.InputRoute", force: true)
            }
            return event
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installInputDiagnostics()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--screen-cast-listener-probe") {
            runScreenCastListenerProbe()
            return
        }
        #endif
        TeachingAppearanceIcon.shared.start()
        Task { await ATeachingLaunchBootstrapper.bootstrapIfNeeded() }
        ATeachingMacLaunchMainWindowGate.scheduleAutomaticOpenIfNeeded()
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
        ATeachingExternalMarkdownOpenRouter.enqueue(urls)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        guard ATeachingExternalMarkdownOpenRouter.isMarkdownFile(url) else { return false }
        ATeachingExternalMarkdownOpenRouter.enqueue([url])
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        ATeachingMacMainWindowPresenter.ensureMainWindowVisible()
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(
            title: AppDisplayTitle.defaultMainWindowTitle,
            action: #selector(showMainWindowFromDockMenu(_:)),
            keyEquivalent: ""
        )
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func showMainWindowFromDockMenu(_ sender: Any?) {
        ATeachingMacMainWindowPresenter.ensureMainWindowVisible()
    }
}

@MainActor
private enum ATeachingMacLaunchMainWindowGate {
    private static var pendingAutomaticOpen: DispatchWorkItem?
    private static var didSuppressForExternalMarkdownOpen = false

    static func scheduleAutomaticOpenIfNeeded() {
        pendingAutomaticOpen?.cancel()
        let workItem = DispatchWorkItem {
            guard !didSuppressForExternalMarkdownOpen,
                  !ATeachingExternalMarkdownOpenRouter.hasReceivedExternalMarkdownOpen else {
                return
            }
            ATeachingMacMainWindowPresenter.ensureMainWindowVisible(markAsAutomaticLaunch: true)
        }
        pendingAutomaticOpen = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: workItem)
    }

    /// 外部Markdown打开已接管启动流程：取消自动开主窗口，并清理刚被SwiftUI为本次打开事件创建的主窗口。
    static func suppressForExternalMarkdownOpen() {
        didSuppressForExternalMarkdownOpen = true
        pendingAutomaticOpen?.cancel()
        pendingAutomaticOpen = nil
        ATeachingMacMainWindowPresenter.closeMainWindowsOpenedForExternalMarkdown()
    }
}

@MainActor
private enum ATeachingMacMainWindowPresenter {
    private static var fallbackWindow: NSWindow?
    private static var automaticLaunchWindow: NSWindow?
    private static var automaticLaunchWindowOpenedAt: Date?

    static func ensureMainWindowVisible(markAsAutomaticLaunch: Bool = false) {
        if focusMainWindow() {
            return
        }
        presentFallbackMainWindow(markAsAutomaticLaunch: markAsAutomaticLaunch)
    }

    @discardableResult
    static func focusMainWindow() -> Bool {
        if let fallbackWindow {
            show(fallbackWindow)
            return true
        }
        guard let window = NSApplication.shared.windows.first(where: { window in
            window.identifier?.rawValue == ATeachingWindowID.main ||
            AppDisplayTitle.isMainWindowTitle(window.title)
        }) else {
            return false
        }

        show(window)
        return true
    }

    private static func presentFallbackMainWindow(markAsAutomaticLaunch: Bool) {
        if let fallbackWindow {
            show(fallbackWindow)
            if markAsAutomaticLaunch {
                automaticLaunchWindow = fallbackWindow
                automaticLaunchWindowOpenedAt = Date()
            }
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
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()
        window.contentView = NSHostingView(rootView: MacFallbackMainWindowRoot())
        fallbackWindow = window
        if markAsAutomaticLaunch {
            automaticLaunchWindow = window
            automaticLaunchWindowOpenedAt = Date()
        }
        show(window)
    }

    /// 外部Markdown打开时清理多余主窗口：刚自动弹出的主窗口和SwiftUI为打开事件新建的主窗口都关闭，
    /// 只有用户已在使用的fallback主窗口保留。主窗口最多只有一个。
    static func closeMainWindowsOpenedForExternalMarkdown() {
        closeAutomaticLaunchWindowIfFresh()
        closeStrayMainWindows()
    }

    /// 关闭除fallback主窗口之外的所有主窗口。SwiftUI会为访达打开事件异步新建主窗口，
    /// 因此在事件后延时多轮兜底清理。
    static func closeStrayMainWindows() {
        for window in NSApplication.shared.windows {
            guard isMainWindow(window) else { continue }
            if window === fallbackWindow { continue }
            window.close()
        }
    }

    static func scheduleStrayMainWindowCleanup() {
        for delay in [0.7, 1.5, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                closeStrayMainWindows()
            }
        }
    }

    private static func closeAutomaticLaunchWindowIfFresh() {
        if let window = automaticLaunchWindow,
           let openedAt = automaticLaunchWindowOpenedAt,
           Date().timeIntervalSince(openedAt) < 4 {
            window.close()
            if fallbackWindow === window {
                fallbackWindow = nil
            }
        }
        automaticLaunchWindow = nil
        automaticLaunchWindowOpenedAt = nil
    }

    private static func show(_ window: NSWindow) {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func isMainWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == ATeachingWindowID.main ||
        AppDisplayTitle.isMainWindowTitle(window.title)
    }
}

private struct MacFallbackMainWindowRoot: View {
    var body: some View {
        ATeachingRootWindowView()
            .environment(\.font, .system(size: 14, weight: .regular))
                .modifier(TeachingSkinAppearance())
            .task {
                await ATeachingLaunchBootstrapper.bootstrapIfNeeded()
            }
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
