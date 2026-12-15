import AppKit
import WebKit

@MainActor final class Smoke: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var view: WKWebView!
    let path = URL(fileURLWithPath: CommandLine.arguments[1])
    let diagram = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
    let fixture = "# 标题\r\n\n## 下级\n\n正文 **粗体** 与 $x^2$。😀\n\n| 甲 | 乙 |\n|---|---|\n| 一 | 二 |\n\n- [ ] 作业\n\n$$\n\\frac{a}{b}\n$$\n\n# 后续\n"
    var edits = [[[Any]]]()
    var menuText: String?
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
        if kind == "menu" { menuText = data["text"] as? String }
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
                const line = document.querySelector('.native-search')?.closest('.cm-line');
                return [line?.textContent.includes('$x^2$') && !line.querySelector('.formula'),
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
                try await checkMarkdownBlocks()
                try await checkHeadingAndListStyles()
                try await checkActiveListAlignment()
                try await checkListFormulaAlignment()
                try await checkHighlightStyle()
                try await checkLevelEffects()
                try await checkEmptyListCaret()
                try await checkHierarchyTabAndMarkerColor()
                try await checkHTMLAndQuickInput()
                try await checkImageAndMenu()
                try await checkClassroomJoin()
                try await checkImageDeletion()
                try await checkTableWrapping()
                try await checkBlockAppearance()
                let invisible = try await view.callAsyncJavaScript("""
                window.immersive.open("Teaching\\u200bCourse\\u200bPackage\\u200bState\\u200bEngine", 12, 0);
                const line = document.querySelector('.cm-line');
                return line.textContent === "Teaching\\u200bCourse\\u200bPackage\\u200bState\\u200bEngine" &&
                  !line.querySelector('.cm-specialChar');
                """, contentWorld: .page)
                guard invisible as? Bool == true else { exit(18) }
                print("PASS: zero-width spaces render without markers and remain in the text")
                let lineNumbers = try await view.callAsyncJavaScript("""
                window.immersive.open('# 标题' + String.fromCharCode(10) + '正文', 13, 0);
                const gutter = document.querySelector('.cm-lineNumbers');
                const fold = document.querySelector('.cm-foldGutter');
                const visible = node => node && getComputedStyle(node).display !== 'none';
                const divider = document.querySelector('.cm-gutters');
                const dividerWidth = () => parseFloat(getComputedStyle(divider).borderInlineEndWidth);
                const before = visible(gutter) && dividerWidth() > 0;
                window.immersive.style({}, false, false);
                const hidden = !visible(gutter) && visible(fold) && dividerWidth() === 0;
                fold.querySelector('.cm-gutterElement span')?.click();
                const folded = document.querySelector('.cm-foldPlaceholder') !== null;
                fold.querySelector('.cm-gutterElement span')?.click();
                const unfolded = document.querySelector('.cm-foldPlaceholder') === null;
                window.immersive.style({}, true, true);
                return before && hidden && folded && unfolded && visible(gutter) && gutter.isConnected && dividerWidth() > 0;
                """, contentWorld: .page)
                guard lineNumbers as? Bool == true else { exit(19) }
                print("PASS: hide line numbers and divider while folding and unfolding remain available")
                let layout = try await view.callAsyncJavaScript("""
                const headings = Array.from({length:6}, (_,i) => '#'.repeat(i+1) + ' 标题' + (i+1));
                const body = Array.from({length:5}, (_,i) => '  '.repeat(i) + '- 正文' + (i+1));
                window.immersive.open([...headings.join('\\n\\n').split('\\n'), '', ...body, '', '> 注释'].join('\\n'), 14, 0);
                const properties = {};
                for (let level = 1; level <= 12; level++) {
                  properties['--layout-' + level + '-before'] = level + 'px';
                  properties['--layout-' + level + '-after'] = (level + 1) + 'px';
                  properties['--layout-' + level + '-indent'] = (level * 2) + 'px';
                  properties['--layout-' + level + '-height'] = '1.4';
                }
                properties['--body-size'] = '17px';
                properties['--body-color'] = 'rgb(31,41,51)';
                for (let level = 2; level <= 5; level++) {
                  properties['--body' + level + '-font'] = level % 2 ? 'serif' : 'monospace';
                  properties['--body' + level + '-size'] = (20 + level) + 'px';
                  if (level !== 5) properties['--body' + level + '-color'] = 'rgb(' + (30 + level) + ',41,51)';
                }
                window.immersive.style(properties, false);
                const rows = [...document.querySelectorAll('.md-level-layout')];
                return rows.length === 12 && rows.every((row,i) => {
                  const css = getComputedStyle(row);
                  const bodyLevel = i - 5;
                  const typographyMatches = bodyLevel < 1 || bodyLevel > 5 ||
                    (css.fontSize === (bodyLevel === 1 ? 17 : 20 + bodyLevel) + 'px' &&
                     css.color === (bodyLevel === 5 ? 'rgb(34, 34, 34)' : 'rgb(' + (30 + bodyLevel) + ', 41, 51)') &&
                     (bodyLevel === 1 || css.fontFamily === (bodyLevel % 2 ? 'serif' : 'monospace')));
                  return typographyMatches && css.paddingBlockStart === (i+1) + 'px' &&
                    css.paddingBlockEnd === (i+2) + 'px' &&
                    css.getPropertyValue('--md-indent').trim() === (2*(i+1)) + 'px' &&
                    Math.abs(parseFloat(css.lineHeight) / parseFloat(css.fontSize) - 1.4) < .01;
                });
                """, contentWorld: .page)
                guard layout as? Bool == true else { exit(20) }
                print("PASS: twelve layouts and independent typography for all five body levels")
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

    private func checkHeadingAndListStyles() async throws {
        let source = (1...6).map { String(repeating: "#", count: $0) + " 标题" }.joined(separator: "\n\n")
            + "\n\n下划式标题\n-----\n\n---\n\n - 项目\n\n  12. 编号"
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 4, 0);
        window.immersive.style({'--list-marker-color': 'rgb(17, 34, 51)'}, false);
        const headings = [...document.querySelectorAll('.md-heading')];
        const marker = document.querySelector('.md-setext-marker');
        const rule = document.querySelector('.md-rule');
        const numbers = [...document.querySelectorAll('.md-list-marker')];
        return [headings.length === 7 && headings.every(line =>
                    [...line.querySelectorAll('span')].every(span =>
                        getComputedStyle(span).textDecorationLine === 'none')),
                !!marker && getComputedStyle(marker).borderBottomStyle === 'none',
                !!rule && getComputedStyle(rule).borderBottomStyle === 'solid',
                numbers.length === 2 && numbers.every(item =>
                    getComputedStyle(item).color === 'rgb(17, 34, 51)' &&
                    getComputedStyle(item.closest('.md-list')).textIndent.startsWith('-'))];
        """, arguments: ["source": source], contentWorld: .page)
        guard (result as? [Bool]) == [true, true, true, true] else {
            print("Heading and list styles:", result ?? "nil")
            exit(10)
        }
        print("PASS: H1–H6 and Setext without underlines, thematic rule, marker color and hanging indent")
    }

    private func checkActiveListAlignment() async throws {
        let paragraph = String(repeating: "访达页和档案列表字体排版。", count: 14)
        let source = "正文\n\n  12. " + paragraph + "\n\n - " + paragraph
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 5, 0);
        window.immersive.style({'--body-font': 'system-ui', '--body-size': '22px'}, false);
        const content = document.querySelector('.cm-content');
        const coordinates = line => {
          const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
          while (walker.nextNode()) {
            const node = walker.currentNode;
            if (!node.textContent.startsWith('访达')) continue;
            const range = document.createRange();
            range.selectNodeContents(node);
            return [...range.getClientRects()].map(rect => rect.left);
          }
          return [];
        };
        const compare = (number, offset, marker) => {
          const before = coordinates(content.querySelectorAll('.md-list-hanging')[number]);
          window.immersive.reveal(offset, -1, -1);
          const active = content.querySelectorAll('.md-list-hanging')[number];
          const after = coordinates(active);
          return before.length > 1 && before.length === after.length &&
            [...before, ...after].every(x => Math.abs(x - before[0]) < 1) &&
            active.querySelector('.md-list-source')?.textContent === marker;
        };
        return [compare(0, source.indexOf('访达') + 1, '12. '),
                compare(1, source.lastIndexOf(' - ') + 4, '- ')];
        """, arguments: ["source": source], contentWorld: .page)
        guard (result as? [Bool]) == [true, true] else {
            print("Active list alignment:", result ?? "nil")
            exit(11)
        }
        print("PASS: ordered and bullet lists keep the same wrapped text coordinates while editing")
    }

    private func checkHighlightStyle() async throws {
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open('焦点\\n\\n==高亮== 与 <mark>标记</mark>', 12, 0);
        return [...document.querySelectorAll('.md-highlight')].map(element => {
          const style = getComputedStyle(element);
          return style.backgroundColor === 'rgb(240, 200, 71)' &&
            style.borderRadius === '8px' && style.paddingTop === '0px' &&
            Math.abs(parseFloat(style.paddingLeft) / parseFloat(style.fontSize) - 0.2) < 0.01 &&
            style.paddingLeft === style.paddingRight;
        });
        """, contentWorld: .page)
        guard (result as? [Bool]) == [true, true] else {
            print("Highlight style:", result ?? "nil")
            exit(16)
        }
        print("PASS: both highlight syntaxes match the Web highlight style")
    }

    private func checkLevelEffects() async throws {
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open('# 一级\\n\\n## 二级\\n\\n### 三级\\n\\n#### 四级', 13, 0);
        const headings = [...document.querySelectorAll('.md-heading')];
        const band = line => getComputedStyle(line, '::after');
        window.immersive.style({}, false, true);
        const ordinary = headings.every(line => band(line).content === 'none');
        window.immersive.style({
          '--layout-2-band': String.fromCharCode(34, 34),
          '--layout-2-height': '3',
          '--layout-2-before': '20px',
          '--layout-2-after': '30px',
          '--layout-2-weight': '400',
          '--layout-3-decoration': 'underline',
          '--layout-4-highlight': '#F0C847'
        }, false, true);
        return [
          ordinary,
          ...headings.map(line => band(line).content !== 'none'),
          [28, 14, 4].every(alpha => {
            const gradient = band(headings[1]).backgroundImage;
            return gradient.includes(' ' + alpha + '%') || gradient.includes('0.' + String(alpha).padStart(2, '0'));
          }),
          parseFloat(band(headings[1]).borderTopLeftRadius) > 0 &&
            parseFloat(band(headings[1]).borderTopLeftRadius) <= 8 &&
            parseFloat(band(headings[1]).borderTopLeftRadius) < parseFloat(band(headings[1]).height) / 4,
          Math.abs(parseFloat(band(headings[1]).height) / parseFloat(getComputedStyle(headings[1]).fontSize) - 1.2) < 0.02,
          getComputedStyle(headings[1]).fontWeight === '400',
          getComputedStyle(headings[2]).textDecorationLine === 'underline',
          getComputedStyle(headings[3].querySelector('.md-level-inline')).backgroundColor === 'rgb(240, 200, 71)'
        ];
        """, contentWorld: .page)
        guard (result as? [Bool]) == [true, false, true, false, false, true, true, true, true, true, true] else {
            print("Level effects:", result ?? "nil")
            exit(17)
        }
        print("PASS: band, bold, underline and highlight are independently controlled per level")
    }

    private func checkListFormulaAlignment() async throws {
        let result = try await view.callAsyncJavaScript("""
        const cases = ['', '- ', '  - ', '12. '];
        return cases.map(prefix => {
          const source = '焦点\\n\\n' + prefix + '我们$F_积$继续';
          window.immersive.open(source, 8, 0);
          const line = [...document.querySelectorAll('.cm-line')].find(line => line.textContent.includes('我们'));
          const widget = line?.querySelector('.formula');
          const ink = widget?.querySelector('.katex-html .katex-base');
          if (!ink) return false;
          const rect = ink.getBoundingClientRect();
          const widgetRect = widget.getBoundingClientRect();
          const walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
          let preceding;
          while (walker.nextNode()) {
            const offset = walker.currentNode.textContent.indexOf('我们');
            if (offset < 0) continue;
            const range = document.createRange();
            range.setStart(walker.currentNode, offset);
            range.setEnd(walker.currentNode, offset + 2);
            preceding = range.getBoundingClientRect();
            break;
          }
          return !!preceding && rect.left >= preceding.right - 1 &&
            rect.left >= widgetRect.left - 1 && rect.right <= widgetRect.right + 1;
        });
        """, contentWorld: .page)
        guard (result as? [Bool]) == [true, true, true, true] else {
            print("List formula alignment:", result ?? "nil")
            exit(15)
        }
        print("PASS: inline formula stays inside its widget after paragraph and list text")
    }

    private func checkEmptyListCaret() async throws {
        let result = try await view.callAsyncJavaScript("""
        const cases = ['- ', '  - ', '- parent\\n  - ', '12. '];
        const caretX = (node, offset) => {
          const range = document.createRange();
          range.setStart(node, offset);
          range.collapse(true);
          return range.getBoundingClientRect().left;
        };
        const checks = [];
        for (const source of cases) {
          window.immersive.open(source, 8, 0);
          window.immersive.style({'--body-font': 'system-ui', '--body-size': '22px',
            '--layout-7-indent': '16px', '--layout-8-indent': '34px'}, false);
          window.immersive.reveal(source.length, -1, -1);
          const marker = [...document.querySelectorAll('.md-list-source')].at(-1);
          const whitespace = marker.querySelector('.md-list-source-space').firstChild;
          const length = whitespace.length;
          const before = caretX(whitespace, length);
          whitespace.appendData('pin');
          const composing = caretX(whitespace, length);
          whitespace.deleteData(length, 3);
          const markerRight = marker.getBoundingClientRect().right;
          window.immersive.open(source + 'Text', 9, 0);
          window.immersive.reveal(source.length, -1, -1);
          const active = [...document.querySelectorAll('.md-list-source')].at(-1);
          const after = caretX(active.nextSibling, 0);
          checks.push([before, markerRight, after, composing]);
        }
        return checks;
        """, contentWorld: .page)
        guard let checks = result as? [[Double]], checks.count == 4, checks.allSatisfy({ coordinates in
            coordinates.count == 4 && coordinates.dropFirst().allSatisfy { abs($0 - coordinates[0]) < 1 }
        }) else {
            print("Empty list caret coordinates:", result ?? "nil")
            exit(21)
        }
        print("PASS: empty list caret matches the first text position for normal, indented, nested and ordered items")
    }

    private func checkHTMLAndQuickInput() async throws {
        let source = "开头\n\n文字 <u>下划线 <b>加粗</b></u> H<sub>2</sub>O<br>第二行\n"
            + "强制换行\\\n下一行\n\n<div onclick=\"void 0\">\n<p>块内容</p>\n</div>\n\n😀;"
        let count = edits.count
        let result = try await view.callAsyncJavaScript("""
        window.immersive.quickInput({singleRules:[{trigger:';;',replacement:'→'}],pairRules:[]});
        window.immersive.open(source, 6, 0);
        const root = document.querySelector('.cm-content');
        const html = root.querySelector('.md-html-preview div');
        const checks = [
          !!root.querySelector('.md-underline .md-strong'),
          root.querySelector('.md-sub')?.textContent === '2',
          !!root.querySelector('.cm-line br'),
          html?.querySelector('p')?.textContent === '块内容' && !html.hasAttribute('onclick'),
          !root.textContent.includes('强制换行' + String.fromCharCode(92))
        ];
        root.focus();
        window.immersive.reveal(source.length, -1, -1);
        return checks;
        """, arguments: ["source": source], contentWorld: .page)
        try await Task.sleep(for: .milliseconds(100))
        _ = try await view.callAsyncJavaScript("document.execCommand('insertText', false, ';')", contentWorld: .page)
        try await Task.sleep(for: .milliseconds(100))
        guard (result as? [Bool]) == [true, true, true, true, true],
              edits.count == count + 1, let edit = edits.last?.first,
              edit[0] as? Int == source.utf16.count - 1, edit[1] as? Int == source.utf16.count,
              edit[2] as? String == "→" else {
            print("HTML and quick input:", result ?? "nil", Array(edits.dropFirst(count)))
            exit(12)
        }
        print("PASS: nested HTML, safe HTML blocks, Markdown hard breaks and quick-input UTF-16 delta")
    }

    private func checkImageAndMenu() async throws {
        let source = "第一行\n第二行"
        let token = "![图片](../系统/Markdown图片/样例.png){width=320}"
        let count = edits.count
        _ = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 7, 0, '', true);
        const content = document.querySelector('.cm-content');
        content.focus();
        window.immersive.reveal(3, -1, -1);
        content.dispatchEvent(new KeyboardEvent('keydown', {
          key:'ArrowLeft', shiftKey:true, bubbles:true, cancelable:true
        }));
        const line = document.querySelectorAll('.cm-line')[1];
        const down = new MouseEvent('mousedown', {button:2, bubbles:true, cancelable:true});
        line.dispatchEvent(down);
        if (!down.defaultPrevented) throw Error('Right-button selection was not suppressed');
        line.dispatchEvent(new MouseEvent('contextmenu', {button:2, bubbles:true, cancelable:true}));
        window.immersive.insertFromHost(token, 7, true, true);
        """, arguments: ["source": source, "token": token], contentWorld: .page)
        try await Task.sleep(for: .milliseconds(100))
        let image = try await view.callAsyncJavaScript("""
        const img = document.querySelector('.md-image');
        return img?.getAttribute('width') === '320' && !document.querySelector('.cm-content').textContent.includes('{width=');
        """, contentWorld: .page)
        guard menuText == "行", edits.count == count + 1, let edit = edits.last?.first,
              edit[0] as? Int == 2, edit[1] as? Int == 3, edit[2] as? String == token + "\n",
              image as? Bool == true else {
            print("Image and menu:", menuText ?? "nil", Array(edits.dropFirst(count)), image ?? "nil")
            exit(13)
        }
        print("PASS: right-click preserves insertion point and pasted image token previews at its requested width")
    }

    private func checkClassroomJoin() async throws {
        let before = "- 上行"
        let prefix = "\n  - "
        let source = before + prefix + "甲![图](a.png){width=200}乙\n- 下一行"
        let count = edits.count
        _ = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 81, 0, null, false, false, true);
        const input = document.querySelector('.cm-content');
        input.focus();
        window.immersive.reveal(offset, -1, -1);
        input.dispatchEvent(new KeyboardEvent('keydown', {key:'Backspace', keyCode:8, bubbles:true, cancelable:true}));
        """, arguments: ["source": source, "offset": (before + prefix).utf16.count], contentWorld: .page)
        try await Task.sleep(for: .milliseconds(100))
        guard edits.count == count + 1, let changes = edits.last, changes.count == 1,
              let edit = changes.first, edit[0] as? Int == before.utf16.count,
              edit[1] as? Int == (before + prefix).utf16.count, edit[2] as? String == "" else {
            print("Classroom join failed:", Array(edits.dropFirst(count)))
            exit(81)
        }
        print("PASS: classroom Backspace removed only the newline and list prefix")
    }

    private func checkImageDeletion() async throws {
        let token = "![实验图](../系统/Markdown图片/样例.png)"
        let source = "正文\n\n" + token + "{width=320}"
        let start = (source as NSString).range(of: token).location
        let count = edits.count
        _ = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 8, 0);
        const input = document.querySelector('.cm-content');
        input.focus();
        window.immersive.reveal(offset, -1, -1);
        input.dispatchEvent(new KeyboardEvent('keydown', {key:'Backspace', keyCode:8, bubbles:true, cancelable:true}));
        """, arguments: ["source": source, "offset": start + 4], contentWorld: .page)
        try await Task.sleep(for: .milliseconds(100))
        let remaining = try await view.callAsyncJavaScript("return document.querySelector('.cm-content').textContent",
            contentWorld: .page)
        guard edits.count == count + 1, let edit = edits.last?.first,
              edit[0] as? Int == start, edit[1] as? Int == start + token.utf16.count,
              edit[2] as? String == "", (remaining as? String)?.contains("{width=320}") == true else {
            print("Image deletion:", Array(edits.dropFirst(count)), remaining ?? "nil")
            exit(14)
        }
        print("PASS: backspace deletes an entire image link and leaves the width suffix")
    }

    private func checkTableWrapping() async throws {
        let chinese = String(repeating: "这是表格里的长段落，应该在单元格内自动换行。", count: 3)
        let latin = String(repeating: "WebRTC", count: 16)
        let source = "正文\n\n| 优先级 | 建议 | 具体价值 |\n| :-- | :-: | --: |\n"
            + "| **高收益** | **网页暂停后恢复** | " + chinese + " |\n"
            + "|  | `" + latin + "` | **粗体**与*斜体* |\n"
            + "| 短 | 只有两列 |\n"
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 9, 0);
        window.immersive.style({'--body-font': 'system-ui', '--body-size': '19px'}, false);
        const host = document.querySelector('main');
        const validate = () => {
          const viewport = document.querySelector('.cm-scroller').getBoundingClientRect();
          const rows = [...document.querySelectorAll('.md-table-preview')].map(row =>
            [...row.querySelectorAll('.md-table-cell')].map(cell => {
              const box = cell.getBoundingClientRect();
              const content = document.createRange();
              content.selectNodeContents(cell);
              const rects = [...content.getClientRects()];
              return {left:box.left, right:box.right, height:box.height,
                contentInside:rects.every(rect => rect.width < 1 || (rect.left >= box.left - 1 && rect.right <= box.right + 1))};
            })
          );
          return rows.length === 4 && rows.every(row => row.length === 3 && row.every((cell, index) =>
            cell.contentInside && cell.right <= viewport.right + 1 &&
            Math.abs(cell.left - rows[0][index].left) < 1 &&
            (!index || cell.left >= row[index-1].right - 1))) &&
            rows[1][2].height > 50 && rows[2][1].height > 50;
        };
        const wide = validate();
        host.style.width = '390px';
        await new Promise(resolve => setTimeout(resolve, 60));
        const narrow = validate();
        window.immersive.reveal(source.indexOf('网页'), -1, -1);
        const active = [...document.querySelectorAll('.md-table-row')].find(row => row.textContent.includes('网页'));
        const editingWraps = !!active && !active.classList.contains('md-table-preview') &&
          getComputedStyle(active).whiteSpace !== 'pre' && active.getBoundingClientRect().height > 50;
        host.style.width = '';
        return [wide, narrow, editingWraps];
        """, arguments: ["source": source], contentWorld: .page)
        guard (result as? [Bool]) == [true, true, true] else {
            print("Table wrapping:", result ?? "nil")
            exit(15)
        }
        print("PASS: table columns align, CJK and unbroken Latin wrap on wide and narrow windows, source row wraps")
    }

    private func checkHierarchyTabAndMarkerColor() async throws {
        let source = "###### 标题\n\n1. 正文"
        let response = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 10, 0);
        window.immersive.style({'--body-color':'rgb(21, 22, 23)', '--list-marker-color':'rgb(180, 20, 30)'}, false);
        const input = document.querySelector('.cm-content');
        input.focus();
        const tab = shiftKey => input.dispatchEvent(new KeyboardEvent('keydown', {
          key:'Tab', keyCode:9, shiftKey, bubbles:true, cancelable:true
        }));
        window.immersive.reveal(source.indexOf('标题'), -1, -1);
        tab(false);
        const demoted = input.querySelector('.md-list-source')?.textContent === '- ';
        tab(true);
        const restored = input.querySelector('.md-h6')?.textContent.includes('标题');
        window.immersive.reveal(source.indexOf('正文'), -1, -1);
        const token = input.querySelector('.md-list-source-symbol');
        return [demoted, restored,
          getComputedStyle(token).color === 'rgb(180, 20, 30)' &&
          getComputedStyle(token.closest('.md-list-source')).color === 'rgb(21, 22, 23)'];
        """, arguments: ["source": source], contentWorld: .page)
        guard (response as? [Bool]) == [true, true, true] else {
            print("Hierarchy Tab and marker color:", response ?? "nil")
            exit(16)
        }
        print("PASS: WebKit Tab key bindings and isolated number color")
    }

    private func checkBlockAppearance() async throws {
        let source = "正文\n\n```swift\nlet value = 42\n```\n\n| A | B |\n| --- | --- |\n| 甲 | 乙 |\n\n> 引用"
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 11, 0);
        const editor = document.querySelector('.cm-content');
        editor.focus();
        window.immersive.reveal(source.indexOf('value'), -1, -1);
        editor.dispatchEvent(new KeyboardEvent('keydown', {key:'ArrowRight', shiftKey:true, bubbles:true, cancelable:true}));
        await new Promise(resolve => setTimeout(resolve, 60));
        const top = selector => getComputedStyle(document.querySelector(selector)).borderStartStartRadius;
        const bottom = selector => getComputedStyle(document.querySelector(selector)).borderEndEndRadius;
        const layer = document.querySelector('.cm-selectionLayer');
        const quote = document.querySelector('.md-quote');
        const backgrounds = [];
        for (const dark of [false, true]) {
          window.immersive.style({'--list-marker-color':'rgb(180, 40, 60)'}, dark);
          const selection = layer.querySelector('.cm-selectionBackground');
          backgrounds.push(selection && selection.getBoundingClientRect().width > 0 && getComputedStyle(selection).backgroundColor);
        }
        const bar = getComputedStyle(quote, '::before');
        return [Number(getComputedStyle(layer).zIndex) > 0 && !!backgrounds[0] &&
          !!backgrounds[1] && backgrounds[0] !== backgrounds[1],
          top('.md-code-block.md-box-start') === '8px' && bottom('.md-code-block.md-box-end') === '8px',
          top('.md-table-header') === '8px' && bottom('.md-table-row.md-box-end') === '8px',
          bar.backgroundColor === 'rgb(180, 40, 60)' && bar.insetInlineStart === '12px'];
        """, arguments: ["source": source], contentWorld: .page)
        guard (result as? [Bool]) == [true, true, true, true] else {
            print("Block appearance:", result ?? "nil")
            exit(17)
        }
        print("PASS: visible code selection layer, code and table corners, inset quote bar color")
    }

    private func checkMarkdownBlocks() async throws {
        let source = "正文\n\n - 一级\n   + 二级\n     * 三级\n\n   3) 序号\n\n - [ ] 待办\n\n -\n\n> 引用\n延续\n\n```md\n - 代码示例\n```\n\n字符 &amp; 与 \\*"
        let offset = NSMaxRange((source as NSString).range(of: "一级"))
        let result = try await view.callAsyncJavaScript("""
        window.immersive.open(source, 3, 0);
        const lines = [...document.querySelectorAll('.cm-line')];
        const markers = [...document.querySelectorAll('.md-list-marker')].map(marker => marker.textContent);
        const code = lines.find(line => line.textContent.includes('代码示例'));
        const quote = lines.find(line => line.textContent.includes('延续'));
        const entities = [...document.querySelectorAll('.md-text-token')].map(node => node.textContent);
        const valid = markers.join(' ') === '• ◦ ▪ 3) •' &&
          !!code?.classList.contains('md-code-block') && code.textContent.includes('-') &&
          !code.querySelector('.md-list-marker') && !!quote?.classList.contains('md-quote') &&
          entities.join(' ') === '& *' && !!document.querySelector('.md-list input[type=checkbox]');
        window.immersive.reveal(offset, -1, -1);
        const active = lines.find(line => line.textContent.includes('一级'));
        return [valid, active?.textContent, markers.join(' ')];
        """, arguments: ["source": source, "offset": offset], contentWorld: .page)
        guard let checks = result as? [Any], checks.first as? Bool == true,
              checks[1] as? String == " - 一级" else {
            print("Markdown blocks:", result ?? "nil")
            exit(8)
        }
        let count = edits.count
        _ = try await view.callAsyncJavaScript("""
        const input = document.querySelector('.cm-content');
        input.focus();
        input.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', keyCode: 13, bubbles: true, cancelable: true}));
        """, contentWorld: .page)
        try await Task.sleep(for: .milliseconds(100))
        guard edits.count == count + 1, let edit = edits.last?.first, edit[0] as? Int == offset,
              edit[1] as? Int == offset, edit[2] as? String == "\n\n - " else {
            print("List continuation:", Array(edits.dropFirst(count)))
            exit(9)
        }
        print("PASS: Markdown list nesting, active markers, continuation, tasks, quotes, fenced code, and entities")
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
