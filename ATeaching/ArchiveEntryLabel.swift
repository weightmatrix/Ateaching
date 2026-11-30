import SwiftUI

struct ArchiveEntryLabel: View {
    let entry: ArchiveEntry

    var body: some View {
        let fileExtension = entry.isDirectory ? "" : entry.url.pathExtension
        let stem = fileExtension.isEmpty ? entry.name : entry.url.deletingPathExtension().lastPathComponent
        let suffix = fileExtension.isEmpty ? "" : "." + fileExtension
        let symbol = entry.iconName.replacingOccurrences(of: ".fill", with: "")
        let tint: Color = entry.isDirectory ? appHighlightBlue : (fileExtension.lowercased() == "md" ? .secondary : entry.iconColor)

        return HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 29, height: 29)
                .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            Text("\(Text(stem))\(Text(suffix).foregroundColor(.secondary))")
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityLabel(entry.name)
    }
}
