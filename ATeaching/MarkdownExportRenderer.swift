import Foundation
import SwiftUI
import CoreGraphics
import ImageIO

#if os(macOS) || os(iOS)
import WebKit
#endif

#if os(macOS) || os(iOS)
enum MarkdownExportRenderer {
    @MainActor
    static func renderData(
        format: MarkdownExportFormat,
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?,
        editorWidth: CGFloat? = nil
    ) throws -> Data {
        switch format {
        case .markdown:
            return Data(source.utf8)
        case .html:
            #if os(macOS)
            return Data(try renderStaticHTML(source: source, style: style, preferredScheme: preferredScheme, baseURL: baseURL).utf8)
            #else
            return Data(renderedHTML(source: source, style: style, preferredScheme: preferredScheme).utf8)
            #endif
        case .pdf:
            #if os(macOS)
            return try renderPDFData(source: source, style: style, preferredScheme: preferredScheme, baseURL: baseURL, editorWidth: editorWidth)
            #else
            throw CocoaError(.featureUnsupported)
            #endif
        case .word:
            return try WordExportRenderer.renderMarkdown(source: source, style: style)
        }
    }

    @MainActor
    static func renderScaledPDFData(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?,
        scale: Double,
        editorWidth: CGFloat? = nil
    ) throws -> Data {
        #if os(macOS)
        return try renderPDFData(
            source: source,
            style: style,
            preferredScheme: preferredScheme,
            baseURL: baseURL,
            scale: scale,
            editorWidth: editorWidth
        )
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    @MainActor
    static func renderLesson(
        source: String, style: MarkdownDocumentStyle, baseURL: URL,
        lightweight: Bool = false, htmlTitle: String? = nil, recordStage: ((String) -> Void)? = nil
    ) async throws -> (pdf: Data, html: Data?) {
        let preferredScheme = style.courseColorScheme?.colorScheme ?? .light
        let pdfData = try await renderImmersivePaginatedPDFAsync(
            source: source,
            style: style,
            preferredScheme: preferredScheme,
            baseURL: baseURL,
            scale: 0.6,
            editorWidth: nil,
            isLessonMode: true,
            compressesImages: lightweight,
            recordStage: recordStage
        )
        let htmlData: Data?
        if let htmlTitle {
            htmlData = try await renderLessonHTML(
                source: source,
                style: style,
                baseURL: baseURL,
                lightweight: lightweight,
                htmlTitle: htmlTitle,
                recordStage: recordStage
            )
        } else {
            htmlData = nil
        }
        return (pdfData, htmlData)
    }

    @MainActor
    static func renderLessonHTML(
        source: String,
        style: MarkdownDocumentStyle,
        baseURL: URL,
        lightweight: Bool = false,
        htmlTitle: String,
        recordStage: ((String) -> Void)? = nil
    ) async throws -> Data {
        let preferredScheme = style.courseColorScheme?.colorScheme ?? .light
        let dark = preferredScheme == .dark
        let contentWidth: CGFloat = 1120
        recordStage?("构建便携 HTML")
        guard let bundleDir = Bundle.main.url(forResource: "ImmersiveMarkdown", withExtension: "bundle") else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -11,
                userInfo: [NSLocalizedDescriptionKey: "缺少 ImmersiveMarkdown.bundle 资源。"]
            )
        }
        let configuration = WKWebViewConfiguration()
        let readyHandler = ImmersiveExportReadyHandler()
        configuration.userContentController.add(readyHandler, name: "immersive")
        let imageLoader = MarkdownLocalImageLoader(
            directory: baseURL,
            compressesForExport: lightweight,
            capturesExportImages: true
        )
        configuration.setURLSchemeHandler(imageLoader, forURLScheme: "ateaching-md-image")
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: contentWidth, height: 2400),
            configuration: configuration
        )
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "immersive") }
        let indexURL = bundleDir.appendingPathComponent("index.html")
        webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
        try await readyHandler.waitUntilReady(timeout: 30)

        let styleArgs = style.immersiveWebStyleArguments(dark: dark)
        let properties = styleArgs["properties"] as? [String: String] ?? [:]
        let prefixes = styleArgs["prefixes"] as? [[String]] ?? []
        _ = try await webView.callAsyncJavaScript(
            """
            window.immersive.open(source, 1, 0, "", false, false, true, [], 0, false);
            window.immersive.style(properties, dark, false, prefixes);
            return window.immersive.prepareExport();
            """,
            arguments: [
                "source": source,
                "properties": properties,
                "dark": dark,
                "prefixes": prefixes
            ],
            contentWorld: .page
        )
        var currentHeight: CGFloat = 2400
        for _ in 1...14 {
            let info = try await webView.callAsyncJavaScript("return window.immersive.prepareExport();", contentWorld: .page) as? [String: Any]
            let measuredHeight = CGFloat((info?["height"] as? NSNumber)?.doubleValue ?? Double(currentHeight))
            let complete = (info?["complete"] as? Bool) ?? false
            let neededHeight = max(measuredHeight + 240, complete ? measuredHeight + 64 : max(currentHeight + 8000, currentHeight * 2))
            if neededHeight > currentHeight + 4 {
                currentHeight = neededHeight
                webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: currentHeight)
                try await Task.sleep(for: .milliseconds(20))
            } else if !complete {
                currentHeight = max(currentHeight + 8000, currentHeight * 2)
                webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: currentHeight)
                try await Task.sleep(for: .milliseconds(20))
            } else {
                break
            }
        }
        _ = try await webView.callAsyncJavaScript(
            """
            const imgs = Array.from(document.images || []).filter(img => !img.classList.contains('cm-widgetBuffer'));
            imgs.forEach(img => { img.loading = 'eager'; });
            await Promise.allSettled([
                document.fonts ? document.fonts.ready : Promise.resolve(),
                ...imgs.map(img => img.complete ? Promise.resolve() : new Promise(resolve => {
                    img.addEventListener('load', resolve, {once: true});
                    img.addEventListener('error', resolve, {once: true});
                }))
            ]);
            return true;
            """,
            contentWorld: .page
        )
        recordStage?("提取整份 HTML")
        let rawCSS = (try? String(contentsOf: bundleDir.appendingPathComponent("editor.css"), encoding: .utf8)) ?? ""
        let cssText = inliningBundleFonts(in: rawCSS, bundleDir: bundleDir)
        return try await portableImmersiveHTML(
            in: webView,
            title: htmlTitle,
            cssText: cssText,
            images: imageLoader.exportImageDataURLs
        )
    }

    private static func inliningBundleFonts(in cssText: String, bundleDir: URL) -> String {
        guard !cssText.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"url\(["']?\./fonts/([^"'\)]+\.woff2)["']?\)"#) else {
            return cssText
        }
        let fontsDir = bundleDir.appendingPathComponent("fonts", isDirectory: true)
        let nsText = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return cssText }
        var cache: [String: String] = [:]
        let result = NSMutableString(string: cssText)
        for match in matches.reversed() {
            let fileName = nsText.substring(with: match.range(at: 1))
            let replacement: String
            if let cached = cache[fileName] {
                replacement = cached
            } else if let data = try? Data(contentsOf: fontsDir.appendingPathComponent(fileName, isDirectory: false)) {
                let encoded = "url(\"data:font/woff2;base64,\(data.base64EncodedString())\")"
                cache[fileName] = encoded
                replacement = encoded
            } else {
                continue
            }
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    @MainActor
    private static func portableImmersiveHTML(
        in webView: WKWebView,
        title: String,
        cssText: String,
        images: [String: String]
    ) async throws -> Data {
        let html = try await webView.callAsyncJavaScript(
            """
            const output = document.documentElement.cloneNode(true);
            output.querySelectorAll('script, link[rel="stylesheet"], meta[http-equiv="Content-Security-Policy"]').forEach(node => node.remove());
            output.querySelectorAll('.cm-cursorLayer, .cm-selectionLayer, .cm-announce').forEach(node => node.remove());
            output.querySelectorAll('[contenteditable]').forEach(node => node.removeAttribute('contenteditable'));
            const head = output.querySelector('head');
            if (head) {
                const oldTitle = head.querySelector('title');
                if (oldTitle) oldTitle.remove();
                const titleEl = document.createElement('title');
                titleEl.textContent = title;
                head.append(titleEl);
                const styleEl = document.createElement('style');
                styleEl.textContent = cssText + "\\nhtml, body { height: auto !important; overflow: auto !important; }\\n.cm-editor, .cm-scroller { height: auto !important; overflow: visible !important; }\\nbody { max-width: 1120px; margin: 0 auto; }";
                head.append(styleEl);
            }
            const originals = document.querySelectorAll('img');
            output.querySelectorAll('img').forEach((image, index) => {
                if (image.classList.contains('cm-widgetBuffer')) {
                    image.remove();
                    return;
                }
                const source = originals[index];
                const selected = (source && (source.currentSrc || source.src)) || image.getAttribute('src') || '';
                if (selected.startsWith('ateaching-md-image:')) {
                    const embedded = images[selected] || (source && images[source.src]);
                    image.removeAttribute('srcset');
                    if (embedded) image.setAttribute('src', embedded);
                }
            });
            return '<!doctype html>\\n' + output.outerHTML;
            """,
            arguments: ["title": title, "cssText": cssText, "images": images],
            contentWorld: .page
        ) as? String ?? ""
        return Data(html.utf8)
    }

    @MainActor
    private static func portableLessonHTML(in webView: WKWebView, title: String, images: [String: String]) async throws -> Data {
        let html = try await webView.callAsyncJavaScript("""
            const output = document.documentElement.cloneNode(true);
            output.querySelectorAll('script').forEach(node => node.remove());
            const titleElement = document.createElement('title');
            titleElement.textContent = title;
            output.querySelector('head').append(titleElement);
            const originals = document.querySelectorAll('#md-root img');
            output.querySelectorAll('#md-root img').forEach((image, index) => {
                const source = originals[index];
                const selected = source.currentSrc || source.src;
                const local = value => value.startsWith('ateaching-md-image:');
                if (local(selected) || local(source.src) || source.srcset.includes('ateaching-md-image:')) {
                    const embedded = images[selected] || images[source.src];
                    image.removeAttribute('srcset');
                    if (embedded) image.setAttribute('src', embedded);
                    else if (local(source.src)) image.removeAttribute('src');
                }
            });
            return '<!doctype html>' + output.outerHTML;
            """, arguments: ["title": title, "images": images], contentWorld: .page)
        guard let html = html as? String else { throw CocoaError(.fileWriteUnknown) }
        return Data(html.utf8)
    }

    private struct LessonPDFImage: Sendable {
        let url: String
        let rect: CGRect
        let clip: CGRect
        let radius: CGFloat
    }

    @MainActor
    private static func renderCompactPDF(
        from webView: WKWebView, contentSize: Any?, exportJPEGs: [String: Data], recordStage: ((String) -> Void)?
    ) async throws -> Data {
        let size = contentSize as? [String: NSNumber]
        let width = CGFloat(size?["width"]?.doubleValue ?? 960)
        let height = CGFloat(size?["height"]?.doubleValue ?? 1400)
        let paper = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 24
        let scale = (paper.width - 2 * margin) / width
        let pageCapacity = floor((paper.height - 2 * margin) / scale)
        recordStage?("计算 A4 分页位置")
        let result = try await webView.callAsyncJavaScript(
            lessonPageBreakScript, arguments: ["capacity": pageCapacity, "height": height], contentWorld: .page
        )
        guard let breaks = result as? [Double], breaks.count >= 2 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let images = try await lessonPDFImages(in: webView, exportJPEGs: exportJPEGs)
        recordStage?("原生写入压缩题图（\(images.count) 处）")
        let heights = zip(breaks, breaks.dropFirst()).map { CGFloat($1 - $0) }
        var batches: [(data: Data, heights: [CGFloat])] = []
        var first = 0
        while first < heights.count {
            var end = first + 1
            while end < heights.count, breaks[end + 1] - breaks[first] <= 13_500 { end += 1 }
            let configuration = WKPDFConfiguration()
            configuration.rect = CGRect(x: 0, y: breaks[first], width: width, height: breaks[end] - breaks[first])
            configuration.allowTransparentBackground = false
            recordStage?("生成 A4 PDF 第 \(first + 1)–\(end) 页，共 \(heights.count) 页")
            let data = try await webView.markdownCreatePDF(configuration: configuration, timeout: .seconds(20))
            batches.append((data, Array(heights[first..<end])))
            first = end
        }

        recordStage?("合并 A4 PDF（\(heights.count) 页）")
        let captured = batches
        return try await Task.detached(priority: .utility) {
            let output = NSMutableData()
            var mediaBox = paper
            guard let consumer = CGDataConsumer(data: output as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let compressedImages = exportJPEGs.compactMapValues { data in
                CGDataProvider(data: data as CFData).flatMap {
                    CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                }
            }
            var sourceTop: CGFloat = 0
            var nextImage = 0
            for batch in captured {
                guard let provider = CGDataProvider(data: batch.data as CFData),
                      let document = CGPDFDocument(provider),
                      let page = document.page(at: 1) else { throw CocoaError(.fileReadCorruptFile) }
                let source = page.getBoxRect(.mediaBox)
                var offset: CGFloat = 0
                for height in batch.heights {
                    context.beginPDFPage(nil)
                    context.saveGState()
                    let upperEdge = paper.height - margin
                    context.clip(to: CGRect(
                        x: margin, y: upperEdge - height * scale, width: paper.width - 2 * margin, height: height * scale
                    ))
                    context.translateBy(x: margin, y: upperEdge - (source.maxY - offset) * scale)
                    context.scaleBy(x: scale, y: scale)
                    context.drawPDFPage(page)
                    context.restoreGState()
                    let sourceBottom = sourceTop + height
                    while nextImage < images.count, images[nextImage].clip.maxY <= sourceTop { nextImage += 1 }
                    for image in images.dropFirst(nextImage) {
                        if image.clip.minY >= sourceBottom { break }
                        guard let compressed = compressedImages[image.url] else { throw CocoaError(.fileReadCorruptFile) }
                        func onPaper(_ rect: CGRect) -> CGRect {
                            CGRect(x: margin + rect.minX * scale, y: upperEdge - (rect.maxY - sourceTop) * scale,
                                   width: rect.width * scale, height: rect.height * scale)
                        }
                        context.saveGState()
                        context.clip(to: CGRect(x: margin, y: upperEdge - height * scale,
                                                width: paper.width - 2 * margin, height: height * scale))
                        let clip = onPaper(image.clip)
                        context.addPath(CGPath(roundedRect: clip, cornerWidth: image.radius * scale,
                                               cornerHeight: image.radius * scale, transform: nil))
                        context.clip()
                        context.draw(compressed, in: onPaper(image.rect))
                        context.restoreGState()
                    }
                    context.endPDFPage()
                    offset += height
                    sourceTop = sourceBottom
                }
            }
            context.closePDF()
            return output as Data
        }.value
    }

    @MainActor
    private static func lessonPDFImages(in webView: WKWebView, exportJPEGs: [String: Data]) async throws -> [LessonPDFImage] {
        guard !exportJPEGs.isEmpty else { return [] }
        let result = try await webView.callAsyncJavaScript("""
            const urls = new Set(exportURLs);
            const px = value => parseFloat(value) || 0;
            const results = [];
            for (const image of document.querySelectorAll('#md-root img')) {
                const url = image.currentSrc || image.src;
                if (!urls.has(url) || !image.complete || !image.naturalWidth) continue;
                const style = getComputedStyle(image);
                if (style.visibility !== 'visible' || style.opacity !== '1' || style.transform !== 'none'
                    || style.objectFit !== 'contain' || style.objectPosition !== '50% 50%'
                    || image.closest('a, [style*="transform"]')) continue;
                const box = image.getBoundingClientRect();
                const left = px(style.borderLeftWidth) + px(style.paddingLeft);
                const right = px(style.borderRightWidth) + px(style.paddingRight);
                const top = px(style.borderTopWidth) + px(style.paddingTop);
                const bottom = px(style.borderBottomWidth) + px(style.paddingBottom);
                const w = box.width - left - right, h = box.height - top - bottom;
                if (w <= 0 || h <= 0) continue;
                const ratio = Math.min(w / image.naturalWidth, h / image.naturalHeight);
                const iw = image.naturalWidth * ratio, ih = image.naturalHeight * ratio;
                const x = box.left + left + window.scrollX, y = box.top + top + window.scrollY;
                const radius = Math.max(0, px(style.borderTopLeftRadius) - px(style.borderLeftWidth));
                results.push({url, rect: [x + (w - iw) / 2, y + (h - ih) / 2, iw, ih], clip: [x, y, w, h], radius});
                // Freeze the box before swapping its bitmap for a transparent pixel. WebKit
                // still draws the configured border and keeps the surrounding layout intact.
                image.style.setProperty('width', (style.boxSizing === 'border-box' ? box.width : w) + 'px', 'important');
                image.style.setProperty('height', (style.boxSizing === 'border-box' ? box.height : h) + 'px', 'important');
                image.style.setProperty('content', 'url(data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7)', 'important');
            }
            return results;
            """, arguments: ["exportURLs": Array(exportJPEGs.keys)], contentWorld: .page)
        return (result as? [[String: Any]] ?? []).compactMap { entry -> LessonPDFImage? in
            guard let url = entry["url"] as? String, let rect = entry["rect"] as? [Double], rect.count == 4,
                  let clip = entry["clip"] as? [Double], clip.count == 4,
                  let radius = entry["radius"] as? Double else { return nil }
            return LessonPDFImage(url: url, rect: CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3]),
                                  clip: CGRect(x: clip[0], y: clip[1], width: clip[2], height: clip[3]), radius: radius)
        }.sorted { $0.clip.minY < $1.clip.minY }
    }

    private static let lessonPageBreakScript = """
        const root = document.getElementById('md-root');
        const bottom = Math.min(height, Math.ceil(root.getBoundingClientRect().bottom + window.scrollY));
        const box = rect => [
            Math.floor(rect.top + window.scrollY),
            Math.ceil(rect.bottom + window.scrollY)
        ];
        const visible = rect => rect.width > 0 && rect.height > 0;
        const measure = element => box(element.getBoundingClientRect());
        const fits = ([top, end]) => end > top && end - top <= capacity;
        const headings = 'h1, h2, h3, h4, h5, h6';
        const objects = 'img, svg, .katex, tr';
        const atoms = [];
        const paragraphs = new Map();
        const blocks = [];
        const regions = [];
        const regionStarts = new Map();
        let previousSectionHeading = null;

        // Match the older NodeMarkdown export: measure rendered rows, then
        // fit whole units before considering a break between visual lines.
        root.querySelectorAll(objects).forEach(element => {
            const rect = element.getBoundingClientRect();
            if (visible(rect)) atoms.push(box(rect));
        });
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const range = document.createRange();
        for (let node; (node = walker.nextNode());) {
            if (!node.textContent.trim() || node.parentElement.closest(objects)) continue;
            const paragraph = node.parentElement.closest('p, li, blockquote, pre');
            range.selectNodeContents(node);
            for (const rect of range.getClientRects()) {
                if (!visible(rect)) continue;
                const line = box(rect);
                atoms.push(line);
                if (paragraph) {
                    if (!paragraphs.has(paragraph)) paragraphs.set(paragraph, []);
                    paragraphs.get(paragraph).push(line);
                }
            }
        }
        const merge = (bands, sharedEdge = 0) => {
            bands.sort((a, b) => a[0] - b[0]);
            const merged = [];
            for (const band of bands) {
                const previous = merged[merged.length - 1];
                if (previous && band[0] < previous[1] - sharedEdge) previous[1] = Math.max(previous[1], band[1]);
                else merged.push(band.slice());
            }
            return merged;
        };
        const textRows = merge(atoms);
        const firstEndingAfter = (bands, point) => {
            let lo = 0, hi = bands.length;
            while (lo < hi) {
                const mid = (lo + hi) >>> 1;
                if (bands[mid][1] <= point) lo = mid + 1;
                else hi = mid;
            }
            return lo;
        };

        root.querySelectorAll('p, li, pre, blockquote, figure, table').forEach(element => {
            const rect = measure(element);
            if (fits(rect)) {
                blocks.push(rect);
            } else {
                // Long paragraphs can flow across pages. Keep at least two
                // lines together at each end when the line heights allow it.
                const lines = merge(paragraphs.get(element) || []);
                if (lines.length > 2) {
                    blocks.push([lines[0][0], lines[1][1]], [lines.at(-2)[0], lines.at(-1)[1]]);
                }
            }
        });
        root.querySelectorAll(headings).forEach(element => {
            const rect = measure(element);
            const following = textRows[firstEndingAfter(textRows, rect[1])];
            const group = following ? [rect[0], following[1]] : rect;
            if (fits(group)) blocks.push(group);
        });

        for (const section of root.querySelectorAll(':scope > section[data-block-index]')) {
            // The Web renderer paints a tint over consecutive sections.
            // Its region key records the start/end flags at each level.
            const key = section.dataset.lectureRegionKey;
            const [levels, starts, ends] = key ? JSON.parse(key) : [[], [], []];
            const layers = section.querySelectorAll(':scope > .md-web-lecture-layer');
            levels.forEach((level, index) => {
                const layer = layers[index];
                if (!layer || !layer.style.borderInlineEnd) return;
                const [top, end] = measure(layer);
                if (starts[index]) regionStarts.set(level, previousSectionHeading?.[0] ?? top);
                if (ends[index] && regionStarts.has(level)) {
                    const start = regionStarts.get(level);
                    regionStarts.delete(level);
                    if (fits([start, end])) regions.push([start, end]);
                }
            });
            const heading = section.matches(headings) ? section : section.querySelector(':scope > :is(' + headings + ')');
            previousSectionHeading = heading ? measure(heading) : null;
        }

        // The measured bounds are rounded outwards. Adjacent blocks may
        // share one pixel without belonging to the same keep-together group.
        const regionGroups = merge(regions, 1);
        const blockGroups = merge(blocks.filter(fits), 1);
        const breaks = [0];
        let current = 0;
        const startOfCrossing = (bands, point) => {
            const span = bands[firstEndingAfter(bands, point)];
            return span && span[0] < point && span[0] > current + 1 ? span[0] : null;
        };
        while (current < bottom) {
            let next = Math.min(current + capacity, bottom);
            if (next < bottom) {
                next = startOfCrossing(regionGroups, next) ?? startOfCrossing(blockGroups, next) ?? next;
                next = startOfCrossing(textRows, next) ?? next;
            }
            breaks.push(next);
            current = next;
        }
        return breaks.length > 1 ? breaks : [0, 1];
        """

    /// WebKit's vector PDF can paint the transparent stops of CSS gradients black.
    /// Capture the existing Web layout in strips to preserve its composited colors.
    @MainActor
    private static func renderCompositedPDF(
        from webView: WKWebView, bounds: CGRect, recordStage: ((String) -> Void)?
    ) async throws -> Data {
        let stripHeight: CGFloat = 1024
        let count = Int(ceil(bounds.height / stripHeight))
        recordStage?("准备渐变截图 PDF（\(Int(bounds.width)) × \(Int(bounds.height)) pt，2 倍宽度，共 \(count) 段）")
        let output = NSMutableData()
        var mediaBox = bounds
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.beginPDFPage(nil)
        for (index, top) in stride(from: CGFloat(0), to: bounds.height, by: stripHeight).enumerated() {
            try Task.checkCancellation()
            let height = min(stripHeight, bounds.height - top)
            let configuration = WKSnapshotConfiguration()
            configuration.rect = CGRect(x: 0, y: top, width: bounds.width, height: height)
            configuration.snapshotWidth = NSNumber(value: Double(bounds.width * 2))
            recordStage?("抓取截图 \(index + 1)/\(count)")
            let snapshot = try await webView.takeSnapshot(configuration: configuration)
            recordStage?("压入 PDF 截图 \(index + 1)/\(count)")
            #if os(macOS)
            let image = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let image = snapshot.cgImage
            #endif
            guard let image else { throw CocoaError(.fileWriteUnknown) }
            context.draw(image, in: CGRect(x: 0, y: bounds.height - top - height, width: bounds.width, height: height))
        }
        recordStage?("封装截图 PDF")
        context.endPDFPage()
        context.closePDF()
        return output as Data
    }

    static func renderedHTML(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        scale: Double = 0.6,
        usesLocalImages: Bool = false,
        embedsKaTeXFonts: Bool = false
    ) -> String {
        let blocks = markdownWebRenderBlocks(source: source, previousBlocks: [], includesPrefixes: style.showsLevelPrefixes)
        let patchScript = markdownWebBuildPatchScript(previousBlocks: [], nextBlocks: blocks)
        let renderScript = """
        <script>
        document.addEventListener('DOMContentLoaded', function () {
            document.getElementById('md-root').dataset.exportCompatibility = "true";
            window.markdownRenderer.setVirtualized(false);
            \(patchScript)
        });
        </script>
        """
        let html = injectExportStyle(
            into: markdownWebBootstrapHTML(
                style: style, preferredScheme: preferredScheme, usesLocalImages: usesLocalImages, embedsKaTeXFonts: embedsKaTeXFonts
            ),
            style: style,
            scale: scale
        )
        if let range = html.range(of: "</body>") {
            return html.replacingCharacters(in: range, with: renderScript + "\n</body>")
        }
        return html + renderScript
    }

    private static func injectExportStyle(into html: String, style: MarkdownDocumentStyle, scale: Double) -> String {
        let css = """
        <style id="markdown-export-layout-style">
        html { background-color: var(--paper); }
        body {
            margin: 0 !important;
            padding: 24px !important;
            box-sizing: border-box !important;
            -webkit-print-color-adjust: exact !important;
            print-color-adjust: exact !important;
        }
        #md-root {
            padding-block: 0 !important;
            padding-inline: var(--lecture-padding, 0px) !important;
            font-size: \(style.body.fontSize * scale)px !important;
            -webkit-print-color-adjust: exact !important;
            print-color-adjust: exact !important;
        }
        #md-root h1 { font-size: \(style.h1.fontSize * scale)px !important; }
        #md-root h2 { font-size: \(style.h2.fontSize * scale)px !important; }
        #md-root h3 { font-size: \(style.h3.fontSize * scale)px !important; }
        #md-root h4 { font-size: \(style.h4.fontSize * scale)px !important; }
        #md-root h5 { font-size: \(style.h5.fontSize * scale)px !important; }
        #md-root h6 { font-size: \(style.h6.fontSize * scale)px !important; }
        #md-root blockquote { font-size: \(style.comment.fontSize * scale)px !important; }
        </style>
        """
        if let range = html.range(of: "</head>") {
            return html.replacingCharacters(in: range, with: css + "\n</head>")
        }
        return css + html
    }

    #if os(macOS)
    @MainActor
    private static func renderStaticHTML(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?
    ) throws -> String {
        let webView = try loadedWebView(source: source, style: style, preferredScheme: preferredScheme, baseURL: baseURL)
        let outerHTML = webView.markdownEvaluateJavaScriptSync(
            "document.documentElement.outerHTML;",
            timeout: 5
        ) as? String
        guard let outerHTML, !outerHTML.isEmpty else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "生成Markdown HTML失败。"]
            )
        }
        return "<!doctype html>\n" + outerHTML
    }
    #endif

    @MainActor
    private static func renderPDFData(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?,
        scale: Double = 0.6,
        editorWidth: CGFloat? = nil
    ) throws -> Data {
        try renderImmersivePaginatedPDFSync(
            source: source,
            style: style,
            preferredScheme: preferredScheme,
            baseURL: baseURL,
            scale: scale,
            editorWidth: editorWidth,
            isLessonMode: style.showsLessonHeadingBands
        )
    }

    private static let pdfContentSizeScript = """
        (() => {
            const root = document.getElementById('md-root') || document.body;
            return {
                width: Math.max(document.documentElement.scrollWidth, root.scrollWidth, 960),
                height: Math.max(document.documentElement.scrollHeight, root.scrollHeight, 1)
            };
        })();
        """

    @MainActor
    private static func pdfConfiguration(for webView: WKWebView, contentSize: Any?) -> WKPDFConfiguration {
        let size = contentSize as? [String: NSNumber]
        let width = CGFloat(size?["width"]?.doubleValue ?? 960)
        let height = CGFloat(size?["height"]?.doubleValue ?? 1400)
        let rect = CGRect(x: 0, y: 0, width: max(1, width), height: max(1, height))
        webView.frame = rect
        let configuration = WKPDFConfiguration()
        configuration.rect = rect
        configuration.allowTransparentBackground = false
        return configuration
    }

    @MainActor
    private static func loadedWebView(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?,
        scale: Double = 0.6
    ) throws -> WKWebView {
        let html = renderedHTML(source: source, style: style, preferredScheme: preferredScheme, scale: scale)
        let configuration = WKWebViewConfiguration()
        configuration.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        configuration.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 1400), configuration: configuration)
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        let loader = MarkdownExportWebViewLoader()
        webView.navigationDelegate = loader
        webView.loadHTMLString(html, baseURL: baseURL ?? Bundle.main.resourceURL)
        try loader.waitSynchronouslyUntilFinished(timeout: 60)
        let diagramDeadline = Date().addingTimeInterval(15)
        while Date() < diagramDeadline,
              let pending = webView.markdownEvaluateJavaScriptSync("window.markdownRenderer.pendingDiagramCount()", timeout: 2) as? Int,
              pending > 0 {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        _ = webView.markdownEvaluateJavaScriptSync("document.fonts && document.fonts.ready ? document.fonts.ready : Promise.resolve();", timeout: 10)
        _ = webView.markdownEvaluateJavaScriptSync(
            """
            (function() {
                const images = Array.from(document.images || []);
                if (images.length === 0) { return Promise.resolve(true); }
                return Promise.all(images.map(function(img) {
                    if (img.complete) { return Promise.resolve(true); }
                    return new Promise(function(resolve) {
                        img.addEventListener('load', function() { resolve(true); }, { once: true });
                        img.addEventListener('error', function() { resolve(false); }, { once: true });
                    });
                }));
            })();
            """,
            timeout: 20
        )
        return webView
    }
}

