import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

nonisolated fileprivate struct FrequentDocumentSnapshotItem: Codable, Hashable, Identifiable, Sendable {
    let relativePath: String
    var absolutePath: String? = nil
    let metaType: String?
    var bookmark: Data? = nil

    private enum CodingKeys: String, CodingKey {
        case relativePath, metaType, bookmark
    }

    var id: String { relativePath }
    var url: URL { URL(fileURLWithPath: absolutePath ?? relativePath) }
}

nonisolated enum FrequentDocumentUsage {
    static let prefix = "frequent-document."
    private static let pinnedKey = "frequent-document.pinned-paths"
    private static let snapshotKey = "frequent-document.snapshot"
    private static let movedPathsKey = "frequent-document.moved-paths"
    private static let cachedCountsKey = "frequent-document.cached-device-counts"
    private static let recordingQueue = DispatchQueue(label: "Han.ATeaching.frequent-document", qos: .utility)
    static let snapshotDidChange = Notification.Name("frequent-document.snapshot-did-change")

    static func record(_ url: URL) {
        recordingQueue.async { recordInBackground(url) }
    }

    private static func recordInBackground(_ url: URL) {
        guard let root = try? ArchiveStorage.ensureWorkspace() else { return }
        let studentNames = loadStudentNames()
        guard let document = eligibleDocument(url, in: root, studentNames: studentNames) else { return }
        let relative = document.relativePath
        let defaults = UserDefaults.standard
        let device = defaults.string(forKey: "frequentDeviceID") ?? UUID().uuidString
        defaults.set(device, forKey: "frequentDeviceID")
        let key = prefix + device
        let cloud = NSUbiquitousKeyValueStore.default
        var counts = cloud.dictionary(forKey: key) ?? [:]
        for (path, value) in defaults.dictionary(forKey: key) ?? [:] {
            counts[path] = max((counts[path] as? NSNumber)?.intValue ?? 0, (value as? NSNumber)?.intValue ?? 0)
        }
        counts[relative] = ((counts[relative] as? NSNumber)?.intValue ?? 0) + 1
        defaults.set(counts, forKey: key)
        cloud.set(counts, forKey: key)
        cloud.synchronize()
        persistSnapshot(workspaceRoot: root, studentNames: studentNames)
    }

    static func ranked() -> [(path: String, count: Int)] {
        var totals: [String: Int] = [:]
        var records = NSUbiquitousKeyValueStore.default.dictionaryRepresentation
        if let device = UserDefaults.standard.string(forKey: "frequentDeviceID") {
            let key = prefix + device
            var counts = records[key] as? [String: Any] ?? [:]
            for (path, value) in UserDefaults.standard.dictionary(forKey: key) ?? [:] {
                counts[path] = max((counts[path] as? NSNumber)?.intValue ?? 0, (value as? NSNumber)?.intValue ?? 0)
            }
            records[key] = counts
        }
        // 每台设备计数只增不减；云端暂时缺项不撤销已收到的历史。
        var cached = UserDefaults.standard.dictionary(forKey: cachedCountsKey) ?? [:]
        for (key, value) in records where key.hasPrefix(prefix) {
            guard UUID(uuidString: String(key.dropFirst(prefix.count))) != nil,
                  let counts = value as? [String: Any] else { continue }
            var merged = cached[key] as? [String: Int] ?? [:]
            for (path, count) in counts {
                merged[path] = max(merged[path] ?? 0, (count as? NSNumber)?.intValue ?? 0)
            }
            cached[key] = merged
        }
        UserDefaults.standard.set(cached, forKey: cachedCountsKey)
        for value in cached.values {
            guard let counts = value as? [String: Int] else { continue }
            for (path, count) in counts { totals[path, default: 0] += count }
        }
        return totals.map { (path: $0.key, count: $0.value) }.sorted {
            $0.count == $1.count ? $0.path < $1.path : $0.count > $1.count
        }
    }

    static func pinnedPaths() -> [String] {
        UserDefaults.standard.stringArray(forKey: pinnedKey) ?? []
    }

    static func pinnedDocumentURLs() -> [(title: String, url: URL)] {
        let pinned = pinnedPaths()
        guard !pinned.isEmpty, let root = try? ArchiveStorage.ensureWorkspace() else { return [] }
        let archiveRoot = root.appendingPathComponent(ArchiveStorage.archiveFolderName, isDirectory: true)
        let snapshotByPath = Dictionary(
            uniqueKeysWithValues: loadSnapshot().map { ($0.relativePath, $0) }
        )
        let fm = FileManager.default
        return pinned.compactMap { relativePath in
            let storedURL = root.appendingPathComponent(relativePath)
            let recorded = snapshotByPath[relativePath]?.absolutePath.map { URL(fileURLWithPath: $0) } ?? storedURL
            let url = preferredArchiveURL(recorded)
            guard !ArchiveStorage.isStudentArchiveItem(storedURL, archiveRoot: archiveRoot),
                  !ArchiveStorage.isStudentArchiveItem(url, archiveRoot: archiveRoot),
                  fm.fileExists(atPath: url.path) else { return nil }
            let title = TeachingMarkdownFileName.stem(url)
            return (title: title.isEmpty ? url.lastPathComponent : title, url: url)
        }
    }

    static func setPinnedPaths(_ paths: [String]) {
        UserDefaults.standard.set(paths, forKey: pinnedKey)
    }

    private static func loadSnapshot() -> [FrequentDocumentSnapshotItem] {
        guard let data = UserDefaults.standard.data(forKey: snapshotKey) else { return [] }
        return (try? JSONDecoder().decode([FrequentDocumentSnapshotItem].self, from: data)) ?? []
    }

    fileprivate static func refreshSnapshot(
        timing: FrequentDocumentTiming? = nil
    ) throws -> [FrequentDocumentSnapshotItem] {
        let requested = ContinuousClock.now
        return try recordingQueue.sync {
            let started = ContinuousClock.now
            timing?.queueWait = requested.duration(to: started)
            let root = try ArchiveStorage.ensureWorkspace()
            timing?.workspace = started.duration(to: .now)
            timing?.workspaceURL = root
            return persistSnapshot(workspaceRoot: root, notify: false, timing: timing)
        }
    }

    static func exportTiming(requested: ContinuousClock.Instant) throws -> URL {
        let timing = FrequentDocumentTiming()
        let items = try refreshSnapshot(timing: timing)
        return try timing.export(total: requested.duration(to: .now), availableCount: items.count)
    }

    fileprivate static func resolve(_ item: FrequentDocumentSnapshotItem) -> FrequentDocumentSnapshotItem? {
        guard let root = try? ArchiveStorage.ensureWorkspace() else { return nil }
        return resolved(item, in: root, studentNames: loadStudentNames())
    }

    static func fileDidMove(from source: URL, to destination: URL) {
        recordingQueue.async {
            guard let root = try? ArchiveStorage.ensureWorkspace() else { return }
            let studentNames = loadStudentNames()
            let sourcePath = source.standardizedFileURL.path
            var changed = false
            let items = loadSnapshot().map { item in
                let oldURL = root.appendingPathComponent(item.relativePath)
                let oldPath = oldURL.standardizedFileURL.path
                guard oldPath == sourcePath || oldPath.hasPrefix(sourcePath + "/") else { return item }
                let suffix = oldPath.dropFirst(sourcePath.count).drop(while: { $0 == "/" })
                let movedURL = suffix.isEmpty ? destination : destination.appendingPathComponent(String(suffix))
                guard let next = makeItem(movedURL, in: root, studentNames: studentNames) else { return item }
                recordMove(from: item.relativePath, to: next.relativePath)
                changed = true
                return next
            }
            if changed { storeSnapshot(items) }
            persistSnapshot(workspaceRoot: root, studentNames: studentNames)
        }
    }

    private static func recordMove(from oldPath: String, to newPath: String) {
        guard oldPath != newPath else { return }
        let defaults = UserDefaults.standard
        var moves = defaults.dictionary(forKey: movedPathsKey) as? [String: String] ?? [:]
        moves = moves.mapValues { $0 == oldPath ? newPath : $0 }
        moves.removeValue(forKey: newPath)
        moves[oldPath] = newPath
        defaults.set(moves, forKey: movedPathsKey)

        var seen = Set<String>()
        setPinnedPaths(pinnedPaths().map { $0 == oldPath ? newPath : $0 }.filter { seen.insert($0).inserted })
    }

    private static func makeItem(
        _ url: URL, in root: URL, studentNames: Set<String>,
        bookmark: Data? = nil, timing: FrequentDocumentTiming? = nil
    ) -> FrequentDocumentSnapshotItem? {
        guard let document = eligibleDocument(url, in: root, studentNames: studentNames, timing: timing) else { return nil }
        let started = ContinuousClock.now
        let bookmarkData = bookmark ?? (try? url.bookmarkData())
        timing?.bookmarkCreation += started.duration(to: .now)
        return FrequentDocumentSnapshotItem(
            relativePath: document.relativePath, absolutePath: url.standardizedFileURL.path,
            metaType: document.metaType,
            bookmark: bookmarkData
        )
    }

    private static func resolved(
        _ item: FrequentDocumentSnapshotItem,
        in root: URL,
        studentNames: Set<String>,
        timing: FrequentDocumentTiming? = nil
    ) -> FrequentDocumentSnapshotItem? {
        if let bookmark = item.bookmark {
            var stale = false
            let started = ContinuousClock.now
            let resolvedURL = try? URL(resolvingBookmarkData: bookmark, options: .withoutUI, bookmarkDataIsStale: &stale)
            timing?.bookmarks += started.duration(to: .now)
            guard let url = resolvedURL else { return nil }
            let preferred = preferredArchiveURL(url)
            return makeItem(preferred, in: root, studentNames: studentNames,
                            bookmark: stale || preferred != url ? nil : bookmark, timing: timing)
        }
        // Old snapshots contain an absolute path from the recording device. Rebuild it locally.
        return makeItem(preferredArchiveURL(root.appendingPathComponent(item.relativePath)), in: root, studentNames: studentNames, timing: timing)
    }

    private static func preferredArchiveURL(_ url: URL) -> URL {
        guard url.pathExtension.lowercased() == "csv" else { return url }
        let candidate = TeachingMarkdownFileName.replacingSuffix(of: url, with: .table)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : url
    }

    private static func storeSnapshot(_ items: [FrequentDocumentSnapshotItem]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: snapshotKey)
    }

    @discardableResult
    private static func persistSnapshot(
        workspaceRoot: URL,
        studentNames: Set<String>? = nil,
        notify: Bool = true,
        timing: FrequentDocumentTiming? = nil
    ) -> [FrequentDocumentSnapshotItem] {
        var present: [FrequentDocumentSnapshotItem] = []
        var missing: [FrequentDocumentSnapshotItem] = []
        let readStarted = ContinuousClock.now
        let previous = loadSnapshot()
        timing?.snapshotRead = readStarted.duration(to: .now)
        timing?.previousCount = previous.count
        let studentNames = studentNames ?? loadStudentNames(timing: timing)
        let verificationStarted = ContinuousClock.now
        for item in previous {
            if let next = resolved(item, in: workspaceRoot, studentNames: studentNames, timing: timing) {
                if item.relativePath != next.relativePath { timing?.movedCount += 1 }
                let moveStarted = ContinuousClock.now
                recordMove(from: item.relativePath, to: next.relativePath)
                timing?.moveRecords += moveStarted.duration(to: .now)
                present.append(next)
            } else {
                missing.append(item)
            }
        }

        timing?.snapshotVerification = verificationStarted.duration(to: .now)
        timing?.missingCount = missing.count

        let rankStarted = ContinuousClock.now
        let moves = UserDefaults.standard.dictionary(forKey: movedPathsKey) as? [String: String] ?? [:]
        var totals: [String: Int] = [:]
        for item in ranked() {
            totals[moves[item.path] ?? item.path, default: 0] += item.count
        }
        timing?.ranking = rankStarted.duration(to: .now)
        let remainingStarted = ContinuousClock.now
        var byPath = Dictionary(present.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for path in totals.keys where byPath[path] == nil {
            byPath[path] = makeItem(workspaceRoot.appendingPathComponent(path), in: workspaceRoot, studentNames: studentNames)
        }
        timing?.remainingPaths = remainingStarted.duration(to: .now)
        let saveStarted = ContinuousClock.now
        present = byPath.values.sorted {
            let lhs = totals[$0.id, default: 0]
            let rhs = totals[$1.id, default: 0]
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
        storeSnapshot(present + missing.filter { byPath[$0.id] == nil })
        timing?.sortAndSave = saveStarted.duration(to: .now)
        if notify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: snapshotDidChange, object: nil)
            }
        }
        return present
    }

    private static func loadStudentNames(timing: FrequentDocumentTiming? = nil) -> Set<String> {
        let started = ContinuousClock.now
        let names = Set(((try? TeachingStudentSettingsStore.loadStudents()) ?? []).map(\.name))
        timing?.studentLists += started.duration(to: .now)
        return names
    }

    private static func eligibleDocument(
        _ url: URL, in root: URL, studentNames: Set<String>, timing: FrequentDocumentTiming? = nil
    ) -> (relativePath: String, metaType: String?)? {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath + "/") else { return nil }

        let relative = String(path.dropFirst(rootPath.count + 1))
        let components = relative.split(separator: "/")
        guard components.count >= 2,
              components[0] == ArchiveStorage.archiveFolderName,
              !(components.count >= 3 && studentNames.contains(String(components[1]))) else { return nil }
        let archiveRoot = root.appendingPathComponent(ArchiveStorage.archiveFolderName, isDirectory: true)
        guard !ArchiveStorage.isStudentArchiveItem(url, archiveRoot: archiveRoot) else { return nil }

        let name = url.lastPathComponent
        let excludedPrefixes = ["随堂笔记_", "学生信息_", "上课信息_"]
        guard !excludedPrefixes.contains(where: name.hasPrefix),
              !(name.hasPrefix("教案_") && name.contains("_完成情况_")) else { return nil }

        let existenceStarted = ContinuousClock.now
        let exists = FileManager.default.fileExists(atPath: path)
        timing?.fileExistence += existenceStarted.duration(to: .now)
        guard exists else { return nil }

        switch url.pathExtension.lowercased() {
        case "md":
            return (relative, TeachingMarkdownFileName.isKind(url, .table) ? readMetaType(url, timing: timing) : nil)
        case "nodemarkdown", "nmd":
            return (relative, nil)
        case "csv":
            guard let type = readMetaType(url, timing: timing),
                  ["singlelist", "autosinglelist", "checklist", "nodemarkdown", "nodesmarkdown", "lessonplan"]
                    .contains(type.lowercased()) else { return nil }
            return (relative, type)
        default:
            return nil
        }
    }

    private static func readMetaType(_ url: URL, timing: FrequentDocumentTiming?) -> String? {
        guard let timing else { return ArchiveStorage.readMetaType(fileURL: url) }
        return ArchiveStorage.readMetaType(fileURL: url) { read, parse in
            timing.metadataReads += read
            timing.metadataParses += parse
        }
    }
}

