import SwiftUI
import WebKit

struct TeachingScheduleWebView: View {
    let blendsWithWindow: Bool

    @State private var reloadID = UUID()
    @State private var session: TeachingScheduleSession?
    @State private var tokens: TeachingScheduleSession.Tokens?
    @State private var teacherPageReady = false
    @State private var failure: String?
    @State private var showsProjectSettings = false

    var body: some View {
        Group {
            if let session, let tokens {
                GeometryReader { geometry in
                    ScheduleWebSurface(
                        pageZoom: min(1, max(0.55, geometry.size.width / 1060)),
                        blendsWithWindow: blendsWithWindow,
                        tokens: tokens,
                        teacherID: session.teacherID,
                        onReady: { teacherPageReady = true },
                        onFailure: { failure = $0 },
                        onSignOut: { try? session.signOut(notice: "教师端已退出，请重新登录。") }
                    )
                    .opacity(teacherPageReady && failure == nil ? 1 : 0)
                    .allowsHitTesting(teacherPageReady && failure == nil)
                    .accessibilityHidden(!teacherPageReady || failure != nil)
                }
                .clipShape(RoundedRectangle(cornerRadius: blendsWithWindow ? 16 : 0))
            } else {
                Color.clear
            }
        }
        .overlay {
            if let failure {
                VStack(spacing: 12) {
                    Text(failure).font(.headline)
                    Button("前往项目设置") { showsProjectSettings = true }
                    if TeachingScheduleSession.load() != nil {
                        Button("重新加载") { reloadID = UUID() }
                    }
                }
                .padding()
            } else if !teacherPageReady {
                ProgressView("正在加载教师端")
            }
        }
        .sheet(isPresented: $showsProjectSettings) {
            NavigationStack {
                ProjectUsageSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showsProjectSettings = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 540, minHeight: 460)
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingScheduleConnectionChanged)) { _ in
            session = nil
            tokens = nil
            teacherPageReady = false
            reloadID = UUID()
        }
        .task(id: reloadID) {
            teacherPageReady = false
            tokens = nil
            session = TeachingScheduleSession.load()
            failure = nil
            guard let session else {
                failure = TeachingScheduleSession.signInNotice ?? "请在项目设置登录排课教师账号。"
                return
            }
            do {
                let credentials = try await session.webTokens()
                try Task.checkCancellation()
                tokens = credentials
                try await Task.sleep(for: .seconds(25))
                if !teacherPageReady, failure == nil {
                    failure = "教师端未完成加载，请重试。"
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct ScheduleWebSurface {
    let pageZoom: CGFloat
    let blendsWithWindow: Bool
    let tokens: TeachingScheduleSession.Tokens
    let teacherID: UUID
    let onReady: () -> Void
    let onFailure: (String) -> Void
    let onSignOut: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(teacherID: teacherID, onReady: onReady, onFailure: onFailure, onSignOut: onSignOut)
    }

    func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(coordinator, name: "teachingWebsite")
        let sessionJSON = String(decoding: (try? JSONEncoder().encode(tokens)) ?? Data(), as: UTF8.self)
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            if (location.origin === 'https://zhibenwang.com' && location.pathname.startsWith('/app/')) {
                if (sessionStorage.getItem('schedule_tab_auth:login_mode') !== 'tab') {
                    const tokens = \(sessionJSON);
                    sessionStorage.setItem('schedule_tab_auth:login_mode', 'tab');
                    sessionStorage.setItem('schedule_tab_auth:access_token', tokens.access);
                    sessionStorage.setItem('schedule_tab_auth:refresh_token', tokens.refresh ?? '');
                }
                window.__lizhibenTeachingNotify = event =>
                    window.webkit.messageHandlers.teachingWebsite.postMessage(event);
            }
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        if blendsWithWindow {
            let clearPageBackground = WKUserScript(
                source: """
                if (location.origin === 'https://zhibenwang.com' && location.pathname.startsWith('/app/')) {
                    const style = document.createElement('style');
                    style.textContent = 'html, body { background: transparent !important; }';
                    document.head.appendChild(style);
                }
                """,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
            configuration.userContentController.addUserScript(clearPageBackground)
        }

        let view = WKWebView(frame: .zero, configuration: configuration)
        if blendsWithWindow {
            #if os(macOS)
            view.setValue(false, forKey: "drawsBackground")
            #else
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.backgroundColor = .clear
            #endif
        }
        view.pageZoom = pageZoom
        view.navigationDelegate = coordinator
        view.uiDelegate = coordinator
        view.load(URLRequest(url: URL(string: "https://zhibenwang.com/app/")!))
        return view
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let teacherID: UUID
        let onReady: () -> Void
        let onFailure: (String) -> Void
        let onSignOut: () -> Void

        init(teacherID: UUID, onReady: @escaping () -> Void, onFailure: @escaping (String) -> Void,
             onSignOut: @escaping () -> Void) {
            self.teacherID = teacherID
            self.onReady = onReady
            self.onFailure = onFailure
            self.onSignOut = onSignOut
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.protocol == "https", origin.host == "zhibenwang.com",
                  origin.port == 0 || origin.port == 443,
                  message.frameInfo.request.url?.path.hasPrefix("/app/") == true,
                  let event = message.body as? String else { return }
            if event == "archive-pending" {
                NotificationCenter.default.post(name: .teachingScheduleInboxChanged, object: nil)
            } else if event == "students-changed" {
                NotificationCenter.default.post(name: .teachingScheduleStudentsChanged, object: nil)
            } else if event == "signed-out" {
                onSignOut()
            } else if event.hasPrefix("teacher:") {
                guard UUID(uuidString: String(event.dropFirst(8))) == teacherID else {
                    onFailure("教师端账号与项目设置不一致。")
                    return
                }
                onReady()
            }
        }

        func stop(_ webView: WKWebView) {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "teachingWebsite")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onFailure("网页进程已结束。")
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(isScheduleURL(action.request.url) ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for action: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if action.targetFrame == nil, isScheduleURL(action.request.url) {
                webView.load(action.request)
            }
            return nil
        }

        private func report(_ error: Error) {
            let error = error as NSError
            guard error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled else { return }
            onFailure(error.localizedDescription)
        }

        private func isScheduleURL(_ url: URL?) -> Bool {
            url?.scheme == "https" && url?.host == "zhibenwang.com" &&
                (url?.port == nil || url?.port == 443)
        }
    }
}

#if os(macOS)
extension ScheduleWebSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop(view)
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if abs(nsView.pageZoom - pageZoom) > 0.005 {
            nsView.pageZoom = pageZoom
        }
    }
}
#else
extension ScheduleWebSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop(view)
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if abs(uiView.pageZoom - pageZoom) > 0.005 {
            uiView.pageZoom = pageZoom
        }
    }
}
#endif
