import SwiftUI

struct SectionNavigation {
    private(set) var current: AppSection = .cleaning(.smartScan)
    private var history: [AppSection] = []

    var canGoBack: Bool { !history.isEmpty }

    mutating func select(_ section: AppSection) {
        guard current != section else { return }
        history.append(current)
        if history.count > 50 { history.removeFirst() }
        current = section
    }

    mutating func goBack() {
        guard let previous = history.popLast() else { return }
        current = previous
    }
}

struct MainWindow: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var dashboardFilters = DashboardResultsFilters()
    @StateObject private var spaceExplorer = SpaceExplorerViewModel()
    @StateObject private var duplicateFinder = DuplicateFinderViewModel()
    @StateObject private var similarPhotos = SimilarPhotosViewModel()
    @ObservedObject private var permission = PermissionCoordinator.shared
    @State private var navigation = SectionNavigation()
    @State private var showsToolSwitcher = false
    @State private var toolDestination: AppSection?
    @State private var returnFocus: ToolReturnFocus?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var cleanupExpanded = false
    @State private var advancedToolsExpanded = false
    @State private var careExpanded = true
    @State private var applicationsExpanded = true
    @State private var toolsExpanded = true
    @FocusState private var focusedSection: AppSection?
    @Environment(\.interfaceMotionEnabled) private var motionEnabled
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkspacePalette { WorkspacePalette(scheme) }

    private var selectedSection: AppSection? { navigation.current }

    private static let cleanupCategories: [CleaningCategory] = [
        .systemJunk,
        .userCache,
        .mailAttachments,
        .trashBins,
        .largeFiles
    ]

    private static let advancedCategories: [CleaningCategory] = [
        .aiApps,
        .xcodeJunk,
        .brewCache,
        .nodeCache,
        .devToolCaches,
        .dockerCache,
        .rustTargets,
        .nodeModules,
        .projectBuilds
    ].filter(CleaningCategory.scannable.contains)

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 212, ideal: 228, max: 288)
        } detail: {
            detailContainer
        }
        .frame(minWidth: 960, minHeight: 640)
        .appRemovalReviewPresentation()
        .sheet(isPresented: $showsToolSwitcher, onDismiss: finishToolSwitch) {
            ToolSwitcher(sections: sections(includingCollapsed: true), current: selectedSection) { section in
                toolDestination = section
                showsToolSwitcher = false
            } cancel: {
                showsToolSwitcher = false
            }
        }
        .onDisappear {
            spaceExplorer.cancel()
            duplicateFinder.cancelScan()
            duplicateFinder.leaveReview()
            similarPhotos.cancel()
        }
        .onChange(of: selectedSection) { section in
            if section != .duplicates { duplicateFinder.leaveReview() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.checkFullDiskAccess()
            permission.refreshStatus()
        }
        .onChange(of: appState.pendingExternalApp) { app in
            guard app != nil else { return }
            selectSection(.apps)
            appState.pendingExternalApp = nil
        }
        .onChange(of: appState.showUpdateSettings) { showUpdates in
            if showUpdates { selectSection(.settings) }
        }
        .onChange(of: appState.requestedSection) { section in
            guard let section else { return }
            selectSection(section)
            appState.requestedSection = nil
        }
        .onAppear {
            if let section = appState.requestedSection {
                selectSection(section)
                appState.requestedSection = nil
            } else if appState.showUpdateSettings {
                selectSection(.settings)
            } else if appState.pendingExternalApp != nil {
                selectSection(.apps)
                appState.pendingExternalApp = nil
            } else if let selectedSection {
                focusedSection = selectedSection
            }
        }
        .onChange(of: appState.cleanErrorIsFDAFixable) { isFDAFixable in
            guard isFDAFixable else { return }
            let pending = appState.pendingPermissionRetryItems
            appState.cleanError = nil
            appState.cleanErrorIsFDAFixable = false
            appState.requestFullDiskAccessAndRetry(
                items: pending,
                context: .cleanup(failedCount: pending.count)
            )
        }
        .alert("Couldn't clean everything", isPresented: Binding(
            get: { appState.cleanError != nil && !appState.cleanErrorIsFDAFixable },
            set: { if !$0 { appState.cleanError = nil } }
        )) {
            Button("OK", role: .cancel) { appState.cleanError = nil }
        } message: {
            Text(appState.cleanError ?? "")
        }
        .sheet(isPresented: Binding(
            get: { permission.isRequesting && permission.presentation == .mainWindow },
            set: { if !$0 && permission.presentation == .mainWindow { permission.dismiss(callRetry: false) } }
        )) {
            PermissionSheet()
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarList
            sidebarFooter
        }
        .background(palette.sidebar.ignoresSafeArea())
        .onMoveCommand(perform: moveSelection)
    }

    private var sidebarList: some View {
        ScrollViewReader { proxy in
            // A native sidebar List, not a ScrollView: when the app is built against an
            // older SDK, macOS runs it in compatibility mode and draws a ScrollView sidebar
            // below the toolbar while hit-testing it as if it started under the toolbar,
            // so every click lands on the row above.
            List {
                Group {
                    collapsibleSectionHeader("Care", isExpanded: $careExpanded)
                    if careExpanded {
                        navRow(.cleaning(.smartScan), badge: dashboardBadge)
                        navRow(.protection)
                        navRow(.performance)
                        navRow(.appleFeatures)
                    }

                    collapsibleSectionHeader("Applications", isExpanded: $applicationsExpanded)
                    if applicationsExpanded {
                        navRow(.apps, badge: appState.installedApps.isEmpty ? nil : appState.installedApps.count.formatted())
                        navRow(.appUpdates)
                        navRow(.orphans, badge: appState.orphanedFiles.isEmpty ? nil : appState.orphanedFiles.count.formatted())
                    }

                    collapsibleSectionHeader("Tools", isExpanded: $toolsExpanded)
                    if toolsExpanded {
                        navRow(.spaceExplorer, badge: spaceExplorer.isScanning ? String(localized: "Scanning") : nil)
                        navRow(.duplicates, badge: duplicateFinder.state == .scanning ? String(localized: "Scanning") : nil)
                        navRow(.similarPhotos, badge: similarPhotos.isScanning ? String(localized: "Scanning") : nil)
                        cleanupGroup("Cleanup", symbol: "trash", categories: Self.cleanupCategories, expanded: $cleanupExpanded)
                        cleanupGroup("Developer Cleanup", symbol: "wrench.and.screwdriver", categories: Self.advancedCategories, expanded: $advancedToolsExpanded)
                    }
                }
            }
            .listStyle(.inset)
            .environment(\.defaultMinListRowHeight, 36)
            .scrollContentBackground(.hidden)
            .onChange(of: navigation.current) { section in
                guard section != .settings else { return }
                DispatchQueue.main.async { proxy.scrollTo(section) }
            }
        }
        .navigationTitle("PureMac")
        .onChange(of: selectedSection) { section in
            guard let section else { return }
            withAnimation(motionEnabled ? MotionTokens.gentle : nil) {
                switch section {
                case .cleaning(.smartScan), .protection, .performance, .appleFeatures:
                    careExpanded = true
                case .apps, .appUpdates, .orphans:
                    applicationsExpanded = true
                case .spaceExplorer, .duplicates, .similarPhotos:
                    toolsExpanded = true
                case .cleaning(let category):
                    toolsExpanded = true
                    if Self.cleanupCategories.contains(category) {
                        cleanupExpanded = true
                    }
                    if Self.advancedCategories.contains(category) {
                        advancedToolsExpanded = true
                    }
                case .settings:
                    break
                }
            }
        }
    }

    @ViewBuilder
    private func cleanupGroup(
        _ title: LocalizedStringKey, symbol: String, categories: [CleaningCategory], expanded: Binding<Bool>
    ) -> some View {
        InlineDisclosure(isExpanded: expanded, spacing: 7, headerPadding: EdgeInsets(top: 7, leading: 6, bottom: 7, trailing: 8)) {
            Image(systemName: symbol).frame(width: 19).foregroundStyle(palette.secondary).accessibilityHidden(true)
            Text(title).foregroundStyle(palette.ink).lineLimit(2)
        }
        .font(.system(size: 13))
        .sidebarRow()
        if expanded.wrappedValue {
            ForEach(categories) { category in
                navRow(.cleaning(category), badge: sizeBadge(for: category))
                    .padding(.leading, 9)
            }
        }
    }

    private func collapsibleSectionHeader(
        _ title: LocalizedStringKey, isExpanded: Binding<Bool>
    ) -> some View {
        Button {
            withAnimation(motionEnabled ? .easeOut(duration: 0.16) : nil) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.forward")
                    .font(.caption2)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.secondary)
            .padding(.horizontal, 9)
            .frame(minHeight: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 5)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(LocalizedStringKey(isExpanded.wrappedValue ? "Expanded" : "Collapsed")))
        .accessibilityAddTraits(.isHeader)
        .sidebarRow()
    }

    private func sidebarTint(_ section: AppSection) -> Color {
        switch section {
        case .protection, .performance: return Color(rgb: palette.dark ? 0x54DEC3 : 0x007D78)
        case .apps, .orphans: return Color(rgb: palette.dark ? 0xFFAD75 : 0xBA522B)
        case .duplicates, .appleFeatures: return Color(rgb: palette.dark ? 0xBFAAFA : 0x7750C4)
        case .similarPhotos: return Color(rgb: palette.dark ? 0xFF91B7 : 0xBE3670)
        case .settings: return palette.secondary
        default: return palette.blue
        }
    }

    private func navRow(_ section: AppSection, badge: String? = nil) -> some View {
        Button {
            selectSection(section)
        } label: {
            HStack(spacing: 8) {
                if case .cleaning(let category) = section, category != .smartScan {
                    Image(systemName: category.icon)
                        .foregroundStyle(category.color)
                        .frame(width: 25)
                        .accessibilityHidden(true)
                } else {
                    ToolArtwork(section: section, size: 25)
                        .foregroundStyle(section == selectedSection ? palette.blue : sidebarTint(section))
                }
                Text(LocalizedStringKey(section.tool.name))
                    .font(.system(size: 13, weight: section == selectedSection ? .semibold : .regular))
                    .foregroundStyle(section == selectedSection ? palette.blue : palette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 2)
                if let badge {
                    Text(verbatim: badge)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondary)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .background {
                if section == selectedSection {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.selection)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedSection, equals: section)
        .accessibilityLabel(Text(LocalizedStringKey(section.tool.name)))
        .accessibilityValue(Text(verbatim: badge ?? ""))
        .accessibilityIdentifier("sidebar.\(section.tool.id)")
        .accessibilityAddTraits(selectedSection == section ? .isSelected : [])
        .id(section)
        .sidebarRow()
    }

    private func sections(includingCollapsed: Bool) -> [AppSection] {
        var sections: [AppSection] = []
        if includingCollapsed || careExpanded {
            sections.append(contentsOf: [
                .cleaning(.smartScan),
                .protection,
                .performance,
                .appleFeatures
            ])
        }
        if includingCollapsed || applicationsExpanded {
            sections.append(contentsOf: [
                .apps,
                .appUpdates,
                .orphans
            ])
        }
        if includingCollapsed || toolsExpanded {
            sections.append(contentsOf: [
                .spaceExplorer,
                .duplicates,
                .similarPhotos
            ])
            if includingCollapsed || cleanupExpanded {
                sections.append(contentsOf: Self.cleanupCategories.map(AppSection.cleaning))
            }
            if includingCollapsed || advancedToolsExpanded {
                sections.append(contentsOf: Self.advancedCategories.map(AppSection.cleaning))
            }
        }
        sections.append(.settings)
        return sections
    }

    private func selectSection(_ section: AppSection) {
        navigation.select(section)
        focusedSection = section
    }

    private func goBack() {
        navigation.goBack()
        focusedSection = navigation.current
    }

    private func showToolSwitcher() {
        guard !showsToolSwitcher, let window = NSApp.keyWindow,
              window.attachedSheet == nil, window.sheetParent == nil else { return }
        returnFocus = ToolReturnFocus(window: window)
        showsToolSwitcher = true
    }

    private func finishToolSwitch() {
        if let section = toolDestination {
            selectSection(section)
        } else {
            returnFocus?.restore()
        }
        toolDestination = nil
        returnFocus = nil
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let sections = sections(includingCollapsed: false)
        guard !sections.isEmpty else { return }
        let current = focusedSection ?? selectedSection
        let currentIndex = current.flatMap(sections.firstIndex(of:))
        let targetIndex: Int

        switch direction {
        case .up:
            targetIndex = max(0, (currentIndex ?? sections.count) - 1)
        case .down:
            targetIndex = min(sections.count - 1, (currentIndex ?? -1) + 1)
        default:
            return
        }

        selectSection(sections[targetIndex])
    }

    private var dashboardBadge: String? {
        switch appState.scanState {
        case .scanning: return String(localized: "Scanning")
        case .cleaning: return String(localized: "Cleaning")
        default: return nil
        }
    }

    private func sizeBadge(for category: CleaningCategory) -> String? {
        guard let size = appState.categoryResults[category]?.totalSize, size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
            navRow(.settings)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var detailContainer: some View {
        VStack(spacing: 0) {
            if selectedSection != .settings && selectedSection != .cleaning(.smartScan) && !appState.hasFullDiskAccess && !appState.fdaBannerDismissed {
                accessBanner
                    .transition(motionEnabled ? .move(edge: .top).combined(with: .opacity) : .identity)
            }
            detailView
                .id(selectedSection)
                .transition(motionEnabled ? .opacity.combined(with: .offset(y: 6)) : .identity)
        }
        .animation(motionEnabled ? .easeOut(duration: 0.18) : nil, value: selectedSection)
        .animation(motionEnabled ? MotionTokens.gentle : nil, value: appState.fdaBannerDismissed)
        .animation(motionEnabled ? MotionTokens.gentle : nil, value: appState.hasFullDiskAccess)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AmbientBackdrop() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: showToolSwitcher) {
                    Label("Find a Tool", systemImage: "magnifyingglass")
                }
                .keyboardShortcut("k", modifiers: .command)
                .help(Text(verbatim: "\(String(localized: "Find a Tool")) (⌘K)"))
                .accessibilityIdentifier("toolbar.toolSwitcher")
            }
            ToolbarItem(placement: .navigation) {
                Button(action: goBack) {
                    Label("Back", systemImage: "chevron.backward")
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!navigation.canGoBack)
                .help("Back")
                .accessibilityIdentifier("toolbar.back")
            }
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selectedSection {
        case .apps:
            AppListView()
        case .orphans:
            OrphanListView()
        case .spaceExplorer:
            SpaceExplorerView(
                model: spaceExplorer,
                findDuplicates: { folder in
                    duplicateFinder.startScan(folder)
                    selectSection(.duplicates)
                },
                canFindDuplicates: !duplicateFinder.isMovingToTrash
            )
        case .duplicates:
            DuplicateFinderView(model: duplicateFinder)
        case .similarPhotos:
            SimilarPhotosView(model: similarPhotos)
        case .protection:
            ProtectionView()
        case .performance:
            PerformanceView()
        case .appleFeatures:
            AppleFeaturesView()
        case .appUpdates:
            AppUpdatesView()
        case .settings:
            SettingsView()
        case .cleaning(let category):
            if category == .smartScan {
                DashboardView(filters: dashboardFilters, onNavigate: selectSection)
            } else {
                CategoryDetailView(category: category)
            }
        case nil:
            EmptyStateView(
                "PureMac",
                systemImage: "internaldrive",
                description: "Select a tool from the sidebar."
            )
        }
    }

    private var accessBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Full Disk Access is off").font(.subheadline.weight(.medium))
                Text("Protected caches and app containers will be skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Set up") {
                permission.requestAccess(context: .general) {
                    appState.checkFullDiskAccess()
                }
            }
            .controlSize(.small)
            Button {
                appState.fdaBannerDismissed = true
            } label: {
                Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct ToolReturnFocus {
    weak var window: NSWindow?
    weak var view: NSView?

    init(window: NSWindow) {
        self.window = window
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
           let control = editor.delegate as? NSView {
            view = control
        } else {
            view = window.firstResponder as? NSView
        }
    }

    func restore() {
        guard let window, let view, view.window === window else { return }
        window.makeFirstResponder(view)
    }
}

private extension View {
    /// Keeps the hand-drawn sidebar rows looking as they did in the ScrollView layout.
    func sidebarRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
