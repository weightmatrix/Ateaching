import SwiftUI
import UniformTypeIdentifiers
import CoreText
import Combine
#if canImport(SwiftMath)
import SwiftMath
#endif
#if os(macOS) || os(iOS)
import WebKit
#endif

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

#if os(macOS)
private let markdownTextKit2AttachmentSourceTokenKey = NSAttributedString.Key("MarkdownTextKit2AttachmentSourceToken")
#endif

// MARK: - 渲染模式枚举 - v6 - 定义即时渲染源码模式与Web渲染三种模式
enum MarkdownRenderMode: String, CaseIterable, Identifiable {
    case dual = "双区域"
    case textKit2Plain = "TextKit2编辑"
    case instant = "Markdown旧管道"
    case source = "源码模式"
    case web = "Web渲染"
    case immersive = "沉浸编辑"

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .source: return "源码编辑"
        case .dual: return "双区域编辑"
        case .textKit2Plain: return "层级源码编辑"
        default: return rawValue
        }
    }

    static var visibleCases: [MarkdownRenderMode] {
        [.immersive, .source, .web, .dual, .textKit2Plain]
    }

    static var courseVisibleCases: [MarkdownRenderMode] {
        [.immersive, .web]
    }
}

// MARK: - 保存状态枚举 - v1 - 定义编辑器保存图标的状态机
enum MarkdownSaveState {
    case clean
    case dirty
    case saving
    case failed
}

// MARK: - 导出格式枚举 - v1 - 定义Markdown编辑器可导出的文件格式
enum MarkdownExportFormat: String, CaseIterable {
    case pdf = "PDF"
    case html = "HTML"
    case markdown = "MD"
    case word = "Word"

    var fileExtension: String {
        switch self {
        case .pdf: return "pdf"
        case .html: return "html"
        case .markdown: return "md"
        case .word: return "doc"
        }
    }

    var contentType: UTType {
        switch self {
        case .pdf: return .pdf
        case .html: return .html
        case .markdown: return .plainText
        case .word: return UTType(filenameExtension: "doc") ?? .data
        }
    }

    var exportDescriptor: TeachingDocumentExportDescriptor {
        TeachingDocumentExportDescriptor(
            displayName: rawValue,
            fileExtension: fileExtension,
            contentType: contentType
        )
    }
}

// MARK: - 系统等宽字体常量 - v1 - 提供统一的Apple System Monospaced字体标识
nonisolated let appleSystemMonospacedFontName = "Apple System Monospaced"

// MARK: - Markdown编辑器性能探针 - v1 - 为TextKit2迁移前建立输入渲染边界画像
private enum MarkdownEditorPerformanceProbe {
    static var isEnabled: Bool {
        false
    }

    static func start() -> CFAbsoluteTime {
        isEnabled ? CFAbsoluteTimeGetCurrent() : 0
    }

    static func end(_ scope: String, start: CFAbsoluteTime, details: @autoclosure () -> String = "") {
        guard isEnabled else { return }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        guard elapsedMs >= 0.5 else { return }
        let resolvedDetails = details()
        let suffix = resolvedDetails.isEmpty ? "" : " | \(resolvedDetails)"
        TeachingDebugLogStore.append(
            String(format: "%@ %.2fms%@", scope, elapsedMs, suffix),
            category: "MarkdownEditor.Profile"
        )
    }

    static func metric(
        _ scope: String,
        start: CFAbsoluteTime,
        budgetMs: Double,
        textLength: Int,
        details: @autoclosure () -> String = ""
    ) {
        guard isEnabled else { return }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        guard elapsedMs >= 0.5 || elapsedMs > budgetMs else { return }
        let status = elapsedMs > budgetMs ? "slow" : "ok"
        let resolvedDetails = details()
        let suffix = resolvedDetails.isEmpty ? "" : " | \(resolvedDetails)"
        TeachingDebugLogStore.append(
            String(
                format: "METRIC %@ %.2fms status=%@ budget=%.1fms tier=%@ utf16=%d%@",
                scope,
                elapsedMs,
                status,
                budgetMs,
                documentTier(textLength),
                textLength,
                suffix
            ),
            category: "MarkdownEditor.Metric"
        )
    }

    static func textDetails(_ text: String) -> String {
        "utf16=\((text as NSString).length)"
    }

    static func rangeDetails(_ range: NSRange, textLength: Int) -> String {
        "range={\(range.location),\(range.length)},utf16=\(textLength)"
    }

    private static func documentTier(_ textLength: Int) -> String {
        if textLength >= 500_000 { return "500k+" }
        if textLength >= 200_000 { return "200k+" }
        if textLength >= 50_000 { return "50k+" }
        return "small"
    }
}

#if os(macOS)
/// Compatibility shell retained until the old call sites are removed.
/// Collection and output are disabled; Diagnostic 47 is the only active recorder.
@MainActor
private enum MarkdownTextKit2Diagnostic38 {
    struct Session {
        let id: Int
        let startedAt: UInt64
        var lastInputAt: UInt64
        var documentLength: Int
        var lineCount: Int
        var lastLocation: Int
        var inputCount = 0
        var directInputCount = 0
        var compositionInputCount = 0
        var stageTotalMS: [String: Double] = [:]
        var stageMaxMS: [String: Double] = [:]
        var stageCount: [String: Int] = [:]
        var counters: [String: Int] = [:]
        var slowSamples: [String] = []

        mutating func addDuration(_ stage: String, milliseconds: Double) {
            stageTotalMS[stage, default: 0] += milliseconds
            stageMaxMS[stage] = max(stageMaxMS[stage, default: 0], milliseconds)
            stageCount[stage, default: 0] += 1
        }

        mutating func addCount(_ name: String, amount: Int = 1) {
            counters[name, default: 0] += amount
        }

        mutating func addSlowSample(_ value: String) {
            guard slowSamples.count < 12 else { return }
            slowSamples.append(value)
        }
    }

    private static var nextSessionID = 0
    private static var preparedLog = false
    private static var logURL: URL?

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func milliseconds(since start: UInt64) -> Double {
        Double(now() &- start) / 1_000_000
    }

    static func makeSession(documentLength: Int, lineCount: Int, location: Int, isComposition: Bool) -> Session {
        nextSessionID += 1
        let timestamp = now()
        var session = Session(
            id: nextSessionID,
            startedAt: timestamp,
            lastInputAt: timestamp,
            documentLength: documentLength,
            lineCount: lineCount,
            lastLocation: location
        )
        recordInput(in: &session, documentLength: documentLength, lineCount: lineCount, location: location, isComposition: isComposition)
        return session
    }

    static func recordInput(
        in session: inout Session,
        documentLength: Int,
        lineCount: Int,
        location: Int,
        isComposition: Bool
    ) {
        session.lastInputAt = now()
        session.documentLength = documentLength
        session.lineCount = lineCount
        session.lastLocation = location
        session.inputCount += 1
        if isComposition {
            session.compositionInputCount += 1
        } else {
            session.directInputCount += 1
        }
    }

    static func output(_ session: Session) {}

    static func diagnosticFilePath() -> String { "" }

    private static func append(_ message: String) {}

    private static func prepareLogIfNeeded() {}

    private static func format(_ value: Double) -> String { String(format: "%.3f", value) }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}
#endif

// MARK: - Markdown删除诊断前缀 - v1 - 只用于性能记录，不改变编辑行为
private func markdownProtectedPrefixLengthForDeletion(in line: String) -> Int {
    let nsLine = line as NSString
    let length = nsLine.length
    guard length > 0 else { return 0 }

    var index = 0
    while index < length {
        let character = nsLine.substring(with: NSRange(location: index, length: 1))
        if character != " " && character != "\t" { break }
        index += 1
    }

    let content = nsLine.substring(from: index)
    if content.hasPrefix("#") {
        var hashCount = 0
        let contentNSString = content as NSString
        while hashCount < contentNSString.length,
              hashCount < 6,
              contentNSString.substring(with: NSRange(location: hashCount, length: 1)) == "#" {
            hashCount += 1
        }
        if hashCount > 0,
           hashCount < contentNSString.length,
           contentNSString.substring(with: NSRange(location: hashCount, length: 1)) == " " {
            return index + hashCount + 1
        }
    }

    for marker in ["- ", "* ", "+ "] where content.hasPrefix(marker) {
        return index + (marker as NSString).length
    }

    if let range = content.range(
        of: #"^.*?\d+\.\s+"#,
        options: .regularExpression
    ) {
        return index + (String(content[..<range.upperBound]) as NSString).length
    }

    return 0
}

// MARK: - TOC标题模型 - v1 - 存储目录标题层级与定位偏移
struct MarkdownHeading: Identifiable, Hashable {
    let level: Int
    let title: String
    let utf16Offset: Int
    var isTopLevel = false

    var id: String { "\(level)-\(utf16Offset)-\(title)" }
}

// MARK: - 文档样式角色 - v1 - 定义标题正文注释的样式分类
enum MarkdownStyleRole: String, CaseIterable, Identifiable {
    case h1 = "H1"
    case h2 = "H2"
    case h3 = "H3"
    case h4 = "H4"
    case h5 = "H5"
    case h6 = "H6"
    case plainBody = "普通正文"
    case body = "正文 1"
    case body2 = "正文 2"
    case body3 = "正文 3"
    case body4 = "正文 4"
    case body5 = "正文 5"
    case comment = "引用"

    static let headings: [Self] = [.h1, .h2, .h3, .h4, .h5, .h6]
    static let bodyLevels: [Self] = [.body, .body2, .body3, .body4, .body5]
    static let layoutRoles = headings + bodyLevels + [.comment, .plainBody]
    static let displayRoles = headings + [.plainBody] + bodyLevels + [.comment]
    static let structuredDisplayRoles = headings + bodyLevels + [.comment]

    var id: String { rawValue }
    var settingsLabel: String { self == .comment ? "引用（> ）" : rawValue }
}

// MARK: - 语义颜色枚举 - v1 - 定义可持久化的自适应黑白颜色语义
enum MarkdownSemanticColor: String, Codable, Hashable {
    case adaptiveBlackWhite

    var color: Color {
        switch self {
        case .adaptiveBlackWhite:
            return .primary
        }
    }
}

// MARK: - 角色样式模型 - v2 - 存储角色字体大小与可持久化语义颜色配置
struct MarkdownRoleStyle: Hashable {
    var fontName: String
    var fontSize: Double
    var color: Color
    var semanticColor: MarkdownSemanticColor?
    var backgroundBand: Bool? = nil
    var bold: Bool? = nil
    var underline: Bool? = nil
    var highlight: Bool? = nil

    var renderedColor: Color {
        semanticColor?.color ?? color
    }
}

// MARK: - 文档样式配置 - v5 - 聚合H1-H6正文注释并应用43号源码模式统一规则基线
struct MarkdownLevelLayout: Codable, Hashable {
    var before: Double = 0
    var after: Double = 0
    var lineHeight: Double = 1.62
    var indentStep: Double = 0
    var alignment: MarkdownLectureLayout.ImageAppearance.Alignment?
}

struct MarkdownTableParagraphSpacing: Codable, Hashable {
    var before: Double = 0
    var after: Double = 0
    var lineHeight: Double = 1.62
    var indent: Double?

    init() {}

    init(layout: MarkdownLevelLayout) {
        before = layout.before
        after = layout.after
        lineHeight = layout.lineHeight
        indent = layout.indentStep
    }

    var layout: MarkdownLevelLayout {
        MarkdownLevelLayout(before: before, after: after, lineHeight: lineHeight, indentStep: indent ?? 0)
    }

    static var defaults: [Self] {
        Array(repeating: Self(), count: MarkdownStyleRole.layoutRoles.count)
    }
}

enum MarkdownNumberingFormat: String, Codable, CaseIterable, Identifiable {
    case none, arabic, chinese, financial, greek, roman, heavenlyStems

    var id: Self { self }

    var label: String {
        switch self {
        case .none: "无编号"
        case .arabic: "1, 2, 3"
        case .chinese: "一、二、三"
        case .financial: "壹、贰、叁"
        case .greek: "α, β, γ"
        case .roman: "I, II, III"
        case .heavenlyStems: "甲、乙、丙、丁"
        }
    }
}

struct MarkdownLevelNumbering: Codable, Hashable {
    var prefix = ""
    var format: MarkdownNumberingFormat = .none
    var suffix = ""

    var rendererValues: [String] { [prefix, format.rawValue, suffix] }

    func formattedLabel(ordinal: Int) -> String {
        guard !prefix.isEmpty || format != .none || !suffix.isEmpty else { return "" }
        let number: String
        switch format {
        case .none: number = ""
        case .arabic: number = "\(ordinal)"
        case .chinese: number = Self.chineseOrdinal(ordinal, financial: false)
        case .financial: number = Self.chineseOrdinal(ordinal, financial: true)
        case .greek:
            let table = ["α","β","γ","δ","ε","ζ","η","θ","ι","κ","λ","μ","ν","ξ","ο","π","ρ","σ","τ","υ","φ","χ","ψ","ω"]
            number = ordinal >= 1 && ordinal <= table.count ? table[ordinal - 1] : "\(ordinal)"
        case .roman: number = Self.romanOrdinal(ordinal)
        case .heavenlyStems:
            let table = ["甲","乙","丙","丁","戊","己","庚","辛","壬","癸"]
            number = ordinal >= 1 && ordinal <= table.count ? table[ordinal - 1] : "\(ordinal)"
        }
        return prefix + number + suffix
    }

    private static func chineseOrdinal(_ value: Int, financial: Bool) -> String {
        guard value > 0 else { return "\(value)" }
        let digits = financial ? ["零","壹","贰","叁","肆","伍","陆","柒","捌","玖"] : ["零","一","二","三","四","五","六","七","八","九"]
        let ten = financial ? "拾" : "十"
        let hundred = financial ? "佰" : "百"
        if value < 10 { return digits[value] }
        if value < 20 { return (financial ? digits[1] : "") + ten + (value % 10 == 0 ? "" : digits[value % 10]) }
        if value < 100 { return digits[value / 10] + ten + (value % 10 == 0 ? "" : digits[value % 10]) }
        if value < 1000 {
            let h = digits[value / 100] + hundred
            let rem = value % 100
            if rem == 0 { return h }
            if rem < 10 { return h + digits[0] + digits[rem] }
            return h + digits[rem / 10] + ten + (rem % 10 == 0 ? "" : digits[rem % 10])
        }
        return "\(value)"
    }

    private static func romanOrdinal(_ value: Int) -> String {
        guard value > 0 && value < 4000 else { return "\(value)" }
        let pairs = [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),
                     (50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")]
        var n = value, result = ""
        for (v, s) in pairs { while n >= v { result += s; n -= v } }
        return result
    }

    static var defaults: [Self] { migrating(NodeMarkdownLevelIconConfig()) }

    static func migrating(_ legacy: NodeMarkdownLevelIconConfig) -> [Self] {
        (1...12).map { level in
            let marker = NodeMarkdownRenderContract.markerDisplayText(from: legacy.symbol(for: level))
            guard let token = marker.range(of: #"第一|(?<![0-9])1(?![0-9])"#, options: .regularExpression) else {
                return Self(prefix: marker)
            }
            let isChinese = marker[token] == "第一"
            let prefix = String(marker[..<token.lowerBound]) + (isChinese ? "第" : "")
            return Self(prefix: prefix, format: isChinese ? .chinese : .arabic, suffix: String(marker[token.upperBound...]))
        }
    }
}

struct MarkdownLectureLayout: Codable, Hashable {
    enum QuestionStyle: String, Codable, CaseIterable, Identifiable {
        case off, rail, tint
        var id: Self { self }
        var label: String {
            switch self {
            case .off: "关闭"
            case .rail: "左侧细线"
            case .tint: "浅色题块"
            }
        }
    }

    enum NumberColorMode: String, Codable, CaseIterable, Identifiable {
        case document, followRow, fixed
        var id: Self { self }
        var label: String {
            switch self {
            case .document: "文档默认"
            case .followRow: "跟随行"
            case .fixed: "固定颜色"
            }
        }
    }

    enum RulePosition: String, Codable, CaseIterable, Identifiable {
        case above, below
        var id: Self { self }
        var label: String { self == .above ? "行上方" : "行下方" }
    }

    enum RegionStart: String, Codable, CaseIterable, Identifiable {
        case current, next
        var id: Self { self }
        var label: String { self == .current ? "从该层级开始" : "从下一层级开始" }
    }

    enum BadgeStyle: String, Codable, CaseIterable, Identifiable {
        case off, pill, solid, leftBar, banner, underline
        var id: Self { self }
        var label: String {
            switch self {
            case .off: "关闭"
            case .pill: "胶囊标签"
            case .solid: "实色色块"
            case .leftBar: "左竖条底纹"
            case .banner: "通栏横幅"
            case .underline: "粗下划线"
            }
        }
    }

    struct Level: Codable, Hashable {
        var rule = false
        var ruleLength: Double = 84
        var rulePosition: RulePosition?
        var ruleDistance: Double?
        var ruleOuterDistance: Double?
        var tintColor: MarkdownColorRecord?
        var tintBorderEnabled: Bool?
        var tintBorderColor: MarkdownColorRecord?
        var tintBorderWidth: Double?
        var tintRadius: Double?
        var tintPadding: Double?
        var regionStart: RegionStart?
        var regionEndLevel: Int?
        var region = QuestionStyle.off
        var inset: Double = 12
        var spacing: Double = 10
        var accent: MarkdownColorRecord?
        var numberMode: NumberColorMode?
        var numberColor: MarkdownColorRecord?
        var badgeStyle: BadgeStyle?
        var badgeFill: MarkdownColorRecord?
        var badgeBorder: MarkdownColorRecord?
    }

    var levels: [Int: Level]?

    func level(_ number: Int) -> Level {
        if let levels { return levels[number] ?? Level() }
        var value = Level()
        if number == 2 {
            value.rule = sectionRule
            value.ruleLength = ruleLength
            value.accent = accent
        }
        if number == 3 {
            value.region = questionStyle
            value.inset = questionInset
            value.spacing = questionSpacing
            value.accent = accent
        }
        if styledNumbers && number <= 6, let numberColor {
            value.numberMode = .fixed
            value.numberColor = numberColor
        }
        return value
    }

    mutating func setLevel(_ value: Level, for number: Int) {
        if levels == nil {
            levels = Dictionary(uniqueKeysWithValues: (1...12).map { ($0, level($0)) })
        }
        levels?[number] = value
    }

    enum Presentation: String, Codable, CaseIterable, Identifiable {
        case linear, structure, mosaic
        var id: Self { self }
        var label: String {
            switch self {
            case .linear: "逐行排版"
            case .structure: "结构讲义"
            case .mosaic: "错落卡片"
            }
        }
    }

    var presentation: Presentation?

    struct Mosaic: Codable, Hashable {
        enum Role: String, Codable, CaseIterable, Identifiable {
            case sticky, stickyDown, single, bare, multi, nested, follow
            var id: Self { self }
            var label: String {
                switch self {
                case .sticky: "向上磁吸"
                case .stickyDown: "向下磁吸"
                case .single: "独框"
                case .bare: "无框"
                case .multi: "多框"
                case .nested: "嵌套多框"
                case .follow: "跟随上一框体"
                }
            }
        }

        enum ShadowDirection: String, Codable, CaseIterable, Identifiable {
            case down, up, left, right
            var id: Self { self }
            var label: String {
                switch self {
                case .down: "下"
                case .up: "上"
                case .left: "左"
                case .right: "右"
                }
            }
            var offsets: (x: Double, y: Double) {
                switch self {
                case .down: (0, 1)
                case .up: (0, -1)
                case .left: (-1, 0)
                case .right: (1, 0)
                }
            }
        }

        enum LayoutStyle: String, Codable, CaseIterable, Identifiable {
            case standard, editorialIndex, bentoGrid, marginNotes, glossary, kanban, treeOutline, cornell, swissGrid
            var id: Self { self }
            var label: String {
                switch self {
                case .standard: "常规错落"
                case .editorialIndex: "左栏索引"
                case .bentoGrid: "双列卡片"
                case .marginNotes: "右侧批注"
                case .glossary: "词条对照"
                case .kanban: "横向泳道"
                case .treeOutline: "树状脉络"
                case .cornell: "康奈尔三分"
                case .swissGrid: "瑞士网格"
                }
            }
        }

        var layoutStyle: LayoutStyle?
        var splitRatio: Double?
        var cardTopAccentEnabled: Bool?
        var cardTopAccentColor: MarkdownColorRecord?
        var connectorColor: MarkdownColorRecord?
        var roles: [Int: Role] = [:]
        var columns = 3
        var nestedColumns: Int?
        var gap: Double = 10
        var backgroundEnabled = true
        var background: MarkdownColorRecord?
        var borderEnabled = false
        var borderWidth: Double?
        var border: MarkdownColorRecord?
        var cornerRadius: Double = 16
        var padding: Double = 14
        var outerPadding: Double?
        var shadowSize: Double = 0
        var shadowDirection = ShadowDirection.down

        func role(_ level: Int) -> Role {
            roles[level] ?? (level == 2 ? .sticky : level == 3 ? .single :
                (5...11).contains(level) ? .multi : level == 12 ? .follow : .bare)
        }
    }

    var mosaic: Mosaic?

    var limitsWidth = false
    var width: Double = 880
    var sidePadding: Double = 20
    var sectionRule = false
    var ruleLength: Double = 84
    var questionStyle: QuestionStyle = .off
    var questionInset: Double = 12
    var questionSpacing: Double = 10
    var styledNumbers = false
    var numberScale: Double = 0.82
    var numberSpacing: Double = 0.62
    var accent: MarkdownColorRecord?
    var numberColor: MarkdownColorRecord?

    enum EditIndicator: String, Codable, CaseIterable, Identifiable {
        case dot, wash, off
        var id: Self { self }
        var label: String {
            switch self {
            case .dot: "边缘标点"
            case .wash: "淡色底纹"
            case .off: "关闭"
            }
        }
    }

    var editIndicator: EditIndicator?

    struct Highlight: Codable, Hashable {
        enum Shape: String, Codable, CaseIterable, Identifiable {
            case rounded, ink, marker, glow, brush
            var id: Self { self }
            var label: String {
                switch self {
                case .rounded: "圆角"
                case .ink: "墨迹"
                case .marker: "荧光笔"
                case .glow: "柔光"
                case .brush: "毛笔"
                }
            }
        }

        var shape = Shape.rounded
        var radius: Double = 8
        var brushHeight: Double?
        static let defaultBrushHeight: Double = 150
        static let brushHeightRange: ClosedRange<Double> = 50...240
        var resolvedBrushHeight: Double {
            min(Self.brushHeightRange.upperBound, max(Self.brushHeightRange.lowerBound, brushHeight ?? Self.defaultBrushHeight))
        }
        var color = MarkdownColorRecord(color: markdownHexColor(0xF0C847), semanticColor: nil)

        var cssColor: String {
            let rgb = [color.red, color.green, color.blue]
                .map { Int((min(1, max(0, $0)) * 255).rounded()) }
            return "rgba(\(rgb[0]), \(rgb[1]), \(rgb[2]), \(min(1, max(0, color.alpha))))"
        }
    }

    var highlight: Highlight?

    struct ImageAppearance: Codable, Hashable {
        enum Alignment: String, Codable, CaseIterable, Identifiable {
            case left, center
            var id: Self { self }
            var label: String { self == .left ? "置左" : "置中" }
        }

        var alignment = Alignment.left
        var radius: Double = 0
        var borderEnabled = false
        var borderWidth: Double = 1
        var borderColor: MarkdownColorRecord?
    }

    var imageAppearance: ImageAppearance?

    struct MathAppearance: Codable, Hashable {
        var enabled = false
        var inlineScale: Double = 1.0
        var displayScale: Double = 1.21
    }

    var mathAppearance: MathAppearance?

    struct KnowledgePointAppearance: Codable, Hashable {
        enum BadgeShape: String, Codable, CaseIterable, Identifiable {
            case pill, dot, bar, text
            var id: Self { self }
            var label: String {
                switch self {
                case .pill: "圆角胶囊"
                case .dot: "圆点数字"
                case .bar: "左侧细条"
                case .text: "纯文字前缀"
                }
            }
        }

        struct LevelStyle: Codable, Hashable {
            var label: String
            var foreground: MarkdownColorRecord
            var background: MarkdownColorRecord
            var border: MarkdownColorRecord
            var rowHighlight: Bool = false
        }

        static let defaultLevels: [LevelStyle] = [
            LevelStyle(
                label: "0级",
                foreground: MarkdownColorRecord(color: markdownHexColor(0x6B21A8), semanticColor: nil),
                background: MarkdownColorRecord(color: markdownHexColor(0xF3E8FF), semanticColor: nil),
                border: MarkdownColorRecord(color: markdownHexColor(0xD8B4FE), semanticColor: nil)
            ),
            LevelStyle(
                label: "1级",
                foreground: MarkdownColorRecord(color: markdownHexColor(0xB91C1C), semanticColor: nil),
                background: MarkdownColorRecord(color: markdownHexColor(0xFEE2E2), semanticColor: nil),
                border: MarkdownColorRecord(color: markdownHexColor(0xFCA5A5), semanticColor: nil)
            ),
            LevelStyle(
                label: "2级",
                foreground: MarkdownColorRecord(color: markdownHexColor(0x1D4ED8), semanticColor: nil),
                background: MarkdownColorRecord(color: markdownHexColor(0xDBEAFE), semanticColor: nil),
                border: MarkdownColorRecord(color: markdownHexColor(0x93C5FD), semanticColor: nil)
            ),
            LevelStyle(
                label: "3级",
                foreground: MarkdownColorRecord(color: markdownHexColor(0x0F766E), semanticColor: nil),
                background: MarkdownColorRecord(color: markdownHexColor(0xCCFBF1), semanticColor: nil),
                border: MarkdownColorRecord(color: markdownHexColor(0x5EEAD4), semanticColor: nil)
            ),
            LevelStyle(
                label: "4级",
                foreground: MarkdownColorRecord(color: markdownHexColor(0x92400E), semanticColor: nil),
                background: MarkdownColorRecord(color: markdownHexColor(0xFEF3C7), semanticColor: nil),
                border: MarkdownColorRecord(color: markdownHexColor(0xFCD34D), semanticColor: nil)
            )
        ]

        var showInEditor = true
        var showInExport = false
        var badgeShape = BadgeShape.pill
        var levels: [LevelStyle] = Self.defaultLevels

        func level(_ index: Int) -> LevelStyle {
            guard (0...4).contains(index) else { return Self.defaultLevels[0] }
            if levels.indices.contains(index) { return levels[index] }
            return Self.defaultLevels[index]
        }

        mutating func setLevel(_ style: LevelStyle, for index: Int) {
            guard (0...4).contains(index) else { return }
            while levels.count < 5 {
                levels.append(Self.defaultLevels[levels.count])
            }
            levels[index] = style
        }

        var resolvedLabels: [String] {
            (0...4).map { idx in
                let trimmed = level(idx).label.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? Self.defaultLevels[idx].label : trimmed
            }
        }

        var encodedLabels: String {
            (try? JSONEncoder().encode(resolvedLabels))?.base64EncodedString() ?? ""
        }
    }

    var knowledgePoints: KnowledgePointAppearance?
}

struct MarkdownDocumentStyle: Hashable {
    var lectureLayout = MarkdownLectureLayout()
    var courseColorScheme: NodeMarkdownPreferredScheme?
    var courseBackground: MarkdownColorRecord?
    var showsLessonHeadingBands = false
    var progressivelyIndentHeadings = false
    var progressiveIndentStep: Double = 24
    var immersiveShowsLineNumbers = true
    var immersiveLayouts = Array(repeating: MarkdownLevelLayout(), count: MarkdownStyleRole.layoutRoles.count)
    var listMarkerColor = markdownHexColor(0xD9474B)
    var showsLevelPrefixes = false
    var levelNumbering = MarkdownLevelNumbering.defaults

    var displayedLevelPrefixes: [[String]] {
        showsLevelPrefixes ? levelNumbering.map(\.rendererValues) : []
    }

    func headingPrefix(level: Int, ordinal: Int) -> String {
        guard showsLevelPrefixes, (1...3).contains(level), levelNumbering.indices.contains(level - 1) else {
            return ""
        }
        return levelNumbering[level - 1].formattedLabel(ordinal: ordinal)
    }

    func prefixedHeadingTitle(_ title: String, level: Int, ordinal: Int) -> String {
        let prefix = headingPrefix(level: level, ordinal: ordinal)
        guard !prefix.isEmpty else { return title }
        return prefix + " " + title
    }

    var encodedLevelPrefixes: String {
        (try? JSONEncoder().encode(displayedLevelPrefixes))?.base64EncodedString() ?? ""
    }
    var h1 = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 30, color: markdownHexColor(0x26619C), semanticColor: nil)
    var h2 = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 26, color: markdownHexColor(0x1C39BB), semanticColor: nil)
    var h3 = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 22, color: markdownHexColor(0x50C878), semanticColor: nil)
    var h4 = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 20, color: markdownHexColor(0x702963), semanticColor: nil)
    var h5 = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 18, color: markdownHexColor(0xC41E3A), semanticColor: nil)
    var h6 = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 16, color: .primary, semanticColor: .adaptiveBlackWhite)
    private static let defaultBody = MarkdownRoleStyle(
        fontName: appleSystemMonospacedFontName, fontSize: 15, color: .primary, semanticColor: .adaptiveBlackWhite
    )
    var plainBody = Self.defaultBody
    var body = Self.defaultBody
    var body2 = Self.defaultBody
    var body3 = Self.defaultBody
    var body4 = Self.defaultBody
    var body5 = Self.defaultBody
    var comment = MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: 14, color: .secondary, semanticColor: nil)

    mutating func update(_ style: MarkdownRoleStyle, for role: MarkdownStyleRole) {
        switch role {
        case .h1: h1 = style
        case .h2: h2 = style
        case .h3: h3 = style
        case .h4: h4 = style
        case .h5: h5 = style
        case .h6: h6 = style
        case .plainBody: plainBody = style
        case .body: body = style
        case .body2: body2 = style
        case .body3: body3 = style
        case .body4: body4 = style
        case .body5: body5 = style
        case .comment: comment = style
        }
    }

    func style(for role: MarkdownStyleRole) -> MarkdownRoleStyle {
        switch role {
        case .h1: h1
        case .h2: h2
        case .h3: h3
        case .h4: h4
        case .h5: h5
        case .h6: h6
        case .plainBody: plainBody
        case .body: body
        case .body2: body2
        case .body3: body3
        case .body4: body4
        case .body5: body5
        case .comment: comment
        }
    }

    func headingStyle(level: Int) -> MarkdownRoleStyle {
        switch level {
        case 1: h1
        case 2: h2
        case 3: h3
        case 4: h4
        case 5: h5
        default: h6
        }
    }
}

extension MarkdownDocumentStyle {
    func roleHasBand(_ role: MarkdownStyleRole) -> Bool {
        style(for: role).backgroundBand ?? (showsLessonHeadingBands && [.h1, .h2, .h3].contains(role))
    }

    func renderedRole(_ role: MarkdownStyleRole) -> MarkdownRoleStyle {
        var result = style(for: role)
        result.backgroundBand = roleHasBand(role)
        result.bold = result.bold ?? MarkdownStyleRole.headings.contains(role)
        return result
    }

    var webLayoutProperties: [String: String] {
        var properties: [String: String] = [:]
        if let courseBackground {
            let rgb = [courseBackground.red, courseBackground.green, courseBackground.blue]
                .map { Int((min(1, max(0, $0)) * 255).rounded()) }
            properties["--paper"] = "rgb(\(rgb[0]), \(rgb[1]), \(rgb[2]))"
        }
        let lecture = lectureLayout
        if let presentation = lecture.presentation, presentation != .linear {
            properties["--lecture-presentation"] = presentation.rawValue
        }
        if let indicator = lecture.editIndicator { properties["--lecture-edit-indicator"] = indicator.rawValue }
        if let highlight = lecture.highlight {
            properties["--md-highlight-color"] = highlight.cssColor
            properties["--md-highlight-radius"] = highlight.shape == .rounded
                ? "\(min(32, max(0, highlight.radius)))px" : "0px"
            if highlight.shape != .rounded {
                properties["--md-highlight-paint"] = "var(--md-highlight-\(highlight.shape.rawValue))"
            }
            if highlight.shape == .brush {
                let height = highlight.resolvedBrushHeight
                properties["--md-highlight-brush-fill"] = "\(min(100, height))%"
                properties["--md-highlight-brush-overhang"] = "\(max(0, height - 100) / 200)em"
            }
        }
        func color(_ value: MarkdownColorRecord?, fallback: String, includesOpacity: Bool = false) -> String {
            guard let value else { return fallback }
            let rgb = [value.red, value.green, value.blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
            if includesOpacity {
                return "rgba(\(rgb[0]), \(rgb[1]), \(rgb[2]), \(min(1, max(0, value.alpha))))"
            }
            return "rgb(\(rgb[0]), \(rgb[1]), \(rgb[2]))"
        }
        if let image = lecture.imageAppearance {
            properties["--md-image-align"] = image.alignment.rawValue
            if image.alignment == .center {
                properties["--md-image-centered-inset"] = "0px"
                properties["--md-image-center-offset"] = "-1"
            }
            properties["--md-image-radius"] = "\(min(48, max(0, image.radius)))px"
            if image.borderEnabled {
                properties["--md-image-border"] = "\(min(12, max(0.5, image.borderWidth)))px solid "
                    + color(image.borderColor, fallback: "var(--line)")
            }
        }
        if let math = lecture.mathAppearance, math.enabled {
            let inlineScale = min(1.8, max(0.6, math.inlineScale))
            let displayScale = min(1.8, max(0.6, math.displayScale))
            properties["--md-math-inline-size"] = String(format: "%.2fem", inlineScale)
            properties["--md-math-display-size"] = String(format: "%.2fem", displayScale)
        }
        if lecture.limitsWidth {
            properties["--lecture-width"] = "\(min(1400, max(420, lecture.width)))px"
            properties["--lecture-padding"] = "\(min(64, max(0, lecture.sidePadding)))px"
        }
        if lecture.presentation == .mosaic {
            let mosaic = lecture.mosaic ?? MarkdownLectureLayout.Mosaic()
            let shadow = min(40, max(0, mosaic.shadowSize))
            let direction = mosaic.shadowDirection.offsets
            properties["--mosaic-roles"] = (1...12).map { mosaic.role($0).rawValue }.joined(separator: " ")
            properties["--mosaic-columns"] = "\(min(4, max(1, mosaic.columns)))"
            properties["--mosaic-nested-columns"] = "\(min(4, max(2, mosaic.nestedColumns ?? 2)))"
            properties["--mosaic-gap"] = "\(min(48, max(0, mosaic.gap)))px"
            properties["--mosaic-bg"] = mosaic.backgroundEnabled
                ? color(mosaic.background, fallback: "color-mix(in srgb,var(--paper) 92%,var(--ink))") : "transparent"
            properties["--mosaic-border"] = mosaic.borderEnabled
                ? color(mosaic.border, fallback: "var(--line)") : "transparent"
            properties["--mosaic-border-width"] = mosaic.borderEnabled
                ? "\(min(12, max(0.5, mosaic.borderWidth ?? 1)))px" : "0px"
            properties["--mosaic-radius"] = "\(min(48, max(0, mosaic.cornerRadius)))px"
            properties["--mosaic-padding"] = "\(min(64, max(0, mosaic.padding)))px"
            properties["--mosaic-outer"] = "\(min(64, max(0, mosaic.outerPadding ?? 0)))px"
            properties["--mosaic-shadow"] = shadow > 0
                ? "\(direction.x * shadow / 3)px \(direction.y * shadow / 3)px \(shadow)px #0003" : "none"
            let layoutStyle = mosaic.layoutStyle ?? .standard
            properties["--mosaic-layout"] = layoutStyle.rawValue
            if let split = mosaic.splitRatio {
                properties["--mosaic-split"] = "\(min(360, max(96, split)))px"
            }
            if mosaic.cardTopAccentEnabled == true {
                properties["--mosaic-top-accent"] = color(mosaic.cardTopAccentColor, fallback: "#2563EB")
            }
            if let connector = mosaic.connectorColor {
                properties["--mosaic-connector"] = color(connector, fallback: "#94A3B8")
            }
        }
        let kp = lecture.knowledgePoints ?? MarkdownLectureLayout.KnowledgePointAppearance()
        properties["--kp-show-editor"] = kp.showInEditor ? "1" : "0"
        properties["--kp-show-export"] = kp.showInExport ? "1" : "0"
        properties["--kp-badge-shape"] = kp.badgeShape.rawValue
        properties["--kp-labels"] = kp.encodedLabels
        for index in 0...4 {
            let item = kp.level(index)
            let bg = color(item.background, fallback: "#EEF2FF")
            properties["--kp-l\(index)-fg"] = color(item.foreground, fallback: "#1D4ED8")
            properties["--kp-l\(index)-bg"] = bg
            properties["--kp-l\(index)-border"] = color(item.border, fallback: "#93C5FD")
            properties["--kp-l\(index)-row-bg"] = item.rowHighlight
                ? "color-mix(in srgb, \(bg) 42%, transparent)" : "transparent"
        }
        if lecture.styledNumbers {
            properties["--lecture-number-size"] = "\(min(1.2, max(0.55, lecture.numberScale)))em"
            properties["--lecture-number-spacing"] = "\(min(1.4, max(0.2, lecture.numberSpacing)))em"
        }
        for index in 1...12 {
            let level = lecture.level(index)
            if level.rule {
                properties["--lecture-rule-\(index)"] = "\(min(600, max(1, level.ruleLength)))px"
                let above = level.rulePosition == .above
                let inner = min(80, max(0, level.ruleDistance ?? 0))
                let outer = min(80, max(0, level.ruleOuterDistance ?? 0))
                let space = "\(inner + outer)px"
                properties["--lecture-rule-edge-\(index)"] = above ? "\(outer)px" : "calc(100% - \(outer)px)"
                properties["--lecture-rule-before-\(index)"] = above ? space : "0px"
                properties["--lecture-rule-after-\(index)"] = above ? "0px" : space
            }
            if level.region != .off {
                properties["--lecture-region-\(index)"] = level.region.rawValue
                if level.regionStart == .next {
                    properties["--lecture-region-start-\(index)"] = "next"
                }
                if let end = level.regionEndLevel {
                    properties["--lecture-region-end-\(index)"] = "\(min(12, max(index, end)))"
                }
                properties["--lecture-inset-\(index)"] = "\(min(64, max(0, level.inset)))px"
                properties["--lecture-spacing-\(index)"] = "\(min(80, max(0, level.spacing)))px"
            }
            if level.region == .tint {
                if let tintColor = level.tintColor {
                    properties["--lecture-tint-color-\(index)"] = color(tintColor, fallback: "transparent", includesOpacity: true)
                }
                properties["--lecture-tint-radius-\(index)"] = "\(min(48, max(0, level.tintRadius ?? 0)))px"
                properties["--lecture-tint-padding-\(index)"] = "\(min(48, max(0, level.tintPadding ?? 10)))px"
                if level.tintBorderEnabled == true {
                    properties["--lecture-tint-border-width-\(index)"] = "\(min(12, max(0.5, level.tintBorderWidth ?? 1)))px"
                    properties["--lecture-tint-border-color-\(index)"] = color(level.tintBorderColor, fallback: "#738AA2")
                }
            }
            if level.rule || level.region != .off {
                properties["--lecture-accent-\(index)"] = color(
                    level.accent, fallback: level.region == .off ? "currentColor" : "#738AA2"
                )
            }
            if let mode = level.numberMode, mode != .document {
                properties["--lecture-num-\(index)"] = mode == .followRow
                    ? "currentColor" : color(level.numberColor, fallback: "#566C82")
            }
            if let badge = level.badgeStyle, badge != .off {
                properties["--lecture-badge-\(index)"] = badge.rawValue
                if let fill = level.badgeFill {
                    properties["--lecture-badge-fill-\(index)"] = color(fill, fallback: "transparent", includesOpacity: true)
                }
                if let border = level.badgeBorder {
                    properties["--lecture-badge-border-\(index)"] = color(border, fallback: "currentColor")
                }
            }
        }
        for (index, layout) in immersiveLayouts.enumerated() {
            let roleType = MarkdownStyleRole.layoutRoles.indices.contains(index) ? MarkdownStyleRole.layoutRoles[index] : nil
            let key = "--layout-\(index + 1)-"
            properties[key + "before"] = "\(layout.before)px"
            properties[key + "after"] = "\(layout.after)px"
            properties[key + "height"] = "\(layout.lineHeight)"
            properties[key + "indent"] = "\(layout.indentStep)px"
            if showsLessonHeadingBands { properties[key + "align"] = (layout.alignment ?? .left).rawValue }
            guard let roleType else { continue }
            let role = renderedRole(roleType)
            properties[key + "band"] = role.backgroundBand == true ? "\"\"" : "none"
            properties[key + "weight"] = role.bold == true ? "650" : "400"
            properties[key + "decoration"] = role.underline == true ? "underline" : "none"
            properties[key + "highlight"] = role.highlight == true ? (lecture.highlight?.cssColor ?? "#F0C847") : "transparent"
        }
        let marker = MarkdownColorRecord(color: listMarkerColor, semanticColor: nil)
        let rgb = [marker.red, marker.green, marker.blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        properties["--list-marker-color"] = "rgb(\(rgb[0]), \(rgb[1]), \(rgb[2]))"
        return properties
    }
}

// MARK: - 源码模式样式 - v2 - 统一源码模式标题为紫色等宽并与正文同字号
extension MarkdownDocumentStyle {
    static var sourceStandard: MarkdownDocumentStyle {
        let baseSize = 15.0
        let headingColor = markdownHexColor(0x702963)
        return MarkdownDocumentStyle(
            progressivelyIndentHeadings: false,
            h1: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: headingColor, semanticColor: nil),
            h2: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: headingColor, semanticColor: nil),
            h3: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: headingColor, semanticColor: nil),
            h4: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: headingColor, semanticColor: nil),
            h5: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: headingColor, semanticColor: nil),
            h6: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: headingColor, semanticColor: nil),
            body: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: .primary, semanticColor: .adaptiveBlackWhite),
            comment: MarkdownRoleStyle(fontName: appleSystemMonospacedFontName, fontSize: baseSize, color: .secondary, semanticColor: nil)
        )
    }
}

// MARK: - 调色板模型 - v1 - 定义文档样式中的固定12色与自适应黑白入口
struct MarkdownPaletteItem: Hashable, Identifiable {
    let id: String
    let title: String
    let color: Color
    let semanticColor: MarkdownSemanticColor?
}

// MARK: - 预设调色板 - v1 - 返回编辑器样式设置使用的12个固定颜色项
func markdownPresetPalette() -> [MarkdownPaletteItem] {
    [
        MarkdownPaletteItem(id: "adaptive-bw", title: "黑/白", color: .primary, semanticColor: .adaptiveBlackWhite),
        MarkdownPaletteItem(id: "carmine-red", title: "胭脂红", color: markdownHexColor(0xC41E3A), semanticColor: nil),
        MarkdownPaletteItem(id: "lapis-blue", title: "青金石蓝", color: markdownHexColor(0x26619C), semanticColor: nil),
        MarkdownPaletteItem(id: "emerald", title: "祖母绿", color: markdownHexColor(0x50C878), semanticColor: nil),
        MarkdownPaletteItem(id: "old-gold", title: "陈金色", color: markdownHexColor(0xCFB53B), semanticColor: nil),
        MarkdownPaletteItem(id: "byzantium-purple", title: "拜占庭紫", color: markdownHexColor(0x702963), semanticColor: nil),
        MarkdownPaletteItem(id: "persian-blue", title: "波斯蓝", color: markdownHexColor(0x1C39BB), semanticColor: nil),
        MarkdownPaletteItem(id: "amber-orange", title: "琥珀橙", color: markdownHexColor(0xFF7E00), semanticColor: nil),
        MarkdownPaletteItem(id: "malachite-green", title: "孔雀石绿", color: markdownHexColor(0x088F8F), semanticColor: nil),
        MarkdownPaletteItem(id: "merlot-wine", title: "梅洛酒红", color: markdownHexColor(0x73262D), semanticColor: nil),
        MarkdownPaletteItem(id: "ochre", title: "赭石色", color: markdownHexColor(0xCC7722), semanticColor: nil),
        MarkdownPaletteItem(id: "slate-cyan", title: "石板青", color: markdownHexColor(0x6A5ACD), semanticColor: nil)
    ]
}

nonisolated func markdownHexColor(_ hex: UInt32) -> Color {
    let red = Double((hex >> 16) & 0xFF) / 255.0
    let green = Double((hex >> 8) & 0xFF) / 255.0
    let blue = Double(hex & 0xFF) / 255.0
    return Color(red: red, green: green, blue: blue)
}

// MARK: - 颜色编码模型 - v2 - 提供普通色与语义色的轻量序列化能力
struct MarkdownColorRecord: Codable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double
    var semanticColor: MarkdownSemanticColor?

    init(color: Color, semanticColor: MarkdownSemanticColor?) {
        self.semanticColor = semanticColor
        #if os(macOS)
        let nsColor = NSColor((semanticColor?.color ?? color)).usingColorSpace(.sRGB) ?? NSColor.white
        red = Double(nsColor.redComponent)
        green = Double(nsColor.greenComponent)
        blue = Double(nsColor.blueComponent)
        alpha = Double(nsColor.alphaComponent)
        #elseif os(iOS)
        let uiColor = UIColor(semanticColor?.color ?? color)
        var r: CGFloat = 1
        var g: CGFloat = 1
        var b: CGFloat = 1
        var a: CGFloat = 1
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        red = Double(r)
        green = Double(g)
        blue = Double(b)
        alpha = Double(a)
        #endif
    }

    var styleColor: (Color, MarkdownSemanticColor?) {
        if let semanticColor {
            return (semanticColor.color, semanticColor)
        }
        return (Color(red: red, green: green, blue: blue, opacity: alpha), nil)
    }
}

// MARK: - 角色样式存储模型 - v1 - 为角色样式提供JSON持久化结构
struct MarkdownRoleStyleRecord: Codable, Hashable {
    var fontName: String
    var fontSize: Double
    var color: MarkdownColorRecord
    var backgroundBand: Bool?
    var bold: Bool?
    var underline: Bool?
    var highlight: Bool?

    init(style: MarkdownRoleStyle) {
        fontName = style.fontName
        fontSize = style.fontSize
        color = MarkdownColorRecord(color: style.color, semanticColor: style.semanticColor)
        backgroundBand = style.backgroundBand
        bold = style.bold
        underline = style.underline
        highlight = style.highlight
    }

    var style: MarkdownRoleStyle {
        let resolved = color.styleColor
        return MarkdownRoleStyle(
            fontName: fontName, fontSize: fontSize, color: resolved.0, semanticColor: resolved.1,
            backgroundBand: backgroundBand, bold: bold, underline: underline, highlight: highlight
        )
    }
}

// MARK: - 文档样式存储模型 - v1 - 定义Markdown文档样式配置文件格式
struct MarkdownDocumentStyleRecord: Codable, Hashable {
    var lectureLayout: MarkdownLectureLayout?
    var progressivelyIndentHeadings: Bool?
    var progressiveIndentStep: Double?
    var immersiveShowsLineNumbers: Bool?
    var immersiveLayouts: [MarkdownLevelLayout]?
    var usesAbsoluteIndents: Bool?
    var listMarkerColor: MarkdownColorRecord?
    var showsLevelPrefixes: Bool?
    var levelPrefixes: NodeMarkdownLevelIconConfig?
    var levelNumbering: [MarkdownLevelNumbering]?
    var h1: MarkdownRoleStyleRecord
    var h2: MarkdownRoleStyleRecord
    var h3: MarkdownRoleStyleRecord
    var h4: MarkdownRoleStyleRecord
    var h5: MarkdownRoleStyleRecord
    var h6: MarkdownRoleStyleRecord
    var plainBody: MarkdownRoleStyleRecord?
    var body: MarkdownRoleStyleRecord
    var body2: MarkdownRoleStyleRecord?
    var body3: MarkdownRoleStyleRecord?
    var body4: MarkdownRoleStyleRecord?
    var body5: MarkdownRoleStyleRecord?
    var comment: MarkdownRoleStyleRecord

    init(style: MarkdownDocumentStyle) {
        lectureLayout = style.lectureLayout
        progressivelyIndentHeadings = style.progressivelyIndentHeadings
        progressiveIndentStep = style.progressiveIndentStep
        immersiveShowsLineNumbers = style.immersiveShowsLineNumbers
        immersiveLayouts = style.immersiveLayouts
        usesAbsoluteIndents = true
        listMarkerColor = MarkdownColorRecord(color: style.listMarkerColor, semanticColor: nil)
        showsLevelPrefixes = style.showsLevelPrefixes
        levelNumbering = style.levelNumbering
        h1 = MarkdownRoleStyleRecord(style: style.h1)
        h2 = MarkdownRoleStyleRecord(style: style.h2)
        h3 = MarkdownRoleStyleRecord(style: style.h3)
        h4 = MarkdownRoleStyleRecord(style: style.h4)
        h5 = MarkdownRoleStyleRecord(style: style.h5)
        h6 = MarkdownRoleStyleRecord(style: style.h6)
        plainBody = MarkdownRoleStyleRecord(style: style.plainBody)
        body = MarkdownRoleStyleRecord(style: style.body)
        body2 = MarkdownRoleStyleRecord(style: style.body2)
        body3 = MarkdownRoleStyleRecord(style: style.body3)
        body4 = MarkdownRoleStyleRecord(style: style.body4)
        body5 = MarkdownRoleStyleRecord(style: style.body5)
        comment = MarkdownRoleStyleRecord(style: style.comment)
    }

    var style: MarkdownDocumentStyle {
        var value = MarkdownDocumentStyle()
        value.lectureLayout = lectureLayout ?? MarkdownLectureLayout()
        value.progressivelyIndentHeadings = progressivelyIndentHeadings ?? false
        value.progressiveIndentStep = min(50, max(5, progressiveIndentStep ?? 24))
        value.immersiveShowsLineNumbers = immersiveShowsLineNumbers ?? true
        if let immersiveLayouts {
            var cumulativeIndent = 0.0
            for (index, layout) in immersiveLayouts.prefix(value.immersiveLayouts.count).enumerated() {
                let rawHeight = layout.lineHeight
                let migratedHeight = rawHeight > 6 ? ((rawHeight / 15.0) * 100).rounded() / 100 : rawHeight
                let storedIndent = min(usesAbsoluteIndents == true ? 600 : 50, max(0, layout.indentStep))
                cumulativeIndent += storedIndent
                let indent = usesAbsoluteIndents == true || MarkdownStyleRole.layoutRoles[index] == .plainBody
                    ? storedIndent : cumulativeIndent
                value.immersiveLayouts[index] = MarkdownLevelLayout(
                    before: min(60, max(0, layout.before)), after: min(60, max(0, layout.after)),
                    lineHeight: min(3, max(0.5, migratedHeight)), indentStep: indent, alignment: layout.alignment
                )
            }
        } else if value.progressivelyIndentHeadings {
            for index in 1..<12 { value.immersiveLayouts[index].indentStep = Double(min(index, 6)) * value.progressiveIndentStep }
        }
        if let listMarkerColor { value.listMarkerColor = listMarkerColor.styleColor.0 }
        value.showsLevelPrefixes = showsLevelPrefixes ?? false
        if let levelNumbering, levelNumbering.count == 12 {
            value.levelNumbering = levelNumbering
        } else if let levelPrefixes {
            value.levelNumbering = MarkdownLevelNumbering.migrating(levelPrefixes)
        }
        value.h1 = h1.style
        value.h2 = h2.style
        value.h3 = h3.style
        value.h4 = h4.style
        value.h5 = h5.style
        value.h6 = h6.style
        value.body = body.style
        value.plainBody = plainBody?.style ?? value.body
        value.body2 = body2?.style ?? value.body
        value.body3 = body3?.style ?? value.body
        value.body4 = body4?.style ?? value.body
        value.body5 = body5?.style ?? value.body
        value.comment = comment.style
        return value
    }
}

// MARK: - 快捷输入单目规则 - v1 - 定义单触发替换规则
nonisolated struct MarkdownSingleShortcutRule: Codable, Hashable, Identifiable {
    var id = UUID()
    var trigger: String
    var replacement: String
}

// MARK: - 快捷输入双目规则 - v1 - 定义开闭触发替换规则
nonisolated struct MarkdownPairShortcutRule: Codable, Hashable, Identifiable {
    var id = UUID()
    var openTrigger: String
    var closeTrigger: String
    var openReplacement: String
    var closeReplacement: String
}

// MARK: - 快捷输入配置 - v1 - 聚合单目与双目快捷替换规则
nonisolated struct MarkdownQuickInputSettings: Codable, Hashable {
    var singleRules: [MarkdownSingleShortcutRule] = []
    var pairRules: [MarkdownPairShortcutRule] = []
}

// MARK: - 快捷输入编辑模式 - v1 - 区分快捷输入弹窗中的单目和双目录入
enum MarkdownShortcutEntryMode: String, CaseIterable, Identifiable {
    case pair = "双目"
    case single = "单目"

    var id: String { rawValue }
}

struct MarkdownLessonStylePresets: Codable, Hashable {
    struct Preset: Codable, Hashable {
        var style: MarkdownDocumentStyleRecord
        var appearance: MarkdownCourseAppearance
        var quickInput: MarkdownQuickInputSettings? = nil
        var tocMaxLevel: Int? = nil
        var name: String? = nil
        var isInkBlueTemplate: Bool? = nil
        var isSlateTemplate: Bool? = nil
        var structuredTemplate: MarkdownLectureLayout.Presentation? = nil
        var designTemplateId: String? = nil
    }

    private(set) var presets: [Preset]
    private(set) var selected: Int
    private(set) var pdfExportPresetIndex: Int?

    init(first: Preset) {
        presets = [first]
        selected = 0
    }

    var active: Preset {
        get { self[selected] }
        set { self[selected] = newValue }
    }

    subscript(index: Int) -> Preset {
        get { presets[index] }
        set { presets[index] = newValue }
    }

    mutating func migrateSharedSettings(quickInput: MarkdownQuickInputSettings, tocMaxLevel: Int) {
        for index in presets.indices {
            if presets[index].quickInput == nil { presets[index].quickInput = quickInput }
            if presets[index].tocMaxLevel == nil { presets[index].tocMaxLevel = tocMaxLevel }
        }
    }

    var hasValidSelection: Bool { presets.indices.contains(selected) }

    var pdfExportPreset: Preset {
        if let pdfExportPresetIndex, presets.indices.contains(pdfExportPresetIndex) {
            return self[pdfExportPresetIndex]
        }
        return active
    }

    mutating func selectPDFExportPreset(_ index: Int?) {
        pdfExportPresetIndex = index.flatMap { presets.indices.contains($0) ? $0 : nil }
    }

    mutating func select(_ index: Int) {
        if presets.indices.contains(index) { selected = index }
    }

    func title(at index: Int) -> String {
        presets[index].name ?? "第\(index + 1)套"
    }

    mutating func duplicate(_ index: Int, name: String? = nil) {
        guard presets.indices.contains(index) else { return }
        var copy = presets[index]
        copy.name = name
        copy.isInkBlueTemplate = nil
        copy.isSlateTemplate = nil
        copy.structuredTemplate = nil
        copy.designTemplateId = nil
        append(copy)
    }

    mutating func rename(_ index: Int, to title: String) {
        guard presets.indices.contains(index) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        presets[index].name = trimmed
    }

    mutating func installInkBlue() {
        let name = "墨蓝讲义"
        if let existing = presets.firstIndex(where: { $0.isInkBlueTemplate == true }) {
            var style = presets[existing].style.style
            if style.lectureLayout.levels == nil {
                Self.configureLectureLevels(&style, alternate: false)
                presets[existing].style = MarkdownDocumentStyleRecord(style: style)
            }
            return
        }
        if let existing = presets.firstIndex(where: { $0.name == name }) {
            var style = presets[existing].style.style
            // Retune the old factory hierarchy only if the original title sizes are intact.
            if MarkdownStyleRole.headings.map({ style.style(for: $0).fontSize }) == [32, 26, 22, 19, 17, 16] {
                Self.applyLectureHierarchy(to: &style)
                presets[existing].style = MarkdownDocumentStyleRecord(style: style)
            }
            if style.lectureLayout.levels == nil {
                Self.configureLectureLevels(&style, alternate: false)
                presets[existing].style = MarkdownDocumentStyleRecord(style: style)
            }
            presets[existing].isInkBlueTemplate = true
            return
        }
        var style = presets[0].style.style
        style.progressivelyIndentHeadings = false
        style.listMarkerColor = markdownHexColor(0x596D82)
        style.lectureLayout.limitsWidth = true
        style.lectureLayout.sectionRule = true
        style.lectureLayout.questionStyle = .rail
        style.lectureLayout.styledNumbers = true
        style.lectureLayout.accent = MarkdownColorRecord(color: markdownHexColor(0x738AA2), semanticColor: nil)
        style.lectureLayout.numberColor = MarkdownColorRecord(color: markdownHexColor(0x566C82), semanticColor: nil)
        Self.applyLectureHierarchy(to: &style)
        Self.configureLectureLevels(&style, alternate: false)
        presets.append(Preset(
            style: MarkdownDocumentStyleRecord(style: style),
            appearance: MarkdownCourseAppearance(
                colorScheme: .light,
                background: MarkdownColorRecord(color: markdownHexColor(0xF5F3EF), semanticColor: nil)
            ),
            name: name,
            isInkBlueTemplate: true
        ))
    }

    mutating func installSlate() {
        guard !presets.contains(where: { $0.isSlateTemplate == true }) else { return }
        var style = presets[0].style.style
        Self.applyLectureHierarchy(to: &style)
        style.lectureLayout = MarkdownLectureLayout()
        style.lectureLayout.limitsWidth = true
        style.lectureLayout.width = 780
        style.lectureLayout.sidePadding = 26
        style.lectureLayout.styledNumbers = true
        style.listMarkerColor = markdownHexColor(0x596F6B)
        Self.configureLectureLevels(&style, alternate: true)
        var heading = style.h3
        heading.color = markdownHexColor(0x213F3E)
        style.h3 = heading
        presets.append(Preset(
            style: MarkdownDocumentStyleRecord(style: style),
            appearance: MarkdownCourseAppearance(
                colorScheme: .light,
                background: MarkdownColorRecord(color: markdownHexColor(0xF7F8F5), semanticColor: nil)
            ),
            name: "青灰分区",
            isSlateTemplate: true
        ))
    }

    mutating func installStructuredPresets() {
        let base = presets.first(where: { $0.isSlateTemplate == true }) ?? presets[0]
        let presentations: [MarkdownLectureLayout.Presentation] = [.structure, .mosaic]
        for presentation in presentations where !presets.contains(where: { $0.structuredTemplate == presentation }) {
            var style = base.style.style
            style.lectureLayout.presentation = presentation
            presets.append(Preset(
                style: MarkdownDocumentStyleRecord(style: style), appearance: base.appearance,
                name: presentation.label, structuredTemplate: presentation
            ))
        }
    }

    mutating func installDesignGalleryPresets() {
        let baseStyle = (presets.first(where: { $0.isSlateTemplate == true }) ?? presets[0]).style.style

        struct Spec {
            let id: String
            let name: String
            let dark: Bool
            let paper: UInt32
            let h3Color: UInt32
            let h4Color: UInt32
            let h5Color: UInt32
            let h6Color: UInt32
            let noteColor: UInt32
            let markerColor: UInt32
            let highlightHex: UInt32
            let highlightAlpha: Double
            let highlightShape: MarkdownLectureLayout.Highlight.Shape
            let layoutStyle: MarkdownLectureLayout.Mosaic.LayoutStyle
            let columns: Int
            let nestedColumns: Int
            let cardBg: UInt32?
            let cardBorder: UInt32?
            let borderWidth: Double
            let cornerRadius: Double
            let padding: Double
            let gap: Double
            let splitRatio: Double?
            let topAccent: UInt32?
            let connector: UInt32?
            let h3Badge: MarkdownLectureLayout.BadgeStyle
            let h3Fill: UInt32?
            let h3Border: UInt32?
            let h4Badge: MarkdownLectureLayout.BadgeStyle
            let h4Fill: UInt32?
            let h4Border: UInt32?
            let h5Badge: MarkdownLectureLayout.BadgeStyle
            let h5Fill: UInt32?
            let h5Border: UInt32?
            let roles: [Int: MarkdownLectureLayout.Mosaic.Role]
        }

        let specs: [Spec] = [
            Spec(
                id: "design-01-cinnabar", name: "01 朱砂金印", dark: false, paper: 0xFAF7F2,
                h3Color: 0x1A1D24, h4Color: 0x9A3412, h5Color: 0xB45309, h6Color: 0x27272A, noteColor: 0x6B7280, markerColor: 0xC83E2B,
                highlightHex: 0xFEF08A, highlightAlpha: 0.92, highlightShape: .rounded,
                layoutStyle: .editorialIndex, columns: 1, nestedColumns: 2,
                cardBg: 0xFFFDF9, cardBorder: 0xE5DACB, borderWidth: 1, cornerRadius: 12, padding: 16, gap: 12,
                splitRatio: 132, topAccent: nil, connector: 0xE5DACB,
                h3Badge: .underline, h3Fill: 0xC83E2B, h3Border: 0xC83E2B,
                h4Badge: .leftBar, h4Fill: 0xF2E8DC, h4Border: 0xC83E2B,
                h5Badge: .pill, h5Fill: 0xFEF3C7, h5Border: 0xD97706,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .follow, 6: .follow]
            ),
            Spec(
                id: "design-02-emerald", name: "02 翡翠棱镜", dark: false, paper: 0xF0F5F3,
                h3Color: 0xFFFFFF, h4Color: 0x065F46, h5Color: 0xC2410C, h6Color: 0x334155, noteColor: 0x64748B, markerColor: 0x059669,
                highlightHex: 0xBBF7D0, highlightAlpha: 0.9, highlightShape: .rounded,
                layoutStyle: .bentoGrid, columns: 2, nestedColumns: 2,
                cardBg: 0xFFFFFF, cardBorder: 0xD1E5DC, borderWidth: 1, cornerRadius: 14, padding: 16, gap: 14,
                splitRatio: nil, topAccent: nil, connector: 0xD1E5DC,
                h3Badge: .banner, h3Fill: 0x059669, h3Border: 0xFCD34D,
                h4Badge: .off, h4Fill: nil, h4Border: nil,
                h5Badge: .solid, h5Fill: 0xFFEDD5, h5Border: 0xEA580C,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .multi, 6: .follow]
            ),
            Spec(
                id: "design-03-cobalt", name: "03 钴蓝琥珀", dark: false, paper: 0xFFFFFF,
                h3Color: 0x1E3A8A, h4Color: 0x1D4ED8, h5Color: 0x92400E, h6Color: 0x1E293B, noteColor: 0x475569, markerColor: 0x1D4ED8,
                highlightHex: 0xFDE047, highlightAlpha: 0.85, highlightShape: .marker,
                layoutStyle: .marginNotes, columns: 1, nestedColumns: 2,
                cardBg: 0xFFFFFF, cardBorder: 0xE2E8F0, borderWidth: 1, cornerRadius: 10, padding: 16, gap: 14,
                splitRatio: 230, topAccent: nil, connector: 0xE2E8F0,
                h3Badge: .underline, h3Fill: 0x1D4ED8, h3Border: 0x1D4ED8,
                h4Badge: .solid, h4Fill: 0xEFF6FF, h4Border: 0xBFDBFE,
                h5Badge: .leftBar, h5Fill: 0xFEF3C7, h5Border: 0xF59E0B,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .follow, 6: .follow]
            ),
            Spec(
                id: "design-04-aurora", name: "04 暮紫极光", dark: false, paper: 0xF8F7FC,
                h3Color: 0xFFFFFF, h4Color: 0x3730A3, h5Color: 0xFFFFFF, h6Color: 0x1E293B, noteColor: 0x64748B, markerColor: 0x7C3AED,
                highlightHex: 0xF5D0FE, highlightAlpha: 0.9, highlightShape: .rounded,
                layoutStyle: .glossary, columns: 1, nestedColumns: 2,
                cardBg: 0xFFFFFF, cardBorder: 0xE0E7FF, borderWidth: 1, cornerRadius: 14, padding: 14, gap: 12,
                splitRatio: 156, topAccent: nil, connector: 0xE0E7FF,
                h3Badge: .banner, h3Fill: 0x4338CA, h3Border: 0x7C3AED,
                h4Badge: .solid, h4Fill: 0xEEF2FF, h4Border: 0xC7D2FE,
                h5Badge: .pill, h5Fill: 0xDB2777, h5Border: 0xDB2777,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .single, 6: .follow]
            ),
            Spec(
                id: "design-05-terracotta", name: "05 暖陶赤岩", dark: false, paper: 0xF5EFE6,
                h3Color: 0xC2410C, h4Color: 0x292524, h5Color: 0xFFFFFF, h6Color: 0x292524, noteColor: 0x78716C, markerColor: 0xC2410C,
                highlightHex: 0xFED7AA, highlightAlpha: 0.92, highlightShape: .rounded,
                layoutStyle: .standard, columns: 1, nestedColumns: 2,
                cardBg: nil, cardBorder: nil, borderWidth: 0, cornerRadius: 6, padding: 12, gap: 14,
                splitRatio: nil, topAccent: nil, connector: 0xD6D3D1,
                h3Badge: .underline, h3Fill: nil, h3Border: 0x292524,
                h4Badge: .underline, h4Fill: nil, h4Border: 0xD6D3D1,
                h5Badge: .solid, h5Fill: 0x0E7490, h5Border: 0x0E7490,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .follow, 6: .follow]
            ),
            Spec(
                id: "design-06-chalkboard", name: "06 松烟黑板", dark: true, paper: 0x131720,
                h3Color: 0xFACC15, h4Color: 0x94A3B8, h5Color: 0x2DD4BF, h6Color: 0xE2E8F0, noteColor: 0x94A3B8, markerColor: 0xFACC15,
                highlightHex: 0xF43F5E, highlightAlpha: 0.36, highlightShape: .rounded,
                layoutStyle: .bentoGrid, columns: 2, nestedColumns: 2,
                cardBg: 0x1B2230, cardBorder: 0x2A3447, borderWidth: 1, cornerRadius: 14, padding: 16, gap: 14,
                splitRatio: nil, topAccent: nil, connector: 0x2A3447,
                h3Badge: .leftBar, h3Fill: 0x1B2230, h3Border: 0xFACC15,
                h4Badge: .off, h4Fill: nil, h4Border: nil,
                h5Badge: .pill, h5Fill: 0x142A2E, h5Border: 0x2DD4BF,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .multi, 6: .follow]
            ),
            Spec(
                id: "design-07-kanban", name: "07 松石看板", dark: false, paper: 0xF1F5F9,
                h3Color: 0x0F766E, h4Color: 0x0F766E, h5Color: 0x1D4ED8, h6Color: 0x334155, noteColor: 0x64748B, markerColor: 0x0F766E,
                highlightHex: 0xFEF08A, highlightAlpha: 0.92, highlightShape: .rounded,
                layoutStyle: .kanban, columns: 3, nestedColumns: 1,
                cardBg: 0xFFFFFF, cardBorder: 0xE2E8F0, borderWidth: 1, cornerRadius: 12, padding: 14, gap: 14,
                splitRatio: nil, topAccent: 0x2563EB, connector: 0xCBD5E1,
                h3Badge: .solid, h3Fill: 0xFFFFFF, h3Border: 0x0F766E,
                h4Badge: .off, h4Fill: nil, h4Border: nil,
                h5Badge: .off, h5Fill: nil, h5Border: nil,
                roles: [2: .sticky, 3: .bare, 4: .multi, 5: .single, 6: .follow]
            ),
            Spec(
                id: "design-08-tree", name: "08 树状脉络", dark: false, paper: 0xFFFFFF,
                h3Color: 0xFFFFFF, h4Color: 0x0369A1, h5Color: 0xDC2626, h6Color: 0x27272A, noteColor: 0x71717A, markerColor: 0x0284C7,
                highlightHex: 0xFDE68A, highlightAlpha: 0.9, highlightShape: .rounded,
                layoutStyle: .treeOutline, columns: 1, nestedColumns: 1,
                cardBg: nil, cardBorder: nil, borderWidth: 0, cornerRadius: 8, padding: 10, gap: 10,
                splitRatio: nil, topAccent: nil, connector: 0x7DD3FC,
                h3Badge: .solid, h3Fill: 0x0284C7, h3Border: 0x0284C7,
                h4Badge: .solid, h4Fill: 0xF0F9FF, h4Border: 0x7DD3FC,
                h5Badge: .pill, h5Fill: 0xFEF2F2, h5Border: 0xFCA5A5,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .single, 6: .follow]
            ),
            Spec(
                id: "design-09-cornell", name: "09 森林书院", dark: false, paper: 0xF3F6F1,
                h3Color: 0x14532D, h4Color: 0x14532D, h5Color: 0xB91C1C, h6Color: 0x1C2B21, noteColor: 0x4B6352, markerColor: 0x14532D,
                highlightHex: 0xFEF08A, highlightAlpha: 0.9, highlightShape: .rounded,
                layoutStyle: .cornell, columns: 1, nestedColumns: 2,
                cardBg: 0xFFFFFF, cardBorder: 0xCFE0CE, borderWidth: 1, cornerRadius: 12, padding: 14, gap: 12,
                splitRatio: 164, topAccent: nil, connector: 0xDCE8DB,
                h3Badge: .underline, h3Fill: nil, h3Border: 0x14532D,
                h4Badge: .solid, h4Fill: 0xE2ECE1, h4Border: 0xCFE0CE,
                h5Badge: .off, h5Fill: nil, h5Border: nil,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .single, 6: .follow]
            ),
            Spec(
                id: "design-10-swiss", name: "10 瑞士网格", dark: false, paper: 0xFFFFFF,
                h3Color: 0xFFFFFF, h4Color: 0x111111, h5Color: 0x2563EB, h6Color: 0x111111, noteColor: 0x525252, markerColor: 0xE11D48,
                highlightHex: 0xFDE047, highlightAlpha: 0.95, highlightShape: .marker,
                layoutStyle: .swissGrid, columns: 1, nestedColumns: 2,
                cardBg: 0xFFFFFF, cardBorder: 0x111111, borderWidth: 1, cornerRadius: 0, padding: 14, gap: 0,
                splitRatio: 132, topAccent: nil, connector: 0x111111,
                h3Badge: .banner, h3Fill: 0xE11D48, h3Border: 0x111111,
                h4Badge: .solid, h4Fill: 0xF5F5F5, h4Border: 0x111111,
                h5Badge: .underline, h5Fill: nil, h5Border: 0x2563EB,
                roles: [2: .sticky, 3: .bare, 4: .single, 5: .follow, 6: .follow]
            )
        ]

        for spec in specs where !presets.contains(where: { $0.designTemplateId == spec.id }) {
            var style = baseStyle
            Self.applyLectureHierarchy(to: &style)
            style.progressivelyIndentHeadings = false
            style.listMarkerColor = markdownHexColor(spec.markerColor)

            // Apply heading colors & emphasis via DocumentStyle (zero hardcoded CSS overrides)
            let headingColors: [(MarkdownStyleRole, UInt32, Double, Bool)] = [
                (.h3, spec.h3Color, spec.id == "design-05-terracotta" ? 34 : 28, true),
                (.h4, spec.h4Color, 15, true),
                (.h5, spec.h5Color, 17, true),
                (.h6, spec.h6Color, 16, false)
            ]
            for (role, hex, size, isBold) in headingColors {
                var text = style.style(for: role)
                text.color = markdownHexColor(hex)
                text.semanticColor = nil
                text.fontSize = size
                text.bold = isBold
                style.update(text, for: role)
            }
            for role in MarkdownStyleRole.bodyLevels {
                var text = style.style(for: role)
                text.color = markdownHexColor(spec.noteColor)
                text.semanticColor = nil
                text.fontSize = 13.5
                style.update(text, for: role)
            }

            // Configure Lecture Layout & Highlight
            var layout = MarkdownLectureLayout()
            layout.presentation = .mosaic
            layout.limitsWidth = true
            layout.width = spec.layoutStyle == .kanban ? 1240 : 1040
            layout.sidePadding = 24
            layout.styledNumbers = true
            var hlColor = MarkdownColorRecord(color: markdownHexColor(spec.highlightHex), semanticColor: nil)
            hlColor.alpha = spec.highlightAlpha
            layout.highlight = MarkdownLectureLayout.Highlight(
                shape: spec.highlightShape,
                radius: spec.highlightShape == .rounded ? 4 : 0,
                color: hlColor
            )

            // Configure Level Badges via DocumentStyle
            func setBadge(_ levelIndex: Int, style badge: MarkdownLectureLayout.BadgeStyle, fill: UInt32?, border: UInt32?) {
                var lv = layout.level(levelIndex)
                lv.numberMode = .followRow
                lv.badgeStyle = badge
                if let fill { lv.badgeFill = MarkdownColorRecord(color: markdownHexColor(fill), semanticColor: nil) }
                if let border { lv.badgeBorder = MarkdownColorRecord(color: markdownHexColor(border), semanticColor: nil) }
                layout.setLevel(lv, for: levelIndex)
            }
            setBadge(3, style: spec.h3Badge, fill: spec.h3Fill, border: spec.h3Border)
            setBadge(4, style: spec.h4Badge, fill: spec.h4Fill, border: spec.h4Border)
            setBadge(5, style: spec.h5Badge, fill: spec.h5Fill, border: spec.h5Border)

            // Configure Mosaic structure
            var mosaic = MarkdownLectureLayout.Mosaic()
            mosaic.layoutStyle = spec.layoutStyle
            mosaic.columns = spec.columns
            mosaic.nestedColumns = spec.nestedColumns
            mosaic.gap = spec.gap
            mosaic.cornerRadius = spec.cornerRadius
            mosaic.padding = spec.padding
            mosaic.splitRatio = spec.splitRatio
            mosaic.roles = spec.roles
            mosaic.backgroundEnabled = spec.cardBg != nil
            if let bg = spec.cardBg {
                mosaic.background = MarkdownColorRecord(color: markdownHexColor(bg), semanticColor: nil)
            }
            mosaic.borderEnabled = spec.cardBorder != nil
            mosaic.borderWidth = spec.borderWidth
            if let border = spec.cardBorder {
                mosaic.border = MarkdownColorRecord(color: markdownHexColor(border), semanticColor: nil)
            }
            if let topAccent = spec.topAccent {
                mosaic.cardTopAccentEnabled = true
                mosaic.cardTopAccentColor = MarkdownColorRecord(color: markdownHexColor(topAccent), semanticColor: nil)
            }
            if let connector = spec.connector {
                mosaic.connectorColor = MarkdownColorRecord(color: markdownHexColor(connector), semanticColor: nil)
            }
            layout.mosaic = mosaic
            style.lectureLayout = layout

            presets.append(Preset(
                style: MarkdownDocumentStyleRecord(style: style),
                appearance: MarkdownCourseAppearance(
                    colorScheme: spec.dark ? .dark : .light,
                    background: MarkdownColorRecord(color: markdownHexColor(spec.paper), semanticColor: nil)
                ),
                name: spec.name,
                designTemplateId: spec.id
            ))
        }
    }

    private static func configureLectureLevels(_ style: inout MarkdownDocumentStyle, alternate: Bool) {
        let accent = MarkdownColorRecord(
            color: markdownHexColor(alternate ? 0x50786F : 0x738AA2), semanticColor: nil
        )
        for index in 1...12 {
            var level = style.lectureLayout.level(index)
            level.numberMode = .followRow
            style.lectureLayout.setLevel(level, for: index)
        }
        var section = style.lectureLayout.level(2)
        section.rule = true
        section.ruleLength = alternate ? 160 : 84
        section.accent = accent
        if alternate {
            section.region = .tint
            section.accent = MarkdownColorRecord(color: markdownHexColor(0x8AA69B), semanticColor: nil)
            section.inset = 14
            section.spacing = 14
        }
        style.lectureLayout.setLevel(section, for: 2)
        var question = style.lectureLayout.level(3)
        question.region = alternate ? .tint : .rail
        question.inset = alternate ? 20 : 12
        question.spacing = alternate ? 22 : 10
        question.accent = accent
        style.lectureLayout.setLevel(question, for: 3)
        if alternate {
            var keyword = style.lectureLayout.level(5)
            keyword.rule = true
            keyword.ruleLength = 42
            keyword.accent = accent
            style.lectureLayout.setLevel(keyword, for: 5)
        }
    }

    private static func applyLectureHierarchy(to style: inout MarkdownDocumentStyle) {
        let headingSizes: [Double] = [23, 17, 32, 16, 21, 20]
        let headingColors: [UInt32] = [0x506174, 0x56687A, 0x172A43, 0x536274, 0x284B6A, 0x293039]
        let headingSpacing: [Double] = [19, 12, 24, 9, 12, 6]
        for (index, role) in MarkdownStyleRole.headings.enumerated() {
            var text = style.style(for: role)
            text.fontSize = headingSizes[index]
            text.color = markdownHexColor(headingColors[index])
            text.semanticColor = nil
            text.backgroundBand = false
            text.highlight = false
            text.underline = false
            text.bold = role == .h1 || role == .h3 || role == .h5
            style.update(text, for: role)
            style.immersiveLayouts[index] = MarkdownLevelLayout(
                before: headingSpacing[index], after: role == .h6 ? 8 : 5,
                lineHeight: role == .h6 ? 1.58 : 1.38
            )
        }
        for (index, role) in MarkdownStyleRole.bodyLevels.enumerated() {
            var text = style.style(for: role)
            text.fontSize = 14
            text.color = markdownHexColor(0x586575)
            text.semanticColor = nil
            text.backgroundBand = false
            text.highlight = false
            text.bold = false
            style.update(text, for: role)
            let layoutIndex = MarkdownStyleRole.headings.count + index
            style.immersiveLayouts[layoutIndex] = MarkdownLevelLayout(before: 3, after: 5, lineHeight: 1.52)
        }
    }

    private mutating func append(_ preset: Preset) {
        presets.append(preset)
        selected = presets.count - 1
    }
}

// MARK: - 命名套装 - v1 - 普通/表格 Markdown 文档设置的多套装容器
struct MarkdownNamedStyleBook<Value: Codable & Equatable>: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var name: String
        var value: Value
    }

    var entries: [Entry]

    func index(named name: String?) -> Int? {
        guard let name else { return nil }
        return entries.firstIndex { $0.name == name }
    }

    mutating func uniquifyNames() {
        var seen = Set<String>()
        for index in entries.indices {
            var name = entries[index].name
            var suffix = 2
            while seen.contains(name) { name = "\(entries[index].name) \(suffix)"; suffix += 1 }
            entries[index].name = name
            seen.insert(name)
        }
    }

    mutating func copy(_ index: Int) -> Int? {
        guard entries.indices.contains(index) else { return nil }
        var entry = entries[index]
        entry.name += "副本"
        entries.append(entry)
        uniquifyNames()
        return entries.count - 1
    }

    mutating func rename(_ index: Int, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entries.indices.contains(index), !trimmed.isEmpty,
              !entries.enumerated().contains(where: { $0.offset != index && $0.element.name == trimmed }) else { return }
        entries[index].name = trimmed
    }

    mutating func remove(_ index: Int) {
        guard entries.count > 1, entries.indices.contains(index) else { return }
        entries.remove(at: index)
    }
}

// MARK: - Markdown设置存储 - v1 - 管理文档样式与快捷输入配置文件读写
enum MarkdownSettingsStore {
    private static let markdownStyleFilePrefix = "setting-Markdown文档设置"
    private static let tableMarkdownStyleFilePrefix = "setting-表格Markdown文档设置"
    private static let lessonMarkdownStyleFilePrefix = "setting-上课Markdown文档设置"
    nonisolated private static let quickInputFileName = "setting-快捷输入.json"

    // 普通 Markdown 套装：所有设备共用一个文件，各设备本机记住所选套装。
    static func loadDocumentBook() -> MarkdownNamedStyleBook<MarkdownDocumentStyleRecord> {
        loadBook(prefix: markdownStyleFilePrefix) { data in
            (try? JSONDecoder().decode(MarkdownDocumentStyleRecord.self, from: data))
        } fallback: { MarkdownDocumentStyleRecord(style: MarkdownDocumentStyle()) }
    }

    static func saveDocumentBook(_ book: MarkdownNamedStyleBook<MarkdownDocumentStyleRecord>) {
        saveBook(book, prefix: markdownStyleFilePrefix)
    }

    // 表格 Markdown 套装：同上。
    static func loadTableBook() -> MarkdownNamedStyleBook<[MarkdownTableParagraphSpacing]> {
        loadBook(prefix: tableMarkdownStyleFilePrefix) { data in
            let decoder = JSONDecoder()
            if let spacing = try? decoder.decode([MarkdownTableParagraphSpacing].self, from: data),
               spacing.count == MarkdownStyleRole.layoutRoles.count {
                return spacing
            }
            if let oldStyle = try? decoder.decode(MarkdownDocumentStyleRecord.self, from: data) {
                return oldStyle.style.immersiveLayouts.map { MarkdownTableParagraphSpacing(layout: $0) }
            }
            return nil
        } fallback: { MarkdownTableParagraphSpacing.defaults }
    }

    static func saveTableBook(_ book: MarkdownNamedStyleBook<[MarkdownTableParagraphSpacing]>) {
        saveBook(book, prefix: tableMarkdownStyleFilePrefix)
    }

    static func loadSelectedName(prefix: String) -> String? {
        UserDefaults.standard.string(forKey: "\(prefix).selectedName")
    }

    static func saveSelectedName(_ name: String, prefix: String) {
        UserDefaults.standard.set(name, forKey: "\(prefix).selectedName")
    }

    static var documentBookPrefix: String { markdownStyleFilePrefix }
    static var tableBookPrefix: String { tableMarkdownStyleFilePrefix }
    static var lessonBookPrefix: String { lessonPresetsFilePrefix }

    private static func sharedURL(prefix: String) throws -> URL {
        try settingsFolderURL().appendingPathComponent("\(prefix).json", isDirectory: false)
    }

    private static func loadBook<Value: Codable & Equatable>(
        prefix: String,
        legacy: (Data) -> Value?,
        fallback: () -> Value
    ) -> MarkdownNamedStyleBook<Value> {
        if let url = try? sharedURL(prefix: prefix), let data = try? Data(contentsOf: url),
           let book = try? JSONDecoder().decode(MarkdownNamedStyleBook<Value>.self, from: data),
           !book.entries.isEmpty {
            return book
        }
        // 迁移：把各设备旧文件 prefix-设备名.json 合并为套装，本机那套以机型命名。
        var entries: [MarkdownNamedStyleBook<Value>.Entry] = []
        let device = sanitizedDeviceIdentifier()
        if let folder = try? settingsFolderURL(),
           let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let head = prefix + "-"
            for file in files.sorted() where file.hasPrefix(head) && file.hasSuffix(".json") {
                let suffix = String(file.dropFirst(head.count).dropLast(5))
                guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)),
                      let value = legacy(data) else { continue }
                let entry = MarkdownNamedStyleBook<Value>.Entry(
                    name: suffix == device ? machineName() : suffix, value: value)
                if suffix == device { entries.insert(entry, at: 0) } else { entries.append(entry) }
            }
        }
        if entries.isEmpty { entries = [.init(name: machineName(), value: fallback())] }
        var book = MarkdownNamedStyleBook(entries: entries)
        book.uniquifyNames()
        saveBook(book, prefix: prefix)
        return book
    }

    private static func saveBook<Value: Codable & Equatable>(_ book: MarkdownNamedStyleBook<Value>, prefix: String) {
        guard let url = try? sharedURL(prefix: prefix),
              let data = try? JSONEncoder().encode(book) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 机型名：Mac 取芯片（如 M4），iPad/iPhone 取设备型号。
    static func machineName() -> String {
        #if os(macOS)
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
            let brand = String(cString: buffer).replacingOccurrences(of: "Apple ", with: "")
                .trimmingCharacters(in: .whitespaces)
            if !brand.isEmpty { return brand }
        }
        return sanitizedDeviceIdentifier()
        #else
        return UIDevice.current.model
        #endif
    }

    static func loadLessonDocumentStyle() -> MarkdownDocumentStyle? {
        loadDocumentStyle(prefix: lessonMarkdownStyleFilePrefix)
    }

    private static let lessonPresetsKey = "TeachingMarkdown.lessonStylePresets"
    private static let lessonPresetsFilePrefix = "setting-上课Markdown文档套装"

    static func loadLessonPresets() -> MarkdownLessonStylePresets? {
        let local = UserDefaults.standard.data(forKey: lessonPresetsKey)
        let shared = (try? sharedURL(prefix: lessonPresetsFilePrefix)).flatMap { try? Data(contentsOf: $0) }
        let cloud = (try? markdownDocumentStyleURL(prefix: lessonPresetsFilePrefix))
            .flatMap { try? Data(contentsOf: $0) }
        for case let data? in [local, shared, cloud] {
            if let book = try? JSONDecoder().decode(MarkdownLessonStylePresets.self, from: data),
               book.hasValidSelection {
                return book
            }
        }
        return nil
    }

    static func saveLessonPresets(_ book: MarkdownLessonStylePresets) {
        guard let data = try? JSONEncoder().encode(book) else { return }
        do {
            let url = try sharedURL(prefix: lessonPresetsFilePrefix)
            try data.write(to: url, options: .atomic)
            UserDefaults.standard.removeObject(forKey: lessonPresetsKey)
        } catch {
            UserDefaults.standard.set(data, forKey: lessonPresetsKey)
        }
    }

    private static func loadDocumentStyle(prefix: String) -> MarkdownDocumentStyle? {
        guard let url = try? markdownDocumentStyleURL(prefix: prefix) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let record = try? JSONDecoder().decode(MarkdownDocumentStyleRecord.self, from: data) else { return nil }
        return record.style
    }

    nonisolated static func loadQuickInputSettings() -> MarkdownQuickInputSettings? {
        guard let url = try? quickInputSettingsURL() else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MarkdownQuickInputSettings.self, from: data)
    }

    nonisolated static func saveQuickInputSettings(_ settings: MarkdownQuickInputSettings) {
        guard let url = try? quickInputSettingsURL() else { return }
        guard let data = try? JSONEncoder().encode(settings) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func markdownDocumentStyleURL(prefix: String) throws -> URL {
        let settingsFolder = try settingsFolderURL()
        let fileName = "\(prefix)-\(sanitizedDeviceIdentifier()).json"
        return settingsFolder.appendingPathComponent(fileName, isDirectory: false)
    }

    nonisolated private static func quickInputSettingsURL() throws -> URL {
        let settingsFolder = try settingsFolderURL()
        return settingsFolder.appendingPathComponent(quickInputFileName, isDirectory: false)
    }

    nonisolated private static func settingsFolderURL(fileManager: FileManager = .default) throws -> URL {
        let documentsRoot = try ArchiveStorage.ensureWorkspace(fileManager: fileManager)
        let settingsFolder = documentsRoot.appendingPathComponent(ArchiveStorage.settingsFolderName, isDirectory: true)
        try fileManager.createDirectory(at: settingsFolder, withIntermediateDirectories: true)
        return settingsFolder
    }

    static func sanitizedDeviceIdentifier() -> String {
        #if os(macOS)
        let rawName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #elseif os(iOS)
        let rawName = UIDevice.current.name
        #endif
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let components = rawName.components(separatedBy: invalid).filter { !$0.isEmpty }
        return components.joined(separator: "_")
    }
}

// MARK: - Markdown设置共享中心 - v1 - 提供跨窗口同步的文档样式与快捷输入状态
@MainActor
final class MarkdownEditorSettingsCenter: ObservableObject {
    static let shared = MarkdownEditorSettingsCenter()

    @Published private(set) var documentStyle: MarkdownDocumentStyle
    @Published private(set) var tableParagraphSpacing: [MarkdownTableParagraphSpacing]
    @Published private(set) var documentBook: MarkdownNamedStyleBook<MarkdownDocumentStyleRecord>
    @Published private(set) var documentSelected: Int
    @Published private(set) var tableBook: MarkdownNamedStyleBook<[MarkdownTableParagraphSpacing]>
    @Published private(set) var tableSelected: Int
    @Published private(set) var lessonPresets: MarkdownLessonStylePresets
    var lessonDocumentStyle: MarkdownDocumentStyle { lessonPresets.active.style.style }
    var lessonPDFExportStyle: MarkdownDocumentStyle {
        let preset = lessonPresets.pdfExportPreset
        var style = preset.style.style
        style.courseColorScheme = preset.appearance.colorScheme
        style.courseBackground = preset.appearance.background
        style.showsLessonHeadingBands = true
        return style
    }
    @Published private(set) var quickInputSettings: MarkdownQuickInputSettings

    private var didBootstrap = false

    private init() {
        let docBook = MarkdownSettingsStore.loadDocumentBook()
        let docIndex = docBook.index(named: MarkdownSettingsStore.loadSelectedName(prefix: MarkdownSettingsStore.documentBookPrefix)) ?? 0
        documentBook = docBook
        documentSelected = docIndex
        let normal = docBook.entries[docIndex].value.style
        documentStyle = normal
        let tBook = MarkdownSettingsStore.loadTableBook()
        let tIndex = tBook.index(named: MarkdownSettingsStore.loadSelectedName(prefix: MarkdownSettingsStore.tableBookPrefix)) ?? 0
        tableBook = tBook
        tableSelected = tIndex
        tableParagraphSpacing = tBook.entries[tIndex].value
        let savedPresets = MarkdownSettingsStore.loadLessonPresets()
        if let presets = savedPresets {
            lessonPresets = presets
        } else {
            let defaults = UserDefaults.standard
            let scheme = defaults.string(forKey: "TeachingMarkdown.courseColorScheme")
                .flatMap(NodeMarkdownPreferredScheme.init(rawValue:)) ?? .system
            let background = defaults.data(forKey: "TeachingMarkdown.courseBackground")
                .flatMap { try? JSONDecoder().decode(MarkdownColorRecord.self, from: $0) }
            lessonPresets = MarkdownLessonStylePresets(first: .init(
                style: MarkdownDocumentStyleRecord(style: MarkdownSettingsStore.loadLessonDocumentStyle() ?? normal),
                appearance: MarkdownCourseAppearance(colorScheme: scheme, background: background)
            ))
        }
        quickInputSettings = MarkdownSettingsStore.loadQuickInputSettings() ?? MarkdownQuickInputSettings()
        let previousPresets = lessonPresets
        lessonPresets.installInkBlue()
        lessonPresets.installSlate()
        lessonPresets.installStructuredPresets()
        lessonPresets.installDesignGalleryPresets()
        let oldDepth = UserDefaults.standard.object(forKey: "MarkdownEditor.tocMaxLevel") as? Int ?? 3
        lessonPresets.migrateSharedSettings(quickInput: quickInputSettings, tocMaxLevel: min(6, max(1, oldDepth)))
        if savedPresets != nil, lessonPresets != previousPresets {
            MarkdownSettingsStore.saveLessonPresets(lessonPresets)
        }
        // 上课套装的当前选择按设备本机记忆。
        if let name = MarkdownSettingsStore.loadSelectedName(prefix: MarkdownSettingsStore.lessonBookPrefix),
           let index = lessonPresets.presets.indices.first(where: { lessonPresets.title(at: $0) == name }) {
            lessonPresets.select(index)
        }
        didBootstrap = true
    }

    func documentStyle(isLessonLab: Bool) -> MarkdownDocumentStyle {
        isLessonLab ? lessonDocumentStyle : documentStyle
    }

    func updateDocumentStyle(_ newValue: MarkdownDocumentStyle, presetIndex: Int? = nil) {
        if let presetIndex {
            var next = lessonPresets
            next[presetIndex].style = MarkdownDocumentStyleRecord(style: newValue)
            updateLessonPresets(next)
        } else {
            guard documentStyle != newValue else { return }
            documentStyle = newValue
            documentBook.entries[documentSelected].value = MarkdownDocumentStyleRecord(style: newValue)
            if didBootstrap {
                MarkdownSettingsStore.saveDocumentBook(documentBook)
            }
        }
    }

    func updateTableParagraphSpacing(_ spacing: [MarkdownTableParagraphSpacing]) {
        guard tableParagraphSpacing != spacing else { return }
        tableParagraphSpacing = spacing
        tableBook.entries[tableSelected].value = spacing
        MarkdownSettingsStore.saveTableBook(tableBook)
    }

    // MARK: 普通/表格套装操作
    func selectDocumentPreset(_ index: Int) {
        guard documentBook.entries.indices.contains(index) else { return }
        documentSelected = index
        documentStyle = documentBook.entries[index].value.style
        MarkdownSettingsStore.saveSelectedName(documentBook.entries[index].name, prefix: MarkdownSettingsStore.documentBookPrefix)
    }

    func copyDocumentPreset(_ index: Int) {
        guard let new = documentBook.copy(index) else { return }
        MarkdownSettingsStore.saveDocumentBook(documentBook)
        selectDocumentPreset(new)
    }

    func renameDocumentPreset(_ index: Int, to title: String) {
        documentBook.rename(index, to: title)
        MarkdownSettingsStore.saveDocumentBook(documentBook)
        selectDocumentPreset(documentSelected)
    }

    func deleteDocumentPreset(_ index: Int) {
        documentBook.remove(index)
        MarkdownSettingsStore.saveDocumentBook(documentBook)
        selectDocumentPreset(min(documentSelected, documentBook.entries.count - 1))
    }

    func selectTablePreset(_ index: Int) {
        guard tableBook.entries.indices.contains(index) else { return }
        tableSelected = index
        tableParagraphSpacing = tableBook.entries[index].value
        MarkdownSettingsStore.saveSelectedName(tableBook.entries[index].name, prefix: MarkdownSettingsStore.tableBookPrefix)
    }

    func copyTablePreset(_ index: Int) {
        guard let new = tableBook.copy(index) else { return }
        MarkdownSettingsStore.saveTableBook(tableBook)
        selectTablePreset(new)
    }

    func renameTablePreset(_ index: Int, to title: String) {
        tableBook.rename(index, to: title)
        MarkdownSettingsStore.saveTableBook(tableBook)
        selectTablePreset(tableSelected)
    }

    func deleteTablePreset(_ index: Int) {
        tableBook.remove(index)
        MarkdownSettingsStore.saveTableBook(tableBook)
        selectTablePreset(min(tableSelected, tableBook.entries.count - 1))
    }

    func updateLessonAppearance(_ appearance: MarkdownCourseAppearance, presetIndex: Int? = nil) {
        var next = lessonPresets
        next[presetIndex ?? next.selected].appearance = appearance
        updateLessonPresets(next)
    }

    func updateLessonTOCDepth(_ depth: Int, presetIndex: Int) {
        var next = lessonPresets
        next[presetIndex].tocMaxLevel = depth
        updateLessonPresets(next)
    }

    func selectLessonPreset(_ index: Int) {
        var next = lessonPresets
        next.select(index)
        updateLessonPresets(next)
        if lessonPresets.presets.indices.contains(index) {
            MarkdownSettingsStore.saveSelectedName(lessonPresets.title(at: index), prefix: MarkdownSettingsStore.lessonBookPrefix)
        }
    }

    func addLessonPreset() {
        var next = lessonPresets
        next.duplicate(next.selected)
        updateLessonPresets(next)
    }

    func copyLessonPreset(_ index: Int) {
        var next = lessonPresets
        guard next.presets.indices.contains(index) else { return }
        let base = next.title(at: index) + "副本"
        let names = Set(next.presets.indices.map { next.title(at: $0) })
        var name = base
        var suffix = 2
        while names.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        next.duplicate(index, name: name)
        updateLessonPresets(next)
    }

    func selectLessonPDFExportPreset(_ index: Int?) {
        var next = lessonPresets
        next.selectPDFExportPreset(index)
        updateLessonPresets(next)
    }

    func renameLessonPreset(_ index: Int, to title: String) {
        var next = lessonPresets
        next.rename(index, to: title)
        updateLessonPresets(next)
        if index == lessonPresets.selected {
            MarkdownSettingsStore.saveSelectedName(lessonPresets.title(at: index), prefix: MarkdownSettingsStore.lessonBookPrefix)
        }
    }

    private func updateLessonPresets(_ next: MarkdownLessonStylePresets) {
        guard lessonPresets != next else { return }
        lessonPresets = next
        MarkdownSettingsStore.saveLessonPresets(next)
    }

    func updateQuickInputSettings(_ newValue: MarkdownQuickInputSettings, presetIndex: Int? = nil) {
        if let presetIndex {
            var next = lessonPresets
            next[presetIndex].quickInput = newValue
            updateLessonPresets(next)
            return
        }
        guard quickInputSettings != newValue else { return }
        quickInputSettings = newValue
        if didBootstrap {
            MarkdownSettingsStore.saveQuickInputSettings(newValue)
        }
    }
}

// MARK: - Markdown字体目录 - v1 - 全局缓存字体列表并支持后台预热
@MainActor
final class MarkdownFontCatalog: ObservableObject {
    static let shared = MarkdownFontCatalog()

    @Published private(set) var fontOptions: [MarkdownFontOption] = [
        MarkdownFontOption(postScriptName: appleSystemMonospacedFontName, displayName: "Apple 系统等宽", isChinese: false)
    ]

    private var hasLoaded = false
    private var isLoading = false

    private init() {}

    func prewarmIfNeeded() {
        guard !hasLoaded, !isLoading else { return }
        isLoading = true

        Task.detached(priority: .utility) {
            let resolved = MarkdownFontResolver.resolveOptions()
            await MainActor.run {
                self.fontOptions = resolved
                self.hasLoaded = true
                self.isLoading = false
            }
        }
    }
}

// MARK: - 字体选项模型 - v1 - 存储字体名显示名与是否中文字体标记
struct MarkdownFontOption: Hashable, Identifiable {
    let postScriptName: String
    let displayName: String
    let isChinese: Bool

    var id: String { postScriptName }
}

// MARK: - 字体清单工具 - v2 - 拉取系统字体并为中文字体输出中文显示名
func markdownAvailableFontOptions() -> [MarkdownFontOption] {
    MarkdownFontResolver.resolveOptions()
}

func markdownLocalizedFontDisplayName(postScriptName: String) -> String {
    MarkdownFontResolver.localizedDisplayName(for: postScriptName)
}

func markdownContainsChinese(_ value: String) -> Bool {
    MarkdownFontResolver.containsChinese(value)
}

enum MarkdownFontResolver {
    nonisolated static let monospacedName = "Apple System Monospaced"

    nonisolated static func resolveOptions() -> [MarkdownFontOption] {
        var options: [MarkdownFontOption] = [
            MarkdownFontOption(postScriptName: monospacedName, displayName: "Apple 系统等宽", isChinese: false)
        ]

        let postScriptNames = (CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? []
        for postScript in postScriptNames {
            let display = localizedDisplayName(for: postScript)
            let chinese = containsChinese(display)
            options.append(MarkdownFontOption(postScriptName: postScript, displayName: display, isChinese: chinese))
        }

        let deduplicated = Dictionary(grouping: options, by: \.postScriptName).compactMap { $0.value.first }
        return deduplicated.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    nonisolated static func localizedDisplayName(for postScriptName: String) -> String {
        if postScriptName == monospacedName {
            return "Apple 系统等宽"
        }
        let ctFont = CTFontCreateWithName(postScriptName as CFString, 14, nil)
        if let localized = CTFontCopyLocalizedName(ctFont, kCTFontFamilyNameKey, nil) as String? {
            return localized
        }
        if let localized = CTFontCopyLocalizedName(ctFont, kCTFontFullNameKey, nil) as String? {
            return localized
        }
        return postScriptName
    }

    nonisolated static func containsChinese(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            scalar.value >= 0x4E00 && scalar.value <= 0x9FFF
        }
    }
}

@MainActor
private final class MarkdownNativeViewport: NSObject {
    private let key: String
    private var restorePending = true
    private var latest: CGFloat?
    private var saveWork: DispatchWorkItem?

    init(fileURL: URL) {
        key = "markdown.native.viewport." + fileURL.standardizedFileURL.path
        super.init()
        #if os(macOS)
        let saveNotification = NSApplication.willTerminateNotification
        #else
        let saveNotification = UIApplication.didEnterBackgroundNotification
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveOnExit(_:)), name: saveNotification, object: nil
        )
    }

    @objc private func saveOnExit(_ notification: Notification) {
        if saveWork != nil { flush() }
    }

    func takeInitialOffset() -> CGFloat? {
        guard restorePending else { return nil }
        restorePending = false
        return (UserDefaults.standard.object(forKey: key) as? Double).map { CGFloat($0) }
    }

    func track(_ offset: CGFloat) {
        guard !restorePending, offset.isFinite, offset != latest else { return }
        latest = offset
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func flush() {
        saveWork?.cancel()
        saveWork = nil
        guard let latest else { return }
        UserDefaults.standard.set(Double(latest), forKey: key)
    }
}

@MainActor
final class MarkdownTextKit2CommitBridge: ObservableObject {
    let documentURL: URL

    init(fileURL: URL) {
        documentURL = fileURL
    }

    @Published private(set) var revision = 0
    @Published private(set) var sourceRevision = 0
    func notePublishedSource() { sourceRevision &+= 1 }
    private(set) var hasPendingChanges = false
    var commitHandler: (() -> Void)?
    var readInsertionLine: (() async -> Int?)?
    var isOutlineVisible = false
    var publishesChangesImmediately = false
    var removedImmersiveImagePaths = Set<String>()
    var interactionTrace: MarkdownInteractionTrace?
    private var pendingRevisionWorkItem: DispatchWorkItem?

    func markDirty() {
        hasPendingChanges = true
        pendingRevisionWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.hasPendingChanges else { return }
            self.revision &+= 1
        }
        pendingRevisionWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: workItem)
    }

    func commitPendingText() {
        guard hasPendingChanges else { return }
        pendingRevisionWorkItem?.cancel()
        pendingRevisionWorkItem = nil
        commitHandler?()
        hasPendingChanges = false
    }

    func reset() {
        pendingRevisionWorkItem?.cancel()
        pendingRevisionWorkItem = nil
        hasPendingChanges = false
    }
}

// MARK: - Markdown编辑器主页面 - v14 - 增强搜索命中高亮与右侧浮窗结果导航
struct MarkdownEditorSource: Equatable {
    // Keep the exact UTF-16 source comparison out of Swift's canonical-equivalence path.
    private var value: NSString = ""

    var text: String {
        get { value as String }
        set { value = newValue as NSString }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.isEqual(rhs.value)
    }
}

// One immutable snapshot per idle save. A synchronous close or explicit save
// joins the same write and consumes its result before handling newer edits.
private nonisolated final class OrdinaryMarkdownSave: @unchecked Sendable {
    let source: String
    private let url: URL
    private let expectedDigest: String?
    private let modificationDate: Date?
    private let lock = NSLock()
    private var result: Result<String, Error>?

    init(source: String, url: URL, expectedDigest: String?, modificationDate: Date?) {
        self.source = source
        self.url = url
        self.expectedDigest = expectedDigest
        self.modificationDate = modificationDate
    }

    func writeOnce() -> Result<String, Error> {
        lock.withLock {
            if let result { return result }
            let saved = Result {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = Data(source.utf8)
                // The file may have changed while this snapshot waited for a worker.
                if let modificationDate,
                   let current = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                   current != modificationDate {
                    throw TeachingCloudFileAccess.AccessError.changed(url.lastPathComponent)
                }
                try TeachingCloudFileAccess.write(data, to: url, expectedDigest: expectedDigest,
                                                  requiresExistingFile: true)
                return TeachingCloudFileAccess.digest(data)
            }
            result = saved
            return saved
        }
    }
}

private struct LessonAutosaveOutput: @unchecked Sendable {
    let document: TeachingMarkdownLabDocument
    let session: TeachingMarkdownLabStorage.LessonPlanEditSession?
    let digest: String?
}

// 上课与教案的空闲自动保存快照：文档解析、暂存写入与协调写盘全部在后台完成，
// 主线程只负责提交当前正文快照和应用结果。
private nonisolated final class LessonAutosaveJob: @unchecked Sendable {
    let source: String
    let documentURL: URL
    let expectedDigest: String?
    let lessonDocument: TeachingMarkdownLabDocument
    let isLessonPlanMother: Bool
    let session: TeachingMarkdownLabStorage.LessonPlanEditSession?
    let startedAt = ProcessInfo.processInfo.systemUptime * 1000
    private let lock = NSLock()
    private var output: Result<LessonAutosaveOutput, Error>?

    init(
        source: String,
        documentURL: URL,
        expectedDigest: String?,
        lessonDocument: TeachingMarkdownLabDocument,
        isLessonPlanMother: Bool,
        session: TeachingMarkdownLabStorage.LessonPlanEditSession?
    ) {
        self.source = source
        self.documentURL = documentURL
        self.expectedDigest = expectedDigest
        self.lessonDocument = lessonDocument
        self.isLessonPlanMother = isLessonPlanMother
        self.session = session
    }

    func writeOnce() -> Result<LessonAutosaveOutput, Error> {
        lock.withLock {
            if let output { return output }
            let saved = Result { () throws -> LessonAutosaveOutput in
                let updated = try lessonDocument.storingEditorText(source)
                let data = Data(updated.source.utf8)
                if isLessonPlanMother, var session {
                    try TeachingMarkdownLabStorage.saveStagedLessonPlan(data, session: &session)
                    return LessonAutosaveOutput(document: updated, session: session, digest: nil)
                }
                let scoped = documentURL.startAccessingSecurityScopedResource()
                defer { if scoped { documentURL.stopAccessingSecurityScopedResource() } }
                let current = try TeachingCloudFileAccess.read(documentURL)
                guard TeachingCloudFileAccess.digest(current) == expectedDigest else {
                    throw TeachingCloudFileAccess.AccessError.changed(documentURL.lastPathComponent)
                }
                try TeachingMarkdownLabStorage.writeAssignedIDs(data, replacing: current, in: documentURL)
                return LessonAutosaveOutput(
                    document: updated, session: session, digest: TeachingCloudFileAccess.digest(data)
                )
            }
            output = saved
            return saved
        }
    }
}

struct TeachingMarkdownImagePolicy {
    let document: TeachingMarkdownLabDocument?
    let documentURL: URL
    let onRejected: () -> Void

    func allows(in source: String, replacing range: NSRange, with pastedText: String? = nil) -> Bool {
        guard document?.permitsImageInsertion(in: source, replacing: range, with: pastedText) == true else {
            onRejected()
            return false
        }
        return true
    }
}

private struct TeachingMarkdownImagePolicyKey: EnvironmentKey {
    static let defaultValue: TeachingMarkdownImagePolicy? = nil
}

extension EnvironmentValues {
    var teachingMarkdownImagePolicy: TeachingMarkdownImagePolicy? {
        get { self[TeachingMarkdownImagePolicyKey.self] }
        set { self[TeachingMarkdownImagePolicyKey.self] = newValue }
    }
}

struct MarkdownCourseAppearance: Codable, Hashable {
    var colorScheme: NodeMarkdownPreferredScheme
    var background: MarkdownColorRecord?
}

struct MarkdownCourseAppearancePreferences: DynamicProperty {
    @ObservedObject private var settings = MarkdownEditorSettingsCenter.shared

    var binding: Binding<MarkdownCourseAppearance> {
        Binding {
            settings.lessonPresets.active.appearance
        } set: { appearance in
            settings.updateLessonAppearance(appearance)
        }
    }
}

struct MarkdownEditorView: View {
    struct SourceEdit: Identifiable {
        let id = UUID()
        let apply: (String) throws -> String
        let onError: (Error) -> Void
        var afterSave: ((String) throws -> Void)? = nil
        var reloadAfterSave = false
    }

    let fileURL: URL
    private let isDocumentWindow: Bool
    private let isEmbedded: Bool
    private let isLessonLab: Bool
    private let allowsClassroomMotherDeletion: Bool
    private let deletesLessonPackageOnHeadingRemoval: Bool
    private let courseAppearance: Binding<MarkdownCourseAppearance>?
    private let lessonTrailingActions: ((Bool, MarkdownTextKit2CommitBridge) -> AnyView)?
    private let lessonUpdateContext: TeachingMarkdownLabStorage.ClassroomUpdateContext?
    private let lessonUpdateRefresh: Int
    private enum LessonUpdateIndicatorState: Equatable {
        case none
        case dirtyOnly
        case newOnly
        case both

        var hasPending: Bool { self != .none }

        var pulseColor: Color? {
            switch self {
            case .none: return nil
            case .dirtyOnly: return Color(red: 0.38, green: 0.57, blue: 0.78)
            case .newOnly: return Color(red: 0.78, green: 0.66, blue: 0.34)
            case .both: return Color(red: 0.40, green: 0.65, blue: 0.50)
            }
        }
    }

    @State private var lessonUpdateState: LessonUpdateIndicatorState = .none
    private let onSaveLessonPackages: (() -> Void)?
    @AppStorage(MarkdownShortcutDefaults.save) private var markdownSaveShortcut = "s"
    private var usesFloatingLightToolbar: Bool {
        AppBackgroundSettingsStore.load().designStyle == .floatingLight
    }
    private var isLessonPlanMother: Bool { isLessonLab && !deletesLessonPackageOnHeadingRemoval }
    @State private var lessonPlanOpenID = UUID()
    private var usesLessonControls: Bool { courseAppearance != nil || isLessonLab }
    private var courseAppearancePreferences = MarkdownCourseAppearancePreferences()

    private var effectiveCourseAppearance: Binding<MarkdownCourseAppearance>? {
        isLessonPlanMother ? courseAppearancePreferences.binding : courseAppearance
    }
    private var courseColorScheme: NodeMarkdownPreferredScheme? { effectiveCourseAppearance?.wrappedValue.colorScheme }
    private var courseBackground: MarkdownColorRecord? { effectiveCourseAppearance?.wrappedValue.background }
    private var documentSettingsTitle: String { effectiveCourseAppearance == nil ? "文档样式" : "文档设置" }
    private let sourceEdit: SourceEdit?
    @State private var lessonDocument: TeachingMarkdownLabDocument?
    private static let renderModeDefaultsKey = "MarkdownEditor.lastRenderMode"
    private static let courseRenderModeDefaultsKey = "TeachingMarkdown.courseRenderMode"

    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var markdownSource = MarkdownEditorSource()
    @State private var lastSavedSource = MarkdownEditorSource()
    @State private var immersiveImageCleanup: Task<Void, Never>?

    private var markdownText: String { markdownSource.text }
    @State private var markdownDiskDigest: String?
    @State private var cloudFileError = ""
    @State private var saveState: MarkdownSaveState = .clean
    @State private var ordinarySave: OrdinaryMarkdownSave?
    @State private var lessonSave: LessonAutosaveJob?
    @State private var pendingAutoSaveWorkItem: DispatchWorkItem?
    @State private var lastKnownFileModificationDate: Date?
    @State private var showExternalChangeDialog = false
    @State private var pendingSaveAfterExternalChangeChoice = false
    @State private var pendingLessonPackageUpdate = false

    @State private var renderMode: MarkdownRenderMode = .dual
    @State private var lessonInkTool: TeachingAnnotationTool?
    @State private var showsLessonWhiteboard = false
    @State private var lessonInkClearToken = 0
    @State private var editorViewportWidth: CGFloat = 0
    @AppStorage(TeachingAnnotationInk.colorKey) private var lessonInkColor = Data()
    @AppStorage(TeachingAnnotationInk.widthKey) private var lessonInkWidth = TeachingAnnotationInk.defaultWidth
    @Environment(\.colorScheme) private var currentColorScheme
    @State private var localPreferredScheme: ColorScheme?
    private var preferredScheme: ColorScheme? {
        courseColorScheme == nil ? localPreferredScheme : courseColorScheme?.colorScheme
    }
    private var effectiveColorScheme: ColorScheme? {
        if let bg = courseBackground {
            let luminance = 0.299 * bg.red + 0.587 * bg.green + 0.114 * bg.blue
            return luminance >= 0.5 ? .light : .dark
        }
        return preferredScheme
    }

    @State private var searchText = ""
    @State private var committedSearchText = ""
    @State private var showSearchPopover = false
    @State private var searchResults: [MarkdownSearchResult] = []
    @State private var activeSearchResultIndex: Int?
    @State private var pendingSearchResultsWorkItem: DispatchWorkItem?

    @State private var showTOCPopover = false
    @AppStorage("MarkdownEditor.tocMaxLevel") private var tocMaxLevel = 3

    @State private var targetUTF16Offset: Int?

    @State private var showStyleSheet = false
    @State private var showQuickInputSheet = false
    @State private var showExportActionDialog = false
    @State private var pendingExportFormat: MarkdownExportFormat = .pdf
    @State private var showScaledPDFSheet = false
    @AppStorage("markdownScaledPDFMultiplier") private var scaledPDFMultiplier = 1.0
    #if os(iOS)
    @State private var documentStyleRefreshToken = 0
    #endif
    private struct PendingMotherH3Delete {
        let previousSource: MarkdownEditorSource
        let cleanedDocument: TeachingMarkdownLabDocument
        let removedSourceIDs: Set<UUID>
    }

    @State private var protectedH3ToastMessage: String?
    @State private var showsImageInsertionNotice = false
    @State private var imageInsertionNoticeTask: Task<Void, Never>?
    @State private var protectedH3ToastTask: Task<Void, Never>?
    @State private var protectedEmptyAlert: ProtectedEmptyAlertContext?

    private struct ProtectedEmptyAlertContext: Identifiable {
        let id = UUID()
        let nodeKind: String
        let row: Int
        let enteredBody: String
        let resolve: (String) -> Void
    }
    private struct ClassroomMotherDeletion {
        let url: URL
        let id: UUID
        let title: String
        let baseline: String
    }

    @State private var classroomMotherDeletion: ClassroomMotherDeletion?
    @State private var confirmsClassroomMotherDeletion = false
    @State private var menuH3Deletion: (title: String, pending: PendingMotherH3Delete)?
    @State private var confirmsMenuH3Deletion = false
    @State private var pendingMotherH3Delete: PendingMotherH3Delete?
    @State private var pendingMotherH3DeleteTask: Task<Void, Never>?
    @State private var lessonPlanEditSession: TeachingMarkdownLabStorage.LessonPlanEditSession?
    @State private var searchGeneration = 0
    @State private var syntaxHeadings: [MarkdownHeading] = []
    @State private var outlineSource: MarkdownEditorSource?
    @StateObject private var textKit2CommitBridge: MarkdownTextKit2CommitBridge
    #if os(macOS)
    @StateObject private var viewportBridge: MarkdownDualScrollSyncBridge
    #endif
    @ObservedObject private var screenCastAnnotationHub = ScreenCastAnnotationHub.shared
    @State private var pendingScreenCastPublishTask: Task<Void, Never>?

    @ObservedObject private var settingsCenter = MarkdownEditorSettingsCenter.shared
    @ObservedObject private var fontCatalog = MarkdownFontCatalog.shared

    init(
        fileURL: URL,
        openRequestedAt: TimeInterval? = nil,
        isDocumentWindow: Bool = false,
        isEmbedded: Bool = false,
        sourceEdit: SourceEdit? = nil,
        isLessonLab: Bool = false,
        deletesLessonPackageOnHeadingRemoval: Bool = false,
        allowsClassroomMotherDeletion: Bool = false,
        courseAppearance: Binding<MarkdownCourseAppearance>? = nil,
        onSaveLessonPackages: (() -> Void)? = nil,
        lessonUpdateContext: TeachingMarkdownLabStorage.ClassroomUpdateContext? = nil,
        lessonUpdateRefresh: Int = 0,
        lessonTrailingActions: ((Bool, MarkdownTextKit2CommitBridge) -> AnyView)? = nil
    ) {
        self.fileURL = fileURL
        self.isDocumentWindow = isDocumentWindow
        self.isEmbedded = isEmbedded
        self.sourceEdit = sourceEdit
        self.isLessonLab = isLessonLab
        self.deletesLessonPackageOnHeadingRemoval = deletesLessonPackageOnHeadingRemoval
        self.allowsClassroomMotherDeletion = isLessonLab && deletesLessonPackageOnHeadingRemoval && allowsClassroomMotherDeletion
        self.courseAppearance = courseAppearance
        self.lessonTrailingActions = lessonTrailingActions
        self.lessonUpdateContext = lessonUpdateContext
        self.lessonUpdateRefresh = lessonUpdateRefresh
        self.onSaveLessonPackages = onSaveLessonPackages
        _textKit2CommitBridge = StateObject(wrappedValue: Self.makeCommitBridge(fileURL: fileURL, requestedAt: openRequestedAt))
        let mode: MarkdownRenderMode = isLessonLab && !deletesLessonPackageOnHeadingRemoval
            ? .immersive : Self.restoredRenderMode(isCourse: courseAppearance != nil)
        _renderMode = State(initialValue: mode)
        #if os(macOS)
        _viewportBridge = StateObject(wrappedValue: MarkdownDualScrollSyncBridge(syncsPanes: mode == .dual))
        #endif
    }

    private var imageInsertionPolicy: TeachingMarkdownImagePolicy? {
        guard isLessonLab else { return nil }
        return TeachingMarkdownImagePolicy(document: lessonDocument, documentURL: fileURL) {
            imageInsertionNoticeTask?.cancel()
            showsImageInsertionNotice = true
            imageInsertionNoticeTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                showsImageInsertionNotice = false
            }
        }
    }

    private var isLessonInkActive: Bool {
        lessonInkTool != nil || showsLessonWhiteboard
    }

    private var lessonInk: MarkdownLessonInk? {
        guard courseAppearance != nil else { return nil }
        let record = MarkdownColorRecord(color: TeachingAnnotationInk.color(from: lessonInkColor), semanticColor: nil)
        let rgb = [record.red, record.green, record.blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        let range = TeachingAnnotationInk.widthRange
        let width = lessonInkWidth.isFinite ? min(range.upperBound, max(range.lowerBound, lessonInkWidth))
            : TeachingAnnotationInk.defaultWidth
        return MarkdownLessonInk(
            tool: lessonInkTool, whiteboard: showsLessonWhiteboard, clearToken: lessonInkClearToken,
            color: "rgb(\(rgb[0]),\(rgb[1]),\(rgb[2]))", width: width
        )
    }

    private static let lessonInkPresetColors: [(name: String, hex: UInt32)] = [
        ("红色", 0xE53935), ("黑色", 0x1A1A1A), ("蓝色", 0x1E88E5), ("绿色", 0x2E7D32),
        ("橙色", 0xFB8C00), ("紫色", 0x8E24AA), ("品红", 0xD81B60), ("青色", 0x00897B),
        ("深蓝", 0x283593), ("棕色", 0x6D4C41), ("灰色", 0x616161), ("白色", 0xFFFFFF)
    ]

    private var floatingClassroomToolbar: Bool { courseAppearance != nil && !isLessonPlanMother && usesFloatingLightToolbar }
    private var floatingLessonDocumentToolbar: Bool { effectiveCourseAppearance != nil && usesFloatingLightToolbar }

    private struct LessonUpdateCheck: Equatable {
        let source: MarkdownEditorSource
        let storedSource: String?
        let context: TeachingMarkdownLabStorage.ClassroomUpdateContext?
        let explicitRefresh: Int
    }

    private var lessonUpdateCheck: LessonUpdateCheck? {
        guard lessonUpdateContext != nil else { return nil }
        return LessonUpdateCheck(
            source: markdownSource, storedSource: lessonDocument?.source, context: lessonUpdateContext,
            explicitRefresh: lessonUpdateRefresh
        )
    }

    private var lessonInkToolbar: some View {
        let currentInkColor = TeachingAnnotationInk.color(from: lessonInkColor)
        return HStack(spacing: 8) {
            HStack(spacing: floatingClassroomToolbar ? 2 : 6) {
                Button {
                    toggleLessonInkTool(.pen)
                } label: {
                    Label("批注", systemImage: "pencil.tip").markdownLessonInkLabel(compact: floatingClassroomToolbar)
                }
                .foregroundStyle(lessonInkTool == .pen ? Color.accentColor : Color.primary)
                .markdownLessonIconColor(lessonInkTool == .pen ? .accentColor : nil)
                .help("批注")

                Menu {
                    ForEach(Self.lessonInkPresetColors, id: \.hex) { item in
                        Button {
                            lessonInkColor = TeachingAnnotationInk.encode(markdownHexColor(item.hex))
                        } label: {
                            Label {
                                Text(item.name)
                            } icon: {
                                Image(systemName: "circle.fill")
                                    .foregroundStyle(markdownHexColor(item.hex))
                            }
                        }
                    }
                } label: {
                    if floatingClassroomToolbar {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(currentInkColor)
                            .markdownLessonMenuLabel(compact: true)
                    } else {
                        Circle()
                            .fill(currentInkColor)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.24), lineWidth: 1))
                            .frame(width: 14, height: 14)
                            .teachingToolbarHitTarget()
                    }
                }
                .accessibilityLabel("笔迹颜色")
                .tint(floatingClassroomToolbar ? currentInkColor : nil)
                .help("笔迹颜色（12色）")

                Menu {
                    ForEach([1, 2, 3, 4, 6, 8, 12, 16], id: \.self) { width in
                        Button {
                            lessonInkWidth = Double(width)
                        } label: {
                            if lessonInkWidth == Double(width) {
                                Label("\(width) 点", systemImage: "checkmark")
                            } else {
                                Text("\(width) 点")
                            }
                        }
                    }
                } label: {
                    Label("笔迹粗细", systemImage: "lineweight")
                        .markdownLessonMenuLabel(compact: floatingClassroomToolbar, annotation: true)
                }
                .help("笔迹粗细")

                Button {
                    toggleLessonInkTool(.eraser)
                } label: {
                    Label("橡皮", systemImage: "eraser").markdownLessonInkLabel(compact: floatingClassroomToolbar)
                }
                .foregroundStyle(lessonInkTool == .eraser ? Color.accentColor : Color.primary)
                .markdownLessonIconColor(lessonInkTool == .eraser ? .accentColor : nil)
                .help("橡皮")

                Button {
                    lessonInkClearToken += 1
                } label: {
                    Label("清除批注", systemImage: "trash").markdownLessonInkLabel(compact: floatingClassroomToolbar)
                }
                .help("清除批注")

                Button {
                    if showsLessonWhiteboard {
                        stopLessonInk()
                    } else {
                        selectRenderMode(.immersive)
                        showsLessonWhiteboard = true
                        lessonInkTool = .pen
                    }
                } label: {
                    Label(showsLessonWhiteboard ? "关闭白板" : "白板", systemImage: "rectangle.and.pencil.and.ellipsis")
                        .markdownLessonInkLabel(compact: floatingClassroomToolbar)
                }
                .foregroundStyle(showsLessonWhiteboard ? Color.accentColor : Color.primary)
                .markdownLessonIconColor(showsLessonWhiteboard ? .accentColor : nil)
                .help(showsLessonWhiteboard ? "关闭白板" : "白板")
            }
            .labelStyle(.iconOnly)
            .markdownLessonToolbarButtons(compact: floatingClassroomToolbar, annotation: true)
            .menuStyle(.borderlessButton)
            .markdownLessonMenuIndicators(compact: floatingClassroomToolbar)
            .focusEffectDisabled()
            .markdownToolbarGroup(floatingClassroomToolbar ? .blue : .purple, enabled: usesFloatingLightToolbar,
                                  compact: floatingClassroomToolbar)

            if !floatingClassroomToolbar { Spacer(minLength: 12) }

            if let lessonTrailingActions {
                lessonTrailingActions(lessonUpdateState.hasPending, textKit2CommitBridge)
                    .labelStyle(.iconOnly)
                    .markdownToolbarGroup(
                        floatingClassroomToolbar ? .blue : .teal,
                        enabled: usesFloatingLightToolbar,
                        compact: floatingClassroomToolbar,
                        pulseColor: lessonUpdateState.pulseColor
                    )
            }
        }
        .padding(.horizontal, floatingClassroomToolbar ? 0 : 10)
        .padding(.vertical, floatingClassroomToolbar ? 0 : 6)
    }

    private func toggleLessonInkTool(_ tool: TeachingAnnotationTool) {
        if lessonInkTool == tool {
            lessonInkTool = nil
        } else {
            selectRenderMode(.immersive)
            lessonInkTool = tool
        }
    }

    private func stopLessonInk() {
        lessonInkTool = nil
        showsLessonWhiteboard = false
    }

    private var immersiveEditor: some View {
        #if os(macOS)
        let epoch = viewportBridge.modeEpoch
        let initialLine = viewportBridge.sourceLine ?? 0
        let onScroll: (Int) -> Void = { viewportBridge.publish(source: .web, sourceLine: $0, epoch: epoch) }
        #else
        let initialLine = 0
        let onScroll: (Int) -> Void = { _ in }
        #endif
        return ImmersiveMarkdownEditor(
            source: $markdownSource, targetOffset: $targetUTF16Offset,
            quickInputSettings: quickInputSettings, style: documentStyle,
            colorScheme: preferredScheme ?? currentColorScheme,
            activeSearchRange: activeSearchRange, commitBridge: textKit2CommitBridge,
            documentURL: fileURL, initialLine: initialLine,
            lessonInk: lessonInk, onLessonInkEscape: stopLessonInk,
            isLessonLab: isLessonLab,
            isLessonPlanMother: isLessonPlanMother,
            lessonPlanOpenID: isLessonPlanMother ? lessonPlanOpenID : nil,
            lessonPlanSourceReady: !isLessonPlanMother || lessonDocument != nil,
            lessonDocument: isLessonLab ? lessonDocument : nil,
            onProtectedH3EditBlocked: showProtectedH3EditBlockedToast,
            onProtectedKPDeleteBlocked: showProtectedKPDeleteBlockedToast,
            onProtectedEmptyBlocked: { nodeKind, row, enteredBody, resolve in
                protectedEmptyAlert = ProtectedEmptyAlertContext(
                    nodeKind: nodeKind, row: row, enteredBody: enteredBody, resolve: resolve
                )
            },
            onRequestPackageDelete: isLessonLab ? { requestMenuH3Deletion(at: $0) } : nil,
            onRequestMotherDeleteLine: allowsClassroomMotherDeletion ? { requestClassroomMotherDeletion(at: $0) } : nil,
            onScroll: onScroll
        )
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { editorViewportWidth = $0 }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let pending = pendingMotherH3Delete {
                    HStack(spacing: 12) {
                        Text("H3包将被删除")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                        Button("取消") {
                            cancelPendingMotherH3Delete()
                        }
                        .buttonStyle(.borderless)
                        Button("确认删除", role: .destructive) {
                            confirmPendingMotherH3Delete(pending)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let message = protectedH3ToastMessage {
                    Text(message)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        .onTapGesture {
                            protectedH3ToastTask?.cancel()
                            withAnimation(.easeIn(duration: 0.15)) {
                                protectedH3ToastMessage = nil
                            }
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 12)
        }
        .alert(
            protectedEmptyAlert?.nodeKind == "kp" ? "知识点行内容不能为空" : "H3 题目内容不能为空",
            isPresented: Binding(
                get: { protectedEmptyAlert != nil },
                set: { if !$0 { protectedEmptyAlert = nil } }
            ),
            presenting: protectedEmptyAlert
        ) { context in
            Button("继续编辑") {
                protectedEmptyAlert = nil
                context.resolve("keep")
            }
            if !context.enteredBody.isEmpty {
                Button("恢复原文字") {
                    protectedEmptyAlert = nil
                    context.resolve("restore")
                }
            }
        } message: { context in
            Text(context.nodeKind == "kp"
                 ? "带有知识点层级的行受保护且不能为空。请继续输入内容，或恢复焦点进入前的原文字。"
                 : "已登记的 H3 题目节点受保护且不能为空。请继续输入内容，或恢复焦点进入前的原文字。")
        }
    }

    private static func makeCommitBridge(fileURL: URL, requestedAt: TimeInterval?) -> MarkdownTextKit2CommitBridge {
        let bridge = MarkdownTextKit2CommitBridge(fileURL: fileURL)
        #if os(macOS)
        if MarkdownInteractionTrace.enabled {
            bridge.interactionTrace = MarkdownInteractionTrace(requestedAt: requestedAt ?? MarkdownInteractionTrace.now)
        }
        #endif
        return bridge
    }

    var body: some View {
        editorContent
            .alert("从当前文档删除 H3 包？", isPresented: $confirmsMenuH3Deletion,
                   presenting: menuH3Deletion) { target in
                Button("取消", role: .cancel) { menuH3Deletion = nil }
                Button("确认删除", role: .destructive) {
                    menuH3Deletion = nil
                    textKit2CommitBridge.commitPendingText()
                    guard markdownSource == target.pending.previousSource else {
                        cloudFileError = "文档已变化，请重新选择要删除的 H3 包。"
                        return
                    }
                    confirmPendingMotherH3Delete(target.pending)
                }
            } message: { target in
                Text("将从「\(documentTitle)」删除「\(target.title)」整包。")
            }
            .alert("删除母本中的 H3 包？", isPresented: $confirmsClassroomMotherDeletion,
                   presenting: classroomMotherDeletion) { target in
                Button("取消", role: .cancel) { classroomMotherDeletion = nil }
                Button("删除母本", role: .destructive) {
                    classroomMotherDeletion = nil
                    deleteClassroomMother(target)
                }
            } message: { target in
                Text("将从「\(target.url.deletingPathExtension().lastPathComponent)」删除「\(target.title)」整包。")
            }
    }

    private var editorContent: some View {
        Group {
            ZStack(alignment: .topTrailing) {
                switch renderMode {
                case .dual:
                    MarkdownDualRenderModeView(
                        markdownSource: $markdownSource,
                        targetUTF16Offset: $targetUTF16Offset,
                        preferredScheme: preferredScheme,
                        workingDirectoryURL: fileURL.deletingLastPathComponent(),
                        documentStyle: documentStyle,
                        quickInputSettings: quickInputSettings,
                        searchQuery: searchQuery,
                        activeSearchRange: activeSearchRange,
                        commitBridge: textKit2CommitBridge
                    )
                case .instant:
                    MarkdownInstantRenderModeView(
                        markdownSource: $markdownSource,
                        targetUTF16Offset: $targetUTF16Offset,
                        preferredScheme: preferredScheme,
                        workingDirectoryURL: fileURL.deletingLastPathComponent(),
                        documentStyle: documentStyle,
                        quickInputSettings: quickInputSettings,
                        searchQuery: searchQuery,
                        activeSearchRange: activeSearchRange,
                        commitBridge: textKit2CommitBridge
                    )
                case .source:
                    MarkdownSourceModeView(
                        markdownSource: $markdownSource,
                        targetUTF16Offset: $targetUTF16Offset,
                        preferredScheme: preferredScheme,
                        workingDirectoryURL: fileURL.deletingLastPathComponent(),
                        documentStyle: documentStyle,
                        quickInputSettings: quickInputSettings,
                        searchQuery: searchQuery,
                        activeSearchRange: activeSearchRange,
                        commitBridge: textKit2CommitBridge
                    )
                case .textKit2Plain:
                    MarkdownTextKit2PlainModeView(
                        markdownSource: $markdownSource,
                        targetUTF16Offset: $targetUTF16Offset,
                        preferredScheme: preferredScheme,
                        workingDirectoryURL: fileURL.deletingLastPathComponent(),
                        documentStyle: documentStyle,
                        quickInputSettings: quickInputSettings,
                        searchQuery: searchQuery,
                        activeSearchRange: activeSearchRange,
                        commitBridge: textKit2CommitBridge
                    )
                case .immersive:
                    immersiveEditor
                case .web:
                    MarkdownWebRenderModeView(
                        markdownText: markdownText,
                        preferredScheme: preferredScheme,
                        documentStyle: documentStyle,
                        workingDirectoryURL: fileURL.deletingLastPathComponent(),
                        insertionBridge: lessonTrailingActions == nil ? nil : textKit2CommitBridge
                    )
                }

                if shouldShowSearchFloatingPanel {
                    MarkdownSearchFloatingPanelView(
                        query: searchQuery,
                        results: searchResults,
                        activeIndex: activeSearchResultIndex,
                        onSelect: { index in
                            selectSearchResult(at: index)
                        },
                        onClose: {
                            clearSearchState()
                            showSearchPopover = false
                        }
                    )
                    .padding(.trailing, 10)
                    .padding(.top, 10)
                }
                ScreenCastStrokeOverlay(strokes: screenCastAnnotationHub.strokes)
            }
            #if os(macOS)
            .id(renderMode)
            .environment(\.markdownViewportBridge, viewportBridge)
            #else
            .id("markdown-display-\(renderMode.rawValue)-\(documentStyleRefreshToken)")
            #endif
        }
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(courseBackground.map { AnyShapeStyle($0.styleColor.0) } ?? AnyShapeStyle(BackgroundStyle()))
        }
        .overlay(alignment: .top) {
            if showsImageInsertionNotice {
                Text("请在已有 UUID 的 H3 包正文内插入图片。")
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: effectiveCourseAppearance == nil ? 14 : 0))
        .padding([.horizontal, .bottom], effectiveCourseAppearance == nil ? 7 : 0)
        .safeAreaInset(edge: .top, spacing: 0) {
            if usesInlineClassroomToolbar {
                ScrollView(.horizontal) {
                    floatingLessonToolbarRow
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .background(.bar)
            } else if courseAppearance != nil && !isLessonPlanMother && !floatingClassroomToolbar {
                lessonInkToolbar
            }
        }
        .background { editorBackdrop.ignoresSafeArea(.all) }
        .navigationTitle(documentTitle)
        #if os(macOS)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbarColorScheme(effectiveColorScheme, for: .windowToolbar)
        #endif
        .toolbar { editorToolbar }
        .preferredColorScheme(effectiveColorScheme)
        .environment(\.teachingMarkdownImagePolicy, imageInsertionPolicy)
        .task { loadFile() }
        .task(id: lessonUpdateCheck) {
            guard let context = lessonUpdateContext else { return }
            let source = markdownText
            let document = lessonDocument
            do {
                try await Task.sleep(for: .milliseconds(180))
                let updateStart = ImmersiveEditDiagnostics.uptimeMs()
                let candidates = try await Task.detached(priority: .utility) {
                    guard let draft = try document?.storingEditorText(source) else {
                        return (linked: false, unlinked: false)
                    }
                    return TeachingMarkdownLabDocument.Update.pendingKinds(in: draft, baseline: context.baseline)
                }.value
                if isLessonLab {
                    ImmersiveEditDiagnostics.shared.recordSwift(
                        "swiftLessonUpdateCheck", ms: ImmersiveEditDiagnostics.uptimeMs() - updateStart,
                        detail: "len=\(source.utf16.count)"
                    )
                }
                try Task.checkCancellation()
                switch (candidates.linked, candidates.unlinked) {
                case (true, true): lessonUpdateState = .both
                case (true, false): lessonUpdateState = .dirtyOnly
                case (false, true): lessonUpdateState = .newOnly
                case (false, false): lessonUpdateState = .none
                }
            } catch {
                if !Task.isCancelled { lessonUpdateState = .none }
            }
        }
        .task { fontCatalog.prewarmIfNeeded() }
        .onChange(of: sourceEdit?.id) { _, _ in
            guard let sourceEdit else { return }
            do {
                guard markdownDiskDigest != nil, !isLessonLab || lessonDocument != nil else {
                    throw CocoaError(.fileReadUnknown)
                }
                textKit2CommitBridge.commitPendingText()
                if let lessonDocument {
                    let prepared = try lessonDocument.storingEditorText(markdownText)
                    let updated = try TeachingMarkdownLabDocument(source: sourceEdit.apply(prepared.source))
                    self.lessonDocument = updated
                    markdownSource.text = updated.editorText
                } else {
                    markdownSource.text = try sourceEdit.apply(markdownText)
                }
                saveFile()
                guard saveState == .clean else {
                    throw NSError(domain: "MarkdownEditor", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: cloudFileError.isEmpty ? "随堂笔记尚未保存。" : cloudFileError
                    ])
                }
                try sourceEdit.afterSave?(markdownText)
                if sourceEdit.reloadAfterSave { loadFile() }
            } catch {
                sourceEdit.onError(error)
            }
        }
        .onDisappear {
            imageInsertionNoticeTask?.cancel()
            showsImageInsertionNotice = false
            pendingScreenCastPublishTask?.cancel()
            pendingScreenCastPublishTask = nil
            pendingSearchResultsWorkItem?.cancel()
            pendingSearchResultsWorkItem = nil
            pendingAutoSaveWorkItem?.cancel()
            pendingAutoSaveWorkItem = nil
            saveBeforeClosing()
            if isLessonPlanMother, let session = lessonPlanEditSession {
                lessonPlanEditSession = nil
                if saveState == .clean {
                    do {
                        try TeachingMarkdownLabStorage.commitLessonPlanEditSession(session)
                    } catch {
                        TeachingDebugLogStore.append(
                            "教案暂存提交失败（已保留备份）：\(error.localizedDescription)",
                            category: "LessonPlan.Staging", force: true
                        )
                    }
                } else if !session.hasStagedEdits {
                    TeachingMarkdownLabStorage.discardLessonPlanEditSession(session)
                }
            }
            if saveState == .clean, !textKit2CommitBridge.removedImmersiveImagePaths.isEmpty {
                scheduleImmersiveImageCleanup(previous: lastSavedSource.text, current: lastSavedSource.text)
            }
            if saveState == .clean, let cleanup = immersiveImageCleanup {
                let documentURL = fileURL
                let persistedSource = lastSavedSource.text
                Task { @MainActor in
                    await cleanup.value
                    guard (try? String(contentsOf: documentURL, encoding: .utf8)) == persistedSource else { return }
                    NodeMarkdownImageResourceManager.finalizeMarkdownImageStash(source: persistedSource, documentURL: documentURL)
                }
            }
            textKit2CommitBridge.interactionTrace?.finish()
        }
        .task(id: textKit2CommitBridge.sourceRevision) {
            let snapshot = markdownSource
            let source = snapshot.text
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let parseStart = ImmersiveEditDiagnostics.uptimeMs()
            let syntax = await Task.detached(priority: .utility) { NormalMarkdownSyntax.parse(source) }.value
            guard !Task.isCancelled, markdownSource == snapshot else { return }
            if isLessonLab {
                ImmersiveEditDiagnostics.shared.recordSwift(
                    "swiftOutlineParseWall", ms: ImmersiveEditDiagnostics.uptimeMs() - parseStart,
                    detail: "len=\(source.utf16.count) background=1"
                )
            }
            let applyStart = ImmersiveEditDiagnostics.uptimeMs()
            updateOutline(snapshot: snapshot, syntax: syntax)
            if isLessonLab {
                ImmersiveEditDiagnostics.shared.recordSwift(
                    "swiftUpdateOutline", ms: ImmersiveEditDiagnostics.uptimeMs() - applyStart,
                    detail: "len=\(source.utf16.count)"
                )
            }
        }
        .onChange(of: markdownSource) { previous, newSource in
            let diagStart = ImmersiveEditDiagnostics.uptimeMs()
            defer {
                if isLessonLab {
                    ImmersiveEditDiagnostics.shared.recordSwift(
                        "swiftSourceChange", ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart,
                        detail: "len=\(newSource.text.utf16.count)"
                    )
                }
            }
            if isLessonLab, let lessonDocument, lessonDocument.packages.contains(where: { $0.id != nil }),
               TeachingMarkdownLabDocument.possibleH3Count(in: newSource.text)
                < TeachingMarkdownLabDocument.possibleH3Count(in: previous.text),
               newSource.text != lessonDocument.editorText {
                do {
                    if let result = try lessonDocument.removingPackagesMissingHeadingWithSourceIDs(
                        from: previous.text,
                        editedText: newSource.text
                    ) {
                        pendingAutoSaveWorkItem?.cancel()
                        pendingAutoSaveWorkItem = nil
                        promptMotherH3Delete(
                            previous: previous,
                            cleaned: result.cleaned,
                            removedSourceIDs: result.removedSourceIDs
                        )
                        return
                    }
                    _ = try lessonDocument.storingEditorText(newSource.text)
                } catch let error as TeachingMarkdownLabDocument.DocumentError {
                    if case .protectedHeading = error {
                        markdownSource = previous
                        cloudFileError = error.localizedDescription
                        return
                    }
                } catch {
                    cloudFileError = error.localizedDescription
                }
            }
            textKit2CommitBridge.notePublishedSource()
            let profileStart = MarkdownEditorPerformanceProbe.start()
            if newSource != lastSavedSource {
                if saveState != .saving {
                    saveState = .dirty
                }
            } else if saveState != .saving {
                saveState = .clean
            }
            scheduleAutoSave()
            scheduleSearchResultsRebuild(delay: 0.22)
            scheduleScreenCastPublish(source: newSource.text)
            MarkdownEditorPerformanceProbe.end(
                "MarkdownEditorView.onChange(markdownText)",
                start: profileStart,
                details: MarkdownEditorPerformanceProbe.textDetails(newSource.text)
            )
        }
        .onChange(of: textKit2CommitBridge.revision) { _, _ in
            guard textKit2CommitBridge.hasPendingChanges else { return }
            if saveState != .saving {
                saveState = .dirty
            }
            scheduleAutoSave()
        }
        .onChange(of: showTOCPopover) { _, isVisible in
            textKit2CommitBridge.isOutlineVisible = isVisible
        }
        .onChange(of: renderMode) { _, newValue in
            textKit2CommitBridge.commitPendingText()
            guard !isLessonPlanMother else { return }
            let key = courseAppearance == nil ? Self.renderModeDefaultsKey : Self.courseRenderModeDefaultsKey
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
        }
        .onChange(of: settingsCenter.documentStyle) { _, _ in
            guard !isLessonLab else { return }
            #if os(iOS)
            if renderMode != .immersive { documentStyleRefreshToken &+= 1 }
            #endif
            scheduleScreenCastPublish(source: markdownText)
        }
        .onChange(of: settingsCenter.lessonDocumentStyle) { _, _ in
            guard isLessonLab else { return }
            #if os(iOS)
            if renderMode != .immersive { documentStyleRefreshToken &+= 1 }
            #endif
            scheduleScreenCastPublish(source: markdownText)
        }
        .onReceive(NotificationCenter.default.publisher(for: .screenCastRequestedKindsDidChange)) { _ in
            scheduleScreenCastPublish(source: markdownText)
        }
        .sheet(isPresented: $showStyleSheet) {
            MarkdownStyleSettingsSheet(
                isLessonLab: isLessonLab,
                fontOptions: fontCatalog.fontOptions,
                modeName: isLessonPlanMother ? "教案模式" : isLessonLab ? "上课模式" : "沉浸编辑"
            ) {
                showStyleSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    showQuickInputSheet = true
                }
            }
            .markdownAdaptiveSheetSize(width: 760, height: 700)
        }
        .sheet(isPresented: $showQuickInputSheet) {
            MarkdownQuickInputSettingsView(
                settings: quickInputSettingsBinding(presetIndex: isLessonLab ? settingsCenter.lessonPresets.selected : nil),
                onFinish: { showQuickInputSheet = false }
            )
            .markdownAdaptiveSheetSize(width: 520, height: 460)
        }
        .sheet(isPresented: $showScaledPDFSheet) {
            MarkdownScaledPDFExportSheet(multiplier: $scaledPDFMultiplier) { multiplier in
                exportScaledPDF(multiplier: multiplier)
            }
        }
        .confirmationDialog("选择导出方式", isPresented: $showExportActionDialog, titleVisibility: .visible) {
            Button("导出到微信") {
                exportToWeChat(format: pendingExportFormat)
            }
            Button("保存到文件") {
                exportToFiles(format: pendingExportFormat)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前格式：\(pendingExportFormat.rawValue)")
        }
        .safeAreaInset(edge: .bottom) {
            if !cloudFileError.isEmpty {
                Text(cloudFileError).font(.footnote).foregroundStyle(.red).textSelection(.enabled).padding(8)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingCloudFileChanged)) { notification in
            guard let path = notification.userInfo?["filePath"] as? String else { return }
            guard path == fileURL.standardizedFileURL.path else { return }
            if hasUnsavedChanges { cloudFileError = "iCloud 文件已变化，保留当前编辑；保存前将核对版本。" }
            else { loadFile() }
        }
        .alert("文件已在外部修改", isPresented: $showExternalChangeDialog) {
            Button("重新载入") {
                pendingSaveAfterExternalChangeChoice = false
                pendingLessonPackageUpdate = false
                loadFile()
            }
            Button("保留当前内容并覆盖") {
                let shouldSave = pendingSaveAfterExternalChangeChoice
                let shouldUpdate = pendingLessonPackageUpdate
                pendingSaveAfterExternalChangeChoice = false
                pendingLessonPackageUpdate = false
                refreshKnownModificationDate()
                if shouldSave {
                    saveFile(allowExternalOverwrite: true, updateLessonPackages: shouldUpdate)
                }
            }
            Button("取消", role: .cancel) {
                pendingSaveAfterExternalChangeChoice = false
                pendingLessonPackageUpdate = false
            }
        } message: {
            Text("磁盘上的文件比当前编辑器最后保存的版本更新。请选择重新载入，或用当前内容覆盖磁盘文件。")
        }
        #if os(macOS)
        .background {
            if !isDocumentWindow && !isEmbedded {
                WindowTitleSetter(title: "📝·Markdown·\(documentTitle)").frame(width: 0, height: 0)
            }
            if !isEmbedded {
                WindowAppearanceSetter(colorScheme: effectiveColorScheme).frame(width: 0, height: 0)
            }
        }
        #endif
    }

    private var documentTitle: String {
        let name = fileURL.deletingPathExtension().lastPathComponent
        if isLessonPlanMother { return "教案模式 · " + name }
        if isLessonLab {
            if name.hasPrefix("随堂笔记·") {
                return "上课·" + name.dropFirst("随堂笔记·".count)
            }
            if name.hasPrefix("随堂笔记-") {
                return "上课·" + name.dropFirst("随堂笔记-".count)
            }
        }
        return name
    }

    @ViewBuilder
    private var editorBackdrop: some View {
        if let bg = courseBackground {
            Color(red: bg.red, green: bg.green, blue: bg.blue)
        } else {
            let dark = (preferredScheme ?? currentColorScheme) == .dark
            LinearGradient(
                colors: dark
                    ? [markdownHexColor(0x193745), markdownHexColor(0x242B45), markdownHexColor(0x3B2945)]
                    : [markdownHexColor(0xD0F1F9), markdownHexColor(0xE1E5FF), markdownHexColor(0xF4D9EC)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        #if os(iOS)
        if !isEmbedded {
            ToolbarItem(placement: .cancellationAction) {
                if usesLessonControls {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel("返回")
                } else {
                    Button("返回") { dismiss() }
                }
            }
        }
        #endif
        if #available(macOS 26.0, iOS 26.0, *) {
            #if os(macOS)
            if isDocumentWindow {
                ToolbarItem(placement: .navigation) {
                    documentToolbarTitle
                }
                .sharedBackgroundVisibility(.hidden)
            }
            #endif
            if usesLessonControls {
                if !usesInlineClassroomToolbar {
                    ToolbarItem(placement: .primaryAction) {
                        lessonTopToolbar
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            } else if usesCompactToolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    searchButton
                    tocButton
                    compactDocumentMenu
                    saveButton
                }
            } else {
                #if os(macOS)
                ToolbarSpacer(.flexible, placement: .primaryAction)
                #endif
                ToolbarItem(placement: .primaryAction) {
                    glassToolbar
                }
                .sharedBackgroundVisibility(.hidden)
            }
        } else if usesLessonControls {
            if !usesInlineClassroomToolbar {
                ToolbarItem(placement: .primaryAction) {
                    lessonTopToolbar
                }
            }
        } else {
            ToolbarItemGroup(placement: .primaryAction) {
                searchButton.appGlassButtonStyle()
                if courseColorScheme == nil { colorSchemeButton.appGlassButtonStyle() }
                styleButton.appGlassButtonStyle()
                tocButton.appGlassButtonStyle()
                modeMenu.appGlassControlChrome()
                exportMenu.appGlassControlChrome(.prominent)
                saveButton.appGlassButtonStyle(.prominent)
            }
        }
    }

    private var usesInlineClassroomToolbar: Bool {
        usesCompactToolbar && courseAppearance != nil && !isLessonPlanMother
    }

    @ViewBuilder
    private var lessonTopToolbar: some View {
        if floatingClassroomToolbar {
            floatingLessonToolbarRow
        } else {
            lessonDocumentToolbar
        }
    }

    private var floatingLessonToolbarRow: some View {
        HStack(spacing: 8) {
            lessonInkToolbar
            lessonDocumentToolbar
        }
        .foregroundStyle(Color.primary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var lessonDocumentToolbar: some View {
        HStack(spacing: floatingLessonDocumentToolbar ? 2 : 4) {
            searchButton
            if usesCompactToolbar {
                tocButton
                compactDocumentMenu
            } else {
                if courseColorScheme == nil { colorSchemeButton }
                styleButton
                tocButton
                if !isLessonPlanMother { modeMenu }
                exportMenu
            }
            saveButton
                .foregroundStyle(saveState == .failed ? Color.red :
                    floatingLessonDocumentToolbar && saveState == .clean ? Color.secondary : Color.accentColor)
                .markdownLessonIconColor(saveState == .failed ? .red : saveState == .clean ? .gray : .accentColor)
                .opacity(floatingLessonDocumentToolbar && saveState == .clean ? 0.55 : 1)
                .background(floatingLessonDocumentToolbar
                    ? (saveState == .clean ? Color.secondary.opacity(0.1) : saveButtonTint)
                    : Color.clear, in: Circle())
        }
        .buttonStyle(MarkdownToolbarButtonStyle(compact: floatingLessonDocumentToolbar))
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .focusEffectDisabled()
        .markdownToolbarGroup(.blue, enabled: usesFloatingLightToolbar, compact: floatingLessonDocumentToolbar)
    }

    private var compactDocumentMenu: some View {
        Menu {
            if courseColorScheme == nil {
                Button("深浅切换", systemImage: colorSchemeIcon, action: toggleColorScheme)
            }
            Button(documentSettingsTitle, systemImage: "textformat") { showStyleSheet = true }
            if !isLessonPlanMother { modeMenu }
            exportMenu
        } label: {
            Image(systemName: "ellipsis")
                .markdownLessonMenuLabel(compact: floatingLessonDocumentToolbar)
        }
        .accessibilityLabel("文档操作")
    }

    private var usesCompactToolbar: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    private var documentToolbarTitle: some View {
        HStack(spacing: 9) {
            Image(systemName: "doc.text")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 28, height: 28)
                .background(
                    LinearGradient(colors: [markdownHexColor(0x1679BF), markdownHexColor(0x6450B9)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .accessibilityHidden(true)
            Text(documentTitle)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: 320, alignment: .leading)
        .help(documentTitle)
        .accessibilityAddTraits(.isHeader)
    }

    @available(macOS 26.0, iOS 26.0, *)
    private var glassToolbar: some View {
        GlassEffectContainer(spacing: 5) {
            HStack(spacing: 9) {
                HStack(spacing: 0) {
                    searchButton
                    if courseColorScheme == nil { colorSchemeButton }
                    styleButton
                    tocButton
                }
                .buttonStyle(MarkdownToolbarButtonStyle())
                .padding(2)
                .glassEffect(.regular, in: .capsule)

                HStack(spacing: 2) {
                    modeMenu
                    exportMenu
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 6)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)

                saveButton
                    .buttonStyle(MarkdownToolbarButtonStyle())
                    .padding(2)
                    .background(saveButtonTint, in: Circle())
            }
        }
        .controlSize(.regular)
    }

    private var saveButtonTint: Color {
        switch saveState {
        case .clean: markdownHexColor(0x428BDB).opacity(0.18)
        case .dirty, .saving: markdownHexColor(0x4187EB).opacity(0.44)
        case .failed: Color.red.opacity(0.35)
        }
    }

    private var colorSchemeIcon: String {
        (preferredScheme ?? currentColorScheme) == .dark ? "moon.stars" : "sun.max"
    }

    private func scheduleScreenCastPublish(source: String) {
        guard ScreenCastContentHub.shared.isRequested(.markdown) else {
            pendingScreenCastPublishTask?.cancel()
            pendingScreenCastPublishTask = nil
            return
        }
        let style = documentStyle
        let scheme = preferredScheme
        let title = fileURL.deletingPathExtension().lastPathComponent
        pendingScreenCastPublishTask?.cancel()
        pendingScreenCastPublishTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                ScreenCastContentHub.shared.publishMarkdown(
                    source: source,
                    style: style,
                    preferredScheme: scheme,
                    title: title,
                    baseURL: fileURL.deletingLastPathComponent()
                )
            }
        }
    }

    private static func restoredRenderMode(isCourse: Bool) -> MarkdownRenderMode {
        let allowed = isCourse ? MarkdownRenderMode.courseVisibleCases : MarkdownRenderMode.visibleCases
        let courseMode = isCourse ? UserDefaults.standard.string(forKey: courseRenderModeDefaultsKey) : nil
        guard let rawValue = courseMode ?? UserDefaults.standard.string(forKey: renderModeDefaultsKey),
              let mode = MarkdownRenderMode(rawValue: rawValue),
              allowed.contains(mode) else {
            return isCourse ? .immersive : .dual
        }
        return mode
    }

    private func requestClassroomMotherDeletion(at line: Int) {
        guard allowsClassroomMotherDeletion, let lessonDocument else { return }
        textKit2CommitBridge.commitPendingText()
        do {
            guard let link = try lessonDocument.linkedSource(atH3EditorLine: line, in: markdownText) else {
                cloudFileError = "这个 H3 包未关联母本。"
                return
            }
            let plans = try lessonUpdateContext?.plans ?? TeachingMarkdownLabStorage.lessonPlans()
            let exact = plans.filter { TeachingMarkdownLabStorage.sourcePath(for: $0) == link.path }
            let candidates = exact.isEmpty ? plans.filter { "教案/\($0.lastPathComponent)" == link.path } : exact
            let matches = try candidates.compactMap { url -> ClassroomMotherDeletion? in
                let master = try TeachingMarkdownLabStorage.readDocument(url)
                guard let package = master.packages.first(where: { $0.id == link.id && $0.source == nil }) else { return nil }
                return ClassroomMotherDeletion(url: url, id: link.id, title: package.title, baseline: master.source)
            }
            guard matches.count == 1, let target = matches.first else {
                throw TeachingMarkdownLabDocument.DocumentError.missingPackage(link.id)
            }
            classroomMotherDeletion = target
            confirmsClassroomMotherDeletion = true
        } catch {
            cloudFileError = error.localizedDescription
        }
    }

    private func deleteClassroomMother(_ target: ClassroomMotherDeletion) {
        do {
            let document = try TeachingMarkdownLabDocument(source: target.baseline)
            let updated = try document.removingPackage(id: target.id).source
            try TeachingMarkdownLabStorage.writeAssignedIDs(
                Data(updated.utf8), replacing: Data(target.baseline.utf8), in: target.url
            )
            NotificationCenter.default.post(
                name: .teachingCloudFileChanged, object: nil,
                userInfo: ["filePath": target.url.standardizedFileURL.path]
            )
            try TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(
                document: TeachingMarkdownLabDocument(source: updated), planURL: target.url
            )
        } catch {
            cloudFileError = error.localizedDescription
        }
    }

    // Resolve the visible line before editing so autosave never sees a missing registered heading.
    private func requestMenuH3Deletion(at line: Int) -> Bool {
        guard let lessonDocument, pendingMotherH3Delete == nil else { return true }
        do {
            let baseline = try lessonDocument.storingEditorText(markdownSource.text)
            guard let package = baseline.registeredPackage(atEditorLine: line),
                  let id = package.id else { return false }
            let cleaned = try TeachingMarkdownLabDocument(source: baseline.removingPackage(id: id).source)
            menuH3Deletion = (package.title, PendingMotherH3Delete(
                previousSource: markdownSource, cleanedDocument: cleaned,
                removedSourceIDs: package.source.map { [$0.id] } ?? []
            ))
            confirmsMenuH3Deletion = true
        } catch {
            cloudFileError = error.localizedDescription
        }
        return true
    }

    private func promptMotherH3Delete(
        previous: MarkdownEditorSource,
        cleaned: TeachingMarkdownLabDocument,
        removedSourceIDs: Set<UUID>
    ) {
        pendingMotherH3DeleteTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            pendingMotherH3Delete = PendingMotherH3Delete(
                previousSource: previous,
                cleanedDocument: cleaned,
                removedSourceIDs: removedSourceIDs
            )
        }
        pendingMotherH3DeleteTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                cancelPendingMotherH3Delete()
            }
        }
    }

    private func confirmPendingMotherH3Delete(_ pending: PendingMotherH3Delete) {
        pendingMotherH3DeleteTask?.cancel()
        pendingMotherH3DeleteTask = nil
        withAnimation(.easeIn(duration: 0.15)) {
            pendingMotherH3Delete = nil
        }
        lessonDocument = pending.cleanedDocument
        cloudFileError = ""
        markdownSource.text = pending.cleanedDocument.editorText
        saveFile()
        if deletesLessonPackageOnHeadingRemoval, !pending.removedSourceIDs.isEmpty {
            try? TeachingMarkdownLabStorage.markCompletionChecklistRowsIncomplete(
                sourceIDs: pending.removedSourceIDs,
                notebookURL: fileURL
            )
        }
    }

    private func cancelPendingMotherH3Delete() {
        pendingMotherH3DeleteTask?.cancel()
        pendingMotherH3DeleteTask = nil
        guard let pending = pendingMotherH3Delete else { return }
        withAnimation(.easeIn(duration: 0.15)) {
            pendingMotherH3Delete = nil
        }
        markdownSource = pending.previousSource
    }

    private func showProtectedH3EditBlockedToast(isDeletion: Bool) {
        showProtectedToast(isDeletion ? "已登记的 H3 题目受保护，无法删除或替换"
            : "选区包含受保护的 H3 题目节点，无法批量调整层级")
    }

    private func showProtectedKPDeleteBlockedToast() {
        showProtectedToast("带有知识点层级的行受保护，无法删除或替换（请先清除知识点层级）")
    }

    private func showProtectedToast(_ message: String) {
        protectedH3ToastTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            protectedH3ToastMessage = message
        }
        protectedH3ToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeIn(duration: 0.2)) {
                    protectedH3ToastMessage = nil
                }
            }
        }
    }

    private var baseDocumentStyle: MarkdownDocumentStyle {
        var style = settingsCenter.documentStyle(isLessonLab: isLessonLab)
        style.showsLessonHeadingBands = isLessonLab
        return style
    }

    private var exportDocumentStyle: MarkdownDocumentStyle {
        var style = baseDocumentStyle
        if effectiveCourseAppearance == nil { style.showsLevelPrefixes = false }
        style.courseColorScheme = courseColorScheme
        style.courseBackground = courseBackground
        return style
    }

    private var documentStyle: MarkdownDocumentStyle { exportDocumentStyle }

    private var quickInputSettings: MarkdownQuickInputSettings {
        isLessonLab ? (settingsCenter.lessonPresets.active.quickInput ?? .init()) : settingsCenter.quickInputSettings
    }

    private func quickInputSettingsBinding(presetIndex: Int?) -> Binding<MarkdownQuickInputSettings> {
        Binding(
            get: {
                guard let presetIndex else { return settingsCenter.quickInputSettings }
                return settingsCenter.lessonPresets[presetIndex].quickInput ?? .init()
            },
            set: { settingsCenter.updateQuickInputSettings($0, presetIndex: presetIndex) }
        )
    }

    private var tocDepthBinding: Binding<Int> {
        guard isLessonLab else { return $tocMaxLevel }
        let presetIndex = settingsCenter.lessonPresets.selected
        return Binding(
            get: { settingsCenter.lessonPresets[presetIndex].tocMaxLevel ?? 3 },
            set: { settingsCenter.updateLessonTOCDepth($0, presetIndex: presetIndex) }
        )
    }

    private var hasUnsavedChanges: Bool {
        ordinarySave != nil || lessonSave != nil || textKit2CommitBridge.hasPendingChanges || markdownSource != lastSavedSource
    }

    private var headings: [MarkdownHeading] {
        syntaxHeadings.filter { $0.level <= tocDepthBinding.wrappedValue }
    }

    private var searchButton: some View {
        Button {
            if showSearchPopover {
                showSearchPopover = false
            } else {
                showSearchPopover = true
            }
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .accessibilityLabel("搜索")
        .help("搜索")
        .keyboardShortcut("f", modifiers: .command)
        .popover(isPresented: $showSearchPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("搜索")
                    .font(.headline)
                TextField("输入关键词", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        performSearch()
                    }
                Text("共 \(searchResults.count) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button {
                        findPrevious()
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .markdownSearchButtonStyle(borderless: usesLessonControls)
                    .disabled(searchResults.isEmpty)
                    .help("上一个")
                    Button {
                        findNext()
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .markdownSearchButtonStyle(borderless: usesLessonControls)
                    .disabled(searchResults.isEmpty)
                    .help("下一个")
                    Spacer()
                    Button {
                        performSearch()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .keyboardShortcut(.return, modifiers: [])
                    .markdownSearchButtonStyle(borderless: usesLessonControls, prominent: true)
                    .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("搜索")
                }
            }
            .padding(12)
            .frame(width: 240)
        }
    }

    private var colorSchemeButton: some View {
        Button {
            toggleColorScheme()
        } label: {
            Image(systemName: colorSchemeIcon)
        }
        .accessibilityLabel("深浅切换")
        .help("深浅切换")
    }

    private var styleButton: some View {
        Button {
            showStyleSheet = true
        } label: {
            Image(systemName: "textformat")
        }
        .accessibilityLabel(documentSettingsTitle)
        .help(documentSettingsTitle)
    }

    private func updateOutline(snapshot: MarkdownEditorSource, syntax: NormalMarkdownSyntax.Snapshot) {
        outlineSource = snapshot
        let topLevelOffsets = Set(syntax.units.lazy.filter { $0.kind == .heading }.map { $0.range.location })
        syntaxHeadings = syntax.headings.map {
            MarkdownHeading(level: $0.level, title: $0.title, utf16Offset: $0.offset,
                            isTopLevel: topLevelOffsets.contains($0.offset))
        }
    }

    private var tocButton: some View {
        Button {
            textKit2CommitBridge.commitPendingText()
            let snapshot = markdownSource
            if outlineSource != snapshot {
                updateOutline(snapshot: snapshot, syntax: NormalMarkdownSyntax.parse(snapshot.text))
            }
            showTOCPopover = true
        } label: {
            Image(systemName: "list.bullet.indent")
        }
        .accessibilityLabel("TOC面板")
        .help("TOC面板")
        .popover(isPresented: $showTOCPopover, arrowEdge: .bottom) {
            outlinePanel
        }
    }

    private var outlinePanel: some View {
        let deleteMother: ((MarkdownHeading) -> Void)? = allowsClassroomMotherDeletion
            ? { heading in deleteMotherFromOutline(heading) } : nil
        let linkedHeadings = allowsClassroomMotherDeletion && outlineSource == markdownSource
            ? (try? lessonDocument?.linkedH3Headings(in: markdownText)) ?? [:] : [:]
        let text = markdownText as NSString
        let eligibleHeadings = headings.filter { heading in
            guard heading.level == 3, heading.isTopLevel, heading.utf16Offset < text.length else { return false }
            let start = text.lineRange(for: NSRange(location: heading.utf16Offset, length: 0)).location
            return linkedHeadings[start] != nil
        }
        let panel = MarkdownTOCPanelView(
            headings: headings,
            lessonStyle: usesLessonControls ? documentStyle : nil,
            maxLevel: tocDepthBinding,
            allowsReordering: !isLessonInkActive,
            onMove: { source, target in moveOutlineSection(source, relativeTo: target) },
            motherDeleteHeadingIDs: Set(eligibleHeadings.map(\.id)),
            onDeleteMother: deleteMother,
            onSelect: { selected in
                selectOutlineHeading(selected)
            }
        )
        return panel.frame(width: 280, height: 380).padding(12)
    }

    private func selectOutlineHeading(_ selected: MarkdownHeading) {
        let snapshot = markdownSource
        var destination = selected
        if outlineSource != snapshot {
            let previousMatches = syntaxHeadings.filter { $0.level == selected.level && $0.title == selected.title }
            updateOutline(snapshot: snapshot, syntax: NormalMarkdownSyntax.parse(snapshot.text))
            let currentMatches = syntaxHeadings.filter { $0.level == selected.level && $0.title == selected.title }
            guard previousMatches.count == currentMatches.count,
                  let index = previousMatches.firstIndex(of: selected) else { return }
            destination = currentMatches[index]
        }
        showTOCPopover = false
        targetUTF16Offset = destination.utf16Offset
    }

    private func deleteMotherFromOutline(_ heading: MarkdownHeading) {
        let source = markdownText as NSString
        guard outlineSource == markdownSource, heading.utf16Offset <= source.length else { return }
        let line = source.substring(to: heading.utf16Offset).components(separatedBy: "\n").count
        showTOCPopover = false
        requestClassroomMotherDeletion(at: line)
    }

    private func moveOutlineSection(_ source: MarkdownHeading, relativeTo target: MarkdownHeading) {
        textKit2CommitBridge.commitPendingText()
        guard outlineSource == markdownSource,
              source.isTopLevel, target.isTopLevel, source.level == target.level else { return }
        let text = markdownSource.text as NSString
        let from = text.lineRange(for: NSRange(location: source.utf16Offset, length: 0)).location
        let to = text.lineRange(for: NSRange(location: target.utf16Offset, length: 0)).location
        do {
            if isLessonLab, let lessonDocument {
                let baseline = try lessonDocument.storingEditorText(markdownSource.text)
                let moved = try baseline.movingSection(from: from, relativeTo: to, inEditorText: true)
                self.lessonDocument = moved
                markdownSource.text = moved.editorText
            } else {
                markdownSource.text = try TeachingMarkdownLabDocument.reorderingSections(
                    in: markdownSource.text, from: from, relativeTo: to
                )
            }
            saveFile()
        } catch {
            cloudFileError = error.localizedDescription
        }
    }

    private var availableRenderModes: [MarkdownRenderMode] {
        if isLessonPlanMother { return [.immersive] }
        return courseAppearance != nil ? MarkdownRenderMode.courseVisibleCases : MarkdownRenderMode.visibleCases
    }

    private var modeMenu: some View {
        Menu {
            ForEach(availableRenderModes) { mode in
                Button {
                    selectRenderMode(mode)
                } label: {
                    HStack {
                        Text(usesLessonControls && mode == .immersive ? "上课模式" : mode.menuTitle)
                        if renderMode == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.split.3x1")
                .markdownLessonMenuLabel(compact: floatingClassroomToolbar)
        }
        .accessibilityLabel("渲染模式")
        .help("渲染模式")
        .disabled(isLessonInkActive)
    }

    private func selectRenderMode(_ mode: MarkdownRenderMode) {
        guard !isLessonPlanMother else { return }
        let targetMode = availableRenderModes.contains(mode) ? mode : .immersive
        guard renderMode != targetMode else { return }
        textKit2CommitBridge.commitPendingText()
        #if os(macOS)
        viewportBridge.switchMode(syncsPanes: targetMode == .dual)
        targetUTF16Offset = nil
        #endif
        renderMode = targetMode
    }

    private var exportMenu: some View {
        Menu {
            Button("导出为PDF") { beginExport(format: .pdf) }
            Button("导出为HTML") { beginExport(format: .html) }
            Button("导出为MD") { beginExport(format: .markdown) }
            Button("导出为Word") { beginExport(format: .word) }
            Button("导出PDF（可调字体大小）") { showScaledPDFSheet = true }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .markdownLessonMenuLabel(compact: floatingClassroomToolbar)
        }
        .accessibilityLabel("导出")
        .help("导出")
    }

    private var saveButton: some View {
        Button {
            saveFile(updateLessonPackages: renderMode == .immersive && usesLessonControls)
        } label: {
            Image(systemName: saveIconName)
        }
        .accessibilityLabel("保存")
        .help("保存")
        .keyboardShortcut(KeyEquivalent(markdownSaveShortcut.first ?? "s"), modifiers: .command)
    }

    private var saveIconName: String {
        switch saveState {
        case .clean:
            return "checkmark.circle.fill"
        case .dirty:
            return "square.and.arrow.down"
        case .saving:
            return "arrow.down.circle"
        case .failed:
            return "exclamationmark.circle.fill"
        }
    }

    private func loadFile() {
        finishOrdinarySave()
        finishLessonSave()
        let traceStart = MarkdownInteractionTrace.now
        let profileStart = MarkdownEditorPerformanceProbe.start()
        let readStarted = ContinuousClock.now
        if isLessonPlanMother {
            LessonPlanOpenDiagnostics.record(lessonPlanOpenID, file: fileURL, stage: "读取开始")
        } else if isLessonLab {
            TeachingClassStartDiagnostic.recordActive("8.编辑器 loadFile 开始（\(fileURL.lastPathComponent)）")
        }
        do {
            let (rawText, rawData) = try withFileAccess { () -> (String, Data) in
                let data = try TeachingCloudFileAccess.read(fileURL)
                guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                markdownDiskDigest = TeachingCloudFileAccess.digest(data)
                return (text, data)
            }
            if isLessonLab && !isLessonPlanMother {
                TeachingClassStartDiagnostic.recordActive("9.loadFile 读取磁盘完成（UTF-16 \(rawText.utf16.count)）")
            }
            if isLessonPlanMother {
                if let existing = lessonPlanEditSession {
                    TeachingMarkdownLabStorage.discardLessonPlanEditSession(existing)
                }
                lessonPlanEditSession = try TeachingMarkdownLabStorage.beginLessonPlanEditSession(
                    for: fileURL, rawData: rawData
                )
            }
            let text: String
            if isLessonLab {
                let parseStarted = ContinuousClock.now
                if isLessonPlanMother {
                    LessonPlanOpenDiagnostics.record(lessonPlanOpenID, file: fileURL, stage: "读取完成",
                        detail: "UTF-16 \(rawText.utf16.count)", since: readStarted)
                }
                let document = try TeachingMarkdownLabDocument(source: rawText)
                lessonDocument = document
                text = document.editorText
                if isLessonPlanMother {
                    LessonPlanOpenDiagnostics.record(lessonPlanOpenID, file: fileURL, stage: "解析完成",
                        detail: "H3 \(document.packages.count)，可见 UTF-16 \(text.utf16.count)", since: parseStarted)
                } else {
                    TeachingClassStartDiagnostic.recordActive("10.loadFile 解析随堂文档完成（H3 \(document.packages.count)，可见 UTF-16 \(text.utf16.count)）")
                }
            } else {
                text = rawText
            }
            textKit2CommitBridge.interactionTrace?.loaded(length: (text as NSString).length, since: traceStart)
            cloudFileError = ""
            markdownSource.text = text
            lastSavedSource = markdownSource
            textKit2CommitBridge.reset()
            lastKnownFileModificationDate = fileModificationDate()
            saveState = .clean
            scheduleScreenCastPublish(source: text)
            if isLessonLab && !isLessonPlanMother {
                TeachingClassStartDiagnostic.recordActive("11.loadFile 写回状态与投屏调度完成")
            }
            MarkdownEditorPerformanceProbe.end(
                "MarkdownEditorView.loadFile",
                start: profileStart,
                details: MarkdownEditorPerformanceProbe.textDetails(text)
            )
        } catch {
            if isLessonPlanMother {
                LessonPlanOpenDiagnostics.record(lessonPlanOpenID, file: fileURL,
                    stage: "读取或解析失败", detail: LessonPlanOpenDiagnostics.errorDetails(error))
                LessonPlanOpenDiagnostics.exportAutomatically(lessonPlanOpenID)
            }
            textKit2CommitBridge.interactionTrace?.stage("open.readFailed", since: traceStart)
            cloudFileError = error.localizedDescription
            saveState = .failed
            MarkdownEditorPerformanceProbe.end(
                "MarkdownEditorView.loadFile.failed",
                start: profileStart,
                details: error.localizedDescription
            )
        }
    }

    private func saveFile(allowExternalOverwrite: Bool = false, updateLessonPackages: Bool = false) {
        textKit2CommitBridge.commitPendingText()
        pendingAutoSaveWorkItem?.cancel()
        pendingAutoSaveWorkItem = nil
        performSave(allowExternalOverwrite: allowExternalOverwrite, promptOnExternalChange: true)
        if updateLessonPackages {
            if showExternalChangeDialog {
                pendingLessonPackageUpdate = true
            } else if saveState == .clean {
                onSaveLessonPackages?()
            }
        }
    }

    private func saveSilently() {
        guard pendingMotherH3Delete == nil, menuH3Deletion == nil else { return }
        guard ordinarySave == nil, lessonSave == nil, hasUnsavedChanges else { return }
        guard !isLessonLab, renderMode == .immersive else {
            if isLessonLab {
                startLessonAutosave()
            } else {
                let diagStart = ImmersiveEditDiagnostics.uptimeMs()
                performSave(allowExternalOverwrite: false, promptOnExternalChange: false)
                ImmersiveEditDiagnostics.shared.recordSwift(
                    "swiftAutoSave", ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart,
                    detail: "len=\(markdownText.utf16.count)"
                )
            }
            return
        }
        textKit2CommitBridge.commitPendingText()
        guard hasUnsavedChanges else { return }
        let current = fileModificationDate()
        if fileWasModifiedExternally(current: current) {
            saveState = .failed
            return
        }
        let job = OrdinaryMarkdownSave(source: markdownText, url: fileURL,
                                       expectedDigest: markdownDiskDigest, modificationDate: current)
        ordinarySave = job
        saveState = .saving
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { job.writeOnce() }.value
            guard ordinarySave === job else { return }
            applyOrdinarySave(job, result: result)
            if hasUnsavedChanges && saveState != .failed { scheduleAutoSave() }
        }
    }

    private func finishOrdinarySave() {
        guard let job = ordinarySave else { return }
        applyOrdinarySave(job, result: job.writeOnce())
    }

    private func startLessonAutosave() {
        let diagStart = ImmersiveEditDiagnostics.uptimeMs()
        textKit2CommitBridge.commitPendingText()
        guard lessonSave == nil, hasUnsavedChanges else { return }
        let current = fileModificationDate()
        if fileWasModifiedExternally(current: current) {
            saveState = .failed
            return
        }
        guard let lessonDocument else {
            performSave(allowExternalOverwrite: false, promptOnExternalChange: false)
            return
        }
        let job = LessonAutosaveJob(
            source: markdownText, documentURL: fileURL, expectedDigest: markdownDiskDigest,
            lessonDocument: lessonDocument, isLessonPlanMother: isLessonPlanMother,
            session: lessonPlanEditSession
        )
        lessonSave = job
        saveState = .saving
        ImmersiveEditDiagnostics.shared.recordSwift(
            "swiftAutoSaveMain", ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart,
            detail: "len=\(job.source.utf16.count)"
        )
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { job.writeOnce() }.value
            guard lessonSave === job else { return }
            applyLessonSave(job, result: result, allowReschedule: true)
        }
    }

    private func applyLessonSave(_ job: LessonAutosaveJob, result: Result<LessonAutosaveOutput, Error>, allowReschedule: Bool) {
        let diagStart = ImmersiveEditDiagnostics.uptimeMs()
        defer {
            ImmersiveEditDiagnostics.shared.recordSwift(
                "swiftLessonSaveApply", ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart,
                detail: "len=\(job.source.utf16.count)"
            )
        }
        lessonSave = nil
        switch result {
        case .success(let output):
            let previousSource = lastSavedSource.text
            if let session = output.session { lessonPlanEditSession = session }
            lessonDocument = output.document
            if let digest = output.digest { markdownDiskDigest = digest }
            cloudFileError = ""
            if renderMode == .immersive {
                scheduleImmersiveImageCleanup(previous: previousSource, current: job.source)
            }
            var snapshot = MarkdownEditorSource()
            snapshot.text = job.source
            lastSavedSource = snapshot
            lastKnownFileModificationDate = fileModificationDate()
            saveState = hasUnsavedChanges ? .dirty : .clean
            ImmersiveEditDiagnostics.shared.recordSwift(
                "swiftLessonSaveWall", ms: ImmersiveEditDiagnostics.uptimeMs() - job.startedAt,
                detail: "len=\(job.source.utf16.count) background=1"
            )
            if allowReschedule, pendingMotherH3Delete == nil, menuH3Deletion == nil,
               hasUnsavedChanges, saveState != .failed { scheduleAutoSave() }
        case .failure(let error):
            cloudFileError = error.localizedDescription
            saveState = .failed
            ImmersiveEditDiagnostics.shared.recordSwift(
                "swiftLessonSaveFailed", ms: ImmersiveEditDiagnostics.uptimeMs() - job.startedAt,
                detail: error.localizedDescription
            )
            TeachingRuntimeLog.record("后台保存失败 \(fileURL.lastPathComponent)：\(error.localizedDescription)", category: "保存")
        }
    }

    private func finishLessonSave() {
        guard let job = lessonSave else { return }
        applyLessonSave(job, result: job.writeOnce(), allowReschedule: false)
    }

    private func applyOrdinarySave(_ job: OrdinaryMarkdownSave, result: Result<String, Error>) {
        ordinarySave = nil
        switch result {
        case .success(let digest):
            markdownDiskDigest = digest
            cloudFileError = ""
            scheduleImmersiveImageCleanup(previous: lastSavedSource.text, current: job.source)
            lastSavedSource.text = job.source
            lastKnownFileModificationDate = fileModificationDate()
            saveState = hasUnsavedChanges ? .dirty : .clean
        case .failure(let error):
            cloudFileError = error.localizedDescription
            saveState = .failed
            TeachingRuntimeLog.record("后台保存失败 \(fileURL.lastPathComponent)：\(error.localizedDescription)", category: "保存")
        }
    }

    private func saveBeforeClosing() {
        finishOrdinarySave()
        textKit2CommitBridge.commitPendingText()
        pendingAutoSaveWorkItem?.cancel()
        pendingAutoSaveWorkItem = nil
        if isLessonLab && !isLessonPlanMother {
            let cleaned = TeachingMarkdownLabStorage.removingBlankLines(from: markdownSource.text)
            if cleaned != markdownSource.text {
                markdownSource.text = cleaned
            }
        }
        guard hasUnsavedChanges else { return }
        performSave(allowExternalOverwrite: false, promptOnExternalChange: true)
        if isLessonLab && !isLessonPlanMother && saveState == .clean {
            onSaveLessonPackages?()
        }
    }

    private func scheduleAutoSave() {
        pendingAutoSaveWorkItem?.cancel()
        guard hasUnsavedChanges else {
            pendingAutoSaveWorkItem = nil
            return
        }
        let workItem = DispatchWorkItem {
            saveSilently()
        }
        pendingAutoSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: workItem)
    }

    private func writeCurrentMarkdownText(allowExternalOverwrite: Bool) throws {
        let diagStart = ImmersiveEditDiagnostics.uptimeMs()
        defer {
            if isLessonLab {
                ImmersiveEditDiagnostics.shared.recordSwift(
                    "swiftWriteDocument", ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart,
                    detail: "len=\(markdownText.utf16.count)"
                )
            }
        }
        try withFileAccess {
            let expected = allowExternalOverwrite
                ? TeachingCloudFileAccess.digest(try TeachingCloudFileAccess.read(fileURL)) : markdownDiskDigest
            if isLessonLab {
                guard let lessonDocument else { throw CocoaError(.fileReadUnknown) }
                let storeStart = ImmersiveEditDiagnostics.uptimeMs()
                let updated = try lessonDocument.storingEditorText(markdownText)
                ImmersiveEditDiagnostics.shared.recordSwift(
                    "swiftStoreEditorText", ms: ImmersiveEditDiagnostics.uptimeMs() - storeStart,
                    detail: "packages=\(lessonDocument.packages.count)"
                )
                let data = Data(updated.source.utf8)
                if isLessonPlanMother, var session = lessonPlanEditSession {
                    try TeachingMarkdownLabStorage.saveStagedLessonPlan(data, session: &session)
                    lessonPlanEditSession = session
                    self.lessonDocument = updated
                    return
                }
                let current = try TeachingCloudFileAccess.read(fileURL)
                guard TeachingCloudFileAccess.digest(current) == expected else {
                    throw TeachingCloudFileAccess.AccessError.changed(fileURL.lastPathComponent)
                }
                try TeachingMarkdownLabStorage.writeAssignedIDs(data, replacing: current, in: fileURL)
                self.lessonDocument = updated
                markdownDiskDigest = TeachingCloudFileAccess.digest(data)
                if !deletesLessonPackageOnHeadingRemoval {
                    _ = try? TeachingMarkdownLabStorage.syncLessonPlanChecklistTemplate(document: updated, planURL: fileURL)
                }
                return
            }
            let data = Data(markdownText.utf8)
            try TeachingCloudFileAccess.write(data, to: fileURL, expectedDigest: expected, requiresExistingFile: true)
            markdownDiskDigest = TeachingCloudFileAccess.digest(data)
        }
    }

    private func performSave(allowExternalOverwrite: Bool, promptOnExternalChange: Bool) {
        finishOrdinarySave()
        finishLessonSave()
        let trace = textKit2CommitBridge.interactionTrace
        let saveStart = MarkdownInteractionTrace.now
        textKit2CommitBridge.commitPendingText()
        guard hasUnsavedChanges else { return }
        defer { trace?.stage("save.total", since: saveStart) }
        if !allowExternalOverwrite, fileWasModifiedExternally(current: fileModificationDate()) {
            trace?.stage("save.externalChange", since: saveStart)
            saveState = .failed
            pendingAutoSaveWorkItem?.cancel()
            pendingAutoSaveWorkItem = nil
            if promptOnExternalChange {
                pendingSaveAfterExternalChangeChoice = true
                showExternalChangeDialog = true
            }
            return
        }
        saveState = .saving
        do {
            let writeStart = MarkdownInteractionTrace.now
            try writeCurrentMarkdownText(allowExternalOverwrite: allowExternalOverwrite)
            trace?.stage("save.coordinatedWrite", since: writeStart)
            cloudFileError = ""
            if renderMode == .immersive || !textKit2CommitBridge.removedImmersiveImagePaths.isEmpty {
                scheduleImmersiveImageCleanup(previous: lastSavedSource.text, current: markdownText)
            }
            lastSavedSource = markdownSource
            lastKnownFileModificationDate = fileModificationDate()
            saveState = .clean
        } catch {
            trace?.stage("save.failed", since: saveStart)
            cloudFileError = error.localizedDescription
            saveState = .failed
        }
    }

    private func scheduleImmersiveImageCleanup(previous: String, current: String) {
        let documentURL = fileURL
        let previousCleanup = immersiveImageCleanup
        let deletedByEditor = textKit2CommitBridge.removedImmersiveImagePaths
        textKit2CommitBridge.removedImmersiveImagePaths.removeAll()
        immersiveImageCleanup = Task { @MainActor in
            await previousCleanup?.value
            let removed = await Task.detached(priority: .utility) {
                let previousPaths = NodeMarkdownImageResourceManager.imagePaths(in: previous, notebookFileURL: documentURL)
                    .union(deletedByEditor)
                guard !previousPaths.isEmpty, let workspace = try? ArchiveStorage.ensureWorkspace() else { return Set<String>() }
                let currentPaths = NodeMarkdownImageResourceManager.imagePaths(in: current, notebookFileURL: documentURL)
                return NodeMarkdownImageResourceManager.unreferencedMarkdownImages(
                    candidates: previousPaths.subtracting(currentPaths), workspace: workspace
                )
            }.value
            guard !removed.isEmpty || NodeMarkdownImageResourceManager.hasMarkdownImageStash(documentURL: documentURL),
                  let persisted = try? String(contentsOf: documentURL, encoding: .utf8) else { return }
            NodeMarkdownImageResourceManager.restoreMarkdownImages(in: persisted, documentURL: documentURL)
            guard !removed.isEmpty else { return }
            let activePaths = NodeMarkdownImageResourceManager.imagePaths(in: persisted, notebookFileURL: documentURL)
                .union(NodeMarkdownImageResourceManager.imagePaths(in: markdownText, notebookFileURL: documentURL))
            NodeMarkdownImageResourceManager.stashUnreferencedMarkdownImages(
                removed.subtracting(activePaths), documentURL: documentURL
            )
        }
    }

    private func fileWasModifiedExternally(current: Date?) -> Bool {
        guard let known = lastKnownFileModificationDate, let current else {
            return false
        }
        return current.timeIntervalSince(known) > 0.5
    }

    private func fileModificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate]) as? Date
    }

    private func refreshKnownModificationDate() {
        lastKnownFileModificationDate = fileModificationDate()
    }

    private func withFileAccess<T>(_ work: () throws -> T) throws -> T {
        #if os(macOS) || os(iOS)
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }
        #endif
        return try work()
    }

    private func toggleColorScheme() {
        if (preferredScheme ?? currentColorScheme) == .light {
            localPreferredScheme = .dark
        } else {
            localPreferredScheme = .light
        }
    }

    private func findNext() {
        guard !searchResults.isEmpty else { return }
        let nextIndex: Int
        if let activeSearchResultIndex {
            nextIndex = (activeSearchResultIndex + 1) % searchResults.count
        } else {
            nextIndex = 0
        }
        selectSearchResult(at: nextIndex)
    }

    private func findPrevious() {
        guard !searchResults.isEmpty else { return }
        let previousIndex: Int
        if let activeSearchResultIndex {
            previousIndex = (activeSearchResultIndex - 1 + searchResults.count) % searchResults.count
        } else {
            previousIndex = max(0, searchResults.count - 1)
        }
        selectSearchResult(at: previousIndex)
    }

    private var searchQuery: String {
        committedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activeSearchRange: NSRange? {
        guard let activeSearchResultIndex, searchResults.indices.contains(activeSearchResultIndex) else { return nil }
        return searchResults[activeSearchResultIndex].range
    }

    private var shouldShowSearchFloatingPanel: Bool {
        renderMode != .web && !searchResults.isEmpty
    }

    private func selectSearchResult(at index: Int) {
        guard searchResults.indices.contains(index) else { return }
        activeSearchResultIndex = index
        targetUTF16Offset = searchResults[index].range.location
    }

    private func performSearch() {
        textKit2CommitBridge.commitPendingText()
        committedSearchText = searchText
        rebuildSearchResults()
    }

    private func rebuildSearchResults() {
        pendingSearchResultsWorkItem?.cancel()
        pendingSearchResultsWorkItem = nil
        let profileStart = MarkdownEditorPerformanceProbe.start()
        let query = searchQuery
        guard !query.isEmpty else {
            searchResults = []
            activeSearchResultIndex = nil
            MarkdownEditorPerformanceProbe.end(
                "MarkdownEditorView.rebuildSearchResults.empty",
                start: profileStart,
                details: MarkdownEditorPerformanceProbe.textDetails(markdownText)
            )
            return
        }

        let previousLocation: Int? = {
            guard let activeSearchResultIndex, searchResults.indices.contains(activeSearchResultIndex) else { return nil }
            return searchResults[activeSearchResultIndex].range.location
        }()

        searchGeneration += 1
        let generation = searchGeneration
        let source = markdownText
        Task {
            let results = await Task.detached(priority: .utility) {
                markdownBuildSearchResults(in: source, query: query)
            }.value
            guard generation == searchGeneration, source == markdownText, query == searchQuery else { return }
            searchResults = results
            if let previousLocation, let index = results.firstIndex(where: { $0.range.location >= previousLocation }) {
                activeSearchResultIndex = index
            } else { activeSearchResultIndex = results.isEmpty ? nil : 0 }
        }
    }

    private func scheduleSearchResultsRebuild(delay: TimeInterval) {
        pendingSearchResultsWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            rebuildSearchResults()
        }
        pendingSearchResultsWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func clearSearchState() {
        pendingSearchResultsWorkItem?.cancel()
        pendingSearchResultsWorkItem = nil
        searchText = ""
        committedSearchText = ""
        searchResults = []
        activeSearchResultIndex = nil
        targetUTF16Offset = nil
    }

    @MainActor
    private func beginExport(format: MarkdownExportFormat) {
        textKit2CommitBridge.commitPendingText()
        pendingExportFormat = format
        exportToFiles(format: format)
    }

    @MainActor
    private func exportToWeChat(format: MarkdownExportFormat) {
        do {
            try TeachingDocumentExportService.exportToWeChat(
                sourceFileURL: fileURL,
                descriptor: format.exportDescriptor
            ) {
                try renderExportData(format: format)
            }
        } catch {
            saveState = .failed
        }
    }

    @MainActor
    private func exportToFiles(format: MarkdownExportFormat) {
        do {
            try TeachingDocumentExportService.saveToFile(
                sourceFileURL: fileURL,
                descriptor: format.exportDescriptor
            ) {
                try renderExportData(format: format)
            }
        } catch {
            saveState = .failed
        }
    }

    @MainActor
    private func renderExportData(format: MarkdownExportFormat) throws -> Data {
        let usesLessonPDFPreset = isLessonLab && format == .pdf
        let style = usesLessonPDFPreset ? settingsCenter.lessonPDFExportStyle : exportDocumentStyle
        return try MarkdownExportRenderer.renderData(
            format: format,
            source: markdownText,
            style: style,
            preferredScheme: usesLessonPDFPreset ? (style.courseColorScheme?.colorScheme ?? currentColorScheme) : localPreferredScheme,
            baseURL: fileURL.deletingLastPathComponent(),
            editorWidth: editorViewportWidth > 0 ? editorViewportWidth : nil
        )
    }

    @MainActor
    private func exportScaledPDF(multiplier: Double) {
        do {
            let scale = min(3.0, max(0.15, 0.6 * multiplier))
            let style = isLessonLab ? settingsCenter.lessonPDFExportStyle : exportDocumentStyle
            let scheme = isLessonLab ? (style.courseColorScheme?.colorScheme ?? currentColorScheme) : localPreferredScheme
            let descriptor = TeachingDocumentExportDescriptor(
                displayName: "PDF（可调字体大小）",
                fileExtension: "pdf",
                contentType: .pdf
            )
            try TeachingDocumentExportService.saveToFile(
                sourceFileURL: fileURL,
                descriptor: descriptor
            ) {
                try MarkdownExportRenderer.renderScaledPDFData(
                    source: markdownText,
                    style: style,
                    preferredScheme: scheme,
                    baseURL: fileURL.deletingLastPathComponent(),
                    scale: scale,
                    editorWidth: editorViewportWidth > 0 ? editorViewportWidth : nil
                )
            }
        } catch {
            saveState = .failed
        }
    }
}

private extension EnvironmentValues {
    @Entry var markdownLessonIconColor: Color?
}

extension View {
    func markdownLessonIconColor(_ color: Color?) -> some View {
        environment(\.markdownLessonIconColor, color)
    }

    @ViewBuilder
    func markdownLessonToolbarButtons(compact: Bool, annotation: Bool = false) -> some View {
        if compact {
            buttonStyle(MarkdownToolbarButtonStyle(compact: true))
        } else if annotation {
            buttonStyle(.plain)
        } else {
            buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    fileprivate func markdownLessonInkLabel(compact: Bool) -> some View {
        if compact { self } else { teachingToolbarHitTarget() }
    }

    @ViewBuilder
    fileprivate func markdownLessonMenuLabel(compact: Bool, annotation: Bool = false) -> some View {
        if compact {
            modifier(MarkdownCompactToolbarFace())
                .contentShape(Rectangle())
        } else if annotation {
            teachingToolbarHitTarget()
        } else {
            self
        }
    }

    @ViewBuilder
    fileprivate func markdownLessonMenuIndicators(compact: Bool) -> some View {
        if compact { menuIndicator(.hidden) } else { self }
    }

    @ViewBuilder
    fileprivate func markdownToolbarGroup(
        _ tint: Color,
        enabled: Bool,
        compact: Bool = false,
        pulseColor: Color? = nil
    ) -> some View {
        modifier(MarkdownToolbarGroupModifier(
            tint: tint, enabled: enabled, compact: compact, pulseColor: pulseColor
        ))
    }
}

private struct MarkdownToolbarGroupModifier: ViewModifier {
    let tint: Color
    let enabled: Bool
    let compact: Bool
    let pulseColor: Color?
    @State private var pulsePhase = false

    func body(content: Content) -> some View {
        if enabled {
            let activeColor = pulseColor ?? tint
            let fillOpacity = pulseColor != nil ? (pulsePhase ? 0.42 : 0.24) : 0.06
            let strokeOpacity = pulseColor != nil ? (pulsePhase ? 0.78 : 0.42) : 0.24
            content
                .frame(height: compact ? MarkdownCompactToolbarFace.height : nil)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background {
                    Capsule()
                        .fill(activeColor.opacity(fillOpacity))
                        .floatingLightGlass(in: Capsule())
                }
                .overlay {
                    Capsule().strokeBorder(activeColor.opacity(strokeOpacity), lineWidth: pulseColor != nil ? 1.4 : 1)
                        .allowsHitTesting(false)
                }
                .onAppear { updatePulse() }
                .onChange(of: pulseColor) { _, _ in updatePulse() }
        } else if let pulseColor {
            content
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(pulseColor.opacity(pulsePhase ? 0.32 : 0.14), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pulseColor.opacity(pulsePhase ? 0.72 : 0.38), lineWidth: 1.2)
                        .allowsHitTesting(false)
                }
                .onAppear { updatePulse() }
                .onChange(of: pulseColor) { _, _ in updatePulse() }
        } else {
            content
        }
    }

    private func updatePulse() {
        if pulseColor != nil {
            pulsePhase = false
            withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                pulsePhase = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                pulsePhase = false
            }
        }
    }
}

private struct MarkdownToolbarButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        MarkdownToolbarButtonFace(configuration: configuration, compact: compact)
            .focusEffectDisabled()
    }
}

private struct MarkdownToolbarButtonFace: View {
    let configuration: ButtonStyle.Configuration
    let compact: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.markdownLessonIconColor) private var lessonIconColor

    var body: some View {
        face
            .background(.primary.opacity(configuration.isPressed ? 0.15 : hovering ? 0.08 : 0), in: Circle())
            .contentShape(Circle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var face: some View {
        if compact {
            configuration.label.modifier(MarkdownCompactToolbarFace())
                .foregroundStyle(lessonIconColor ?? Color(white: colorScheme == .dark ? 0.91 : 0.12))
        } else {
            configuration.label
                .font(.system(size: 15, weight: .medium))
                .frame(width: 34, height: 32)
        }
    }
}

private struct MarkdownCompactToolbarFace: ViewModifier {
    #if os(macOS)
    static let height: CGFloat = 17
    #else
    static let height: CGFloat = 38
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content.font(.system(size: 13, weight: .medium)).frame(width: 23, height: Self.height)
        #else
        content.font(.system(size: 15, weight: .medium)).frame(width: 40, height: Self.height)
        #endif
    }
}

private struct MarkdownScaledPDFExportSheet: View {
    @Binding var multiplier: Double
    let onExport: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("PDF 字体/图片缩放")
                .font(.headline)
            Slider(value: $multiplier, in: 0.25...5.0, step: 0.05)
            Text("\(Int((multiplier * 100).rounded()))%")
                .font(.system(.title2, design: .monospaced))
                .monospacedDigit()
            HStack(spacing: 12) {
                Button("取消", role: .cancel) { dismiss() }
                Button("导出") {
                    onExport(multiplier)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 360)
    }
}

// MARK: - 命名套装选择器 - v1 - 普通/表格文档设置共用
struct MarkdownNamedPresetPicker: View {
    let titles: [String]
    let selected: Int
    let onSelect: (Int) -> Void
    let onCopy: (Int) -> Void
    let onRename: (Int, String) -> Void
    let onDelete: (Int) -> Void
    @State private var isRenaming = false
    @State private var name = ""
    @State private var confirmsDelete = false

    var body: some View {
        HStack(spacing: 12) {
            Picker("文档设置套装", selection: Binding(get: { selected }, set: onSelect)) {
                ForEach(titles.indices, id: \.self) { Text(titles[$0]).tag($0) }
            }
            Spacer()
            Button {
                name = titles.indices.contains(selected) ? titles[selected] : ""
                isRenaming = true
            } label: { Label("改名", systemImage: "pencil").labelStyle(.iconOnly) }
            .help("套装改名")
            Button { onCopy(selected) } label: {
                Label("复制套装", systemImage: "plus.square.on.square").labelStyle(.iconOnly)
            }
            .help("复制当前套装")
            Button(role: .destructive) { confirmsDelete = true } label: {
                Label("删除套装", systemImage: "trash").labelStyle(.iconOnly)
            }
            .disabled(titles.count <= 1)
            .help("删除当前套装")
        }
        .alert("套装改名", isPresented: $isRenaming) {
            TextField("名称", text: $name)
            Button("保存") { onRename(selected, name) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
        .alert("删除当前套装？", isPresented: $confirmsDelete) {
            Button("删除", role: .destructive) { onDelete(selected) }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct MarkdownStyleSettingsSheet: View {
    let isLessonLab: Bool
    let fontOptions: [MarkdownFontOption]
    let modeName: String
    let onOpenQuickInput: () -> Void

    @ObservedObject private var settings = MarkdownEditorSettingsCenter.shared

    var body: some View {
        let presetIndex = isLessonLab ? settings.lessonPresets.selected : nil
        MarkdownStyleSettingsView(
            documentStyle: documentStyleBinding(presetIndex: presetIndex),
            fontOptions: fontOptions,
            courseAppearance: presetIndex.map { lessonAppearanceBinding(presetIndex: $0) },
            modeName: modeName,
            onOpenQuickInput: onOpenQuickInput
        )
        .id(presetIndex ?? (-1 - settings.documentSelected))
    }

    private func documentStyleBinding(presetIndex: Int?) -> Binding<MarkdownDocumentStyle> {
        Binding(
            get: {
                guard let presetIndex else { return settings.documentStyle }
                return settings.lessonPresets[presetIndex].style.style
            },
            set: { value in
                settings.updateDocumentStyle(value, presetIndex: presetIndex)
            }
        )
    }

    private func lessonAppearanceBinding(presetIndex: Int) -> Binding<MarkdownCourseAppearance> {
        Binding(
            get: { settings.lessonPresets[presetIndex].appearance },
            set: { settings.updateLessonAppearance($0, presetIndex: presetIndex) }
        )
    }

}

struct MarkdownStyleSettingsView: View {
    @Binding var documentStyle: MarkdownDocumentStyle
    let fontOptions: [MarkdownFontOption]
    var courseAppearance: Binding<MarkdownCourseAppearance>?
    var modeName = "沉浸编辑"
    let onOpenQuickInput: () -> Void
    @ObservedObject private var settings = MarkdownEditorSettingsCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedRole: MarkdownStyleRole?
    @State private var activeFontRole: MarkdownStyleRole?
    @State private var activeColorRole: MarkdownStyleRole?
    @State private var isRenamingPreset = false
    @State private var presetToRename = 0
    @State private var presetName = ""

    private let paletteItems = markdownPresetPalette()

    private var lessonPresetPicker: some View {
        HStack(spacing: 12) {
            Picker("文档设置套装", selection: Binding(
                get: { settings.lessonPresets.selected },
                set: { settings.selectLessonPreset($0) }
            )) {
                ForEach(settings.lessonPresets.presets.indices, id: \.self) { index in
                    Text(settings.lessonPresets.title(at: index)).tag(index)
                }
            }
            Spacer()
            Button {
                presetToRename = settings.lessonPresets.selected
                presetName = settings.lessonPresets.title(at: presetToRename)
                isRenamingPreset = true
            } label: {
                Label("改名", systemImage: "pencil").labelStyle(.iconOnly)
            }
            .markdownGlassButton()
            Menu {
                ForEach(settings.lessonPresets.presets.indices, id: \.self) { index in
                    Button(settings.lessonPresets.title(at: index)) {
                        settings.copyLessonPreset(index)
                    }
                }
            } label: {
                Label("复制套装", systemImage: "plus.square.on.square").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .markdownGlassButton()
            .help("选择要复制的套装")
            Button {
                settings.addLessonPreset()
            } label: {
                Label("新增一套", systemImage: "plus").labelStyle(.iconOnly)
            }
            .markdownGlassButton()
            .help("复制当前套装")
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
        .alert("套装改名", isPresented: $isRenamingPreset) {
            TextField("名称", text: $presetName)
            Button("保存") { settings.renameLessonPreset(presetToRename, to: presetName) }
                .disabled(presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        }
    }

    private var pdfExportPresetPicker: some View {
        Picker("PDF 导出套装", selection: Binding(
            get: { settings.lessonPresets.pdfExportPresetIndex },
            set: { settings.selectLessonPDFExportPreset($0) }
        )) {
            Text("跟随当前文档套装").tag(nil as Int?)
            ForEach(settings.lessonPresets.presets.indices, id: \.self) { index in
                Text(settings.lessonPresets.title(at: index)).tag(Optional(index))
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private func courseAppearanceSection(_ appearance: Binding<MarkdownCourseAppearance>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("上课外观").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
                Picker("深浅色", selection: appearance.colorScheme) {
                    Text("跟随系统").tag(NodeMarkdownPreferredScheme.system)
                    Text("恒浅").tag(NodeMarkdownPreferredScheme.light)
                    Text("恒深").tag(NodeMarkdownPreferredScheme.dark)
                }
                .pickerStyle(.segmented)

                ColorPicker("背景色", selection: Binding(
                    get: {
                        let dark = (appearance.wrappedValue.colorScheme.colorScheme ?? colorScheme) == .dark
                        return appearance.wrappedValue.background?.styleColor.0 ?? (dark ? Color(white: 0.12) : .white)
                    },
                    set: { appearance.wrappedValue.background = MarkdownColorRecord(color: $0, semanticColor: nil) }
                ), supportsOpacity: false)

                Button("清除背景色", systemImage: "eraser") {
                    appearance.wrappedValue.background = nil
                }
                .markdownGlassButton()
                .disabled(appearance.wrappedValue.background == nil)
            }
            .padding(14)
            .markdownStyleSurface(radius: 18)
        }
    }

    private var lectureLayoutSection: some View {
        let layout = $documentStyle.lectureLayout
        return VStack(alignment: .leading, spacing: 12) {
            Text("讲义呈现").font(.headline)
            Picker("排版方式", selection: Binding(
                get: { documentStyle.lectureLayout.presentation ?? .linear },
                set: { documentStyle.lectureLayout.presentation = $0 }
            )) {
                ForEach(MarkdownLectureLayout.Presentation.allCases) { presentation in
                    Text(presentation.label).tag(presentation)
                }
            }
            Toggle("限制正文宽度", isOn: layout.limitsWidth)
            if documentStyle.lectureLayout.limitsWidth {
                HStack(spacing: 10) {
                    lectureNumber("正文宽度", layout.width, range: 420...1400)
                    lectureNumber("左右留白", layout.sidePadding, range: 0...64)
                }
            }
            if documentStyle.lectureLayout.presentation == .mosaic {
                mosaicSettings
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private func lectureNumber(
        _ title: String, _ value: Binding<Double>, range: ClosedRange<Double>, explanation: String? = nil
    ) -> some View {
        MarkdownStyleNumberField(title: title, unit: "px", value: value, range: range, presets: [], explanation: explanation)
            .frame(maxWidth: .infinity)
    }

    private var mosaicSettings: some View {
        let mosaic = Binding(
            get: { documentStyle.lectureLayout.mosaic ?? MarkdownLectureLayout.Mosaic() },
            set: { documentStyle.lectureLayout.mosaic = $0 }
        )
        let value = mosaic.wrappedValue
        return DisclosureGroup("错落卡片细节") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("结构布局", selection: Binding(
                    get: { mosaic.wrappedValue.layoutStyle ?? .standard },
                    set: { mosaic.wrappedValue.layoutStyle = $0 }
                )) {
                    ForEach(MarkdownLectureLayout.Mosaic.LayoutStyle.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                if [.editorialIndex, .marginNotes, .glossary, .cornell, .swissGrid].contains(value.layoutStyle ?? .standard) {
                    lectureNumber("侧栏/分栏宽度", Binding(
                        get: { mosaic.wrappedValue.splitRatio ?? 156 },
                        set: { mosaic.wrappedValue.splitRatio = $0 }
                    ), range: 96...360)
                }
                Toggle("卡片顶部色条", isOn: Binding(
                    get: { mosaic.wrappedValue.cardTopAccentEnabled ?? false },
                    set: { mosaic.wrappedValue.cardTopAccentEnabled = $0 }
                ))
                if value.cardTopAccentEnabled == true {
                    ColorPicker("顶条颜色", selection: lectureColor(mosaic.cardTopAccentColor, fallback: 0x2563EB), supportsOpacity: false)
                }
                if [.treeOutline, .swissGrid, .marginNotes, .cornell, .editorialIndex].contains(value.layoutStyle ?? .standard) {
                    ColorPicker("结构线/连接线颜色", selection: lectureColor(mosaic.connectorColor, fallback: 0x94A3B8), supportsOpacity: false)
                }
                Picker("每行最多框数", selection: mosaic.columns) {
                    ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("嵌套每行最多框数", selection: Binding(
                    get: { mosaic.wrappedValue.nestedColumns ?? 2 },
                    set: { mosaic.wrappedValue.nestedColumns = $0 }
                )) {
                    ForEach(2...4, id: \.self) { Text("\($0)").tag($0) }
                }
                HStack {
                    lectureNumber("框间距", mosaic.gap, range: 0...48)
                    lectureNumber("圆角", mosaic.cornerRadius, range: 0...48)
                    lectureNumber("框内留白", mosaic.padding, range: 0...64)
                    lectureNumber("框外留白", Binding(
                        get: { mosaic.wrappedValue.outerPadding ?? 0 },
                        set: { mosaic.wrappedValue.outerPadding = $0 }
                    ), range: 0...64)
                }
                Toggle("框体背景", isOn: mosaic.backgroundEnabled)
                if value.backgroundEnabled {
                    ColorPicker("背景色", selection: lectureColor(mosaic.background, fallback: 0xE8EDF1), supportsOpacity: false)
                }
                Toggle("框体边框", isOn: mosaic.borderEnabled)
                if value.borderEnabled {
                    HStack {
                        lectureNumber("边框粗细", Binding(
                            get: { mosaic.wrappedValue.borderWidth ?? 1 },
                            set: { mosaic.wrappedValue.borderWidth = $0 }
                        ), range: 0.5...12)
                        ColorPicker("边框色", selection: lectureColor(mosaic.border, fallback: 0x9DAFBE), supportsOpacity: false)
                    }
                }
                HStack {
                    lectureNumber("阴影大小", mosaic.shadowSize, range: 0...40)
                    Picker("阴影方向", selection: mosaic.shadowDirection) {
                        ForEach(MarkdownLectureLayout.Mosaic.ShadowDirection.allCases) { Text($0.label).tag($0) }
                    }
                }
                Divider()
                ForEach(1...12, id: \.self) { level in
                    Picker(MarkdownStyleRole.layoutRoles[level - 1].rawValue, selection: Binding(
                        get: { mosaic.wrappedValue.role(level) },
                        set: { mosaic.wrappedValue.roles[level] = $0 }
                    )) {
                        ForEach(MarkdownLectureLayout.Mosaic.Role.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private var lectureHighlightSection: some View {
        let highlight = Binding(
            get: { documentStyle.lectureLayout.highlight ?? MarkdownLectureLayout.Highlight() },
            set: { documentStyle.lectureLayout.highlight = $0 }
        )
        return VStack(alignment: .leading, spacing: 12) {
            Text("高亮").font(.headline)
            Picker("样式", selection: highlight.shape) {
                ForEach(MarkdownLectureLayout.Highlight.Shape.allCases) { shape in
                    Text(shape.label).tag(shape)
                }
            }
            ColorPicker("颜色和透明度", selection: Binding(
                get: { highlight.wrappedValue.color.styleColor.0 },
                set: { highlight.wrappedValue.color = MarkdownColorRecord(color: $0, semanticColor: nil) }
            ), supportsOpacity: true)
            if highlight.wrappedValue.shape == .rounded {
                lectureNumber("圆角大小", highlight.radius, range: 0...32)
            } else if highlight.wrappedValue.shape == .brush {
                MarkdownStyleNumberField(
                    title: "毛笔高度", unit: "%",
                    value: Binding(get: { highlight.wrappedValue.resolvedBrushHeight }, set: { highlight.wrappedValue.brushHeight = $0 }),
                    range: MarkdownLectureLayout.Highlight.brushHeightRange,
                    presets: [75, 100, 125, 150, 180, 200, 240]
                )
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private var lectureImageSection: some View {
        let image = Binding(
            get: { documentStyle.lectureLayout.imageAppearance ?? MarkdownLectureLayout.ImageAppearance() },
            set: { documentStyle.lectureLayout.imageAppearance = $0 }
        )
        return VStack(alignment: .leading, spacing: 12) {
            Text("图片").font(.headline)
            Picker("对齐方式", selection: image.alignment) {
                ForEach(MarkdownLectureLayout.ImageAppearance.Alignment.allCases) { alignment in
                    Text(alignment.label).tag(alignment)
                }
            }
            lectureNumber("圆角大小", image.radius, range: 0...48)
            Toggle("图片边框", isOn: image.borderEnabled)
            if image.wrappedValue.borderEnabled {
                HStack {
                    lectureNumber("边框宽度", image.borderWidth, range: 0.5...12)
                    ColorPicker("边框颜色", selection: lectureColor(image.borderColor, fallback: 0xD5D9DF),
                                supportsOpacity: false)
                }
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private var lectureMathSection: some View {
        let math = Binding(
            get: { documentStyle.lectureLayout.mathAppearance ?? MarkdownLectureLayout.MathAppearance() },
            set: { documentStyle.lectureLayout.mathAppearance = $0 }
        )
        return VStack(alignment: .leading, spacing: 12) {
            Text("公式").font(.headline)
            Toggle("自定义公式大小", isOn: math.enabled)
            if math.wrappedValue.enabled {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("行内公式大小")
                        Spacer()
                        Text("\(Int((math.wrappedValue.inlineScale * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: math.inlineScale, in: 0.6...1.8, step: 0.01)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("独行公式大小")
                        Spacer()
                        Text("\(Int((math.wrappedValue.displayScale * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: math.displayScale, in: 0.6...1.8, step: 0.01)
                }
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private var lectureKnowledgePointSection: some View {
        let kp = Binding(
            get: { documentStyle.lectureLayout.knowledgePoints ?? MarkdownLectureLayout.KnowledgePointAppearance() },
            set: { documentStyle.lectureLayout.knowledgePoints = $0 }
        )
        let names = ["0 级 · 哲学 / 底层思想", "1 级 · 公理 / 定理 / 大概念", "2 级 · 完整模型", "3 级 · 子模型 / 原子考点", "4 级 · 碎片技巧 / 触发词"]
        return VStack(alignment: .leading, spacing: 12) {
            Text("知识点层级样式（0–4 级）").font(.headline)
            Toggle("编辑态显示徽章", isOn: kp.showInEditor)
            Toggle("导出 PDF / HTML 时显示徽章", isOn: kp.showInExport)
            Picker("徽章形态", selection: kp.badgeShape) {
                ForEach(MarkdownLectureLayout.KnowledgePointAppearance.BadgeShape.allCases) { shape in
                    Text(shape.label).tag(shape)
                }
            }
            Divider()
            ForEach(0...4, id: \.self) { index in
                let level = Binding(
                    get: { kp.wrappedValue.level(index) },
                    set: { var copy = kp.wrappedValue; copy.setLevel($0, for: index); kp.wrappedValue = copy }
                )
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("显示文案")
                            TextField("如 0级 / L0", text: level.label)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack(spacing: 16) {
                            ColorPicker("文字", selection: Binding(
                                get: { level.wrappedValue.foreground.styleColor.0 },
                                set: { level.wrappedValue.foreground = MarkdownColorRecord(color: $0, semanticColor: nil) }
                            ), supportsOpacity: false)
                            ColorPicker("背景", selection: Binding(
                                get: { level.wrappedValue.background.styleColor.0 },
                                set: { level.wrappedValue.background = MarkdownColorRecord(color: $0, semanticColor: nil) }
                            ), supportsOpacity: false)
                            ColorPicker("边框", selection: Binding(
                                get: { level.wrappedValue.border.styleColor.0 },
                                set: { level.wrappedValue.border = MarkdownColorRecord(color: $0, semanticColor: nil) }
                            ), supportsOpacity: false)
                        }
                        Toggle("整行微弱底色高亮", isOn: level.rowHighlight)
                    }
                    .padding(.top, 6)
                } label: {
                    HStack(spacing: 10) {
                        let displayText = level.wrappedValue.label.trimmingCharacters(in: .whitespacesAndNewlines)
                        Text(displayText.isEmpty ? "\(index)级" : displayText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(level.wrappedValue.foreground.styleColor.0)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(level.wrappedValue.background.styleColor.0, in: Capsule())
                            .overlay(Capsule().strokeBorder(level.wrappedValue.border.styleColor.0, lineWidth: 1))
                        Text(names[index])
                            .font(.subheadline)
                    }
                }
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private func lectureLevelSection(_ number: Int) -> some View {
        let level = Binding(
            get: { documentStyle.lectureLayout.level(number) },
            set: { documentStyle.lectureLayout.setLevel($0, for: number) }
        )
        let appearance = level.wrappedValue
        let numberMode = Binding(
            get: { appearance.numberMode ?? .document },
            set: { level.wrappedValue.numberMode = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Text("分隔与区域").font(.subheadline.weight(.semibold))
            Toggle("分隔线", isOn: level.rule)
            if appearance.rule {
                Picker("分隔线位置", selection: Binding(
                    get: { level.wrappedValue.rulePosition ?? .below },
                    set: { level.wrappedValue.rulePosition = $0 }
                )) {
                    ForEach(MarkdownLectureLayout.RulePosition.allCases) { position in
                        Text(position.label).tag(position)
                    }
                }
                HStack(spacing: 10) {
                    lectureNumber("分隔线长度", level.ruleLength, range: 1...600)
                    lectureNumber("对内留白", Binding(
                        get: { level.wrappedValue.ruleDistance ?? 0 },
                        set: { level.wrappedValue.ruleDistance = $0 }
                    ), range: 0...80)
                    lectureNumber("对外留白", Binding(
                        get: { level.wrappedValue.ruleOuterDistance ?? 0 },
                        set: { level.wrappedValue.ruleOuterDistance = $0 }
                    ), range: 0...80)
                }
            }
            Picker("区域样式", selection: level.region) {
                ForEach(MarkdownLectureLayout.QuestionStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            if appearance.region != .off {
                Picker("起始位置", selection: Binding(
                    get: { level.wrappedValue.regionStart ?? .current },
                    set: { level.wrappedValue.regionStart = $0 == .current ? nil : $0 }
                )) {
                    ForEach(MarkdownLectureLayout.RegionStart.allCases) { start in
                        Text(start.label).tag(start)
                    }
                }
                Picker("结束层级", selection: Binding(
                    get: { level.wrappedValue.regionEndLevel ?? 0 },
                    set: { level.wrappedValue.regionEndLevel = $0 == 0 ? nil : $0 }
                )) {
                    Text("到当前区域末尾").tag(0)
                    ForEach(number...12, id: \.self) { last in
                        Text(MarkdownStyleRole.layoutRoles[last - 1].rawValue).tag(last)
                    }
                }
                HStack(spacing: 10) {
                    lectureNumber("区域留白", level.inset, range: 0...64,
                                  explanation: "控制区域的横向留白。数值越大，正文离区域左边缘越远，右边界也会向内收一点。")
                    lectureNumber("区域间距", level.spacing, range: 0...80,
                                  explanation: "控制区域开始前的上下间隔。数值越大，区域上边缘离前面的内容越远。")
                }
            }
            if appearance.region == .tint {
                HStack(spacing: 10) {
                    lectureNumber("题块内留白", Binding(
                        get: { level.wrappedValue.tintPadding ?? 10 },
                        set: { level.wrappedValue.tintPadding = $0 }
                    ), range: 0...48, explanation: "控制浅色题块里面的上下留白。增加后，第一行离上边缘更远，最后一行离下边缘更远。")
                    lectureNumber("题块圆角", Binding(
                        get: { level.wrappedValue.tintRadius ?? 0 },
                        set: { level.wrappedValue.tintRadius = $0 }
                    ), range: 0...48, explanation: "控制浅色题块四角的弧度。0 是直角，数值越大，四角越圆。")
                }
                Toggle("题块边框", isOn: Binding(
                    get: { level.wrappedValue.tintBorderEnabled ?? false },
                    set: { level.wrappedValue.tintBorderEnabled = $0 }
                ))
                if appearance.tintBorderEnabled == true {
                    HStack {
                        lectureNumber("边框粗细", Binding(
                            get: { level.wrappedValue.tintBorderWidth ?? 1 },
                            set: { level.wrappedValue.tintBorderWidth = $0 }
                        ), range: 0.5...12)
                        ColorPicker("边框颜色", selection: lectureColor(level.tintBorderColor, fallback: 0x738AA2),
                                    supportsOpacity: false)
                    }
                }
            }
            if appearance.rule || appearance.region == .rail {
                ColorPicker(appearance.region == .rail ? "分隔线与区域颜色" : "分隔线颜色",
                            selection: lectureColor(level.accent, fallback: 0x738AA2), supportsOpacity: false)
            }
            if appearance.region == .tint {
                lectureTintColor(level.tintColor)
            }
            Divider()
            Picker("编号颜色", selection: numberMode) {
                ForEach(MarkdownLectureLayout.NumberColorMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            if appearance.numberMode == .fixed {
                ColorPicker("固定编号颜色", selection: lectureColor(level.numberColor, fallback: 0x566C82), supportsOpacity: false)
            }
            Divider()
            Picker("标题徽章样式", selection: Binding(
                get: { level.wrappedValue.badgeStyle ?? .off },
                set: { level.wrappedValue.badgeStyle = $0 }
            )) {
                ForEach(MarkdownLectureLayout.BadgeStyle.allCases) { badge in
                    Text(badge.label).tag(badge)
                }
            }
            if (appearance.badgeStyle ?? .off) != .off {
                HStack {
                    ColorPicker("徽章底色", selection: lectureColor(level.badgeFill, fallback: 0xFEF3C7), supportsOpacity: true)
                    ColorPicker("徽章边框/强调色", selection: lectureColor(level.badgeBorder, fallback: 0xD97706), supportsOpacity: false)
                }
            }
        }
        .padding(12)
        .markdownStyleSurface(radius: 14)
    }

    private func lectureTintColor(_ value: Binding<MarkdownColorRecord?>) -> some View {
        let presets = markdownPresetPalette().filter { $0.semanticColor == nil }
        let colors = Dictionary(uniqueKeysWithValues: presets.map {
            ($0.id, MarkdownColorRecord(color: $0.color.opacity(0.09), semanticColor: nil))
        })
        let defaultTint = markdownHexColor(0x738AA2).opacity(0.09)
        let selection = Binding<String> {
            guard let record = value.wrappedValue else { return "default" }
            if record.alpha == 0 { return "clear" }
            return presets.first { colors[$0.id] == record }?.id ?? "custom"
        } set: { choice in
            switch choice {
            case "default": value.wrappedValue = nil
            case "clear": value.wrappedValue = MarkdownColorRecord(color: .clear, semanticColor: nil)
            case "custom":
                value.wrappedValue = MarkdownColorRecord(color: defaultTint, semanticColor: nil)
            default: value.wrappedValue = colors[choice]
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("题块底色", selection: selection) {
                Text("默认").tag("default")
                Text("透明").tag("clear")
                ForEach(presets) { preset in
                    Text(preset.title).tag(preset.id)
                }
                Text("自选色").tag("custom")
            }
            if selection.wrappedValue == "custom" {
                ColorPicker("自选题块底色", selection: lectureColor(value, fallback: 0x738AA2))
            }
        }
    }

    private func lectureColor(_ value: Binding<MarkdownColorRecord?>, fallback: UInt32) -> Binding<Color> {
        Binding {
            value.wrappedValue?.styleColor.0 ?? markdownHexColor(fallback)
        } set: { color in
            value.wrappedValue = MarkdownColorRecord(color: color, semanticColor: nil)
        }
    }

    private var courseNumberingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("显示前缀（编号）", isOn: $documentStyle.showsLevelPrefixes)
            if documentStyle.showsLevelPrefixes {
                let layout = $documentStyle.lectureLayout
                Toggle("独立标题编号样式", isOn: layout.styledNumbers)
                if documentStyle.lectureLayout.styledNumbers {
                    Stepper("编号字号 \(Int((documentStyle.lectureLayout.numberScale * 100).rounded()))%",
                            value: layout.numberScale, in: 0.55...1.2, step: 0.05)
                    Stepper("编号留白 \(Int((documentStyle.lectureLayout.numberSpacing * 100).rounded()))%",
                            value: layout.numberSpacing, in: 0.2...1.4, step: 0.05)
                }
                HStack {
                    Text("12 层编号").font(.headline)
                    Spacer()
                    Button {
                        documentStyle.levelNumbering = MarkdownLevelNumbering.defaults
                    } label: {
                        Label("重置编号", systemImage: "arrow.counterclockwise")
                            .labelStyle(.iconOnly)
                    }
                    .markdownGlassButton()
                }
                ForEach(0..<12, id: \.self) { index in
                    let numbering = $documentStyle.levelNumbering[index]
                    let roleTitle = MarkdownStyleRole.layoutRoles[index].rawValue
                    HStack(spacing: 8) {
                        Text("L\(index + 1) \(roleTitle)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .frame(width: 74, alignment: .leading)
                            .lineLimit(1)
                        TextField("前缀", text: numbering.prefix)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("L\(index + 1) \(roleTitle) 前缀")
                        Picker("编号样式", selection: numbering.format) {
                            ForEach(MarkdownNumberingFormat.allCases) { format in
                                Text(format.label).tag(format)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .accessibilityLabel("L\(index + 1) \(roleTitle) 编号样式")
                        TextField("后缀", text: numbering.suffix)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("L\(index + 1) \(roleTitle) 后缀")
                    }
                }
            }
        }
        .padding(14)
        .markdownStyleSurface(radius: 18)
    }

    private var visibleStyleRoles: [MarkdownStyleRole] {
        courseAppearance == nil ? MarkdownStyleRole.displayRoles : MarkdownStyleRole.structuredDisplayRoles
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let courseAppearance {
                        lessonPresetPicker
                        pdfExportPresetPicker
                        courseAppearanceSection(courseAppearance)
                        lectureLayoutSection
                        lectureHighlightSection
                        lectureImageSection
                        lectureMathSection
                        lectureKnowledgePointSection
                    } else {
                        MarkdownNamedPresetPicker(
                            titles: settings.documentBook.entries.map(\.name),
                            selected: settings.documentSelected,
                            onSelect: settings.selectDocumentPreset,
                            onCopy: settings.copyDocumentPreset,
                            onRename: settings.renameDocumentPreset,
                            onDelete: settings.deleteDocumentPreset
                        )
                        .padding(14)
                        .markdownStyleSurface(radius: 18)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("显示与输入").font(.headline)
                        VStack(spacing: 10) {
                            LabeledContent("\(modeName)显示行号") {
                                Toggle("\(modeName)显示行号", isOn: $documentStyle.immersiveShowsLineNumbers)
                                    .toggleStyle(.switch)
                                    .labelsHidden()
                            }
                            Divider()
                            if courseAppearance != nil {
                                Picker("编辑行提示", selection: Binding(
                                    get: { documentStyle.lectureLayout.editIndicator ?? .dot },
                                    set: { documentStyle.lectureLayout.editIndicator = $0 }
                                )) {
                                    ForEach(MarkdownLectureLayout.EditIndicator.allCases) { indicator in
                                        Text(indicator.label).tag(indicator)
                                    }
                                }
                                Divider()
                            }
                            LabeledContent("列表标记颜色") {
                                ColorPicker("列表标记颜色", selection: $documentStyle.listMarkerColor, supportsOpacity: false)
                                    .labelsHidden()
                            }
                            Divider()
                            Button(action: onOpenQuickInput) {
                                Label("快捷输入", systemImage: "bolt")
                                    .padding(.horizontal, 3)
                            }
                            .markdownGlassButton()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .markdownStyleSurface(radius: 18)
                    }

                    if courseAppearance != nil {
                        courseNumberingSection
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("分级样式").font(.headline)
                        Text("Tab 降级：H1–H6 → 正文 1–5 → 引用（> ）；Shift+Tab 逐级回升")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            ForEach(Array(visibleStyleRoles.enumerated()), id: \.element) { displayIndex, role in
                                let layoutIndex = MarkdownStyleRole.layoutRoles.firstIndex(of: role) ?? 0
                                if displayIndex > 0 { Divider().padding(.horizontal, 14) }
                                roleRow(role, layout: $documentStyle.immersiveLayouts[layoutIndex])
                                    .id(role)
                            }
                        }
                        .markdownStyleSurface(radius: 18)
                    }
                }
                .frame(maxWidth: 660)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: expandedRole) { _, role in
                guard let role else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                    scroll.scrollTo(role, anchor: .top)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(courseAppearance == nil ? "文档样式" : "文档设置")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("完成", systemImage: "checkmark") { dismiss() }
                    .markdownGlassButton(prominent: true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .markdownGlassControl(in: RoundedRectangle(cornerRadius: 22), interactive: false, clear: false)
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
        .background { MarkdownPopupBackdrop().ignoresSafeArea() }
        .sheet(item: $activeFontRole) { role in
            MarkdownFontSelectorView(
                title: "\(role.rawValue) 字体",
                fontOptions: fontOptions,
                selectedFontName: styleBinding(for: role).fontName
            )
        }
        .sheet(item: $activeColorRole) { role in
            MarkdownRoleCustomColorSheet(
                roleTitle: role.rawValue,
                selectedColor: Binding(
                    get: { documentStyle.style(for: role).renderedColor },
                    set: { value in
                        var current = documentStyle.style(for: role)
                        current.color = value
                        current.semanticColor = nil
                        documentStyle.update(current, for: role)
                    }
                )
            )
        }
    }

    private func styleBinding(for role: MarkdownStyleRole) -> Binding<MarkdownRoleStyle> {
        Binding(
            get: { documentStyle.style(for: role) },
            set: { documentStyle.update($0, for: role) }
        )
    }

    private func roleRow(_ role: MarkdownStyleRole, layout: Binding<MarkdownLevelLayout>) -> some View {
        let style = documentStyle.style(for: role)
        let expanded = expandedRole == role
        let fontName = fontOptions.first { $0.postScriptName == style.fontName }?.displayName
            ?? markdownLocalizedFontDisplayName(postScriptName: style.fontName)

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                    expandedRole = expanded ? nil : role
                }
            } label: {
                HStack(spacing: 12) {
                    Text("Aa")
                        .font(style.fontName == appleSystemMonospacedFontName
                              ? .system(size: 17, design: .monospaced)
                              : .custom(style.fontName, fixedSize: 17))
                        .foregroundStyle(style.renderedColor)
                        .frame(width: 40, height: 36)
                        .markdownStyleSurface(radius: 10)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(role.settingsLabel).font(.body.weight(.semibold))
                        Text("\(fontName) · \(style.fontSize.formatted(.number.precision(.fractionLength(0...2)))) pt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(expanded ? Color.accentColor : .secondary)
                        .frame(width: 28, height: 28)
                        .background(.primary.opacity(0.06), in: Circle())
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已折叠")

            if expanded {
                MarkdownStyleRowView(
                    style: styleBinding(for: role), layout: layout,
                    showsAlignment: courseAppearance != nil,
                    defaultBand: documentStyle.roleHasBand(role),
                    defaultBold: MarkdownStyleRole.headings.contains(role),
                    fontName: fontName, paletteItems: paletteItems,
                    onTapFont: { activeFontRole = role },
                    onTapCustomColor: { activeColorRole = role }
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
                if courseAppearance != nil,
                   let index = MarkdownStyleRole.layoutRoles.firstIndex(of: role), index < 12 {
                    lectureLevelSection(index + 1)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                }
            }
        }
    }
}

private struct MarkdownStyleRowView: View {
    @Binding var style: MarkdownRoleStyle
    @Binding var layout: MarkdownLevelLayout
    let showsAlignment: Bool
    let defaultBand: Bool
    let defaultBold: Bool
    let fontName: String
    let paletteItems: [MarkdownPaletteItem]
    let onTapFont: () -> Void
    let onTapCustomColor: () -> Void

    private let pointPresets: [Double] = [0, 2, 4, 6, 8, 12, 16, 20, 24, 32, 40, 50, 60]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsAlignment {
                Picker("对齐方式", selection: Binding(
                    get: { layout.alignment ?? .left },
                    set: { layout.alignment = $0 }
                )) {
                    ForEach(MarkdownLectureLayout.ImageAppearance.Alignment.allCases) { alignment in
                        Text(alignment.label).tag(alignment)
                    }
                }
            }
            LabeledContent("字体") {
                Button(action: onTapFont) {
                    Label(fontName, systemImage: "chevron.up.chevron.down")
                        .lineLimit(1)
                }
                .markdownGlassButton()
            }

            LabeledContent("颜色") {
                HStack(spacing: 8) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(paletteItems) { palette in
                                Button {
                                    style.color = palette.color
                                    style.semanticColor = palette.semanticColor
                                } label: {
                                    Circle().fill(palette.color)
                                        .frame(width: 17, height: 17)
                                        .padding(4)
                                        .overlay {
                                            if isSelected(palette) {
                                                Circle().strokeBorder(palette.color, lineWidth: 2)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(palette.title)
                                .accessibilityAddTraits(isSelected(palette) ? .isSelected : [])
                            }
                        }
                    }
                    .scrollIndicators(.hidden)

                    Button(action: onTapCustomColor) {
                        Image(systemName: "eyedropper")
                            .foregroundStyle(style.renderedColor)
                    }
                    .accessibilityLabel("自选颜色")
                }
            }

            HStack(spacing: 6) {
                effect("背景条", field: $style.backgroundBand, fallback: defaultBand)
                effect("加粗", field: $style.bold, fallback: defaultBold)
                effect("下划线", field: $style.underline)
                effect("高亮", field: $style.highlight)
            }

            Divider()

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 6) {
                    MarkdownStyleNumberField(title: "字号", unit: "pt", value: $style.fontSize, range: 10...56,
                                             presets: [10, 12, 14, 15, 16, 18, 20, 22, 24, 28, 32, 40, 56])
                        .frame(minWidth: 86)
                    MarkdownStyleNumberField(title: "段前", unit: "pt", value: $layout.before, range: 0...60,
                                             presets: pointPresets)
                        .frame(minWidth: 86)
                    MarkdownStyleNumberField(title: "段后", unit: "pt", value: $layout.after, range: 0...60,
                                             presets: pointPresets)
                        .frame(minWidth: 86)
                    MarkdownStyleNumberField(title: "行距", unit: "×", value: $layout.lineHeight, range: 0.5...3,
                                             presets: [0.5, 0.75, 1, 1.15, 1.25, 1.5, 1.62, 1.75, 2, 2.5, 3])
                        .frame(minWidth: 86)
                    MarkdownStyleNumberField(title: "本层缩进", unit: "pt", value: $layout.indentStep, range: 0...600,
                                             presets: pointPresets)
                        .frame(minWidth: 86)
                }
                .frame(minWidth: 465)
            }
            .scrollIndicators(.hidden)
        }
        .padding(12)
        .markdownStyleSurface(radius: 14)
    }

    private func isSelected(_ palette: MarkdownPaletteItem) -> Bool {
        if palette.semanticColor == .adaptiveBlackWhite { return style.semanticColor == .adaptiveBlackWhite }
        return style.semanticColor == nil && markdownWebColorHex(style.color) == markdownWebColorHex(palette.color)
    }

    private func effect(_ title: String, field: Binding<Bool?>, fallback: Bool = false) -> some View {
        let enabled = field.wrappedValue ?? fallback
        return Button {
            field.wrappedValue = !enabled
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "checkmark").opacity(enabled ? 1 : 0).accessibilityHidden(true)
                Text(title).lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(enabled ? Color.accentColor : .secondary)
            .frame(maxWidth: .infinity, minHeight: 25)
            .background((enabled ? Color.accentColor.opacity(0.17) : Color.primary.opacity(0.06)),
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(enabled ? .isSelected : [])
    }
}

struct MarkdownStyleNumberField: View {
    let title: String
    let unit: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let presets: [Double]
    var explanation: String? = nil
    @State private var showsExplanation = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    private let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                if let explanation {
                    Button {
                        showsExplanation.toggle()
                    } label: {
                        Image(systemName: "questionmark.circle").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(title)说明")
                    .popover(isPresented: $showsExplanation, arrowEdge: .bottom) {
                        Text(explanation)
                            .font(.callout)
                            .frame(maxWidth: 220, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .presentationCompactAdaptation(.popover)
                    }
                }
            }
            HStack(spacing: 5) {
                TextField(title, text: $draft)
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($focused)
                    .onSubmit { commit() }
                Text(unit).font(.caption).foregroundStyle(.secondary)
                if !presets.isEmpty {
                    Menu {
                        ForEach(presets, id: \.self) { preset in
                            Button(preset.formatted(format)) {
                                draft = preset.formatted(format)
                                value = preset
                                focused = false
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 24, height: 24)
                    .background(.primary.opacity(0.06), in: Circle())
                    .accessibilityLabel("\(title)预设")
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .markdownStyleSurface(radius: 11)
        }
        .onAppear { draft = value.formatted(format) }
        .onChange(of: value) { _, newValue in
            if !focused { draft = newValue.formatted(format) }
        }
        .onChange(of: draft) { _, text in
            if focused, let number = try? format.parseStrategy.parse(text), number.isFinite, range.contains(number),
               number != value {
                value = number
            }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { commit() }
        }
        .onDisappear {
            if focused { commit() }
        }
    }

    private func commit() {
        if let number = try? format.parseStrategy.parse(draft), number.isFinite {
            value = min(range.upperBound, max(range.lowerBound, number))
        }
        draft = value.formatted(format)
    }
}

struct MarkdownPopupBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        return ZStack {
            LinearGradient(
                colors: dark
                    ? [markdownHexColor(0x133849), markdownHexColor(0x1F2B4D), markdownHexColor(0x362044)]
                    : [markdownHexColor(0xBCEBFA), markdownHexColor(0xDFE6FF), markdownHexColor(0xF6D6F0)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [markdownHexColor(0xA6B5FF).opacity(dark ? 0.46 : 0.82), .clear],
                center: .topTrailing, startRadius: 8, endRadius: 510
            )
            RadialGradient(
                colors: [markdownHexColor(0xF0AECF).opacity(dark ? 0.25 : 0.62), .clear],
                center: .bottomTrailing, startRadius: 12, endRadius: 440
            )
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func markdownSearchButtonStyle(borderless: Bool, prominent: Bool = false) -> some View {
        if borderless {
            buttonStyle(MarkdownToolbarButtonStyle())
        } else {
            appGlassButtonStyle(prominent ? .prominent : .regular)
        }
    }

    func markdownGlassButton(prominent: Bool = false) -> some View {
        appGlassButtonStyle(prominent ? .prominent : .regular)
    }

    @ViewBuilder
    func markdownGlassControl<S: InsettableShape>(
        in shape: S, interactive: Bool = true, clear: Bool = true
    ) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            glassEffect((clear ? Glass.clear : .regular).interactive(interactive), in: shape)
        } else {
            floatingLightGlass(in: shape, interactive: interactive)
        }
    }

    func markdownStyleSurface(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return background(.background.opacity(0.38), in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.27)).allowsHitTesting(false) }
    }
}

struct MarkdownPopupPanel<Content: View, Actions: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 8) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    actions
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .markdownGlassControl(in: RoundedRectangle(cornerRadius: 18), interactive: false, clear: false)
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }
            .background { MarkdownPopupBackdrop().ignoresSafeArea() }
    }
}

extension View {
    @ViewBuilder
    func markdownAdaptiveSheetSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        #endif
    }
}

// MARK: - 行级自选颜色 - v1 - 单实例颜色选择面板降低设置页首开开销
struct MarkdownRoleCustomColorSheet: View {
    let roleTitle: String
    @Binding var selectedColor: Color
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(roleTitle) 自选颜色")
                .font(.headline)
            ColorPicker("颜色", selection: $selectedColor, supportsOpacity: true)
            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "checkmark")
                }
                .appGlassButtonStyle(.prominent)
                .help("完成")
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

// MARK: - 字体选择器 - v1 - 独立搜索选择字体避免主设置页卡顿
struct MarkdownFontSelectorView: View {
    let title: String
    let fontOptions: [MarkdownFontOption]
    @Binding var selectedFontName: String

    @State private var searchText = ""
    @State private var chineseOnly = false

    private var filteredOptions: [MarkdownFontOption] {
        var result = chineseOnly ? fontOptions.filter(\.isChinese) : fontOptions
        if chineseOnly, !result.contains(where: { $0.postScriptName == selectedFontName }) {
            let fallbackName = markdownLocalizedFontDisplayName(postScriptName: selectedFontName)
            result.insert(
                MarkdownFontOption(
                    postScriptName: selectedFontName,
                    displayName: "\(fallbackName)（当前）",
                    isChinese: markdownContainsChinese(fallbackName)
                ),
                at: 0
            )
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { option in
                option.displayName.localizedCaseInsensitiveContains(query) ||
                option.postScriptName.localizedCaseInsensitiveContains(query)
            }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextField("搜索字体", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Toggle("仅中文字体", isOn: $chineseOnly)
                    .toggleStyle(.switch)

                List(filteredOptions) { option in
                    Button {
                        selectedFontName = option.postScriptName
                    } label: {
                        HStack {
                            Text(option.displayName)
                                .lineLimit(1)
                            Spacer()
                            if selectedFontName == option.postScriptName {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
            .padding(16)
            .navigationTitle(title)
        }
        .frame(minWidth: 420, minHeight: 520)
    }
}

// MARK: - 快捷输入设置弹窗 - v2 - 支持规则列表编辑与右键长按删除
struct MarkdownQuickInputSettingsView: View {
    @Binding var settings: MarkdownQuickInputSettings
    let onFinish: () -> Void

    @State private var entryMode: MarkdownShortcutEntryMode = .pair
    @State private var editingSingleRuleID: UUID?
    @State private var editingPairRuleID: UUID?
    @State private var singleTrigger = ""
    @State private var singleReplacement = ""
    @State private var pairOpenTrigger = ""
    @State private var pairCloseTrigger = ""
    @State private var pairOpenReplacement = ""
    @State private var pairCloseReplacement = ""

    var body: some View {
        VStack(spacing: 16) {
            Picker("模式", selection: $entryMode) {
                ForEach(MarkdownShortcutEntryMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 80)
            .padding(.top, 12)

            Group {
                switch entryMode {
                case .single:
                    VStack(spacing: 12) {
                        TextField("输入触发词（如 /1）", text: $singleTrigger)
                            .textFieldStyle(.roundedBorder)
                        TextField("输入替换词（如 ①）", text: $singleReplacement)
                            .textFieldStyle(.roundedBorder)
                    }
                case .pair:
                    VStack(spacing: 12) {
                        TextField("左触发词（如 ///）", text: $pairOpenTrigger)
                            .textFieldStyle(.roundedBorder)
                        TextField("右触发词（如 //）", text: $pairCloseTrigger)
                            .textFieldStyle(.roundedBorder)
                        TextField("左替换词（如 <u>）", text: $pairOpenReplacement)
                            .textFieldStyle(.roundedBorder)
                        TextField("右替换词（如 </u>）", text: $pairCloseReplacement)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .padding(.horizontal, 20)

            List {
                if entryMode == .single, !settings.singleRules.isEmpty {
                    Section("单目规则") {
                        ForEach(sortedSingleRules) { rule in
                            Button {
                                editingSingleRuleID = rule.id
                                editingPairRuleID = nil
                                entryMode = .single
                                singleTrigger = rule.trigger
                                singleReplacement = rule.replacement
                            } label: {
                                HStack {
                                    Text(rule.trigger)
                                    Image(systemName: "arrow.right")
                                        .foregroundStyle(.secondary)
                                    Text(rule.replacement)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("删除", role: .destructive) {
                                    settings.singleRules.removeAll { $0.id == rule.id }
                                    if editingSingleRuleID == rule.id {
                                        clearEntryFields()
                                    }
                                }
                            }
                        }
                    }
                }

                if entryMode == .pair, !settings.pairRules.isEmpty {
                    Section("双目规则") {
                        ForEach(sortedPairRules) { rule in
                            Button {
                                editingPairRuleID = rule.id
                                editingSingleRuleID = nil
                                entryMode = .pair
                                pairOpenTrigger = rule.openTrigger
                                pairCloseTrigger = rule.closeTrigger
                                pairOpenReplacement = rule.openReplacement
                                pairCloseReplacement = rule.closeReplacement
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(rule.openTrigger) / \(rule.closeTrigger)")
                                    Text("\(rule.openReplacement) / \(rule.closeReplacement)")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("删除", role: .destructive) {
                                    settings.pairRules.removeAll { $0.id == rule.id }
                                    if editingPairRuleID == rule.id {
                                        clearEntryFields()
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(maxHeight: 180)

            Spacer()

            HStack(spacing: 14) {
                Button {
                    appendRuleIfNeeded()
                    clearEntryFields()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .appGlassButtonStyle()
                .help("继续添加")

                Button {
                    appendRuleIfNeeded()
                    onFinish()
                } label: {
                    Image(systemName: "checkmark")
                }
                .appGlassButtonStyle(.prominent)
                .help("完成")
            }
            .padding(.bottom, 18)
        }
    }

    private var sortedSingleRules: [MarkdownSingleShortcutRule] {
        settings.singleRules.sorted { lhs, rhs in
            localizedRuleKey(lhs.trigger, lhs.replacement) < localizedRuleKey(rhs.trigger, rhs.replacement)
        }
    }

    private var sortedPairRules: [MarkdownPairShortcutRule] {
        settings.pairRules.sorted { lhs, rhs in
            localizedRuleKey(lhs.openTrigger, lhs.closeTrigger, lhs.openReplacement, lhs.closeReplacement)
                < localizedRuleKey(rhs.openTrigger, rhs.closeTrigger, rhs.openReplacement, rhs.closeReplacement)
        }
    }

    private func appendRuleIfNeeded() {
        switch entryMode {
        case .single:
            let trigger = singleTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = singleReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty, !replacement.isEmpty else { return }
            guard !settings.singleRules.contains(where: { rule in
                rule.id != editingSingleRuleID && rule.trigger == trigger
            }) else { return }
            if let editingSingleRuleID, let index = settings.singleRules.firstIndex(where: { $0.id == editingSingleRuleID }) {
                settings.singleRules[index].trigger = trigger
                settings.singleRules[index].replacement = replacement
            } else {
                settings.singleRules.append(MarkdownSingleShortcutRule(trigger: trigger, replacement: replacement))
            }
            sortSingleRules()
        case .pair:
            let openTrigger = pairOpenTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let closeTrigger = pairCloseTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
            let openReplacement = pairOpenReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
            let closeReplacement = pairCloseReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !openTrigger.isEmpty, !closeTrigger.isEmpty, !openReplacement.isEmpty, !closeReplacement.isEmpty else { return }
            guard !settings.pairRules.contains(where: { rule in
                rule.id != editingPairRuleID
                    && rule.openTrigger == openTrigger
                    && rule.closeTrigger == closeTrigger
            }) else { return }
            if let editingPairRuleID, let index = settings.pairRules.firstIndex(where: { $0.id == editingPairRuleID }) {
                settings.pairRules[index].openTrigger = openTrigger
                settings.pairRules[index].closeTrigger = closeTrigger
                settings.pairRules[index].openReplacement = openReplacement
                settings.pairRules[index].closeReplacement = closeReplacement
            } else {
                settings.pairRules.append(
                    MarkdownPairShortcutRule(
                        openTrigger: openTrigger,
                        closeTrigger: closeTrigger,
                        openReplacement: openReplacement,
                        closeReplacement: closeReplacement
                    )
                )
            }
            sortPairRules()
        }
    }

    private func sortSingleRules() {
        settings.singleRules.sort { lhs, rhs in
            localizedRuleKey(lhs.trigger, lhs.replacement) < localizedRuleKey(rhs.trigger, rhs.replacement)
        }
    }

    private func sortPairRules() {
        settings.pairRules.sort { lhs, rhs in
            localizedRuleKey(lhs.openTrigger, lhs.closeTrigger, lhs.openReplacement, lhs.closeReplacement)
                < localizedRuleKey(rhs.openTrigger, rhs.closeTrigger, rhs.openReplacement, rhs.closeReplacement)
        }
    }

    private func localizedRuleKey(_ parts: String...) -> String {
        parts.joined(separator: "\u{0}").localizedLowercase
    }

    private func clearEntryFields() {
        editingSingleRuleID = nil
        editingPairRuleID = nil
        singleTrigger = ""
        singleReplacement = ""
        pairOpenTrigger = ""
        pairCloseTrigger = ""
        pairOpenReplacement = ""
        pairCloseReplacement = ""
    }
}

// MARK: - 搜索结果模型 - v1 - 存储命中范围与右侧浮窗展示片段
nonisolated struct MarkdownSearchResult: Identifiable, Hashable, Sendable {
    let id: Int
    let range: NSRange
    let snippet: String
}

// MARK: - 搜索结果构建 - v1 - 生成全文命中列表并提取行级片段
nonisolated func markdownBuildSearchResults(in text: String, query: String) -> [MarkdownSearchResult] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty else { return [] }

    let nsText = text as NSString
    var results: [MarkdownSearchResult] = []
    var searchRange = NSRange(location: 0, length: nsText.length)
    var identifier = 0

    while searchRange.location < nsText.length {
        let found = nsText.range(of: normalizedQuery, options: [.caseInsensitive], range: searchRange)
        if found.location == NSNotFound { break }
        let lineRange = nsText.lineRange(for: found)
        var snippet = nsText.substring(with: lineRange)
        snippet = snippet.trimmingCharacters(in: .newlines)
        results.append(MarkdownSearchResult(id: identifier, range: found, snippet: snippet))
        identifier += 1

        let nextLocation = found.location + max(found.length, 1)
        guard nextLocation <= nsText.length else { break }
        searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)
    }

    return results
}

// MARK: - 搜索结果浮窗 - v1 - 右侧显示命中句子并高亮关键词
struct MarkdownSearchFloatingPanelView: View {
    let query: String
    let results: [MarkdownSearchResult]
    let activeIndex: Int?
    let onSelect: (Int) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 16, height: 16)
                }
                .appGlassButtonStyle(.danger)
                Spacer()
            }
            if results.isEmpty {
                Text("无匹配项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(results.enumerated()), id: \.offset) { item in
                            let index = item.offset
                            let result = item.element
                            Button {
                                onSelect(index)
                            } label: {
                                Text(markdownSearchHighlightedSnippet(result.snippet, query: query))
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(index == activeIndex ? Color.blue.opacity(0.16) : Color.clear)
                                    .cornerRadius(6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(10)
        .frame(width: 300)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 2)
    }
}

func markdownSearchHighlightedSnippet(_ snippet: String, query: String) -> AttributedString {
    var attributed = AttributedString(snippet)
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty else { return attributed }

    var searchStart = attributed.startIndex
    while searchStart < attributed.endIndex,
          let range = attributed[searchStart...].range(of: normalizedQuery, options: [.caseInsensitive]) {
        attributed[range].foregroundColor = .blue
        attributed[range].font = .caption.bold()
        searchStart = range.upperBound
    }
    return attributed
}

func markdownFindSearchRanges(in text: NSString, query: String) -> [NSRange] {
    let profileStart = MarkdownEditorPerformanceProbe.start()
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty else { return [] }
    var ranges: [NSRange] = []
    var searchRange = NSRange(location: 0, length: text.length)

    while searchRange.location < text.length {
        let found = text.range(of: normalizedQuery, options: [.caseInsensitive], range: searchRange)
        if found.location == NSNotFound { break }
        ranges.append(found)
        let nextLocation = found.location + max(found.length, 1)
        guard nextLocation <= text.length else { break }
        searchRange = NSRange(location: nextLocation, length: text.length - nextLocation)
    }

    MarkdownEditorPerformanceProbe.end(
        "markdownFindSearchRanges",
        start: profileStart,
        details: "queryLength=\((normalizedQuery as NSString).length),matches=\(ranges.count),utf16=\(text.length)"
    )
    return ranges
}

struct MarkdownOutlineLabel: View {
    let title: String
    let level: Int
    let style: MarkdownDocumentStyle

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var bodySize = 13.0
    @ScaledMetric(relativeTo: .body) private var levelSizeStep = 1.0

    var body: some View {
        let textStyle = level <= 6 ? style.headingStyle(level: level) : style.body
        Text(title)
            .lineLimit(1)
            .font(.system(size: bodySize + Double(max(0, 7 - level)) * levelSizeStep))
            .foregroundStyle(Self.adaptiveColor(textStyle.renderedColor, for: colorScheme))
    }

    private static func adaptiveColor(_ baseColor: Color, for scheme: ColorScheme) -> Color {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        #if os(macOS)
        guard let converted = NSColor(baseColor).usingColorSpace(.sRGB) else { return baseColor }
        converted.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        guard UIColor(baseColor).getRed(&r, green: &g, blue: &b, alpha: &a) else { return baseColor }
        #endif
        let red = min(1, max(0, Double(r)))
        let green = min(1, max(0, Double(g)))
        let blue = min(1, max(0, Double(b)))
        let alpha = min(1, max(0, Double(a)))
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        let brightness = maxC
        let saturation = maxC == 0 ? 0 : delta / maxC

        var hue: Double = 0
        if delta > 0 {
            if maxC == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }

        if saturation < 0.08 {
            let targetBrightness = scheme == .dark ? max(0.84, brightness) : min(0.22, brightness)
            return Color(hue: hue, saturation: saturation, brightness: targetBrightness, opacity: alpha)
        }
        if scheme == .dark {
            let targetBrightness = max(0.76, min(0.95, 0.74 + (1 - brightness) * 0.20))
            let targetSaturation = min(saturation, 0.68)
            return Color(hue: hue, saturation: targetSaturation, brightness: targetBrightness, opacity: alpha)
        } else {
            let targetBrightness = min(0.46, max(0.24, brightness * 0.62))
            let targetSaturation = max(saturation, 0.48)
            return Color(hue: hue, saturation: targetSaturation, brightness: targetBrightness, opacity: alpha)
        }
    }
}

struct MarkdownTOCPanelView: View {
    let headings: [MarkdownHeading]
    let lessonStyle: MarkdownDocumentStyle?
    @Binding var maxLevel: Int
    let allowsReordering: Bool
    let onMove: (MarkdownHeading, MarkdownHeading) -> Void
    let motherDeleteHeadingIDs: Set<MarkdownHeading.ID>
    var onDeleteMother: ((MarkdownHeading) -> Void)?
    let onSelect: (MarkdownHeading) -> Void

    @State private var query = ""
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var visibleHeadings: [MarkdownHeading] {
        searchTerm.isEmpty ? headings : headings.filter { $0.title.localizedStandardContains(searchTerm) }
    }

    @State private var dragScope = UUID().uuidString
    @State private var dropTarget: MarkdownHeading.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text("显示到 H\(maxLevel)")
                Button {
                    maxLevel -= 1
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(maxLevel <= 1)
                .accessibilityLabel("减少目录层级")
                Button {
                    maxLevel += 1
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(maxLevel >= 6)
                .accessibilityLabel("增加目录层级")
            }
            .buttonStyle(MarkdownToolbarButtonStyle())
            if lessonStyle != nil {
                TextField("搜索当前目录", text: $query)
                    .textFieldStyle(.roundedBorder)
            }
            Divider()
            if visibleHeadings.isEmpty {
                Text(searchTerm.isEmpty ? "当前无标题" : "当前目录没有匹配标题")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleHeadings) { heading in
                            if searchTerm.isEmpty, allowsReordering, heading.isTopLevel {
                                row(heading)
                                    .background(dropTarget == heading.id ? Color.accentColor.opacity(0.12) : Color.clear)
                                    .draggable(dragScope + ":" + heading.id)
                                    .dropDestination(for: String.self) { items, _ in
                                        guard items.count == 1, let item = items.first,
                                              let source = headings.first(where: { dragScope + ":" + $0.id == item }),
                                              source != heading, source.isTopLevel, source.level == heading.level else {
                                            return false
                                        }
                                        onMove(source, heading)
                                        return true
                                    } isTargeted: { active in
                                        if active {
                                            dropTarget = heading.id
                                        } else if dropTarget == heading.id {
                                            dropTarget = nil
                                        }
                                    }
                            } else {
                                row(heading)
                            }
                            Divider()
                        }
                    }
                }
            }
        }
        .focusEffectDisabled()
    }

    private var headingOrdinals: [String: Int] {
        var counts = [0, 0, 0]
        var result: [String: Int] = [:]
        for heading in headings where (1...3).contains(heading.level) {
            counts[heading.level - 1] += 1
            for k in heading.level..<3 { counts[k] = 0 }
            result[heading.id] = counts[heading.level - 1]
        }
        return result
    }

    private func row(_ heading: MarkdownHeading) -> some View {
        Button {
            onSelect(heading)
        } label: {
            Group {
                if let lessonStyle {
                    let displayTitle = (1...3).contains(heading.level)
                        ? lessonStyle.prefixedHeadingTitle(heading.title, level: heading.level, ordinal: headingOrdinals[heading.id] ?? 1)
                        : heading.title
                    MarkdownOutlineLabel(title: displayTitle, level: heading.level, style: lessonStyle)
                } else {
                    Text(heading.title)
                        .lineLimit(1)
                }
            }
            .padding(.leading, CGFloat(max(0, heading.level - 1)) * 7)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if motherDeleteHeadingIDs.contains(heading.id), let onDeleteMother {
                Button("母本删除", systemImage: "trash", role: .destructive) { onDeleteMother(heading) }
            }
        }
    }
}

// MARK: - 富文本预览 - v2 - 使用节流与后台解析实现快速富文本渲染
struct MarkdownStyledPreviewView: View {
    let markdownText: String
    let documentStyle: MarkdownDocumentStyle

    @State private var rendered = AttributedString("")
    @State private var renderTask: Task<Void, Never>?
    @State private var renderRevision = 0

    var body: some View {
        ScrollView {
            Text(rendered)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .task {
            await scheduleRender()
        }
        .onChange(of: markdownText) { _, _ in
            Task { await scheduleRender() }
        }
        .onChange(of: documentStyle) { _, _ in
            Task { await scheduleRender() }
        }
    }

    private func scheduleRender() async {
        let scheduleStart = MarkdownEditorPerformanceProbe.start()
        renderTask?.cancel()
        renderRevision += 1
        let revision = renderRevision
        let sourceSnapshot = markdownText
        let styleSnapshot = documentStyle
        MarkdownEditorPerformanceProbe.end(
            "MarkdownStyledPreviewView.scheduleRender",
            start: scheduleStart,
            details: "revision=\(revision),\(MarkdownEditorPerformanceProbe.textDetails(sourceSnapshot))"
        )

        renderTask = Task {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            let renderStart = MarkdownEditorPerformanceProbe.start()
            let value = await styledAttributedStringAsync(from: sourceSnapshot, style: styleSnapshot)
            MarkdownEditorPerformanceProbe.end(
                "MarkdownStyledPreviewView.renderTask",
                start: renderStart,
                details: "revision=\(revision),\(MarkdownEditorPerformanceProbe.textDetails(sourceSnapshot))"
            )
            guard !Task.isCancelled else { return }

            await MainActor.run {
                let applyStart = MarkdownEditorPerformanceProbe.start()
                guard revision == renderRevision else { return }
                rendered = value
                MarkdownEditorPerformanceProbe.end(
                    "MarkdownStyledPreviewView.applyRendered",
                    start: applyStart,
                    details: "revision=\(revision)"
                )
            }
        }
    }
}

// MARK: - 即时渲染模式 - v7 - 单页可编辑富文本源码并支持搜索高亮定位
struct MarkdownInstantRenderModeView: View {
    @Binding var markdownSource: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let preferredScheme: ColorScheme?
    let workingDirectoryURL: URL?
    let documentStyle: MarkdownDocumentStyle
    let quickInputSettings: MarkdownQuickInputSettings
    let searchQuery: String
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge

    var body: some View {
        MarkdownInstantEditorContainer(
            markdownSource: $markdownSource,
            targetUTF16Offset: $targetUTF16Offset,
            workingDirectoryURL: workingDirectoryURL,
            documentStyle: documentStyle,
            quickInputSettings: quickInputSettings,
            searchQuery: searchQuery,
            activeSearchRange: activeSearchRange,
            commitBridge: commitBridge
        )
    }
}

// MARK: - 源码模式视图 - v7 - 使用固定Markdown标准样式渲染并支持搜索高亮定位
struct MarkdownSourceModeView: View {
    @Binding var markdownSource: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let preferredScheme: ColorScheme?
    let workingDirectoryURL: URL?
    let documentStyle: MarkdownDocumentStyle
    let quickInputSettings: MarkdownQuickInputSettings
    let searchQuery: String
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge

    private var sourceStyle: MarkdownDocumentStyle {
        var style = MarkdownDocumentStyle.sourceStandard
        style.courseColorScheme = documentStyle.courseColorScheme
        style.courseBackground = documentStyle.courseBackground
        return style
    }

    var body: some View {
        MarkdownSourceEditorContainer(
            markdownSource: $markdownSource,
            targetUTF16Offset: $targetUTF16Offset,
            workingDirectoryURL: workingDirectoryURL,
            documentStyle: sourceStyle,
            quickInputSettings: quickInputSettings,
            searchQuery: searchQuery,
            activeSearchRange: activeSearchRange,
            commitBridge: commitBridge
        )
    }
}

// MARK: - 双区域Markdown视图 - v1 - 左侧TextKit2编辑右侧Web预览并保留旧即时渲染代码为旧管道
struct MarkdownDualRenderModeView: View {
    @Binding var markdownSource: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let preferredScheme: ColorScheme?
    let workingDirectoryURL: URL?
    let documentStyle: MarkdownDocumentStyle
    let quickInputSettings: MarkdownQuickInputSettings
    let searchQuery: String
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge

    var body: some View {
        HStack(spacing: 0) {
            MarkdownTextKit2PlainModeView(
                markdownSource: $markdownSource,
                targetUTF16Offset: $targetUTF16Offset,
                preferredScheme: preferredScheme,
                workingDirectoryURL: workingDirectoryURL,
                documentStyle: documentStyle,
                quickInputSettings: quickInputSettings,
                searchQuery: searchQuery,
                activeSearchRange: activeSearchRange,
                commitBridge: commitBridge
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            MarkdownWebRenderModeView(
                markdownText: markdownSource.text,
                preferredScheme: preferredScheme,
                documentStyle: documentStyle,
                workingDirectoryURL: workingDirectoryURL
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - TextKit2纯文本基线模式 - v1 - 用于验证大文档原生编辑性能
struct MarkdownTextKit2PlainModeView: View {
    @Binding var markdownSource: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let preferredScheme: ColorScheme?
    let workingDirectoryURL: URL?
    let documentStyle: MarkdownDocumentStyle
    let quickInputSettings: MarkdownQuickInputSettings
    let searchQuery: String
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge
    #if os(macOS)
    @Environment(\.markdownViewportBridge) private var viewportBridge
    #endif

    init(
        markdownSource: Binding<MarkdownEditorSource>,
        targetUTF16Offset: Binding<Int?>,
        preferredScheme: ColorScheme?,
        workingDirectoryURL: URL?,
        documentStyle: MarkdownDocumentStyle,
        quickInputSettings: MarkdownQuickInputSettings,
        searchQuery: String,
        activeSearchRange: NSRange?,
        commitBridge: MarkdownTextKit2CommitBridge
    ) {
        self._markdownSource = markdownSource
        self._targetUTF16Offset = targetUTF16Offset
        self.preferredScheme = preferredScheme
        self.workingDirectoryURL = workingDirectoryURL
        self.documentStyle = documentStyle
        self.quickInputSettings = quickInputSettings
        self.searchQuery = searchQuery
        self.activeSearchRange = activeSearchRange
        self.commitBridge = commitBridge
    }

    var body: some View {
        #if os(macOS)
        if UserDefaults.standard.bool(forKey: "Markdown.miaoyanCore"),
           viewportBridge?.syncsPanes != true {
            MiaoYanNativeMarkdownEditor(source: $markdownSource, targetUTF16Offset: $targetUTF16Offset,
                                        style: documentStyle, commitBridge: commitBridge)
                .padding(8)
        } else {
            MarkdownTextKit2PlainTextEditor(
                source: $markdownSource,
                targetUTF16Offset: $targetUTF16Offset,
                workingDirectoryURL: workingDirectoryURL,
                documentStyle: documentStyle,
                quickInputSettings: quickInputSettings,
                searchQuery: searchQuery,
                activeSearchRange: activeSearchRange,
                scrollSyncBridge: viewportBridge,
                commitBridge: commitBridge
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
        }
        #else
        MarkdownIOSStyledTextEditor(
            text: $markdownSource.text,
            targetUTF16Offset: $targetUTF16Offset,
            documentStyle: documentStyle,
            commitBridge: commitBridge
        )
            .padding(8)
        #endif
    }
}

// MARK: - Web渲染模式视图 - v2 - 以只读Web视图渲染Markdown并映射文档样式
struct MarkdownWebRenderModeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let markdownText: String
    let preferredScheme: ColorScheme?
    let documentStyle: MarkdownDocumentStyle
    let workingDirectoryURL: URL?
    let insertionBridge: MarkdownTextKit2CommitBridge?
    #if os(macOS)
    @Environment(\.markdownViewportBridge) private var viewportBridge
    #endif

    init(
        markdownText: String,
        preferredScheme: ColorScheme?,
        documentStyle: MarkdownDocumentStyle,
        workingDirectoryURL: URL?,
        insertionBridge: MarkdownTextKit2CommitBridge? = nil
    ) {
        self.markdownText = markdownText
        self.preferredScheme = preferredScheme
        self.documentStyle = documentStyle
        self.workingDirectoryURL = workingDirectoryURL
        self.insertionBridge = insertionBridge
    }

    var body: some View {
        #if os(macOS)
        MarkdownWebView(
            markdownText: markdownText,
            preferredScheme: preferredScheme ?? colorScheme,
            documentStyle: documentStyle,
            workingDirectoryURL: workingDirectoryURL,
            scrollSyncBridge: viewportBridge, insertionBridge: insertionBridge
        )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
        #else
        MarkdownWebView(
            markdownText: markdownText,
            preferredScheme: preferredScheme ?? colorScheme,
            documentStyle: documentStyle,
            workingDirectoryURL: workingDirectoryURL,
            scrollSyncBridge: nil, insertionBridge: insertionBridge
        )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(8)
        #endif
    }
}

// MARK: - 编辑器容器 - v6 - 封装源码编辑定位跳转并支持搜索高亮同步
struct MarkdownSourceEditorContainer: View {
    @Binding var markdownSource: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let workingDirectoryURL: URL?
    let documentStyle: MarkdownDocumentStyle
    let quickInputSettings: MarkdownQuickInputSettings
    let searchQuery: String
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge

    var body: some View {
        MarkdownTextKit2PlainModeView(
            markdownSource: $markdownSource,
            targetUTF16Offset: $targetUTF16Offset,
            preferredScheme: nil,
            workingDirectoryURL: workingDirectoryURL,
            documentStyle: documentStyle,
            quickInputSettings: quickInputSettings,
            searchQuery: searchQuery,
            activeSearchRange: activeSearchRange,
            commitBridge: commitBridge
        )
    }
}

// MARK: - 即时编辑容器 - v3 - 封装富文本编辑并同步应用即时样式快捷输入与搜索高亮
struct MarkdownInstantEditorContainer: View {
    @Binding var markdownSource: MarkdownEditorSource
    @Binding var targetUTF16Offset: Int?
    let workingDirectoryURL: URL?
    let documentStyle: MarkdownDocumentStyle
    let quickInputSettings: MarkdownQuickInputSettings
    let searchQuery: String
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge

    var body: some View {
        MarkdownTextKit2PlainModeView(
            markdownSource: $markdownSource,
            targetUTF16Offset: $targetUTF16Offset,
            preferredScheme: nil,
            workingDirectoryURL: workingDirectoryURL,
            documentStyle: documentStyle,
            quickInputSettings: quickInputSettings,
            searchQuery: searchQuery,
            activeSearchRange: activeSearchRange,
            commitBridge: commitBridge
        )
    }
}

// MARK: - 后台渲染工具 - v1 - 使用后台线程生成富文本结果
func styledAttributedStringAsync(from source: String, style: MarkdownDocumentStyle) async -> AttributedString {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            let profileStart = MarkdownEditorPerformanceProbe.start()
            let value = styledAttributedString(from: source, style: style)
            MarkdownEditorPerformanceProbe.end(
                "styledAttributedStringAsync.background",
                start: profileStart,
                details: MarkdownEditorPerformanceProbe.textDetails(source)
            )
            continuation.resume(returning: value)
        }
    }
}

// MARK: - 样式化渲染工具 - v1 - 解析Markdown并按角色映射字体大小颜色
func styledAttributedString(from source: String, style: MarkdownDocumentStyle) -> AttributedString {
    #if os(macOS)
    let profileStart = MarkdownEditorPerformanceProbe.start()
    let attributed = NSAttributedString(markdown: source)
    let mutable = NSMutableAttributedString(attributedString: attributed)
    let fullRange = NSRange(location: 0, length: mutable.length)

    applyRoleStyle(style.body, to: mutable, range: fullRange)

    let renderedText = mutable.string as NSString
    var searchLocation = 0

    for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
        let rawLine = String(line)

        if let headingInfo = parseHeadingLine(rawLine) {
            let styleForHeading = style.headingStyle(level: headingInfo.level)
            if let range = renderedText.range(of: headingInfo.title, options: [], range: NSRange(location: searchLocation, length: max(0, renderedText.length - searchLocation))).validRange {
                applyRoleStyle(styleForHeading, to: mutable, range: range)
                searchLocation = range.location + range.length
            }
            continue
        }

        if let commentText = parseCommentLine(rawLine), !commentText.isEmpty {
            if let range = renderedText.range(of: commentText, options: [], range: NSRange(location: searchLocation, length: max(0, renderedText.length - searchLocation))).validRange {
                applyRoleStyle(style.comment, to: mutable, range: range)
                searchLocation = range.location + range.length
            }
        }
    }

    let result = AttributedString(mutable)
    MarkdownEditorPerformanceProbe.end(
        "styledAttributedString",
        start: profileStart,
        details: "renderedUtf16=\(mutable.length),\(MarkdownEditorPerformanceProbe.textDetails(source))"
    )
    return result
    #else
    return (try? AttributedString(markdown: source)) ?? AttributedString(source)
    #endif
}

private func markdownFormattingRole(heading: Int?, line: String, literal: Bool) -> MarkdownStyleRole {
    guard !literal else { return .plainBody }
    if let heading, (1...6).contains(heading) { return MarkdownStyleRole.headings[heading - 1] }
    if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") { return .comment }
    guard let prefix = markdownSourceHangingPrefix(in: line), !prefix.hasPrefix("#") else { return .plainBody }
    return MarkdownStyleRole.bodyLevels[min(4, prefix.prefix(while: { $0 == " " }).count / 2)]
}

private func markdownSourceHangingPrefix(in line: String) -> String? {
    var headingLevel = 0
    for character in line {
        if character == "#" {
            headingLevel += 1
        } else {
            break
        }
    }
    if headingLevel > 0, headingLevel <= 6 {
        let index = line.index(line.startIndex, offsetBy: headingLevel)
        if index < line.endIndex, line[index] == " " {
            return String(repeating: "#", count: headingLevel) + " "
        }
    }

    let chars = Array(line)
    var index = 0
    while index < chars.count, chars[index] == " " {
        index += 1
    }
    guard index < chars.count else { return nil }

    let leadingIndent = String(chars.prefix(index))
    if chars[index] == "-", index + 1 < chars.count, chars[index + 1] == " " {
        return leadingIndent + "- "
    }

    if chars[index].isNumber {
        let numberStart = index
        var numberEnd = index
        while numberEnd < chars.count, chars[numberEnd].isNumber {
            numberEnd += 1
        }
        if numberEnd + 1 < chars.count, chars[numberEnd] == ".", chars[numberEnd + 1] == " " {
            return leadingIndent + String(chars[numberStart...numberEnd]) + " "
        }
    }

    return nil
}

#if os(macOS)

private func parseHeadingLine(_ line: String) -> (level: Int, title: String)? {
    var level = 0
    for char in line {
        if char == "#" {
            level += 1
        } else {
            break
        }
    }

    guard level > 0, level <= 6 else { return nil }
    let index = line.index(line.startIndex, offsetBy: level)
    guard index < line.endIndex, line[index] == " " else { return nil }

    let title = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
    return title.isEmpty ? nil : (level, title)
}

func parseCommentLine(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix(">") else { return nil }
    return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
}

private func applyRoleStyle(_ style: MarkdownRoleStyle, to text: NSMutableAttributedString, range: NSRange) {
    let font = markdownResolvedFont(name: style.fontName, size: style.fontSize)
    let renderedFont = style.bold == true ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
    var attributes: [NSAttributedString.Key: Any] = [.font: renderedFont, .foregroundColor: NSColor(style.renderedColor)]
    if style.underline == true { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    if style.highlight == true { attributes[.backgroundColor] = NSColor(markdownHexColor(0xF0C847)) }
    text.addAttributes(attributes, range: range)
}

func markdownResolvedFont(name: String, size: Double) -> NSFont {
    if name == appleSystemMonospacedFontName {
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
    return NSFont(name: name, size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
}

func parseHeadingLevelForStyling(in line: String) -> Int? {
    var level = 0
    for char in line {
        if char == "#" {
            level += 1
        } else {
            break
        }
    }
    guard level > 0, level <= 6 else { return nil }
    let index = line.index(line.startIndex, offsetBy: level)
    guard index < line.endIndex, line[index] == " " else { return nil }
    return level
}

private func parseListLevel(in line: String) -> Int? {
    let chars = Array(line)
    var index = 0
    while index < chars.count, chars[index] == " " {
        index += 1
    }
    guard index < chars.count else { return nil }

    let indentLevel = max(0, index / 2)

    if chars[index] == "-", index + 1 < chars.count, chars[index + 1] == " " {
        return indentLevel + 1
    }

    if chars[index].isNumber {
        var numberIndex = index
        while numberIndex < chars.count, chars[numberIndex].isNumber {
            numberIndex += 1
        }
        if numberIndex + 1 < chars.count, chars[numberIndex] == ".", chars[numberIndex + 1] == " " {
            return indentLevel + 1
        }
    }

    return nil
}

private func markdownHangingPrefix(in line: String) -> String? {
    markdownSourceHangingPrefix(in: line)
}

func markdownHeadingIndent(in line: String, enabled: Bool, step: Double = 24) -> CGFloat {
    guard enabled else { return 0 }
    let level = parseHeadingLevelForStyling(in: line) ?? 7
    return CGFloat(max(0, level - 1)) * CGFloat(step)
}

private func markdownHangingParagraphStyle(prefix: String, font: NSFont, baseIndent: CGFloat = 0) -> NSParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.firstLineHeadIndent = baseIndent
    paragraph.headIndent = baseIndent + ceil((prefix as NSString).size(withAttributes: [.font: font]).width)
    return paragraph
}

func markdownHangingParagraphStyle(for line: String, font: NSFont, baseIndent: CGFloat = 0) -> NSParagraphStyle? {
    if let prefix = markdownHangingPrefix(in: line) {
        return markdownHangingParagraphStyle(prefix: prefix, font: font, baseIndent: baseIndent)
    }
    guard baseIndent > 0 else { return nil }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.firstLineHeadIndent = baseIndent
    paragraph.headIndent = baseIndent
    return paragraph
}

private func applyMarkdownHangingIndentStyle(to text: NSMutableAttributedString, rawLine: String, range: NSRange, baseIndent: CGFloat = 0) {
    guard range.length > 0 else { return }
    let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        ?? NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
    guard let paragraph = markdownHangingParagraphStyle(for: rawLine, font: font, baseIndent: baseIndent) else { return }
    text.addAttributes([
        .paragraphStyle: paragraph
    ], range: range)
}

private func parseInlineCodeRanges(in line: String, base: Int) -> [NSRange] {
    let chars = Array(line)
    var ranges: [NSRange] = []
    var index = 0

    while index < chars.count {
        guard chars[index] == "`" else {
            index += 1
            continue
        }

        let start = index
        index += 1
        while index < chars.count, chars[index] != "`" {
            index += 1
        }
        guard index < chars.count else { break }

        let contentStart = start + 1
        let contentLength = max(0, index - contentStart)
        if contentLength > 0 {
            ranges.append(NSRange(location: base + contentStart, length: contentLength))
        }
        index += 1
    }
    return ranges
}

private func parseInlineStrongRanges(in line: String, base: Int) -> [NSRange] {
    let chars = Array(line)
    var ranges: [NSRange] = []
    var index = 0

    while index + 1 < chars.count {
        guard chars[index] == "*", chars[index + 1] == "*" else {
            index += 1
            continue
        }

        let start = index + 2
        index = start
        while index + 1 < chars.count {
            if chars[index] == "*", chars[index + 1] == "*" {
                let length = max(0, index - start)
                if length > 0 {
                    ranges.append(NSRange(location: base + start, length: length))
                }
                index += 2
                break
            }
            index += 1
        }
    }

    return ranges
}

private func parseInlineItalicRanges(in line: String, base: Int) -> [NSRange] {
    let chars = Array(line)
    var ranges: [NSRange] = []
    var index = 0

    while index < chars.count {
        guard chars[index] == "*" else {
            index += 1
            continue
        }

        if (index > 0 && chars[index - 1] == "*") || (index + 1 < chars.count && chars[index + 1] == "*") {
            index += 1
            continue
        }

        let start = index + 1
        index = start
        while index < chars.count {
            if chars[index] == "*" {
                if (index > 0 && chars[index - 1] == "*") || (index + 1 < chars.count && chars[index + 1] == "*") {
                    index += 1
                    continue
                }
                let length = max(0, index - start)
                if length > 0 {
                    ranges.append(NSRange(location: base + start, length: length))
                }
                index += 1
                break
            }
            index += 1
        }
    }

    return ranges
}

private func parseInlineLinkLabelRanges(in line: String, base: Int) -> [NSRange] {
    let chars = Array(line)
    var ranges: [NSRange] = []
    var index = 0

    while index < chars.count {
        guard chars[index] == "[" else {
            index += 1
            continue
        }

        let labelStart = index + 1
        var labelEnd = labelStart
        while labelEnd < chars.count, chars[labelEnd] != "]" {
            labelEnd += 1
        }

        guard labelEnd + 1 < chars.count, chars[labelEnd] == "]", chars[labelEnd + 1] == "(" else {
            index += 1
            continue
        }

        var urlEnd = labelEnd + 2
        while urlEnd < chars.count, chars[urlEnd] != ")" {
            urlEnd += 1
        }

        guard urlEnd < chars.count else {
            index += 1
            continue
        }

        let labelLength = max(0, labelEnd - labelStart)
        if labelLength > 0 {
            ranges.append(NSRange(location: base + labelStart, length: labelLength))
        }
        index = urlEnd + 1
    }

    return ranges
}

private func parseInlineMathRanges(in line: String, base: Int) -> [NSRange] {
    let chars = Array(line)
    var ranges: [NSRange] = []
    var index = 0

    while index < chars.count {
        if chars[index] == "$" {
            let isDouble = index + 1 < chars.count && chars[index + 1] == "$"
            let start = index + (isDouble ? 2 : 1)
            var cursor = start
            while cursor < chars.count {
                if isDouble {
                    if cursor + 1 < chars.count, chars[cursor] == "$", chars[cursor + 1] == "$" {
                        let length = max(0, cursor - start)
                        if length > 0 {
                            ranges.append(NSRange(location: base + start, length: length))
                        }
                        index = cursor + 2
                        break
                    }
                } else if chars[cursor] == "$" {
                    let length = max(0, cursor - start)
                    if length > 0 {
                        ranges.append(NSRange(location: base + start, length: length))
                    }
                    index = cursor + 1
                    break
                }
                cursor += 1
            }
            if cursor >= chars.count {
                break
            }
            continue
        }

        if index + 1 < chars.count, chars[index] == "\\", chars[index + 1] == "(" {
            let start = index + 2
            var cursor = start
            while cursor + 1 < chars.count {
                if chars[cursor] == "\\", chars[cursor + 1] == ")" {
                    let length = max(0, cursor - start)
                    if length > 0 {
                        ranges.append(NSRange(location: base + start, length: length))
                    }
                    index = cursor + 2
                    break
                }
                cursor += 1
            }
            if cursor + 1 >= chars.count {
                break
            }
            continue
        }

        index += 1
    }

    return ranges
}

private func parseInlineHighlightRanges(in line: String, base: Int) -> [NSRange] {
    let chars = Array(line)
    var ranges: [NSRange] = []
    var index = 0

    while index + 1 < chars.count {
        guard chars[index] == "=", chars[index + 1] == "=" else {
            index += 1
            continue
        }

        let start = index + 2
        var cursor = start
        while cursor + 1 < chars.count {
            if chars[cursor] == "=", chars[cursor + 1] == "=" {
                let length = max(0, cursor - start)
                if length > 0 {
                    ranges.append(NSRange(location: base + start, length: length))
                }
                index = cursor + 2
                break
            }
            cursor += 1
        }

        if cursor + 1 >= chars.count {
            break
        }
    }

    return ranges
}

private func parseInlineUnderlineRanges(in line: String, base: Int) -> [NSRange] {
    var ranges: [NSRange] = []
    let nsLine = line as NSString
    let fullRange = NSRange(location: 0, length: nsLine.length)
    guard let regex = try? NSRegularExpression(pattern: "<u>(.*?)</u>", options: [.caseInsensitive]) else {
        return ranges
    }

    regex.enumerateMatches(in: line, options: [], range: fullRange) { result, _, _ in
        guard let result, result.numberOfRanges > 1 else { return }
        let capture = result.range(at: 1)
        guard capture.location != NSNotFound, capture.length > 0 else { return }
        ranges.append(NSRange(location: base + capture.location, length: capture.length))
    }

    return ranges
}

private func parseInlineRegexCaptureRanges(pattern: String, in line: String, base: Int, options: NSRegularExpression.Options = []) -> [NSRange] {
    var ranges: [NSRange] = []
    let nsLine = line as NSString
    let fullRange = NSRange(location: 0, length: nsLine.length)
    guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
        return ranges
    }
    regex.enumerateMatches(in: line, options: [], range: fullRange) { result, _, _ in
        guard let result, result.numberOfRanges > 1 else { return }
        for index in 1..<result.numberOfRanges {
            let capture = result.range(at: index)
            if capture.location != NSNotFound, capture.length > 0 {
                ranges.append(NSRange(location: base + capture.location, length: capture.length))
                break
            }
        }
    }
    return ranges
}

private func parseInlineHTMLTagMatches(
    pattern: String,
    in line: String,
    base: Int,
    options: NSRegularExpression.Options = []
) -> [(full: NSRange, content: NSRange)] {
    let nsLine = line as NSString
    let fullRange = NSRange(location: 0, length: nsLine.length)
    guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
        return []
    }
    return regex.matches(in: line, options: [], range: fullRange).compactMap { result in
        guard result.numberOfRanges > 1 else { return nil }
        let content = result.range(at: 1)
        guard content.location != NSNotFound, content.length > 0 else { return nil }
        return (
            full: NSRange(location: base + result.range.location, length: result.range.length),
            content: NSRange(location: base + content.location, length: content.length)
        )
    }
}

private func hideInlineMarkdownDelimiters(
    in textStorage: NSTextStorage,
    fullRange: NSRange,
    contentRange: NSRange
) {
    let leadingLength = max(0, contentRange.location - fullRange.location)
    let trailingStart = NSMaxRange(contentRange)
    let trailingLength = max(0, NSMaxRange(fullRange) - trailingStart)
    let hiddenAttributes: [NSAttributedString.Key: Any] = [
        .foregroundColor: NSColor.clear,
        .font: NSFont.monospacedSystemFont(ofSize: 0.1, weight: .regular),
        .kern: -2.0,
        .ligature: 0
    ]
    if leadingLength > 0 {
        textStorage.addAttributes(
            hiddenAttributes,
            range: NSRange(location: fullRange.location, length: leadingLength)
        )
    }
    if trailingLength > 0 {
        textStorage.addAttributes(
            hiddenAttributes,
            range: NSRange(location: trailingStart, length: trailingLength)
        )
    }
}

private extension NSRange {
    var validRange: NSRange? {
        location == NSNotFound ? nil : self
    }
}

#endif

#if os(iOS)
// MARK: - iOS富文本编辑器 - v1 - 按文档样式渲染Markdown行级字体颜色字号
private final class MarkdownImagePasteTextView: UITextView {
    var teachingImagePolicy: TeachingMarkdownImagePolicy?

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [
            UIKeyCommand(input: MarkdownNativeShortcuts.key(.plainBody), modifierFlags: .command,
                         action: #selector(enterPlainBody)),
            UIKeyCommand(input: MarkdownNativeShortcuts.key(.continueNumber), modifierFlags: .command,
                         action: #selector(continueNumber))
        ]
    }

    @objc private func enterPlainBody() { applyShortcut(.plainBody) }
    @objc private func continueNumber() { applyShortcut(.continueNumber) }

    private func applyShortcut(_ command: MarkdownNativeShortcuts.Command) {
        guard isEditable, markedTextRange == nil,
              let edit = MarkdownNativeShortcuts.change(command, source: text, selection: selectedRange),
              let start = position(from: beginningOfDocument, offset: edit.range.location),
              let end = position(from: start, offset: edit.range.length),
              let range = textRange(from: start, to: end) else { return }
        replace(range, withText: edit.text)
        selectedRange = NSRange(location: edit.range.location + edit.text.utf16.count, length: 0)
    }

    override func paste(_ sender: Any?) {
        guard let policy = teachingImagePolicy, UIPasteboard.general.hasImages else {
            super.paste(sender)
            return
        }
        guard policy.allows(in: text, replacing: selectedRange),
              let png = UIPasteboard.general.image?.pngData(),
              let token = try? NodeMarkdownImageResourceManager.storeMobileMarkdownImage(png, documentURL: policy.documentURL) else {
            return
        }
        insertText(token)
    }
}

struct MarkdownIOSStyledTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var targetUTF16Offset: Int?
    let documentStyle: MarkdownDocumentStyle
    let commitBridge: MarkdownTextKit2CommitBridge
    @Environment(\.teachingMarkdownImagePolicy) private var imageInsertionPolicy

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, targetUTF16Offset: $targetUTF16Offset,
                    documentStyle: documentStyle, fileURL: commitBridge.documentURL)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = MarkdownImagePasteTextView(usingTextLayoutManager: true)
        textView.teachingImagePolicy = imageInsertionPolicy
        if textView.textLayoutManager == nil {
            textView.isEditable = false
            TeachingDebugLogStore.append("iOS TextKit2 unavailable; editing disabled, no TextKit1 fallback", category: "Markdown.Pipeline", force: true)
        }
        textView.delegate = context.coordinator
        applyCourseAppearance(to: textView)
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 72, right: 10)
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = false
        textView.text = text
        context.coordinator.lastAppliedText = text
        context.coordinator.lastAppliedStyle = documentStyle
        context.coordinator.commitBridge = commitBridge
        context.coordinator.textView = textView
        context.coordinator.applyVisibleStyle()
        context.coordinator.scheduleSyntax(text)
        commitBridge.commitHandler = { [weak coordinator = context.coordinator] in coordinator?.flushBinding() }
        return textView
    }

    private func applyCourseAppearance(to textView: UITextView) {
        textView.backgroundColor = documentStyle.courseBackground.map { UIColor($0.styleColor.0) } ?? .clear
        guard let scheme = documentStyle.courseColorScheme else { return }
        switch scheme {
        case .system: textView.overrideUserInterfaceStyle = .unspecified
        case .light: textView.overrideUserInterfaceStyle = .light
        case .dark: textView.overrideUserInterfaceStyle = .dark
        }
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        (textView as? MarkdownImagePasteTextView)?.teachingImagePolicy = imageInsertionPolicy
        if context.coordinator.documentStyle.courseColorScheme != documentStyle.courseColorScheme
            || context.coordinator.documentStyle.courseBackground != documentStyle.courseBackground {
            applyCourseAppearance(to: textView)
        }
        if textView.textLayoutManager == nil {
            textView.isEditable = false
            TeachingDebugLogStore.append("iOS TextKit2 unavailable; editing disabled, no TextKit1 fallback", category: "Markdown.Pipeline", force: true)
        }
        context.coordinator.documentStyle = documentStyle
        // 输入法组合态不替换全文属性，待提交后再应用样式。
        guard textView.markedTextRange == nil else { return }
        if context.coordinator.lastAppliedStyle != documentStyle {
            context.coordinator.flushBinding()
        }
        if (context.coordinator.lastAppliedText != text && !commitBridge.hasPendingChanges)
            || context.coordinator.lastAppliedStyle != documentStyle {
            let selectedRange = textView.selectedRange
            let preservedOffset = textView.contentOffset
            context.coordinator.isApplyingProgrammaticChange = true
            if context.coordinator.lastAppliedText != text { textView.text = text }
            context.coordinator.applyVisibleStyle()
            context.coordinator.scheduleSyntax(text)
            textView.selectedRange = markdownIOSClampedRange(selectedRange, textLength: (text as NSString).length)
            context.coordinator.isApplyingProgrammaticChange = false
            context.coordinator.lastAppliedText = text
            context.coordinator.lastAppliedStyle = documentStyle
            context.coordinator.restoreContentOffset(preservedOffset, in: textView)
        }

        if !text.isEmpty, !textView.bounds.isEmpty {
            let savedOffset = context.coordinator.viewport.takeInitialOffset()
            if targetUTF16Offset == nil, let savedOffset {
                textView.layoutIfNeeded()
                context.coordinator.restoreContentOffset(
                    CGPoint(x: textView.contentOffset.x, y: savedOffset), in: textView
                )
            }
        }

        if let offset = targetUTF16Offset, context.coordinator.lastConsumedTargetOffset != offset {
            let location = max(0, min(offset, (textView.text as NSString).length))
            let range = NSRange(location: location, length: 0)
            textView.selectedRange = range
            textView.scrollRangeToVisible(range)
            context.coordinator.lastConsumedTargetOffset = offset
            DispatchQueue.main.async {
                targetUTF16Offset = nil
            }
        }
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.flushBinding()
        coordinator.viewport.flush()
        coordinator.commitBridge?.commitHandler = nil
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding private var text: String
        @Binding private var targetUTF16Offset: Int?
        var documentStyle: MarkdownDocumentStyle
        var lastAppliedText = ""
        var lastAppliedStyle: MarkdownDocumentStyle?
        var lastConsumedTargetOffset: Int?
        var isApplyingProgrammaticChange = false
        var pendingEditRange: NSRange?
        fileprivate let viewport: MarkdownNativeViewport
        private var keepsTypingMargin = false
        weak var textView: UITextView?
        var commitBridge: MarkdownTextKit2CommitBridge?
        var pendingBinding: DispatchWorkItem?
        var syntaxGeneration = 0
        var syntaxSnapshot: NormalMarkdownSyntax.Snapshot?
        func scheduleSyntax(_ source: String) {
            syntaxGeneration += 1
            let generation = syntaxGeneration
            Task {
                let snapshot = await Task.detached(priority: .utility) { NormalMarkdownSyntax.parse(source) }.value
                guard generation == syntaxGeneration, let textView, textView.markedTextRange == nil else { return }
                syntaxSnapshot = snapshot
                applyVisibleStyle()
            }
        }
        func applyVisibleStyle() {
            guard !isApplyingProgrammaticChange, let textView, textView.markedTextRange == nil else { return }
            let storage = textView.textStorage
            guard storage.length > 0 else { return }
            var range = NSRange(location: min(textView.selectedRange.location, storage.length - 1), length: 0)
            if let manager = textView.textLayoutManager, let content = manager.textContentManager,
               let viewport = manager.textViewportLayoutController.viewportRange {
                let start = content.offset(from: content.documentRange.location, to: viewport.location)
                let end = content.offset(from: content.documentRange.location, to: viewport.endLocation)
                if start >= 0, end >= start, end <= storage.length { range = NSRange(location: start, length: end - start) }
            }
            range = storage.mutableString.lineRange(for: range)
            guard range.length <= 32_768 else { return }
            let fragment = storage.mutableString.substring(with: range)
            let styled = markdownIOSStyledAttributedString(from: fragment, style: documentStyle, syntax: syntaxSnapshot?.clipped(to: range))
            isApplyingProgrammaticChange = true
            storage.beginEditing()
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attrs, local, _ in
                storage.setAttributes(attrs, range: NSRange(location: range.location + local.location, length: local.length))
            }
            storage.endEditing()
            isApplyingProgrammaticChange = false
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            if textView?.textStorage.length ?? 0 > 0 { viewport.track(scrollView.contentOffset.y) }
            applyVisibleStyle()
        }
        func flushBinding() {
            pendingBinding?.cancel()
            pendingBinding = nil
            guard commitBridge?.hasPendingChanges == true,
                  let textView, textView.markedTextRange == nil else { return }
            let value = textView.text ?? ""
            lastAppliedText = value
            text = value
            commitBridge?.reset()
            scheduleSyntax(value)
        }


        init(
            text: Binding<String>,
            targetUTF16Offset: Binding<Int?>,
            documentStyle: MarkdownDocumentStyle,
            fileURL: URL
        ) {
            self.viewport = MarkdownNativeViewport(fileURL: fileURL)
            _text = text
            _targetUTF16Offset = targetUTF16Offset
            self.documentStyle = documentStyle
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if let policy = (textView as? MarkdownImagePasteTextView)?.teachingImagePolicy,
               NodeMarkdownImageResourceManager.containsImageInsertion(text),
               !policy.allows(in: textView.text, replacing: range, with: text) {
                return false
            }
            pendingEditRange = NSRange(location: range.location, length: (text as NSString).length)
            keepsTypingMargin = !text.isEmpty
            guard text == "\n" else { return true }
            return !applyAutoContinueRule(in: textView, replacementRange: range)
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingProgrammaticChange, textView.markedTextRange == nil else { return }
            syntaxGeneration += 1
            syntaxSnapshot = nil
            let length = textView.textStorage.length
            if length > 0 {
                let affected = markdownIOSClampedRange(pendingEditRange ?? textView.selectedRange, textLength: length)
                let lineRange = textView.textStorage.mutableString.lineRange(for: affected)
                let fragment = lineRange.length <= 32_768 ? textView.textStorage.mutableString.substring(with: lineRange) : ""
                let styled = markdownIOSStyledAttributedString(from: fragment, style: documentStyle)
                isApplyingProgrammaticChange = true
                textView.textStorage.beginEditing()
                styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
                    textView.textStorage.setAttributes(attributes, range: NSRange(location: lineRange.location + range.location, length: range.length))
                }
                textView.textStorage.endEditing()
                isApplyingProgrammaticChange = false
            }
            pendingEditRange = nil
            if keepsTypingMargin, let selection = textView.selectedTextRange, selection.isEmpty {
                let caret = textView.caretRect(for: selection.end)
                let visibleBottom = textView.bounds.maxY - textView.adjustedContentInset.bottom
                let lineHeight = textView.font?.lineHeight ?? 19
                let margin = min(lineHeight * 2.5, textView.bounds.height * 0.2)
                let delta = caret.maxY + margin - visibleBottom
                if delta > 1 {
                    let target = CGPoint(x: textView.contentOffset.x, y: textView.contentOffset.y + delta)
                    textView.setContentOffset(clampedContentOffset(target, in: textView), animated: false)
                }
            }
            keepsTypingMargin = false
            // Assigning the binding does not re-style the text view on its echo.
            lastAppliedStyle = documentStyle
            commitBridge?.markDirty()
            pendingBinding?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.flushBinding() }
            pendingBinding = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingProgrammaticChange else { return }
            applyTypingAttributes(in: textView)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            applyTypingAttributes(in: textView)
        }

        private func applyTypingAttributes(in textView: UITextView) {
            let storage = textView.textStorage.mutableString
            let location = max(0, min(textView.selectedRange.location, max(0, storage.length - 1)))
            let line = storage.length > 0 ? storage.substring(with: storage.lineRange(for: NSRange(location: location, length: 0))) : ""
            let style = markdownIOSRoleStyle(forLine: line, documentStyle: documentStyle)
            textView.typingAttributes = markdownIOSTextAttributes(
                for: style, line: line,
                progressivelyIndentHeadings: documentStyle.progressivelyIndentHeadings,
                progressiveIndentStep: documentStyle.progressiveIndentStep
            )
        }

        private func applyAutoContinueRule(in textView: UITextView, replacementRange: NSRange) -> Bool {
            guard replacementRange.length == 0 else { return false }

            let nsText = textView.textStorage.mutableString
            let caret = max(0, min(replacementRange.location, nsText.length))
            let lineAnchor = max(0, min(caret > 0 ? caret - 1 : caret, nsText.length))
            let lineRange = nsText.lineRange(for: NSRange(location: lineAnchor, length: 0))

            var line = nsText.substring(with: lineRange)
            if line.hasSuffix("\n") { line.removeLast() }

            guard caret == lineRange.location + (line as NSString).length else { return false }
            guard let marker = markdownIOSAutoContinueMarker(in: line) else { return false }

            if marker.hasContent {
                let insertion = "\n\(marker.nextMarker)"
                let nextSelection = NSRange(location: caret + (insertion as NSString).length, length: 0)
                replaceLocalEdit(replacementRange, with: insertion, selectedRange: nextSelection, in: textView)
                textView.scrollRangeToVisible(nextSelection)
            } else {
                let markerRange = NSRange(location: lineRange.location, length: marker.markerLength)
                let nextSelection = NSRange(location: max(0, caret - marker.markerLength), length: 0)
                replaceLocalEdit(markerRange, with: "", selectedRange: nextSelection, in: textView)
            }
            return true
        }

        private func replaceLocalEdit(_ range: NSRange, with replacement: String, selectedRange: NSRange, in textView: UITextView) {
            let old = textView.textStorage.mutableString.substring(with: range)
            let oldSelection = textView.selectedRange
            let inverse = NSRange(location: range.location, length: replacement.utf16.count)
            textView.undoManager?.registerUndo(withTarget: self) { target in
                target.replaceLocalEdit(inverse, with: old, selectedRange: oldSelection, in: textView)
            }
            isApplyingProgrammaticChange = true
            textView.textStorage.replaceCharacters(in: range, with: replacement)
            textView.selectedRange = selectedRange
            isApplyingProgrammaticChange = false
            pendingEditRange = inverse
            textViewDidChange(textView)
            applyTypingAttributes(in: textView)
        }

        func restoreContentOffset(_ offset: CGPoint, in textView: UITextView) {
            let normalizedOffset = clampedContentOffset(offset, in: textView)
            guard textView.contentOffset != normalizedOffset else { return }
            textView.setContentOffset(normalizedOffset, animated: false)
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                let asyncOffset = self.clampedContentOffset(offset, in: textView)
                if textView.contentOffset != asyncOffset {
                    textView.setContentOffset(asyncOffset, animated: false)
                }
            }
        }

        private func clampedContentOffset(_ offset: CGPoint, in textView: UITextView) -> CGPoint {
            let minX = -textView.adjustedContentInset.left
            let minY = -textView.adjustedContentInset.top
            let maxX = max(minX, textView.contentSize.width - textView.bounds.width + textView.adjustedContentInset.right)
            let maxY = max(minY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
            return CGPoint(
                x: min(max(offset.x, minX), maxX),
                y: min(max(offset.y, minY), maxY)
            )
        }
    }
}

private func markdownIOSAutoContinueMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
    if let numbered = markdownIOSNumberedAutoContinueMarker(in: line) {
        return numbered
    }
    return markdownIOSFixedAutoContinueMarker(in: line, markerBody: "- ")
}

private func markdownIOSNumberedAutoContinueMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
    let chars = Array(line)
    var index = 0

    while index < chars.count, chars[index] == " " { index += 1 }

    let numberStart = index
    while index < chars.count, chars[index].isNumber { index += 1 }
    guard index > numberStart else { return nil }
    guard index < chars.count, chars[index] == "." else { return nil }
    guard index + 1 < chars.count, chars[index + 1] == " " else { return nil }

    let number = Int(String(chars[numberStart..<index])) ?? 1
    let content = String(chars[(index + 2)...]).trimmingCharacters(in: .whitespaces)
    let indent = String(chars[0..<numberStart])
    return ("\(indent)\(number + 1). ", index + 2, !content.isEmpty)
}

private func markdownIOSFixedAutoContinueMarker(in line: String, markerBody: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
    let indentCount = line.prefix { $0 == " " }.count
    let indent = String(repeating: " ", count: indentCount)
    let remaining = String(line.dropFirst(indentCount))
    guard remaining.hasPrefix(markerBody) else { return nil }

    let markerLength = indentCount + markerBody.count
    let content = String(remaining.dropFirst(markerBody.count)).trimmingCharacters(in: .whitespaces)
    return (indent + markerBody, markerLength, !content.isEmpty)
}

private func markdownIOSStyledAttributedString(from source: String, style: MarkdownDocumentStyle, syntax providedSyntax: NormalMarkdownSyntax.Snapshot? = nil) -> NSAttributedString {
    let nsText = source as NSString
    let attributed = NSMutableAttributedString(string: source)
    guard nsText.length > 0 else {
        attributed.addAttributes(markdownIOSTextAttributes(for: style.body), range: NSRange(location: 0, length: 0))
        return attributed
    }

    let syntax = providedSyntax ?? NormalMarkdownSyntax.parse(source)
    let headings = Dictionary(syntax.headings.map { ($0.offset, $0.level) }, uniquingKeysWith: { first, _ in first })
    var cursor = 0
    while cursor < nsText.length {
        let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
        let rawLine = nsText.substring(with: lineRange).trimmingCharacters(in: .newlines)
        let role = markdownFormattingRole(heading: headings[lineRange.location], line: rawLine, literal: syntax.isLiteral(at: lineRange.location))
        let roleStyle = style.renderedRole(role)
        attributed.addAttributes(
            markdownIOSTextAttributes(
                for: roleStyle,
                line: rawLine,
                progressivelyIndentHeadings: style.progressivelyIndentHeadings,
                progressiveIndentStep: style.progressiveIndentStep
            ),
            range: lineRange
        )

        let next = NSMaxRange(lineRange)
        if next <= cursor { break }
        cursor = next
    }
    for span in syntax.spans where NSMaxRange(span.range) <= attributed.length {
        switch span.kind {
        case .code: attributed.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: CGFloat(style.body.fontSize), weight: .regular), range: span.range)
        case .strong: attributed.addAttribute(.font, value: UIFont.boldSystemFont(ofSize: CGFloat(style.body.fontSize)), range: span.range)
        case .emphasis: attributed.addAttribute(.font, value: UIFont.italicSystemFont(ofSize: CGFloat(style.body.fontSize)), range: span.range)
        case .link: attributed.addAttributes([.foregroundColor: UIColor.systemBlue, .underlineStyle: NSUnderlineStyle.single.rawValue], range: span.range)
        }
    }
    return attributed
}

private func markdownIOSRoleStyle(at location: Int, in source: String, documentStyle: MarkdownDocumentStyle) -> MarkdownRoleStyle {
    let nsText = source as NSString
    guard nsText.length > 0 else { return documentStyle.body }
    let safeLocation = max(0, min(location, max(0, nsText.length - 1)))
    let lineRange = nsText.lineRange(for: NSRange(location: safeLocation, length: 0))
    let rawLine = nsText.substring(with: lineRange).trimmingCharacters(in: .newlines)
    return markdownIOSRoleStyle(forLine: rawLine, documentStyle: documentStyle)
}

private func markdownIOSRoleStyle(forLine line: String, documentStyle: MarkdownDocumentStyle) -> MarkdownRoleStyle {
    if let headingLevel = markdownIOSHeadingLevel(in: line) {
        return documentStyle.headingStyle(level: headingLevel)
    }
    if markdownIOSIsCommentLine(line) {
        return documentStyle.comment
    }
    return documentStyle.body
}

private func markdownIOSHeadingLevel(in line: String) -> Int? {
    var level = 0
    for character in line {
        if character == "#" {
            level += 1
        } else {
            break
        }
    }
    guard level > 0, level <= 6 else { return nil }
    let index = line.index(line.startIndex, offsetBy: level)
    guard index < line.endIndex, line[index] == " " else { return nil }
    return level
}

private func markdownIOSIsCommentLine(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
}

private func markdownIOSLineText(at location: Int, in source: String) -> String {
    let nsText = source as NSString
    guard nsText.length > 0 else { return "" }
    let safeLocation = max(0, min(location, max(0, nsText.length - 1)))
    let lineRange = nsText.lineRange(for: NSRange(location: safeLocation, length: 0))
    return nsText.substring(with: lineRange).trimmingCharacters(in: .newlines)
}

private func markdownIOSTextAttributes(for style: MarkdownRoleStyle, line: String? = nil, progressivelyIndentHeadings: Bool = false, progressiveIndentStep: Double = 24) -> [NSAttributedString.Key: Any] {
    let baseFont = markdownIOSResolvedFont(name: style.fontName, size: style.fontSize)
    let boldDescriptor = style.bold == true ? baseFont.fontDescriptor.withSymbolicTraits(.traitBold) : nil
    let font = boldDescriptor.map { UIFont(descriptor: $0, size: baseFont.pointSize) } ?? baseFont
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    if let line {
        let headingLevel = markdownIOSHeadingLevel(in: line) ?? 7
        let baseIndent = progressivelyIndentHeadings
            ? CGFloat(max(0, headingLevel - 1)) * CGFloat(progressiveIndentStep)
            : 0
        paragraph.firstLineHeadIndent = baseIndent
        paragraph.headIndent = baseIndent
        if let prefix = markdownSourceHangingPrefix(in: line) {
            paragraph.headIndent += ceil((prefix as NSString).size(withAttributes: [.font: font]).width)
        }
    }
    var attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: UIColor(style.renderedColor),
        .paragraphStyle: paragraph
    ]
    if style.underline == true { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
    if style.highlight == true {
        attributes[.backgroundColor] = UIColor(markdownHexColor(0xF0C847))
    } else if style.backgroundBand == true {
        attributes[.backgroundColor] = UIColor(style.renderedColor).withAlphaComponent(0.16)
    }
    return attributes
}

private func markdownIOSResolvedFont(name: String, size: Double) -> UIFont {
    let pointSize = CGFloat(size)
    if name == appleSystemMonospacedFontName {
        return UIFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
    }
    return UIFont(name: name, size: pointSize) ?? UIFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
}

private func markdownIOSClampedRange(_ range: NSRange, textLength: Int) -> NSRange {
    let location = max(0, min(range.location, textLength))
    let length = max(0, min(range.length, textLength - location))
    return NSRange(location: location, length: length)
}
#endif

#if os(macOS) || os(iOS)

// MARK: - Web渲染块模型 - v2 - 定义块级缓存中的源文本与稳定哈希
struct MarkdownWebBlock {
    let raw: String
    let hash: Int
    let startLine: Int
    let headingOrdinals: [Int]
}

#if os(macOS) || os(iOS)
// MARK: - 双区域滚动同步桥 - v1 - 以源文本行号作为左右区域共同锚点
enum MarkdownDualScrollSource {
    case textKit2
    case web
}

final class MarkdownDualScrollSyncBridge: ObservableObject {
    let updates = PassthroughSubject<Void, Never>()
    private(set) var token = 0
    private(set) var modeEpoch = 0
    private(set) var source: MarkdownDualScrollSource?
    private(set) var sourceLine: Int?
    private(set) var syncsPanes: Bool
    var readNativeLine: (() -> Int?)?

    init(syncsPanes: Bool) {
        self.syncsPanes = syncsPanes
    }

    func switchMode(syncsPanes: Bool) {
        if source != .web, let line = readNativeLine?() { sourceLine = line }
        readNativeLine = nil
        modeEpoch &+= 1
        token &+= 1
        source = nil
        self.syncsPanes = syncsPanes
    }

    func publish(source: MarkdownDualScrollSource, sourceLine: Int, epoch: Int) {
        guard epoch == modeEpoch else { return }
        let line = max(0, sourceLine)
        guard self.sourceLine != line || self.source != source else { return }
        self.source = source
        self.sourceLine = line
        token &+= 1
        if syncsPanes { updates.send(()) }
    }
}

private struct MarkdownViewportBridgeKey: EnvironmentKey {
    static let defaultValue: MarkdownDualScrollSyncBridge? = nil
}

private extension EnvironmentValues {
    var markdownViewportBridge: MarkdownDualScrollSyncBridge? {
        get { self[MarkdownViewportBridgeKey.self] }
        set { self[MarkdownViewportBridgeKey.self] = newValue }
    }
}
#endif

// MARK: - Web渲染容器 - v2 - 使用固定页面和JS补丁执行只读Web渲染
struct MarkdownWebView {
    let markdownText: String
    let preferredScheme: ColorScheme?
    let documentStyle: MarkdownDocumentStyle
    let workingDirectoryURL: URL?
    let scrollSyncBridge: MarkdownDualScrollSyncBridge?
    let insertionBridge: MarkdownTextKit2CommitBridge?

    private func connectInsertionPosition(to webView: WKWebView) {
        insertionBridge?.readInsertionLine = { [weak webView] in
            guard let webView else { return nil }
            return (try? await webView.evaluateJavaScript("window.markdownRenderer.lessonInsertionLine()")) as? Int
        }
    }
}

#if os(macOS)
extension MarkdownWebView: NSViewRepresentable {
    func makeCoordinator() -> MarkdownWebRenderCoordinator {
        MarkdownWebRenderCoordinator(scrollSyncBridge: scrollSyncBridge)
    }

    func makeNSView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeWebView(workingDirectoryURL: workingDirectoryURL)
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.update(
            webView: webView,
            source: markdownText,
            style: documentStyle,
            preferredScheme: preferredScheme,
            scrollSyncBridge: scrollSyncBridge,
            forceBootstrap: true
        )
        connectInsertionPosition(to: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: nsView,
            source: markdownText,
            style: documentStyle,
            preferredScheme: preferredScheme,
            scrollSyncBridge: scrollSyncBridge,
            forceBootstrap: false
        )
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: MarkdownWebRenderCoordinator) {
        coordinator.teardown()
    }
}
#elseif os(iOS)
extension MarkdownWebView: UIViewRepresentable {
    func makeCoordinator() -> MarkdownWebRenderCoordinator {
        MarkdownWebRenderCoordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = context.coordinator.makeWebView(workingDirectoryURL: workingDirectoryURL)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        context.coordinator.update(
            webView: webView,
            source: markdownText,
            style: documentStyle,
            preferredScheme: preferredScheme,
            scrollSyncBridge: nil,
            forceBootstrap: true
        )
        connectInsertionPosition(to: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: uiView,
            source: markdownText,
            style: documentStyle,
            preferredScheme: preferredScheme,
            scrollSyncBridge: nil,
            forceBootstrap: false
        )
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: MarkdownWebRenderCoordinator) {
        coordinator.teardown()
    }
}
#endif

// MARK: - Web渲染协调器 - v3 - 执行节流解析缓存命中并最小化主线程提交
final class MarkdownWebRenderCoordinator: NSObject {
    private weak var webView: WKWebView?
    private var pendingWorkItem: DispatchWorkItem?
    private var lastSource = ""
    private var cachedBlocks: [MarkdownWebBlock] = []
    private var renderGeneration = 0
    private var latestRequestedSource = ""
    private var bootstrapLoaded = false
    private var pendingScript: String?
    private var styleSignature = ""
    private var schemeSignature = ""
    #if os(macOS)
    private weak var scrollSyncBridge: MarkdownDualScrollSyncBridge?
    private var lastAppliedScrollSyncToken: Int = -1
    private var scrollSyncSubscription: AnyCancellable?
    private var scrollModeEpoch: Int?

    init(scrollSyncBridge: MarkdownDualScrollSyncBridge? = nil) {
        self.scrollSyncBridge = scrollSyncBridge
        self.scrollModeEpoch = scrollSyncBridge?.modeEpoch
        super.init()
        scrollSyncSubscription = scrollSyncBridge?.updates.receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, let webView = self.webView else { return }
            self.applyExternalScrollSyncIfNeeded(on: webView)
        }
    }
    #endif

    private var usesLocalImages = false
    func makeWebView(workingDirectoryURL: URL?) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        if let workingDirectoryURL {
            configuration.setURLSchemeHandler(
                MarkdownLocalImageLoader(directory: workingDirectoryURL), forURLScheme: "ateaching-md-image"
            )
            usesLocalImages = true
        }
        #if os(macOS)
        configuration.userContentController.add(self, name: "markdownScrollSync")
        configuration.userContentController.add(self, name: "markdownScrollTrace")
        #endif
        let instance = WKWebView(frame: .zero, configuration: configuration)
        self.webView = instance
        return instance
    }

    func teardown() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        renderGeneration += 1
        #if os(macOS)
        scrollSyncSubscription?.cancel()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "markdownScrollSync")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "markdownScrollTrace")
        #endif
        webView?.navigationDelegate = nil
        webView = nil
    }

    func update(
        webView: WKWebView,
        source: String,
        style: MarkdownDocumentStyle,
        preferredScheme: ColorScheme?,
        scrollSyncBridge: MarkdownDualScrollSyncBridge? = nil,
        forceBootstrap: Bool
    ) {
        let profileStart = MarkdownEditorPerformanceProbe.start()
        self.webView = webView
        latestRequestedSource = source
        #if os(macOS)
        self.scrollSyncBridge = scrollSyncBridge
        #endif
        let newStyleSignature = markdownWebStyleSignature(style)
        let newSchemeSignature = preferredScheme == .dark ? "dark" : "light"

        if forceBootstrap || newStyleSignature != styleSignature || newSchemeSignature != schemeSignature {
            styleSignature = newStyleSignature
            schemeSignature = newSchemeSignature
            bootstrapLoaded = false
            #if os(macOS)
            lastAppliedScrollSyncToken = -1
            #endif
            pendingScript = nil
            cachedBlocks = []
            lastSource = ""
            webView.navigationDelegate = self
            webView.loadHTMLString(
                markdownWebBootstrapHTML(style: style, preferredScheme: preferredScheme, usesLocalImages: usesLocalImages),
                baseURL: Bundle.main.resourceURL
            )
            MarkdownEditorPerformanceProbe.end(
                "MarkdownWebRenderCoordinator.bootstrap",
                start: profileStart,
                details: "forceBootstrap=\(forceBootstrap),\(MarkdownEditorPerformanceProbe.textDetails(source))"
            )
        }

        guard source != lastSource else {
            MarkdownEditorPerformanceProbe.end(
                "MarkdownWebRenderCoordinator.update.unchanged",
                start: profileStart,
                details: MarkdownEditorPerformanceProbe.textDetails(source)
            )
            return
        }
        pendingWorkItem?.cancel()
        renderGeneration += 1
        let generation = renderGeneration

        let sourceSnapshot = source
        let blocksSnapshot = cachedBlocks
        let includesPrefixes = style.showsLevelPrefixes

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let backgroundStart = MarkdownEditorPerformanceProbe.start()
            let nextBlocks = markdownWebRenderBlocks(
                source: sourceSnapshot, previousBlocks: blocksSnapshot, includesPrefixes: includesPrefixes
            )
            let script = markdownWebBuildPatchScript(previousBlocks: blocksSnapshot, nextBlocks: nextBlocks)
            MarkdownEditorPerformanceProbe.end(
                "MarkdownWebRenderCoordinator.backgroundPatch",
                start: backgroundStart,
                details: "previousBlocks=\(blocksSnapshot.count),nextBlocks=\(nextBlocks.count),\(MarkdownEditorPerformanceProbe.textDetails(sourceSnapshot))"
            )

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard generation == self.renderGeneration, self.latestRequestedSource == sourceSnapshot else { return }
                let applyStart = MarkdownEditorPerformanceProbe.start()
                self.lastSource = sourceSnapshot
                self.cachedBlocks = nextBlocks
                if self.bootstrapLoaded {
                    webView.evaluateJavaScript(script)
                    #if os(macOS)
                    self.applyExternalScrollSyncIfNeeded(on: webView)
                    #endif
                } else {
                    self.pendingScript = script
                }
                MarkdownEditorPerformanceProbe.end(
                    "MarkdownWebRenderCoordinator.applyPatch",
                    start: applyStart,
                    details: "bootstrapLoaded=\(self.bootstrapLoaded),scriptUtf16=\((script as NSString).length)"
                )
            }
        }

        pendingWorkItem = workItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.16, execute: workItem)
        MarkdownEditorPerformanceProbe.end(
            "MarkdownWebRenderCoordinator.update",
            start: profileStart,
            details: MarkdownEditorPerformanceProbe.textDetails(source)
        )
    }
}

extension MarkdownWebRenderCoordinator: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        decisionHandler(markdownWebLinkPolicy(action, in: webView))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bootstrapLoaded = true
        if let pendingScript {
            webView.evaluateJavaScript(pendingScript)
            self.pendingScript = nil
        }
        #if os(macOS)
        applyExternalScrollSyncIfNeeded(on: webView)
        #endif
    }
}

#if os(macOS)
extension MarkdownWebRenderCoordinator: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "markdownScrollTrace" {
            guard message.frameInfo.isMainFrame, let webView = message.webView,
                  let fields = message.body as? [String: Any] else { return }
            let numericKeys = ["from", "target", "actual", "wheel", "height", "viewport", "estimated", "first", "last", "blocks", "correctionAge"]
            let values = numericKeys.compactMap { key in (fields[key] as? NSNumber).map { "\(key)=\($0)" } }
            let stages = ["measure", "sourceJump", "codeJump", "centerJump", "patch", "resize", "reverse", "suppressed"]
            let stage = (fields["stage"] as? String).flatMap { stages.contains($0) ? $0 : nil } ?? "unknown"
            let correction = fields["correction"] as? [String: Any]
            let reason = (correction?["reason"] as? String).flatMap { stages.contains($0) ? $0 : nil } ?? "none"
            let target = correction?["target"] as? NSNumber
            TeachingDebugLogStore.append("view=\(ObjectIdentifier(webView)) stage=\(stage) lastCorrection=\(reason) lastTarget=\(target?.stringValue ?? "-") " + values.joined(separator: " "),
                                         category: "Markdown.WebScroll", force: true)
            return
        }
        guard message.name == "markdownScrollSync" else { return }
        let line: Int?
        if let number = message.body as? NSNumber {
            line = number.intValue
        } else if let value = message.body as? Int {
            line = value
        } else {
            line = nil
        }
        guard let line else { return }
        guard let scrollModeEpoch else { return }
        scrollSyncBridge?.publish(source: .web, sourceLine: line, epoch: scrollModeEpoch)
    }

    private func applyExternalScrollSyncIfNeeded(on webView: WKWebView) {
        guard bootstrapLoaded, let bridge = scrollSyncBridge, bridge.modeEpoch == scrollModeEpoch,
              bridge.source != .web || lastAppliedScrollSyncToken == -1,
              let line = bridge.sourceLine,
              bridge.token != lastAppliedScrollSyncToken else { return }
        lastAppliedScrollSyncToken = bridge.token
        webView.evaluateJavaScript("window.markdownRenderer && window.markdownRenderer.scrollToSourceLine && window.markdownRenderer.scrollToSourceLine(\(line));")
    }
}
#endif

// MARK: - Web壳页面生成 - v4 - 生成固定HTML壳并补充高亮样式规范
func markdownWebBootstrapHTML(
    style: MarkdownDocumentStyle, preferredScheme: ColorScheme?, usesLocalImages: Bool = false,
    embedsKaTeXFonts: Bool = false
) -> String {
    let highlightedLevels = MarkdownStyleRole.layoutRoles.enumerated().compactMap { index, role in
        style.style(for: role).highlight == true ? String(index + 1) : nil
    }.joined(separator: " ")
    let classes = preferredScheme == .dark ? "dark" : ""
    let prefixes = style.encodedLevelPrefixes
    let properties = style.webLayoutProperties.sorted { $0.key < $1.key }
        .map { "\($0.key):\($0.value)" }.joined(separator: ";")
    let layouts = MarkdownStyleRole.layoutRoles.enumerated().map { index, role -> String in
        let level = index + 1
        let typography = style.style(for: role)
        let font = markdownWebCSSFontFamily(typography.fontName)
        let color = markdownWebRoleColor(typography, preferredScheme: preferredScheme)
        return """
        #md-root [data-md-layout="\(level)"] {
          --md-before: var(--layout-\(level)-before, 0px);
          --md-after: var(--layout-\(level)-after, 0px);
          --md-height: var(--layout-\(level)-height, 1.62);
          --md-indent: var(--layout-\(level)-indent, 0px);
          --md-row-align: var(--layout-\(level)-align, start);
          --md-band: var(--layout-\(level)-band, none);
          --md-weight: var(--layout-\(level)-weight, 400);
          --md-decoration: var(--layout-\(level)-decoration, none);
          --md-level-highlight: var(--layout-\(level)-highlight, transparent);
          --lecture-web-number: var(--lecture-num-\(level));
          font-family: \(font); font-size: \(typography.fontSize)px; color: \(color);
        }
        """
    }.joined(separator: "\n")
    let kp = style.lectureLayout.knowledgePoints ?? MarkdownLectureLayout.KnowledgePointAppearance()
    let kpLabels = kp.encodedLabels
    let sharedCSS = markdownWebAssetURL(fileName: "markdown-shared.css")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    return """
    <!doctype html>
    <html class="\(classes)">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <style>
      \(sharedCSS)
      :root, :root.dark { \(properties); color-scheme: \(preferredScheme == .dark ? "dark" : "light"); }
      body { margin: 0; padding: 0; background: var(--paper); }
      #md-root {
        font-family: \(markdownWebCSSFontFamily(style.body.fontName));
        font-size: \(style.body.fontSize)px;
        color: \(markdownWebRoleColor(style.body, preferredScheme: preferredScheme));
      }
      \(layouts)
      #md-root input[type=checkbox] { margin-inline-end: 0.4em; }
      #md-root .md-mermaid { overflow-x: auto; }
      #md-root .md-mermaid svg { display: block; max-width: 100%; height: auto; }
      </style>
      \(markdownWebInlineKaTeXStyleTag(embedsFonts: embedsKaTeXFonts))
      \(markdownWebInlineScriptTag(fileName: "katex.min.js"))
      \(markdownWebInlineScriptTag(fileName: "mhchem.min.js"))
      \(markdownWebInlineScriptTag(fileName: "marked.min.js"))
      \(markdownWebScriptTag(fileName: "mermaid.min.js"))
      \(markdownWebInlineScriptTag(fileName: "markdown-content.js"))
      \(markdownWebInlineScriptTag(fileName: "markdown-renderer.js"))
    </head>
    <body><div id="md-root" data-local-images="\(usesLocalImages)" data-lecture-layout="\(style.showsLessonHeadingBands)" data-level-highlights="\(highlightedLevels)" data-level-prefixes="\(prefixes)" data-kp-show-editor="\(kp.showInEditor)" data-kp-show-export="\(kp.showInExport)" data-kp-shape="\(kp.badgeShape.rawValue)" data-kp-labels="\(kpLabels)"></div></body>
    </html>
    """
}

// MARK: - Web样式签名 - v1 - 生成样式配置签名用于判断是否需要重建壳页面
func markdownWebStyleSignature(_ style: MarkdownDocumentStyle) -> String {
    let layout = style.webLayoutProperties.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }
    let roles = MarkdownStyleRole.layoutRoles.flatMap { role in
        let typography = style.style(for: role)
        return [typography.fontName, String(typography.fontSize), markdownWebRoleColorSignature(typography)]
    }
    return ([String(style.showsLessonHeadingBands), style.encodedLevelPrefixes] + layout + roles).joined(separator: "|")
}

// MARK: - Web块渲染器 - v2 - 基于块级缓存与邻接重算生成Markdown块列表
func markdownWebRenderBlocks(
    source: String, previousBlocks: [MarkdownWebBlock], includesPrefixes: Bool = false
) -> [MarkdownWebBlock] {
    let profileStart = MarkdownEditorPerformanceProbe.start()
    let syntax = NormalMarkdownSyntax.parse(source)
    let sourceBlocks = syntax.blocks.map(\.preview)
    let sourceBlockStartLines = syntax.blocks.map(\.startLine)
    let headingOrdinals = includesPrefixes ? syntax.headingOrdinals() : []
    var headingIndex = 0

    var changedIndexes = Set<Int>()
    let commonCount = min(sourceBlocks.count, previousBlocks.count)
    for index in 0..<commonCount where sourceBlocks[index] != previousBlocks[index].raw {
        changedIndexes.insert(index)
    }
    if sourceBlocks.count != previousBlocks.count {
        for index in commonCount..<sourceBlocks.count {
            changedIndexes.insert(index)
        }
    }
    let baseChanged = changedIndexes
    for index in baseChanged {
        if index > 0 { changedIndexes.insert(index - 1) }
        if index + 1 < sourceBlocks.count { changedIndexes.insert(index + 1) }
    }

    var result: [MarkdownWebBlock] = []
    result.reserveCapacity(sourceBlocks.count)
    for index in sourceBlocks.indices {
        let nextLine = sourceBlockStartLines.indices.contains(index + 1) ? sourceBlockStartLines[index + 1] : Int.max
        var blockOrdinals: [Int] = []
        while headingIndex < headingOrdinals.count, headingOrdinals[headingIndex].line < nextLine {
            blockOrdinals.append(headingOrdinals[headingIndex].ordinal)
            headingIndex += 1
        }
        if index < previousBlocks.count, !changedIndexes.contains(index), sourceBlocks[index] == previousBlocks[index].raw {
            result.append(MarkdownWebBlock(
                raw: previousBlocks[index].raw,
                hash: previousBlocks[index].hash,
                startLine: sourceBlockStartLines[index],
                headingOrdinals: blockOrdinals
            ))
        } else {
            let blockRaw = sourceBlocks[index]
            result.append(MarkdownWebBlock(
                raw: blockRaw, hash: blockRaw.hashValue, startLine: sourceBlockStartLines[index],
                headingOrdinals: blockOrdinals
            ))
        }
    }
    MarkdownEditorPerformanceProbe.end(
        "markdownWebRenderBlocks",
        start: profileStart,
        details: "previousBlocks=\(previousBlocks.count),nextBlocks=\(result.count),changed=\(changedIndexes.count),\(MarkdownEditorPerformanceProbe.textDetails(source))"
    )
    return result
}

// MARK: - Web补丁脚本生成 - v2 - 构建仅包含变更块的Markdown补丁提交语句
func markdownWebBuildPatchScript(previousBlocks: [MarkdownWebBlock], nextBlocks: [MarkdownWebBlock]) -> String {
    let profileStart = MarkdownEditorPerformanceProbe.start()
    var patches: [[String: Any]] = []
    for index in nextBlocks.indices {
        if index < previousBlocks.count,
           previousBlocks[index].hash == nextBlocks[index].hash,
           previousBlocks[index].startLine == nextBlocks[index].startLine,
           previousBlocks[index].headingOrdinals == nextBlocks[index].headingOrdinals {
            continue
        }
        patches.append([
            "index": index,
            "hash": "\(nextBlocks[index].hash)",
            "startLine": nextBlocks[index].startLine,
            "headingOrdinals": nextBlocks[index].headingOrdinals,
            "markdown": nextBlocks[index].raw
        ])
    }
    let data = (try? JSONSerialization.data(withJSONObject: patches, options: [])) ?? Data("[]".utf8)
    let json = String(decoding: data, as: UTF8.self)
    let script = "window.markdownRenderer.apply(\(nextBlocks.count), \(json));"
    MarkdownEditorPerformanceProbe.end(
        "markdownWebBuildPatchScript",
        start: profileStart,
        details: "patches=\(patches.count),scriptUtf16=\((script as NSString).length)"
    )
    return script
}

// MARK: - Web资源定位 - v2 - 同时兼容扁平资源与MarkdownAssets目录资源结构
nonisolated func markdownWebAssetURL(fileName: String) -> URL? {
    let bundle = Bundle.main
    let parts = fileName.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    let base = String(parts.first ?? "")
    let ext = parts.count > 1 ? String(parts[1]) : nil

    if let ext, let direct = bundle.url(forResource: base, withExtension: ext) {
        return direct
    }
    if let resourceURL = bundle.resourceURL {
        let nested = resourceURL
            .appendingPathComponent("MarkdownAssets", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
        if FileManager.default.fileExists(atPath: nested.path) {
            return nested
        }
    }
    return nil
}

// MARK: - Web脚本标签 - v1 - 生成安全的本地脚本标签并避免Swift多行字符串中的JS语法风险
nonisolated func markdownWebScriptTag(fileName: String) -> String {
    guard let url = markdownWebAssetURL(fileName: fileName) else { return "" }
    return "<script src=\"\(url.absoluteString)\"></script>"
}

@MainActor
func markdownWebLinkPolicy(_ action: WKNavigationAction, in webView: WKWebView) -> WKNavigationActionPolicy {
    guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
    if url.fragment != nil,
       url.path == webView.url?.path, url.host == webView.url?.host, url.scheme == webView.url?.scheme {
        return .allow
    }
    if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
    return .cancel
}

nonisolated func markdownWebInlineScriptTag(fileName: String) -> String {
    guard let url = markdownWebAssetURL(fileName: fileName),
          let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
    let escaped = source.replacingOccurrences(of: "</script", with: #"<\/script"#, options: .caseInsensitive)
    return "<script>\n\(escaped)\n</script>"
}

// MARK: - Web公式样式标签 - v1 - 读取KaTeX样式并修正字体目录映射后内联注入
nonisolated func markdownWebInlineKaTeXStyleTag(embedsFonts: Bool = false) -> String {
    guard
        let cssURL = markdownWebAssetURL(fileName: "katex.min.css"),
        var css = try? String(contentsOf: cssURL, encoding: .utf8)
    else { return "" }

    if embedsFonts, let pattern = try? NSRegularExpression(pattern: #"src:url\(fonts/([^)]*\.woff2)\)[^}]*"#) {
        let originalCSS = css as NSString
        let inlineCSS = NSMutableString(string: css)
        for match in pattern.matches(in: css, range: NSRange(location: 0, length: originalCSS.length)).reversed() {
            let name = originalCSS.substring(with: match.range(at: 1))
            guard let url = markdownWebAssetURL(fileName: name) ?? markdownWebAssetURL(fileName: "fonts/" + name),
                  let data = try? Data(contentsOf: url) else { continue }
            inlineCSS.replaceCharacters(in: match.range, with: #"src:url("data:font/woff2;base64,\#(data.base64EncodedString())") format("woff2")"#)
        }
        return "<style>\(inlineCSS)</style>"
    }
    if markdownWebAssetURL(fileName: "KaTeX_Main-Regular.woff2") != nil {
        css = css.replacingOccurrences(of: "url(fonts/", with: "url(")
        css = css.replacingOccurrences(of: "url('./fonts/", with: "url('")
        css = css.replacingOccurrences(of: "url(\"fonts/", with: "url(\"")
        css = css.replacingOccurrences(of: "url(\"./fonts/", with: "url(\"")
    }
    return "<style>\(css)</style>"
}

func markdownWebCSSFontFamily(_ fontName: String) -> String {
    if fontName == appleSystemMonospacedFontName {
        return "ui-monospace, monospace"
    }

    let escaped = fontName
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "<", with: "\\3c ")
        .replacingOccurrences(of: "\n", with: "\\a ")
    return "\"\(escaped)\", monospace"
}

func markdownWebColorHex(_ color: Color) -> String {
    #if os(macOS)
    let resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.white
    #elseif os(iOS)
    let resolved = UIColor(color)
    #endif

    var red: CGFloat = 1
    var green: CGFloat = 1
    var blue: CGFloat = 1
    var alpha: CGFloat = 1
    resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return String(format: "#%02X%02X%02X", Int(red * 255), Int(green * 255), Int(blue * 255))
}

func markdownWebRoleColor(_ style: MarkdownRoleStyle, preferredScheme: ColorScheme?) -> String {
    if style.semanticColor == .adaptiveBlackWhite {
        return preferredScheme == .dark ? "#FFFFFF" : "#000000"
    }
    return markdownWebColorHex(style.color)
}

func markdownWebRoleColorSignature(_ style: MarkdownRoleStyle) -> String {
    if style.semanticColor == .adaptiveBlackWhite {
        return "adaptive-bw"
    }
    return markdownWebColorHex(style.color)
}

#endif

#if os(macOS)

// MARK: - 窗口标题设置器 - v1 - 同步更新独立窗口标题为Markdown文件名
struct WindowTitleSetter: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            view.window?.title = title
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.title = title
        }
    }
}

private struct WindowAppearanceSetter: NSViewRepresentable {
    let colorScheme: ColorScheme?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        apply(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        nsView.window?.appearance = nil
    }

    private func apply(to view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            let target: NSAppearance? = switch colorScheme {
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            case nil: nil
            }
            if window.appearance?.name != target?.name {
                window.appearance = target
            }
        }
    }
}

// MARK: - 高亮模式枚举 - v2 - 定义源码与即时渲染共用的Markdown富文本模式
enum MarkdownHighlightMode: Equatable {
    case source(MarkdownDocumentStyle)
    case instant(MarkdownDocumentStyle)
}

@MainActor
private final class MarkdownPerformanceDiagnostics {
    private let id = String(UUID().uuidString.prefix(8))
    private var started = ProcessInfo.processInfo.systemUptime
    private var counts: [String: Int] = [:]
    private var durations: [String: (count: Int, total: Double, max: Double)] = [:]
    private var samples: [String] = []
    private var scheduled = false
    private var pipeline: Bool?

    func checkPipeline(_ view: NSTextView, stage: String) {
        // 只读取TextKit2属性；绝不能为诊断访问layoutManager而触发兼容模式。
        let active = view.textLayoutManager != nil
        if !active {
            view.isEditable = false
            TeachingDebugLogStore.append("TextKit2 unavailable; editing disabled, no TextKit1 fallback", category: "Markdown.Pipeline", force: true)
        }
        if pipeline != active {
            TeachingDebugLogStore.append("view=\(id) stage=\(stage) textKit2=\(active) chars=\(view.textStorage?.length ?? 0) window=\(view.window?.windowNumber ?? -1)", category: "Markdown.Pipeline", force: true)
            pipeline = active
        }
    }

    func count(_ name: String, _ amount: Int = 1) {
        counts[name, default: 0] += amount
        schedule()
    }

    func duration(_ name: String, _ ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        let old = durations[name] ?? (0, 0, 0)
        durations[name] = (old.0 + 1, old.1 + ms, max(old.2, ms))
        schedule()
    }

    func sample(_ value: String) {
        if samples.count < 6 { samples.append(String(value.prefix(300))) }
        schedule()
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.flush() }
    }

    private func flush() {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let counters = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        TeachingDebugLogStore.append("view=\(id) seconds=\(String(format: "%.1f", elapsed)) counts=[\(counters)] samples=[\(samples.joined(separator: ";"))]", category: "Markdown.Performance", force: true)
        let stages = durations.sorted { $0.key < $1.key }
        // 每条最多8阶段，避免后台日志的单条长度限制截掉后半段。
        for offset in stride(from: 0, to: stages.count, by: 8) {
            let text = stages[offset..<min(offset + 8, stages.count)].map {
                "\($0.key):n=\($0.value.count),total=\(String(format: "%.2f", $0.value.total)),max=\(String(format: "%.2f", $0.value.max))ms"
            }.joined(separator: ";")
            TeachingDebugLogStore.append("view=\(id) stages=[\(text)]", category: "Markdown.Performance", force: true)
        }
        counts.removeAll(keepingCapacity: true)
        durations.removeAll(keepingCapacity: true)
        samples.removeAll(keepingCapacity: true)
        started = ProcessInfo.processInfo.systemUptime
        scheduled = false
    }
}

// MARK: - TextKit2纯文本编辑器 - v1 - 建立200k文档输入性能基线
struct MarkdownTextKit2PlainTextEditor: NSViewRepresentable {
    @Binding var source: MarkdownEditorSource
    private var text: String {
        get { source.text }
        nonmutating set { source.text = newValue }
    }
    @Binding var targetUTF16Offset: Int?
    var workingDirectoryURL: URL?
    @Environment(\.teachingMarkdownImagePolicy) private var imageInsertionPolicy
    var documentStyle: MarkdownDocumentStyle = MarkdownDocumentStyle()
    var quickInputSettings: MarkdownQuickInputSettings = .init()
    var searchQuery: String = ""
    var activeSearchRange: NSRange?
    var scrollSyncBridge: MarkdownDualScrollSyncBridge?
    let commitBridge: MarkdownTextKit2CommitBridge

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let profileStart = MarkdownEditorPerformanceProbe.start()
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        MarkdownDragClipView.install(in: scrollView, clipView: MarkdownViewportClipView())
        scrollView.borderType = .noBorder
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 36, right: 0)
        scrollView.contentView.postsBoundsChangedNotifications = true

        let textLayoutManager = NSTextLayoutManager()
        let textContainer = NSTextContainer(size: NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        textContainer.lineFragmentPadding = 4
        textLayoutManager.textContainer = textContainer

        let textContentStorage = NSTextContentStorage()
        textContentStorage.addTextLayoutManager(textLayoutManager)

        let textView = MarkdownTextKit2PlainTextView(frame: .zero, textContainer: textContainer)
        textView.font = markdownResolvedFont(name: documentStyle.body.fontName, size: documentStyle.body.fontSize)
        textView.textColor = NSColor(documentStyle.body.renderedColor)
        textView.isRichText = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.delegate = context.coordinator
        textView.interactionTrace = commitBridge.interactionTrace
        textView.string = text
        textView.workingDirectoryURL = workingDirectoryURL
        textView.teachingImagePolicy = imageInsertionPolicy
        textView.quickInputSettings = quickInputSettings
        scrollView.documentView = textView
        applyCourseAppearance(to: scrollView, textView: textView)
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        textView.onStylePreparationFinished = { [weak coordinator = context.coordinator] in
            coordinator?.applyRequestedViewport(afterPreparation: true)
            guard let coordinator else { return }
            coordinator.textView?.applySearchHighlightsToVisibleRange(
                query: coordinator.lastSearchQuery, activeRange: coordinator.lastSearchActiveRange
            )
        }
        context.coordinator.connectViewportBridge()
        textView.onUserWheel = { [weak coordinator = context.coordinator] in
            coordinator?.noteUserWheel()
        }
        context.coordinator.textContentStorage = textContentStorage
        context.coordinator.textLayoutManager = textLayoutManager
        context.coordinator.textContainer = textContainer
        commitBridge.commitHandler = { [weak coordinator = context.coordinator] in
            coordinator?.commitPendingTextToBinding()
        }
        textView.onDiagnostic38Duration = { [weak coordinator = context.coordinator] in coordinator?.recordDiagnostic38Duration($0, milliseconds: $1) }
        textView.onDiagnostic38Count = { [weak coordinator = context.coordinator] in coordinator?.recordDiagnostic38Count($0, amount: $1) }
        textView.onDiagnostic38SlowSample = { [weak coordinator = context.coordinator] in coordinator?.recordDiagnostic38SlowSample($0) }
        textView.performanceDiagnostics.checkPipeline(textView, stage: "创建后")
        context.coordinator.resetClipViewBoundsOrigin(scrollView.contentView.bounds.origin)
        textView.seedSourceProjection(text)
        context.coordinator.lastSourceSnapshot = text
        context.coordinator.lastObservedBindingText = text
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        textView.prepareDocumentStyleInBatches(style: documentStyle)
        textView.updateSearchHighlights(query: searchQuery, activeRange: activeSearchRange)
        context.coordinator.lastSearchQuery = searchQuery
        context.coordinator.lastSearchActiveRange = activeSearchRange

        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextEditor.makeNSView",
            start: profileStart,
            details: MarkdownEditorPerformanceProbe.textDetails(text)
        )
        return scrollView
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.disconnectViewportBridge()
        coordinator.viewport.flush()
        coordinator.parent.commitBridge.commitPendingText()
        coordinator.parent.commitBridge.commitHandler = nil
        NotificationCenter.default.removeObserver(coordinator)
    }

    private func applyCourseAppearance(to scrollView: NSScrollView, textView: NSTextView) {
        guard let scheme = documentStyle.courseColorScheme else { return }
        scrollView.appearance = scheme.colorScheme.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
        let background = documentStyle.courseBackground.map { NSColor($0.styleColor.0) } ?? .textBackgroundColor
        scrollView.backgroundColor = background
        textView.backgroundColor = background
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        defer {
            context.coordinator.recordDiagnostic38Duration("updateNSView", since: diagnosticStart)
            context.coordinator.recordDiagnostic38Count("updateNSView次数")
        }
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let textView = context.coordinator.textView else { return }
        if context.coordinator.documentStyle.courseColorScheme != documentStyle.courseColorScheme
            || context.coordinator.documentStyle.courseBackground != documentStyle.courseBackground {
            applyCourseAppearance(to: nsView, textView: textView)
        }
        context.coordinator.parent = self

        if textView.quickInputSettings != quickInputSettings {
            textView.quickInputSettings = quickInputSettings
        }
        textView.workingDirectoryURL = workingDirectoryURL
        textView.teachingImagePolicy = imageInsertionPolicy

        let bindingChangedExternally = !(text as NSString).isEqual(to: context.coordinator.lastObservedBindingText)
        if bindingChangedExternally, !(text as NSString).isEqual(to: context.coordinator.lastSourceSnapshot) {
            context.coordinator.recordDiagnostic38Count("外部全文替换次数")
            let syncStart = MarkdownEditorPerformanceProbe.start()
            context.coordinator.cancelPendingBindingSync()
            let selectedRange = textView.selectedRange()
            let installStart = MarkdownInteractionTrace.now
            textView.string = text
            textView.interactionTrace?.stage("open.installStorage", since: installStart, detail: "utf16=\((text as NSString).length)")
            textView.seedSourceProjection(text)
            context.coordinator.lastSourceSnapshot = text
            let maxLocation = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selectedRange.location, maxLocation), length: 0))
            context.coordinator.documentStyle = documentStyle
            textView.prepareDocumentStyleInBatches(style: documentStyle)
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextEditor.updateNSView.externalTextSync",
                start: syncStart,
                details: MarkdownEditorPerformanceProbe.textDetails(text)
            )
        }
        context.coordinator.lastObservedBindingText = text

        if context.coordinator.documentStyle != documentStyle {
            let styleStart = MarkdownEditorPerformanceProbe.start()
            context.coordinator.documentStyle = documentStyle
            textView.updateDocumentStyleInPlace(documentStyle)
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextEditor.updateNSView.documentStyle",
                start: styleStart,
                details: MarkdownEditorPerformanceProbe.textDetails(textView.string)
            )
        }

        if context.coordinator.lastSearchQuery != searchQuery || context.coordinator.lastSearchActiveRange != activeSearchRange {
            let searchStart = MarkdownEditorPerformanceProbe.start()
            textView.updateSearchHighlights(query: searchQuery, activeRange: activeSearchRange)
            context.coordinator.lastSearchQuery = searchQuery
            context.coordinator.lastSearchActiveRange = activeSearchRange
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextEditor.updateNSView.searchHighlights",
                start: searchStart,
                details: "queryLength=\((searchQuery as NSString).length),\(MarkdownEditorPerformanceProbe.textDetails(textView.string))"
            )
        }

        context.coordinator.applyRequestedViewport()

        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextEditor.updateNSView",
            start: profileStart,
            details: MarkdownEditorPerformanceProbe.textDetails(textView.string)
        )
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownTextKit2PlainTextEditor
        weak var textView: MarkdownTextKit2PlainTextView?
        weak var scrollView: NSScrollView?
        var textContentStorage: NSTextContentStorage?
        var textLayoutManager: NSTextLayoutManager?
        var textContainer: NSTextContainer?
        var lastConsumedTargetOffset: Int?
        var pendingEditedRange: NSRange?
        var documentStyle: MarkdownDocumentStyle
        var lastSourceSnapshot = ""
        var lastObservedBindingText = ""
        var lastSearchQuery = ""
        var lastSearchActiveRange: NSRange?
        private var scrollRenderWorkItem: DispatchWorkItem?
        private var scrollSyncWorkItem: DispatchWorkItem?
        private var typingScrollSyncWorkItem: DispatchWorkItem?
        private var lastAppliedScrollSyncToken: Int = -1
        private var scrollSyncSubscription: AnyCancellable?
        private var scrollModeEpoch: Int?
        private var viewportRestoreScheduled = false
        private var viewportConnected = false
        private var suppressScrollSyncUntil = Date.distantPast
        private var pendingBindingSourceText: String?
        private var pendingBindingNeedsTextViewSnapshot = false
        private var pendingBindingWorkItem: DispatchWorkItem?
        private var lastClipViewBoundsOrigin: NSPoint?
        private var pendingDeletionLog = "none"
        private var pendingDeletionKind: EditorDeletionKind = .none
        private var pendingEditIsLocalCharacter = false

        fileprivate let viewport: MarkdownNativeViewport

        init(_ parent: MarkdownTextKit2PlainTextEditor) {
            self.viewport = MarkdownNativeViewport(fileURL: parent.commitBridge.documentURL)
            self.parent = parent
            self.documentStyle = parent.documentStyle
        }

        func resetClipViewBoundsOrigin(_ origin: NSPoint) {
            lastClipViewBoundsOrigin = origin
        }

        func applyRequestedViewport(afterPreparation: Bool = false) {
            guard let textView, !textView.isPreparingDocumentStyle else { return }
            if let scrollView, scrollView.contentView.bounds.height > 0,
               (textView.textStorage?.length ?? 0) > 0 {
                let saved = viewport.takeInitialOffset()
                let usesModeHandoff = parent.scrollSyncBridge.map {
                    $0.modeEpoch > 0 && $0.source != .textKit2 && $0.sourceLine != nil
                } ?? false
                if parent.targetUTF16Offset == nil, !usesModeHandoff, let saved {
                    let clip = scrollView.contentView
                    var bounds = clip.bounds
                    bounds.origin.y = saved
                    clip.setBoundsOrigin(clip.constrainBoundsRect(bounds).origin)
                    scrollView.reflectScrolledClipView(clip)
                }
            }
            if let offset = parent.targetUTF16Offset {
                if lastConsumedTargetOffset != offset {
                    let location = min(max(offset, 0), textView.textStorage?.length ?? 0)
                    let range = NSRange(location: location, length: 0)
                    textView.setSelectedRange(range)
                    textView.scrollRangeToVisible(range)
                    lastConsumedTargetOffset = offset
                }
                return
            }
            lastConsumedTargetOffset = nil
            if afterPreparation {
                if lastAppliedScrollSyncToken == -1 { applyExternalScrollSyncIfNeeded() }
            } else {
                scheduleInitialViewportRestore()
            }
        }

        func connectViewportBridge() {
            guard let bridge = parent.scrollSyncBridge else { return }
            viewportConnected = true
            scrollModeEpoch = bridge.modeEpoch
            bridge.readNativeLine = { [weak self] in
                guard let self, self.viewportConnected, let textView = self.textView, let scrollView = self.scrollView else { return nil }
                return textView.markdownSourceLineIndexAtVisibleCenter(in: scrollView)
            }
            scrollSyncSubscription = bridge.updates.receive(on: DispatchQueue.main).sink { [weak self] in
                self?.applyExternalScrollSyncIfNeeded()
            }
        }

        func disconnectViewportBridge() {
            viewportConnected = false
            scrollSyncSubscription?.cancel()
            scrollSyncWorkItem?.cancel()
            typingScrollSyncWorkItem?.cancel()
        }

        func noteUserWheel() {
            suppressScrollSyncUntil = .distantPast
            if lastAppliedScrollSyncToken == -1, let bridge = parent.scrollSyncBridge, !bridge.syncsPanes {
                lastAppliedScrollSyncToken = bridge.token
            }
        }

        func scheduleInitialViewportRestore() {
            guard viewportConnected, lastAppliedScrollSyncToken == -1,
                  !viewportRestoreScheduled, let bridge = parent.scrollSyncBridge,
                  bridge.source != .textKit2, bridge.sourceLine != nil else { return }
            viewportRestoreScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.viewportConnected else { return }
                defer { self.viewportRestoreScheduled = false }
                guard self.lastAppliedScrollSyncToken == -1 else { return }
                self.scrollView?.layoutSubtreeIfNeeded()
                self.applyExternalScrollSyncIfNeeded()
            }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            if let native = textView as? MarkdownTextKit2PlainTextView,
               native.teachingImagePolicy != nil, let replacementString,
               NodeMarkdownImageResourceManager.containsImageInsertion(replacementString),
               !native.allowsTeachingImageInsertion(replacing: affectedCharRange, with: replacementString) {
                return false
            }
            let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
            beginDiagnostic38Input(in: textView, affectedRange: affectedCharRange)
            defer { recordDiagnostic38Duration("shouldChangeText总计", since: diagnosticStart) }
            if let event = NSApp.currentEvent {
                let eventLatency = (ProcessInfo.processInfo.systemUptime - event.timestamp) * 1_000
                if eventLatency >= 0, eventLatency < 2_000 {
                    recordDiagnostic38Duration("按键事件到编辑器", milliseconds: eventLatency)
                }
            }
            let replacement = replacementString ?? ""
            recordDiagnostic38Count("替换UTF16", amount: (replacement as NSString).length)
            let replacementLength = (replacement as NSString).length
            pendingEditedRange = NSRange(location: affectedCharRange.location, length: replacementLength)
            let source = textView.textStorage?.mutableString ?? NSMutableString(string: textView.string)
            let safeAffectedRange = NSIntersectionRange(
                affectedCharRange,
                NSRange(location: 0, length: source.length)
            )
            let deletesLineBreak = safeAffectedRange.length > 0
                && (source.range(of: "\n", options: [], range: safeAffectedRange).location != NSNotFound
                    || source.range(of: "\r", options: [], range: safeAffectedRange).location != NSNotFound)
            pendingEditIsLocalCharacter = !replacement.contains("\n")
                && !replacement.contains("\r")
                && !deletesLineBreak
            if (replacementString ?? "").isEmpty, affectedCharRange.length > 0 {
                let diagnosis = EditorDeletionClassifier.diagnoseDeletion(
                    source: source,
                    affectedRange: affectedCharRange,
                    protectedPrefixLengthForLine: markdownProtectedPrefixLengthForDeletion
                )
                pendingDeletionLog = diagnosis.logSummary
                pendingDeletionKind = diagnosis.kind
            } else {
                pendingDeletionLog = "none"
                pendingDeletionKind = .none
            }
            if let markdownTextView = textView as? MarkdownTextKit2PlainTextView {
                markdownTextView.markDiagnostic38InputStarted(at: diagnosticStart)
                let typingStart = MarkdownTextKit2Diagnostic38.now()
                markdownTextView.prepareTypingAttributesIfNeeded(at: affectedCharRange.location)
                recordDiagnostic38Duration("输入属性准备", since: typingStart)
                let cacheStart = MarkdownTextKit2Diagnostic38.now()
                markdownTextView.prepareCachesForTextEdit(
                    affectedRange: affectedCharRange,
                    replacementString: replacementString
                )
                recordDiagnostic38Duration("编辑前缓存准备", since: cacheStart)
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            let diagnostic38Start = MarkdownTextKit2Diagnostic38.now()
            defer {
                recordDiagnostic38Duration("textDidChange总计", since: diagnostic38Start)
                recordDiagnostic38Count("textDidChange次数")
            }
            let profileStart = MarkdownEditorPerformanceProbe.start()
            guard let textView else { return }
            guard !textView.isApplyingQuickInputReplacement else { return }
            guard !textView.isApplyingMarkdownStyle else { return }
            guard !textView.isRestoringAttachmentSource else { return }
            if textView.hasActiveMarkedText {
                recordDiagnostic38Count("组合态textDidChange")
                pendingEditIsLocalCharacter = false
                textView.prepareTypingAttributesIfNeeded(at: textView.selectedRange().location)
                textView.keepInsertionPointComfortablyVisible()
                scheduleCenterLinePublish(delay: 3.0)
                MarkdownEditorPerformanceProbe.end(
                    "MarkdownTextKit2PlainTextEditor.textDidChange.markedText",
                    start: profileStart,
                    details: "\(MarkdownEditorPerformanceProbe.textDetails(textView.string)),deletion=\(pendingDeletionLog)"
                )
                pendingDeletionLog = "none"
                pendingDeletionKind = .none
                return
            }
            parent.commitBridge.markDirty()
            textView.invalidateSemanticSnapshot()
            let quickInputStart = MarkdownEditorPerformanceProbe.start()
            let diagnosticQuickInputStart = MarkdownTextKit2Diagnostic38.now()
            if textView.applyQuickInputIfNeeded() {
                pendingEditedRange = textView.selectedRange()
                recordDiagnostic38Count("快捷替换命中")
            }
            recordDiagnostic38Duration("快捷输入检查", since: diagnosticQuickInputStart)
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextEditor.textDidChange.quickInput",
                start: quickInputStart,
                details: MarkdownEditorPerformanceProbe.textDetails(textView.string)
            )
            let usesInlineDeletionFastPath = pendingDeletionKind == .inlineCharacter
            // The viewport bridge also preserves position between modes in the single editor.
            if parent.scrollSyncBridge?.syncsPanes == true
                || parent.commitBridge.isOutlineVisible
                || !parent.searchQuery.isEmpty
                || ScreenCastContentHub.shared.isRequested(.markdown) {
                textView.scheduleSemanticRefresh()
                scheduleBindingSyncFromTextView(delay: pendingEditIsLocalCharacter ? 0.35 : 0.10)
                recordDiagnostic38Count("绑定延迟任务安排")
            }
            let styleStart = MarkdownEditorPerformanceProbe.start()
            let diagnosticStyleStart = MarkdownTextKit2Diagnostic38.now()
            let editedRange = pendingEditedRange ?? textView.selectedRange()
            if usesInlineDeletionFastPath {
                MarkdownEditorPerformanceProbe.end(
                    "MarkdownTextKit2PlainTextEditor.textDidChange.inlineDeletionStyleSkipped",
                    start: styleStart,
                    details: pendingDeletionLog
                )
            } else if pendingEditIsLocalCharacter {
                textView.applyMarkdownStyleToEditedLine(for: editedRange, style: documentStyle)
            } else {
                textView.applyMarkdownStyleIncrementally(for: editedRange, style: documentStyle)
            }
            recordDiagnostic38Duration("输入后局部样式", since: diagnosticStyleStart)
            textView.prepareTypingAttributesIfNeeded(at: textView.selectedRange().location)
            textView.keepInsertionPointComfortablyVisible()
            scheduleCenterLinePublish(delay: 3.0)
            pendingEditedRange = nil
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextEditor.textDidChange.incrementalMarkdownStyle",
                start: styleStart,
                details: MarkdownEditorPerformanceProbe.textDetails(textView.string)
            )
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextEditor.textDidChange",
                start: profileStart,
                details: "\(MarkdownEditorPerformanceProbe.textDetails(textView.string)),deletion=\(pendingDeletionLog)"
            )
            MarkdownEditorPerformanceProbe.metric(
                "TextKit2.input",
                start: profileStart,
                budgetMs: 16,
                textLength: (textView.textStorage?.length ?? 0),
                details: "edited={\(editedRange.location),\(editedRange.length)},deletion=\(pendingDeletionLog)"
            )
            pendingDeletionLog = "none"
            pendingDeletionKind = .none
            pendingEditIsLocalCharacter = false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            if textView.restoreAttachmentSourceTokensForSelectedLine() {
                pendingEditedRange = textView.selectedRange()
                scheduleBindingSyncFromTextView(delay: 0.05)
            }
            textView.prepareTypingAttributesIfNeeded(at: textView.selectedRange().location)
        }

        func syncBindingImmediately(_ sourceText: String) {
            let profileStart = MarkdownEditorPerformanceProbe.start()
            pendingBindingWorkItem?.cancel()
            pendingBindingWorkItem = nil
            pendingBindingSourceText = nil
            pendingBindingNeedsTextViewSnapshot = false
            parent.text = sourceText
            lastObservedBindingText = sourceText
            parent.commitBridge.reset()
            MarkdownEditorPerformanceProbe.metric(
                "TextKit2.bindingImmediate",
                start: profileStart,
                budgetMs: 8,
                textLength: (sourceText as NSString).length
            )
        }

        func scheduleBindingSyncFromTextView(delay: TimeInterval) {
            pendingBindingSourceText = nil
            pendingBindingNeedsTextViewSnapshot = true
            scheduleBindingWork(delay: delay)
        }

        func scheduleBindingSync(_ sourceText: String, delay: TimeInterval) {
            pendingBindingSourceText = sourceText
            pendingBindingNeedsTextViewSnapshot = false
            scheduleBindingWork(delay: delay)
        }

        private func scheduleBindingWork(delay: TimeInterval) {
            pendingBindingWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.flushPendingBindingSync()
            }
            pendingBindingWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        func flushPendingBindingSync() {
            let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
            let profileStart = MarkdownEditorPerformanceProbe.start()
            pendingBindingWorkItem?.cancel()
            pendingBindingWorkItem = nil
            let sourceText: String?
            if let pendingBindingSourceText {
                sourceText = pendingBindingSourceText
            } else if pendingBindingNeedsTextViewSnapshot, let textView {
                let snapshotStart = MarkdownTextKit2Diagnostic38.now()
                sourceText = textView.markdownSourceStringPreservingAttachments()
                recordDiagnostic38Duration("绑定全文源码投影", since: snapshotStart)
                recordDiagnostic38Count("绑定全文源码投影次数")
            } else {
                sourceText = nil
            }
            pendingBindingSourceText = nil
            pendingBindingNeedsTextViewSnapshot = false
            guard let sourceText else { return }
            lastSourceSnapshot = sourceText
            parent.text = sourceText
            lastObservedBindingText = sourceText
            parent.commitBridge.reset()
            recordDiagnostic38Duration("绑定刷新总计", since: diagnosticStart)
            recordDiagnostic38Count("绑定刷新次数")
            MarkdownEditorPerformanceProbe.metric(
                "TextKit2.bindingFlush",
                start: profileStart,
                budgetMs: 8,
                textLength: (sourceText as NSString).length
            )
        }

        func commitPendingTextToBinding() {
            let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
            cancelPendingBindingSync()
            guard parent.commitBridge.hasPendingChanges, let textView else { return }
            let snapshotStart = MarkdownTextKit2Diagnostic38.now()
            let sourceText = textView.markdownSourceStringPreservingAttachments()
            recordDiagnostic38Duration("提交全文源码投影", since: snapshotStart)
            recordDiagnostic38Count("提交全文源码投影次数")
            textView.refreshSemanticSnapshot(from: sourceText)
            lastSourceSnapshot = sourceText
            parent.text = sourceText
            lastObservedBindingText = sourceText
            recordDiagnostic38Duration("提交Binding总计", since: diagnosticStart)
            recordDiagnostic38Count("提交Binding次数")
        }

        func cancelPendingBindingSync() {
            pendingBindingWorkItem?.cancel()
            pendingBindingWorkItem = nil
            pendingBindingSourceText = nil
            pendingBindingNeedsTextViewSnapshot = false
        }

        private func beginDiagnostic38Input(in textView: NSTextView, affectedRange: NSRange) {
            self.textView?.performanceDiagnostics.count("输入")
            self.textView?.performanceDiagnostics.checkPipeline(textView, stage: "输入前")
        }

        func recordDiagnostic38Duration(_ stage: String, since start: UInt64) {
            recordDiagnostic38Duration(stage, milliseconds: MarkdownTextKit2Diagnostic38.milliseconds(since: start))
        }

        func recordDiagnostic38Duration(_ stage: String, milliseconds: Double) {
            textView?.performanceDiagnostics.duration(stage, milliseconds)
        }

        func recordDiagnostic38Count(_ name: String, amount: Int = 1) {
            textView?.performanceDiagnostics.count(name, amount)
        }

        func recordDiagnostic38SlowSample(_ sample: String) {
            textView?.performanceDiagnostics.sample(sample)
        }

        @objc func clipViewBoundsDidChange(_ notification: Notification) {
            guard let clipView = notification.object as? NSClipView else { return }
            if clipView.bounds.height > 0 {
                scheduleInitialViewportRestore()
            }
            let currentOrigin = clipView.bounds.origin
            if textView?.isPreparingDocumentStyle == false, (textView?.textStorage?.length ?? 0) > 0 {
                viewport.track(currentOrigin.y)
            }
            let previousOrigin = lastClipViewBoundsOrigin
            if let lastClipViewBoundsOrigin,
               abs(lastClipViewBoundsOrigin.x - currentOrigin.x) < 0.5,
               abs(lastClipViewBoundsOrigin.y - currentOrigin.y) < 0.5 {
                return
            }
            lastClipViewBoundsOrigin = currentOrigin
            if !viewportRestoreScheduled, Date() >= suppressScrollSyncUntil {
                scheduleCenterLinePublish(delay: 0.08)
            }
            if let previousOrigin {
                textView?.interactionTrace?.viewportMoved(distance: currentOrigin.y - previousOrigin.y)
                textView?.captureViewportTransition(from: previousOrigin.y, to: currentOrigin.y)
                textView?.recordScrollJump(stage: "viewportSample", previousY: previousOrigin.y)
            }
            if let previousOrigin, let event = NSApp.currentEvent, event.type == .scrollWheel {
                let movement = currentOrigin.y - previousOrigin.y
                if (event.scrollingDeltaY > 0 && movement > 64) || (event.scrollingDeltaY < 0 && movement < -64) {
                    textView?.recordScrollJump(stage: "wheelOpposite", previousY: previousOrigin.y)
                }
            }
            recordDiagnostic38Count("滚动视口通知")
            if let previousOrigin {
                recordDiagnostic38Count(
                    "滚动累计纵向像素",
                    amount: Int(abs(currentOrigin.y - previousOrigin.y).rounded())
                )
            }
            if let event = NSApp.currentEvent {
                recordDiagnostic38Count("滚动事件-\(String(describing: event.type))")
            }
            guard textView?.isPreparingDocumentStyle == false, !lastSearchQuery.isEmpty else { return }
            scrollRenderWorkItem?.cancel()
            let scheduledAt = MarkdownTextKit2Diagnostic38.now()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, let textView = self.textView else { return }
                let elapsed = MarkdownTextKit2Diagnostic38.milliseconds(since: scheduledAt)
                self.recordDiagnostic38Duration("滚动渲染任务超期", milliseconds: max(0, elapsed - 40))
                self.recordDiagnostic38Count("滚动渲染任务执行")
                if elapsed > 100 {
                    self.recordDiagnostic38SlowSample(
                        "滚动任务等待=\(String(format: "%.1f", elapsed))ms originY=\(String(format: "%.1f", currentOrigin.y)) "
                            + "visible=\(NSStringFromRect(textView.visibleRect))"
                    )
                }
                guard !textView.isApplyingMarkdownStyle,
                      !textView.isApplyingQuickInputReplacement,
                      !textView.isRestoringAttachmentSource else { return }
                let workStart = MarkdownTextKit2Diagnostic38.now()
                let searchStart = MarkdownTextKit2Diagnostic38.now()
                textView.applySearchHighlightsToVisibleRange(query: self.lastSearchQuery, activeRange: self.lastSearchActiveRange)
                self.recordDiagnostic38Duration("滚动搜索高亮", since: searchStart)
                self.recordDiagnostic38Duration("滚动渲染任务总计", since: workStart)
            }
            scrollRenderWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: workItem)
        }

        func applyExternalScrollSyncIfNeeded() {
            guard viewportConnected, let bridge = parent.scrollSyncBridge, bridge.modeEpoch == scrollModeEpoch,
                  bridge.source != .textKit2, let line = bridge.sourceLine,
                  bridge.token != lastAppliedScrollSyncToken,
                  let textView,
                  let scrollView, scrollView.contentView.bounds.height > 0,
                  !textView.isPreparingDocumentStyle,
                  (textView.textStorage?.length ?? 0) > 0, !textView.hasMarkedText() else { return }
            lastAppliedScrollSyncToken = bridge.token
            suppressScrollSyncUntil = Date().addingTimeInterval(0.55)
            scrollSyncWorkItem?.cancel()
            scrollSyncWorkItem = nil
            textView.scrollMarkdownSourceLineToCenter(line, in: scrollView)
        }

        func scheduleCenterLinePublish(delay: TimeInterval) {
            guard viewportConnected, parent.scrollSyncBridge?.syncsPanes == true else { return }
            if delay < 3, scrollSyncWorkItem != nil { return }
            typingScrollSyncWorkItem?.cancel()
            let scheduledAt = MarkdownTextKit2Diagnostic38.now()
            let workItem = DispatchWorkItem { [weak self] in
                if delay < 3 { self?.scrollSyncWorkItem = nil }
                let elapsed = MarkdownTextKit2Diagnostic38.milliseconds(since: scheduledAt)
                self?.recordDiagnostic38Duration(
                    "预览同步任务超期",
                    milliseconds: max(0, elapsed - delay * 1_000)
                )
                self?.recordDiagnostic38Count("预览同步任务执行")
                self?.publishCenterLine()
            }
            if delay >= 3.0 {
                typingScrollSyncWorkItem = workItem
            } else {
                scrollSyncWorkItem = workItem
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        private func publishCenterLine() {
            let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
            defer { recordDiagnostic38Duration("预览中心行发布", since: diagnosticStart) }
            guard viewportConnected, let bridge = parent.scrollSyncBridge, let scrollModeEpoch,
                  let textView,
                  !textView.isPreparingDocumentStyle,
                  let scrollView,
                  Date() >= suppressScrollSyncUntil else { return }
            let line = textView.markdownSourceLineIndexAtVisibleCenter(in: scrollView)
            bridge.publish(source: .textKit2, sourceLine: line, epoch: scrollModeEpoch)
        }

        deinit {
            cancelPendingBindingSync()
            scrollRenderWorkItem?.cancel()
            scrollSyncWorkItem?.cancel()
            typingScrollSyncWorkItem?.cancel()
        }
    }
}

/// Decode only requested visible resources on a utility worker. The source token remains
/// editable while loading. File signatures are checked off-main; cache size is bounded.
@MainActor
private final class MarkdownImageDecodeCache {
    static let shared = MarkdownImageDecodeCache()
    private final class Entry: NSObject {
        let image: NSImage
        let signature: String
        var expires = ProcessInfo.processInfo.systemUptime + 2
        init(image: NSImage, signature: String) { self.image = image; self.signature = signature }
    }
    private struct Decoded: @unchecked Sendable {
        let image: CGImage?
        let signature: String
    }
    private let cache = NSCache<NSString, Entry>()
    private var pending: [String: [ObjectIdentifier: () -> Void]] = [:]
    private var failedUntil: [String: Double] = [:]
    init() { cache.countLimit = 128; cache.totalCostLimit = 64 * 1024 * 1024 }

    func image(at url: URL, width: CGFloat, owner: AnyObject, onPending: (String) -> Void, onReady: @escaping (String) -> Void) -> NSImage? {
        let pixels = min(4096, max(256, Int(min(2048, max(120, width))) * 2))
        let key = url.standardizedFileURL.path + "#" + String(pixels)
        let entry = cache.object(forKey: key as NSString)
        let now = ProcessInfo.processInfo.systemUptime
        if let entry, entry.expires > now { return entry.image }
        if let until = failedUntil[key], until > now { return entry?.image }
        let ownerID = ObjectIdentifier(owner)
        let callback = { onReady(key) }
        if entry == nil { onPending(key) }
        if pending[key] != nil { pending[key]?[ownerID] = callback; return entry?.image }
        pending[key] = [ownerID: callback]
        let previousSignature = entry?.signature
        Task {
            let result = await Task.detached(priority: .utility) { () -> Decoded? in
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
                let signature = "\(attrs[.modificationDate] ?? "")/\(attrs[.size] ?? "")"
                if signature == previousSignature { return Decoded(image: nil, signature: signature) }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: pixels,
                        kCGImageSourceShouldCacheImmediately: true
                      ] as CFDictionary) else { return nil }
                return Decoded(image: image, signature: signature)
            }.value
            let callbacks = pending.removeValue(forKey: key) ?? [:]
            if let result {
                failedUntil.removeValue(forKey: key)
                if let decoded = result.image {
                    let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
                    cache.setObject(Entry(image: image, signature: result.signature), forKey: key as NSString,
                                    cost: decoded.bytesPerRow * decoded.height)
                } else { entry?.expires = ProcessInfo.processInfo.systemUptime + 2 }
            } else {
                if failedUntil.count >= 128 { failedUntil.removeAll() }
                failedUntil[key] = ProcessInfo.processInfo.systemUptime + 2
            }
            for callback in callbacks.values { callback() }
        }
        return entry?.image
    }
}

private final class MarkdownViewportClipView: MarkdownDragClipView {
    var blocksLayoutScrolling = false

    override var documentRect: NSRect {
        var rect = super.documentRect
        guard documentView != nil else { return rect }
        let tail: CGFloat = 72
        rect.size.height += tail
        if !isFlipped { rect.origin.y -= tail }
        return rect
    }

    override func scroll(to newOrigin: NSPoint) {
        guard !blocksLayoutScrolling else { return }
        super.scroll(to: newOrigin)
    }

    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        guard !blocksLayoutScrolling else { return }
        super.setBoundsOrigin(newOrigin)
    }
}

final class MarkdownTextKit2PlainTextView: NSTextView {
    private enum MarkdownBlockKind {
        case heading
        case comment
        case list
        case quote
        case codeFence
        case mathBlock
        case htmlBlock
        case paragraph
    }

    func markdownSourceLineIndexAtVisibleCenter(in scrollView: NSScrollView) -> Int {
        let clipView = scrollView.contentView
        let clipCenter = NSPoint(x: clipView.bounds.midX, y: clipView.bounds.midY)
        let localPoint = convert(clipCenter, from: clipView)
        let characterIndex = max(0, min((self.textStorage?.length ?? 0), characterIndexForInsertion(at: localPoint)))
        return markdownSourceLineIndex(containing: characterIndex)
    }

    func scrollMarkdownSourceLineToCenter(_ sourceLine: Int, in scrollView: NSScrollView) {
        performanceDiagnostics.checkPipeline(self, stage: "TextKit2同步滚动前")
        defer { performanceDiagnostics.checkPipeline(self, stage: "TextKit2同步滚动后") }
        let nsText = self.textStorage?.mutableString ?? NSMutableString(string: string)
        guard nsText.length > 0, let manager = textLayoutManager,
              let content = manager.textContentManager else { return }
        let lineRange = markdownSourceRange(forLine: max(0, sourceLine), in: nsText)
        guard lineRange.location != NSNotFound,
              let location = content.location(content.documentRange.location, offsetBy: lineRange.location) else { return }
        // 只请求目标段落，不调用TextKit1字形API或对整篇ensureLayout。
        var targetRect: NSRect?
        manager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { fragment in
            targetRect = fragment.layoutFragmentFrame
            return false
        }
        guard var lineRect = targetRect else { return }
        lineRect.origin.x += textContainerOrigin.x
        lineRect.origin.y += textContainerOrigin.y

        let clipView = scrollView.contentView
        let maxY = max(0, bounds.height - clipView.bounds.height)
        let targetY = max(0, min(lineRect.midY - clipView.bounds.height * 0.5, maxY))
        clipView.setBoundsOrigin(NSPoint(x: clipView.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func markdownSourceLineIndex(containing location: Int) -> Int {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        let nsText = self.textStorage?.mutableString ?? NSMutableString(string: string)
        guard nsText.length > 0 else { return 0 }
        let safeLocation = max(0, min(location, nsText.length))
        if let semanticSnapshot { return semanticSnapshot.lineIndex(at: safeLocation) }
        var lineIndex = 0
        var cursor = 0
        while cursor < safeLocation {
            let range = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let next = NSMaxRange(range)
            if next > safeLocation { break }
            lineIndex += 1
            if next <= cursor { break }
            cursor = next
        }
        onDiagnostic38Duration?("预览中心行逐行定位", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
        onDiagnostic38Count?("预览中心行扫描行", lineIndex)
        return lineIndex
    }

    private func markdownSourceRange(forLine targetLine: Int, in nsText: NSString) -> NSRange {
        if let starts = semanticSnapshot?.lineStarts, targetLine < starts.count {
            let location = starts[max(0, targetLine)]
            return nsText.lineRange(for: NSRange(location: min(location, nsText.length), length: 0))
        }
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        defer {
            onDiagnostic38Duration?("外部预览行逐行定位", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
        }
        var lineIndex = 0
        var cursor = 0
        while cursor < nsText.length {
            let range = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            if lineIndex == targetLine {
                return range
            }
            let next = NSMaxRange(range)
            if next <= cursor { break }
            cursor = next
            lineIndex += 1
        }
        return NSRange(location: nsText.length, length: 0)
    }

    private struct MarkdownBlock {
        var kind: MarkdownBlockKind
        var range: NSRange
    }

    private struct MarkdownStyleLayer: OptionSet {
        let rawValue: Int

        static let block = MarkdownStyleLayer(rawValue: 1 << 0)
        static let inline = MarkdownStyleLayer(rawValue: 1 << 1)
        static let attachment = MarkdownStyleLayer(rawValue: 1 << 2)
        static let all: MarkdownStyleLayer = [.block, .inline, .attachment]
    }

    var workingDirectoryURL: URL?
    var teachingImagePolicy: TeachingMarkdownImagePolicy?
    var quickInputSettings = MarkdownQuickInputSettings()
    var isApplyingQuickInputReplacement = false
    var isApplyingMarkdownStyle = false
    var isRestoringAttachmentSource = false
    var onUserWheel: (() -> Void)?

    override func textViewportLayoutControllerDidLayout(_ controller: NSTextViewportLayoutController) {
        let clip = enclosingScrollView?.contentView as? MarkdownViewportClipView
        let wasBlocked = clip?.blocksLayoutScrolling ?? false
        clip?.blocksLayoutScrolling = true
        defer { clip?.blocksLayoutScrolling = wasBlocked }
        super.textViewportLayoutControllerDidLayout(controller)
        scheduleLargeDocumentViewportStyle()
    }

    private let tracksScrollDiagnostics = UserDefaults.standard.bool(forKey: "Markdown.traceScroll")
    private var scrollDiagnosticEvent: UInt64 = 0
    private var scrollDiagnosticRecent: [String] = []
    private var scrollDiagnosticLastY: CGFloat?
    private var scrollDiagnosticLastWheelAt: TimeInterval = 0
    private var scrollDiagnosticWheelDelta: CGFloat = 0
    private var scrollDiagnosticLastTraceAt: TimeInterval = 0

    private func captureScrollStep(_ stage: String, before: CGFloat, after: CGFloat, detail: String = "") {
        guard tracksScrollDiagnostics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let line = "event=\(scrollDiagnosticEvent) t=\(String(format: "%.4f", now)) stage=\(stage) before=\(before) after=\(after) wheel=\(scrollDiagnosticWheelDelta) \(detail)"
        scrollDiagnosticRecent.append(line)
        if scrollDiagnosticRecent.count > 24 { scrollDiagnosticRecent.removeFirst() }
        let previous = scrollDiagnosticLastY ?? before
        scrollDiagnosticLastY = after
        let movement = after - before
        let reverse = (scrollDiagnosticWheelDelta > 0 && after - min(before, previous) > 24)
            || (scrollDiagnosticWheelDelta < 0 && max(before, previous) - after > 24)
        let viewportHeight = enclosingScrollView?.contentView.bounds.height ?? 0
        let largeStep = viewportHeight > 0 && abs(movement) >= max(120, viewportHeight / 3)
        if stage == "clipNotification", now - scrollDiagnosticLastWheelAt < 0.8, now - scrollDiagnosticLastTraceAt >= 0.2,
           reverse || largeStep {
            scrollDiagnosticLastTraceAt = now
            let traceID = String(UUID().uuidString.prefix(8))
            let frames = Array(Thread.callStackSymbols.prefix(48))
            for start in stride(from: 0, to: frames.count, by: 6) {
                TeachingDebugLogStore.append(
                    "trace=\(traceID) event=\(scrollDiagnosticEvent) frames=\(start)..\(min(start + 6, frames.count) - 1) \(frames[start..<min(start + 6, frames.count)].joined(separator: " | "))",
                    category: "Markdown.ScrollStack", force: true
                )
            }
            TeachingDebugLogStore.append(
                "trace=\(traceID) view=\(ObjectIdentifier(self)) reason=\(largeStep ? "largeStep" : "reverse") movement=\(movement) height=\(frame.height) recent=[\(scrollDiagnosticRecent.joined(separator: " | "))]",
                category: "Markdown.ScrollTrace", force: true
            )
            recordScrollJump(stage: largeStep ? "capturedLargeScrollStep" : "capturedReverseScrollStep", previousY: before)
        }
    }

    func captureViewportTransition(from before: CGFloat, to after: CGFloat) {
        captureScrollStep("clipNotification", before: before, after: after)
    }

    override func scrollWheel(with event: NSEvent) {
        guard !isPreparingDocumentStyle else { return }
        if event.scrollingDeltaY != 0 {
            onUserWheel?()
            if usesViewportStyling {
                viewportStyleResumeTime = DispatchTime.now() + .milliseconds(150)
                scheduleLargeDocumentViewportStyle()
            }
        }
        guard tracksScrollDiagnostics else {
            super.scrollWheel(with: event)
            return
        }
        scrollDiagnosticEvent &+= 1
        scrollDiagnosticLastWheelAt = ProcessInfo.processInfo.systemUptime
        scrollDiagnosticWheelDelta = event.scrollingDeltaY
        let before = enclosingScrollView?.contentView.bounds.minY ?? -1
        captureScrollStep("wheelBefore", before: before, after: before)
        super.scrollWheel(with: event)
        captureScrollStep("wheelAfter", before: before, after: enclosingScrollView?.contentView.bounds.minY ?? -1)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.captureScrollStep("wheelNextFrame", before: before, after: self.enclosingScrollView?.contentView.bounds.minY ?? -1)
        }
    }

    override func adjustScroll(_ newVisible: NSRect) -> NSRect {
        guard tracksScrollDiagnostics else { return super.adjustScroll(newVisible) }
        let before = enclosingScrollView?.contentView.bounds.minY ?? -1
        let adjusted = super.adjustScroll(newVisible)
        captureScrollStep("adjustScroll", before: before, after: adjusted.minY,
                          detail: "proposed=\(newVisible) adjusted=\(adjusted)")
        return adjusted
    }

    private var lastScrollJumpDiagnosticAt: [String: TimeInterval] = [:]
    func recordScrollJump(stage: String, previousY: CGFloat) {
        guard tracksScrollDiagnostics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - (lastScrollJumpDiagnosticAt[stage] ?? 0) >= 0.25 else { return }
        lastScrollJumpDiagnosticAt[stage] = now
        let event = NSApp.currentEvent.flatMap { $0.type == .scrollWheel ? $0 : nil }
        let viewport = textLayoutManager?.textViewportLayoutController.viewportRange
        let content = textLayoutManager?.textContentManager
        let viewportStart = viewport.flatMap { range in content.map { $0.offset(from: $0.documentRange.location, to: range.location) } }
        let viewportEnd = viewport.flatMap { range in content.map { $0.offset(from: $0.documentRange.location, to: range.endLocation) } }
        let stack = stage == "viewportSample" || stage == "styleNextFrame" ? "sample" : Thread.callStackSymbols.prefix(14).joined(separator: " | ")
        TeachingDebugLogStore.append(
            "view=\(ObjectIdentifier(self)) stage=\(stage) beforeY=\(previousY) afterY=\(enclosingScrollView?.contentView.bounds.origin.y ?? -1) frame=\(frame) visible=\(visibleRect) viewportUTF16=\(String(describing: viewportStart))..\(String(describing: viewportEnd)) selection=\(selectedRange()) chars=\(textStorage?.length ?? 0) wheelY=\(event?.scrollingDeltaY ?? 0) phase=\(String(describing: event?.phase)) momentum=\(String(describing: event?.momentumPhase)) styling=\(isApplyingMarkdownStyle) marked=\(hasActiveMarkedText) stack=\(stack)",
            category: "Markdown.ScrollJump", force: true
        )
    }

    private var cachedSourceProjection: String?
    private var sourceStorageObserver: NSObjectProtocol?

    private func observeSourceStorage() {
        guard sourceStorageObserver == nil, let textStorage else { return }
        sourceStorageObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textStorage, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.textStorage?.editedMask.contains(.editedCharacters) == true else { return }
                self.cachedSourceProjection = nil
            }
        }
    }

    override func didChangeText() {
        cachedSourceProjection = nil
        super.didChangeText()
    }

    func seedSourceProjection(_ source: String) {
        observeSourceStorage()
        cachedSourceProjection = source
    }

    private var semanticSnapshot: NormalMarkdownSyntax.Snapshot?
    private var semanticWork: DispatchWorkItem?
    private var semanticGeneration = 0

    func invalidateSemanticSnapshot() {
        semanticWork?.cancel()
        semanticWork = nil
        semanticGeneration += 1
        semanticSnapshot = nil
    }

    func scheduleSemanticRefresh() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshSemanticSnapshot(from: self.markdownSourceStringPreservingAttachments())
        }
        semanticWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func refreshSemanticSnapshot(from source: String) {
        guard semanticSnapshot == nil else { return }
        semanticWork?.cancel()
        semanticWork = nil
        semanticGeneration += 1
        let generation = semanticGeneration
        let parseStart = MarkdownInteractionTrace.now
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snapshot = NormalMarkdownSyntax.parse(source)
            DispatchQueue.main.async {
                guard let self, generation == self.semanticGeneration else { return }
                self.interactionTrace?.stage("syntax.refresh", since: parseStart)
                self.semanticSnapshot = snapshot
                self.largeStyledViewport = nil
                self.scheduleLargeDocumentViewportStyle()
            }
        }
    }

    private func isSemanticLiteral(at offset: Int) -> Bool {
        semanticSnapshot?.isLiteral(at: offset) ?? false
    }

    private var lineRangeCache: [NSRange] = []
    private var cachedStringLength = -1
    private var markdownBlockCache: [Int: MarkdownBlock] = [:]
    private var currentDocumentStyle: MarkdownDocumentStyle?
    private var searchHighlightRanges: [NSRange] = []
    private var searchActiveRange: NSRange?
    private var currentSearchQuery = ""
    private var currentSearchActiveRange: NSRange?
    private var searchHighlightGeneration = 0
    private var pendingSearchHighlightWorkItem: DispatchWorkItem?
    private var idleStyleGeneration = 0
    private var pendingIdleStyleWorkItem: DispatchWorkItem?
    private var attachmentStyleGeneration = 0
    private var pendingAttachmentStyleWorkItem: DispatchWorkItem?
    private var pendingAttachmentLineRanges: [Int: NSRange] = [:]
    private var diagnostic38InputToFirstDrawStart: UInt64?
    var onDiagnostic38Duration: ((String, Double) -> Void)?
    var onDiagnostic38Count: ((String, Int) -> Void)?
    var onDiagnostic38SlowSample: ((String) -> Void)?
    var diagnosticCachedLineCount: Int { lineRangeCache.count }
    fileprivate let performanceDiagnostics = MarkdownPerformanceDiagnostics()

    var interactionTrace: MarkdownInteractionTrace?

    override func keyDown(with event: NSEvent) {
        if handleMarkdownImagePasteShortcut(event) { return }
        guard let interactionTrace else {
            super.keyDown(with: event)
            return
        }
        let kind: String
        switch event.keyCode {
        case 36, 76: kind = "return"
        case 51, 117: kind = "delete"
        default:
            if event.modifierFlags.contains(.command) || event.characters?.isEmpty != false
                || (123...126).contains(event.keyCode) {
                super.keyDown(with: event)
                return
            }
            kind = "input"
        }
        let start = MarkdownInteractionTrace.now
        let id = interactionTrace.input(kind: kind, eventTime: event.timestamp, startedAt: start)
        defer { interactionTrace.inputHandled(id: id, since: start, marked: hasActiveMarkedText) }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        super.draw(dirtyRect)
        interactionTrace?.didDraw()
        let drawDuration = MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart)
        if let inputStart = diagnostic38InputToFirstDrawStart {
            diagnostic38InputToFirstDrawStart = nil
            onDiagnostic38Duration?("输入至首次绘制", MarkdownTextKit2Diagnostic38.milliseconds(since: inputStart))
            onDiagnostic38Count?("输入后首次绘制次数", 1)
        }
        onDiagnostic38Duration?("draw", drawDuration)
        onDiagnostic38Count?("draw次数", 1)
        onDiagnostic38Count?("draw脏区高度", Int(dirtyRect.height.rounded()))
        if drawDuration > 16 {
            onDiagnostic38SlowSample?(
                "draw=\(String(format: "%.1f", drawDuration))ms dirty=\(NSStringFromRect(dirtyRect)) "
                    + "visible=\(NSStringFromRect(visibleRect)) bounds=\(NSStringFromRect(bounds))"
            )
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let style = currentDocumentStyle, MarkdownStyleRole.layoutRoles.contains(where: style.roleHasBand),
              let manager = textLayoutManager, let content = manager.textContentManager,
              let viewport = manager.textViewportLayoutController.viewportRange,
              let storage = textStorage else { return }
        var gradients: [MarkdownStyleRole: NSGradient] = [:]
        let origin = textContainerOrigin
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if frame.minY > rect.maxY { return false }
            guard frame.intersects(rect) else { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            guard (0..<storage.length).contains(offset), !isSemanticLiteral(at: offset) else { return true }
            let line = storage.mutableString.lineRange(for: NSRange(location: offset, length: 0))
            let rawLine = storage.mutableString.substring(with: line)
            let heading = semanticSnapshot?.headingLevel(at: line.location) ?? parseHeadingLevelForStyling(in: rawLine)
            let role = markdownFormattingRole(heading: heading, line: rawLine, literal: false)
            guard style.roleHasBand(role) else { return true }
            guard let first = fragment.textLineFragments.first,
                  let last = fragment.textLineFragments.last else { return true }
            let roleStyle = style.style(for: role)
            let fontSize = CGFloat(roleStyle.fontSize)
            let height = fontSize * 1.2
            let pad = min(0.3 * fontSize, 8)
            let startX = max(origin.x, frame.minX + first.typographicBounds.minX - pad)
            let endX = bounds.width - origin.x
            let band = NSRect(
                x: startX,
                y: frame.minY + first.typographicBounds.midY - height / 2,
                width: max(0, endX - startX),
                height: last.typographicBounds.midY - first.typographicBounds.midY + height
            )
            guard band.intersects(rect) else { return true }
            if gradients[role] == nil {
                let color = NodeMarkdownRenderContract.backgroundColor(from: NSColor(roleStyle.renderedColor))
                let middle = min(0.4, 7 * fontSize / band.width)
                gradients[role] = NSGradient(
                    colors: [0.28, 0.14, 0.04].map { color.withAlphaComponent($0) },
                    atLocations: [0, middle, 1],
                    colorSpace: .deviceRGB
                )
            }
            let radius = min(0.18 * fontSize, 8, band.height / 2)
            let path = NSBezierPath(roundedRect: band, xRadius: radius, yRadius: radius)
            NSGraphicsContext.saveGraphicsState()
            gradients[role]?.draw(in: path, angle: 0)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if MarkdownNativeShortcuts.handle(event, in: self) { return true }
        if handleMarkdownImagePasteShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    func markDiagnostic38InputStarted(at timestamp: UInt64) {
        diagnostic38InputToFirstDrawStart = timestamp
    }

    func allowsTeachingImageInsertion(replacing range: NSRange, with pastedText: String? = nil) -> Bool {
        guard let teachingImagePolicy else { return true }
        guard range.location >= 0, range.location <= (string as NSString).length,
              range.length >= 0, range.length <= (string as NSString).length - range.location else { return false }
        let start = markdownSourceStringPreservingAttachments(in: NSRange(location: 0, length: range.location)).utf16.count
        let length = markdownSourceStringPreservingAttachments(in: range).utf16.count
        return teachingImagePolicy.allows(
            in: markdownSourceStringPreservingAttachments(),
            replacing: NSRange(location: start, length: length),
            with: pastedText
        )
    }

    override func paste(_ sender: Any?) {
        if let source = MarkdownClipboard.source(from: .general), !source.isEmpty {
            _ = restoreAttachmentSourceTokensForSelectedLine()
            insertText(source, replacementRange: selectedRange())
            return
        }
        if insertPastedMarkdownImageIfAvailable() { return }
        super.paste(sender)
    }

    private func handleMarkdownImagePasteShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              !flags.contains(.shift),
              !flags.contains(.option),
              !flags.contains(.control),
              event.charactersIgnoringModifiers?.lowercased() == "v" else {
            return false
        }
        let pasteboard = NSPasteboard.general
        guard pasteboard.string(forType: .string)?.isEmpty != false,
              pasteboard.data(forType: .html) == nil else { return false }
        return insertPastedMarkdownImageIfAvailable()
    }

    private func insertPastedMarkdownImageIfAvailable() -> Bool {
        guard NodeMarkdownImageAssetService.hasPastedImage(),
              let markdownDirectoryURL = workingDirectoryURL else { return false }
        guard allowsTeachingImageInsertion(replacing: selectedRange()) else { return true }
        guard let selectedURL = NodeMarkdownImageAssetService.pastedImageURL() else { return true }
        let removesTemporaryImage = NodeMarkdownImageAssetService.isTemporaryPastedImageURL(selectedURL)
        defer {
            if removesTemporaryImage { try? FileManager.default.removeItem(at: selectedURL) }
        }
        guard let insertion = NodeMarkdownImageAssetService.insertMarkdownImage(
            selectedURL: selectedURL,
            markdownDirectoryURL: markdownDirectoryURL
        ) else {
            NSSound.beep()
            return true
        }
        _ = restoreAttachmentSourceTokensForSelectedLine()
        insertText(insertion.htmlSnippet, replacementRange: selectedRange())
        return true
    }

    deinit {
        if let sourceStorageObserver { NotificationCenter.default.removeObserver(sourceStorageObserver) }
        pendingLiveStyleWork?.cancel()
        cancelIdleMarkdownStyleCompletion()
        cancelPendingAttachmentStyleWork()
        cancelPendingSearchHighlightWork()
    }

    func restoreAttachmentSourceTokensForSelectedLine() -> Bool {
        guard let textStorage else { return false }
        let nsText = textStorage.string as NSString
        guard nsText.length > 0 else { return false }
        let selection = selectedRange()
        let safeLocation = max(0, min(selection.location, nsText.length))
        let anchor = safeLocation == nsText.length ? max(0, nsText.length - 1) : safeLocation
        let lineRange = nsText.lineRange(for: NSRange(location: anchor, length: 0))
        let restored = restoreAttachmentSourceTokens(in: lineRange)
        if restored {
            invalidateLineRangeCache()
            setSelectedRange(NSRange(location: min(safeLocation, (self.textStorage?.length ?? 0)), length: 0))
        }
        return restored
    }

    private func restoreAttachmentSourceTokens(in lineRange: NSRange) -> Bool {
        guard let textStorage else { return false }
        var replacements: [(range: NSRange, token: String)] = []
        textStorage.enumerateAttribute(
            markdownTextKit2AttachmentSourceTokenKey,
            in: NSIntersectionRange(lineRange, NSRange(location: 0, length: textStorage.length)),
            options: []
        ) { value, range, _ in
            guard let token = value as? String,
                  range.length > 0,
                  textStorage.attribute(.attachment, at: range.location, effectiveRange: nil) != nil else {
                return
            }
            replacements.append((range, token))
        }
        guard !replacements.isEmpty else { return false }
        isRestoringAttachmentSource = true
        textStorage.beginEditing()
        for replacement in replacements.reversed() {
            textStorage.replaceCharacters(in: replacement.range, with: replacement.token)
        }
        textStorage.endEditing()
        isRestoringAttachmentSource = false
        return true
    }

    func invalidateLineRangeCache() {
        cachedStringLength = -1
        markdownBlockCache.removeAll(keepingCapacity: true)
        pendingAttachmentLineRanges.removeAll(keepingCapacity: true)
        cancelIdleMarkdownStyleCompletion()
        cancelPendingAttachmentStyleWork()
        cancelPendingSearchHighlightWork()
    }

    func prepareCachesForTextEdit(affectedRange: NSRange, replacementString: String?) {
        guard let nsText = textStorage?.mutableString else { return }
        let replacement = replacementString ?? ""
        largeStyledViewport = nil
        if pendingLiveStyleWork != nil, let currentDocumentStyle {
            scheduleLiveStyleRefresh(style: currentDocumentStyle)
        }
        let impact: EditorDeletionImpact
        if replacement.isEmpty, affectedRange.length > 0 {
            impact = EditorDeletionClassifier.classifyDeletion(
                source: nsText,
                affectedRange: affectedRange
            ) { line in
                parseNumberedLine(in: line)?.markerLength ?? 0
            }
        } else if replacement.contains("\n")
                    || replacement.contains("\r")
                    || (affectedRange.length > 0
                        && nsText.range(of: "\n", options: [], range: NSIntersectionRange(
                            affectedRange,
                            NSRange(location: 0, length: nsText.length)
                        )).location != NSNotFound) {
            impact = .line
        } else {
            impact = .character
        }

        switch impact {
        case .character:
            onDiagnostic38Count?("字符级缓存失效", 1)
            invalidateLocalMarkdownCaches(around: affectedRange)
        case .line, .structure, .document:
            onDiagnostic38Count?("全文行缓存失效", 1)
            invalidateLineRangeCache()
        }
    }

    private func invalidateLocalMarkdownCaches(around affectedRange: NSRange) {
        cancelIdleMarkdownStyleCompletion()
        guard let nsText = textStorage?.mutableString else { return }
        guard nsText.length > 0 else {
            markdownBlockCache.removeAll(keepingCapacity: true)
            pendingAttachmentLineRanges.removeAll(keepingCapacity: true)
            return
        }
        let safeLocation = max(0, min(affectedRange.location, nsText.length - 1))
        let lineRange = nsText.lineRange(for: NSRange(location: safeLocation, length: 0))
        markdownBlockCache.removeValue(forKey: lineRange.location)
        pendingAttachmentLineRanges.removeValue(forKey: lineRange.location)
    }

    func applyMarkdownStyleToEntireDocument(style: MarkdownDocumentStyle) {
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let textStorage else { return }
        cancelIdleMarkdownStyleCompletion()
        currentDocumentStyle = style
        rebuildLineRangeCache()
        let fullRange = NSRange(location: 0, length: textStorage.length)
        applyMarkdownStyle(in: fullRange, style: style)
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.applyMarkdownStyleToEntireDocument",
            start: profileStart,
            details: MarkdownEditorPerformanceProbe.rangeDetails(fullRange, textLength: textStorage.length)
        )
    }

    // Above MiaoYan's UTF-16 ceiling, style a viewport instead of preparing every line.
    private static let largeDocumentLength = 1_000_000
    private var usesViewportStyling = false
    private var largeStyledViewport: NSRange?
    private var pendingViewportStyle: DispatchWorkItem?
    private var viewportStyleResumeTime = DispatchTime(uptimeNanoseconds: 0)

    private func scheduleLargeDocumentViewportStyle() {
        guard usesViewportStyling, pendingViewportStyle == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingViewportStyle = nil
            if DispatchTime.now() < self.viewportStyleResumeTime {
                self.scheduleLargeDocumentViewportStyle()
            } else {
                self.applyLargeDocumentViewportStyle()
            }
        }
        pendingViewportStyle = work
        if DispatchTime.now() < viewportStyleResumeTime {
            DispatchQueue.main.asyncAfter(deadline: viewportStyleResumeTime, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func applyLargeDocumentViewportStyle() {
        guard usesViewportStyling, !hasActiveMarkedText, let storage = textStorage,
              let style = currentDocumentStyle, let visible = visibleCharacterRange(),
              visible.length > 0 else { return }
        let target = expandedLineRange(for: visible)
        if let styled = largeStyledViewport, NSIntersectionRange(styled, target) == target { return }
        let clip = enclosingScrollView?.contentView as? MarkdownViewportClipView
        let wasBlocked = clip?.blocksLayoutScrolling ?? false
        clip?.blocksLayoutScrolling = true
        defer { clip?.blocksLayoutScrolling = wasBlocked }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.004
        let selection = selectedRange()
        var cursor = target.location
        if let styled = largeStyledViewport, NSLocationInRange(cursor, styled) {
            cursor = NSMaxRange(styled)
        }
        while cursor < min(NSMaxRange(target), storage.length) {
            var line = storage.mutableString.lineRange(for: NSRange(location: cursor, length: 0))
            if restoreAttachmentSourceTokens(in: line) {
                line = storage.mutableString.lineRange(for: NSRange(location: cursor, length: 0))
            }
            applyMarkdownStyle(in: line, style: style)
            cursor = NSMaxRange(line)
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        if selectedRange() != selection { setSelectedRange(selection) }
        largeStyledViewport = NSRange(location: target.location, length: cursor - target.location)
        if cursor < NSMaxRange(target) { scheduleLargeDocumentViewportStyle() }
    }

    private var pendingLiveStyleWork: DispatchWorkItem?

    func updateDocumentStyleInPlace(_ style: MarkdownDocumentStyle) {
        if isPreparingDocumentStyle {
            prepareDocumentStyleInBatches(style: style)
            return
        }
        currentDocumentStyle = style
        cancelPendingAttachmentStyleWork()
        pendingAttachmentLineRanges.removeAll(keepingCapacity: true)
        if usesViewportStyling {
            largeStyledViewport = nil
            scheduleLargeDocumentViewportStyle()
        } else {
            scheduleLiveStyleRefresh(style: style)
        }
    }

    private func scheduleLiveStyleRefresh(style: MarkdownDocumentStyle) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, let storage = self.textStorage else { return }
            let visible = self.visibleCharacterRange() ?? self.selectedNeighborhoodRange()
            let start = self.expandedLineRange(for: visible).location
            self.refreshStyleBatch(style: style, from: start, through: storage.length, wrapAt: start)
        }
        pendingLiveStyleWork?.cancel()
        pendingLiveStyleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func refreshStyleBatch(style: MarkdownDocumentStyle, from start: Int, through end: Int, wrapAt: Int?) {
        guard let storage = textStorage else {
            pendingLiveStyleWork = nil
            return
        }
        guard !hasActiveMarkedText else {
            scheduleLiveStyleRefresh(style: style)
            return
        }
        let clip = enclosingScrollView?.contentView as? MarkdownViewportClipView
        let wasBlocked = clip?.blocksLayoutScrolling ?? false
        clip?.blocksLayoutScrolling = true
        defer { clip?.blocksLayoutScrolling = wasBlocked }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.004
        let selection = selectedRange()
        var cursor = start
        while cursor < min(end, storage.length) {
            var line = storage.mutableString.lineRange(for: NSRange(location: cursor, length: 0))
            if restoreAttachmentSourceTokens(in: line) {
                line = storage.mutableString.lineRange(for: NSRange(location: cursor, length: 0))
            }
            applyMarkdownStyle(in: line, style: style, refreshingDocumentStyle: true)
            cursor = NSMaxRange(line)
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        if selectedRange() != selection { setSelectedRange(selection) }

        if cursor < min(end, storage.length) {
            enqueueLiveStyleBatch(style: style, from: cursor, through: end, wrapAt: wrapAt)
        } else if let wrapAt, wrapAt > 0 {
            enqueueLiveStyleBatch(style: style, from: 0, through: wrapAt, wrapAt: nil)
        } else {
            pendingLiveStyleWork = nil
            prepareTypingAttributesIfNeeded(at: selectedRange().location)
            if !currentSearchQuery.isEmpty {
                updateSearchHighlights(query: currentSearchQuery, activeRange: currentSearchActiveRange)
            }
            onDiagnostic38Count?("文档样式原地刷新完成", 1)
        }
    }

    private func enqueueLiveStyleBatch(style: MarkdownDocumentStyle, from start: Int, through end: Int, wrapAt: Int?) {
        let work = DispatchWorkItem { [weak self] in
            self?.refreshStyleBatch(style: style, from: start, through: end, wrapAt: wrapAt)
        }
        pendingLiveStyleWork = work
        DispatchQueue.main.async(execute: work)
    }

    func prepareDocumentStyleInBatches(style: MarkdownDocumentStyle) {
        pendingLiveStyleWork?.cancel()
        pendingLiveStyleWork = nil
        cancelIdleMarkdownStyleCompletion()
        cancelPendingAttachmentStyleWork()
        pendingAttachmentLineRanges.removeAll(keepingCapacity: true)
        semanticWork?.cancel()
        semanticGeneration += 1
        currentDocumentStyle = style
        let generation = idleStyleGeneration
        usesViewportStyling = (textStorage?.length ?? 0) > Self.largeDocumentLength
        largeStyledViewport = nil
        pendingViewportStyle?.cancel()
        pendingViewportStyle = nil
        let source = markdownSourceStringPreservingAttachments()
        if usesViewportStyling {
            semanticSnapshot = nil
            finishStylePreparation(layoutImmediately: false)
            scheduleLargeDocumentViewportStyle()
            refreshSemanticSnapshot(from: source)
            return
        }
        guard !source.isEmpty else {
            semanticSnapshot = nil
            finishStylePreparation()
            return
        }
        isPreparingDocumentStyle = true
        alphaValue = 0
        isEditable = false
        isSelectable = false
        startStylePreparationIndicator()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let snapshot = NormalMarkdownSyntax.parse(source)
            DispatchQueue.main.async {
                guard let self, self.idleStyleGeneration == generation else { return }
                self.semanticSnapshot = snapshot
                self.prepareStyleBatch(style: style, generation: generation, startingAt: 0)
            }
        }
    }


    func applyMarkdownStyleIncrementally(for editedRange: NSRange, style: MarkdownDocumentStyle) {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let textStorage else { return }
        currentDocumentStyle = style
        let totalLength = textStorage.length
        let safeLocation = max(0, min(editedRange.location, totalLength))
        let safeLength = max(0, min(editedRange.length, totalLength - safeLocation))
        let safeRange = NSRange(location: safeLocation, length: safeLength)
        let block = incrementalMarkdownBlock(containing: safeRange)
        let styleRange = incrementalMarkdownStyleRange(around: block.range)
        onDiagnostic38Count?("增量样式UTF16", styleRange.length)
        applyMarkdownStyle(in: styleRange, style: style, layers: [.block, .inline])
        markAttachmentStyleDirty(in: styleRange)
        schedulePendingAttachmentStyle(style: style, delay: 0.18)
        onDiagnostic38Duration?("结构增量样式", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.applyMarkdownStyleIncrementally",
            start: profileStart,
            details: "edited={\(editedRange.location),\(editedRange.length)},block=\(block.kind),range={\(styleRange.location),\(styleRange.length)},utf16=\(totalLength)"
        )
        MarkdownEditorPerformanceProbe.metric(
            "TextKit2.incrementalStyle",
            start: profileStart,
            budgetMs: 8,
            textLength: totalLength,
            details: "edited={\(editedRange.location),\(editedRange.length)},block=\(block.kind),range={\(styleRange.location),\(styleRange.length)}"
        )
    }

    /// Ordinary typing is a line-local transaction. It must not resolve a surrounding
    /// Markdown block or touch neighboring paragraphs merely because one character changed.
    func applyMarkdownStyleToEditedLine(for editedRange: NSRange, style: MarkdownDocumentStyle) {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let textStorage else { return }
        currentDocumentStyle = style
        let textLength = textStorage.length
        guard textLength > 0 else { return }
        let safeLocation = max(0, min(editedRange.location, textLength - 1))
        let lineRange = textStorage.mutableString.lineRange(
            for: NSRange(location: safeLocation, length: 0)
        )
        onDiagnostic38Count?("当前行样式UTF16", lineRange.length)
        applyMarkdownStyle(in: lineRange, style: style, layers: [.block, .inline])
        markAttachmentStyleDirty(in: lineRange)
        schedulePendingAttachmentStyle(style: style, delay: 0.24)
        onDiagnostic38Duration?("当前行样式内部", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
        MarkdownEditorPerformanceProbe.metric(
            "TextKit2.localLineStyle",
            start: profileStart,
            budgetMs: 8,
            textLength: textLength,
            details: "line={\(lineRange.location),\(lineRange.length)}"
        )
    }

    private func incrementalMarkdownBlock(containing range: NSRange) -> MarkdownBlock {
        guard let textStorage else { return MarkdownBlock(kind: .paragraph, range: range) }
        let nsText = textStorage.mutableString
        let textLength = nsText.length
        guard textLength > 0 else { return MarkdownBlock(kind: .paragraph, range: NSRange(location: 0, length: 0)) }

        let safeLocation = max(0, min(range.location, textLength))
        let safeEnd = max(safeLocation, min(NSMaxRange(range), textLength))
        let startAnchor = max(0, min(safeLocation, textLength - 1))
        let endAnchor = max(startAnchor, min(max(safeEnd - 1, safeLocation), textLength - 1))
        let startLine = nsText.lineRange(for: NSRange(location: startAnchor, length: 0))
        let endLine = nsText.lineRange(for: NSRange(location: endAnchor, length: 0))
        let cacheKey = startLine.location
        if let cachedBlock = markdownBlockCache[cacheKey],
           NSMaxRange(cachedBlock.range) <= textLength,
           NSIntersectionRange(cachedBlock.range, NSRange(location: startLine.location, length: NSMaxRange(endLine) - startLine.location)).length > 0 {
            return cachedBlock
        }

        let block = resolveMarkdownBlock(startLine: startLine, endLine: endLine, in: nsText)
        markdownBlockCache[cacheKey] = block
        return block
    }

    private func incrementalMarkdownStyleRange(around blockRange: NSRange) -> NSRange {
        guard let textStorage else { return blockRange }
        let nsText = textStorage.mutableString
        let contextStart = previousLineRange(before: blockRange.location, in: nsText)?.location ?? blockRange.location
        let contextEnd = nextLineRange(after: NSMaxRange(blockRange), in: nsText).map { NSMaxRange($0) } ?? NSMaxRange(blockRange)
        return NSRange(location: contextStart, length: max(0, contextEnd - contextStart))
    }

    private func resolveMarkdownBlock(startLine: NSRange, endLine: NSRange, in nsText: NSString) -> MarkdownBlock {
        let targetText = markdownBlockLineText(startLine, in: nsText)
        if isMarkdownFenceLine(targetText) {
            return MarkdownBlock(kind: .codeFence, range: delimitedMarkdownBlockRange(containing: startLine, in: nsText, isDelimiter: isMarkdownFenceLine))
        }
        if isMarkdownMathDelimiterLine(targetText) {
            return MarkdownBlock(kind: .mathBlock, range: delimitedMarkdownBlockRange(containing: startLine, in: nsText, isDelimiter: isMarkdownMathDelimiterLine))
        }
        if let fencedRange = containingDelimitedMarkdownBlockRange(containing: startLine, in: nsText, isDelimiter: isMarkdownFenceLine) {
            return MarkdownBlock(kind: .codeFence, range: fencedRange)
        }
        if let mathRange = containingDelimitedMarkdownBlockRange(containing: startLine, in: nsText, isDelimiter: isMarkdownMathDelimiterLine) {
            return MarkdownBlock(kind: .mathBlock, range: mathRange)
        }
        if parseHeadingLevelForStyling(in: targetText) != nil {
            return MarkdownBlock(kind: .heading, range: NSUnionRange(startLine, endLine))
        }
        if parseCommentLine(targetText) != nil {
            return MarkdownBlock(kind: .comment, range: contiguousMarkdownBlockRange(containing: startLine, in: nsText, matches: { parseCommentLine($0) != nil }))
        }
        if parseListLevel(in: targetText) != nil {
            return MarkdownBlock(kind: .list, range: contiguousMarkdownBlockRange(containing: startLine, in: nsText, matches: { parseListLevel(in: $0) != nil || $0.trimmingCharacters(in: .whitespaces).isEmpty }))
        }
        if isMarkdownQuoteLine(targetText) {
            return MarkdownBlock(kind: .quote, range: contiguousMarkdownBlockRange(containing: startLine, in: nsText, matches: isMarkdownQuoteLine))
        }
        if isMarkdownHTMLBlockLine(targetText) {
            return MarkdownBlock(kind: .htmlBlock, range: contiguousMarkdownBlockRange(containing: startLine, in: nsText, matches: { isMarkdownHTMLBlockLine($0) || !$0.trimmingCharacters(in: .whitespaces).isEmpty }))
        }
        return MarkdownBlock(kind: .paragraph, range: contiguousMarkdownBlockRange(containing: startLine, in: nsText, matches: isMarkdownParagraphLine))
    }

    private func containingDelimitedMarkdownBlockRange(containing lineRange: NSRange, in nsText: NSString, isDelimiter: (String) -> Bool) -> NSRange? {
        guard let openingLine = nearestPreviousDelimiterLine(beforeOrAt: lineRange, in: nsText, isDelimiter: isDelimiter) else { return nil }
        let closingLine = nearestNextDelimiterLine(after: NSMaxRange(openingLine), in: nsText, isDelimiter: isDelimiter)
        if lineRange.location == openingLine.location || closingLine.map({ lineRange.location <= $0.location }) == true {
            let end = closingLine.map { NSMaxRange($0) } ?? NSMaxRange(lineRange)
            return NSRange(location: openingLine.location, length: max(0, end - openingLine.location))
        }
        return nil
    }

    private func delimitedMarkdownBlockRange(containing lineRange: NSRange, in nsText: NSString, isDelimiter: (String) -> Bool) -> NSRange {
        let openingLine = nearestPreviousDelimiterLine(beforeOrAt: lineRange, in: nsText, isDelimiter: isDelimiter) ?? lineRange
        let closingLine = nearestNextDelimiterLine(after: NSMaxRange(openingLine), in: nsText, isDelimiter: isDelimiter)
        let end = closingLine.map { NSMaxRange($0) } ?? NSMaxRange(lineRange)
        return NSRange(location: openingLine.location, length: max(0, end - openingLine.location))
    }

    private func nearestPreviousDelimiterLine(beforeOrAt lineRange: NSRange, in nsText: NSString, isDelimiter: (String) -> Bool) -> NSRange? {
        var current = lineRange
        var scanned = 0
        while scanned < 240 {
            if isDelimiter(markdownBlockLineText(current, in: nsText)) {
                return current
            }
            guard let previous = previousLineRange(before: current.location, in: nsText) else { break }
            current = previous
            scanned += 1
        }
        return nil
    }

    private func nearestNextDelimiterLine(after location: Int, in nsText: NSString, isDelimiter: (String) -> Bool) -> NSRange? {
        var currentLocation = location
        var scanned = 0
        while currentLocation < nsText.length, scanned < 240 {
            let lineRange = nsText.lineRange(for: NSRange(location: currentLocation, length: 0))
            if isDelimiter(markdownBlockLineText(lineRange, in: nsText)) {
                return lineRange
            }
            currentLocation = NSMaxRange(lineRange)
            scanned += 1
        }
        return nil
    }

    private func contiguousMarkdownBlockRange(containing lineRange: NSRange, in nsText: NSString, matches: (String) -> Bool) -> NSRange {
        var start = lineRange
        var end = lineRange
        var scannedBackward = 0
        while scannedBackward < 120,
              let previous = previousLineRange(before: start.location, in: nsText),
              matches(markdownBlockLineText(previous, in: nsText)) {
            start = previous
            scannedBackward += 1
        }
        var scannedForward = 0
        while scannedForward < 120,
              let next = nextLineRange(after: NSMaxRange(end), in: nsText),
              matches(markdownBlockLineText(next, in: nsText)) {
            end = next
            scannedForward += 1
        }
        return NSRange(location: start.location, length: max(0, NSMaxRange(end) - start.location))
    }

    private func markdownBlockLineText(_ lineRange: NSRange, in nsText: NSString) -> String {
        let safeRange = NSIntersectionRange(lineRange, NSRange(location: 0, length: nsText.length))
        guard safeRange.length > 0 else { return "" }
        return markdownSourceStringPreservingAttachments(in: safeRange).trimmingSuffixNewline()
    }

    private func isMarkdownFenceLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
    }

    private func isMarkdownMathDelimiterLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces) == "$$"
    }

    private func isMarkdownQuoteLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
    }

    private func isMarkdownHTMLBlockLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<"), !trimmed.hasPrefix("</mark"), !trimmed.hasPrefix("<mark") else { return false }
        return trimmed.hasPrefix("<div") || trimmed.hasPrefix("<table") || trimmed.hasPrefix("<ul") || trimmed.hasPrefix("<ol") || trimmed.hasPrefix("<section") || trimmed.hasPrefix("<blockquote") || trimmed.hasPrefix("<pre") || trimmed.hasPrefix("<details")
    }

    private func isMarkdownParagraphLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        guard parseHeadingLevelForStyling(in: line) == nil else { return false }
        guard parseCommentLine(line) == nil else { return false }
        guard parseListLevel(in: line) == nil else { return false }
        guard !isMarkdownQuoteLine(line), !isMarkdownFenceLine(line), !isMarkdownMathDelimiterLine(line), !isMarkdownHTMLBlockLine(line) else { return false }
        return true
    }

    private func previousLineRange(before location: Int, in nsText: NSString) -> NSRange? {
        guard location > 0 else { return nil }
        let anchor = max(0, min(location - 1, nsText.length - 1))
        return nsText.lineRange(for: NSRange(location: anchor, length: 0))
    }

    private func nextLineRange(after location: Int, in nsText: NSString) -> NSRange? {
        guard location < nsText.length else { return nil }
        return nsText.lineRange(for: NSRange(location: location, length: 0))
    }

    private func rebuildLineRangeCache() {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let nsText = textStorage?.mutableString else { return }
        lineRangeCache = []
        lineRangeCache.reserveCapacity(max(1, nsText.length / 48))
        var location = 0
        while location < nsText.length {
            let range = nsText.lineRange(for: NSRange(location: location, length: 0))
            guard range.length > 0 else { break }
            lineRangeCache.append(range)
            location = NSMaxRange(range)
        }
        if nsText.length == 0 {
            lineRangeCache = [NSRange(location: 0, length: 0)]
        }
        cachedStringLength = nsText.length
        let rebuildDuration = MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart)
        onDiagnostic38Duration?("全文行缓存重建", rebuildDuration)
        onDiagnostic38Count?("全文行缓存重建次数", 1)
        onDiagnostic38Count?("全文行缓存扫描行", lineRangeCache.count)
        if rebuildDuration > 8 {
            onDiagnostic38SlowSample?(
                "全文行缓存重建=\(String(format: "%.1f", rebuildDuration))ms lines=\(lineRangeCache.count)"
            )
        }
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.rebuildLineRangeCache",
            start: profileStart,
            details: "lines=\(lineRangeCache.count),utf16=\(nsText.length)"
        )
    }

    private func cachedLineRange(containing range: NSRange) -> NSRange? {
        guard cachedStringLength == (self.textStorage?.length ?? 0), !lineRangeCache.isEmpty else { return nil }
        let location = max(0, range.location)
        var lower = 0
        var upper = lineRangeCache.count - 1
        while lower <= upper {
            let mid = (lower + upper) / 2
            let lineRange = lineRangeCache[mid]
            if location < lineRange.location {
                upper = mid - 1
            } else if location >= NSMaxRange(lineRange), NSMaxRange(lineRange) < cachedStringLength {
                lower = mid + 1
            } else {
                return lineRange
            }
        }
        return nil
    }

    private func visibleCharacterRange() -> NSRange? {
        performanceDiagnostics.checkPipeline(self, stage: "TextKit2可见范围")
        guard let manager = textLayoutManager,
              let content = manager.textContentManager,
              let range = manager.textViewportLayoutController.viewportRange else { return nil }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let end = content.offset(from: content.documentRange.location, to: range.endLocation)
        guard start >= 0, end >= start, end <= (self.textStorage?.length ?? 0) else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private func selectedNeighborhoodRange() -> NSRange {
        let textLength = textStorage?.length ?? 0
        let selection = selectedRange()
        let location = max(0, min(selection.location, textLength))
        let start = max(0, location - 8_000)
        let end = min(textLength, location + max(selection.length, 8_000))
        return NSRange(location: start, length: max(0, end - start))
    }

    private func expandedLineRange(for range: NSRange) -> NSRange {
        guard let textStorage else { return range }
        let textLength = textStorage.length
        guard textLength > 0 else { return NSRange(location: 0, length: 0) }
        let safeLocation = max(0, min(range.location, textLength))
        let safeEnd = max(safeLocation, min(NSMaxRange(range), textLength))
        let source = textStorage.mutableString
        let startLine = source.lineRange(for: NSRange(location: safeLocation, length: 0))
        let endAnchor = max(safeLocation, min(textLength - 1, max(safeLocation, safeEnd - 1)))
        let endLine = source.lineRange(for: NSRange(location: endAnchor, length: 0))
        return NSRange(location: startLine.location, length: NSMaxRange(endLine) - startLine.location)
    }

    private(set) var isPreparingDocumentStyle = false
    var onStylePreparationFinished: (() -> Void)?
    private var stylePreparationIndicator: NSProgressIndicator?
    private var pendingPreparationImages = Set<String>()
    private var preparationImageContinuation: (() -> Void)?

    private func startStylePreparationIndicator() {
        guard stylePreparationIndicator == nil, let scrollView = enclosingScrollView else { return }
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.setAccessibilityLabel("正在准备 Markdown")
        scrollView.addSubview(indicator)
        NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor)
        ])
        indicator.startAnimation(nil)
        stylePreparationIndicator = indicator
    }

    private func finishStylePreparation(layoutImmediately: Bool = true) {
        if layoutImmediately { enclosingScrollView?.layoutSubtreeIfNeeded() }
        isPreparingDocumentStyle = false
        stylePreparationIndicator?.removeFromSuperview()
        stylePreparationIndicator = nil
        isEditable = true
        isSelectable = true
        onStylePreparationFinished?()
        alphaValue = 1
        interactionTrace?.editorReady(length: textStorage?.length ?? 0, viewportStyling: usesViewportStyling)
    }

    private func prepareStyleBatch(style: MarkdownDocumentStyle, generation: Int, startingAt start: Int, retryingImage: Bool = false) {
        guard generation == idleStyleGeneration, let storage = textStorage else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.004
        var cursor = start
        var retry = retryingImage
        while cursor < storage.length {
            var line = storage.mutableString.lineRange(for: NSRange(location: cursor, length: 0))
            if !retry, restoreAttachmentSourceTokens(in: line) {
                line = storage.mutableString.lineRange(for: NSRange(location: cursor, length: 0))
            }
            applyMarkdownStyle(in: line, style: style, layers: retry ? [.attachment] : .all)
            retry = false
            if !pendingPreparationImages.isEmpty {
                let lineStart = cursor
                preparationImageContinuation = { [weak self] in
                    self?.prepareStyleBatch(style: style, generation: generation, startingAt: lineStart, retryingImage: true)
                }
                return
            }
            cursor = NSMaxRange(line)
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        if cursor >= storage.length {
            finishStylePreparation()
        } else {
            let next = cursor
            let work = DispatchWorkItem { [weak self] in
                self?.prepareStyleBatch(style: style, generation: generation, startingAt: next)
            }
            pendingIdleStyleWorkItem = work
            DispatchQueue.main.async(execute: work)
        }
    }

    private func cancelIdleMarkdownStyleCompletion() {
        idleStyleGeneration += 1
        pendingPreparationImages.removeAll()
        preparationImageContinuation = nil
        pendingIdleStyleWorkItem?.cancel()
        pendingIdleStyleWorkItem = nil
    }

    private func cancelPendingAttachmentStyleWork() {
        attachmentStyleGeneration += 1
        pendingAttachmentStyleWorkItem?.cancel()
        pendingAttachmentStyleWorkItem = nil
    }

    private func applyMarkdownStyle(
        in targetRange: NSRange,
        style: MarkdownDocumentStyle,
        layers: MarkdownStyleLayer = .all,
        refreshingDocumentStyle: Bool = false
    ) {
        guard let textStorage else { return }
        let totalLength = textStorage.length
        let safeLocation = max(0, min(targetRange.location, totalLength))
        let safeLength = max(0, min(targetRange.length, totalLength - safeLocation))
        let safeRange = NSRange(location: safeLocation, length: safeLength)
        guard safeRange.length > 0 || totalLength == 0 else { return }

        let nsText = textStorage.mutableString
        let actualLineRange = totalLength == 0 ? NSRange(location: 0, length: 0) : nsText.lineRange(for: safeRange)
        let selectedRange = selectedRange()
        if actualLineRange.length > 32_768 {
            // A huge paragraph must not cause a whole-paragraph attribute reset per keystroke.
            let center = min(max(actualLineRange.location, selectedRange.location), NSMaxRange(actualLineRange))
            let start = max(actualLineRange.location, center - 4_096)
            let end = min(NSMaxRange(actualLineRange), start + 8_192)
            let bounded = nsText.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
            if layers.contains(.block) || layers.contains(.inline) {
                isApplyingMarkdownStyle = true
                textStorage.addAttributes(bodyAttributes(for: style.body), range: isPreparingDocumentStyle || refreshingDocumentStyle ? actualLineRange : bounded)
                isApplyingMarkdownStyle = false
            }
            onDiagnostic38Count?("超长段落局部属性UTF16", bounded.length)
            return
        }
        isApplyingMarkdownStyle = true
        textStorage.beginEditing()
        if layers.contains(.block) || layers.contains(.inline) {
            textStorage.setAttributes(bodyAttributes(for: style.body), range: actualLineRange)
        }

        var lineLocation = actualLineRange.location
        var processedLineCount = 0
        while lineLocation < NSMaxRange(actualLineRange) {
            let lineRange = nsText.lineRange(for: NSRange(location: lineLocation, length: 0))
            if lineRange.length == 0 { break }
            processedLineCount += 1
            // A single pathological line must not run parsers/regular expressions on main.
            if lineRange.length > 32_768 {
                onDiagnostic38Count?("超长行延后样式", 1)
                lineLocation = NSMaxRange(lineRange)
                continue
            }

            var rawLine = nsText.substring(with: lineRange)
            if rawLine.hasSuffix("\n") { rawLine.removeLast() }
            let syntaxLine = markdownSourceStringPreservingAttachments(in: lineRange).trimmingSuffixNewline()

            if !layers.contains(.attachment),
               lineContainsMarkdownAttachment(lineRange),
               !isLineRangeEditing(lineRange) {
                markAttachmentStyleDirty(in: lineRange)
                lineLocation = NSMaxRange(lineRange)
                continue
            }

            if layers.contains(.block) {
                applyMarkdownBlockStyle(in: textStorage, rawLine: syntaxLine, lineRange: lineRange, style: style)
            }
            if layers.contains(.inline), !isSemanticLiteral(at: lineRange.location) {
                applyMarkdownInlineStyle(in: textStorage, rawLine: syntaxLine, lineRange: lineRange, style: style)
            }
            if layers.contains(.attachment), !isSemanticLiteral(at: lineRange.location),
               isPreparingDocumentStyle || !isLineRangeEditing(lineRange) {
                applyMarkdownAttachments(in: textStorage, rawLine: syntaxLine, lineRange: lineRange, style: style)
            }

            lineLocation = NSMaxRange(lineRange)
        }

        textStorage.endEditing()
        if self.selectedRange() != selectedRange {
            setSelectedRange(selectedRange)
        }
        isApplyingMarkdownStyle = false
        onDiagnostic38Count?("样式处理行", processedLineCount)
        onDiagnostic38Count?("样式处理UTF16", actualLineRange.length)
    }

    private func applyMarkdownBlockStyle(
        in textStorage: NSTextStorage,
        rawLine: String,
        lineRange: NSRange,
        style: MarkdownDocumentStyle
    ) {
        let heading = semanticSnapshot?.headingLevel(at: lineRange.location) ?? parseHeadingLevelForStyling(in: rawLine)
        let role = markdownFormattingRole(heading: heading, line: rawLine, literal: isSemanticLiteral(at: lineRange.location))
        let roleStyle = style.renderedRole(role)
        applyRoleStyle(roleStyle, to: textStorage, range: lineRange)
        if !isSemanticLiteral(at: lineRange.location),
           let prefix = markdownSourceHangingPrefix(in: rawLine), !prefix.hasPrefix("#") {
            let leading = prefix.prefix(while: { $0 == " " }).utf16.count
            let markerLen = max(0, prefix.utf16.count - leading)
            if markerLen > 0, lineRange.location + leading + markerLen <= NSMaxRange(lineRange) {
                textStorage.addAttribute(
                    .foregroundColor,
                    value: NSColor(style.listMarkerColor),
                    range: NSRange(location: lineRange.location + leading, length: markerLen)
                )
            }
        }

        textStorage.addAttributes(
            [.paragraphStyle: textKit2ParagraphStyle(
                rawLine: rawLine,
                roleStyle: roleStyle,
                progressivelyIndentHeadings: style.progressivelyIndentHeadings,
                progressiveIndentStep: style.progressiveIndentStep
            )],
            range: lineRange
        )
    }

    private func applyMarkdownInlineStyle(
        in textStorage: NSTextStorage,
        rawLine: String,
        lineRange: NSRange,
        style: MarkdownDocumentStyle
    ) {
        let semantic = NormalMarkdownSyntax.parse(rawLine)
        func semanticRanges(_ kind: NormalMarkdownSyntax.Span.Kind) -> [NSRange] {
            semantic.spans.filter { $0.kind == kind }.map {
                NSRange(location: lineRange.location + $0.range.location, length: $0.range.length)
            }
        }
        for codeRange in semanticRanges(.code) {
            let codeFont = NSFont.monospacedSystemFont(ofSize: style.body.fontSize, weight: .regular)
            textStorage.addAttributes([
                .font: codeFont,
                .foregroundColor: NSColor.systemOrange,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
            ], range: codeRange)
        }

        for codeRange in parseInlineRegexCaptureRanges(pattern: #"<code>([^<\n]+)</code>"#, in: rawLine, base: lineRange.location, options: [.caseInsensitive]) {
            let codeFont = NSFont.monospacedSystemFont(ofSize: style.body.fontSize, weight: .regular)
            textStorage.addAttributes([
                .font: codeFont,
                .foregroundColor: NSColor.systemOrange,
                .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.28)
            ], range: codeRange)
        }

        for strongRange in semanticRanges(.strong) {
            let existingFont = (textStorage.attribute(.font, at: max(0, min(strongRange.location, max(0, textStorage.length - 1))), effectiveRange: nil) as? NSFont) ?? markdownResolvedFont(name: style.body.fontName, size: style.body.fontSize)
            let boldFont = NSFont.monospacedSystemFont(ofSize: existingFont.pointSize, weight: .bold)
            textStorage.addAttributes([
                .font: boldFont,
                .foregroundColor: NSColor.systemOrange
            ], range: strongRange)
        }

        let htmlStrongMatches = parseInlineHTMLTagMatches(
            pattern: #"<(?:b|strong)>([^<\n]+)</(?:b|strong)>"#,
            in: rawLine,
            base: lineRange.location,
            options: [.caseInsensitive]
        )
        for match in htmlStrongMatches {
            let strongRange = match.content
            let existingFont = (textStorage.attribute(.font, at: max(0, min(strongRange.location, max(0, textStorage.length - 1))), effectiveRange: nil) as? NSFont) ?? markdownResolvedFont(name: style.body.fontName, size: style.body.fontSize)
            let boldFont = NSFont.monospacedSystemFont(ofSize: existingFont.pointSize, weight: .bold)
            textStorage.addAttributes([
                .font: boldFont,
                .foregroundColor: NSColor.systemOrange
            ], range: strongRange)
            if !isLineRangeEditing(lineRange) {
                hideInlineMarkdownDelimiters(
                    in: textStorage,
                    fullRange: match.full,
                    contentRange: match.content
                )
            }
        }

        for italicRange in semanticRanges(.emphasis) {
            let existingFont = (textStorage.attribute(.font, at: max(0, min(italicRange.location, max(0, textStorage.length - 1))), effectiveRange: nil) as? NSFont) ?? markdownResolvedFont(name: style.body.fontName, size: style.body.fontSize)
            let italicFont = NSFontManager.shared.convert(existingFont, toHaveTrait: .italicFontMask)
            textStorage.addAttributes([
                .font: italicFont
            ], range: italicRange)
        }

        let htmlItalicRanges = parseInlineRegexCaptureRanges(
            pattern: #"<(?:i|em)>([^<\n]+)</(?:i|em)>"#,
            in: rawLine,
            base: lineRange.location,
            options: [.caseInsensitive]
        )
        for italicRange in htmlItalicRanges {
            let existingFont = (textStorage.attribute(.font, at: max(0, min(italicRange.location, max(0, textStorage.length - 1))), effectiveRange: nil) as? NSFont) ?? markdownResolvedFont(name: style.body.fontName, size: style.body.fontSize)
            let italicFont = NSFontManager.shared.convert(existingFont, toHaveTrait: .italicFontMask)
            textStorage.addAttributes([.font: italicFont], range: italicRange)
        }

        for linkRange in semanticRanges(.link) {
            textStorage.addAttributes([
                .foregroundColor: NSColor.systemBlue,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: linkRange)
        }

        for mathRange in parseInlineMathRanges(in: rawLine, base: lineRange.location) {
            textStorage.addAttributes([
                .foregroundColor: NSColor.systemCyan
            ], range: mathRange)
        }

        for highlightRange in parseInlineHighlightRanges(in: rawLine, base: lineRange.location) {
            textStorage.addAttributes([
                .foregroundColor: NSColor.labelColor,
                .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35)
            ], range: highlightRange)
        }

        for highlightRange in parseInlineRegexCaptureRanges(pattern: #"<mark>([^<\n]+)</mark>"#, in: rawLine, base: lineRange.location, options: [.caseInsensitive]) {
            textStorage.addAttributes([
                .foregroundColor: NSColor.labelColor,
                .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35)
            ], range: highlightRange)
        }

        for underlineRange in parseInlineUnderlineRanges(in: rawLine, base: lineRange.location) {
            textStorage.addAttributes([
                .foregroundColor: NSColor.systemBlue,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: underlineRange)
        }

        let strikeRanges = parseInlineRegexCaptureRanges(pattern: #"~~([^~\n]+)~~"#, in: rawLine, base: lineRange.location)
            + parseInlineRegexCaptureRanges(pattern: #"<(?:s|del)>([^<\n]+)</(?:s|del)>"#, in: rawLine, base: lineRange.location, options: [.caseInsensitive])
        for strikeRange in strikeRanges {
            textStorage.addAttributes([
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: NSColor.systemRed
            ], range: strikeRange)
        }
    }

    private func lineContainsMarkdownAttachment(_ lineRange: NSRange) -> Bool {
        guard let textStorage else { return false }
        var containsAttachment = false
        textStorage.enumerateAttribute(
            markdownTextKit2AttachmentSourceTokenKey,
            in: NSIntersectionRange(lineRange, NSRange(location: 0, length: textStorage.length)),
            options: []
        ) { value, range, stop in
            if value is String,
               range.length > 0,
               textStorage.attribute(.attachment, at: range.location, effectiveRange: nil) != nil {
                containsAttachment = true
                stop.pointee = true
            }
        }
        return containsAttachment
    }

    private func markAttachmentStyleDirty(in range: NSRange) {
        guard let textStorage else { return }
        let nsText = textStorage.mutableString
        let fullRange = NSRange(location: 0, length: textStorage.length)
        let targetRange = expandedLineRange(for: NSIntersectionRange(range, fullRange))
        var location = targetRange.location
        while location < NSMaxRange(targetRange), location < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: location, length: 0))
            guard lineRange.length > 0 else { break }
            pendingAttachmentLineRanges[lineRange.location] = lineRange
            location = NSMaxRange(lineRange)
        }
    }

    private func schedulePendingAttachmentStyle(style: MarkdownDocumentStyle, delay: TimeInterval) {
        guard !pendingAttachmentLineRanges.isEmpty else { return }
        cancelPendingAttachmentStyleWork()
        let generation = attachmentStyleGeneration
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard generation == self.attachmentStyleGeneration else { return }
            self.applyPendingAttachmentStyle(style: style, limit: 32)
            if !self.pendingAttachmentLineRanges.isEmpty {
                self.schedulePendingAttachmentStyle(style: style, delay: 0.12)
            }
        }
        pendingAttachmentStyleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func applyPendingAttachmentStyle(style: MarkdownDocumentStyle, limit: Int) {
        guard let textStorage else { return }
        let profileStart = MarkdownEditorPerformanceProbe.start()
        let orderedKeys = pendingAttachmentLineRanges.keys.sorted()
        var processed = 0
        for key in orderedKeys {
            guard processed < limit else { break }
            guard let lineRange = pendingAttachmentLineRanges.removeValue(forKey: key) else { continue }
            guard NSMaxRange(lineRange) <= textStorage.length else { continue }
            applyMarkdownStyle(in: lineRange, style: style, layers: [.attachment])
            processed += 1
        }
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.applyPendingAttachmentStyle",
            start: profileStart,
            details: "processed=\(processed),remaining=\(pendingAttachmentLineRanges.count),utf16=\(textStorage.length)"
        )
        MarkdownEditorPerformanceProbe.metric(
            "TextKit2.attachmentIdle",
            start: profileStart,
            budgetMs: 24,
            textLength: textStorage.length,
            details: "processed=\(processed),remaining=\(pendingAttachmentLineRanges.count)"
        )
    }

    private func bodyAttributes(for style: MarkdownRoleStyle) -> [NSAttributedString.Key: Any] {
        let font = markdownResolvedFont(name: style.fontName, size: style.fontSize)
        return [
            .font: font,
            .foregroundColor: NSColor(style.renderedColor),
            .paragraphStyle: textKit2ParagraphStyle(rawLine: "", font: font)
        ]
    }

    private func textKit2ParagraphStyle(
        rawLine: String,
        roleStyle: MarkdownRoleStyle,
        progressivelyIndentHeadings: Bool = false,
        progressiveIndentStep: Double = 24
    ) -> NSParagraphStyle {
        let font = markdownResolvedFont(name: roleStyle.fontName, size: roleStyle.fontSize)
        return textKit2ParagraphStyle(
            rawLine: rawLine,
            font: font,
            baseIndent: markdownHeadingIndent(in: rawLine, enabled: progressivelyIndentHeadings, step: progressiveIndentStep)
        )
    }

    private func textKit2ParagraphStyle(rawLine: String, font: NSFont, baseIndent: CGFloat = 0) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.firstLineHeadIndent = baseIndent
        paragraph.headIndent = baseIndent
        paragraph.paragraphSpacingBefore = 0
        paragraph.paragraphSpacing = 0
        paragraph.lineSpacing = 0

        if let prefix = markdownHangingPrefix(in: rawLine) {
            paragraph.headIndent += ceil((prefix as NSString).size(withAttributes: [.font: font]).width)
        }

        let glyphHeight = ceil(font.ascender - font.descender + max(0, font.leading))
        let stableLineHeight = max(glyphHeight + 6, ceil(font.pointSize * 1.6))
        paragraph.minimumLineHeight = stableLineHeight
        paragraph.maximumLineHeight = stableLineHeight
        return paragraph
    }

    private func isLineRangeEditing(_ lineRange: NSRange) -> Bool {
        let selection = selectedRange()
        if selection.length == 0 {
            return NSLocationInRange(selection.location, lineRange)
                || selection.location == NSMaxRange(lineRange)
        }
        return NSIntersectionRange(selection, lineRange).length > 0
    }

    private func applyMarkdownAttachments(
        in textStorage: NSTextStorage,
        rawLine: String,
        lineRange: NSRange,
        style: MarkdownDocumentStyle
    ) {
        _ = applyImageAttachments(in: textStorage, rawLine: rawLine, lineRange: lineRange, style: style)
    }

    private func applyImageAttachments(
        in textStorage: NSTextStorage,
        rawLine: String,
        lineRange: NSRange,
        style: MarkdownDocumentStyle
    ) -> [NSRange] {
        let nsLine = rawLine as NSString
        let fullRange = NSRange(location: 0, length: nsLine.length)
        guard let regex = try? NSRegularExpression(pattern: #"<img\s+[^>\n]*src=\"([^\"]+)\"[^>\n]*>"#, options: [.caseInsensitive]) else {
            return []
        }
        var appliedRanges: [NSRange] = []
        for match in regex.matches(in: rawLine, options: [], range: fullRange).reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let sourceRange = match.range(at: 1)
            guard sourceRange.location != NSNotFound, sourceRange.length > 0 else { continue }
            let absoluteRange = NSRange(location: lineRange.location + match.range.location, length: match.range.length)
            let tagText = nsLine.substring(with: match.range)
            let sourcePath = nsLine.substring(with: sourceRange).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sourcePath.isEmpty else { continue }
            let width = markdownImageWidth(from: tagText) ?? 600
            if applyImageAttachment(in: textStorage, range: absoluteRange, sourcePath: sourcePath, targetWidth: width, sourceToken: tagText, style: style) {
                appliedRanges.append(absoluteRange)
            }
        }
        return appliedRanges
    }

    private func applyFormulaAttachments(
        in textStorage: NSTextStorage,
        rawLine: String,
        lineRange: NSRange,
        style: MarkdownDocumentStyle,
        excludedRanges: [NSRange]
    ) {
        let formulas = markdownFormulaRanges(in: rawLine, base: lineRange.location)
        for formula in formulas.reversed() {
            guard !excludedRanges.contains(where: { NSIntersectionRange($0, formula.fullRange).length > 0 }) else { continue }
            let sourceToken = (textStorage.string as NSString).substring(with: formula.fullRange)
            let fontSize = formula.isDisplay ? max(style.body.fontSize * 1.2, 18) : max(style.body.fontSize, 14)
            _ = applyFormulaAttachment(
                in: textStorage,
                range: formula.fullRange,
                latex: formula.latex,
                isDisplay: formula.isDisplay,
                textColor: NSColor(style.body.renderedColor),
                fontSize: fontSize,
                sourceToken: sourceToken,
                style: style
            )
        }
    }

    private func markdownFormulaRanges(in rawLine: String, base: Int) -> [(fullRange: NSRange, latex: String, isDisplay: Bool)] {
        let patterns: [(String, Bool)] = [
            (#"\$\$([^$\n]+)\$\$"#, true),
            (#"(?<!\$)\$([^$\n]+)\$(?!\$)"#, false),
            (#"\\\(([^)\n]+)\\\)"#, false),
            (#"\\\[([^\]\n]+)\\\]"#, true)
        ]
        let nsLine = rawLine as NSString
        let fullRange = NSRange(location: 0, length: nsLine.length)
        var result: [(fullRange: NSRange, latex: String, isDisplay: Bool)] = []
        for (pattern, isDisplay) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: rawLine, options: [], range: fullRange) {
                guard match.numberOfRanges > 1 else { continue }
                let latexRange = match.range(at: 1)
                guard latexRange.location != NSNotFound, latexRange.length > 0 else { continue }
                let absoluteFullRange = NSRange(location: base + match.range.location, length: match.range.length)
                guard !result.contains(where: { NSIntersectionRange($0.fullRange, absoluteFullRange).length > 0 }) else { continue }
                result.append((absoluteFullRange, nsLine.substring(with: latexRange), isDisplay))
            }
        }
        return result.sorted { $0.fullRange.location < $1.fullRange.location }
    }

    private func applyFormulaAttachment(
        in textStorage: NSTextStorage,
        range: NSRange,
        latex: String,
        isDisplay: Bool,
        textColor: NSColor,
        fontSize: CGFloat,
        sourceToken: String,
        style: MarkdownDocumentStyle
    ) -> Bool {
        #if canImport(SwiftMath)
        guard let image = markdownFormulaImage(latex: latex, isDisplay: isDisplay, textColor: textColor, fontSize: fontSize) else { return false }
        let scale = max(1, MarkdownTextKit2InlineAttachment.renderScale)
        let width = image.size.width / scale
        let height = image.size.height / scale
        guard width > 0, height > 0 else { return false }
        prepareRangeForAttachment(in: textStorage, range: range, sourceToken: sourceToken, style: style)
        let attachment = MarkdownTextKit2InlineAttachment(image: image, width: width, height: height)
        textStorage.addAttributes(
            [
                .attachment: attachment,
                .baselineOffset: 0
            ],
            range: NSRange(location: range.location, length: 1)
        )
        return true
        #else
        return false
        #endif
    }

    private func applyImageAttachment(
        in textStorage: NSTextStorage,
        range: NSRange,
        sourcePath: String,
        targetWidth: CGFloat,
        sourceToken: String,
        style: MarkdownDocumentStyle
    ) -> Bool {
        let generation = idleStyleGeneration
        guard let imageURL = resolvedMarkdownImageURL(from: sourcePath),
              let image = MarkdownImageDecodeCache.shared.image(at: imageURL, width: targetWidth, owner: self, onPending: { key in
                  if isPreparingDocumentStyle { pendingPreparationImages.insert(key) }
              }, onReady: { [weak self] key in
                  guard let self, self.idleStyleGeneration == generation, self.currentDocumentStyle == style else { return }
                  if self.isPreparingDocumentStyle {
                      guard self.pendingPreparationImages.remove(key) != nil, self.pendingPreparationImages.isEmpty else { return }
                      let continuation = self.preparationImageContinuation
                      self.preparationImageContinuation = nil
                      continuation?()
                  } else if let storage = self.textStorage, NSMaxRange(range) <= storage.length,
                            storage.mutableString.substring(with: range) == sourceToken,
                            !self.hasActiveMarkedText {
                      self.applyMarkdownStyle(in: range, style: style, layers: [.attachment])
                  }
              }),
              image.size.width > 0,
              image.size.height > 0 else {
            return false
        }
        let width = max(120, targetWidth)
        let height = max(40, width * (image.size.height / image.size.width))
        prepareRangeForAttachment(in: textStorage, range: range, sourceToken: sourceToken, style: style)
        let attachment = MarkdownTextKit2InlineAttachment(image: image, width: width, height: height)
        textStorage.addAttributes(
            [
                .attachment: attachment,
                .baselineOffset: 0
            ],
            range: NSRange(location: range.location, length: 1)
        )
        return true
    }

    private func prepareRangeForAttachment(
        in textStorage: NSTextStorage,
        range: NSRange,
        sourceToken: String,
        style: MarkdownDocumentStyle
    ) {
        guard range.length > 0 else { return }
        let anchorRange = NSRange(location: range.location, length: 1)
        if (textStorage.string as NSString).substring(with: anchorRange) != "\u{FFFC}" {
            textStorage.replaceCharacters(in: anchorRange, with: "\u{FFFC}")
        }
        textStorage.addAttributes(
            [
                .font: markdownResolvedFont(name: style.body.fontName, size: style.body.fontSize),
                .foregroundColor: NSColor.clear,
                .kern: 0,
                .ligature: 0,
                markdownTextKit2AttachmentSourceTokenKey: sourceToken
            ],
            range: range
        )
        if range.length > 1 {
            textStorage.addAttributes(
                [
                    .foregroundColor: NSColor.clear,
                    .font: NSFont.monospacedSystemFont(ofSize: 0.1, weight: .regular),
                    .kern: -2.0
                ],
                range: NSRange(location: range.location + 1, length: range.length - 1)
            )
        }
    }

    func markdownSourceStringPreservingAttachments() -> String {
        observeSourceStorage()
        if let cachedSourceProjection { return cachedSourceProjection }
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        defer {
            onDiagnostic38Duration?("全文源码字符串生成", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
            onDiagnostic38Count?("全文源码字符串生成次数", 1)
        }
        guard let textStorage else { return string }
        if textStorage.mutableString.range(of: "\u{fffc}").location == NSNotFound {
            let source = textStorage.string
            cachedSourceProjection = source
            return source
        }
        let source = markdownSourceStringPreservingAttachments(in: NSRange(location: 0, length: textStorage.length))
        cachedSourceProjection = source
        return source
    }

    private func markdownSourceStringPreservingAttachments(in range: NSRange) -> String {
        guard let textStorage else { return string }
        let safeRange = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
        guard safeRange.length > 0 else { return "" }
        let output = NSMutableString(string: textStorage.mutableString.substring(with: safeRange))
        var replacements: [(NSRange, String)] = []
        textStorage.enumerateAttribute(markdownTextKit2AttachmentSourceTokenKey, in: safeRange) { value, tokenRange, _ in
            guard let token = value as? String else { return }
            let length = (token as NSString).length
            guard length > 0 else { return }
            var cursor = tokenRange.location
            while cursor < NSMaxRange(tokenRange) {
                let anchor = textStorage.mutableString.range(of: "\u{FFFC}", range: NSRange(location: cursor, length: NSMaxRange(tokenRange) - cursor))
                guard anchor.location != NSNotFound, anchor.location + length <= NSMaxRange(safeRange) else { break }
                replacements.append((NSRange(location: anchor.location - safeRange.location, length: length), token))
                cursor = anchor.location + length
            }
        }
        for (range, token) in replacements.reversed() { output.replaceCharacters(in: range, with: token) }
        return output as String
    }

    private func markdownImageWidth(from tagText: String) -> CGFloat? {
        guard let regex = try? NSRegularExpression(pattern: #"width\s*=\s*\"(\d+)\""#, options: [.caseInsensitive]) else { return nil }
        let nsTag = tagText as NSString
        let range = NSRange(location: 0, length: nsTag.length)
        guard let match = regex.firstMatch(in: tagText, options: [], range: range), match.numberOfRanges > 1 else { return nil }
        return CGFloat(Int(nsTag.substring(with: match.range(at: 1))) ?? 0)
    }

    private func resolvedMarkdownImageURL(from sourcePath: String) -> URL? {
        if let directURL = URL(string: sourcePath), directURL.isFileURL {
            return directURL
        }
        if sourcePath.hasPrefix("/") {
            return URL(fileURLWithPath: sourcePath)
        }
        if sourcePath.contains("%"), let workingDirectoryURL,
           let relativeURL = URL(string: sourcePath, relativeTo: workingDirectoryURL), relativeURL.isFileURL {
            return relativeURL.standardizedFileURL
        }
        return workingDirectoryURL?.appendingPathComponent(sourcePath).standardizedFileURL
    }

    #if canImport(SwiftMath)
    private static let formulaImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private func markdownFormulaImage(latex: String, isDisplay: Bool, textColor: NSColor, fontSize: CGFloat) -> NSImage? {
        let normalized = NodeMarkdownFormulaLatexNormalizer.normalize(latex)
        let color = textColor.usingColorSpace(.deviceRGB) ?? textColor
        let key = "\(normalized)|\(isDisplay)|\(fontSize)|\(color.description)" as NSString
        if let cached = Self.formulaImageCache.object(forKey: key) { return cached }
        let imageBuilder = MTMathImage(
            latex: normalized,
            fontSize: fontSize * MarkdownTextKit2InlineAttachment.renderScale,
            textColor: color,
            labelMode: isDisplay ? .display : .text,
            textAlignment: .left
        )
        let result = imageBuilder.asImage()
        guard result.0 == nil else { return nil }
        if let image = result.1 {
            Self.formulaImageCache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        }
        return result.1
    }
    #endif

    func applyQuickInputIfNeeded() -> Bool {
        guard !isApplyingQuickInputReplacement else { return false }
        guard let textStorage else { return false }
        let selection = selectedRange()
        guard selection.length == 0 else { return false }

        let nsText = textStorage.mutableString
        let caret = max(0, min(selection.location, nsText.length))
        let prefixStart = max(0, caret - 8_192)
        let prefix = nsText.substring(with: NSRange(location: prefixStart, length: caret - prefixStart))

        if applyPairQuickInputIfNeeded(
            textStorage: textStorage,
            prefix: prefix,
            prefixStart: prefixStart,
            caret: caret
        ) {
            return true
        }

        for candidate in quickInputSingleCandidates() {
            guard !candidate.trigger.isEmpty else { continue }
            guard candidate.replacement != candidate.trigger else { continue }
            guard prefix.hasSuffix(candidate.trigger) else { continue }

            let triggerLength = (candidate.trigger as NSString).length
            let replacementLength = (candidate.replacement as NSString).length
            let start = caret - triggerLength
            guard start >= 0 else { continue }

            isApplyingQuickInputReplacement = true
            textStorage.beginEditing()
            textStorage.replaceCharacters(in: NSRange(location: start, length: triggerLength), with: candidate.replacement)
            textStorage.endEditing()
            setSelectedRange(NSRange(location: start + replacementLength, length: 0))
            isApplyingQuickInputReplacement = false
            return true
        }
        return false
    }

    private func applyPairQuickInputIfNeeded(
        textStorage: NSTextStorage,
        prefix: String,
        prefixStart: Int,
        caret: Int
    ) -> Bool {
        let nsPrefix = prefix as NSString

        for pairRule in quickInputPairCandidates() {
            let openTrigger = pairRule.openTrigger
            let closeTrigger = pairRule.closeTrigger
            guard !openTrigger.isEmpty, !closeTrigger.isEmpty else { continue }
            guard pairRule.openReplacement != openTrigger || pairRule.closeReplacement != closeTrigger else { continue }
            guard prefix.hasSuffix(closeTrigger) else { continue }

            let closeLength = (closeTrigger as NSString).length
            let openLength = (openTrigger as NSString).length
            let closeStart = caret - closeLength
            guard closeStart >= 0 else { continue }

            let localCloseStart = closeStart - prefixStart
            guard localCloseStart >= 0 else { continue }
            let searchRange = NSRange(location: 0, length: localCloseStart)
            let localOpenRange = nsPrefix.range(of: openTrigger, options: .backwards, range: searchRange)
            guard localOpenRange.location != NSNotFound else { continue }

            let localContentStart = localOpenRange.location + openLength
            guard localContentStart <= localCloseStart else { continue }
            let contentLength = localCloseStart - localContentStart
            let content = nsPrefix.substring(with: NSRange(location: localContentStart, length: contentLength))
            let replacement = pairRule.openReplacement + content + pairRule.closeReplacement
            let openLocation = prefixStart + localOpenRange.location

            isApplyingQuickInputReplacement = true
            textStorage.beginEditing()
            textStorage.replaceCharacters(
                in: NSRange(location: openLocation, length: caret - openLocation),
                with: replacement
            )
            textStorage.endEditing()
            setSelectedRange(NSRange(location: openLocation + (replacement as NSString).length, length: 0))
            isApplyingQuickInputReplacement = false
            return true
        }

        return false
    }

    private func quickInputSingleCandidates() -> [(trigger: String, replacement: String)] {
        quickInputSettings.singleRules
            .map { ($0.trigger, $0.replacement) }
            .sorted {
                ($0.trigger as NSString).length > ($1.trigger as NSString).length
            }
    }

    private func quickInputPairCandidates() -> [MarkdownPairShortcutRule] {
        quickInputSettings.pairRules.sorted {
            let lhsClose = ($0.closeTrigger as NSString).length
            let rhsClose = ($1.closeTrigger as NSString).length
            if lhsClose != rhsClose {
                return lhsClose > rhsClose
            }
            return ($0.openTrigger as NSString).length > ($1.openTrigger as NSString).length
        }
    }

    func updateSearchHighlights(query: String, activeRange: NSRange?) {
        let profileStart = MarkdownEditorPerformanceProbe.start()
        cancelPendingSearchHighlightWork()
        clearSearchHighlights()
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        currentSearchQuery = trimmedQuery
        currentSearchActiveRange = activeRange
        guard !trimmedQuery.isEmpty else {
            MarkdownEditorPerformanceProbe.end(
                "MarkdownTextKit2PlainTextView.updateSearchHighlights.empty",
                start: profileStart,
                details: MarkdownEditorPerformanceProbe.textDetails(string)
            )
            return
        }
        guard let textStorage else { return }

        let fullRange = NSRange(location: 0, length: textStorage.length)
        let visibleRange = NSIntersectionRange(expandedLineRange(for: visibleCharacterRange() ?? selectedNeighborhoodRange()), fullRange)
        applySearchHighlights(query: trimmedQuery, activeRange: activeRange, in: visibleRange)
        // Visible highlights only; the complete results list is searched off-main.
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.updateSearchHighlights",
            start: profileStart,
            details: "queryLength=\((trimmedQuery as NSString).length),visible={\(visibleRange.location),\(visibleRange.length)},matches=\(searchHighlightRanges.count),\(MarkdownEditorPerformanceProbe.textDetails(string))"
        )
        MarkdownEditorPerformanceProbe.metric(
            "TextKit2.searchVisibleFirst",
            start: profileStart,
            budgetMs: 20,
            textLength: textStorage.length,
            details: "queryLength=\((trimmedQuery as NSString).length),visible={\(visibleRange.location),\(visibleRange.length)},matches=\(searchHighlightRanges.count)"
        )
    }

    func applySearchHighlightsToVisibleRange(query: String, activeRange: NSRange?) {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return }
        guard trimmedQuery == currentSearchQuery else { return }
        guard let textStorage else { return }
        let fullRange = NSRange(location: 0, length: textStorage.length)
        let visibleRange = NSIntersectionRange(expandedLineRange(for: visibleCharacterRange() ?? selectedNeighborhoodRange()), fullRange)
        applySearchHighlights(query: trimmedQuery, activeRange: activeRange, in: visibleRange)
    }

    private func applySearchHighlights(query: String, activeRange: NSRange?, in targetRange: NSRange) {
        guard let textStorage else { return }
        let fullRange = NSRange(location: 0, length: textStorage.length)
        let safeRange = NSIntersectionRange(targetRange, fullRange)
        guard safeRange.length > 0 else { return }

        let nsText = self.textStorage?.mutableString ?? NSMutableString(string: string)
        let ranges = searchRanges(in: nsText, query: query, range: safeRange)
        textStorage.beginEditing()
        for range in ranges {
            guard !searchHighlightRanges.contains(where: { NSEqualRanges($0, range) }) else { continue }
            textStorage.addAttributes(
                [
                    .backgroundColor: NSColor.systemBlue.withAlphaComponent(0.20)
                ],
                range: range
            )
            searchHighlightRanges.append(range)
        }
        if let activeRange {
            let safeActiveRange = NSIntersectionRange(activeRange, fullRange)
            if safeActiveRange.length > 0 {
                if let searchActiveRange {
                    textStorage.removeAttribute(.backgroundColor, range: searchActiveRange)
                }
                searchActiveRange = safeActiveRange
                textStorage.addAttributes(
                    [
                        .backgroundColor: NSColor.systemBlue.withAlphaComponent(0.42)
                    ],
                    range: safeActiveRange
                )
            }
        }
        textStorage.endEditing()
    }

    private func scheduleIdleSearchHighlights(query: String, activeRange: NSRange?, skipping visibleRange: NSRange) {
        guard let textStorage else { return }
        let textLength = textStorage.length
        guard textLength > 0 else { return }
        searchHighlightGeneration += 1
        let generation = searchHighlightGeneration
        var nextLocation = 0
        let chunkLength = 24_000

        func scheduleNextChunk() {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard generation == self.searchHighlightGeneration else { return }
                guard let textStorage = self.textStorage else { return }

                let profileStart = MarkdownEditorPerformanceProbe.start()
                var processed = 0
                while nextLocation < textStorage.length, processed < 2 {
                    let chunkEnd = min(textStorage.length, nextLocation + chunkLength)
                    let chunkRange = NSRange(location: nextLocation, length: chunkEnd - nextLocation)
                    nextLocation = chunkEnd
                    if visibleRange.length > 0, NSIntersectionRange(chunkRange, visibleRange).length == chunkRange.length {
                        continue
                    }
                    self.applySearchHighlights(query: query, activeRange: activeRange, in: chunkRange)
                    processed += 1
                }

                MarkdownEditorPerformanceProbe.end(
                    "MarkdownTextKit2PlainTextView.idleSearchHighlightChunk",
                    start: profileStart,
                    details: "processed=\(processed),nextLocation=\(nextLocation),matches=\(self.searchHighlightRanges.count),utf16=\(textStorage.length)"
                )
                MarkdownEditorPerformanceProbe.metric(
                    "TextKit2.searchIdle",
                    start: profileStart,
                    budgetMs: 24,
                    textLength: textStorage.length,
                    details: "processed=\(processed),nextLocation=\(nextLocation),matches=\(self.searchHighlightRanges.count)"
                )

                if nextLocation < textStorage.length {
                    scheduleNextChunk()
                }
            }
            pendingSearchHighlightWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: workItem)
        }

        scheduleNextChunk()
    }

    private func cancelPendingSearchHighlightWork() {
        searchHighlightGeneration += 1
        pendingSearchHighlightWorkItem?.cancel()
        pendingSearchHighlightWorkItem = nil
    }

    private func searchRanges(in nsText: NSString, query: String, range: NSRange) -> [NSRange] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return [] }
        let fullRange = NSRange(location: 0, length: nsText.length)
        let safeRange = NSIntersectionRange(range, fullRange)
        guard safeRange.length > 0 else { return [] }
        var ranges: [NSRange] = []
        var searchRange = safeRange
        let rangeEnd = NSMaxRange(safeRange)
        while searchRange.location < rangeEnd {
            let found = nsText.range(of: normalizedQuery, options: [.caseInsensitive], range: searchRange)
            if found.location == NSNotFound || found.location >= rangeEnd { break }
            ranges.append(found)
            let nextLocation = found.location + max(found.length, 1)
            guard nextLocation < rangeEnd else { break }
            searchRange = NSRange(location: nextLocation, length: rangeEnd - nextLocation)
        }
        return ranges
    }

    private func clearSearchHighlights() {
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let textStorage else { return }
        cancelPendingSearchHighlightWork()
        let clearedCount = searchHighlightRanges.count
        var affectedRange: NSRange?
        func mergeAffectedRange(_ range: NSRange) {
            affectedRange = affectedRange.map { NSUnionRange($0, range) } ?? range
        }
        textStorage.beginEditing()
        for range in searchHighlightRanges {
            let safeRange = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
            guard safeRange.length > 0 else { continue }
            mergeAffectedRange(safeRange)
            textStorage.removeAttribute(.backgroundColor, range: safeRange)
        }
        if let searchActiveRange {
            let safeRange = NSIntersectionRange(searchActiveRange, NSRange(location: 0, length: textStorage.length))
            if safeRange.length > 0 {
                mergeAffectedRange(safeRange)
                textStorage.removeAttribute(.backgroundColor, range: safeRange)
            }
        }
        textStorage.endEditing()
        searchHighlightRanges = []
        searchActiveRange = nil
        if let affectedRange, let currentDocumentStyle {
            let restoreRange: NSRange
            if affectedRange.length <= 20_000 {
                restoreRange = (textStorage.string as NSString).lineRange(for: affectedRange)
            } else {
                restoreRange = expandedLineRange(for: visibleCharacterRange() ?? selectedNeighborhoodRange())
            }
            let lineRange = NSIntersectionRange(restoreRange, NSRange(location: 0, length: textStorage.length))
            applyMarkdownStyle(in: lineRange, style: currentDocumentStyle)
        }
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.clearSearchHighlights",
            start: profileStart,
            details: "cleared=\(clearedCount),\(MarkdownEditorPerformanceProbe.textDetails(string))"
        )
    }

    func prepareTypingAttributesIfNeeded(at location: Int) {
        let style = currentDocumentStyle ?? MarkdownDocumentStyle()
        let lineStyle = lineRoleStyle(at: location, style: style)
        let paragraphStyle = paragraphStyleForCurrentLine(at: location)
        let font = markdownResolvedFont(name: lineStyle.fontName, size: lineStyle.fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(lineStyle.renderedColor),
            .paragraphStyle: paragraphStyle,
            .baselineOffset: 0
        ]
        typingAttributes = attributes
    }

    private func lineRoleStyle(at location: Int, style: MarkdownDocumentStyle) -> MarkdownRoleStyle {
        let rawLine = caretLineText(at: location)
        if let headingLevel = parseHeadingLevelForStyling(in: rawLine) {
            return style.headingStyle(level: headingLevel)
        }
        if parseCommentLine(rawLine) != nil {
            return style.comment
        }
        return style.body
    }

    private func paragraphStyleForCurrentLine(at location: Int) -> NSParagraphStyle {
        let rawLine = caretLineText(at: location)
        let style = currentDocumentStyle ?? MarkdownDocumentStyle()
        let lineStyle = lineRoleStyle(at: location, style: style)
        return textKit2ParagraphStyle(
            rawLine: rawLine,
            roleStyle: lineStyle,
            progressivelyIndentHeadings: style.progressivelyIndentHeadings,
            progressiveIndentStep: style.progressiveIndentStep
        )
    }

    private func caretLineRange(at location: Int, in nsText: NSString) -> NSRange {
        let safeLocation = max(0, min(location, nsText.length))
        if isAtTrailingEmptyLine(caretLocation: safeLocation, text: nsText) {
            return NSRange(location: safeLocation, length: 0)
        }
        return nsText.lineRange(for: NSRange(location: safeLocation, length: 0))
    }

    private func caretLineText(at location: Int) -> String {
        guard let nsText = textStorage?.mutableString else { return "" }
        let lineRange = caretLineRange(at: location, in: nsText)
        guard lineRange.length > 0 else { return "" }
        var rawLine = nsText.substring(with: lineRange)
        if rawLine.hasSuffix("\n") { rawLine.removeLast() }
        return rawLine
    }

    private func isAtTrailingEmptyLine(caretLocation: Int, text: NSString) -> Bool {
        guard caretLocation == text.length, text.length > 0 else { return false }
        return text.character(at: text.length - 1) == 10
    }

    var hasActiveMarkedText: Bool {
        let range = markedRange()
        return range.location != NSNotFound && range.length > 0
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        defer {
            onDiagnostic38Duration?("setMarkedText", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
            onDiagnostic38Count?("setMarkedText次数", 1)
        }
        let location = replacementRange.location == NSNotFound ? self.selectedRange().location : replacementRange.location
        prepareTypingAttributesIfNeeded(at: location)
        let markedText = markedTextByApplyingCurrentLineMetrics(to: string)
        super.setMarkedText(markedText, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    private func markedTextByApplyingCurrentLineMetrics(to string: Any) -> Any {
        let attributes = typingAttributes
        if let attributedString = string as? NSAttributedString {
            let mutable = NSMutableAttributedString(attributedString: attributedString)
            mutable.addAttributes(attributes, range: NSRange(location: 0, length: mutable.length))
            return mutable
        }
        if let plainString = string as? String {
            return NSAttributedString(string: plainString, attributes: attributes)
        }
        return string
    }

    override func insertTab(_ sender: Any?) {
        if applyHierarchyTabAction(isShift: false) {
            return
        }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if applyHierarchyTabAction(isShift: true) {
            return
        }
        super.insertBacktab(sender)
    }

    override func insertNewline(_ sender: Any?) {
        let shiftPressed = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        if shiftPressed {
            super.insertNewline(sender)
            keepInsertionPointComfortablyVisible()
            return
        }

        if applyAutoContinueRule() {
            keepInsertionPointComfortablyVisible()
            return
        }

        super.insertNewline(sender)
        keepInsertionPointComfortablyVisible()
    }

    override func deleteBackward(_ sender: Any?) {
        let renumberAnchor = numberedRenumberAnchorForDeletion(direction: .backward)
        super.deleteBackward(sender)
        if let renumberAnchor,
           renumberNumberedRunAround(location: renumberAnchor) {
            didChangeText()
        }
    }

    override func deleteForward(_ sender: Any?) {
        let renumberAnchor = numberedRenumberAnchorForDeletion(direction: .forward)
        super.deleteForward(sender)
        if let renumberAnchor,
           renumberNumberedRunAround(location: renumberAnchor) {
            didChangeText()
        }
    }

    private func numberedRenumberAnchorForDeletion(direction: EditorDeletionDirection) -> Int? {
        guard let textStorage else { return nil }
        let nsText = textStorage.mutableString
        guard nsText.length > 0 else { return nil }
        guard let deletionRange = EditorDeletionClassifier.deletionRangeForCommand(
            source: nsText,
            selectedRange: selectedRange(),
            direction: direction
        ) else { return nil }
        guard deletionRange.length > 0 else { return nil }

        let impact = EditorDeletionClassifier.classifyDeletion(source: nsText, affectedRange: deletionRange) { line in
            parseNumberedLine(in: line)?.markerLength ?? 0
        }
        if impact == .character {
            return nil
        }
        return deletionRange.location
    }

    private func applyHierarchyTabAction(isShift: Bool) -> Bool {
        let profileStart = MarkdownEditorPerformanceProbe.start()
        guard let textStorage else { return false }
        let selection = selectedRange()
        let handled: Bool
        if selection.length > 0 {
            handled = applyHierarchyTabActionForSelectedLines(
                textStorage: textStorage,
                selection: selection,
                isShift: isShift
            )
        } else {
            handled = applyHierarchyTabActionForCurrentLine(
                textStorage: textStorage,
                selection: selection,
                isShift: isShift
            )
        }
        MarkdownEditorPerformanceProbe.end(
            "MarkdownTextKit2PlainTextView.applyHierarchyTabAction",
            start: profileStart,
            details: "isShift=\(isShift),handled=\(handled),\(MarkdownEditorPerformanceProbe.textDetails(string))"
        )
        return handled
    }

    private func applyHierarchyTabActionForCurrentLine(
        textStorage: NSTextStorage,
        selection: NSRange,
        isShift: Bool
    ) -> Bool {
        let nsText = self.textStorage?.mutableString ?? NSMutableString(string: string)
        let caret = max(0, min(selection.location, nsText.length))
        let lineRange = caretLineRange(at: caret, in: nsText)
        var line = lineRange.length > 0 ? nsText.substring(with: lineRange) : ""
        if line.hasSuffix("\n") { line.removeLast() }
        let caretOffsetInLine = max(0, caret - lineRange.location)

        if let heading = parseHeadingForHierarchy(in: line) {
            let content = heading.content
            let oldPrefixLength = heading.prefixLength

            if isShift {
                if heading.level == 1 { return true }
                let newPrefix = String(repeating: "#", count: heading.level - 1) + " "
                replaceCurrentLineForHierarchy(
                    textStorage: textStorage,
                    lineRange: lineRange,
                    oldPrefixLength: oldPrefixLength,
                    newPrefix: newPrefix,
                    content: content,
                    caretOffsetInLine: caretOffsetInLine
                )
                return true
            }

            if heading.level == 6 {
                replaceCurrentLineForHierarchy(
                    textStorage: textStorage,
                    lineRange: lineRange,
                    oldPrefixLength: oldPrefixLength,
                    newPrefix: "- ",
                    content: content,
                    caretOffsetInLine: caretOffsetInLine
                )
                return true
            }

            let newPrefix = String(repeating: "#", count: heading.level + 1) + " "
            replaceCurrentLineForHierarchy(
                textStorage: textStorage,
                lineRange: lineRange,
                oldPrefixLength: oldPrefixLength,
                newPrefix: newPrefix,
                content: content,
                caretOffsetInLine: caretOffsetInLine
            )
            return true
        }

        if let quote = parseQuoteForHierarchy(in: line) {
            let newPrefix = isShift ? "        - " : "> "
            replaceCurrentLineForHierarchy(
                textStorage: textStorage,
                lineRange: lineRange,
                oldPrefixLength: quote.prefixLength,
                newPrefix: newPrefix,
                content: quote.content,
                caretOffsetInLine: caretOffsetInLine
            )
            return true
        }

        if let bullet = parseBulletForHierarchy(in: line) {
            let oldPrefixLength = bullet.prefixLength
            let content = bullet.content

            if isShift {
                if bullet.indentSpaces == 0 {
                    replaceCurrentLineForHierarchy(
                        textStorage: textStorage,
                        lineRange: lineRange,
                        oldPrefixLength: oldPrefixLength,
                        newPrefix: "###### ",
                        content: content,
                        caretOffsetInLine: caretOffsetInLine
                    )
                    return true
                }

                let newIndent = max(0, min(6, bullet.indentSpaces - 2))
                let newPrefix = String(repeating: " ", count: newIndent) + "- "
                replaceCurrentLineForHierarchy(
                    textStorage: textStorage,
                    lineRange: lineRange,
                    oldPrefixLength: oldPrefixLength,
                    newPrefix: newPrefix,
                    content: content,
                    caretOffsetInLine: caretOffsetInLine
                )
                return true
            }

            let newPrefix = bullet.indentSpaces >= 8
                ? "> "
                : String(repeating: " ", count: bullet.indentSpaces + 2) + "- "
            replaceCurrentLineForHierarchy(
                textStorage: textStorage,
                lineRange: lineRange,
                oldPrefixLength: oldPrefixLength,
                newPrefix: newPrefix,
                content: content,
                caretOffsetInLine: caretOffsetInLine
            )
            return true
        }

        if let numbered = parseNumberedLine(in: line) {
            if isShift {
                if numbered.indentSpaces == 0 {
                    replaceCurrentLineForHierarchy(
                        textStorage: textStorage,
                        lineRange: lineRange,
                        oldPrefixLength: numbered.markerLength,
                        newPrefix: "###### ",
                        content: numbered.content,
                        caretOffsetInLine: caretOffsetInLine
                    )
                    return true
                }
                let newIndent = String(repeating: " ", count: max(0, min(6, numbered.indentSpaces - 2)))
                replaceCurrentNumberedLineForHierarchy(
                    textStorage: textStorage,
                    lineRange: lineRange,
                    oldLine: line,
                    oldNumbered: numbered,
                    newIndent: newIndent,
                    caretOffsetInLine: caretOffsetInLine
                )
                return true
            }

            if numbered.indentSpaces >= 8 {
                replaceCurrentLineForHierarchy(
                    textStorage: textStorage,
                    lineRange: lineRange,
                    oldPrefixLength: numbered.markerLength,
                    newPrefix: "> ",
                    content: numbered.content,
                    caretOffsetInLine: caretOffsetInLine
                )
                return true
            }

            replaceCurrentNumberedLineForHierarchy(
                textStorage: textStorage,
                lineRange: lineRange,
                oldLine: line,
                oldNumbered: numbered,
                newIndent: numbered.indent + "  ",
                caretOffsetInLine: caretOffsetInLine
            )
            return true
        }

        let leadingSpaces = line.prefix { $0 == " " }.count
        let content = String(line.dropFirst(leadingSpaces))
        let newPrefix = isShift ? "###### " : String(repeating: " ", count: min(8, leadingSpaces)) + "- "
        replaceCurrentLineForHierarchy(
            textStorage: textStorage,
            lineRange: lineRange,
            oldPrefixLength: leadingSpaces,
            newPrefix: newPrefix,
            content: content,
            caretOffsetInLine: caretOffsetInLine
        )
        return true
    }

    private func applyHierarchyTabActionForSelectedLines(
        textStorage: NSTextStorage,
        selection: NSRange,
        isShift: Bool
    ) -> Bool {
        let nsText = self.textStorage?.mutableString ?? NSMutableString(string: string)
        guard nsText.length > 0 else { return false }

        let safeLocation = max(0, min(selection.location, nsText.length))
        let safeUpperBound = max(safeLocation, min(selection.location + selection.length, nsText.length))
        let endAnchor = max(safeLocation, min(nsText.length, safeUpperBound - 1))

        let startLineRange = nsText.lineRange(for: NSRange(location: safeLocation, length: 0))
        let endLineRange = nsText.lineRange(for: NSRange(location: endAnchor, length: 0))
        let replaceRange = NSRange(
            location: startLineRange.location,
            length: (endLineRange.location + endLineRange.length) - startLineRange.location
        )

        var cursor = replaceRange.location
        var rebuilt = ""
        var handledAny = false
        var changedAny = false

        while cursor < replaceRange.location + replaceRange.length {
            let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let lineWithTerminator = nsText.substring(with: lineRange)
            let hasTrailingNewline = lineWithTerminator.hasSuffix("\n")
            let line = hasTrailingNewline ? String(lineWithTerminator.dropLast()) : lineWithTerminator

            let action = hierarchyAction(for: line, isShift: isShift)
            handledAny = handledAny || action.handled
            changedAny = changedAny || (action.newLine != line)
            rebuilt += action.newLine
            if hasTrailingNewline {
                rebuilt += "\n"
            }

            cursor = lineRange.location + lineRange.length
        }

        guard handledAny else { return false }
        guard changedAny else { return true }

        textStorage.beginEditing()
        textStorage.replaceCharacters(in: replaceRange, with: rebuilt)
        textStorage.endEditing()

        _ = renumberAllNumberedRunsPreservingSelection()
        let updatedLength = (rebuilt as NSString).length
        setSelectedRange(NSRange(location: replaceRange.location, length: updatedLength))
        didChangeText()
        keepInsertionPointComfortablyVisible()
        return true
    }

    private func hierarchyAction(for line: String, isShift: Bool) -> (handled: Bool, newLine: String) {
        if let heading = parseHeadingForHierarchy(in: line) {
            let content = heading.content
            if isShift {
                if heading.level == 1 {
                    return (true, line)
                }
                let newPrefix = String(repeating: "#", count: heading.level - 1) + " "
                return (true, newPrefix + content)
            }

            if heading.level == 6 {
                return (true, "- " + content)
            }

            let newPrefix = String(repeating: "#", count: heading.level + 1) + " "
            return (true, newPrefix + content)
        }

        if let quote = parseQuoteForHierarchy(in: line) {
            return (true, (isShift ? "        - " : "> ") + quote.content)
        }

        if let bullet = parseBulletForHierarchy(in: line) {
            let content = bullet.content
            if isShift {
                if bullet.indentSpaces == 0 {
                    return (true, "###### " + content)
                }
                let newIndent = max(0, min(6, bullet.indentSpaces - 2))
                let newPrefix = String(repeating: " ", count: newIndent) + "- "
                return (true, newPrefix + content)
            }

            if bullet.indentSpaces >= 8 {
                return (true, "> " + content)
            }
            let newPrefix = String(repeating: " ", count: bullet.indentSpaces + 2) + "- "
            return (true, newPrefix + content)
        }

        if let numbered = parseNumberedLine(in: line) {
            if isShift {
                if numbered.indentSpaces == 0 {
                    return (true, "###### " + numbered.content)
                }
                let newIndent = String(repeating: " ", count: max(0, min(6, numbered.indentSpaces - 2)))
                return (true, newIndent + numbered.numberPrefix + "\(numbered.number). " + numbered.content)
            }

            if numbered.indentSpaces >= 8 {
                return (true, "> " + numbered.content)
            }
            return (true, "  " + line)
        }

        let leadingSpaces = line.prefix { $0 == " " }.count
        let content = String(line.dropFirst(leadingSpaces))
        let newPrefix = isShift ? "###### " : String(repeating: " ", count: min(8, leadingSpaces)) + "- "
        return (true, newPrefix + content)
    }

    private func replaceCurrentLineForHierarchy(
        textStorage: NSTextStorage,
        lineRange: NSRange,
        oldPrefixLength: Int,
        newPrefix: String,
        content: String,
        caretOffsetInLine: Int
    ) {
        let originalLineText = (string as NSString).substring(with: lineRange)
        let hasTrailingNewline = originalLineText.hasSuffix("\n")
        let replaceRange: NSRange = hasTrailingNewline
            ? NSRange(location: lineRange.location, length: max(0, lineRange.length - 1))
            : lineRange

        let newLine = newPrefix + content
        let oldContentOffset = max(0, caretOffsetInLine - oldPrefixLength)
        let newCaretOffset = min((newLine as NSString).length, (newPrefix as NSString).length + oldContentOffset)

        textStorage.beginEditing()
        textStorage.replaceCharacters(in: replaceRange, with: newLine)
        textStorage.endEditing()

        setSelectedRange(NSRange(location: replaceRange.location + newCaretOffset, length: 0))
        _ = renumberAllNumberedRunsPreservingSelection()
        didChangeText()
        keepInsertionPointComfortablyVisible()
    }

    private func replaceCurrentNumberedLineForHierarchy(
        textStorage: NSTextStorage,
        lineRange: NSRange,
        oldLine: String,
        oldNumbered: MarkdownNumberedLine,
        newIndent: String,
        caretOffsetInLine: Int
    ) {
        let originalLineText = (string as NSString).substring(with: lineRange)
        let hasTrailingNewline = originalLineText.hasSuffix("\n")
        let replaceRange: NSRange = hasTrailingNewline
            ? NSRange(location: lineRange.location, length: max(0, lineRange.length - 1))
            : lineRange

        let oldBody = String(oldLine.dropFirst(oldNumbered.indentSpaces))
        let newLine = newIndent + oldBody
        let oldContentOffset = max(0, caretOffsetInLine - oldNumbered.indentSpaces)
        let newCaretOffset = min((newLine as NSString).length, (newIndent as NSString).length + oldContentOffset)
        let oldKey = oldNumbered.sequenceKey
        let newKey = newIndent + oldNumbered.numberPrefix

        textStorage.beginEditing()
        textStorage.replaceCharacters(in: replaceRange, with: newLine)
        textStorage.endEditing()

        setSelectedRange(NSRange(location: replaceRange.location + newCaretOffset, length: 0))
        _ = renumberNumberedHierarchyMove(
            movedLineLocation: replaceRange.location,
            oldKey: oldKey,
            oldNumber: oldNumbered.number,
            newKey: newKey
        )
        didChangeText()
        keepInsertionPointComfortablyVisible()
    }

    private func parseHeadingForHierarchy(in line: String) -> (level: Int, prefixLength: Int, content: String)? {
        guard let level = parseHeadingLevelForStyling(in: line) else { return nil }
        let prefixLength = level + 1
        guard line.count >= prefixLength else {
            return (level, prefixLength, "")
        }
        let start = line.index(line.startIndex, offsetBy: prefixLength)
        return (level, prefixLength, String(line[start...]))
    }

    private func parseQuoteForHierarchy(in line: String) -> (prefixLength: Int, content: String)? {
        let indentCount = line.prefix { $0 == " " }.count
        let remaining = String(line.dropFirst(indentCount))
        guard remaining.hasPrefix(">") else { return nil }
        let afterMarker = remaining.dropFirst()
        let hasSpace = afterMarker.first == " " || afterMarker.first == "\t"
        let prefixLength = indentCount + 1 + (hasSpace ? 1 : 0)
        let content = hasSpace ? String(afterMarker.dropFirst()) : String(afterMarker)
        return (prefixLength, content)
    }

    private func parseBulletForHierarchy(in line: String) -> (indentSpaces: Int, prefixLength: Int, content: String)? {
        let indentCount = line.prefix { $0 == " " }.count
        let remaining = String(line.dropFirst(indentCount))
        guard remaining.hasPrefix("- ") else { return nil }
        let content = String(remaining.dropFirst(2))
        return (indentCount, indentCount + 2, content)
    }

    private func applyAutoContinueRule() -> Bool {
        guard let storage = textStorage else { return false }
        let selection = selectedRange()
        guard selection.length == 0 else { return false }
        let source = storage.mutableString
        let caret = min(selection.location, source.length)
        let lineRange = caretLineRange(at: caret, in: source)
        let raw = source.substring(with: lineRange)
        let line = raw.trimmingCharacters(in: .newlines) as NSString
        let localCaret = caret - lineRange.location
        guard !isSemanticLiteral(at: lineRange.location) else { return false }

        if localCaret == line.length,
           let edit = MiaoYanListContinuation.lineEdit(
               in: line, line: NSRange(location: 0, length: line.length),
               caret: localCaret, lineBreak: raw.hasSuffix("\r\n") ? "\r\n" : "\n"
           ) {
            let range = NSRange(location: lineRange.location + edit.range.location, length: edit.range.length)
            insertText(edit.replacement, replacementRange: range)
            setSelectedRange(NSRange(location: lineRange.location + edit.caret, length: 0))
            if parseNumberedLine(in: line as String) != nil, renumberNumberedRunAround(location: range.location) {
                didChangeText()
            }
            return true
        }

        guard let marker = parseMarker(in: line as String) else { return false }
        let continues = marker.hasContent || localCaret > marker.markerLength
        let range = continues
            ? selection
            : NSRange(location: lineRange.location, length: marker.markerLength)
        insertText(continues ? "\n" + marker.nextMarker : "", replacementRange: range)
        if parseNumberedLine(in: line as String) != nil, renumberNumberedRunAround(location: range.location) {
            didChangeText()
        }
        return true
    }

    private func parseMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        if let numbered = parseNumberedMarker(in: line) {
            return numbered
        }
        if let bullet = parseFixedMarker(in: line, markerBody: "- ") {
            return bullet
        }
        if let quote = parseFixedMarker(in: line, markerBody: "> ") {
            return quote
        }
        if let comment = parseCommentMarker(in: line) {
            return comment
        }
        return nil
    }

    private func parseNumberedMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        guard let numbered = parseNumberedLine(in: line) else { return nil }
        let next = "\(numbered.indent)\(numbered.numberPrefix)\(numbered.number + 1). "
        return (next, numbered.markerLength, !numbered.content.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func parseFixedMarker(in line: String, markerBody: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        let indentCount = line.prefix { $0 == " " }.count
        let indent = String(repeating: " ", count: indentCount)
        let remaining = String(line.dropFirst(indentCount))

        guard remaining.hasPrefix(markerBody) else { return nil }

        let markerLength = indentCount + markerBody.count
        let content = String(remaining.dropFirst(markerBody.count)).trimmingCharacters(in: .whitespaces)
        return (indent + markerBody, markerLength, !content.isEmpty)
    }

    private func parseCommentMarker(in line: String) -> (nextMarker: String, markerLength: Int, hasContent: Bool)? {
        let indentCount = line.prefix { $0 == " " }.count
        let indent = String(repeating: " ", count: indentCount)
        let remaining = String(line.dropFirst(indentCount))

        guard remaining.hasPrefix("注释") else { return nil }

        var marker = "注释"
        var offset = 2
        let chars = Array(remaining)

        if offset < chars.count, [":", "：", ".", "。"].contains(chars[offset]) {
            marker.append(chars[offset])
            offset += 1
        }

        if offset < chars.count, chars[offset] == " " {
            marker.append(" ")
            offset += 1
        } else {
            marker.append(" ")
        }

        let content = String(chars.dropFirst(offset)).trimmingCharacters(in: .whitespaces)
        let markerLength = indentCount + marker.count
        return (indent + marker, markerLength, !content.isEmpty)
    }

    private struct MarkdownNumberedLine {
        var indent: String
        var indentSpaces: Int
        var numberPrefix: String
        var number: Int
        var markerLength: Int
        var numberRangeInLine: NSRange
        var content: String

        var sequenceKey: String {
            indent + numberPrefix
        }
    }

    private func parseNumberedLine(in line: String) -> MarkdownNumberedLine? {
        guard !line.hasPrefix("#") else { return nil }
        let nsLine = line as NSString
        let pattern = #"^( *)(.*?)(\d+)\. (.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
              match.numberOfRanges == 5 else {
            return nil
        }

        let indentRange = match.range(at: 1)
        let prefixRange = match.range(at: 2)
        let numberRange = match.range(at: 3)
        let contentRange = match.range(at: 4)
        guard numberRange.location != NSNotFound,
              let number = Int(nsLine.substring(with: numberRange)) else {
            return nil
        }

        return MarkdownNumberedLine(
            indent: nsLine.substring(with: indentRange),
            indentSpaces: indentRange.length,
            numberPrefix: nsLine.substring(with: prefixRange),
            number: number,
            markerLength: numberRange.location + numberRange.length + 2,
            numberRangeInLine: numberRange,
            content: nsLine.substring(with: contentRange)
        )
    }

    private func renumberAllNumberedRunsPreservingSelection() -> Bool {
        guard let textStorage else { return false }
        let oldSelection = selectedRange()
        let oldVisibleOrigin = enclosingScrollView?.contentView.bounds.origin
        let nsText = textStorage.string as NSString
        guard nsText.length > 0 else { return false }

        var lineRecords: [(range: NSRange, text: String, terminator: String, numbered: MarkdownNumberedLine?)] = []
        var cursor = 0
        while cursor < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let lineWithTerminator = nsText.substring(with: lineRange)
            let hasNewline = lineWithTerminator.hasSuffix("\n")
            let line = hasNewline ? String(lineWithTerminator.dropLast()) : lineWithTerminator
            lineRecords.append((
                range: lineRange,
                text: line,
                terminator: hasNewline ? "\n" : "",
                numbered: parseNumberedLine(in: line)
            ))
            cursor = NSMaxRange(lineRange)
        }

        var replacements: [(range: NSRange, value: String)] = []
        var changedUnion: NSRange?
        var index = 0
        while index < lineRecords.count {
            guard let firstNumbered = lineRecords[index].numbered else {
                index += 1
                continue
            }

            var expectedNumber = firstNumbered.number
            let key = firstNumbered.sequenceKey
            while index < lineRecords.count,
                  let numbered = lineRecords[index].numbered,
                  numbered.sequenceKey == key {
                let expectedString = "\(expectedNumber)"
                let currentString = "\(numbered.number)"
                if expectedString != currentString {
                    let absoluteRange = NSRange(
                        location: lineRecords[index].range.location + numbered.numberRangeInLine.location,
                        length: numbered.numberRangeInLine.length
                    )
                    replacements.append((absoluteRange, expectedString))
                    changedUnion = changedUnion.map { NSUnionRange($0, absoluteRange) } ?? absoluteRange
                }
                expectedNumber += 1
                index += 1
            }
        }

        guard !replacements.isEmpty else { return false }
        let adjustedSelection = adjustedSelection(oldSelection, after: replacements)
        applyNumberReplacements(replacements, adjustedSelection: adjustedSelection, changedUnion: changedUnion, oldVisibleOrigin: oldVisibleOrigin)
        return true
    }

    private func renumberNumberedRunAround(location: Int) -> Bool {
        guard let textStorage else { return false }
        let oldSelection = selectedRange()
        let oldVisibleOrigin = enclosingScrollView?.contentView.bounds.origin
        let nsText = textStorage.string as NSString
        guard nsText.length > 0 else { return false }

        let anchor = max(0, min(location, nsText.length - 1))
        let baseLineRange = nsText.lineRange(for: NSRange(location: anchor, length: 0))
        guard let seed = nearestNumberedLine(around: baseLineRange, in: nsText) else { return false }
        let key = seed.numbered.sequenceKey
        let firstRange = firstNumberedLineRange(inRunContaining: seed.range, key: key, in: nsText)
        var expectedNumber = numberedLine(in: firstRange, source: nsText)?.number ?? seed.numbered.number

        var replacements: [(range: NSRange, value: String)] = []
        var changedUnion: NSRange?
        var currentRange: NSRange? = firstRange
        while let lineRange = currentRange,
              let numbered = numberedLine(in: lineRange, source: nsText),
              numbered.sequenceKey == key {
            let expectedString = "\(expectedNumber)"
            let currentString = "\(numbered.number)"
            if expectedString != currentString {
                let absoluteRange = NSRange(
                    location: lineRange.location + numbered.numberRangeInLine.location,
                    length: numbered.numberRangeInLine.length
                )
                replacements.append((absoluteRange, expectedString))
                changedUnion = changedUnion.map { NSUnionRange($0, absoluteRange) } ?? absoluteRange
            }
            expectedNumber += 1
            currentRange = nextLineRange(after: NSMaxRange(lineRange), in: nsText)
        }

        guard !replacements.isEmpty else { return false }
        let adjustedSelection = adjustedSelection(oldSelection, after: replacements)
        applyNumberReplacements(
            replacements,
            adjustedSelection: adjustedSelection,
            changedUnion: changedUnion,
            oldVisibleOrigin: oldVisibleOrigin
        )
        return true
    }

    private func nearestNumberedLine(
        around lineRange: NSRange,
        in nsText: NSString
    ) -> (range: NSRange, numbered: MarkdownNumberedLine)? {
        if let numbered = numberedLine(in: lineRange, source: nsText) {
            return (lineRange, numbered)
        }
        if let previous = previousLineRange(before: lineRange.location, in: nsText),
           let numbered = numberedLine(in: previous, source: nsText) {
            return (previous, numbered)
        }
        if let next = nextLineRange(after: NSMaxRange(lineRange), in: nsText),
           let numbered = numberedLine(in: next, source: nsText) {
            return (next, numbered)
        }
        return nil
    }

    private func firstNumberedLineRange(
        inRunContaining seedRange: NSRange,
        key: String,
        in nsText: NSString
    ) -> NSRange {
        var firstRange = seedRange
        var previous = previousLineRange(before: firstRange.location, in: nsText)
        while let previousRange = previous,
              let numbered = numberedLine(in: previousRange, source: nsText),
              numbered.sequenceKey == key {
            firstRange = previousRange
            previous = previousLineRange(before: firstRange.location, in: nsText)
        }
        return firstRange
    }

    private func numberedLine(in lineRange: NSRange, source nsText: NSString) -> MarkdownNumberedLine? {
        let safeRange = NSIntersectionRange(lineRange, NSRange(location: 0, length: nsText.length))
        guard safeRange.length > 0 else { return nil }
        var line = nsText.substring(with: safeRange)
        if line.hasSuffix("\n") { line.removeLast() }
        return parseNumberedLine(in: line)
    }

    private func renumberNumberedHierarchyMove(
        movedLineLocation: Int,
        oldKey: String,
        oldNumber: Int,
        newKey: String
    ) -> Bool {
        guard let textStorage else { return false }
        let oldSelection = selectedRange()
        let oldVisibleOrigin = enclosingScrollView?.contentView.bounds.origin
        let lineRecords = numberedLineRecords(in: textStorage.string as NSString)
        guard let movedIndex = lineRecords.firstIndex(where: { $0.range.location == movedLineLocation }),
              lineRecords[movedIndex].numbered != nil else {
            return renumberAllNumberedRunsPreservingSelection()
        }

        var replacements: [(range: NSRange, value: String)] = []
        var changedUnion: NSRange?

        func addReplacement(recordIndex: Int, value: Int) {
            guard let numbered = lineRecords[recordIndex].numbered else { return }
            let valueString = "\(value)"
            guard valueString != "\(numbered.number)" else { return }
            let absoluteRange = NSRange(
                location: lineRecords[recordIndex].range.location + numbered.numberRangeInLine.location,
                length: numbered.numberRangeInLine.length
            )
            replacements.append((absoluteRange, valueString))
            changedUnion = changedUnion.map { NSUnionRange($0, absoluteRange) } ?? absoluteRange
        }

        var oldExpectedNumber = oldNumber + 1
        var scanIndex = movedIndex + 1
        while scanIndex < lineRecords.count,
              let numbered = lineRecords[scanIndex].numbered,
              numbered.sequenceKey == oldKey,
              numbered.number == oldExpectedNumber {
            addReplacement(recordIndex: scanIndex, value: oldExpectedNumber - 1)
            oldExpectedNumber += 1
            scanIndex += 1
        }

        let insertedNumber: Int
        var previousSameLevelNumber: Int?
        if movedIndex > 0 {
            var probeIndex = movedIndex - 1
            while probeIndex >= 0 {
                if let previousNumbered = lineRecords[probeIndex].numbered,
                   previousNumbered.sequenceKey == newKey {
                    previousSameLevelNumber = previousNumbered.number
                    break
                }
                if probeIndex == 0 { break }
                probeIndex -= 1
            }
        }
        insertedNumber = (previousSameLevelNumber ?? 0) + 1
        addReplacement(recordIndex: movedIndex, value: insertedNumber)

        var newExpectedNumber = insertedNumber + 1
        scanIndex = movedIndex + 1
        while scanIndex < lineRecords.count,
              let numbered = lineRecords[scanIndex].numbered,
              numbered.sequenceKey == newKey {
            addReplacement(recordIndex: scanIndex, value: newExpectedNumber)
            newExpectedNumber += 1
            scanIndex += 1
        }

        guard !replacements.isEmpty else { return false }
        let adjustedSelection = adjustedSelection(oldSelection, after: replacements)
        applyNumberReplacements(replacements, adjustedSelection: adjustedSelection, changedUnion: changedUnion, oldVisibleOrigin: oldVisibleOrigin)
        return true
    }

    private func numberedLineRecords(
        in nsText: NSString
    ) -> [(range: NSRange, text: String, terminator: String, numbered: MarkdownNumberedLine?)] {
        var lineRecords: [(range: NSRange, text: String, terminator: String, numbered: MarkdownNumberedLine?)] = []
        var cursor = 0
        while cursor < nsText.length {
            let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
            let lineWithTerminator = nsText.substring(with: lineRange)
            let hasNewline = lineWithTerminator.hasSuffix("\n")
            let line = hasNewline ? String(lineWithTerminator.dropLast()) : lineWithTerminator
            lineRecords.append((
                range: lineRange,
                text: line,
                terminator: hasNewline ? "\n" : "",
                numbered: parseNumberedLine(in: line)
            ))
            cursor = NSMaxRange(lineRange)
        }
        return lineRecords
    }

    private func applyNumberReplacements(
        _ replacements: [(range: NSRange, value: String)],
        adjustedSelection: NSRange,
        changedUnion: NSRange?,
        oldVisibleOrigin: NSPoint?
    ) {
        guard let textStorage else { return }
        textStorage.beginEditing()
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            textStorage.replaceCharacters(in: replacement.range, with: replacement.value)
        }
        textStorage.endEditing()
        setSelectedRange(adjustedSelection)
        if let oldVisibleOrigin {
            enclosingScrollView?.contentView.setBoundsOrigin(oldVisibleOrigin)
        }
        if let changedUnion, let currentDocumentStyle {
            applyMarkdownStyle(in: expandedLineRange(for: changedUnion), style: currentDocumentStyle, layers: [.block, .inline])
            if let oldVisibleOrigin {
                enclosingScrollView?.contentView.setBoundsOrigin(oldVisibleOrigin)
            }
        }
    }

    private func adjustedSelection(
        _ selection: NSRange,
        after replacements: [(range: NSRange, value: String)]
    ) -> NSRange {
        func adjustedLocation(_ location: Int) -> Int {
            var adjusted = location
            for replacement in replacements {
                guard replacement.range.location < location else { continue }
                let delta = (replacement.value as NSString).length - replacement.range.length
                adjusted += delta
            }
            return max(0, adjusted)
        }

        let adjustedStart = adjustedLocation(selection.location)
        let adjustedEnd = adjustedLocation(NSMaxRange(selection))
        let textLength = textStorage?.length ?? 0
        let safeStart = max(0, min(adjustedStart, textLength))
        let safeEnd = max(safeStart, min(adjustedEnd, textLength))
        return NSRange(location: safeStart, length: safeEnd - safeStart)
    }

    func keepInsertionPointComfortablyVisible() {
        let diagnosticStart = MarkdownTextKit2Diagnostic38.now()
        scrollInsertionPointToComfortZone()
        onDiagnostic38Duration?("光标可见检查", MarkdownTextKit2Diagnostic38.milliseconds(since: diagnosticStart))
        onDiagnostic38Count?("光标可见检查次数", 1)
    }

    private func scrollInsertionPointToComfortZone() {
        guard let scrollView = enclosingScrollView else {
            scrollRangeToVisible(selectedRange())
            return
        }

        let textLength = (self.textStorage?.length ?? 0)
        let selection = selectedRange()
        let insertionLocation = max(0, min(selection.location, textLength))
        let insertionRange = NSRange(location: insertionLocation, length: 0)

        guard selection.length == 0,
              let window,
              !scrollView.contentView.bounds.isEmpty else {
            return
        }

        let caretScreenRect = firstRect(forCharacterRange: insertionRange, actualRange: nil)
        guard !caretScreenRect.isEmpty else {
            scrollRangeToVisible(insertionRange)
            return
        }

        let caretWindowRect = window.convertFromScreen(caretScreenRect)
        let caretRect = convert(caretWindowRect, from: nil)
        let clipView = scrollView.contentView
        let visibleRect = convert(clipView.bounds, from: clipView)
        guard !visibleRect.isEmpty else { return }
        let margin = min(caretRect.height * 2.5, visibleRect.height * 0.2)
        let bottomGap = isFlipped ? visibleRect.maxY - caretRect.maxY : caretRect.minY - visibleRect.minY
        if visibleRect.contains(caretRect), bottomGap >= margin { return }
        var targetOrigin = clipView.bounds.origin

        if isFlipped {
            if caretRect.minY < visibleRect.minY {
                targetOrigin.y -= visibleRect.minY - caretRect.minY
            } else if bottomGap < margin {
                targetOrigin.y += margin - bottomGap
            }
        } else {
            if caretRect.maxY > visibleRect.maxY {
                targetOrigin.y += caretRect.maxY - visibleRect.maxY
            } else if bottomGap < margin {
                targetOrigin.y -= margin - bottomGap
            }
        }

        let proposed = NSRect(origin: targetOrigin, size: clipView.bounds.size)
        targetOrigin = clipView.constrainBoundsRect(proposed).origin
        guard abs(targetOrigin.y - clipView.bounds.origin.y) > 0.5 else { return }
        clipView.setBoundsOrigin(targetOrigin)
        scrollView.reflectScrolledClipView(clipView)
    }
}

private final class MarkdownTextKit2InlineAttachment: NSTextAttachment {
    static let renderScale: CGFloat = 2

    init(image: NSImage?, width: CGFloat, height: CGFloat) {
        super.init(data: nil, ofType: nil)
        self.image = image
        self.bounds = NSRect(x: 0, y: 0, width: max(0, width), height: max(0, height))
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
}

private extension String {
    func trimmingSuffixNewline() -> String {
        hasSuffix("\n") ? String(dropLast()) : self
    }
}

// MARK: - 原生文本编辑器 - v12 - 使用统一高亮引擎并支持搜索命中高亮与定位提示
// TextKit1实现封存于Archives/MarkdownTextKit1，禁止加入编译或回退。

#endif

// MARK: - NSAttributedString扩展 - v1 - 封装Markdown到富文本的系统转换
extension NSAttributedString {
    convenience init(markdown: String) {
        if let attributed = try? AttributedString(markdown: markdown) {
            self.init(attributed)
        } else {
            self.init(string: markdown)
        }
    }
}

#Preview {
    MarkdownEditorView(fileURL: URL(fileURLWithPath: "/tmp/demo.md"))
}