private final class MarkdownExportWebViewLoader: NSObject, WKNavigationDelegate {
    private var settled = false
    private var finished = false
    private var capturedError: Error?

    func waitUntilFinished(timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !finished && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try checkLoadResult()
    }

    func waitSynchronouslyUntilFinished(timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !finished && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        try checkLoadResult()
    }

    private func checkLoadResult() throws {
        if !finished {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "加载Markdown导出页面超时。"]
            )
        }
        if let capturedError { throw capturedError }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !settled else { return }
        settled = true
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !settled else { return }
        settled = true
        capturedError = error
        finished = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !settled else { return }
        settled = true
        capturedError = error
        finished = true
    }
}

private extension WKWebView {
    @MainActor
    func markdownCreatePDF(configuration: WKPDFConfiguration, timeout: Duration) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            var settled = false
            let deadline = Task { @MainActor in
                do { try await Task.sleep(for: timeout) } catch { return }
                guard !settled else { return }
                settled = true
                continuation.resume(throwing: NSError(
                    domain: "MarkdownExportRenderer", code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "生成下课 PDF 页面超时，已结束本次导出。"]
                ))
            }
            createPDF(configuration: configuration) { result in
                guard !settled else { return }
                settled = true
                deadline.cancel()
                continuation.resume(with: result)
            }
        }
    }

    @MainActor
    func markdownEvaluateJavaScriptSync(_ script: String, timeout: TimeInterval) -> Any {
        var resultValue: Any?
        var settled = false
        evaluateJavaScript(script) { result, _ in
            resultValue = result
            settled = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !settled && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        return resultValue as Any
    }

    @MainActor
    func markdownCreatePDFSync(configuration: WKPDFConfiguration, timeout: TimeInterval) throws -> Data {
        var outputData: Data?
        var outputError: Error?
        var settled = false
        createPDF(configuration: configuration) { result in
            switch result {
            case let .success(data):
                outputData = data
            case let .failure(error):
                outputError = error
            }
            settled = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !settled && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        if !settled {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "生成Markdown PDF超时。"]
            )
        }
        if let outputError { throw outputError }
        return outputData ?? Data()
    }

    func markdownTakeSnapshotSync(configuration: WKSnapshotConfiguration, timeout: TimeInterval) throws -> CGImage {
        var outputImage: CGImage?
        var outputError: Error?
        var settled = false
        takeSnapshot(with: configuration) { image, error in
            if let error {
                outputError = error
            } else if let image {
                #if os(macOS)
                outputImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                outputImage = image.cgImage
                #endif
            }
            settled = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !settled && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        if !settled {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "生成 Markdown PDF 截图超时。"]
            )
        }
        if let outputError { throw outputError }
        guard let outputImage else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "无法获取页面渲染图像。"]
            )
        }
        return outputImage
    }
}

