// [暂时] 普通 MD 离线诊断，仅由 performance.py 编译。
import AppKit
import WebKit

@MainActor final class Probe: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var view: WKWebView!
    let buffer = NSMutableString(capacity: 0)
    var timings = [Double]()
    var started = ProcessInfo.processInfo.systemUptime

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "immersive")
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 900), configuration: config)
        window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.alphaValue = 0.001
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        started = ProcessInfo.processInfo.systemUptime
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let data = message.body as? [String: Any], let kind = data["kind"] as? String else { return }
        switch kind {
        case "ready":
            print("WebKit 加载至 ready 用时 \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms。")
            Task { @MainActor in
                do {
                    let manual = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
                    let result = try await view.callAsyncJavaScript("return await window.measureMarkdown(manual, selected)",
                        arguments: ["manual": manual, "selected": Array(CommandLine.arguments.dropFirst(3))], contentWorld: .page)
                    guard let report = result as? String, !timings.isEmpty else { exit(2) }
                    print(report)
                    timings.sort()
                    print(String(format: "\nSwift 收到 %d 次编辑，校验与可变字符串替换 P95 %.3f ms，最大 %.3f ms。",
                                 timings.count, timings[(timings.count * 95 - 1) / 100], timings.last!))
                    exit(0)
                } catch { print(error); exit(3) }
            }
        case "resetProbe":
            buffer.setString(data["source"] as! String)
        case "edit":
            let begin = ProcessInfo.processInfo.systemUptime
            for change in (data["changes"] as! [[Any]]).reversed() {
                let from = change[0] as! Int
                let to = change[1] as! Int
                guard from >= 0, from <= to, to <= buffer.length else { exit(4) }
                buffer.replaceCharacters(in: NSRange(location: from, length: to - from), with: change[2] as! String)
            }
            timings.append((ProcessInfo.processInfo.systemUptime - begin) * 1000)
        case "checkProbe":
            guard buffer.isEqual(to: data["source"] as! String) else { exit(5) }
        default: break
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let probe = Probe()
    app.delegate = probe
    app.run()
}
