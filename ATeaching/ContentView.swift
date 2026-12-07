import SwiftUI

struct MainWindowSubpages: PreferenceKey {
    static let defaultValue: [String] = []

    static func reduce(value: inout [String], nextValue: () -> [String]) {
        let next = nextValue()
        if !next.isEmpty { value = next }
    }
}

// MARK: - 主内容页 - v1 - 承载顶部导航与底部分页栏
struct ContentView: View {
    @AppStorage("frequentTabEnabled") private var frequentTabEnabled = true
    @AppStorage("screenCastTabEnabled") private var screenCastTabEnabled = true
    @State private var selectedTab: TeachingTab = .teaching
    @State private var markdownLabClassroom = TeachingMarkdownLabClassroom()
    @StateObject private var screenCastService = ScreenCastService()
    @State private var appearanceRevision = 0
    @State private var titleSubpages: [String] = []
    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsFloatingNavigation = true
    @ObservedObject private var externalMarkdownStore = ExternalMarkdownTabStore.shared
    #endif

    private var visibleTabs: [TeachingTab] {
        TeachingTab.allCases.filter { tab in
            (frequentTabEnabled || tab != .frequent) && (screenCastTabEnabled || tab != .screenCast)
        }
    }

    private var displayTitle: String {
        AppDisplayTitle.mainWindowTitle(forPage: selectedTab.title, subpages: titleSubpages)
    }

