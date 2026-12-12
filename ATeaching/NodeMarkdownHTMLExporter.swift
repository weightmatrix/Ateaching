import Foundation

// MARK: - NodeMarkdown HTML导出 - v2 - 输出真实HTML并继承NodeMarkdown文档背景
enum NodeMarkdownHTMLExporter {
    static func renderData(
        sourceFileURL: URL,
        document: NodeMarkdownDocument,
        style: NodeMarkdownDocumentStyle
    ) throws -> Data {
        let rows = NodeMarkdownHTMLBuilder.buildRows(
            document: document,
            style: style,
            exportScheme: style.exportColorScheme
        )
        let backgroundHex = NodeMarkdownHTMLBuilder.exportBackgroundHex(for: style)
        let html = NodeMarkdownHTMLBuilder.documentHTML(
            initialRowsHTML: rows,
            backgroundHex: backgroundHex,
            baseURL: sourceFileURL.deletingLastPathComponent(),
            inlineAssets: true
        )
        return Data(html.utf8)
    }
}