private final class ImmersiveExportReadyHandler: NSObject, WKScriptMessageHandler {
    private(set) var isReady = false
    private var continuation: CheckedContinuation<Void, Never>?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], (body["kind"] as? String) == "ready" else { return }
        isReady = true
        continuation?.resume()
        continuation = nil
    }

    @MainActor
    func waitUntilReady(timeout: TimeInterval) async throws {
        if isReady { return }
        let deadline = Date().addingTimeInterval(timeout)
        while !isReady && Date() < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        guard isReady else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: "沉浸式导出渲染器初始化超时。"]
            )
        }
    }

    @MainActor
    func waitSynchronouslyUntilReady(timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !isReady && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        guard isReady else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: "沉浸式导出渲染器初始化超时。"]
            )
        }
    }
}

private struct ExportPageSlice {
    let y: CGFloat
    let height: CGFloat
}

private struct ExportPageSpec {
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let marginTop: CGFloat
    let marginBottom: CGFloat
    let marginLeft: CGFloat
    let marginRight: CGFloat
    let contentWidth: CGFloat
    let singleLongPage: Bool

    var printableWidth: CGFloat { max(120, pageWidth - marginLeft - marginRight) }
    var printableHeight: CGFloat { max(120, pageHeight - marginTop - marginBottom) }
    var pageContentHeight: CGFloat { (printableHeight / (printableWidth / contentWidth)).rounded() }
}

