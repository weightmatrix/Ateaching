import SwiftUI
import CoreText
import ImageIO
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - 全局背景视觉样式 - v1 - 主界面、清单、单列表格和导出图共用背景板

enum AppBackgroundVisualStyle {
    static var pageBackground: some View {
        AppBackgroundView(style: AppBackgroundSettingsStore.load().backgroundStyle)
            .ignoresSafeArea()
    }

    static var roundedPageBackground: some View {
        AppBackgroundView(style: AppBackgroundSettingsStore.load().backgroundStyle)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    static func pageBackground(for style: AppBackgroundSettings.BackgroundStyle) -> some View {
        AppBackgroundView(style: style, followsDesign: false)
    }
}

enum SingleListVisualStyle {
    static var pageBackground: some View {
        AppBackgroundVisualStyle.pageBackground
    }

    static var roundedPageBackground: some View {
        AppBackgroundVisualStyle.roundedPageBackground
    }

    static var rowBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.58))
            .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 4)
    }

    static var editorBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.white.opacity(0.36))
    }
}

private struct AppBackgroundView: View {
    @Environment(\.colorScheme) private var colorScheme
    let style: AppBackgroundSettings.BackgroundStyle
    var followsDesign = true

    var body: some View {
        let design: AppBackgroundSettings.DesignStyle = followsDesign ? AppBackgroundSettingsStore.load().designStyle : .apple
        if design == .spring {
            LinearGradient(colors: [Color(red: 0.969, green: 0.973, blue: 0.949), Color(red: 0.929, green: 0.949, blue: 0.890)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay { VictorianWallpaper().foregroundStyle(design.border) }
        } else if design == .victorian {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [Color(red: 0.18, green: 0.12, blue: 0.10), Color(red: 0.10, green: 0.15, blue: 0.13)]
                    : [Color(red: 0.96, green: 0.91, blue: 0.79), Color(red: 0.86, green: 0.77, blue: 0.59)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .overlay { VictorianWallpaper() }
        } else if design == .floatingLight {
            let isDark = colorScheme == .dark
            Color(red: isDark ? 0.13 : 0.84, green: isDark ? 0.16 : 0.87, blue: isDark ? 0.28 : 0.97)
                .overlay {
                    RadialGradient(
                        colors: [isDark ? Color(red: 0.36, green: 0.24, blue: 0.40) : Color(red: 0.99, green: 0.88, blue: 0.88), .clear],
                        center: .topLeading, startRadius: 20, endRadius: 610
                    )
                }
                .overlay {
                    RadialGradient(
                        colors: [isDark ? Color(red: 0.13, green: 0.32, blue: 0.37) : Color(red: 0.77, green: 0.90, blue: 0.94), .clear],
                        center: .bottomTrailing, startRadius: 20, endRadius: 730
                    )
                }
        } else if design == .softGold {
            colorScheme == .dark
                ? Color(red: 0.10, green: 0.095, blue: 0.085)
                : Color(red: 0.985, green: 0.977, blue: 0.960)
        } else if design == .minimal {
            plainBackground
        } else if design == .vibrant {
            LinearGradient(colors: [Color.purple.opacity(colorScheme == .dark ? 0.32 : 0.18), Color.pink.opacity(0.16), Color.blue.opacity(0.20)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(plainBackground)
        } else if style == .plain {
            plainBackground
        } else {
            LinearGradient(
                colors: colors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .opacity(colorScheme == .dark ? 0.86 : 0.62)
        }
    }

    private var colors: [Color] {
        switch colorScheme {
        case .dark:
            return [
                Color(red: 0.02, green: 0.20, blue: 0.14),
                Color(red: 0.00, green: 0.19, blue: 0.33)
            ]
        default:
            return [
                Color(red: 0.66, green: 0.88, blue: 0.55),
                Color(red: 0.99, green: 0.86, blue: 0.46)
            ]
        }
    }

    private var plainBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #elseif os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(.background)
        #endif
    }
}


// MARK: - 表格图片共享导出画布

@MainActor
enum TeachingTableImageExport {
    static func png<Content: View>(_ content: Content, width: CGFloat) -> Data? {
        let renderer = ImageRenderer(content: canvas(content, width: width))
        renderer.scale = 2
        renderer.isOpaque = false

        #if os(macOS)
        var image: CGImage?
        if let appearance = NSAppearance(named: .aqua) {
            appearance.performAsCurrentDrawingAppearance { image = renderer.cgImage }
        } else {
            image = renderer.cgImage
        }
        #else
        var image: CGImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { image = renderer.cgImage }
        #endif

        guard let image,
              let data = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func canvas<Content: View>(_ content: Content, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            content.frame(maxWidth: .infinity, alignment: .leading)
            signature.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(28)
        .frame(width: width)
        .background {
            AppBackgroundVisualStyle.pageBackground.background(Color.white)
        }
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .environment(\.colorScheme, .light)
    }

    private static var signature: some View {
        let ink = Color(red: 0.31, green: 0.26, blue: 0.23)
        return HStack(spacing: 10) {
            signatureFlourish
            Text("李知本·授课")
                .font(signatureFont)
                .foregroundStyle(ink)
                .fixedSize()
            signatureFlourish
        }
        .padding(.vertical, 3)
    }

    private static var signatureFlourish: some View {
        VictorianFlourish()
            .stroke(
                Color(red: 0.50, green: 0.41, blue: 0.33),
                style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
            )
            .frame(width: 35, height: 19)
            .accessibilityHidden(true)
    }

    private static var signatureFont: Font {
        let choices = ["STKaitiSC-Bold", "STKaitiSC-Regular", "STKaiti", "KaiTi"]
        for name in choices {
            let font = CTFontCreateWithName(name as CFString, 25, nil)
            if CTFontCopyPostScriptName(font) as String == name {
                return .custom(name, size: 25)
            }
        }
        return .system(size: 23, weight: .semibold, design: .serif)
    }
}
