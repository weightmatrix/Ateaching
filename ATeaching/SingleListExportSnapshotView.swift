import SwiftUI

// MARK: - 单列表格图片导出快照 - v1 - 使用统一背景板渲染图片

struct SingleListExportSnapshotView: View {
    let rows: [SingleListDocumentRow]
    let styleMap: [String: SingleListRowConfig]
    let title: String
    let titleStyle: SingleListTextStyle
    var uniformConfig: SingleListRowConfig? = nil
    var paragraphSpacing: [MarkdownTableParagraphSpacing] = []

    private var keySpacing: MarkdownTableParagraphSpacing {
        guard let index = MarkdownStyleRole.layoutRoles.firstIndex(of: .h2),
              paragraphSpacing.indices.contains(index) else { return MarkdownTableParagraphSpacing() }
        return paragraphSpacing[index]
    }

    private var contentSpacing: MarkdownTableParagraphSpacing {
        guard let index = MarkdownStyleRole.layoutRoles.firstIndex(of: .body),
              paragraphSpacing.indices.contains(index) else { return MarkdownTableParagraphSpacing() }
        return paragraphSpacing[index]
    }

    var body: some View {
        let keySpace = keySpacing
        let bodySpace = contentSpacing
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title.isEmpty ? "单列表格" : title)
                    .font(.custom(titleStyle.fontName, size: titleStyle.fontSize))
                    .foregroundStyle(exportColor(titleStyle.colorHex))
            }
            .padding(.bottom, 6)

            ForEach(rows) { row in
                let config = uniformConfig ?? styleMap[row.id] ?? .default
                let keyLineSpacing = max(0, (keySpace.lineHeight - 1.2) * config.keyNameStyle.fontSize)
                let bodyLineSpacing = max(0, (bodySpace.lineHeight - 1.2) * config.contentStyle.fontSize)
                VStack(alignment: .leading, spacing: max(8, keySpace.after + bodySpace.before)) {
                    Text(row.keyName.isEmpty ? "未命名词条" : row.keyName)
                        .font(.custom(config.keyNameStyle.fontName, size: config.keyNameStyle.fontSize))
                        .foregroundStyle(exportColor(config.keyNameStyle.colorHex))
                        .lineSpacing(keyLineSpacing)
                        .padding(.leading, max(0, keySpace.indent ?? 0))
                        .padding(.top, max(0, keySpace.before))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(row.content.isEmpty ? " " : row.content)
                        .font(.custom(config.contentStyle.fontName, size: config.contentStyle.fontSize))
                        .foregroundStyle(exportColor(config.contentStyle.colorHex))
                        .lineSpacing(bodyLineSpacing)
                        .padding(.leading, max(0, bodySpace.indent ?? 0))
                        .padding(.bottom, max(0, bodySpace.after))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.48))
                )
            }
        }
    }

    private func exportColor(_ token: String) -> Color {
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lightText: Set<String> = ["white", "#fff", "fff", "#ffffff", "ffffff"]
        if lightText.contains(normalized) { return .primary }
        return colorFromHex(token)
    }
}
