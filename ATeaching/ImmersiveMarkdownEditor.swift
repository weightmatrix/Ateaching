import SwiftUI
import WebKit
import UniformTypeIdentifiers
import ImageIO
#if os(macOS)
import AppKit
import ObjectiveC
#else
import UIKit
#endif

// MARK: - 上课 / 教案 Markdown 打字性能检测 - v2 - 端到端帧耗时、主线程卡顿看门狗、长期跨文档 O(1) 分档汇总并自动导出检测.md
@MainActor
final class ImmersiveEditDiagnostics {
    static let shared = ImmersiveEditDiagnostics()

    private struct Aggregate {
        var count = 0
        var sum = 0.0
        var max = 0.0
        var values: [Double] = []

        mutating func add(_ value: Double) {
            count += 1
            sum += value
            if value > max { max = value }
            values.append(value)
            if values.count > 512 { values.removeFirst(values.count - 512) }
        }

        var average: Double { count > 0 ? sum / Double(count) : 0 }

        var p95: Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return sorted[Swift.min(sorted.count - 1, Swift.max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1))]
        }
    }

    private struct PersistedBucket: Codable {
        var mode: String
        var bucket: String
        var samples: Int = 0
        var dispatchSum: Double = 0
        var dispatchMax: Double = 0
        var dispatchP95Max: Double = 0
        var frameSamples: Int = 0
        var frameSum: Double = 0
        var frameMax: Double = 0
        var frameP95Max: Double = 0
        var k2pSamples: Int = 0
        var k2pSum: Double = 0
        var k2pMax: Double = 0
        var k2pP95Max: Double = 0
        var droppedFrames: Int = 0
        var reuseHits: Int = 0
        var reuseMisses: Int = 0
        var updatedAt: String = ""
    }

    private struct PersistedSession: Codable {
        var key: String
        var mode: String
        var file: String
        var build: String
        var docLen: Int
        var docLines: Int
        var samples: Int
        var dispatchAvg: Double
        var dispatchP95: Double
        var frameAvg: Double
        var frameP95: Double
        var k2pP95: Double
        var droppedFrames: Int
        var mainHangs: Int
        var updatedAt: String
    }

    private struct PersistedHistory: Codable {
        var version: Int = 1
        var buckets: [String: PersistedBucket] = [:]
        var sessions: [PersistedSession] = []
    }

    private let writeQueue = DispatchQueue(label: "ATeaching.ImmersiveEditDiagnostics", qos: .utility)
    private let hangQueue = DispatchQueue(label: "ATeaching.ImmersiveMainHangMonitor", qos: .utility)
    private let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private var configured = false
    private var documentURL: URL?
    private var mode = "-"
    private var build = "-"
    private var startedAt = Date()
    private var docLen = 0
    private var docLines = 0
    private var jsSampleCount = 0
    private var jsDroppedFrames = 0
    private var jsSevereFrames = 0
    private var jsElapsedMs = 0.0
    private var jsStages: [String: Any] = [:]
    private var jsEvents: [String: Any] = [:]
    private var jsNonEditEvents: [String: Any] = [:]
    private var jsFrameMetrics: [String: Any] = [:]
    private var jsReuse: [String: Any] = [:]
    private var jsBuckets: [String: Any] = [:]
    private var jsSlow: [[String: Any]] = []
    private var jsStutters: [[String: Any]] = []
    private var jsRecent: [[String: Any]] = []
    private var swiftAggregates: [String: Aggregate] = [:]
    private var swiftSlow: [String] = []
    private var hierarchyEntries: [String] = []
    private var protectedDiagEntries: [String] = []
    private var pendingExport: Task<Void, Never>?
    private var hangTimer: DispatchSourceTimer?
    private var historyLoaded = false
    private var history = PersistedHistory()
    // 记录当前会话已合入历史的分档增量，避免重复累加
    private var sessionMergedCounts: [String: (samples: Int, frameSamples: Int, k2pSamples: Int, dropped: Int, hits: Int, misses: Int)] = [:]

    static func uptimeMs() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000
    }

    private nonisolated static func historyFileURL() -> URL? {
        guard let dir = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appendingPathComponent("ATeaching", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("immersive-perf-history.json")
    }

    private func loadHistoryIfNeeded() {
        guard !historyLoaded else { return }
        historyLoaded = true
        guard let url = Self.historyFileURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersistedHistory.self, from: data) else { return }
        history = decoded
    }

    private func startHangMonitor() {
        guard hangTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: hangQueue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(120), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            let sentAt = ProcessInfo.processInfo.systemUptime * 1000
            DispatchQueue.main.async {
                guard let self, self.configured else { return }
                let lag = ProcessInfo.processInfo.systemUptime * 1000 - sentAt
                if lag >= 32 {
                    self.recordSwift("swiftMainHang", ms: lag, detail: "mainThreadBlocked=1")
                }
            }
        }
        hangTimer = timer
        timer.resume()
    }

    private func stopHangMonitor() {
        hangTimer?.cancel()
        hangTimer = nil
    }

    func configure(url: URL, mode: String, docLen: Int) {
        loadHistoryIfNeeded()
        if configured, documentURL == url, self.mode == mode {
            self.docLen = docLen
            startHangMonitor()
            return
        }
        if configured {
            updateHistorySnapshot()
        }
        configured = true
        documentURL = url
        self.mode = mode
        build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        startedAt = Date()
        self.docLen = docLen
        docLines = 0
        jsSampleCount = 0
        jsDroppedFrames = 0
        jsSevereFrames = 0
        jsElapsedMs = 0
        jsStages = [:]
        jsEvents = [:]
        jsNonEditEvents = [:]
        jsFrameMetrics = [:]
        jsReuse = [:]
        jsBuckets = [:]
        jsSlow = []
        jsStutters = []
        jsRecent = []
        swiftAggregates = [:]
        swiftSlow = []
        hierarchyEntries = []
        protectedDiagEntries = []
        sessionMergedCounts = [:]
        pendingExport?.cancel()
        pendingExport = nil
        startHangMonitor()
    }

    func endSession() {
        stopHangMonitor()
        forceExport()
    }

    func recordJS(_ data: [String: Any]) {
        guard configured else { return }
        jsSampleCount = data["sampleCount"] as? Int ?? jsSampleCount
        jsDroppedFrames = data["droppedFrames"] as? Int ?? jsDroppedFrames
        jsSevereFrames = data["severeFrames"] as? Int ?? jsSevereFrames
        jsElapsedMs = data["elapsedMs"] as? Double ?? jsElapsedMs
        if let length = data["docLen"] as? Int { docLen = max(docLen, length) }
        if let lines = data["docLines"] as? Int { docLines = max(docLines, lines) }
        if let stages = data["stages"] as? [String: Any] { jsStages = stages }
        if let events = data["events"] as? [String: Any] { jsEvents = events }
        if let nonEdit = data["nonEditEvents"] as? [String: Any] { jsNonEditEvents = nonEdit }
        if let frames = data["frameMetrics"] as? [String: Any] { jsFrameMetrics = frames }
        if let reuse = data["reuse"] as? [String: Any] { jsReuse = reuse }
        if let buckets = data["buckets"] as? [String: Any] { jsBuckets = buckets }
        if let slow = data["slow"] as? [[String: Any]] {
            for entry in slow {
                let key = "\(entry["atMs"] ?? "")|\(entry["event"] ?? "")|\(entry["line"] ?? "")|\(entry["totalMs"] ?? "")"
                if !jsSlow.contains(where: { "\($0["atMs"] ?? "")|\($0["event"] ?? "")|\($0["line"] ?? "")|\($0["totalMs"] ?? "")" == key }) {
                    jsSlow.append(entry)
                }
            }
            jsSlow.sort { ($0["totalMs"] as? Double ?? 0) > ($1["totalMs"] as? Double ?? 0) }
            if jsSlow.count > 28 { jsSlow.removeLast(jsSlow.count - 28) }
        }
        if let stutters = data["stutters"] as? [[String: Any]] {
            for entry in stutters {
                let key = "\(entry["atMs"] ?? "")|\(entry["kind"] ?? "")|\(entry["ms"] ?? "")"
                if !jsStutters.contains(where: { "\($0["atMs"] ?? "")|\($0["kind"] ?? "")|\($0["ms"] ?? "")" == key }) {
                    jsStutters.append(entry)
                }
            }
            jsStutters.sort { ($0["ms"] as? Double ?? 0) > ($1["ms"] as? Double ?? 0) }
            if jsStutters.count > 28 { jsStutters.removeLast(jsStutters.count - 28) }
        }
        if let recent = data["recent"] as? [[String: Any]] { jsRecent = Array(recent.suffix(6)) }
        markDirty()
    }

    func recordSwift(_ event: String, ms: Double, detail: String = "") {
        guard configured else { return }
        swiftAggregates[event, default: Aggregate()].add(ms)
        if ms >= 6 || (event == "swiftAutoSave" && ms >= 4) || event == "swiftMainHang" {
            let line = "- [\(isoFormatter.string(from: Date()))] \(event) \(String(format: "%.2f", ms))ms\(detail.isEmpty ? "" : " \(detail)")"
            swiftSlow.append(line)
            if swiftSlow.count > 28 { swiftSlow.removeFirst(swiftSlow.count - 28) }
        }
        markDirty()
    }

    func recordHierarchy(event: String, detail: String) {
        guard configured else { return }
        let line = "- [\(isoFormatter.string(from: Date()))] \(event) \(detail)"
        hierarchyEntries.append(line)
        if hierarchyEntries.count > 40 { hierarchyEntries.removeFirst(hierarchyEntries.count - 40) }
        markDirty()
    }

    func recordProtected(event: String, detail: String) {
        guard configured else { return }
        let line = "- [\(isoFormatter.string(from: Date()))] \(event) \(detail)"
        protectedDiagEntries.append(line)
        if protectedDiagEntries.count > 80 { protectedDiagEntries.removeFirst(protectedDiagEntries.count - 80) }
        markDirty()
    }

    private func markDirty() {
        guard configured, pendingExport == nil else { return }
        pendingExport = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            self?.pendingExport = nil
            self?.exportNow()
        }
    }

    func forceExport() {
        guard configured else { return }
        pendingExport?.cancel()
        pendingExport = nil
        exportNow()
    }

    private func doubleValue(_ value: Any?) -> Double {
        (value as? NSNumber)?.doubleValue ?? (value as? Double) ?? 0
    }

    private func updateHistorySnapshot() {
        guard configured, let documentURL else { return }
        let timestamp = isoFormatter.string(from: Date())
        for (bucketName, rawValue) in jsBuckets {
            guard let bucket = rawValue as? [String: Any] else { continue }
            let count = bucket["count"] as? Int ?? 0
            let avg = doubleValue(bucket["avg"])
            let p95 = doubleValue(bucket["p95"])
            let maxVal = doubleValue(bucket["max"])
            let metrics = bucket["metrics"] as? [String: Any] ?? [:]
            let frameEntry = metrics["frameMs"] as? [String: Any]
            let frameCount = frameEntry?["count"] as? Int ?? 0
            let frameAvg = doubleValue(frameEntry?["avg"])
            let frameP95 = doubleValue(frameEntry?["p95"])
            let frameMax = doubleValue(frameEntry?["max"])
            let k2pEntry = metrics["keyToPaintMs"] as? [String: Any]
            let k2pCount = k2pEntry?["count"] as? Int ?? 0
            let k2pAvg = doubleValue(k2pEntry?["avg"])
            let k2pP95 = doubleValue(k2pEntry?["p95"])
            let k2pMax = doubleValue(k2pEntry?["max"])
            let dropped = (metrics["droppedFrames"] as? [String: Any])?["count"] as? Int ?? 0
            let hits = (metrics["reuseHit"] as? [String: Any])?["count"] as? Int ?? 0
            let misses = (metrics["reuseMiss"] as? [String: Any])?["count"] as? Int ?? 0

            let key = "\(mode)|\(bucketName)"
            let prev = sessionMergedCounts[key] ?? (0, 0, 0, 0, 0, 0)
            let deltaSamples = max(0, count - prev.samples)
            let deltaFrames = max(0, frameCount - prev.frameSamples)
            let deltaK2p = max(0, k2pCount - prev.k2pSamples)
            let deltaDropped = max(0, dropped - prev.dropped)
            let deltaHits = max(0, hits - prev.hits)
            let deltaMisses = max(0, misses - prev.misses)

            var entry = history.buckets[key] ?? PersistedBucket(mode: mode, bucket: bucketName)
            if deltaSamples > 0 {
                entry.samples += deltaSamples
                entry.dispatchSum += avg * Double(deltaSamples)
            }
            entry.dispatchMax = max(entry.dispatchMax, maxVal)
            entry.dispatchP95Max = max(entry.dispatchP95Max, p95)
            if deltaFrames > 0 {
                entry.frameSamples += deltaFrames
                entry.frameSum += frameAvg * Double(deltaFrames)
            }
            entry.frameMax = max(entry.frameMax, frameMax)
            entry.frameP95Max = max(entry.frameP95Max, frameP95)
            if deltaK2p > 0 {
                entry.k2pSamples += deltaK2p
                entry.k2pSum += k2pAvg * Double(deltaK2p)
            }
            entry.k2pMax = max(entry.k2pMax, k2pMax)
            entry.k2pP95Max = max(entry.k2pP95Max, k2pP95)
            entry.droppedFrames += deltaDropped
            entry.reuseHits += deltaHits
            entry.reuseMisses += deltaMisses
            entry.updatedAt = timestamp
            history.buckets[key] = entry
            sessionMergedCounts[key] = (count, frameCount, k2pCount, dropped, hits, misses)
        }

        if jsSampleCount > 0 || !swiftAggregates.isEmpty {
            let dispatchOverall = weightedAverageAndMaxP95(from: jsBuckets)
            let frameEntry = jsFrameMetrics["frameMs"] as? [String: Any]
            let k2pEntry = jsFrameMetrics["keyToPaintMs"] as? [String: Any]
            let sessionKey = "\(mode)|\(documentURL.lastPathComponent)|\(build)"
            let session = PersistedSession(
                key: sessionKey,
                mode: mode,
                file: documentURL.lastPathComponent,
                build: build,
                docLen: docLen,
                docLines: docLines,
                samples: jsSampleCount,
                dispatchAvg: dispatchOverall.avg,
                dispatchP95: dispatchOverall.p95,
                frameAvg: doubleValue(frameEntry?["avg"]),
                frameP95: doubleValue(frameEntry?["p95"]),
                k2pP95: doubleValue(k2pEntry?["p95"]),
                droppedFrames: jsDroppedFrames,
                mainHangs: swiftAggregates["swiftMainHang"]?.count ?? 0,
                updatedAt: timestamp
            )
            history.sessions.removeAll { $0.key == sessionKey }
            history.sessions.insert(session, at: 0)
            if history.sessions.count > 12 { history.sessions = Array(history.sessions.prefix(12)) }
        }
    }

    private func weightedAverageAndMaxP95(from buckets: [String: Any]) -> (avg: Double, p95: Double) {
        var totalCount = 0
        var totalSum = 0.0
        var maxP95 = 0.0
        for value in buckets.values {
            guard let entry = value as? [String: Any] else { continue }
            let count = entry["count"] as? Int ?? 0
            totalCount += count
            totalSum += doubleValue(entry["avg"]) * Double(count)
            maxP95 = max(maxP95, doubleValue(entry["p95"]))
        }
        return (totalCount > 0 ? totalSum / Double(totalCount) : 0, maxP95)
    }

    private func exportNow() {
        guard configured, let documentURL else { return }
        updateHistorySnapshot()
        let report = buildReport(documentURL: documentURL)
        let historyData = try? JSONEncoder().encode(history)
        writeQueue.async {
            if let historyData, let historyURL = Self.historyFileURL() {
                try? historyData.write(to: historyURL, options: .atomic)
            }
            if let workspace = try? ArchiveStorage.ensureWorkspace(),
               (try? report.write(to: workspace.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)) != nil {
                return
            }
            guard let fallback = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            ).appendingPathComponent("ATeaching", isDirectory: true) else { return }
            try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            try? report.write(to: fallback.appendingPathComponent("检测.md"), atomically: true, encoding: .utf8)
        }
    }

    private func formatNumber(_ value: Any?, digits: Int = 2) -> String {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? Double) ?? 0
        return String(format: "%.\(digits)f", number)
    }

    private func statTable(_ raw: [String: Any]) -> [String] {
        var rows = raw.compactMap { key, value -> (String, [String: Any])? in
            guard let entry = value as? [String: Any] else { return nil }
            return (key, entry)
        }
        rows.sort { ($0.1["max"] as? NSNumber)?.doubleValue ?? 0 > ($1.1["max"] as? NSNumber)?.doubleValue ?? 0 }
        return rows.map { name, entry in
            "| \(name) | \(entry["count"] as? Int ?? 0) | \(formatNumber(entry["avg"])) | \(formatNumber(entry["p95"])) | \(formatNumber(entry["max"])) |"
        }
    }

    private func sampleLine(_ entry: [String: Any], prefix: String = "-") -> String {
        let event = entry["event"] as? String ?? "-"
        let total = formatNumber(entry["totalMs"])
        let line = entry["line"] as? Int ?? 0
        let lineLen = entry["lineLen"] as? Int ?? 0
        let docLen = entry["docLen"] as? Int ?? 0
        let docLines = entry["docLines"] as? Int ?? 0
        let vpLen = entry["vpLen"] as? Int ?? 0
        let treeLen = entry["treeLen"] as? Int ?? 0
        let domLines = entry["domLines"] as? Int ?? 0
        let reuse = entry["reuse"] as? String ?? ""
        let presentation = entry["presentation"] as? String ?? "-"
        let stages = entry["stages"] as? [String: Any] ?? [:]
        let stageText = stages.keys.sorted().compactMap { key -> String? in
            let value = (stages[key] as? NSNumber)?.doubleValue ?? 0
            return value > 0 ? "\(key)=\(formatNumber(value))" : nil
        }.joined(separator: " ")
        return "\(prefix) [\(entry["atMs"] ?? 0)ms] \(event) total=\(total)ms line=\(line)/\(docLines) lineLen=\(lineLen) docLen=\(docLen) vp=\(vpLen) tree=\(treeLen) dom=\(domLines) pres=\(presentation) reuse=\(reuse)\(stageText.isEmpty ? "" : " | \(stageText)")"
    }

    private func stutterLine(_ entry: [String: Any]) -> String {
        let kind = entry["kind"] as? String ?? "-"
        let ms = formatNumber(entry["ms"])
        let docLen = entry["docLen"] as? Int ?? 0
        let docLines = entry["docLines"] as? Int ?? 0
        let pres = entry["presentation"] as? String ?? "-"
        let detail = entry["detail"] as? String ?? ""
        return "- [\(entry["atMs"] ?? 0)ms] \(kind) \(ms)ms docLen=\(docLen) lines=\(docLines) pres=\(pres)\(detail.isEmpty ? "" : " \(detail)")"
    }

    private func bucketOrder(_ name: String) -> Int {
        switch name {
        case "≤50K": return 0
        case "50–150K": return 1
        case "150–300K": return 2
        default: return 3
        }
    }

    private func buildReport(documentURL: URL) -> String {
        var lines: [String] = []
        lines.append("# 检测·上课与教案 Markdown 编辑性能")
        lines.append("")
        lines.append("- 模式：\(mode)")
        lines.append("- 文件：\(documentURL.lastPathComponent)")
        lines.append("- 构建：\(build)")
        lines.append("- 文档规模：\(docLen) 字符 / \(docLines) 行")
        lines.append("- 更新时间：\(isoFormatter.string(from: Date()))")
        lines.append("- 采样：JS \(jsSampleCount) 次 / \(formatNumber(jsElapsedMs, digits: 0)) ms｜掉帧(≥20ms) \(jsDroppedFrames) 次｜重度掉帧(≥50ms) \(jsSevereFrames) 次｜Swift 主线程卡顿(≥32ms) \(swiftAggregates["swiftMainHang"]?.count ?? 0) 次")
        lines.append("")

        if !history.buckets.isEmpty {
            lines.append("## 长期跨文档体积分档对比（O(1) 检验，跨文件累计）")
            lines.append("")
            lines.append("| 模式 | 体积档 | 采样数 | JS同步均/P95/最大(ms) | 帧耗时均/P95/最大(ms) | 按键上屏均/P95(ms) | 掉帧 | 复用命中率 |")
            lines.append("|---|---|---:|---|---|---|---:|---:|")
            let sortedBuckets = history.buckets.values.sorted {
                if $0.mode != $1.mode { return $0.mode < $1.mode }
                return bucketOrder($0.bucket) < bucketOrder($1.bucket)
            }
            for b in sortedBuckets where b.samples > 0 {
                let dAvg = b.dispatchSum / Double(b.samples)
                let fAvg = b.frameSamples > 0 ? b.frameSum / Double(b.frameSamples) : 0
                let kAvg = b.k2pSamples > 0 ? b.k2pSum / Double(b.k2pSamples) : 0
                let totalReuse = b.reuseHits + b.reuseMisses
                let hitRate = totalReuse > 0 ? String(format: "%.1f%%", Double(b.reuseHits) * 100 / Double(totalReuse)) : "-"
                lines.append("| \(b.mode) | \(b.bucket) | \(b.samples) | \(String(format: "%.2f / %.2f / %.2f", dAvg, b.dispatchP95Max, b.dispatchMax)) | \(String(format: "%.2f / %.2f / %.2f", fAvg, b.frameP95Max, b.frameMax)) | \(String(format: "%.2f / %.2f", kAvg, b.k2pP95Max)) | \(b.droppedFrames) | \(hitRate) |")
            }
            lines.append("")
        }

        if !jsFrameMetrics.isEmpty {
            lines.append("## 端到端帧耗时与 WebContent 卡顿（ms）")
            lines.append("")
            lines.append("| 指标 | 次数 | 平均 | P95 | 最大 |")
            lines.append("|---|---:|---:|---:|---:|")
            lines.append(contentsOf: statTable(jsFrameMetrics))
            lines.append("")
        }
        if !jsStages.isEmpty {
            lines.append("## JS 事务阶段（ms）")
            lines.append("")
            lines.append("| 阶段 | 次数 | 平均 | P95 | 最大 |")
            lines.append("|---|---:|---:|---:|---:|")
            lines.append(contentsOf: statTable(jsStages))
            lines.append("")
        }
        if !jsEvents.isEmpty {
            lines.append("## JS 编辑事件同步耗时（ms）")
            lines.append("")
            lines.append("| 事件 | 次数 | 平均 | P95 | 最大 |")
            lines.append("|---|---:|---:|---:|---:|")
            lines.append(contentsOf: statTable(jsEvents))
            lines.append("")
        }
        if !jsNonEditEvents.isEmpty {
            lines.append("## JS 非编辑重事务（≥4ms，如选区/后台树/预览刷新）")
            lines.append("")
            lines.append("| 事件 | 次数 | 平均 | P95 | 最大 |")
            lines.append("|---|---:|---:|---:|---:|")
            lines.append(contentsOf: statTable(jsNonEditEvents))
            lines.append("")
        }
        if !jsReuse.isEmpty {
            lines.append("## 增量语法树复用命中与 Miss 原因分布（ms）")
            lines.append("")
            lines.append("| 分支与原因 | 次数 | 平均 | P95 | 最大 |")
            lines.append("|---|---:|---:|---:|---:|")
            lines.append(contentsOf: statTable(jsReuse))
            lines.append("")
        }
        if !jsBuckets.isEmpty {
            lines.append("## 当前会话文档大小分档（ms）")
            lines.append("")
            lines.append("| 大小 | 次数 | 平均 | P95 | 最大 | 主要阶段平均 |")
            lines.append("|---|---:|---:|---:|---:|---|")
            for key in jsBuckets.keys.sorted(by: { bucketOrder($0) < bucketOrder($1) }) {
                guard let bucket = jsBuckets[key] as? [String: Any] else { continue }
                let stages = bucket["stages"] as? [String: Any] ?? [:]
                let stageText = stages.keys.sorted().compactMap { stage -> String? in
                    guard let entry = stages[stage] as? [String: Any] else { return nil }
                    let count = entry["count"] as? Int ?? 0
                    guard count > 0 else { return nil }
                    return "\(stage)=\(formatNumber(entry["avg"]))"
                }.joined(separator: " ")
                lines.append("| \(key) | \(bucket["count"] as? Int ?? 0) | \(formatNumber(bucket["avg"])) | \(formatNumber(bucket["p95"])) | \(formatNumber(bucket["max"])) | \(stageText) |")
            }
            lines.append("")
        }
        if !swiftAggregates.isEmpty {
            lines.append("## Swift 事件耗时（ms；Main/Hang 为主线程，Wall 为后台总墙钟）")
            lines.append("")
            lines.append("| 事件 | 次数 | 平均 | P95 | 最大 |")
            lines.append("|---|---:|---:|---:|---:|")
            for name in swiftAggregates.keys.sorted(by: { swiftAggregates[$0]!.max > swiftAggregates[$1]!.max }) {
                guard let entry = swiftAggregates[name] else { continue }
                lines.append("| \(name) | \(entry.count) | \(String(format: "%.2f", entry.average)) | \(String(format: "%.2f", entry.p95)) | \(String(format: "%.2f", entry.max)) |")
            }
            lines.append("")
        }
        if !jsStutters.isEmpty {
            lines.append("## WebContent 掉帧 / 长任务明细（≥32ms，最多 28 条）")
            lines.append("")
            lines.append(contentsOf: jsStutters.map { stutterLine($0) })
            lines.append("")
        }
        if !jsSlow.isEmpty {
            lines.append("## 慢事件（JS，按总耗时降序，最多 28 条）")
            lines.append("")
            lines.append(contentsOf: jsSlow.map { sampleLine($0) })
            lines.append("")
        }
        if !jsRecent.isEmpty {
            lines.append("## 最近事件（JS）")
            lines.append("")
            lines.append(contentsOf: jsRecent.map { sampleLine($0) })
            lines.append("")
        }
        if !swiftSlow.isEmpty {
            lines.append("## Swift 慢事件与主线程卡顿")
            lines.append("")
            lines.append(contentsOf: swiftSlow)
            lines.append("")
        }
        if !history.sessions.isEmpty {
            lines.append("## 最近编辑会话对比（跨文件长期记录，最多 12 条）")
            lines.append("")
            lines.append("| 模式 | 文件 | 构建 | 大小(字/行) | 采样 | JS均/P95 | 帧均/P95 | 上屏P95 | 掉帧 | 主线程卡顿 |")
            lines.append("|---|---|---|---:|---:|---|---|---|---:|---:|")
            for s in history.sessions {
                lines.append("| \(s.mode) | \(s.file) | \(s.build) | \(s.docLen)/\(s.docLines) | \(s.samples) | \(String(format: "%.2f/%.2f", s.dispatchAvg, s.dispatchP95)) | \(String(format: "%.2f/%.2f", s.frameAvg, s.frameP95)) | \(String(format: "%.2f", s.k2pP95)) | \(s.droppedFrames) | \(s.mainHangs) |")
            }
            lines.append("")
        }
        if !hierarchyEntries.isEmpty {
            lines.append("## Tab 层级与折叠（最近 40 条）")
            lines.append("")
            lines.append(contentsOf: hierarchyEntries)
            lines.append("")
        }
        if !protectedDiagEntries.isEmpty {
            lines.append("## 知识点与受保护节点编辑诊断（最近 80 条）")
            lines.append("")
            lines.append(contentsOf: protectedDiagEntries)
            lines.append("")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

struct MarkdownLessonInk: Equatable {
    var tool: TeachingAnnotationTool?
    var whiteboard: Bool
    var clearToken: Int
    var color: String
    var width: Double

    var blocksEditing: Bool { tool != nil || whiteboard }

    var scriptSettings: [String: Any] {
        [
            "tool": tool.map { ($0 == .pen ? "pen" : "eraser") as Any } ?? NSNull(),
            "whiteboard": whiteboard, "clearToken": clearToken, "color": color, "width": width
        ]
    }
}

struct ImmersiveMarkdownEditor: View {
    @Binding var source: MarkdownEditorSource
    @Binding var targetOffset: Int?
    let quickInputSettings: MarkdownQuickInputSettings
    let style: MarkdownDocumentStyle
    let colorScheme: ColorScheme
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge
    let documentURL: URL
    let initialLine: Int
    var lessonInk: MarkdownLessonInk?
    var onLessonInkEscape: () -> Void = {}
    var isLessonLab: Bool = false
    var isLessonPlanMother: Bool = false
    var isSingleListTable: Bool = false
    var lessonPlanOpenID: UUID?
    var lessonPlanSourceReady = true
    var lessonDocument: TeachingMarkdownLabDocument? = nil
    var onProtectedH3EditBlocked: ((Bool) -> Void)? = nil
    var onProtectedKPDeleteBlocked: (() -> Void)? = nil
    var onProtectedEmptyBlocked: ((String, Int, String, @escaping (String) -> Void) -> Void)? = nil
    var onRequestPackageDelete: ((Int) -> Bool)? = nil
    var onRequestMotherDeleteLine: ((Int) -> Void)? = nil
    var onScroll: (Int) -> Void

    @State private var failed = false
    @Environment(\.teachingMarkdownImagePolicy) private var imageInsertionPolicy

    var body: some View {
        if failed {
            ContentUnavailableView(isSingleListTable ? "无法打开表格编辑器" : isLessonPlanMother ? "无法打开教案模式" : isLessonLab ? "无法打开上课模式" : "无法打开沉浸编辑",
                                   systemImage: "exclamationmark.triangle",
                                   description: Text(lessonPlanOpenID == nil
                                        ? "可从渲染模式菜单返回原编辑器。"
                                        : "已自动记录【检测·教案】。可关闭窗口后重新打开。"))
        } else {
            ImmersiveMarkdownSurface(
                source: $source, targetOffset: $targetOffset, quickInputSettings: quickInputSettings, style: style, dark: colorScheme == .dark,
                activeSearchRange: activeSearchRange, commitBridge: commitBridge,
                documentURL: documentURL, initialLine: initialLine, imageInsertionPolicy: imageInsertionPolicy,
                lessonInk: lessonInk, onLessonInkEscape: onLessonInkEscape,
                isLessonLab: isLessonLab, isLessonPlanMother: isLessonPlanMother, isSingleListTable: isSingleListTable,
                lessonPlanOpenID: lessonPlanOpenID, lessonPlanSourceReady: lessonPlanSourceReady,
                lessonDocument: lessonDocument, onProtectedH3EditBlocked: onProtectedH3EditBlocked,
                onProtectedKPDeleteBlocked: onProtectedKPDeleteBlocked,
                onProtectedEmptyBlocked: onProtectedEmptyBlocked,
                onRequestPackageDelete: onRequestPackageDelete,
                onRequestMotherDeleteLine: onRequestMotherDeleteLine,
                onScroll: onScroll, onFailure: { failed = true }
            )
            .id(documentURL.standardizedFileURL)
        }
    }
}

#if os(macOS)
private typealias ImmersiveMarkdownRepresentable = NSViewRepresentable
#else
private typealias ImmersiveMarkdownRepresentable = UIViewRepresentable
#endif

#if os(macOS)
private final class ImmersiveMarkdownWebView: WKWebView {
    var pasteImage: (() -> Bool)?
    var showEditorMenu: ((NSPoint) -> Void)?
    var hidesMarkedTextDecoration = false

    @objc(setMarkedText:selectedRange:replacementRange:)
    private func receiveMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        // WKWebView implements this AppKit selector in Objective-C but does not expose it on its Swift class.
        let selector = #selector(NSTextInputClient.setMarkedText(_:selectedRange:replacementRange:))
        guard let implementation = class_getMethodImplementation(WKWebView.self, selector) else { return }
        typealias SetMarkedText = @convention(c) (AnyObject, Selector, AnyObject, NSRange, NSRange) -> Void
        var payload = value
        if hidesMarkedTextDecoration,
           let attributed = (value as? NSAttributedString)?.mutableCopy() as? NSMutableAttributedString
                ?? (value as? String).map({ NSMutableAttributedString(string: $0) }),
           attributed.length > 0 {
            let range = NSRange(location: 0, length: attributed.length)
            attributed.removeAttribute(.backgroundColor, range: range)
            attributed.removeAttribute(.foregroundColor, range: range)
            attributed.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.clear],
                                     range: range)
            payload = attributed
        }
        unsafeBitCast(implementation, to: SetMarkedText.self)(self, selector, payload as AnyObject,
                                                              selectedRange, replacementRange)
    }

    override func rightMouseDown(with event: NSEvent) {
        presentEditorMenu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            presentEditorMenu(for: event)
        } else {
            super.mouseDown(with: event)
        }
    }

    private func presentEditorMenu(for event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        showEditorMenu?(NSPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v",
           pasteImage?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}
#endif

private struct ImmersiveMarkdownSurface: ImmersiveMarkdownRepresentable {
    @Binding var source: MarkdownEditorSource
    @Binding var targetOffset: Int?
    let quickInputSettings: MarkdownQuickInputSettings
    let style: MarkdownDocumentStyle
    let dark: Bool
    let activeSearchRange: NSRange?
    let commitBridge: MarkdownTextKit2CommitBridge
    let documentURL: URL
    let initialLine: Int
    let imageInsertionPolicy: TeachingMarkdownImagePolicy?
    let lessonInk: MarkdownLessonInk?
    let onLessonInkEscape: () -> Void
    let isLessonLab: Bool
    let isLessonPlanMother: Bool
    let isSingleListTable: Bool
    let lessonPlanOpenID: UUID?
    let lessonPlanSourceReady: Bool
    let lessonDocument: TeachingMarkdownLabDocument?
    let onProtectedH3EditBlocked: ((Bool) -> Void)?
    let onProtectedKPDeleteBlocked: (() -> Void)?
    let onProtectedEmptyBlocked: ((String, Int, String, @escaping (String) -> Void) -> Void)?
    let onRequestPackageDelete: ((Int) -> Bool)?
    let onRequestMotherDeleteLine: ((Int) -> Void)?
    let onScroll: (Int) -> Void
    let onFailure: () -> Void
    @AppStorage(MarkdownShortcutDefaults.plainBody) var plainBodyShortcut = "r"
    @AppStorage(MarkdownShortcutDefaults.continueNumber) var continueNumberShortcut = "t"
    @AppStorage(MarkdownShortcutDefaults.comment) var commentShortcut = "y"
    @AppStorage(MarkdownShortcutDefaults.topicArrows) var topicArrows = true
    @AppStorage(MarkdownShortcutDefaults.kp0) var kp0Shortcut = "0"
    @AppStorage(MarkdownShortcutDefaults.kp1) var kp1Shortcut = "1"
    @AppStorage(MarkdownShortcutDefaults.kp2) var kp2Shortcut = "2"
    @AppStorage(MarkdownShortcutDefaults.kp3) var kp3Shortcut = "3"
    @AppStorage(MarkdownShortcutDefaults.kp4) var kp4Shortcut = "4"
    @AppStorage(MarkdownShortcutDefaults.kpClear) var kpClearShortcut = "backspace"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView {
        if isLessonLab {
            TeachingClassStartDiagnostic.recordActive("11a.WebView makeNSView")
        }
        return context.coordinator.makeWebView()
    }
    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.update(self) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close() }
    #else
    func makeUIView(context: Context) -> WKWebView { context.coordinator.makeWebView() }
    func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.update(self) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { coordinator.close() }
    #endif

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        private var parent: ImmersiveMarkdownSurface
        private weak var webView: WKWebView?
        private var indexURL: URL?
        private var lastShortcuts: [String: String] = [:]
        private var ready = false
        private var didOpen = false
        private var epoch = 0
        private var textRevision = 0
        private var latestInsertionToken: Int?

        private struct InsertionTarget {
            let token: Int
            let revision: Int
            let epoch: Int
            let range: NSRange
        }
        private var lastPublished: MarkdownEditorSource?
        private var editableSource = NSMutableString()
        private var lastQuickInputSettings: MarkdownQuickInputSettings?
        private var lastStyle: MarkdownDocumentStyle?
        private var lastLessonInk: MarkdownLessonInk?
        private var lastDark: Bool?
        private var lastProtectedH3DocumentSource: String?
        private var lastSearchRange: NSRange?
        #if os(macOS)
        private var drawingBoardWindow: NodeMarkdownDrawingBoardWindow?
        private static var lessonPackageClipboard: String?
        #endif
        private var lastTarget: Int?
        private var timeout: Task<Void, Never>?
        private struct Viewport: Equatable {
            let line: Int
            let inset: Int
        }

        private let viewportKey: String
        private var viewport: Viewport
        private var lastSavedViewport: Viewport?
        private var viewportSaveTask: Task<Void, Never>?
        private var pageStarted: ContinuousClock.Instant?
        private var openedSource = false
        private var openReportTimeout: Task<Void, Never>?
        private var hierarchyDiagEntries: [String] = []
        private var pendingEmptyProtectedRow: (row: Int, nodeKind: String, enteredText: String)?

        init(_ parent: ImmersiveMarkdownSurface) {
            self.parent = parent
            viewportKey = "markdown.immersive.viewport." + parent.documentURL.standardizedFileURL.path
            let saved = UserDefaults.standard.dictionary(forKey: viewportKey)
            let savedLine = saved?["line"] as? Int ?? 0
            let savedInset = saved?["inset"] as? Int ?? 0
            let line = max(0, parent.initialLine == 0 ? savedLine : parent.initialLine)
            viewport = Viewport(line: line, inset: line == savedLine ? savedInset : 0)
            if saved != nil { lastSavedViewport = Viewport(line: savedLine, inset: savedInset) }
            super.init()
            #if os(macOS)
            let saveNotification = NSApplication.willTerminateNotification
            #else
            let saveNotification = UIApplication.didEnterBackgroundNotification
            #endif
            NotificationCenter.default.addObserver(
                self, selector: #selector(saveViewportOnExit(_:)), name: saveNotification, object: nil
            )
        }

        @objc private func saveViewportOnExit(_ notification: Notification) {
            if restoreEmptyProtectedRowIfNeeded(reason: "appExit") {
                parent.commitBridge.commitPendingText()
            }
            if viewportSaveTask != nil { saveViewport() }
        }

        private func lineRange(forOneBasedRow targetRow: Int, in text: NSString) -> NSRange? {
            guard targetRow >= 1 else { return nil }
            var currentRow = 1
            var location = 0
            let length = text.length
            while location <= length {
                var lineEnd = 0
                var contentsEnd = 0
                text.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: min(location, length), length: 0))
                if currentRow == targetRow {
                    return NSRange(location: location, length: max(0, contentsEnd - location))
                }
                if lineEnd <= location || lineEnd >= length { break }
                location = lineEnd
                currentRow += 1
            }
            return nil
        }

        private func isEmptyProtectedLineText(_ line: String) -> Bool {
            var body = line
            if let kpRange = body.range(of: #"[ \t]*<!--\s*kp:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}:L[0-4]\s*-->[ \t]*$"#, options: .regularExpression) {
                body.removeSubrange(kpRange)
            }
            if let prefixRange = body.range(of: #"^[ \t]*(?:#{1,6}(?:[ \t]+|$)|(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)|(?:>[ \t]*)+)"#, options: .regularExpression) {
                body.removeSubrange(prefixRange)
            }
            return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        @discardableResult
        private func restoreEmptyProtectedRowIfNeeded(reason: String) -> Bool {
            guard let pending = pendingEmptyProtectedRow, !pending.enteredText.isEmpty else { return false }
            pendingEmptyProtectedRow = nil
            guard let range = lineRange(forOneBasedRow: pending.row, in: editableSource) else { return false }
            let currentLine = editableSource.substring(with: range)
            guard isEmptyProtectedLineText(currentLine) else { return false }
            editableSource.replaceCharacters(in: range, with: pending.enteredText)
            parent.commitBridge.markDirty()
            ImmersiveEditDiagnostics.shared.recordProtected(
                event: "swiftRestore",
                detail: "reason=\(reason) kind=\(pending.nodeKind) row=\(pending.row)"
            )
            return true
        }

        private func saveViewport() {
            viewportSaveTask?.cancel()
            viewportSaveTask = nil
            guard viewport != lastSavedViewport else { return }
            UserDefaults.standard.set(["line": viewport.line, "inset": viewport.inset], forKey: viewportKey)
            lastSavedViewport = viewport
        }

        func makeWebView() -> WKWebView {
            pageStarted = .now
            recordOpen("WebKit 初始化")
            if parent.isLessonLab { TeachingClassStartDiagnostic.recordActive("11a-1a.WKWebViewConfiguration()") }
            let configuration = WKWebViewConfiguration()
            if parent.isLessonLab { TeachingClassStartDiagnostic.recordActive("11a-1b.websiteDataStore.nonPersistent()") }
            configuration.websiteDataStore = .nonPersistent()
            if parent.isLessonLab { TeachingClassStartDiagnostic.recordActive("11a-1c.MarkdownLocalImageLoader()") }
            configuration.setURLSchemeHandler(MarkdownLocalImageLoader(documentURL: parent.documentURL),
                                              forURLScheme: "ateaching-md-image")
            configuration.userContentController.add(self, name: "immersive")
            if parent.isLessonLab { TeachingClassStartDiagnostic.recordActive("11a-1d.ImmersiveMarkdownWebView.init") }
            #if os(macOS)
            let view = ImmersiveMarkdownWebView(frame: .zero, configuration: configuration)
            view.hidesMarkedTextDecoration = parent.isLessonLab
            view.pasteImage = { [weak self] in self?.requestNativeImagePaste() ?? false }
            view.showEditorMenu = { [weak self] point in
                guard let self, self.ready, self.didOpen else { return }
                self.send("window.immersive.requestMenu(x, y)", ["x": point.x, "y": point.y])
            }
            #else
            let view = WKWebView(frame: .zero, configuration: configuration)
            #endif
            if parent.isLessonLab { TeachingClassStartDiagnostic.recordActive("11a-1e.ImmersiveMarkdownWebView.init 完成，查找 Bundle") }
            if parent.isSingleListTable {
                #if os(macOS)
                view.setValue(false, forKey: "drawsBackground")
                #else
                view.isOpaque = false
                view.backgroundColor = .clear
                view.scrollView.backgroundColor = .clear
                #endif
            }
            view.uiDelegate = self
            webView = view
            view.navigationDelegate = self
            if let directory = Bundle.main.url(forResource: "ImmersiveMarkdown", withExtension: "bundle") {
                let url = directory.appendingPathComponent("index.html")
                indexURL = url
                if parent.isLessonLab {
                    TeachingClassStartDiagnostic.recordActive("11a-2.WebView loadFileURL（exists=\(FileManager.default.fileExists(atPath: url.path))）")
                }
                view.loadFileURL(url, allowingReadAccessTo: directory.deletingLastPathComponent())
            } else {
                Task { @MainActor [weak self] in self?.fail("缺少沉浸编辑资源") }
            }
            timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self, !self.ready else { return }
                self.fail("WebKit 就绪超时")
            }
            return view
        }

        func close() {
            if parent.isLessonLab { ImmersiveEditDiagnostics.shared.endSession() }
            recordOpen(openedSource ? "关闭教案编辑器" : "关闭尚未打开的教案编辑器", since: pageStarted)
            timeout?.cancel()
            openReportTimeout?.cancel()
            if viewportSaveTask != nil { saveViewport() }
            NotificationCenter.default.removeObserver(self)
            if !openedSource, let id = parent.lessonPlanOpenID {
                LessonPlanOpenDiagnostics.exportAutomatically(id)
            }
            _ = restoreEmptyProtectedRowIfNeeded(reason: "close")
            parent.commitBridge.commitPendingText()
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "immersive")
            webView?.navigationDelegate = nil
            webView?.uiDelegate = nil
            webView = nil
        }

        func update(_ parent: ImmersiveMarkdownSurface) {
            self.parent = parent
            sync()
        }

        private func sync() {
            guard ready, parent.lessonPlanSourceReady else { return }
            let syncStart = ImmersiveEditDiagnostics.uptimeMs()
            var syncTag = ""
            defer {
                if parent.isLessonLab {
                    let elapsed = ImmersiveEditDiagnostics.uptimeMs() - syncStart
                    if elapsed >= 2 || !syncTag.isEmpty {
                        ImmersiveEditDiagnostics.shared.recordSwift(
                            "swiftSync", ms: elapsed,
                            detail: "\(syncTag.isEmpty ? "idle" : syncTag) len=\(parent.source.text.utf16.count)"
                        )
                    }
                }
            }
            let opensSource = parent.source != lastPublished
            let updatesStyle = parent.style != lastStyle || parent.dark != lastDark
            let styleArguments = opensSource || updatesStyle ? documentStyleArguments() : [:]
            let lessonDocumentChanged = parent.lessonDocument?.source != lastProtectedH3DocumentSource
            if opensSource {
                syncTag = "open"
                if didOpen && parent.isLessonLab {
                    recordHierarchyDiagnostic(
                        event: "swiftReopen",
                        detail: "epoch=\(epoch + 1) srcLen=\(parent.source.text.utf16.count) lastLen=\(lastPublished?.text.utf16.count ?? -1) mode=\(parent.isLessonPlanMother ? "教案" : "上课")"
                    )
                }
                if parent.isLessonLab {
                    TeachingClassStartDiagnostic.recordActive("11c.sync 进入 opensSource（len=\(parent.source.text.utf16.count)）")
                }
                let protectedRows = parent.lessonDocument?.protectedH3EditorLines(in: parent.source.text) ?? []
                epoch += 1
                editableSource = NSMutableString(string: parent.source.text)
                lastPublished = parent.source
                lastSearchRange = nil
                lastTarget = nil
                #if os(macOS)
                let nativeMenu = true
                #else
                let nativeMenu = false
                #endif
                recordOpen("提交教案给 WebKit",
                           detail: "教案模式，轮次 \(epoch)，受保护 H3 \(protectedRows.count)，编号 \(parent.style.showsLevelPrefixes ? "开启" : "关闭")")
                let modeName = parent.isLessonPlanMother ? "教案" : parent.isLessonLab ? "上课"
                    : parent.isSingleListTable ? "表格" : "沉浸"
                if parent.isLessonLab {
                    ImmersiveEditDiagnostics.shared.configure(
                        url: parent.documentURL, mode: modeName, docLen: parent.source.text.utf16.count
                    )
                }
                let sourceArguments: [String: Any] = [
                    "nativeMenu": nativeMenu,
                    "lessonMode": parent.isLessonLab,
                    "singleListTableMode": parent.isSingleListTable,
                    "protectedRows": Array(protectedRows),
                    "requiresH3ForImages": parent.imageInsertionPolicy != nil,
                    "text": parent.source.text, "epoch": epoch, "line": viewport.line, "inset": viewport.inset,
                    "modeName": modeName,
                    "diagramURL": markdownWebAssetURL(fileName: "mermaid.min.js")?.absoluteString ?? ""
                ]
                if parent.isLessonLab {
                    TeachingClassStartDiagnostic.recordActive("12.WebView 发送 immersive.open（len=\(parent.source.text.utf16.count)，protectedRows=\(protectedRows.count)）")
                }
                send("""
                     window.immersive.open(text, epoch, line, diagramURL, nativeMenu, requiresH3ForImages, lessonMode, protectedRows, inset, singleListTableMode, modeName);
                     window.immersive.style(properties, dark, lineNumbers, prefixes);
                     """, sourceArguments.merging(styleArguments) { source, _ in source }, opening: true)
                didOpen = true
            }
            let allowsPlainBody = !parent.isLessonLab && !parent.isSingleListTable
            let shortcuts = ["plain": allowsPlainBody ? parent.plainBodyShortcut : "",
                             "continue": parent.continueNumberShortcut,
                             "comment": parent.commentShortcut,
                             "topicArrows": parent.topicArrows ? "on" : "off",
                             "kp0": parent.isLessonLab ? parent.kp0Shortcut : "",
                             "kp1": parent.isLessonLab ? parent.kp1Shortcut : "",
                             "kp2": parent.isLessonLab ? parent.kp2Shortcut : "",
                             "kp3": parent.isLessonLab ? parent.kp3Shortcut : "",
                             "kp4": parent.isLessonLab ? parent.kp4Shortcut : "",
                             "kpClear": parent.isLessonLab ? parent.kpClearShortcut : ""]
            if lastShortcuts != shortcuts {
                lastShortcuts = shortcuts
                send("window.immersive.shortcuts(keys)", ["keys": shortcuts])
            }
            if parent.quickInputSettings != lastQuickInputSettings,
               let data = try? JSONEncoder().encode(parent.quickInputSettings),
               let rules = String(data: data, encoding: .utf8) {
                send("window.immersive.quickInput(JSON.parse(rules))", ["rules": rules])
                lastQuickInputSettings = parent.quickInputSettings
            }
            if updatesStyle && !opensSource {
                send("window.immersive.style(properties, dark, lineNumbers, prefixes)", styleArguments)
            }
            if opensSource || updatesStyle {
                lastStyle = parent.style
                lastDark = parent.dark
            }
            if parent.lessonInk != lastLessonInk {
                let settings: Any = parent.lessonInk.map { $0.scriptSettings as Any } ?? NSNull()
                send("window.immersive.setLessonInk(settings)", ["settings": settings])
                lastLessonInk = parent.lessonInk
            }
            if !opensSource && lessonDocumentChanged {
                let h3Start = ImmersiveEditDiagnostics.uptimeMs()
                let protectedRows = parent.lessonDocument?.protectedH3EditorLines(in: parent.source.text) ?? []
                send("window.immersive.setProtectedH3Lines(lines, source, epoch)", [
                    "lines": Array(protectedRows), "source": parent.source.text, "epoch": epoch
                ])
                if parent.isLessonLab {
                    syncTag = syncTag.isEmpty ? "protectedH3" : "\(syncTag)+protectedH3"
                    ImmersiveEditDiagnostics.shared.recordSwift(
                        "swiftSetProtectedH3", ms: ImmersiveEditDiagnostics.uptimeMs() - h3Start,
                        detail: "rows=\(protectedRows.count) len=\(parent.source.text.utf16.count)"
                    )
                }
            }
            lastProtectedH3DocumentSource = parent.lessonDocument?.source
            let range = parent.activeSearchRange
            let start = range?.location ?? -1
            let end = range.map(NSMaxRange) ?? -1
            if let offset = parent.targetOffset, offset != lastTarget {
                lastTarget = offset
                send("window.immersive.reveal(offset, start, end)", ["offset": offset, "start": start, "end": end])
                Task { @MainActor [weak self] in
                    guard let self, self.parent.targetOffset == offset else { return }
                    self.parent.targetOffset = nil
                }
                lastSearchRange = range
            } else {
                if parent.targetOffset == nil { lastTarget = nil }
                if lastSearchRange != range {
                    lastSearchRange = range
                    send("window.immersive.highlight(start, end)", ["start": start, "end": end])
                }
            }
        }

        private func documentStyleArguments() -> [String: Any] {
            parent.style.immersiveWebStyleArguments(
                dark: parent.dark,
                includesPlainBody: !parent.isLessonLab && !parent.isSingleListTable
            )
        }

        private func recordOpen(_ stage: String, detail: String = "", since: ContinuousClock.Instant? = nil) {
            guard let id = parent.lessonPlanOpenID else { return }
            LessonPlanOpenDiagnostics.record(id, file: parent.documentURL, stage: stage, detail: detail, since: since)
        }

        private func send(_ script: String, _ values: [String: Any], opening: Bool = false) {
            let started = ContinuousClock.now
            if opening, let id = parent.lessonPlanOpenID {
                openReportTimeout?.cancel()
                openReportTimeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    guard let self, self.webView != nil else { return }
                    self.recordOpen("WebKit 打开教案尚未返回", since: started)
                    LessonPlanOpenDiagnostics.exportAutomatically(id)
                }
            }
            webView?.callAsyncJavaScript(script, arguments: values, in: nil, in: .page) { [weak self] result in
                guard let self, self.webView != nil else { return }
                if opening { self.openReportTimeout?.cancel() }
                switch result {
                case .success where opening:
                    self.openedSource = true
                    if self.parent.isLessonLab {
                        TeachingClassStartDiagnostic.recordActive("13.WebView immersive.open 回调完成")
                    }
                    self.recordOpen("WebKit 打开教案完成", since: started)
                    if let id = self.parent.lessonPlanOpenID { LessonPlanOpenDiagnostics.exportAutomatically(id) }
                case .success:
                    break
                case .failure(let error):
                    let operation = String(script.prefix(while: { $0 != "(" }))
                    self.fail("WebKit 调用失败 · " + operation, error: error)
                }
            }
        }

        private func publishSource() {
            let diagStart = ImmersiveEditDiagnostics.uptimeMs()
            var snapshot = MarkdownEditorSource()
            // Freeze UTF-16 storage before bridging so a later keystroke cannot mutate the snapshot.
            let immutable = editableSource.copy() as! NSString
            snapshot.text = immutable as String
            lastPublished = snapshot
            parent.source = snapshot
            ImmersiveEditDiagnostics.shared.recordSwift(
                "swiftPublishSource", ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart, detail: "len=\(immutable.length)"
            )
        }

        private func fail(_ stage: String, error: Error? = nil) {
            guard webView != nil else { return }
            let detail = error.map(LessonPlanOpenDiagnostics.errorDetails) ?? ""
            if parent.isLessonLab {
                TeachingClassStartDiagnostic.recordActive("WebView 失败：\(stage)\(detail.isEmpty ? "" : "（\(detail)）")")
            }
            recordOpen(stage, detail: detail, since: pageStarted)
            if let id = parent.lessonPlanOpenID { LessonPlanOpenDiagnostics.exportAutomatically(id) }
            parent.commitBridge.commitPendingText()
            parent.onFailure()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any],
                  let kind = data["kind"] as? String else { return }
            if kind == "ready", !ready {
                timeout?.cancel()
                ready = true
                if parent.isLessonLab {
                    TeachingClassStartDiagnostic.recordActive("11b.WebView 收到 JS ready（lessonPlanSourceReady=\(parent.lessonPlanSourceReady)）")
                }
                recordOpen("WebKit 已就绪", since: pageStarted)
                parent.commitBridge.commitHandler = { [weak self] in self?.publishSource() }
                parent.commitBridge.readInsertionLine = { [weak self] in
                    guard let self, self.parent.isLessonLab, self.openedSource, let webView = self.webView else { return nil }
                    let line = try? await webView.evaluateJavaScript("window.immersive.lessonInsertionLine()")
                    return line as? Int
                }
                sync()
                return
            }
            guard didOpen, data["epoch"] as? Int == epoch else { return }
            if kind == "lessonInkEscape" {
                parent.onLessonInkEscape()
                return
            }
            if kind == "protectedH3TabBlocked" || kind == "protectedH3BackspaceBlocked" {
                parent.onProtectedH3EditBlocked?(kind == "protectedH3BackspaceBlocked")
                return
            }
            if kind == "protectedKPBackspaceBlocked" {
                parent.onProtectedKPDeleteBlocked?()
                return
            }
            if kind == "protectedEmptyState" {
                let isEmpty = data["isEmpty"] as? Bool ?? false
                let row = data["row"] as? Int ?? 0
                let nodeKind = data["nodeKind"] as? String ?? ""
                let enteredText = data["enteredText"] as? String ?? ""
                if isEmpty, row > 0, !enteredText.isEmpty {
                    pendingEmptyProtectedRow = (row: row, nodeKind: nodeKind, enteredText: enteredText)
                } else {
                    pendingEmptyProtectedRow = nil
                }
                return
            }
            if kind == "protectedEmptyBlocked" {
                let nodeKind = data["nodeKind"] as? String ?? "h3"
                let row = data["row"] as? Int ?? 0
                let enteredBody = data["enteredBody"] as? String ?? ""
                let enteredText = data["enteredText"] as? String ?? ""
                if row > 0, !enteredText.isEmpty {
                    pendingEmptyProtectedRow = (row: row, nodeKind: nodeKind, enteredText: enteredText)
                }
                let alertEpoch = epoch
                parent.onProtectedEmptyBlocked?(nodeKind, row, enteredBody) { [weak self] action in
                    guard let self, self.epoch == alertEpoch else { return }
                    if action == "restore" {
                        self.pendingEmptyProtectedRow = nil
                    }
                    self.send("window.immersive.resolveProtectedEmpty(action, epoch)",
                              ["action": action, "epoch": alertEpoch])
                }
                return
            }
            #if os(macOS)
            if kind == "menu" { showMenu(data, target: insertionTarget(from: data)) }
            if kind == "pasteImage", let target = insertionTarget(from: data) {
                _ = pasteNativeImage(target: target)
            }
            #else
            if kind == "pasteImage", let encoded = data["image"] as? String,
               let target = insertionTarget(from: data) {
                pasteMobileImage(encoded, target: target)
            }
            #endif
            if kind == "pasteImageText", let text = data["text"] as? String,
               let target = insertionTarget(from: data) {
                if !NodeMarkdownImageResourceManager.containsImageInsertion(text)
                    || allowsImageInsertion(at: target, with: text) {
                    insertAtTarget(text, image: false, target: target)
                }
            }
            if kind == "perfDiag" {
                ImmersiveEditDiagnostics.shared.recordJS(data)
                return
            }
            if kind == "protectedDiag" {
                let event = data["event"] as? String ?? "event"
                let detail = data["detail"] as? String ?? ""
                ImmersiveEditDiagnostics.shared.recordProtected(event: event, detail: detail)
                return
            }
            if kind == "hierarchyDiag", parent.isLessonLab {
                let event = data["event"] as? String ?? "tab"
                let line = data["line"] as? Int ?? 0
                let prefix = (data["prefix"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
                let docLen = data["docLen"] as? Int ?? editableSource.length
                let foldedBefore = data["foldedBefore"] as? Int ?? -1
                let foldedAfter = data["foldedAfter"] as? Int ?? -1
                let unfolded = data["unfolded"] as? Bool ?? false
                let gutter = data["gutter"] as? Int ?? -1
                let scrollTop = data["scrollTop"] as? Int ?? 0
                let reuseHit = data["reuseHit"] as? Bool ?? false
                let reuseBranch = data["reuseBranch"] as? String ?? "-"
                let reuseReason = data["reuseReason"] as? String ?? "-"
                let reuseMs = data["reuseMs"] as? Double ?? 0
                let reuseWin = data["reuseWin"] as? Int ?? 0
                let ensured = data["ensured"] as? Bool ?? false
                let treeLen = data["treeLen"] as? Int ?? 0
                let viewportTo = data["viewportTo"] as? Int ?? 0
                let previewMs = data["previewMs"] as? Double ?? 0
                let keptStale = data["keptStale"] as? Bool ?? false
                let detail = "line=\(line) prefix=\"\(prefix)\" docLen=\(docLen) folded=\(foldedBefore)->\(foldedAfter) unfold=\(unfolded ? 1 : 0) gutter=\(gutter) scroll=\(scrollTop) reuse=\(reuseHit ? "hit" : "miss")(\(reuseBranch):\(reuseReason),win=\(reuseWin),\(reuseMs)ms) ensured=\(ensured ? 1 : 0) tree=\(treeLen)/vp=\(viewportTo) preview=\(previewMs)ms stale=\(keptStale ? 1 : 0)"
                recordHierarchyDiagnostic(event: event, detail: detail)
                return
            }
            if kind == "sourceDiag", let reason = data["reason"] as? String {
                let docLen = data["docLen"] as? Int ?? editableSource.length
                let prevCount = data["prevCount"] as? Int ?? -1
                let curCount = data["curCount"] as? Int ?? -1
                let sel = (data["sel"] as? [Int] ?? []).map(String.init).joined(separator: ",")
                let detail = data["detail"] as? String ?? ""
                recordSourceDiagnostic(
                    reason: reason,
                    detail: "epoch=\(epoch) docLen=\(docLen) deco=\(prevCount)->\(curCount) sel=[\(sel)] \(detail)"
                )
                return
            }
            if kind == "clickTrace",
               let id = data["id"] as? Int,
               let before = data["before"] as? [Int], before.count == 5,
               let after = data["after"] as? [Int], after.count == 5 {
                let up = (data["up"] as? [Int] ?? []).prefix(5)
                let point = (data["point"] as? [Int] ?? []).prefix(2)
                let reveal = data["reveal"] as? Int ?? -1
                let transactions = (data["transactions"] as? [[String: Any]] ?? []).prefix(8).compactMap { entry -> String? in
                    guard let state = entry["state"] as? [Int], state.count == 5 else { return nil }
                    let event = (entry["event"] as? String ?? "").prefix(32)
                    return "\(event):\(entry["scroll"] as? Bool == true ? 1 : 0):\(state)"
                }.joined(separator: "|")
                TeachingDebugLogStore.append(
                    "epoch=\(epoch) click=\(id) length=\(editableSource.length) xy=\(Array(point)) modifiers=\(data["modifiers"] as? Int ?? 0) before=\(before) up=\(Array(up)) after=\(after) reveal=\(reveal) events=\(transactions)",
                    category: "Markdown.ImmersiveClick", force: true
                )
            }
            if kind == "scroll", let line = data["line"] as? Int {
                let next = Viewport(line: max(0, line), inset: data["inset"] as? Int ?? 0)
                if next != viewport {
                    viewport = next
                    viewportSaveTask?.cancel()
                    viewportSaveTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled else { return }
                        self?.saveViewport()
                    }
                }
                parent.onScroll(line)
            }
            if kind == "link", let text = data["url"] as? String, let url = URL(string: text),
               let scheme = url.scheme?.lowercased(),
               (["http", "https"].contains(scheme) && url.host != nil) || ["mailto", "tel"].contains(scheme) {
                #if os(macOS)
                NSWorkspace.shared.open(url)
                #else
                UIApplication.shared.open(url)
                #endif
            }
            if kind == "edit", let changes = data["changes"] as? [[Any]], !changes.isEmpty {
                let diagStart = ImmersiveEditDiagnostics.uptimeMs()
                var willPublish = false
                defer {
                    ImmersiveEditDiagnostics.shared.recordSwift(
                        "swiftEditMessage",
                        ms: ImmersiveEditDiagnostics.uptimeMs() - diagStart,
                        detail: "changes=\(changes.count) publish=\(willPublish ? 1 : 0)"
                    )
                }
                var edits: [(NSRange, String)] = []
                var previousEnd = 0
                for change in changes {
                    guard change.count == 3, let start = change[0] as? Int, let end = change[1] as? Int,
                          let text = change[2] as? String,
                          start >= previousEnd, end >= start, end <= editableSource.length else {
                        fail("WebKit 编辑偏移无效")
                        return
                    }
                    edits.append((NSRange(location: start, length: end - start), text))
                    previousEnd = end
                }
                for (range, replacement) in edits.reversed() {
                    if range.length > 0 {
                        let removed = editableSource.substring(with: range)
                        if removed.contains("![") || removed.localizedCaseInsensitiveContains("<img") {
                            parent.commitBridge.removedImmersiveImagePaths.formUnion(
                                NodeMarkdownImageResourceManager.imagePaths(in: removed, notebookFileURL: parent.documentURL)
                            )
                        }
                    }
                    if replacement.contains("![") || replacement.localizedCaseInsensitiveContains("<img") {
                        NodeMarkdownImageResourceManager.restoreMarkdownImages(in: replacement, documentURL: parent.documentURL)
                    }
                    editableSource.replaceCharacters(in: range, with: replacement)
                }
                textRevision += 1
                parent.commitBridge.markDirty()
                if parent.commitBridge.isOutlineVisible || parent.commitBridge.publishesChangesImmediately {
                    willPublish = true
                    parent.commitBridge.commitPendingText()
                }
            }
        }

        private func insertionTarget(from data: [String: Any]) -> InsertionTarget? {
            guard let token = data["token"] as? Int,
                  let from = data["from"] as? Int, let to = data["to"] as? Int,
                  from >= 0, to >= from, to <= editableSource.length else { return nil }
            latestInsertionToken = token
            return InsertionTarget(token: token, revision: textRevision, epoch: epoch, range: NSRange(location: from, length: to - from))
        }

        private func isCurrent(_ target: InsertionTarget) -> Bool {
            target.epoch == epoch && target.revision == textRevision && target.token == latestInsertionToken
        }

        private func allowsImageInsertion(at target: InsertionTarget, with pastedText: String? = nil) -> Bool {
            guard isCurrent(target) else { return false }
            return parent.imageInsertionPolicy?.allows(
                in: editableSource as String, replacing: target.range, with: pastedText
            ) ?? true
        }

        private func insertAtTarget(_ text: String, image: Bool, target: InsertionTarget) {
            guard isCurrent(target) else { return }
            let mainOnly = parent.imageInsertionPolicy != nil && NodeMarkdownImageResourceManager.containsImageInsertion(text)
            send("window.immersive.insertAtTarget(text, epoch, token, image, mainOnly)", [
                "text": text, "epoch": target.epoch, "token": target.token, "image": image, "mainOnly": mainOnly
            ])
        }

        #if os(iOS)
        private func pasteMobileImage(_ encoded: String, target: InsertionTarget) {
            guard allowsImageInsertion(at: target),
                  encoded.utf8.count <= 23 * 1024 * 1024,
                  let data = Data(base64Encoded: encoded),
                  let image = UIImage(data: data), let png = image.pngData() else { return }
            do {
                let token = try NodeMarkdownImageResourceManager.storeMobileMarkdownImage(png, documentURL: parent.documentURL)
                insertAtTarget(token, image: true, target: target)
            } catch {
                TeachingDebugLogStore.append("沉浸编辑图片保存失败：\(error.localizedDescription)", category: "Markdown.Image", force: true)
            }
        }
        #endif

        #if os(macOS)
        private func requestNativeImagePaste() -> Bool {
            guard ready, didOpen, NodeMarkdownImageAssetService.hasPastedImage() else { return false }
            if parent.lessonInk?.blocksEditing == true { return true }
            send("window.immersive.requestImagePaste()", [:])
            return true
        }

        private func pasteNativeImage(target: InsertionTarget) -> Bool {
            guard ready, didOpen, NodeMarkdownImageAssetService.hasPastedImage() else { return false }
            guard allowsImageInsertion(at: target) else { return true }
            guard let url = NodeMarkdownImageAssetService.pastedImageURL() else {
                NSSound.beep()
                return true
            }
            let temporary = NodeMarkdownImageAssetService.isTemporaryPastedImageURL(url)
            defer { if temporary { try? FileManager.default.removeItem(at: url) } }
            insertImage(url, target: target, alreadyValidated: true)
            return true
        }

        private func insertImage(_ url: URL, target: InsertionTarget, alreadyValidated: Bool = false) {
            guard alreadyValidated ? isCurrent(target) : allowsImageInsertion(at: target) else { return }
            guard let result = NodeMarkdownImageAssetService.insertMarkdownImage(
                selectedURL: url, markdownDirectoryURL: parent.documentURL.deletingLastPathComponent()
            ) else {
                NSSound.beep()
                return
            }
            insertAtTarget(result.htmlSnippet, image: true, target: target)
        }

        private func headingPackageRange(at lineNumber: Int) -> (startLine: Int, endLine: Int, text: String)? {
            let lines = (editableSource as String).components(separatedBy: "\n")
            guard !lines.isEmpty else { return nil }
            let targetIndex = max(0, min(lineNumber - 1, lines.count - 1))
            func headingLevel(_ line: String) -> Int? {
                var count = 0
                for ch in line {
                    if ch == "#" { count += 1 } else { break }
                }
                guard (1...6).contains(count) else { return nil }
                let idx = line.index(line.startIndex, offsetBy: count)
                return idx < line.endIndex && line[idx] == " " ? count : nil
            }
            var startIndex: Int?
            var level = 0
            for idx in stride(from: targetIndex, through: 0, by: -1) {
                if let lvl = headingLevel(lines[idx]) {
                    startIndex = idx
                    level = lvl
                    break
                }
            }
            guard let start = startIndex else { return nil }
            var end = lines.count - 1
            if start + 1 < lines.count {
                for idx in (start + 1)..<lines.count {
                    if let lvl = headingLevel(lines[idx]), lvl <= level {
                        end = idx - 1
                        break
                    }
                }
            }
            let text = lines[start...end].joined(separator: "\n")
            return (start + 1, end + 1, text)
        }

        private func performMenuAction(_ action: String, selectedText: String, lineNumber: Int, menuEpoch: Int, target: InsertionTarget?) {
            guard epoch == menuEpoch else { return }
            switch action {
            case "copy", "cut":
                guard !selectedText.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(selectedText, forType: .string)
                if action == "cut" {
                    send("window.immersive.insertFromHost(text, epoch, true)", ["text": "", "epoch": epoch])
                }
            case "paste":
                guard let target else { return }
                if !pasteNativeImage(target: target), let text = NSPasteboard.general.string(forType: .string),
                   !NodeMarkdownImageResourceManager.containsImageInsertion(text) || allowsImageInsertion(at: target, with: text) {
                    insertAtTarget(text, image: false, target: target)
                }
            case "packageCut":
                guard let pkg = headingPackageRange(at: lineNumber) else { return }
                Self.lessonPackageClipboard = pkg.text
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pkg.text, forType: .string)
                send("window.immersive.replaceLinesFromHost(startLine, endLine, text, epoch)",
                     ["startLine": pkg.startLine, "endLine": pkg.endLine, "text": "", "epoch": epoch])
            case "packagePaste":
                guard let text = Self.lessonPackageClipboard, !text.isEmpty else { return }
                send("window.immersive.insertLinesAfterFromHost(line, text, epoch)",
                     ["line": lineNumber, "text": text, "epoch": epoch])
            case "packageDelete":
                guard let pkg = headingPackageRange(at: lineNumber) else { return }
                if pkg.text.hasPrefix("### "), let request = parent.onRequestPackageDelete {
                    parent.commitBridge.commitPendingText()
                    if request(pkg.startLine) { return }
                }
                send("window.immersive.replaceLinesFromHost(startLine, endLine, text, epoch)",
                     ["startLine": pkg.startLine, "endLine": pkg.endLine, "text": "", "epoch": epoch])
            case "kp0", "kp1", "kp2", "kp3", "kp4", "kpClear":
                let level = action == "kpClear" ? -1 : (Int(String(action.dropFirst(2))) ?? -1)
                send("window.immersive.setKnowledgePoint(level, epoch, useMenu)",
                     ["level": level, "epoch": epoch, "useMenu": true])
            case "motherDelete":
                guard let target, isCurrent(target) else { return }
                parent.onRequestMotherDeleteLine?(lineNumber)
            case "image":
                guard let target, allowsImageInsertion(at: target) else { return }
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.image]
                panel.allowsMultipleSelection = false
                panel.canChooseDirectories = false
                let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
                    guard let self, self.epoch == menuEpoch, response == .OK, let url = panel.url else { return }
                    self.insertImage(url, target: target)
                }
                if let window = webView?.window {
                    panel.beginSheetModal(for: window, completionHandler: completion)
                } else {
                    panel.begin(completionHandler: completion)
                }
            case "drawingBoard":
                guard let target, allowsImageInsertion(at: target) else { return }
                drawingBoardWindow = NodeMarkdownDrawingBoardWindow { [weak self] url in
                    guard let self else { return }
                    self.drawingBoardWindow = nil
                    guard self.epoch == menuEpoch, let url else { return }
                    self.insertImage(url, target: target)
                }
                drawingBoardWindow?.present()
            default:
                break
            }
        }

        private func showMenu(_ data: [String: Any], target: InsertionTarget?) {
            guard let webView, let window = webView.window,
                  let x = data["x"] as? Double, let y = data["y"] as? Double,
                  let selectedText = data["text"] as? String else { return }
            let copyText = data["copyText"] as? String ?? selectedText
            let lineNumber = data["line"] as? Int ?? 1
            let menu = NSMenu()
            menu.autoenablesItems = false
            let menuEpoch = epoch
            var targets: [ImmersiveMenuAction] = []
            func addItem(_ title: String, action: String, enabled: Bool) {
                let menuAction = ImmersiveMenuAction { [weak self] in
                    self?.performMenuAction(action, selectedText: action == "copy" ? copyText : selectedText,
                                            lineNumber: action == "motherDelete" ? (data["motherLine"] as? Int ?? 0) : lineNumber,
                                            menuEpoch: menuEpoch, target: target)
                }
                let item = NSMenuItem(title: title, action: #selector(ImmersiveMenuAction.invoke), keyEquivalent: "")
                item.target = menuAction
                item.isEnabled = enabled
                menu.addItem(item)
                targets.append(menuAction)
            }
            addItem("复制", action: "copy", enabled: !copyText.isEmpty)
            addItem("剪切", action: "cut", enabled: !selectedText.isEmpty)
            addItem("粘贴", action: "paste", enabled: true)
            let canInsertImage = target.map { insertion in
                parent.imageInsertionPolicy?.document?.permitsImageInsertion(
                    in: editableSource as String, replacing: insertion.range
                ) ?? (parent.imageInsertionPolicy == nil)
            } ?? false
            if parent.isLessonLab {
                let kpParentItem = NSMenuItem(title: "知识点级别", action: nil, keyEquivalent: "")
                let kpSubmenu = NSMenu(title: "知识点级别")
                kpSubmenu.autoenablesItems = false
                let kpLabels = ["0 级 · 哲学", "1 级 · 公理", "2 级 · 模型", "3 级 · 子模型", "4 级 · 碎片"]
                for idx in 0...4 {
                    let menuAction = ImmersiveMenuAction { [weak self] in
                        self?.performMenuAction("kp\(idx)", selectedText: selectedText, lineNumber: lineNumber,
                                                menuEpoch: menuEpoch, target: target)
                    }
                    let item = NSMenuItem(title: kpLabels[idx], action: #selector(ImmersiveMenuAction.invoke), keyEquivalent: "")
                    item.target = menuAction
                    item.isEnabled = true
                    kpSubmenu.addItem(item)
                    targets.append(menuAction)
                }
                kpSubmenu.addItem(.separator())
                let clearAction = ImmersiveMenuAction { [weak self] in
                    self?.performMenuAction("kpClear", selectedText: selectedText, lineNumber: lineNumber,
                                            menuEpoch: menuEpoch, target: target)
                }
                let clearItem = NSMenuItem(title: "清除标记", action: #selector(ImmersiveMenuAction.invoke), keyEquivalent: "")
                clearItem.target = clearAction
                clearItem.isEnabled = true
                kpSubmenu.addItem(clearItem)
                targets.append(clearAction)
                kpParentItem.submenu = kpSubmenu
                menu.addItem(.separator())
                menu.addItem(kpParentItem)

                let pkg = headingPackageRange(at: lineNumber)
                menu.addItem(.separator())
                addItem("包剪切", action: "packageCut", enabled: pkg != nil)
                addItem("包粘贴", action: "packagePaste", enabled: !(Self.lessonPackageClipboard ?? "").isEmpty)
                addItem("包删除", action: "packageDelete", enabled: pkg != nil)
                if parent.onRequestMotherDeleteLine != nil, let motherLine = data["motherLine"] as? Int,
                   (try? parent.imageInsertionPolicy?.document?.linkedSource(
                       atH3EditorLine: motherLine, in: editableSource as String
                   )) != nil {
                    addItem("母本删除", action: "motherDelete", enabled: true)
                }
                menu.addItem(.separator())
                addItem("插入图片", action: "image", enabled: canInsertImage)
                addItem("打开画板", action: "drawingBoard", enabled: canInsertImage)
            } else {
                addItem("插入图片", action: "image", enabled: canInsertImage)
            }
            let location = NSPoint(x: x, y: webView.isFlipped ? y : webView.bounds.height - y)
            guard webView.bounds.contains(location), window.isVisible else { return }
            _ = withExtendedLifetime(targets) {
                menu.popUp(positioning: nil, at: location, in: webView)
            }
        }
        #endif

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.targetFrame?.isMainFrame == true && action.request.url == indexURL ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            if parent.isLessonLab {
                TeachingClassStartDiagnostic.recordActive("11a-3.WebView didStartProvisionalNavigation")
            }
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if parent.isLessonLab {
                TeachingClassStartDiagnostic.recordActive("11a-4.WebView didCommit")
            }
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if parent.isLessonLab {
                TeachingClassStartDiagnostic.recordActive("11a-5.WebView didFinish")
            }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            recordSourceDiagnostic(reason: "webkitTerminate", detail: "epoch=\(epoch) openedSource=\(openedSource)")
            fail(openedSource ? "WebKit 已打开后进程退出" : "WebKit 尚未打开时进程退出")
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            recordSourceDiagnostic(reason: "provisionalNavFail", detail: error.localizedDescription)
            fail("WebKit 导航未启动", error: error)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            recordSourceDiagnostic(reason: "navFail", detail: error.localizedDescription)
            fail("WebKit 导航失败", error: error)
        }

        private func recordHierarchyDiagnostic(event: String, detail: String) {
            ImmersiveEditDiagnostics.shared.recordHierarchy(event: event, detail: detail)
        }

        private func recordSourceDiagnostic(reason: String, detail: String) {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let ts = formatter.string(from: Date())
            let line = "- [日志] [\(ts)] reason=\(reason) epoch=\(epoch) docLen=\(editableSource.length) \(detail)\n"
            TeachingDebugLogStore.append("[日志] \(reason) \(detail)", category: "日志·编辑器", force: false)
            Task.detached(priority: .utility) {
                MarkdownLocalImageLoader.appendRuntimeLog(line)
            }
        }
    }
}

