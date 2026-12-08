import SwiftUI

#if os(macOS)
import AppKit
import WebKit

// MARK: - 画图引擎桥接协议 - v1 - 统一 Excalidraw 与后续 draw.io 引擎的导出与二次编辑接口
@MainActor
protocol DrawingBoardEngineController: AnyObject {
    func requestExport()
    func clearCanvas()
    func loadSceneJSON(_ json: String)
}

@MainActor
final class ExcalidrawBoardBridge: NSObject, WKScriptMessageHandler, DrawingBoardEngineController {
    weak var webView: WKWebView?
    var initialSceneJSON: String?
    var onExportCompleted: ((URL?, String?) -> Void)?
    var onStatusMessage: ((String?) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "drawingBoard",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            if let initialSceneJSON, !initialSceneJSON.isEmpty {
                loadSceneJSON(initialSceneJSON)
            }
        case "exportResult":
            let ok = body["ok"] as? Bool ?? false
            guard ok,
                  let base64 = body["pngBase64"] as? String,
                  let pngData = Data(base64Encoded: base64) else {
                let err = body["error"] as? String ?? "画布为空，无法插入"
                onStatusMessage?(err)
                return
            }
            let sceneJSON = body["scene"] as? String
            let fileURL = saveExportedPNG(pngData, sceneJSON: sceneJSON)
            onExportCompleted?(fileURL, sceneJSON)
        default:
            break
        }
    }

    func requestExport() {
        webView?.evaluateJavaScript("window.ATeachingDrawingBoard?.requestFinish?.()")
    }

    func clearCanvas() {
        webView?.evaluateJavaScript("window.ATeachingDrawingBoard?.clearCanvas?.()")
    }

    func loadSceneJSON(_ json: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: [json]),
              let arrayLiteral = String(data: data, encoding: .utf8) else { return }
        let js = "window.ATeachingDrawingBoard?.loadScene?.(\(arrayLiteral)[0])"
        webView?.evaluateJavaScript(js)
    }

    private func saveExportedPNG(_ pngData: Data, sceneJSON: String?) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ATeachingDrawings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let pngURL = dir.appendingPathComponent("drawing-\(stamp).png")
        do {
            try pngData.write(to: pngURL, options: .atomic)
            if let sceneJSON, !sceneJSON.isEmpty {
                let sidecarURL = pngURL.deletingPathExtension().appendingPathExtension("excalidraw")
                try? sceneJSON.data(using: .utf8)?.write(to: sidecarURL, options: .atomic)
            }
            return pngURL
        } catch {
            return nil
        }
    }
}

private final class ExcalidrawBundleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let bundleURL: URL

    init(bundleURL: URL) {
        self.bundleURL = bundleURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        var relativePath = url.path
        if relativePath.isEmpty || relativePath == "/" {
            relativePath = "/index.html"
        }
        while relativePath.hasPrefix("/") {
            relativePath.removeFirst()
        }
        let fileURL = bundleURL.appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: fileURL) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = Self.mimeType(for: fileURL.pathExtension.lowercased())
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mime,
                "Content-Length": "\(data.count)",
                "Access-Control-Allow-Origin": "*",
            ]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html": "text/html; charset=utf-8"
        case "js", "mjs": "application/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "ttf": "font/ttf"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        default: "application/octet-stream"
        }
    }
}

struct ExcalidrawWebView: NSViewRepresentable {
    let bridge: ExcalidrawBoardBridge

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(bridge, name: "drawingBoard")

        if let bundleURL = Bundle.main.url(forResource: "ExcalidrawBoard", withExtension: "bundle") {
            config.setURLSchemeHandler(ExcalidrawBundleSchemeHandler(bundleURL: bundleURL), forURLScheme: "ateaching-board")
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        bridge.webView = webView

        if let url = URL(string: "ateaching-board://app/index.html") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "drawingBoard")
    }
}

// MARK: - Excalidraw 物理画图视图 - v1 - 极简边框最大化可画区域，保留手绘与物理元件库
struct ExcalidrawDrawingBoardSheet: View {
    let initialSceneURL: URL?
    let onComplete: (URL?) -> Void

    @State private var bridge = ExcalidrawBoardBridge()
    @State private var statusMessage: String?

    init(initialSceneURL: URL? = nil, onComplete: @escaping (URL?) -> Void) {
        self.initialSceneURL = initialSceneURL
        self.onComplete = onComplete
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("物理画图")
                    .font(.system(size: 13, weight: .semibold))
                Text("Excalidraw · 支持手绘与右侧素材库物理元件")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("清空") {
                    statusMessage = nil
                    bridge.clearCanvas()
                }
                .controlSize(.small)
                Button("取消") {
                    onComplete(nil)
                }
                .controlSize(.small)
                Button("完成插入") {
                    statusMessage = nil
                    bridge.requestExport()
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            ExcalidrawWebView(bridge: bridge)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if let initialSceneURL,
               let json = try? String(contentsOf: initialSceneURL, encoding: .utf8) {
                bridge.initialSceneJSON = json
            }
            bridge.onStatusMessage = { msg in
                statusMessage = msg
            }
            bridge.onExportCompleted = { url, _ in
                onComplete(url)
            }
        }
    }
}
#endif
