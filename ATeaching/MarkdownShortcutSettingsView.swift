import SwiftUI

enum MarkdownShortcutDefaults {
    static let save = "Markdown.shortcut.save"
    static let plainBody = "Markdown.shortcut.plainBody"
    static let continueNumber = "Markdown.shortcut.continueNumber"
}

struct MarkdownShortcutSettingsView: View {
    @AppStorage(MarkdownShortcutDefaults.save) private var save = "s"
    @AppStorage(MarkdownShortcutDefaults.plainBody) private var plainBody = "r"
    @AppStorage(MarkdownShortcutDefaults.continueNumber) private var continueNumber = "t"

    var body: some View {
        AppSettingsPage(title: "MD 快捷键", subtitle: "Command 与所选字母组合") {
            AppSettingsCard(title: "编辑与保存", systemImage: "keyboard") {
                shortcut("保存", key: $save, otherKeys: [plainBody, continueNumber])
                Text("上课模式保存并回写已关联的脏包。普通 Markdown 保存当前文档。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                AppSettingsDivider()
                shortcut("切换到无标记正文", key: $plainBody, otherKeys: [save, continueNumber])
                AppSettingsDivider()
                shortcut("延续同层编号", key: $continueNumber, otherKeys: [save, plainBody])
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