#if os(macOS)
private final class ImmersiveMenuAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}
#endif

final class MarkdownLocalImageLoader: NSObject, WKURLSchemeHandler {
    private let directory: URL
    private let compressesForExport: Bool
    private let capturesExportImages: Bool
    private(set) var exportImageDataURLs: [String: String] = [:]
    private(set) var exportJPEGs: [String: Data] = [:]
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]

    private let sharedImages: URL?
    private let lessonPlanRoot: URL?
    private let labRoot: URL?

    convenience init(documentURL: URL) {
        self.init(directory: documentURL.deletingLastPathComponent())
    }

    init(directory: URL, compressesForExport: Bool = false, capturesExportImages: Bool = false) {
        self.directory = directory
        self.compressesForExport = compressesForExport
        self.capturesExportImages = capturesExportImages
        let lab = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("李知本·授课/Markdown试验", isDirectory: true).standardizedFileURL
        let isLab = lab.map { directory.standardizedFileURL.path.hasPrefix($0.path + "/") } ?? false
        labRoot = isLab ? lab : nil
        let workspace = isLab ? nil : try? ArchiveStorage.ensureWorkspace()
        let system = workspace?.appendingPathComponent(ArchiveStorage.systemFolderName, isDirectory: true)
        sharedImages = system?.appendingPathComponent("Markdown图片", isDirectory: true)
        if let workspace, directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(
            with: workspace.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        ) {
            lessonPlanRoot = system?.appendingPathComponent(ArchiveStorage.teachingPlanFolderName, isDirectory: true)
        } else {
            lessonPlanRoot = nil
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let request = urlSchemeTask.request.url, request.host == "relative",
              let path = URLComponents(url: request, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let directory = self.directory
        let sharedImages = self.sharedImages
        let labRoot = self.labRoot
        let lessonPlanRoot = self.lessonPlanRoot
        let compressesForExport = self.compressesForExport
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        requests[key] = Task { @MainActor [weak self] in
            let (payload, exportJPEG) = await Task.detached(priority: .utility) { () -> ((Data, String)?, Data?) in
                let image = Self.readImage(
                    rawPath: path,
                    path: path.removingPercentEncoding ?? path, directory: directory,
                    allowedRoots: [sharedImages, labRoot].compactMap { $0 },
                    lessonPlanRoot: lessonPlanRoot
                )
                guard compressesForExport, let image else { return (image, nil) }
                let deliveryImage = Self.compactExportImage(image)
                return (deliveryImage, Self.nativeExportJPEG(for: deliveryImage))
            }.value
            guard !Task.isCancelled, let self, self.requests.removeValue(forKey: key) != nil else { return }
            guard let (data, type) = payload else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            if self.capturesExportImages {
                self.exportImageDataURLs[request.absoluteString] = "data:\(type);base64,\(data.base64EncodedString())"
            }
            if let exportJPEG { self.exportJPEGs[request.absoluteString] = exportJPEG }
            urlSchemeTask.didReceive(URLResponse(url: request, mimeType: type,
                                               expectedContentLength: data.count, textEncodingName: nil))
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        }
    }

    private nonisolated static func nativeExportJPEG(for image: (Data, String)) -> Data? {
        // Keep transparent images on the Web renderer so their compositing stays intact.
        guard image.1 == "image/jpeg",
              let source = CGImageSourceCreateWithData(image.0 as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard (properties?[kCGImagePropertyOrientation] as? Int ?? 1) == 1 else { return nil }
        if image.0.count <= 20_480 { return image.0 }
        return NodeMarkdownJPEGCompression.encode(source, maxPixel: 640, maxBytes: 20_480) ?? image.0
    }

    private nonisolated static func compactExportImage(_ image: (Data, String)) -> (Data, String) {
        let (data, mime) = image
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return image }
        let maximumEdge = 896
        guard max(width, height) > maximumEdge || data.count > 36_000 else { return image }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumEdge
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return image }
        let preservesAlpha = [.premultipliedLast, .premultipliedFirst, .last, .first, .alphaOnly].contains(thumbnail.alphaInfo)
        let type: UTType = preservesAlpha ? .png : .jpeg
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            return image
        }
        CGImageDestinationAddImage(destination, thumbnail, preservesAlpha ? nil : [
            kCGImageDestinationLossyCompressionQuality: 0.58
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              output.length < data.count || max(width, height) > maximumEdge else { return image }
        return (output as Data, type.preferredMIMEType ?? mime)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(urlSchemeTask as AnyObject))?.cancel()
    }

    nonisolated(unsafe) static let lessonPictureCache: NSCache<NSString, NSURL> = {
        let cache = NSCache<NSString, NSURL>()
        cache.countLimit = 256
        return cache
    }()

    nonisolated static func readImage(
        rawPath: String? = nil,
        path: String,
        directory: URL,
        allowedRoots: [URL],
        lessonPlanRoot: URL?
    ) -> (Data, String)? {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let isAbsolute = NSString(string: path).isAbsolutePath
        let candidate = isAbsolute ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)
        var url = candidate.resolvingSymlinksInPath().standardizedFileURL
        let lessonComponents = lessonPlanRoot?.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        func isAllowedLessonPicture(_ target: URL) -> Bool {
            lessonComponents.map { components in
                target.pathComponents.starts(with: components)
                    && target.pathComponents.dropFirst(components.count).dropLast().contains {
                        $0.caseInsensitiveCompare("Pic") == .orderedSame
                    }
            } ?? false
        }
        if !isAbsolute, !FileManager.default.fileExists(atPath: url.path) {
            let parts = path.split(separator: "/")
            if let sharedIdx = parts.lastIndex(of: "Markdown图片"), sharedIdx + 1 < parts.count {
                let relativeInShared = parts[(sharedIdx + 1)...].joined(separator: "/")
                for allowed in allowedRoots where allowed.lastPathComponent == "Markdown图片" {
                    let resolved = allowed.appendingPathComponent(relativeInShared).resolvingSymlinksInPath().standardizedFileURL
                    if FileManager.default.fileExists(atPath: resolved.path) {
                        url = resolved
                        break
                    }
                }
            }
        }
        if !isAbsolute, let lessonPlanRoot, !FileManager.default.fileExists(atPath: url.path),
           path.split(separator: "/").dropLast().contains(where: { $0.caseInsensitiveCompare("Pic") == .orderedSame }) {
            let cacheKey = "\(lessonPlanRoot.path)|\(path)" as NSString
            if let cached = lessonPictureCache.object(forKey: cacheKey) as URL?,
               FileManager.default.fileExists(atPath: cached.path) {
                url = cached
            } else if let folders = try? FileManager.default.contentsOfDirectory(
                at: lessonPlanRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            ) {
                for folder in folders {
                    guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let resolved = folder.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
                    if isAllowedLessonPicture(resolved), FileManager.default.fileExists(atPath: resolved.path) {
                        lessonPictureCache.setObject(resolved as NSURL, forKey: cacheKey)
                        url = resolved
                        break
                    }
                }
            }
        }
        let isInAllowedRoot = ([root] + allowedRoots).contains {
            url.pathComponents.starts(with: $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
        }
        let isLessonPicture = isAllowedLessonPicture(url)
        func reportFailure(_ reason: String) {
            let exists = FileManager.default.fileExists(atPath: url.path)
            let rootsText = allowedRoots.map(\.path).joined(separator: ", ")
            let report = """
            # 诊断·图片

            - 失败原因: \(reason)
            - Loader directory: `\(directory.path)`
            - 规范化 root: `\(root.path)`
            - 原始 path: `\(rawPath ?? path)`
            - 解码后 path: `\(path)`
            - 拼接最终 url: `\(url.path)`
            - 文件存在: \(exists ? "是" : "否")
            - isInAllowedRoot: \(isInAllowedRoot ? "是" : "否")
            - isLessonPicture: \(isLessonPicture ? "是" : "否")
            - lessonPlanRoot: `\(lessonPlanRoot?.path ?? "nil")`
            - allowedRoots: `\(rootsText.isEmpty ? "空" : rootsText)`
            """
            Self.writeFailureReport(report)
        }
        guard isInAllowedRoot || isLessonPicture else {
            reportFailure("路径未通过允许目录校验")
            return nil
        }
        let didAccess = directory.startAccessingSecurityScopedResource()
        defer { if didAccess { directory.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, size <= 32 * 1024 * 1024 else {
            reportFailure("文件不存在、非常规文件或超过 32MB")
            return nil
        }
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              type != .svg, let mime = type.preferredMIMEType else {
            reportFailure("图片扩展名或 UTType 不受支持: \(url.pathExtension)")
            return nil
        }
        guard let data = try? Data(contentsOf: url), data.count <= 32 * 1024 * 1024 else {
            reportFailure("Data(contentsOf:) 读取失败")
            return nil
        }
        return (data, mime)
    }

    private nonisolated static let runtimeLogLock = NSLock()

    nonisolated static func appendRuntimeLog(_ entry: String) {
        runtimeLogLock.withLock {
            let header = "# 运行日志\n\n"
            let targetURL: URL?
            if let workspace = try? ArchiveStorage.ensureWorkspace() {
                targetURL = workspace.appendingPathComponent("日志.md")
            } else if let fallback = try? FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            ).appendingPathComponent("ATeaching", isDirectory: true) {
                try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
                targetURL = fallback.appendingPathComponent("日志.md")
            } else {
                targetURL = nil
            }
            guard let url = targetURL else { return }
            var content = (try? String(contentsOf: url, encoding: .utf8)) ?? header
            if !content.hasPrefix(header) { content = header }
            content.append(entry)
            if content.utf8.count > 64 * 1024 {
                content = header + String(content.suffix(32 * 1024))
            }
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private nonisolated static func writeFailureReport(_ report: String) {
        appendRuntimeLog("- [日志] \(report.replacingOccurrences(of: "\n", with: " "))\n")
    }
}

nonisolated enum TeachingRuntimeLog {
    static func record(_ message: String, category: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ts = formatter.string(from: Date())
        let clean = message.replacingOccurrences(of: "\n", with: " ")
        let entry = "- [日志] [\(ts)] [\(category)] \(clean)\n"
        Task.detached(priority: .utility) {
            MarkdownLocalImageLoader.appendRuntimeLog(entry)
        }
    }
}


extension MarkdownDocumentStyle {
    func immersiveWebStyleArguments(dark: Bool, includesPlainBody: Bool = true) -> [String: Any] {
        var properties = webLayoutProperties
        if includesPlainBody {
            Self.applyImmersiveRoleStyle(plainBody, for: "plain-body", properties: &properties)
        } else {
            properties = properties.filter { !$0.key.hasPrefix("--layout-13-") }
        }
        Self.applyImmersiveRoleStyle(body, for: "body", properties: &properties)
        for (index, role) in MarkdownStyleRole.bodyLevels.enumerated().dropFirst() {
            Self.applyImmersiveRoleStyle(style(for: role), for: "body\(index + 1)", properties: &properties)
        }
        Self.applyImmersiveRoleStyle(comment, for: "comment", properties: &properties)
        for level in 1...6 {
            Self.applyImmersiveRoleStyle(headingStyle(level: level), for: "h\(level)", properties: &properties)
        }
        return [
            "properties": properties,
            "dark": dark,
            "lineNumbers": immersiveShowsLineNumbers,
            "prefixes": displayedLevelPrefixes
        ]
    }

    private static func applyImmersiveRoleStyle(_ role: MarkdownRoleStyle, for name: String, properties: inout [String: String]) {
        properties["--\(name)-font"] = markdownWebCSSFontFamily(role.fontName)
        properties["--\(name)-size"] = "\(role.fontSize)px"
        guard role.semanticColor != .adaptiveBlackWhite,
              let components = role.renderedColor.cgColor?.components else { return }
        let rgb = components.count >= 3 ? Array(components.prefix(3)) : Array(repeating: components.first ?? 0, count: 3)
        properties["--\(name)-color"] = "rgb(\(rgb.map { String(Int((min(1, max(0, $0)) * 255).rounded())) }.joined(separator: ",")))"
    }
}
