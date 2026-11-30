import SwiftUI
import WebKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ImmersiveMarkdownEditor: View {
    @Binding var source: MarkdownEditorSource
    @Binding var targetOffset: Int?
    let quickInputSettings: MarkdownQuickInputSettings
    let style: MarkdownDocumentStyle
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge
    let directory: URL
    let initialLine: Int
    var onScroll: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var failed = false

    var body: some View {
        if failed {
            ContentUnavailableView("无法打开沉浸编辑", systemImage: "exclamationmark.triangle",
                                   description: Text("可从渲染模式菜单返回原编辑器。"))
        } else {
            ImmersiveMarkdownSurface(
                source: $source, targetOffset: $targetOffset, quickInputSettings: quickInputSettings, style: style, dark: colorScheme == .dark,
                activeSearchRange: activeSearchRange, commitBridge: commitBridge,
                directory: directory, initialLine: initialLine, onScroll: onScroll, onFailure: { failed = true }
            )
        }
    }
}

#if os(macOS)
private typealias ImmersiveMarkdownRepresentable = NSViewRepresentable
#else
private typealias ImmersiveMarkdownRepresentable = UIViewRepresentable
#endif

private struct ImmersiveMarkdownSurface: ImmersiveMarkdownRepresentable {
    @Binding var source: MarkdownEditorSource
    @Binding var targetOffset: Int?
    let quickInputSettings: MarkdownQuickInputSettings
    let style: MarkdownDocumentStyle
    let dark: Bool
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge
    let directory: URL
    let initialLine: Int
    let onScroll: (Int) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeWebView() }
    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.update(self) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close() }
    #else
    func makeUIView(context: Context) -> WKWebView { context.coordinator.makeWebView() }
    func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.update(self) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close() }
    #endif

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private var parent: ImmersiveMarkdownSurface
        private weak var webView: WKWebView?
        private var indexURL: URL?
        private var ready = false
        private var didOpen = false
        private var epoch = 0
        private var lastPublished: MarkdownEditorSource?
        private var editableSource = NSMutableString()
        private var lastQuickInputSettings: MarkdownQuickInputSettings?
        private var lastStyle: MarkdownDocumentStyle?
        private var lastDark: Bool?
        private var lastSearchRange: NSRange?
        private var lastTarget: Int?
        private var timeout: Task<Void, Never>?
        private var viewportLine: Int

        init(_ parent: ImmersiveMarkdownSurface) {
            self.parent = parent
            viewportLine = parent.initialLine
        }

        func makeWebView() -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(ImmersiveMarkdownImageLoader(directory: parent.directory),
                                              forURLScheme: "ateaching-md-image")
            configuration.userContentController.add(self, name: "immersive")
            let view = WKWebView(frame: .zero, configuration: configuration)
            webView = view
            view.navigationDelegate = self
            if let directory = Bundle.main.url(forResource: "ImmersiveMarkdown", withExtension: "bundle") {
                let url = directory.appendingPathComponent("index.html")
                indexURL = url
                view.loadFileURL(url, allowingReadAccessTo: directory.deletingLastPathComponent())
            } else {
                Task { @MainActor [weak self] in self?.fail() }
            }
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self, !self.ready else { return }
                self.fail()
            }
            return view
        }

        func close() {
            timeout?.cancel()
            parent.commitBridge.commitPendingText()
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "immersive")
            webView?.navigationDelegate = nil
            webView = nil
        }

        func update(_ parent: ImmersiveMarkdownSurface) {
            self.parent = parent
            sync()
        }

        private func sync() {
            guard ready else { return }
            if parent.source != lastPublished {
                epoch += 1
                editableSource = NSMutableString(string: parent.source.text)
                lastPublished = parent.source
                lastSearchRange = nil
                lastTarget = nil
                send("window.immersive.open(text, epoch, line, diagramURL)", [
                    "text": parent.source.text, "epoch": epoch, "line": viewportLine,
                    "diagramURL": markdownWebAssetURL(fileName: "mermaid.min.js")?.absoluteString ?? ""
                ])
                didOpen = true
            }
            if parent.quickInputSettings != lastQuickInputSettings,
               let data = try? JSONEncoder().encode(parent.quickInputSettings),
               let rules = String(data: data, encoding: .utf8) {
                send("window.immersive.quickInput(JSON.parse(rules))", ["rules": rules])
                lastQuickInputSettings = parent.quickInputSettings
            }
            if parent.style != lastStyle || parent.dark != lastDark {
                var properties = [String: String]()
                properties["--indent"] = "\(parent.style.progressivelyIndentHeadings ? parent.style.progressiveIndentStep : 0)px"
                let marker = MarkdownColorRecord(color: parent.style.listMarkerColor, semanticColor: nil)
                let rgb = [marker.red, marker.green, marker.blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
                properties["--list-marker-color"] = "rgb(\(rgb[0]), \(rgb[1]), \(rgb[2]))"
                setStyle(parent.style.body, for: "body", properties: &properties)
                setStyle(parent.style.comment, for: "comment", properties: &properties)
                for level in 1...6 {
                    setStyle(parent.style.headingStyle(level: level), for: "h\(level)", properties: &properties)
                }
                send("window.immersive.style(properties, dark)", ["properties": properties, "dark": parent.dark])
                lastStyle = parent.style
                lastDark = parent.dark
            }
            let range = parent.activeSearchRange
            let start = range?.location ?? -1
            let end = range.map(NSMaxRange) ?? -1
            if let offset = parent.targetOffset, offset != lastTarget {
                lastTarget = offset
                send("window.immersive.reveal(offset, start, end)", ["offset": offset, "start": start, "end": end])
                Task { @MainActor [weak self] in
                    guard let self, self.parent.targetOffset == offset else { return }
                    self.parent.targetOffset = nil
                }
                lastSearchRange = range
            } else {
                if parent.targetOffset == nil { lastTarget = nil }
                if lastSearchRange != range {
                    lastSearchRange = range
                    send("window.immersive.highlight(start, end)", ["start": start, "end": end])
                }
            }
        }

        private func setStyle(_ role: MarkdownRoleStyle, for name: String, properties: inout [String: String]) {
            let font = role.fontName.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"",
                                                                                                      with: "\\\"")
            properties["--\(name)-font"] = role.fontName == appleSystemMonospacedFontName
                ? "ui-monospace, monospace" : "\"\(font)\", monospace"
            properties["--\(name)-size"] = "\(role.fontSize)px"
            guard role.semanticColor != .adaptiveBlackWhite,
                  let components = role.renderedColor.cgColor?.components else { return }
            let rgb = components.count >= 3 ? Array(components.prefix(3)) : Array(repeating: components.first ?? 0, count: 3)
            properties["--\(name)-color"] = "rgb(\(rgb.map { String(Int((min(1, max(0, $0)) * 255).rounded())) }.joined(separator: ",")))"
        }

        private func send(_ script: String, _ values: [String: Any]) {
            webView?.callAsyncJavaScript(script, arguments: values, in: nil, in: .page) { [weak self] result in
                if case .failure = result { self?.fail() }
            }
        }

        private func publishSource() {
            var snapshot = MarkdownEditorSource()
            snapshot.text = editableSource as String
            lastPublished = snapshot
            parent.source = snapshot
        }

        private func fail() {
            guard webView != nil else { return }
            parent.commitBridge.commitPendingText()
            parent.onFailure()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any],
                  let kind = data["kind"] as? String else { return }
            if kind == "ready", !ready {
                timeout?.cancel()
                ready = true
                parent.commitBridge.commitHandler = { [weak self] in self?.publishSource() }
                sync()
                return
            }
            guard didOpen, data["epoch"] as? Int == epoch else { return }
            if kind == "scroll", let line = data["line"] as? Int {
                viewportLine = line
                parent.onScroll(line)
            }
            if kind == "link", let text = data["url"] as? String, let url = URL(string: text),
               let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
                #if os(macOS)
                NSWorkspace.shared.open(url)
                #else
                UIApplication.shared.open(url)
                #endif
            }
            if kind == "edit", let changes = data["changes"] as? [[Any]], !changes.isEmpty {
                var edits: [(NSRange, String)] = []
                var previousEnd = 0
                for change in changes {
                    guard change.count == 3, let start = change[0] as? Int, let end = change[1] as? Int,
                          let text = change[2] as? String,
                          start >= previousEnd, end >= start, end <= editableSource.length else {
                        fail()
                        return
                    }
                    edits.append((NSRange(location: start, length: end - start), text))
                    previousEnd = end
                }
                for (range, replacement) in edits.reversed() {
                    editableSource.replaceCharacters(in: range, with: replacement)
                }
                parent.commitBridge.markDirty()
                if parent.commitBridge.isOutlineVisible {
                    parent.commitBridge.commitPendingText()
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.targetFrame?.isMainFrame == true && action.request.url == indexURL ? .allow : .cancel
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail() }
    }
}

private final class ImmersiveMarkdownImageLoader: NSObject, WKURLSchemeHandler {
    private let directory: URL
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(directory: URL) { self.directory = directory }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let request = urlSchemeTask.request.url, request.host == "relative",
              let path = URLComponents(url: request, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let directory = self.directory
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        requests[key] = Task { @MainActor [weak self] in
            let payload = await Task.detached(priority: .utility) {
                Self.readImage(path: path.removingPercentEncoding ?? path, directory: directory)
            }.value
            guard !Task.isCancelled, let self, self.requests.removeValue(forKey: key) != nil else { return }
            guard let (data, type) = payload else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            urlSchemeTask.didReceive(URLResponse(url: request, mimeType: type,
                                               expectedContentLength: data.count, textEncodingName: nil))
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(urlSchemeTask as AnyObject))?.cancel()
    }

    nonisolated private static func readImage(path: String, directory: URL) -> (Data, String)? {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard url.pathComponents.starts(with: root.pathComponents),
              values?.isRegularFile == true, let size = values?.fileSize, size <= 32 * 1024 * 1024,
              let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              type != .svg, let mime = type.preferredMIMEType,
              let data = try? Data(contentsOf: url) else { return nil }
        return (data, mime)
    }
}
