import SwiftUI

#if os(macOS)
import AppKit

// MARK: - 画图引擎协议 - v1 - 支持 Excalidraw 并预留 draw.io 切换接口
enum DrawingBoardEngine: String, Codable, CaseIterable, Identifiable {
    case excalidraw
    case drawio
    case native

    var id: Self { self }

    var displayName: String {
        switch self {
        case .excalidraw: "Excalidraw（物理画图）"
        case .drawio: "draw.io（预留）"
        case .native: "内置手绘板"
        }
    }
}

// MARK: - 画图设置存储 - v2 - 持久化画图引擎与画笔橡皮文字吸附虚线等默认状态
struct DrawingBoardSettings: Codable, Equatable {
    var engineRawValue: String = DrawingBoardEngine.excalidraw.rawValue
    var strokeColor: DrawingBoardColorRecord = DrawingBoardColorRecord(color: .black)
    var lineWidth: Double = 3
    var eraserModeRawValue: String = EraserMode.stroke.rawValue
    var eraserSize: Double = 24
    var textFontSize: Double = 18
    var textFontName: String = "Helvetica Neue"
    var isSnapEnabled: Bool = true
    var dashedShapeMode: Bool = false

    var engine: DrawingBoardEngine {
        get { DrawingBoardEngine(rawValue: engineRawValue) ?? .excalidraw }
        set { engineRawValue = newValue.rawValue }
    }

    var eraserMode: EraserMode {
        EraserMode(rawValue: eraserModeRawValue) ?? .stroke
    }

    enum CodingKeys: String, CodingKey {
        case engineRawValue, strokeColor, lineWidth, eraserModeRawValue, eraserSize, textFontSize, textFontName, isSnapEnabled, dashedShapeMode
    }

    init(
        engineRawValue: String = DrawingBoardEngine.excalidraw.rawValue,
        strokeColor: DrawingBoardColorRecord = DrawingBoardColorRecord(color: .black),
        lineWidth: Double = 3,
        eraserModeRawValue: String = EraserMode.stroke.rawValue,
        eraserSize: Double = 24,
        textFontSize: Double = 18,
        textFontName: String = "Helvetica Neue",
        isSnapEnabled: Bool = true,
        dashedShapeMode: Bool = false
    ) {
        self.engineRawValue = engineRawValue
        self.strokeColor = strokeColor
        self.lineWidth = lineWidth
        self.eraserModeRawValue = eraserModeRawValue
        self.eraserSize = eraserSize
        self.textFontSize = textFontSize
        self.textFontName = textFontName
        self.isSnapEnabled = isSnapEnabled
        self.dashedShapeMode = dashedShapeMode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engineRawValue = try c.decodeIfPresent(String.self, forKey: .engineRawValue) ?? DrawingBoardEngine.excalidraw.rawValue
        strokeColor = try c.decodeIfPresent(DrawingBoardColorRecord.self, forKey: .strokeColor) ?? DrawingBoardColorRecord(color: .black)
        lineWidth = try c.decodeIfPresent(Double.self, forKey: .lineWidth) ?? 3
        eraserModeRawValue = try c.decodeIfPresent(String.self, forKey: .eraserModeRawValue) ?? EraserMode.stroke.rawValue
        eraserSize = try c.decodeIfPresent(Double.self, forKey: .eraserSize) ?? 24
        textFontSize = try c.decodeIfPresent(Double.self, forKey: .textFontSize) ?? 18
        textFontName = try c.decodeIfPresent(String.self, forKey: .textFontName) ?? "Helvetica Neue"
        isSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .isSnapEnabled) ?? true
        dashedShapeMode = try c.decodeIfPresent(Bool.self, forKey: .dashedShapeMode) ?? false
    }
}

struct DrawingBoardColorRecord: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(color: Color) {
        let nsColor = NSColor(color).usingColorSpace(.sRGB) ?? .black
        red = Double(nsColor.redComponent)
        green = Double(nsColor.greenComponent)
        blue = Double(nsColor.blueComponent)
        alpha = Double(nsColor.alphaComponent)
    }

    var color: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }
}

enum DrawingBoardSettingsStore {
    private static let fileName = "setting-画图.json"
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private static let decoder = JSONDecoder()

    static func load(fileManager: FileManager = .default) -> DrawingBoardSettings {
        guard let url = try? settingsURL(fileManager: fileManager),
              let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(DrawingBoardSettings.self, from: data) else {
            return DrawingBoardSettings()
        }
        return normalized(decoded)
    }

    static func save(_ settings: DrawingBoardSettings, fileManager: FileManager = .default) {
        guard let url = try? settingsURL(fileManager: fileManager),
              let data = try? encoder.encode(normalized(settings)) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private static func settingsURL(fileManager: FileManager = .default) throws -> URL {
        let workspaceURL = try ArchiveStorage.ensureWorkspace(fileManager: fileManager)
        let settingsURL = workspaceURL.appendingPathComponent(ArchiveStorage.settingsFolderName, isDirectory: true)
        try fileManager.createDirectory(at: settingsURL, withIntermediateDirectories: true)
        return settingsURL.appendingPathComponent(fileName, isDirectory: false)
    }

    private static func normalized(_ settings: DrawingBoardSettings) -> DrawingBoardSettings {
        var result = settings
        result.lineWidth = min(16, max(1, result.lineWidth))
        result.eraserSize = min(80, max(4, result.eraserSize))
        result.textFontSize = min(52, max(12, result.textFontSize))
        if !EraserMode.allCases.contains(where: { $0.rawValue == result.eraserModeRawValue }) {
            result.eraserModeRawValue = EraserMode.stroke.rawValue
        }
        if result.textFontName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.textFontName = "Helvetica Neue"
        }
        return result
    }
}
#endif