    var body: some View {
        Group {
            if screenCastService.isReceiving && screenCastService.isConnected {
                NavigationStack {
                    ScreenCastReceiverView(service: screenCastService)
                }
            } else {
                mainNavigation
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: appWillTerminate)) { _ in
            screenCastService.stopAll(reason: "应用将终止")
            TeachingDebugLogStore.append("normal termination", category: "App.Session")
            TeachingDebugLogStore.flushPending()
        }
        .onAppear { TeachingDebugLogStore.beginSession() }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            TeachingDebugLogStore.flushPending()
        }
        #endif
        .onChange(of: visibleTabs) { _, tabs in
            if !tabs.contains(selectedTab) { selectedTab = .teaching }
        }
        .onChange(of: screenCastService.isConnected) { _, connected in
            if connected && screenCastService.isReceiving {
                ScreenCastReceiverWindowCoordinator.enterExclusiveReceiving()
            } else {
                ScreenCastReceiverWindowCoordinator.leaveExclusiveReceiving()
            }
        }
    }

    private var mainNavigation: some View {
        #if os(macOS)
        macMainNavigation
        #else
        NavigationStack {
            VStack(spacing: 0) {
                currentPage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                GlassTabBar(selectedTab: $selectedTab, tabs: visibleTabs)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .ignoresSafeArea(.keyboard)
            .background(AppBackgroundVisualStyle.pageBackground)
            .id(appearanceRevision)
            .navigationTitle(displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .buttonStyle(AppGlassButtonStyle(tier: .regular))
            .toolbar {
                if screenCastService.isCasting || screenCastService.isReceiving {
                    ToolbarItem(placement: .automatic) {
                        HStack(spacing: 4) {
                            Image(systemName: screenCastService.isCasting
                                   ? "arrow.up.forward" : "arrow.down.forward")
                                .font(.caption)
                            Text(screenCastService.isCasting ? "投屏中" : "接收中")
                                .font(.caption)
                        }
                        .foregroundStyle(.blue)
                    }
                }
            }
            #if os(macOS)
            .onChange(of: externalMarkdownStore.navigationTarget) { _, target in
                guard let target else { return }
                ExternalMarkdownWindowPresenter.presentSingleMarkdownWindow(fileURL: target.fileURL)
                externalMarkdownStore.navigationTarget = nil
            }
            .background(MacMainWindowAccessor(title: displayTitle))
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .appAppearanceDidChange)) { _ in
            appearanceRevision += 1
        }
        #endif
    }

    #if os(macOS)
    private var macMainNavigation: some View {
        let design = AppBackgroundSettingsStore.load().designStyle
        let isSoftGold = design == .softGold
        return NavigationStack {
            Group {
                if design == .floatingLight {
                    floatingMainNavigation
                } else {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                if isSoftGold {
                                    Image(TeachingAppearanceIcon.assetName(isDark: colorScheme == .dark))
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 34, height: 34)
                                        .accessibilityLabel(AppDisplayTitle.appName)
                                } else {
                                    Image(systemName: "graduationcap.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                if !isSoftGold {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("李知本")
                                            .font(.system(size: 15, weight: .semibold))
                                        Text("授课系统")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(width: isSoftGold ? 44 : nil)
                            .padding(.horizontal, isSoftGold ? 0 : 12)
                            .padding(.bottom, 18)

                            ForEach(visibleTabs, id: \.self) { tab in
                                Button {
                                    selectedTab = tab
                                } label: {
                                    HStack(spacing: 11) {
                                        Image(systemName: tab.systemImage)
                                            .font(.system(size: 15, weight: .medium))
                                            .frame(width: 22)
                                        if !isSoftGold {
                                            Text(tab.title)
                                                .font(.system(size: 14, weight: selectedTab == tab ? .semibold : .regular))
                                            Spacer()
                                        }
                                    }
                                    .foregroundStyle(isSoftGold ? (selectedTab == tab ? Color.primary : .secondary) : (selectedTab == tab ? tab.accentColor : .primary))
                                    .padding(.horizontal, isSoftGold ? 0 : 12)
                                    .frame(width: isSoftGold ? 44 : nil, height: 38)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(selectedTab == tab ? (isSoftGold ? design.accent : tab.accentColor).opacity(isSoftGold ? 0.13 : 0.14) : .clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(tab.title)
                                .accessibilityLabel(tab.title)
                                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                            }
                            Spacer()
                        }
                        .padding(.horizontal, isSoftGold ? 8 : 14)
                        .padding(.vertical, 14)
                        .frame(width: isSoftGold ? 60 : 205)
                        .background {
                            if isSoftGold {
                                AppBackgroundVisualStyle.pageBackground
                                    .overlay { Color.primary.opacity(0.035) }
                            } else {
                                Rectangle().fill(.ultraThinMaterial)
                            }
                        }
                        .overlay(alignment: .trailing) {
                            if !isSoftGold { Divider() }
                        }

                        currentPage
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(AppBackgroundVisualStyle.pageBackground)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .help(displayTitle)
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .background(AppBackgroundVisualStyle.pageBackground)
            .id(appearanceRevision)
            .navigationTitle(displayTitle)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                if screenCastService.isCasting || screenCastService.isReceiving {
                    ToolbarItem(placement: .automatic) {
                        Label(
                            screenCastService.isCasting ? "投屏中" : "接收中",
                            systemImage: screenCastService.isCasting ? "arrow.up.forward" : "arrow.down.forward"
                        )
                        .foregroundStyle(.blue)
                    }
                }
            }
            .onChange(of: externalMarkdownStore.navigationTarget) { _, target in
                guard let target else { return }
                ExternalMarkdownWindowPresenter.presentSingleMarkdownWindow(fileURL: target.fileURL)
                externalMarkdownStore.navigationTarget = nil
            }
            .background(MacMainWindowAccessor(title: displayTitle))
        }
        .onReceive(NotificationCenter.default.publisher(for: .appAppearanceDidChange)) { _ in
            appearanceRevision += 1
        }
    }
    private var floatingMainNavigation: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(TeachingAppearanceIcon.assetName(isDark: colorScheme == .dark))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .accessibilityLabel(AppDisplayTitle.appName)

                Button {
                    showsFloatingNavigation.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 36, height: 36)
                        .floatingLightGlass(in: Circle(), interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(showsFloatingNavigation ? "隐藏导航" : "显示导航")
                .accessibilityLabel(showsFloatingNavigation ? "隐藏导航" : "显示导航")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            currentPage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, showsFloatingNavigation ? 68 : 0)
                .overlay(alignment: .leading) {
                    if showsFloatingNavigation {
                        floatingNavigationRail
                            .padding(.leading, 14)
                    }
                }
        }
    }

    private var floatingNavigationRail: some View {
        VStack(spacing: 3) {
            ForEach(visibleTabs, id: \.self) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selectedTab == tab ? Color.primary : .secondary)
                        .frame(width: 38, height: 38)
                        .background(selectedTab == tab ? Color.primary.opacity(0.10) : .clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(tab.title)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }
        .padding(4)
        .floatingLightGlass(in: Capsule())
    }
    #endif

    #if os(macOS)
    private var appWillTerminate: Notification.Name { NSApplication.willTerminateNotification }
    #else
    private var appWillTerminate: Notification.Name { UIApplication.willTerminateNotification }
    #endif

    private var currentPage: some View {
        pageContent.onPreferenceChange(MainWindowSubpages.self) { titleSubpages = $0 }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch selectedTab {
        case .frequent:
            FrequentDocumentsView()
        case .teaching:
            TeachingHomeView()
        case .archive:
            ArchiveView()
        case .screenCast:
            ScreenCastView(service: screenCastService)
        case .settings:
            AppSettingsView()
        case .markdownLab:
            TeachingMarkdownLabWorkspaceView(baselineClassroom: $markdownLabClassroom)
        }
    }
}