private extension MarkdownExportRenderer {
    static let a4Width: CGFloat = 595.28
    static let a4Height: CGFloat = 841.89
    static let a4Margin: CGFloat = 36

    static func resolveExportPageSpec(editorWidth: CGFloat?, scale: Double) -> ExportPageSpec {
        let pdfSettings = TeachingPDFSettingsStore.loadEffective()
        if pdfSettings.wysiwygExportEnabled {
            let width = max(360, (editorWidth ?? 1120).rounded())
            return ExportPageSpec(
                pageWidth: a4Width,
                pageHeight: a4Height,
                marginTop: a4Margin,
                marginBottom: a4Margin,
                marginLeft: a4Margin,
                marginRight: a4Margin,
                contentWidth: width,
                singleLongPage: false
            )
        }
        let rawWidth: CGFloat
        let rawHeight: CGFloat
        switch pdfSettings.paperPreset {
        case .a4:
            rawWidth = a4Width
            rawHeight = a4Height
        case .letter:
            rawWidth = 612
            rawHeight = 792
        case .custom:
            rawWidth = CGFloat(pdfSettings.customWidth)
            rawHeight = CGFloat(pdfSettings.customHeight)
        }
        let pageWidth = pdfSettings.orientation == .landscape ? rawHeight : rawWidth
        let pageHeight = pdfSettings.orientation == .landscape ? rawWidth : rawHeight
        let clampedScale = max(0.25, min(2.0, scale))
        let multiplier = 0.6 / clampedScale
        let contentWidth = max(360, CGFloat((pdfSettings.fixedExportWidth * multiplier).rounded()))
        return ExportPageSpec(
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            marginTop: CGFloat(pdfSettings.marginTop),
            marginBottom: CGFloat(pdfSettings.marginBottom),
            marginLeft: CGFloat(pdfSettings.marginLeft),
            marginRight: CGFloat(pdfSettings.marginRight),
            contentWidth: contentWidth,
            singleLongPage: pdfSettings.paginationStrategy == .singleLongPage
        )
    }

