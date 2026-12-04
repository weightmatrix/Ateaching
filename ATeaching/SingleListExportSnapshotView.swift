import SwiftUI

// MARK: - 单列表格图片导出快照 - v1 - 使用统一背景板渲染图片

struct SingleListExportSnapshotView: View {
    let rows: [SingleListDocumentRow]
    let styleMap: [String: SingleListRowConfig]
    let title: String
    let titleStyle: SingleListTextStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title.isEmpty ? "单列表格" : title)
                    .font(.custom(titleStyle.fontName, size: titleStyle.fontSize))
                    .foregroundStyle(exportColor(titleStyle.colorHex))
            }
            .padding(.bottom, 6)

            ForEach(rows) { row in
                let config = styleMap[row.id] ?? .default
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.keyName.isEmpty ? "未命名词条" : row.keyName)
                        .font(.custom(config.keyNameStyle.fontName, size: config.keyNameStyle.fontSize))
                        .foregroundStyle(exportColor(config.keyNameStyle.colorHex))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(row.content.isEmpty ? " " : row.content)
                        .font(.custom(config.contentStyle.fontName, size: config.contentStyle.fontSize))
                        .foregroundStyle(exportColor(config.contentStyle.colorHex))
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
