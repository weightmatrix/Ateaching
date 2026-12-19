import SwiftUI

struct TeachingPDFSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = TeachingPDFExportSettings()
    @State private var statusMessage = ""
    @State private var didLoad = false

    var body: some View {
        AppSettingsPage(
            title: "PDF设置",
            subtitle: "统一管理即见即所得模式、固定导出宽度、纸张、边距与分页方式"
        ) {
            AppSettingsCard(title: "即见即所得", systemImage: "eye") {
                Toggle("开启即见即所得", isOn: $settings.wysiwygExportEnabled)
                Text("开启后，编辑页导出直接取当前窗口实际宽度（1:1 所见即所得），后台导出对齐 1120px；下方页面设置无效。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            AppSettingsCard(title: "PDF 质量", systemImage: "slider.horizontal.3") {
                Picker("导出质量", selection: $settings.qualityPreset) {
                    ForEach(TeachingPDFExportSettings.QualityPreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                Text("控制导出 PDF 的清晰度与文件体积：标准档兼顾清晰度与 50MB 以内体积，紧凑档体积最小，高清/超清档适合高倍率缩放。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            AppSettingsCard(title: "页面", systemImage: "doc.richtext") {
                LabeledContent("固定导出宽度（px）") {
                    TextField("1120", value: $settings.fixedExportWidth, format: .number.precision(.fractionLength(0)))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }
                Slider(value: $settings.fixedExportWidth, in: 420...2000, step: 10)

                Picker("PDF纸张", selection: $settings.paperPreset) {
                    Text("A4").tag(TeachingPDFExportSettings.PaperPreset.a4)
                    Text("Letter").tag(TeachingPDFExportSettings.PaperPreset.letter)
                    Text("自定义").tag(TeachingPDFExportSettings.PaperPreset.custom)
                }

                Picker("PDF方向", selection: $settings.orientation) {
                    Text("纵向").tag(TeachingPDFExportSettings.Orientation.portrait)
                    Text("横向").tag(TeachingPDFExportSettings.Orientation.landscape)
                }

                Picker("分页策略", selection: $settings.paginationStrategy) {
                    Text("分页").tag(TeachingPDFExportSettings.PaginationStrategy.paged)
                    Text("单长页").tag(TeachingPDFExportSettings.PaginationStrategy.singleLongPage)
                }

                if settings.paperPreset == .custom {
                    LabeledContent("宽") {
                        TextField("595", value: $settings.customWidth, format: .number.precision(.fractionLength(0...1)))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 120)
                    }
                    LabeledContent("高") {
                        TextField("842", value: $settings.customHeight, format: .number.precision(.fractionLength(0...1)))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 120)
                    }
                }

                LabeledContent("上边距") {
                    TextField("24", value: $settings.marginTop, format: .number.precision(.fractionLength(0...1)))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }
                LabeledContent("下边距") {
                    TextField("24", value: $settings.marginBottom, format: .number.precision(.fractionLength(0...1)))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }
                LabeledContent("左边距") {
                    TextField("24", value: $settings.marginLeft, format: .number.precision(.fractionLength(0...1)))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }
                LabeledContent("右边距") {
                    TextField("24", value: $settings.marginRight, format: .number.precision(.fractionLength(0...1)))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                }

                LabeledContent("NodeMarkdown缩放") {
                    Text("\(Int(settings.nodeMarkdownScalePercent))%")
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .trailing)
                }
                Slider(value: $settings.nodeMarkdownScalePercent, in: 10...100, step: 1)
            }
            .disabled(settings.wysiwygExportEnabled)
            .opacity(settings.wysiwygExportEnabled ? 0.45 : 1)
            AppSettingsStatusMessage(message: statusMessage)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    save()
                }
            }
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            load()
        }
    }

    private func load() {
        do {
            let current = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            let persisted = TeachingPDFSettingsStore.load()
            settings = current.pdfExportSettings == TeachingPDFExportSettings() ? persisted : current.pdfExportSettings
        } catch {
            statusMessage = "加载失败：\(error.localizedDescription)"
        }
    }

    private func save() {
        do {
            var current = try TeachingStudentSettingsStore.loadStudentSystemSettings()
            current.pdfExportSettings = settings.normalized()
            try TeachingStudentSettingsStore.saveStudentSystemSettings(current)
            try TeachingPDFSettingsStore.save(current.pdfExportSettings)
            statusMessage = "已保存。"
        } catch {
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }
}