    @MainActor
    static func makeImmersiveExportWebView(
        baseURL: URL?,
        contentWidth: CGFloat,
        compressesImages: Bool
    ) throws -> (WKWebView, ImmersiveExportReadyHandler) {
        guard let bundleDir = Bundle.main.url(forResource: "ImmersiveMarkdown", withExtension: "bundle") else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -11,
                userInfo: [NSLocalizedDescriptionKey: "缺少 ImmersiveMarkdown.bundle 资源。"]
            )
        }
        let configuration = WKWebViewConfiguration()
        let readyHandler = ImmersiveExportReadyHandler()
        configuration.userContentController.add(readyHandler, name: "immersive")
        if let baseURL {
            let imageLoader = MarkdownLocalImageLoader(
                directory: baseURL,
                compressesForExport: compressesImages,
                capturesExportImages: false
            )
            configuration.setURLSchemeHandler(imageLoader, forURLScheme: "ateaching-md-image")
        }
        let webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: contentWidth, height: 2400),
            configuration: configuration
        )
        #if os(macOS)
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        let indexURL = bundleDir.appendingPathComponent("index.html")
        webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
        return (webView, readyHandler)
    }

    @MainActor
    static func renderImmersivePaginatedPDFAsync(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?,
        scale: Double,
        editorWidth: CGFloat?,
        isLessonMode: Bool,
        compressesImages: Bool,
        recordStage: ((String) -> Void)?
    ) async throws -> Data {
        let spec = resolveExportPageSpec(editorWidth: editorWidth, scale: scale)
        let contentWidth = spec.contentWidth
        let pageContentHeight = spec.singleLongPage ? 1_000_000 : spec.pageContentHeight

        recordStage?("初始化沉浸式 Web 导出引擎")
        let (webView, readyHandler) = try makeImmersiveExportWebView(
            baseURL: baseURL,
            contentWidth: contentWidth,
            compressesImages: compressesImages
        )
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "immersive") }
        try await readyHandler.waitUntilReady(timeout: 30)

        let dark = preferredScheme == .dark
        let styleArgs = style.immersiveWebStyleArguments(dark: dark)
        let properties = styleArgs["properties"] as? [String: String] ?? [:]
        let prefixes = styleArgs["prefixes"] as? [[String]] ?? []

        recordStage?("加载同款样式与文档内容")
        _ = try await webView.callAsyncJavaScript(
            """
            window.immersive.open(source, 1, 0, "", false, false, lessonMode, [], 0, false);
            window.immersive.style(properties, dark, false, prefixes);
            return window.immersive.prepareExport();
            """,
            arguments: [
                "source": source,
                "lessonMode": isLessonMode,
                "properties": properties,
                "dark": dark,
                "prefixes": prefixes
            ],
            contentWorld: .page
        )

        recordStage?("展开完整文档并等待图片与字体")
        var currentHeight: CGFloat = 2400
        var lastComplete = false
        var lastMeasuredHeight: CGFloat = 0
        var expandRounds = 0
        var expandExitReason = "maxRounds"
        var lastHeightDelta: CGFloat = 0
        var firstVpTo = -1
        var prevVpTo = -1
        var vpChanges = 0
        for round in 1...14 {
            expandRounds = round
            let info = try await webView.callAsyncJavaScript("return window.immersive.prepareExport();", contentWorld: .page) as? [String: Any]
            let measuredHeight = CGFloat((info?["height"] as? NSNumber)?.doubleValue ?? Double(currentHeight))
            let complete = (info?["complete"] as? Bool) ?? false
            if let roundVpTo = (info?["vpTo"] as? NSNumber)?.intValue {
                if firstVpTo < 0 { firstVpTo = roundVpTo }
                if prevVpTo >= 0 && roundVpTo != prevVpTo { vpChanges += 1 }
                prevVpTo = roundVpTo
            }
            lastHeightDelta = measuredHeight - lastMeasuredHeight
            lastComplete = complete
            lastMeasuredHeight = measuredHeight
            let neededHeight = max(measuredHeight + 240, complete ? measuredHeight + 64 : max(currentHeight + 8000, currentHeight * 2))
            if neededHeight > currentHeight + 4 {
                currentHeight = neededHeight
                webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: currentHeight)
                try await Task.sleep(for: .milliseconds(20))
            } else if !complete {
                currentHeight = max(currentHeight + 8000, currentHeight * 2)
                webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: currentHeight)
                try await Task.sleep(for: .milliseconds(20))
            } else {
                expandExitReason = "complete"
                break
            }
        }

        let mediaWaitInfo = try await webView.callAsyncJavaScript(
            """
            const imgs = Array.from(document.images || []).filter(img => !img.classList.contains('cm-widgetBuffer'));
            imgs.forEach(img => { img.loading = 'eager'; });
            await Promise.allSettled([
                document.fonts ? document.fonts.ready : Promise.resolve(),
                ...imgs.map(img => img.complete ? Promise.resolve() : new Promise(resolve => {
                    img.addEventListener('load', resolve, {once: true});
                    img.addEventListener('error', resolve, {once: true});
                }))
            ]);
            const exportInfo = window.immersive.prepareExport();
            const incompleteImgs = imgs.filter(img => !img.complete || img.naturalWidth === 0);
            const imgSamples = incompleteImgs.slice(0, 3).map(img => {
                const raw = img.getAttribute('src') || img.src || '';
                const shortSrc = raw.length > 60 ? raw.slice(0, 60) + '…' : raw;
                return `${shortSrc}[c=${img.complete ? 1 : 0},w=${img.naturalWidth},cls=${img.className || ''}]`;
            });
            return {
                imgTotal: imgs.length,
                imgIncomplete: incompleteImgs.length,
                imgSamples,
                fontStatus: document.fonts ? String(document.fonts.status) : 'none',
                exportInfo
            };
            """,
            contentWorld: .page
        ) as? [String: Any]
        let imgTotal = (mediaWaitInfo?["imgTotal"] as? NSNumber)?.intValue ?? 0
        let imgIncomplete = (mediaWaitInfo?["imgIncomplete"] as? NSNumber)?.intValue ?? 0
        let imgSamples = (mediaWaitInfo?["imgSamples"] as? [String]) ?? []
        let fontStatus = (mediaWaitInfo?["fontStatus"] as? String) ?? "unknown"
        try await Task.sleep(for: .milliseconds(40))
        var vpFrom = -1
        var vpTo = -1
        var docLen = -1
        var contentH = -1
        var rectH = -1
        var scrollH = -1
        var winH = -1
        var vis = "unknown"
        var rafCount = -1
        if let finalInfo = try await webView.callAsyncJavaScript("return window.immersive.prepareExport();", contentWorld: .page) as? [String: Any] {
            lastComplete = (finalInfo["complete"] as? Bool) ?? lastComplete
            vpFrom = (finalInfo["vpFrom"] as? NSNumber)?.intValue ?? vpFrom
            vpTo = (finalInfo["vpTo"] as? NSNumber)?.intValue ?? vpTo
            docLen = (finalInfo["docLen"] as? NSNumber)?.intValue ?? docLen
            contentH = (finalInfo["contentH"] as? NSNumber)?.intValue ?? contentH
            rectH = (finalInfo["rectH"] as? NSNumber)?.intValue ?? rectH
            scrollH = (finalInfo["scrollH"] as? NSNumber)?.intValue ?? scrollH
            winH = (finalInfo["winH"] as? NSNumber)?.intValue ?? winH
            vis = (finalInfo["vis"] as? String) ?? vis
            rafCount = (finalInfo["raf"] as? NSNumber)?.intValue ?? rafCount
            if let finalH = (finalInfo["height"] as? NSNumber)?.doubleValue {
                lastMeasuredHeight = CGFloat(finalH)
                if CGFloat(finalH) + 64 > webView.frame.height {
                    webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: CGFloat(finalH) + 64)
                    try await Task.sleep(for: .milliseconds(30))
                }
            }
        }

        recordStage?("计算自然分页边界")
        _ = try await webView.callAsyncJavaScript(
            "return window.immersive.freezeExportDOM ? window.immersive.freezeExportDOM() : false;",
            contentWorld: .page
        )
        let layoutResult = try await webView.callAsyncJavaScript(
            "return window.immersive.exportPageRects(pageHeight);",
            arguments: ["pageHeight": Double(pageContentHeight)],
            contentWorld: .page
        ) as? [String: Any]
        let (slices, bgColor) = parseExportPageLayout(layoutResult, fallbackHeight: webView.frame.height)
        let snapshotWidth = resolvedSnapshotWidth(contentWidth: contentWidth)
        let baselineMem = String(format: "%.1f", currentProcessFootprintMB())
        let imgSampleText = imgSamples.isEmpty ? "" : " / 图样[\(imgSamples.joined(separator: "; "))]"
        recordStage?("分页基线：宽 \(Int(contentWidth))pt / 页高 \(Int(pageContentHeight))pt / 单页长图 \(spec.singleLongPage) / complete \(lastComplete) / 展开 \(expandRounds)/14(\(expandExitReason),Δ\(Int(lastHeightDelta))pt) / vp \(vpFrom)..\(vpTo)/\(docLen)(首\(firstVpTo),变\(vpChanges)次) / ch \(contentH) / rh \(rectH) / sh \(scrollH) / wh \(winH) / vis \(vis) / raf \(rafCount) / 图 \(imgTotal)(未完\(imgIncomplete))\(imgSampleText) / 字体 \(fontStatus) / 文高 \(Int(lastMeasuredHeight))pt / 帧高 \(Int(webView.frame.height))pt / 页数 \(slices.count) / snapW \(Int(snapshotWidth))pt / 内存 \(baselineMem)MB")

        let (output, context) = try makePaginatedPDFContext(spec: spec)
        for (index, slice) in slices.enumerated() {
            let shouldLogDetail = index < 5 || (index + 1) % 10 == 0 || index + 1 == slices.count
            if shouldLogDetail {
                recordStage?("逐页渲染矢量分页 PDF（\(index + 1)/\(slices.count) 页，y=\(Int(slice.y)) h=\(Int(slice.height))）")
            }
            let pdfConfig = WKPDFConfiguration()
            pdfConfig.rect = CGRect(x: 0, y: slice.y, width: contentWidth, height: slice.height)
            let renderStart = CFAbsoluteTimeGetCurrent()
            let slicePDFData: Data
            do {
                slicePDFData = try await withCheckedThrowingContinuation { continuation in
                    webView.createPDF(configuration: pdfConfig) { result in
                        continuation.resume(with: result)
                    }
                }
            } catch {
                let mem = String(format: "%.1f", currentProcessFootprintMB())
                recordStage?("第 \(index + 1)/\(slices.count) 页矢量导出失败（y=\(Int(slice.y)) h=\(Int(slice.height))，内存 \(mem)MB）：\(error.localizedDescription)")
                throw error
            }
            let renderElapsed = CFAbsoluteTimeGetCurrent() - renderStart

            let drawStart = CFAbsoluteTimeGetCurrent()
            autoreleasepool {
                drawPaginatedVectorPage(
                    context: context,
                    slicePDFData: slicePDFData,
                    sourceSize: CGSize(width: contentWidth, height: slice.height),
                    spec: spec,
                    backgroundColor: bgColor
                )
            }
            let drawElapsed = CFAbsoluteTimeGetCurrent() - drawStart
            if shouldLogDetail {
                let mem = String(format: "%.1f", currentProcessFootprintMB())
                recordStage?(String(
                    format: "完成第 %d/%d 页（vector %.3fs / draw %.3fs / %dB / 内存 %@MB）",
                    index + 1, slices.count, renderElapsed, drawElapsed, slicePDFData.count, mem
                ))
            }
        }
        context.closePDF()
        return output as Data
    }

    @MainActor
    static func renderImmersivePaginatedPDFSync(
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        baseURL: URL?,
        scale: Double,
        editorWidth: CGFloat?,
        isLessonMode: Bool
    ) throws -> Data {
        let spec = resolveExportPageSpec(editorWidth: editorWidth, scale: scale)
        let contentWidth = spec.contentWidth
        let pageContentHeight = spec.singleLongPage ? 1_000_000 : spec.pageContentHeight

        let (webView, readyHandler) = try makeImmersiveExportWebView(
            baseURL: baseURL,
            contentWidth: contentWidth,
            compressesImages: false
        )
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "immersive") }
        try readyHandler.waitSynchronouslyUntilReady(timeout: 30)

        let dark = preferredScheme == .dark
        let styleArgs = style.immersiveWebStyleArguments(dark: dark)
        let properties = styleArgs["properties"] as? [String: String] ?? [:]
        let prefixes = styleArgs["prefixes"] as? [[String]] ?? []

        let payloadData = try JSONSerialization.data(withJSONObject: [
            "source": source,
            "lessonMode": isLessonMode,
            "properties": properties,
            "dark": dark,
            "prefixes": prefixes
        ])
        let payloadJSON = String(decoding: payloadData, as: UTF8.self)
        _ = webView.markdownEvaluateJavaScriptSync(
            """
            (() => {
                const p = \(payloadJSON);
                window.immersive.open(p.source, 1, 0, "", false, false, p.lessonMode, [], 0, false);
                window.immersive.style(p.properties, p.dark, false, p.prefixes);
                return window.immersive.prepareExport();
            })();
            """,
            timeout: 15
        )

        var currentHeight: CGFloat = 2400
        for _ in 0..<14 {
            let info = webView.markdownEvaluateJavaScriptSync("window.immersive.prepareExport()", timeout: 10) as? [String: Any]
            let measuredHeight = CGFloat((info?["height"] as? NSNumber)?.doubleValue ?? Double(currentHeight))
            let complete = (info?["complete"] as? Bool) ?? false
            let neededHeight = max(measuredHeight + 240, complete ? measuredHeight + 64 : currentHeight + 4000)
            if neededHeight > currentHeight + 4 {
                currentHeight = neededHeight
                webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: currentHeight)
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.035))
            } else if !complete {
                currentHeight += 4000
                webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: currentHeight)
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.035))
            } else {
                break
            }
        }

        _ = webView.markdownEvaluateJavaScriptSync(
            """
            (() => {
                const imgs = Array.from(document.images || []);
                imgs.forEach(img => { img.loading = 'eager'; });
                window.__exportAssetsDone = false;
                Promise.allSettled([
                    document.fonts ? document.fonts.ready : Promise.resolve(),
                    ...imgs.map(img => img.complete ? Promise.resolve() : new Promise(resolve => {
                        img.addEventListener('load', resolve, {once: true});
                        img.addEventListener('error', resolve, {once: true});
                    }))
                ]).then(() => { window.__exportAssetsDone = true; });
                return true;
            })();
            """,
            timeout: 5
        )
        let assetDeadline = Date().addingTimeInterval(20)
        while Date() < assetDeadline {
            if (webView.markdownEvaluateJavaScriptSync("window.__exportAssetsDone === true", timeout: 2) as? Bool) == true {
                break
            }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.04))
        if let finalInfo = webView.markdownEvaluateJavaScriptSync("window.immersive.prepareExport()", timeout: 10) as? [String: Any],
           let finalH = (finalInfo["height"] as? NSNumber)?.doubleValue,
           CGFloat(finalH) + 64 > webView.frame.height {
            webView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: CGFloat(finalH) + 64)
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.03))
        }

        _ = webView.markdownEvaluateJavaScriptSync(
            "window.immersive.freezeExportDOM ? window.immersive.freezeExportDOM() : false",
            timeout: 10
        )
        let layoutResult = webView.markdownEvaluateJavaScriptSync(
            "window.immersive.exportPageRects(\(Double(pageContentHeight)))",
            timeout: 10
        ) as? [String: Any]
        let (slices, bgColor) = parseExportPageLayout(layoutResult, fallbackHeight: webView.frame.height)

        let (output, context) = try makePaginatedPDFContext(spec: spec)
        for slice in slices {
            let pdfConfig = WKPDFConfiguration()
            pdfConfig.rect = CGRect(x: 0, y: slice.y, width: contentWidth, height: slice.height)
            let slicePDFData = try createPDFSync(webView: webView, configuration: pdfConfig, timeout: 60)
            autoreleasepool {
                drawPaginatedVectorPage(
                    context: context,
                    slicePDFData: slicePDFData,
                    sourceSize: CGSize(width: contentWidth, height: slice.height),
                    spec: spec,
                    backgroundColor: bgColor
                )
            }
        }
        context.closePDF()
        return output as Data
    }

    @MainActor
    private static func createPDFSync(
        webView: WKWebView,
        configuration: WKPDFConfiguration,
        timeout: TimeInterval
    ) throws -> Data {
        var finished = false
        var output: Result<Data, Error>?
        webView.createPDF(configuration: configuration) { result in
            output = result
            finished = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !finished && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        guard finished, let output else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -15,
                userInfo: [NSLocalizedDescriptionKey: "矢量 PDF 页面导出超时。"]
            )
        }
        return try output.get()
    }

    static func parseExportPageLayout(
        _ raw: [String: Any]?,
        fallbackHeight: CGFloat
    ) -> ([ExportPageSlice], CGColor) {
        let bgString = raw?["background"] as? String ?? "rgb(255, 255, 255)"
        let bgColor = parseCSSRGBColor(bgString) ?? CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let rawPages = raw?["pages"] as? [[String: Any]] ?? []
        let slices: [ExportPageSlice] = rawPages.compactMap { entry in
            guard let y = (entry["y"] as? NSNumber)?.doubleValue,
                  let h = (entry["height"] as? NSNumber)?.doubleValue,
                  h > 0 else { return nil }
            return ExportPageSlice(y: CGFloat(y), height: CGFloat(h))
        }
        if slices.isEmpty {
            return ([ExportPageSlice(y: 0, height: max(1, fallbackHeight))], bgColor)
        }
        return (slices, bgColor)
    }

    static func parseCSSRGBColor(_ css: String) -> CGColor? {
        let nums = css.split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
        guard nums.count >= 3 else { return nil }
        let alpha = nums.count >= 4 ? nums[3] : 1.0
        if alpha <= 0.01 { return CGColor(red: 1, green: 1, blue: 1, alpha: 1) }
        return CGColor(
            red: CGFloat(min(1, max(0, nums[0] / 255))),
            green: CGFloat(min(1, max(0, nums[1] / 255))),
            blue: CGFloat(min(1, max(0, nums[2] / 255))),
            alpha: CGFloat(min(1, max(0, alpha)))
        )
    }

    static func currentProcessFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / (1024 * 1024)
    }

    @MainActor
    static func takeSnapshotWithTimeout(
        _ webView: WKWebView,
        configuration: WKSnapshotConfiguration,
        timeoutSeconds: Double
    ) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let timeoutItem = DispatchWorkItem {
                guard !resumed else { return }
                resumed = true
                continuation.resume(throwing: NSError(
                    domain: "MarkdownExportRenderer",
                    code: -13,
                    userInfo: [NSLocalizedDescriptionKey: "单页截图超时（超过 \(Int(timeoutSeconds)) 秒）"]
                ))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)
            webView.takeSnapshot(with: configuration) { image, error in
                DispatchQueue.main.async {
                    guard !resumed else { return }
                    resumed = true
                    timeoutItem.cancel()
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    #if os(macOS)
                    let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    #else
                    let cgImage = image?.cgImage
                    #endif
                    if let cgImage {
                        continuation.resume(returning: cgImage)
                    } else {
                        continuation.resume(throwing: NSError(
                            domain: "MarkdownExportRenderer",
                            code: -14,
                            userInfo: [NSLocalizedDescriptionKey: "单页截图返回空图像"]
                        ))
                    }
                }
            }
        }
    }

    static func resolvedSnapshotWidth(contentWidth: CGFloat) -> CGFloat {
        #if os(macOS)
        let backingScale = max(1.0, NSScreen.main?.backingScaleFactor ?? 2.0)
        #else
        let backingScale = max(1.0, UIScreen.main.scale)
        #endif
        let preset = TeachingPDFSettingsStore.load().qualityPreset
        return min(contentWidth, preset.targetPhysicalWidth / backingScale)
    }

    static func makePaginatedPDFContext(spec: ExportPageSpec) throws -> (NSMutableData, CGContext) {
        let output = NSMutableData()
        var initialMediaBox = CGRect(x: 0, y: 0, width: spec.pageWidth, height: spec.pageHeight)
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &initialMediaBox, nil) else {
            throw NSError(
                domain: "MarkdownExportRenderer",
                code: -12,
                userInfo: [NSLocalizedDescriptionKey: "无法创建分页 PDF 上下文。"]
            )
        }
        return (output, context)
    }

    static func jpegBackedImage(from image: CGImage, quality: CGFloat = 0.62) -> CGImage? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        return CGImage(
            jpegDataProviderSource: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func drawPaginatedSnapshotPage(
        context: CGContext,
        image: CGImage,
        sourceSize: CGSize,
        spec: ExportPageSpec,
        backgroundColor: CGColor
    ) {
        let printableWidth = spec.printableWidth
        let printableHeight = spec.printableHeight
        let srcW = max(1, sourceSize.width)
        let srcH = max(1, sourceSize.height)
        let scale: CGFloat
        let pageBox: CGRect
        if spec.singleLongPage {
            scale = printableWidth / srcW
            let totalH = max(spec.pageHeight, srcH * scale + spec.marginTop + spec.marginBottom)
            pageBox = CGRect(x: 0, y: 0, width: spec.pageWidth, height: totalH)
        } else {
            scale = min(printableWidth / srcW, printableHeight / srcH)
            pageBox = CGRect(x: 0, y: 0, width: spec.pageWidth, height: spec.pageHeight)
        }
        var box = pageBox
        let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
        context.beginPDFPage(pageInfo)
        context.setFillColor(backgroundColor)
        context.fill(pageBox)

        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawX = spec.marginLeft + (printableWidth - drawW) / 2
        let drawY = pageBox.height - spec.marginTop - drawH

        let quality = TeachingPDFSettingsStore.load().qualityPreset.jpegQuality
        let drawImage = jpegBackedImage(from: image, quality: quality) ?? image
        context.interpolationQuality = .high
        context.draw(drawImage, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        context.endPDFPage()
    }

    static func drawPaginatedVectorPage(
        context: CGContext,
        slicePDFData: Data,
        sourceSize: CGSize,
        spec: ExportPageSpec,
        backgroundColor: CGColor
    ) {
        guard let provider = CGDataProvider(data: slicePDFData as CFData),
              let doc = CGPDFDocument(provider),
              let page = doc.page(at: 1) else {
            return
        }
        let mediaBox = page.getBoxRect(.mediaBox)
        let srcW = max(1, mediaBox.width > 0 ? mediaBox.width : sourceSize.width)
        let srcH = max(1, mediaBox.height > 0 ? mediaBox.height : sourceSize.height)
        let printableWidth = spec.printableWidth
        let printableHeight = spec.printableHeight
        let scale: CGFloat
        let pageBox: CGRect
        if spec.singleLongPage {
            scale = printableWidth / srcW
            let totalH = max(spec.pageHeight, srcH * scale + spec.marginTop + spec.marginBottom)
            pageBox = CGRect(x: 0, y: 0, width: spec.pageWidth, height: totalH)
        } else {
            scale = min(printableWidth / srcW, printableHeight / srcH)
            pageBox = CGRect(x: 0, y: 0, width: spec.pageWidth, height: spec.pageHeight)
        }
        var box = pageBox
        let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
        context.beginPDFPage(pageInfo)
        context.setFillColor(backgroundColor)
        context.fill(pageBox)

        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawX = spec.marginLeft + (printableWidth - drawW) / 2
        let drawY = pageBox.height - spec.marginTop - drawH
        context.saveGState()
        context.translateBy(x: drawX, y: drawY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -mediaBox.minX, y: -mediaBox.minY)
        context.drawPDFPage(page)
        context.restoreGState()
        context.endPDFPage()
    }

    static func composePaginatedSnapshotPDF(
        pageImages: [(CGImage, CGSize)],
        spec: ExportPageSpec,
        backgroundColor: CGColor
    ) throws -> Data {
        let (output, context) = try makePaginatedPDFContext(spec: spec)
        for (image, sourceSize) in pageImages {
            drawPaginatedSnapshotPage(
                context: context,
                image: image,
                sourceSize: sourceSize,
                spec: spec,
                backgroundColor: bgColorFallback(backgroundColor)
            )
        }
        context.closePDF()
        return output as Data
    }

    private static func bgColorFallback(_ color: CGColor) -> CGColor { color }
}
#endif
