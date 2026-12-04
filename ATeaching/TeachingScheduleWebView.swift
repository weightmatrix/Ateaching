import SwiftUI
import WebKit

struct TeachingScheduleWebView: View {
    let blendsWithWindow: Bool

    @State private var reloadID = UUID()
    @State private var failure: String?

    var body: some View {
        GeometryReader { geometry in
            ScheduleWebSurface(
                pageZoom: min(1, max(0.55, geometry.size.width / 1060)),
                blendsWithWindow: blendsWithWindow
            ) { failure = $0 }
        }
            .clipShape(RoundedRectangle(cornerRadius: blendsWithWindow ? 16 : 0))
            .id(reloadID)
            .overlay {
                if let failure {
                    VStack(spacing: 12) {
                        Text("排课加载失败").font(.headline)
                        Text(failure).foregroundStyle(.secondary)
                        Button("重新加载") {
                            self.failure = nil
                            reloadID = UUID()
                        }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
    }
}

private struct ScheduleWebSurface {
    let pageZoom: CGFloat
    let blendsWithWindow: Bool
    let onFailure: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(coordinator, name: "teachingWebsite")
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            if (location.origin === 'https://zhibenwang.com' && location.pathname.startsWith('/app/')) {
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
        let onFailure: (String?) -> Void
        private var handoff: Task<Void, Never>?
        private var websiteTeacherID: UUID?
        private var completedTeacherID: UUID?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  isScheduleURL(message.frameInfo.request.url),
                  message.frameInfo.request.url?.path.hasPrefix("/app/") == true,
                  let event = message.body as? String else { return }
            if event == "archive-pending" {
                NotificationCenter.default.post(name: .teachingScheduleInboxChanged, object: nil)
            } else if event == "students-changed" {
                NotificationCenter.default.post(name: .teachingScheduleStudentsChanged, object: nil)
            } else if event == "signed-out" {
                handoff?.cancel()
                websiteTeacherID = nil
                completedTeacherID = nil
                do {
                    let previous = TeachingScheduleConnection.load()
                    try TeachingScheduleConnection.save(nil)
                    TeachingScheduleConnection.expectsWebsiteLink = false
                    TeachingScheduleConnection.websiteTeacherID = nil
                    NotificationCenter.default.post(name: .teachingScheduleConnectionChanged, object: nil)
                    if let previous { Task { try? await previous.revoke() } }
                } catch { onFailure(error.localizedDescription) }
            } else if event.hasPrefix("teacher:"),
                      let teacher = UUID(uuidString: String(event.dropFirst(8))),
                      let webView = message.webView {
                if teacher == websiteTeacherID, handoff != nil || completedTeacherID == teacher { return }
                handoff?.cancel()
                websiteTeacherID = teacher
                TeachingScheduleConnection.expectsWebsiteLink = true
                TeachingScheduleConnection.websiteTeacherID = teacher
                handoff = Task { [weak self, weak webView] in
                    guard let self, let webView else { return }
                    defer { if self.websiteTeacherID == teacher { self.handoff = nil } }
                    do {
                        let existing = TeachingScheduleConnection.load()
                        let existingStatus = try await existing?.statusDetails()
                        if existingStatus?.teacherID == teacher, existingStatus?.websiteLogin == true {
                            try Task.checkCancellation()
                        } else {
                            let challenge = try await TeachingScheduleConnection.request()
                            try Task.checkCancellation()
                            let approved = try await webView.callAsyncJavaScript(
                                "return await window.__lizhibenTeachingApprove(code, secret);",
                                arguments: ["code": challenge.code.uuidString, "secret": challenge.secret],
                                in: nil, contentWorld: .page
                            ) as? Bool
                            guard approved == true,
                                  try await challenge.statusDetails().teacherID == teacher else {
                                throw TeachingScheduleStudentSync.failure("排课网站暂未确认联动，请重新加载网页后再试。")
                            }
                            try Task.checkCancellation()
                            guard TeachingScheduleConnection.websiteTeacherID == teacher else { return }
                            try TeachingScheduleConnection.save(challenge)
                            if let existing { Task { try? await existing.revoke() } }
                        }
                        self.completedTeacherID = teacher
                        NotificationCenter.default.post(name: .teachingScheduleConnectionChanged, object: nil)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.onFailure(error.localizedDescription)
                    }
                }
            }
        }

        func stop(_ webView: WKWebView) {
            handoff?.cancel()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "teachingWebsite")
        }

        init(onFailure: @escaping (String?) -> Void) {
            self.onFailure = onFailure
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onFailure(nil)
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
