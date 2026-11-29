import AppKit
import WebKit

@MainActor final class Smoke: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var view: WKWebView!
    let path = URL(fileURLWithPath: CommandLine.arguments[1])
    let diagram = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
    let fixture = "# 标题\r\n\n## 下级\n\n正文 **粗体** 与 $x^2$。😀\n\n| 甲 | 乙 |\n|---|---|\n| 一 | 二 |\n\n- [ ] 作业\n\n$$\n\\frac{a}{b}\n$$\n\n# 后续\n"
    var edits = [[[Any]]]()
    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "immersive")
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 900), configuration: config)
        window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        view.loadFileURL(path, allowingReadAccessTo: path.deletingLastPathComponent().deletingLastPathComponent())
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { fputs("WKWebView timeout\n", stderr); exit(1) }
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let data = message.body as? [String: Any], let kind = data["kind"] as? String else { return }
        if kind == "edit", let changes = data["changes"] as? [[Any]] { edits.append(changes) }
        guard kind == "ready" else { return }
        Task { @MainActor in
            do {
                let document = fixture + (diagram == nil ? "" : "\n```mermaid\ngraph LR; A-->B\n```\n")
                _ = try await view.callAsyncJavaScript("window.immersive.open(source, 1, 0, diagram)",
                    arguments: ["source": document, "diagram": diagram?.absoluteString ?? ""], contentWorld: .page)
                _ = try await view.callAsyncJavaScript("window.immersive.style(properties, true)",
                    arguments: ["properties": ["--body-size": "16px"]], contentWorld: .page)
                try await Task.sleep(for: .milliseconds(500))
                let result = try await view.callAsyncJavaScript("""
                const q = selector => document.querySelectorAll(selector).length;
                const state = {
                  title: q('.md-h1'), strong: q('.md-strong'), table: q('.md-table-cell'),
                  formula: q('.katex'), fold: q('.cm-foldGutter .cm-gutterElement > span'), task: q('input[type=checkbox]')
                };
                document.querySelector('input[type=checkbox]')?.click();
                return state;
                """, contentWorld: .page)
                print(result ?? "nil")
                try await Task.sleep(for: .milliseconds(250))
                guard let counts = result as? [String: Int], counts["title"] == 2, counts["strong"] == 1,
                      counts["table"] == 4, counts["formula"] == 2, (counts["fold"] ?? 0) > 0,
                      counts["task"] == 1,
                      edits.count == 1, let change = edits[0].first,
                      change.count == 3, let from = change[0] as? Int, let to = change[1] as? Int,
                      let replacement = change[2] as? String,
                      from == (fixture as NSString).range(of: "[ ]").location + 1,
                      to == from + 1, replacement == "x" else { exit(2) }
                let formula = (fixture as NSString).range(of: "$x^2$")
                let folded = try await view.callAsyncJavaScript("""
                document.querySelector('.cm-foldGutter .cm-gutterElement span')?.click();
                return document.querySelector('.cm-foldPlaceholder') !== null;
                """, contentWorld: .page)
                guard folded as? Bool == true else { exit(4) }
                _ = try await view.callAsyncJavaScript("window.immersive.reveal(offset, start, end)",
                    arguments: ["offset": formula.location, "start": formula.location, "end": NSMaxRange(formula)],
                    contentWorld: .page)
                let revealed = try await view.callAsyncJavaScript("""
                return [document.querySelector('.formula-active') !== null,
                    document.querySelector('.native-search') !== null,
                    document.querySelector('.cm-foldPlaceholder') === null];
                """, contentWorld: .page)
                guard (revealed as? [Bool]) == [true, true, true] else { print("Search reveal:", revealed ?? "nil"); exit(5) }
                if diagram != nil {
                    try await Task.sleep(for: .seconds(1))
                    let rendered = try await view.callAsyncJavaScript("return !!document.querySelector('.md-diagram svg')",
                        contentWorld: .page)
                    guard rendered as? Bool == true else { exit(6) }
                }
                print("PASS: offline assets, formula preview, table, fold, search reveal, exact UTF-16 edit offset")
                let repeated = String(repeating: "中文课件 **加粗** 与 $x^2$。\n", count: 20_000)
                let stats = try await view.callAsyncJavaScript("""
                const begin = performance.now();
                window.immersive.open(text, 2, 2000);
                await new Promise(resolve => setTimeout(resolve, 40));
                const opened = performance.now() - begin;
                const visible = document.querySelectorAll('.cm-line').length;
                const samples = [];
                for (let i = 0; i < 80; i++) {
                    const start = performance.now();
                    window.immersive.reveal(52000 + i, -1, -1);
                    samples.push(performance.now() - start);
                }
                samples.sort((a, b) => a - b);
                return [opened, visible, samples[75], samples.at(-1)];
                """, arguments: ["text": repeated], contentWorld: .page)
                guard let measures = stats as? [Double], measures.count == 4, measures[1] < 300 else { exit(7) }
                print("20,000 lines: open \(measures[0]) ms, mounted lines \(Int(measures[1])), local selection p95 \(measures[2]) ms, max \(measures[3]) ms")
                exit(0)
            } catch { print(error); exit(3) }
        }
    }
}
guard (2...3).contains(CommandLine.arguments.count) else {
    fputs("Usage: Smoke /path/to/ImmersiveMarkdown.bundle/index.html [mermaid.min.js]\n", stderr)
    exit(64)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let smoke = Smoke()
    app.delegate = smoke
    app.run()
}
