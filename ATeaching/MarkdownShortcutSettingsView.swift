import SwiftUI

enum MarkdownShortcutDefaults {
    static let save = "Markdown.shortcut.save"
    static let plainBody = "Markdown.shortcut.plainBody"
    static let continueNumber = "Markdown.shortcut.continueNumber"
    static let comment = "Markdown.shortcut.comment"
    static let topicArrows = "Markdown.shortcut.topicArrows"
    static let kp0 = "Markdown.shortcut.kp0"
    static let kp1 = "Markdown.shortcut.kp1"
    static let kp2 = "Markdown.shortcut.kp2"
    static let kp3 = "Markdown.shortcut.kp3"
    static let kp4 = "Markdown.shortcut.kp4"
    static let kpClear = "Markdown.shortcut.kpClearKey"
}

struct MarkdownShortcutSettingsView: View {
    @AppStorage(MarkdownShortcutDefaults.save) private var save = "s"
    @AppStorage(MarkdownShortcutDefaults.plainBody) private var plainBody = "r"
    @AppStorage(MarkdownShortcutDefaults.continueNumber) private var continueNumber = "t"
    @AppStorage(MarkdownShortcutDefaults.comment) private var comment = "y"
    @AppStorage(MarkdownShortcutDefaults.topicArrows) private var topicArrows = true
    @AppStorage(MarkdownShortcutDefaults.kp0) private var kp0 = "0"
    @AppStorage(MarkdownShortcutDefaults.kp1) private var kp1 = "1"
    @AppStorage(MarkdownShortcutDefaults.kp2) private var kp2 = "2"
    @AppStorage(MarkdownShortcutDefaults.kp3) private var kp3 = "3"
    @AppStorage(MarkdownShortcutDefaults.kp4) private var kp4 = "4"
    @AppStorage(MarkdownShortcutDefaults.kpClear) private var kpClear = "backspace"

    var body: some View {
        AppSettingsPage(title: "MD 快捷键", subtitle: "Command 与所选字母或数字组合") {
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
            AppSettingsCard(title: "知识点层级标识（上课与教案，⌘⌥ 组合）", systemImage: "tag") {
                kpShortcut("设为 / 切换为 0 级（哲学）", key: $kp0, otherKeys: [kp1, kp2, kp3, kp4, kpClear])
                AppSettingsDivider()
                kpShortcut("设为 / 切换为 1 级（公理）", key: $kp1, otherKeys: [kp0, kp2, kp3, kp4, kpClear])
                AppSettingsDivider()
                kpShortcut("设为 / 切换为 2 级（模型）", key: $kp2, otherKeys: [kp0, kp1, kp3, kp4, kpClear])
                AppSettingsDivider()
                kpShortcut("设为 / 切换为 3 级（子模型）", key: $kp3, otherKeys: [kp0, kp1, kp2, kp4, kpClear])
                AppSettingsDivider()
                kpShortcut("设为 / 切换为 4 级（碎片）", key: $kp4, otherKeys: [kp0, kp1, kp2, kp3, kpClear])
                AppSettingsDivider()
                kpClearShortcut("删除知识点层级标识", key: $kpClear, otherKeys: [kp0, kp1, kp2, kp3, kp4])
                Text("同一行切换级别保留原 UUID；再按同级快捷键或删除快捷键可清除标识；支持多行选区批量操作。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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

    private func kpShortcut(_ title: String, key: Binding<String>, otherKeys: Set<String>) -> some View {
        Picker(title, selection: key) {
            ForEach(Array("0123456789abcdefghjklmnopqrstuvwxyz").map(String.init), id: \.self) { token in
                if !otherKeys.contains(token) {
                    Text("⌘⌥" + token.uppercased()).tag(token)
                }
            }
        }
        .pickerStyle(.menu)
    }

    private func kpClearShortcut(_ title: String, key: Binding<String>, otherKeys: Set<String>) -> some View {
        Picker(title, selection: key) {
            Text("⌘⌥⌫").tag("backspace")
            ForEach(Array("0123456789abcdefghjklmnopqrstuvwxyz").map(String.init), id: \.self) { token in
                if !otherKeys.contains(token) {
                    Text("⌘⌥" + token.uppercased()).tag(token)
                }
            }
            Text("关闭").tag("off")
        }
        .pickerStyle(.menu)
    }
}
