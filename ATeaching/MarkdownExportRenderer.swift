import Foundation
import SwiftUI
import CoreGraphics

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
        baseURL: URL?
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
            return try renderPDFData(source: source, style: style, preferredScheme: preferredScheme, baseURL: baseURL)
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
        scale: Double
    ) throws -> Data {
        #if os(macOS)
        return try renderPDFData(
            source: source,
            style: style,
            preferredScheme: preferredScheme,
            baseURL: baseURL,
            scale: scale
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
        recordStage?("构建 Web 页面")
        let configuration = WKWebViewConfiguration()
        let imageLoader = MarkdownLocalImageLoader(
            directory: baseURL, compressesForExport: lightweight, capturesExportImages: htmlTitle != nil
        )
        configuration.setURLSchemeHandler(imageLoader, forURLScheme: "ateaching-md-image")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 1400), configuration: configuration)
        let loader = MarkdownExportWebViewLoader()
        webView.navigationDelegate = loader
        var html = renderedHTML(
            source: source, style: style,
            preferredScheme: lightweight ? .light : (style.courseColorScheme?.colorScheme ?? .light),
            usesLocalImages: true, embedsKaTeXFonts: htmlTitle != nil
        )
        if lightweight {
            let highlightCSS: String
            if let highlight = style.lectureLayout.highlight, highlight.shape == .brush {
                let opacity = min(1, max(0, highlight.color.alpha))
                highlightCSS = ":root { --md-highlight-brush-color: rgba(224, 224, 224, \(opacity)); }"
            } else {
                highlightCSS = "#md-root :is(mark, .md-highlight, .md-level-inline) { background: #ededed !important; }"
            }
            let css = """
            <style>
            :root { --paper: #fff !important; --ink: #242424 !important; }
            #md-root { color: #242424 !important; overflow-wrap: anywhere; }
            #md-root :is(pre, pre code) { white-space: pre-wrap !important; }
            #md-root :is(img, svg, table, .katex-display) { max-inline-size: 100%; }
            #md-root :is(img, svg) { max-block-size: 1100px; object-fit: contain; }
            #md-root table { table-layout: fixed; }
            #md-root .katex-display { overflow-x: auto; }
            #md-root [data-md-layout] { color: #242424 !important; }
            \(highlightCSS)
            #md-root [data-md-layout]::after { background: #f3f3f3 !important; }
            #md-root .md-web-lecture-layer { border-color: #bbb !important; }
            #md-root .md-web-lecture-layer:not([style*="background-color: transparent"]) {
                background-color: #f5f5f5 !important;
            }
            #md-root :is(li, [data-md-heading-prefix])::before { color: #484848 !important; }
            </style>
            """
            html = html.replacingOccurrences(of: "</head>", with: css + "</head>")
        }
        recordStage?("加载 Web 页面（\(html.utf8.count) 字节）")
        webView.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
        try await loader.waitUntilFinished(timeout: 60)
        recordStage?("等待字体、图片和图表")
        _ = try await webView.evaluateJavaScript("""
            (() => {
                const images = Array.from(document.images);
                images.forEach(image => image.loading = 'eager');
                Promise.allSettled([document.fonts.ready, ...images.map(image => image.decode())])
                    .then(() => { window.markdownExportAssetsReady = true; });
                return true;
            })();
            """)
        let deadline = Date().addingTimeInterval(20)
        var assetsReady = false
        while Date() < deadline {
            let ready = try await webView.evaluateJavaScript(
                "window.markdownExportAssetsReady === true && window.markdownRenderer.pendingDiagramCount() === 0"
            ) as? Bool
            if ready == true {
                assetsReady = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let htmlData: Data?
        if let htmlTitle {
            recordStage?("提取整份 HTML")
            htmlData = try await portableLessonHTML(in: webView, title: htmlTitle, images: imageLoader.exportImageDataURLs)
        } else {
            htmlData = nil
        }
        // WebKit's vector PDF capture can paint transparent gradient edges black.
        if lightweight, let highlight = style.lectureLayout.highlight, highlight.shape == .brush {
            _ = try await webView.callAsyncJavaScript("""
                const printStyle = document.createElement('style');
                printStyle.textContent = '#md-root :is(mark, .md-highlight, .md-level-inline) {' +
                    'background: var(--md-highlight-brush-color); border-radius: 20% 12% 18% 10% / 26% 36% 20% 34%; }';
                document.head.append(printStyle);
                """, arguments: [:], contentWorld: .page)
        }
        recordStage?(assetsReady ? "测量页面和识别渐变" : "资源等待超时，测量页面和识别渐变")
        let contentSize = try await webView.evaluateJavaScript(pdfContentSizeScript)
        if lightweight {
            let pdf = try await renderCompactPDF(
                from: webView, contentSize: contentSize, exportJPEGs: imageLoader.exportJPEGs, recordStage: recordStage
            )
            return (pdf, htmlData)
        }
        let pdf = pdfConfiguration(for: webView, contentSize: contentSize)
        let hasGradientHighlight = try await webView.evaluateJavaScript("""
            Array.from(document.querySelectorAll('#md-root :is(mark, .md-highlight, .md-level-inline)'))
                .some(element => getComputedStyle(element).backgroundImage.includes('gradient('))
            """) as? Bool
        if hasGradientHighlight == true {
            return (try await renderCompositedPDF(from: webView, bounds: webView.bounds, recordStage: recordStage), htmlData)
        }
        recordStage?("生成矢量 PDF（\(Int(webView.bounds.width)) × \(Int(webView.bounds.height)) pt）")
        return (try await webView.pdf(configuration: pdf), htmlData)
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
        scale: Double = 0.6
    ) throws -> Data {
        let webView = try loadedWebView(
            source: source,
            style: style,
            preferredScheme: preferredScheme,
            baseURL: baseURL,
            scale: scale
        )
        let contentSize = webView.markdownEvaluateJavaScriptSync(pdfContentSizeScript, timeout: 5)
        return try webView.markdownCreatePDFSync(
            configuration: pdfConfiguration(for: webView, contentSize: contentSize), timeout: 60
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
}
#endif