nonisolated fileprivate final class FrequentDocumentTiming {
    var queueWait: Duration = .zero
    var workspace: Duration = .zero
    var snapshotRead: Duration = .zero
    var snapshotVerification: Duration = .zero
    var bookmarks: Duration = .zero
    var fileExistence: Duration = .zero
    var studentLists: Duration = .zero
    var metadataReads: Duration = .zero
    var metadataParses: Duration = .zero
    var bookmarkCreation: Duration = .zero
    var moveRecords: Duration = .zero
    var ranking: Duration = .zero
    var remainingPaths: Duration = .zero
    var sortAndSave: Duration = .zero
    var previousCount = 0
    var movedCount = 0
    var missingCount = 0
    var workspaceURL: URL?

    func export(total: Duration, availableCount: Int) throws -> URL {
        guard let workspaceURL else { throw CocoaError(.fileNoSuchFile) }
        let measures = [
            ("触发到列表数据就绪", total),
            ("等待常用队列", queueWait),
            ("准备工作区", workspace),
            ("读取旧快照", snapshotRead),
            ("核对旧快照", snapshotVerification),
            ("其中：解析文件书签", bookmarks),
            ("其中：检查文件是否存在", fileExistence),
            ("其中：CSV 类型识别的文件读取", metadataReads),
            ("其中：CSV 类型识别的解析和查找", metadataParses),
            ("读取学生名单", studentLists),
            ("其中：生成或更新文件书签", bookmarkCreation),
            ("其中：记录移动路径", moveRecords),
            ("汇总打开次数", ranking),
            ("检查其余候选路径", remainingPaths),
            ("排序与保存快照", sortAndSave)
        ]
        let rows = measures.map { label, duration in
            let value = duration.components
            let milliseconds = Double(value.seconds) * 1_000 + Double(value.attoseconds) / 1e15
            return "| \(label) | \(String(format: "%.3f", milliseconds)) |"
        }.joined(separator: "\n")
        let report = """
        # 检测·常用

        检测时间 \(Date().formatted(.iso8601))

        旧快照 \(previousCount) 项，路径变化 \(movedCount) 项，未通过校验 \(missingCount) 项，可用记录 \(availableCount) 项。

        | 阶段 | 毫秒 |
        | --- | ---: |
        \(rows)
        """
        let url = workspaceURL.appendingPathComponent("检测.md")
        try report.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

struct FrequentDocumentsView: View {
    @AppStorage("frequentItemCount") private var limit = 20
    @State private var snapshot: [FrequentDocumentSnapshotItem] = []
    @State private var pinnedPaths: [String] = []
    @State private var draggedPinnedPath: String?
    @State private var snapshotRevision = 0
    @State private var hasLoadedSnapshot = false
    @State private var showLoadingIndicator = false
    @State private var destination: FrequentDocumentSnapshotItem?
    @State private var renameTarget: FrequentDocumentSnapshotItem?

    private var appDidBecomeActive: Notification.Name {
        #if os(macOS)
        NSApplication.didBecomeActiveNotification
        #else
        UIApplication.didBecomeActiveNotification
        #endif
    }

    private var isFloatingLight: Bool {
        AppBackgroundSettingsStore.load().designStyle == .floatingLight
    }
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        List {
            let itemsByPath = Dictionary(snapshot.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })
            let existingPinned = pinnedPaths.filter { itemsByPath[$0] != nil }
            let pinnedSet = Set(existingPinned)
            let visibleRegularItems = Array(snapshot.lazy.filter { !pinnedSet.contains($0.relativePath) }
                .prefix(max(0, limit - existingPinned.count)))

            if existingPinned.isEmpty, visibleRegularItems.isEmpty {
                Group {
                    if hasLoadedSnapshot {
                        ContentUnavailableView("暂无常用文件", systemImage: "star", description: Text("从档案打开文件后会显示在这里"))
                    } else if showLoadingIndicator {
                        ProgressView().controlSize(.small)
                    }
                }
                .listRowBackground(isFloatingLight ? Color.clear : nil)
                .listRowSeparator(isFloatingLight ? .hidden : .automatic)
            }

            if !existingPinned.isEmpty {
                documentSection("置顶") {
                    ForEach(existingPinned, id: \.self) { path in
                        if let item = itemsByPath[path] {
                            documentRow(item: item, isPinned: true)
                                .onDrag {
                                    draggedPinnedPath = path
                                    return NSItemProvider(object: path as NSString)
                                }
                                .onDrop(
                                    of: [UTType.text],
                                    delegate: FrequentPinnedDropDelegate(
                                        targetPath: path,
                                        pinnedPaths: $pinnedPaths,
                                        draggedPath: $draggedPinnedPath,
                                        onDropCompleted: savePins
                                    )
                                )
                        }
                    }
                }
            }

            if !visibleRegularItems.isEmpty {
                documentSection(existingPinned.isEmpty ? "文件" : "常用") {
                    ForEach(visibleRegularItems) { item in
                        documentRow(item: item, isPinned: false)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(isFloatingLight ? .hidden : .automatic)
        .onReceive(NotificationCenter.default.publisher(for: appDidBecomeActive)) { _ in
            snapshotRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: FrequentDocumentUsage.snapshotDidChange)) { _ in
            snapshotRevision += 1
        }
        .task {
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            showLoadingIndicator = !hasLoadedSnapshot
        }
        .task(id: snapshotRevision) {
            let items = await Task.detached(priority: .userInitiated) {
                (try? FrequentDocumentUsage.refreshSnapshot()) ?? []
            }.value
            guard !Task.isCancelled else { return }
            snapshot = items
            pinnedPaths = FrequentDocumentUsage.pinnedPaths()
            hasLoadedSnapshot = true
        }
        .navigationDestination(item: $destination) { item in
            FrequentDocumentDestination(item: item)
        }
        .sheet(item: $renameTarget) { item in
            FileRenameSheet(
                currentName: TeachingMarkdownFileName.stem(item.url),
                message: "文件后缀会自动保留。"
            ) { name in
                try renameDocument(item, to: name)
            }
        }
    }

    @ViewBuilder
    private func documentSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if isFloatingLight {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            content()
        } else {
            Section(title, content: content)
        }
    }

    @ViewBuilder
    private func documentRow(item: FrequentDocumentSnapshotItem, isPinned: Bool) -> some View {
        let url = item.url
        let entry = ArchiveEntry(url: url, isDirectory: false, metaType: item.metaType)

        Button { open(item) } label: {
            ArchiveEntryLabel(entry: entry)
                .frame(minHeight: 42)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .listRowBackground(isFloatingLight ? Color.clear : nil)
            .listRowSeparator(isFloatingLight ? .hidden : .automatic)
            .contextMenu {
                Button("改名", systemImage: "pencil") {
                    renameTarget = item
                }
                if isPinned {
                    Button("取消置顶", systemImage: "pin.slash") { unpin(item.relativePath) }
                } else {
                    Button("置顶", systemImage: "pin") { pin(item.relativePath) }
                }
            }
    }

    private func renameDocument(_ target: FrequentDocumentSnapshotItem, to name: String) throws {
        guard let item = FrequentDocumentUsage.resolve(target) else {
            snapshotRevision += 1
            throw CocoaError(.fileNoSuchFile)
        }

        let url = item.url
        guard name != TeachingMarkdownFileName.stem(url) else { return }
        let newName = url.pathExtension.isEmpty ? name : name + "." + url.pathExtension
        try ArchiveStorage.renameItem(at: url, to: newName)
    }

    private func pin(_ path: String) {
        guard !pinnedPaths.contains(path) else { return }
        pinnedPaths.append(path)
        savePins()
    }

    private func unpin(_ path: String) {
        pinnedPaths.removeAll { $0 == path }
        savePins()
    }

    private func savePins() {
        FrequentDocumentUsage.setPinnedPaths(pinnedPaths)
    }

    private func open(_ item: FrequentDocumentSnapshotItem) {
        guard let item = FrequentDocumentUsage.resolve(item) else {
            snapshotRevision += 1
            return
        }
        snapshotRevision += 1
        #if os(macOS)
        let url = item.url
        switch url.pathExtension.lowercased() {
        case "md" where !TeachingMarkdownFileName.isKind(url, .table):
            ExternalMarkdownWindowPresenter.presentSingleMarkdownWindow(fileURL: url)
            return
        case "nodemarkdown", "nmd":
            openWindow(id: "nodemarkdown-editor", value: url.path)
            return
        default:
            break
        }

        let type = (item.metaType ?? ArchiveStorage.readMetaType(fileURL: url))?.lowercased()
        if type == "singlelist" || type == "checklist" {
            let kind: ArchiveTableWindowDocument.Kind = type == "singlelist" ? .singleList : .checklist
            openWindow(id: ArchiveTableWindowDocument.sceneID, value: ArchiveTableWindowDocument(url: url, kind: kind))
            return
        }
        if type == "nodemarkdown" || type == "nodesmarkdown" || type == "lessonplan" {
            openWindow(id: "nodemarkdown-editor", value: url.path)
            return
        }
        #endif
        destination = item
    }

}

private struct FrequentPinnedDropDelegate: DropDelegate {
    let targetPath: String
    @Binding var pinnedPaths: [String]
    @Binding var draggedPath: String?
    let onDropCompleted: () -> Void

    func dropEntered(info: DropInfo) {
        guard let draggedPath,
              draggedPath != targetPath,
              let sourceIndex = pinnedPaths.firstIndex(of: draggedPath),
              let targetIndex = pinnedPaths.firstIndex(of: targetPath) else { return }
        withAnimation {
            pinnedPaths.move(
                fromOffsets: IndexSet(integer: sourceIndex),
                toOffset: targetIndex > sourceIndex ? targetIndex + 1 : targetIndex
            )
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedPath = nil
        onDropCompleted()
        return true
    }
}

private struct FrequentDocumentDestination: View {
    let item: FrequentDocumentSnapshotItem

    @ViewBuilder var body: some View {
        let url = item.url
        let isPlainMarkdown = url.pathExtension.lowercased() == "md" && !TeachingMarkdownFileName.isKind(url, .table)
        let type = isPlainMarkdown ? nil : (item.metaType ?? ArchiveStorage.readMetaType(fileURL: url))?.lowercased()
        if isPlainMarkdown {
            MarkdownEditorView(fileURL: url)
        } else if type == "singlelist" {
            SingleListDocumentEditorView(fileURL: url)
        } else if type == "autosinglelist" {
            AutoFillDocumentEditorView(fileURL: url)
        } else if type == "checklist" {
            ChecklistDocumentEditorView(fileURL: url)
        } else {
            NodeMarkdownEditorView(fileURL: url)
        }
    }
}

struct ProjectUsageSettingsView: View {
    @AppStorage("screenCastTabEnabled") private var screenCastTabEnabled = true

    var body: some View {
        AppSettingsPage(title: "项目设置", subtitle: "管理主界面项目的显示与使用方式") {
            AppSettingsCard(title: "排课账号", systemImage: "person.crop.circle") {
                AppSettingsNavigationRow(
                    title: "排课账号",
                    subtitle: "登录或退出教师账号",
                    systemImage: "person.crop.circle"
                ) {
                    TeachingScheduleAccountSettingsView()
                }
            }
            AppSettingsCard(title: "学生配置", systemImage: "person.2.badge.key") {
                AppSettingsNavigationRow(
                    title: "学生配置",
                    subtitle: "匹配授课与排课的学生",
                    systemImage: "person.2.badge.key"
                ) {
                    TeachingScheduleInitializationView()
                }
            }
            AppSettingsCard(title: "排课显示", systemImage: "calendar") {
                AppSettingsNavigationRow(
                    title: "排课显示",
                    subtitle: "设置今日上课名单",
                    systemImage: "calendar"
                ) {
                    TeachingScheduleDisplaySettingsView()
                }
            }
            AppSettingsCard(title: "教案", systemImage: "book.closed") {
                AppSettingsNavigationRow(
                    title: "教案设置",
                    subtitle: "设置教案路径和最近访问目录",
                    systemImage: "slider.horizontal.3"
                ) {
                    TeachingLessonPlanSystemSettingsView()
                }
            }
            AppSettingsCard(title: "导航栏", systemImage: "square.grid.2x2") {
                AppSettingsNavigationRow(
                    title: "常用栏",
                    subtitle: "设置常用入口的显示和文档数量",
                    systemImage: "star.fill"
                ) {
                    FrequentTabSettingsView()
                }
                Divider()
                Toggle(isOn: $screenCastTabEnabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("显示投屏").font(.headline)
                        Text("在主导航中显示投屏入口")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .padding(.vertical, 8)
            }
        }
    }
}

private struct TeachingScheduleDisplaySettingsView: View {
    @AppStorage("teaching.schedule.showToday") private var showsToday = true

    var body: some View {
        AppSettingsPage(title: "排课显示", subtitle: "管理今日上课名单") {
            AppSettingsCard(title: "名单", systemImage: "person.2") {
                Toggle(isOn: $showsToday) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("打开今日").font(.headline)
                        Text("按排课网站课表将今天有课的学生排到前面")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .padding(.vertical, 8)
            }
        }
    }
}

private struct FrequentTabSettingsView: View {
    @AppStorage("frequentTabEnabled") private var enabled = true
    @AppStorage("frequentItemCount") private var limit = 20
    var body: some View {
        AppSettingsPage(title: "常用栏", subtitle: "自动汇总常用文档，方便快速打开") {
            AppSettingsCard(title: "显示设置", systemImage: "star.fill") {
                Toggle(isOn: $enabled) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("显示常用栏").font(.headline)
                        Text("在主导航中显示常用入口")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .padding(.vertical, 8)
                Divider()
                Picker(selection: $limit) {
                    ForEach(10...50, id: \.self) { Text("\($0) 个").tag($0) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("常用项目个数").font(.headline)
                        Text("选择常用列表最多显示的文档数量")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .pickerStyle(.menu)
                .padding(.vertical, 8)
            }
        }
    }
}

// MARK: - 分页类型 - v1 - 定义授课档案设置三类分页信息
enum TeachingTab: CaseIterable, Hashable {
    case teaching
    case frequent
    case archive
    case screenCast
    case settings
    case markdownLab

    var title: String {
        switch self {
        case .teaching:
            return "教学"
        case .frequent:
            return "常用"
        case .archive:
            return "档案"
        case .screenCast:
            return "投屏"
        case .settings:
            return "设置"
        case .markdownLab:
            return "Markdown 试验"
        }
    }

    var systemImage: String {
        switch self {
        case .frequent: return "star.fill"
        case .teaching:
            return "person.2.fill"
        case .archive:
            return "tray.full.fill"
        case .screenCast:
            return "rectangle.connected.to.line.below"
        case .settings:
            return "gearshape.fill"
        case .markdownLab:
            return "flask"
        }
    }

    var accentColor: Color {
        let style = AppBackgroundSettingsStore.load().designStyle
        if style == .apple {
            return .accentColor
        }
        if style == .minimal {
            return .primary
        }
        if style == .softGold || style.isOrnamental {
            return style.accent
        }
        switch self {
        case .frequent: return .yellow
        case .teaching:
            return .pink
        case .archive:
            return .green
        case .screenCast:
            return .blue
        case .settings:
            return .orange
        case .markdownLab:
            return .purple
        }
    }
}

// MARK: - 玻璃分页栏 - v2 - 渲染底部统一图标按钮与选中态
struct GlassTabBar: View {
    @Binding var selectedTab: TeachingTab
    let tabs: [TeachingTab]

    var body: some View {
        let style = AppBackgroundSettingsStore.load().designStyle
        HStack(spacing: 12) {
            ForEach(tabs, id: \.self) { tab in
                tabButton(for: tab)
            }
        }
        .padding(.horizontal, style == .minimal ? 6 : 10)
        .padding(.vertical, style == .minimal ? 5 : 8)
        .background(
            RoundedRectangle(cornerRadius: style == .minimal ? 9 : 18, style: .continuous)
                .fill(style == .apple ? Color.primary.opacity(0.055) : Color.secondary.opacity(style == .vibrant ? 0.13 : 0.06))
        )
        .overlay {
            RoundedRectangle(cornerRadius: style == .minimal ? 9 : 18, style: .continuous)
                .stroke(Color.primary.opacity(style == .apple ? 0.10 : 0.06), lineWidth: 1)
        }
        .shadow(color: style == .apple ? Color.black.opacity(0.10) : .clear, radius: 18, y: 8)
    }

    @ViewBuilder
    private func tabButton(for tab: TeachingTab) -> some View {
        let isSelected = selectedTab == tab
        let style = AppBackgroundSettingsStore.load().designStyle

        Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.systemImage)
                .font(.system(size: 18, weight: .semibold))
                Text(tab.title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .appGlassButtonStyle(.regular)
        .foregroundStyle(isSelected ? tab.accentColor : .secondary)
        .background(
            RoundedRectangle(cornerRadius: style == .minimal ? 7 : 12, style: .continuous)
                .fill(isSelected ? tab.accentColor.opacity(style == .vibrant ? 0.22 : 0.13) : .clear)
        )
        .shadow(color: isSelected && style == .vibrant ? tab.accentColor.opacity(0.40) : .clear, radius: 7)
        .animation(.easeOut(duration: 0.16), value: isSelected)
        .help(tab.title)
        #if os(macOS)
        .focusable(false)
        #endif
    }
}

#Preview {
    GlassTabBar(selectedTab: .constant(.teaching), tabs: TeachingTab.allCases)
        .padding()
        .background(.background)
}
