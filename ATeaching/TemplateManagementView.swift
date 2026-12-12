import SwiftUI

// MARK: - 模板编辑路由 - v1 - 用于模板列表跳转到对应编辑页
struct TemplateEditorRoute: Hashable, Identifiable {
    let fileURL: URL
    let category: TemplateCategory

    var id: String { fileURL.path + category.rawValue }
}

// MARK: - 模板管理页 - v3 - 模板入口页面，负责分类、列表、多选删除与新建
struct TemplateManagementView: View {
    @State private var selectedCategory: TemplateCategory
    @State private var entries: [ArchiveEntry] = []
    @State private var isLoading = false
    @State private var statusMessage = ""

    @State private var isMultiSelecting = false
    @State private var selectedEntryIDs: Set<URL> = []

    @State private var showCreateAlert = false
    @State private var newTemplateName = ""
    @State private var createdRoute: TemplateEditorRoute?
    @State private var showCreatedEditor = false
    private let allowCategorySwitch: Bool
    private let navigationTitle: String
    private let checklistMetaTypeOverride: String?
    private let showTopActionToolbar: Bool
    private let externalToggleMultiSelectToken: Int
    private let externalCreateToken: Int

    init(
        initialCategory: TemplateCategory = .singleList,
        allowCategorySwitch: Bool = true,
        navigationTitle: String = "模板",
        checklistMetaTypeOverride: String? = nil,
        showTopActionToolbar: Bool = true,
        externalToggleMultiSelectToken: Int = 0,
        externalCreateToken: Int = 0
    ) {
        _selectedCategory = State(initialValue: initialCategory)
        self.allowCategorySwitch = allowCategorySwitch
        self.navigationTitle = navigationTitle
        self.checklistMetaTypeOverride = checklistMetaTypeOverride
        self.showTopActionToolbar = showTopActionToolbar
        self.externalToggleMultiSelectToken = externalToggleMultiSelectToken
        self.externalCreateToken = externalCreateToken
    }

    var body: some View {
        VStack(spacing: 0) {
            selectorBar

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 8)
            }

            if entries.isEmpty, !isLoading {
                ContentUnavailableView("暂无模板", systemImage: "doc.text")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries) { entry in
                    Group {
                        if isMultiSelecting {
                            Button {
                                toggleSelect(entry.id)
                            } label: {
                                templateRow(entry, isSelected: selectedEntryIDs.contains(entry.id))
                            }
                            .buttonStyle(.plain)
                        } else {
                            let route = TemplateEditorRoute(fileURL: entry.url, category: selectedCategory)
                            NavigationLink(destination: editorView(for: route)) {
                                templateRow(entry)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            if !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .background {
            if showTopActionToolbar { AppBackgroundVisualStyle.pageBackground }
        }
        .navigationTitle(navigationTitle)
        .navigationDestination(isPresented: $showCreatedEditor) {
            if let route = createdRoute {
                editorView(for: route)
            } else {
                EmptyView()
            }
        }
        .toolbar {
            if showTopActionToolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        toggleMultiSelect()
                    } label: {
                        Image(systemName: isMultiSelecting ? "checkmark.circle" : "checklist")
                    }
                    .appGlassButtonStyle()
                    .help(isMultiSelecting ? "完成" : "多选")

                    Button {
                        openCreateTemplatePrompt()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .appGlassButtonStyle()
                    .help("新建")
                }
            }
        }
        .task {
            loadTemplates()
        }
        .onChange(of: selectedCategory) { _, _ in
            selectedEntryIDs.removeAll()
            isMultiSelecting = false
            loadTemplates()
        }
        .onChange(of: showCreatedEditor) { _, isPresented in
            if !isPresented {
                createdRoute = nil
            }
        }
        .onChange(of: externalToggleMultiSelectToken) { _, _ in
            guard !showTopActionToolbar else { return }
            toggleMultiSelect()
        }
        .onChange(of: externalCreateToken) { _, _ in
            guard !showTopActionToolbar else { return }
            openCreateTemplatePrompt()
        }
        .alert("新建模板", isPresented: $showCreateAlert) {
            TextField("模板名称", text: $newTemplateName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                createTemplate()
            }
        } message: {
            Text("将在“\(selectedCategory.displayName)”目录创建模板。")
        }
        .safeAreaInset(edge: .bottom) {
            if isMultiSelecting {
                HStack {
                    Text("已选 \(selectedEntryIDs.count) 项")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive) {
                        deleteSelected()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .appGlassButtonStyle(.danger)
                    .disabled(selectedEntryIDs.isEmpty)
                    .help("删除")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
        }
    }

    private var selectorBar: some View {
        HStack(spacing: 4) {
            if allowCategorySwitch {
                ForEach(TemplateCategory.allCases) { category in
                    Button {
                        selectedCategory = category
                    } label: {
                        categoryLabel(category)
                    }
                    .appGlassButtonStyle(selectedCategory == category ? .prominent : .regular)
                    .accessibilityAddTraits(selectedCategory == category ? .isSelected : [])
                }
            } else {
                categoryLabel(selectedCategory)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("模板类型")
    }

    private func categoryLabel(_ category: TemplateCategory) -> some View {
        Label(category.displayName, systemImage: category == .checklist ? "checklist" : "list.bullet.rectangle")
            .lineLimit(1)
    }

    private func templateRow(_ entry: ArchiveEntry, isSelected: Bool? = nil) -> some View {
        HStack(spacing: 10) {
            if let isSelected {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSelected ? appHighlightBlue : .secondary)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            ArchiveEntryLabel(entry: entry)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }

    @ViewBuilder
    private func editorView(for route: TemplateEditorRoute) -> some View {
        switch route.category {
        case .singleList:
            SingleListTemplateEditorView(fileURL: route.fileURL)
        case .checklist:
            ChecklistTemplateEditorView(fileURL: route.fileURL)
        }
    }

    private func loadTemplates() {
        guard !isLoading else { return }
        isLoading = true
        statusMessage = ""
        let category = selectedCategory
        Task {
            do {
                entries = try ArchiveStorage.loadTemplateEntries(category: category)
            } catch {
                statusMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func createTemplate() {
        let name = newTemplateName
        let category = selectedCategory
        let checklistMetaTypeOverride = checklistMetaTypeOverride
        Task {
            do {
                let url = try ArchiveStorage.createTemplate(
                    named: name,
                    category: category,
                    checklistMetaTypeOverride: checklistMetaTypeOverride
                )
                createdRoute = TemplateEditorRoute(fileURL: url, category: category)
                showCreatedEditor = true
                loadTemplates()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func toggleMultiSelect() {
        isMultiSelecting.toggle()
        if !isMultiSelecting {
            selectedEntryIDs.removeAll()
        }
    }

    private func openCreateTemplatePrompt() {
        newTemplateName = ""
        showCreateAlert = true
    }

    private func toggleSelect(_ id: URL) {
        if selectedEntryIDs.contains(id) {
            selectedEntryIDs.remove(id)
        } else {
            selectedEntryIDs.insert(id)
        }
    }

    private func deleteSelected() {
        let targets = selectedEntryIDs
        let category = selectedCategory
        guard !targets.isEmpty else { return }
        Task {
            do {
                for url in targets {
                    if category == .singleList {
                        try RecycleBinManager.moveToRecycleBin(itemURL: url)
                    } else {
                        try ArchiveStorage.deleteItem(at: url)
                    }
                }
                selectedEntryIDs.removeAll()
                isMultiSelecting = false
                loadTemplates()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}
