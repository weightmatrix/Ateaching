import SwiftUI

// MARK: - 统一高亮色 - v1 - 使用原生淡蓝色作为全局亮灯色
let appHighlightBlue = Color(red: 0.45, green: 0.78, blue: 1.0)

// MARK: - 应用按钮等级 - v1 - 统一主次危险三类按钮视觉语义
enum AppButtonTier {
    case regular
    case prominent
    case danger
}

// MARK: - 应用玻璃按钮样式 - v1 - 统一原生玻璃圆角极速按钮风格
struct AppGlassButtonStyle: ButtonStyle {
    let tier: AppButtonTier

    private var designStyle: AppBackgroundSettings.DesignStyle {
        AppBackgroundSettingsStore.load().designStyle
    }

    func makeBody(configuration: Configuration) -> some View {
        chrome(configuration.label, isPressed: configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    fileprivate func chrome<Label: View>(_ label: Label, isPressed: Bool = false) -> some View {
        let designStyle = self.designStyle
        let shape = RoundedRectangle(cornerRadius: designStyle.cornerRadius, style: .continuous)
        return label
            .font(.system(size: 13, weight: designStyle == .minimal ? .medium : .semibold))
            .fontDesign(designStyle.isOrnamental ? .serif : .default)
            .padding(.horizontal, designStyle.isOrnamental ? 24 : (designStyle == .minimal ? 10 : 12))
            .padding(.vertical, designStyle == .minimal ? 7 : 8)
            .frame(minHeight: 36)
            .foregroundStyle(foregroundColor)
            .background(buttonFill(for: designStyle, isPressed: isPressed), in: shape)
            .contentShape(shape)
    }

    private var foregroundColor: Color {
        switch tier {
        case .regular:
            return .primary
        case .prominent:
            return .primary
        case .danger:
            return .red
        }
    }

    private func buttonFill(for designStyle: AppBackgroundSettings.DesignStyle, isPressed: Bool) -> Color {
        let color = designStyle == .apple
            ? (tier == .prominent ? appHighlightBlue : .primary)
            : designStyle.accent
        return color.opacity(isPressed ? 0.25 : (tier == .prominent ? 0.20 : 0.08))
    }
}

// MARK: - 按钮样式快捷扩展 - v1 - 统一调用入口减少重复样式代码
extension View {
    @ViewBuilder
    func floatingLightGlass<S: InsettableShape>(
        in shape: S,
        enabled: Bool = true,
        interactive: Bool = false
    ) -> some View {
        if !enabled {
            self
        } else if interactive {
            background(.primary.opacity(0.06), in: shape)
        } else if #available(macOS 26.0, iOS 26.0, *) {
            glassEffect(.clear, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    func appGlassButtonStyle(_ tier: AppButtonTier = .regular) -> some View {
        buttonStyle(AppGlassButtonStyle(tier: tier))
    }

    @ViewBuilder
    func appGlassControlChrome(_ tier: AppButtonTier = .regular) -> some View {
        #if os(macOS)
        AppGlassButtonStyle(tier: tier).chrome(self.menuStyle(.borderlessButton))
        #else
        AppGlassButtonStyle(tier: tier).chrome(self.buttonStyle(.plain))
        #endif
    }
}
