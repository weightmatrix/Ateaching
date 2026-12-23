import SwiftUI

enum MarkdownShortcutDefaults {
    static let save = "Markdown.shortcut.save"
    static let plainBody = "Markdown.shortcut.plainBody"
    static let continueNumber = "Markdown.shortcut.continueNumber"
    static let comment = "Markdown.shortcut.comment"
    static let topicArrows = "Markdown.shortcut.topicArrows"
}

struct MarkdownShortcutSettingsView: View {
    @AppStorage(MarkdownShortcutDefaults.save) private var save = "s"
    @AppStorage(MarkdownShortcutDefaults.plainBody) private var plainBody = "r"
    @AppStorage(MarkdownShortcutDefaults.continueNumber) private var continueNumber = "t"
    @AppStorage(MarkdownShortcutDefaults.comment) private var comment = "y"
    @AppStorage(MarkdownShortcutDefaults.topicArrows) private var topicArrows = true

    var body: some View {
        AppSettingsPage(title: "MD 快捷键", subtitle: "Command 与所选字母组合") {
            AppSettingsCard(title: "编辑与保存", systemImage: "keyboard") {
                shortcut("保存", key: $save, otherKeys: [plainBody, continueNumber, comment])
                Text("上课模式保存并回写已关联的脏包。普通 Markdown 保存当前文档。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                AppSettingsDivider()
                shortcut("切换到无标记正文（仅普通 Markdown）", key: $plainBody, otherKeys: [save, continueNumber, comment])
                AppSettingsDivider()
                shortcut("延续同层编号", key: $continueNumber, otherKeys: [save, plainBody, comment])
                AppSettingsDivider()
                shortcut("切换到引用（> ，上课与教案）", key: $comment, otherKeys: [save, plainBody, continueNumber])
            }
            AppSettingsCard(title: "错落卡片导航", systemImage: "arrow.up.arrow.down") {
                Toggle("⇧↑ / ⇧↓ 切换上一个或下一个词条", isOn: $topicArrows)
            }
        }
    }

    private func shortcut(_ title: String, key: Binding<String>, otherKeys: Set<String>) -> some View {
        Picker(title, selection: key) {
            ForEach(Array("bdeghijklmopqrstuy").map(String.init), id: \.self) { letter in
                if !otherKeys.contains(letter) {
                    Text("⌘" + letter.uppercased()).tag(letter)
                }
            }
        }
        .pickerStyle(.menu)
    }
}
