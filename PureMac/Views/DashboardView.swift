import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var filters = DashboardResultsFilters()
    let onNavigate: (AppSection) -> Void

    @State private var refreshing = false
    @State private var refreshed = false
    @State private var pendingReview: CleanupSelection?
    @State private var showsScope = false
    @State private var showsReceipt = false
    @State private var visibleItemCount = 20
    @State private var searchResult: DashboardSearchResult?
    @Environment(\.interfaceMotionEnabled) private var motionEnabled
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkspacePalette { WorkspacePalette(scheme) }
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        let reviewing = appState.scanState == .completed
        let categories = reviewing ? appState.allResults : []
        let scope = categories.contains { $0.category == filters.categoryScope } ? filters.categoryScope : nil
        let key = DashboardSearchKey(categories: categories.map(\.id), scope: scope, text: filters.query.trimmingCharacters(in: .whitespacesAndNewlines))
        let matches = searchResult?.key == key ? searchResult : nil
        let review = DashboardReviewRows(categories: categories, matches: matches, selectedOnly: filters.selectedOnly, isSelected: appState.cleanupRowSelection.isSelected)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: reviewing ? 17 : 16) {
                    if appState.scanState != .idle && !isScanning {
                        header
                    }
                    Group {
                        if reviewing {
                            resultsContent(review: review, categories: categories, loading: matches == nil && !categories.isEmpty)
                        } else {
                            stateContent
                        }
                    }
                        .id(titleKey)
                        .transition(motionEnabled ? .opacity : .identity)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 19)
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity)
                .id("overview-top")
                .animation(motionEnabled ? .easeOut(duration: 0.2) : nil, value: titleKey)
            }
            .onChange(of: title) { _ in
                proxy.scrollTo("overview-top", anchor: .top)
                headingFocused = true
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if reviewing {
                selectionBar(review: review, loading: matches == nil && !categories.isEmpty)
            }
        }
        .task(id: key) {
            guard reviewing else { return }
            if filters.categoryScope != scope { filters.categoryScope = scope }
            if let result = await filters.index.match(key: key, categories: categories), !Task.isCancelled {
                searchResult = result
            }
        }
        .onAppear { filters.synchronize(scanDate: appState.lastScanDate) }
        .onChange(of: appState.lastScanDate) { filters.synchronize(scanDate: $0) }
        .onChange(of: key) { _ in visibleItemCount = 20 }
        .onChange(of: filters.selectedOnly) { _ in visibleItemCount = 20 }
        .sheet(item: $pendingReview) { selection in
            CleanupReviewSheet(selection: selection, cancel: {
                pendingReview = nil
            }, confirm: {
                pendingReview = nil
                appState.cleanReviewed(selection)
            })
        }
    }

    private var isScanning: Bool {
        if case .scanning = appState.scanState { return true }
        return false
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
            Spacer(minLength: 8)
            if appState.scanState == .completed, appState.lastCleanupCategory != nil {
                Button("Cleanup receipt") { appState.scanState = .cleaned }
                    .controlSize(.small)
                    .accessibilityIdentifier("dashboard.categoryReceipt")
            }
            if let date = appState.lastScanDate {
                HStack(spacing: 4) {
                    Text("Last scan")
                    Text(date, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .help(date.formatted())
            }
        }
    }

    private var title: LocalizedStringKey { LocalizedStringKey(titleKey) }

    private var titleKey: String {
        switch appState.scanState {
        case .idle: return "Overview"
        case .scanning: return "Scanning your Mac"
        case .completed: return appState.scanWasCancelled ? "Scan stopped" : "Scan results"
        case .cleaning: return "Cleaning selected items"
        case .cleaned: return appState.lastCleanupHadFailures ? "Some items need attention" : "Cleanup complete"
        }
    }

    private var storageStrip: some View {
        let disk = appState.diskInfo
        let volume = StartupVolumeInfo.current
        let used = max(0, disk.usedSpace - disk.purgeableSpace)
        let meter = Color(rgb: palette.dark ? 0x71B3FF : 0x3272DA)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Image(nsImage: volume.icon)
                    .resizable()
                    .frame(width: 38, height: 38)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: volume.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text("Startup disk")
                        .font(.caption)
                        .foregroundStyle(palette.secondary)
                }
                Spacer(minLength: 4)
                if disk.totalSpace > 0 {
                    Text("\(disk.formattedFree) available of \(disk.formattedTotal)")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(palette.ink)
                }
                Button {
                    refreshing = true
                    Task {
                        await appState.refreshDiskInfo()
                        refreshed = appState.diskInfo.totalSpace > 0
                        refreshing = false
                    }
                } label: {
                    Image(systemName: refreshed ? "checkmark" : "arrow.clockwise")
                        .rotationEffect(.degrees(refreshing && motionEnabled ? 180 : 0))
                        .animation(motionEnabled ? .easeOut(duration: 0.25) : nil, value: refreshing)
                        .frame(width: 23, height: 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(refreshing || refreshed)
                .task(id: refreshed) {
                    guard refreshed else { return }
                    do { try await Task.sleep(nanoseconds: 1_300_000_000) }
                    catch { return }
                    refreshed = false
                }
                .accessibilityLabel("Refresh disk information")
                .accessibilityValue(refreshed ? Text("Done") : Text(""))
                .help("Refresh disk information")
            }
            if disk.totalSpace > 0 {
                GeometryReader { geometry in
                    let total = CGFloat(disk.totalSpace)
                    HStack(spacing: 0) {
                        Rectangle().fill(LinearGradient(colors: [meter, Color(rgb: palette.dark ? 0x6EDEEE : 0x00A9D7)],
                                                        startPoint: .leading, endPoint: .trailing))
                            .frame(width: geometry.size.width * min(1, CGFloat(used) / total))
                        Rectangle().fill(Color.orange)
                            .frame(width: geometry.size.width * min(1, CGFloat(min(disk.usedSpace, disk.purgeableSpace)) / total))
                        palette.ink.opacity(0.10)
                    }
                }
                .frame(height: 12)
                .mask {
                    Canvas { context, size in
                        let count = max(1, Int(size.width / 7))
                        let step = size.width / CGFloat(count)
                        var ticks = Path()
                        for index in 0..<count {
                            let rect = CGRect(x: CGFloat(index) * step, y: 0, width: step - 1.2, height: size.height)
                            ticks.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5))
                        }
                        context.fill(ticks, with: .color(.white))
                    }
                }
                .animation(motionEnabled ? .easeOut(duration: 0.35) : nil, value: disk.freeSpace)
                .accessibilityHidden(true)
                HStack(spacing: 16) {
                    storageLegend("Used", bytes: used, color: meter)
                    if disk.purgeableSpace > 0 {
                        storageLegend("Purgeable", bytes: disk.purgeableSpace, color: Color.orange)
                            .help("Purgeable space is managed by macOS and is not included in cleanup.")
                            .accessibilityHint("Purgeable space is managed by macOS and is not included in cleanup.")
                    }
                }
            } else {
                Text("Storage details unavailable").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .workspacePanel()
    }

    private func storageLegend(_ label: LocalizedStringKey, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(label)
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(palette.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var stateContent: some View {
        switch appState.scanState {
        case .idle:
            idleContent
        case .scanning:
            ScanStudio(start: startScan, headingFocused: $headingFocused)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            progressContent
                .padding(18)
                .workspacePanel()
        case .completed:
            EmptyView()
        case .cleaning:
            if appState.isAuthorizingCleanup {
                Label("Authenticate with Touch ID or your password", systemImage: "lock")
            } else {
                ProgressView(value: appState.cleanProgress) {
                    Text("Keep PureMac open until cleanup finishes.")
                }
            }
        case .cleaned:
            receiptContent
            storageStrip
        }
    }

    private var idleContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 0) {
                ScanStudio(start: startScan, headingFocused: $headingFocused)
                scopeDisclosure
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .workspacePanel(radius: 20)
            if !appState.allResults.isEmpty {
                Button {
                    appState.scanState = .completed
                } label: {
                    Label("Review scan results", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.link)
            }
            storageStrip
            VStack(alignment: .leading, spacing: 12) {
                Text("Tools")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(palette.ink)
                    .padding(.leading, 2)
                Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        ToolShortcut(section: .spaceExplorer, detail: "Find what uses the most disk space", open: onNavigate)
                        ToolShortcut(section: .duplicates, detail: "Review files with identical contents", open: onNavigate)
                    }
                    GridRow {
                        ToolShortcut(section: .apps, detail: "Remove apps and related files", open: onNavigate)
                        ToolShortcut(section: .performance, detail: "Inspect memory and background activity", open: onNavigate)
                    }
                }
            }
            if let receipt = appState.lastCleanupReceipt {
                InlineDisclosure(isExpanded: $showsReceipt) {
                    Text("Last cleanup receipt")
                }
                .accessibilityIdentifier("dashboard.lastReceipt")
                if showsReceipt { CleanupReceiptView(receipt: receipt) }
            }
        }
    }

    private var scopeDisclosure: some View {
        VStack(alignment: .leading, spacing: 0) {
            InlineDisclosure(isExpanded: $showsScope) {
                Text("Scan scope")
                Spacer()
                Group {
                    if appState.scanCategories.count == 1, let category = appState.scanCategories.first {
                        Text(LocalizedStringKey(category.rawValue))
                    } else {
                        Text("\(appState.scanCategories.count) areas")
                    }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(palette.secondary)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.ink)
            .accessibilityIdentifier("dashboard.scopeDisclosure")
            if showsScope {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(appState.scanCategories) { category in
                        Label(LocalizedStringKey(category.rawValue), systemImage: category.icon)
                            .font(.callout)
                    }
                }
                .padding(.vertical, 10)
                .padding(.leading, 18)
            }
        }
    }

    private func startScan() {
        clearFilters()
        visibleItemCount = 20
        appState.startSmartScan()
    }

    private var progressContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ScanPathTicker(ticker: appState.scanTicker)
                Spacer()
            }
            let ranked = rankedCategories
            if let largest = ranked.first {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Found so far").font(.headline)
                    ForEach(ranked.prefix(5)) { result in
                        HStack(spacing: 10) {
                            Image(systemName: result.category.icon)
                                .foregroundStyle(result.category.color)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            Text(LocalizedStringKey(result.category.rawValue))
                                .frame(minWidth: 150, alignment: .leading)
                            GeometryReader { proxy in
                                let ratio = CGFloat(result.totalSize) / CGFloat(max(1, largest.totalSize))
                                Capsule().fill(palette.ink.opacity(0.08))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(result.category.color.gradient)
                                            .frame(width: proxy.size.width * ratio)
                                    }
                            }
                            .frame(height: 7)
                            .accessibilityHidden(true)
                            Text(result.formattedSize).monospacedDigit()
                                .frame(minWidth: 90, alignment: .trailing)
                        }
                        .font(.callout)
                        .accessibilityElement(children: .combine)
                        .transition(motionEnabled ? .opacity.combined(with: .offset(y: 4)) : .identity)
                    }
                }
                .foregroundStyle(palette.ink)
                .animation(motionEnabled ? MotionTokens.gentle : nil, value: ranked.map(\.id))
            }
        }
    }

    private var rankedCategories: [CategoryResult] {
        appState.allResults.sorted {
            if $0.totalSize == $1.totalSize { return $0.category.rawValue < $1.category.rawValue }
            return $0.totalSize > $1.totalSize
        }
    }

    private func selectionBar(review: DashboardReviewRows, loading: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(review.selected.count) of \(review.totalCount) selected")
                    .font(.headline)
                    .accessibilityIdentifier("dashboard.selection")
                if !review.selected.isEmpty {
                    Text("Estimated size: \(ByteCountFormatter.string(fromByteCount: review.selectedBytes, countStyle: .file))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if review.hiddenSelected > 0 {
                    Label("Selected outside filters: \(review.hiddenSelected)", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Tint.orange)
                        .accessibilityIdentifier("dashboard.hiddenSelection")
                }
            }
            Spacer(minLength: 4)
            Button("Finish review") { appState.scanState = .idle }
                .accessibilityIdentifier("dashboard.finish")
            Button("Review selected") {
                guard !review.selected.isEmpty else { return }
                pendingReview = CleanupSelection(items: review.selected)
            }
            .buttonStyle(.borderedProminent)
            .disabled(loading || review.selected.isEmpty || appState.deviceBackupRemovalInProgress)
            .accessibilityIdentifier("dashboard.review")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 11)
        .background(palette.surface)
        .overlay(alignment: .top) { Divider() }
    }

    private func resultsContent(review: DashboardReviewRows, categories: [CategoryResult], loading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !categories.isEmpty {
                DashboardCategoryEstimates(results: categories, scope: $filters.categoryScope)
                    .padding(16)
                    .workspacePanel()
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("Search names or paths", text: $filters.query)
                            .textFieldStyle(.plain)
                            .accessibilityIdentifier("dashboard.search")
                        if !filters.query.isEmpty {
                            Button { filters.query = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.16)).allowsHitTesting(false) }
                    Toggle("Selected only", isOn: $filters.selectedOnly)
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("dashboard.selectedOnly")
                }
                HStack(spacing: 10) {
                    Picker("Review by", selection: $filters.byCategory) {
                        Text("Largest items").tag(false)
                        Text("By category").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer(minLength: 2)
                    if hasFilters {
                        Button("Clear filters", action: clearFilters)
                            .buttonStyle(.link)
                            .accessibilityIdentifier("dashboard.clearFilters")
                    }
                    if !loading {
                        Text("Matching items: \(review.visible.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("dashboard.visibleCount")
                    }
                }
                if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if review.visible.isEmpty {
                    Text("No matching files").font(.headline).padding(.vertical, 8)
                } else if filters.byCategory {
                    categoryRows(review: review)
                } else {
                    itemRows(review.visible)
                }
            } else {
                Label(appState.scanWasCancelled ? "No results yet" : "Nothing to clean",
                      systemImage: appState.scanWasCancelled ? "stop.circle" : "checkmark.circle")
                    .font(.title3.weight(.semibold))
                Text(appState.scanWasCancelled
                     ? "No reclaimable items were found before the scan stopped."
                     : "No reclaimable items were found in the areas checked.")
                    .foregroundStyle(.secondary)
            }
            if !appState.hasFullDiskAccess {
                HStack(spacing: 10) {
                    Image(systemName: "lock").accessibilityHidden(true)
                    Text("Protected caches and app containers will be skipped.")
                        .font(.callout)
                    Spacer()
                    Button("Set up") {
                        PermissionCoordinator.shared.requestAccess(context: .general) { appState.checkFullDiskAccess() }
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel("Set up Full Disk Access")
                }
                .foregroundStyle(.secondary)
            }
            Button("Scan again", action: startScan)
                .disabled(appState.deviceBackupRemovalInProgress || appState.restoringCleanupItem != nil)
                .accessibilityIdentifier("dashboard.rescan")
        }
    }

    private var hasFilters: Bool {
        !filters.query.isEmpty || filters.selectedOnly || filters.categoryScope != nil
    }

    private func clearFilters() {
        filters.clear()
    }

    private func bulkToggle(for items: [CleanableItem], summary: DashboardBulkSelection) -> some View {
        let action: LocalizedStringKey = summary.allSelected ? "Deselect All" : "Select All"
        let allSelected = Binding(
            get: { summary.allSelected },
            set: { appState.setSelection($0, for: items) }
        )
        return Toggle(action, sources: [allSelected, .constant(summary.count > 0)], isOn: \.self)
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(summary.isDisabled)
            .help(Text(action))
    }

    private func itemRows(_ items: [CleanableItem]) -> some View {
        let summary = DashboardBulkSelection(items: items, selection: appState.cleanupRowSelection)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                Text("Category").frame(width: 112, alignment: .leading)
                Text("Size").frame(width: 76, alignment: .trailing)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 42)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .overlay(alignment: .leading) {
                bulkToggle(for: items, summary: summary)
                    .accessibilityIdentifier("dashboard.selectAll")
                    .padding(.leading, 4)
            }
            Divider()
            ForEach(items.prefix(visibleItemCount)) { item in
                DashboardItemRow(item: item, available: appState.isCleanupItemAvailable(item), selected: appState.itemBinding(for: item))
                Divider()
            }
            if items.count > visibleItemCount {
                Button("Show more items") { visibleItemCount += 20 }
                    .padding(.top, 10)
            }
        }
    }

    private func categoryRows(review: DashboardReviewRows) -> some View {
        let grouped = Dictionary(grouping: review.visible, by: \.category)
        let availability = appState.cleanupRowSelection
        return VStack(spacing: 0) {
            ForEach(rankedCategories) { result in
                if let items = grouped[result.category] {
                    let summary = DashboardBulkSelection(items: items, selection: availability)
                    HStack(spacing: 12) {
                        bulkToggle(for: items, summary: summary)
                            .accessibilityLabel(Text(LocalizedStringKey(result.category.rawValue)))
                        Button {
                            onNavigate(.cleaning(result.category))
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(LocalizedStringKey(result.category.rawValue)).font(.headline)
                                    Text("\(summary.count) of \(items.count) selected")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.size }, countStyle: .file))
                                    .monospacedDigit()
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 9)
                    Divider()
                }
            }
        }
    }

    private var receiptContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if !appState.allResults.isEmpty {
                    Button("Return to results") { appState.scanState = .completed }
                        .buttonStyle(.borderedProminent)
                        .tint(Tint.accent)
                        .accessibilityIdentifier("dashboard.remaining")
                }
                Button("Done") { appState.scanState = .idle }
                    .accessibilityIdentifier("dashboard.finish")
            }
            if let receipt = appState.lastCleanupReceipt {
                CleanupReceiptView(receipt: receipt)
            } else if let error = appState.cleanError {
                Text(error).foregroundStyle(.secondary)
            }
        }
    }
}

struct DashboardBulkSelection {
    private(set) var count = 0
    private var canSelectMore = false
    var allSelected: Bool { count > 0 && !canSelectMore }
    var isDisabled: Bool { count == 0 && !canSelectMore }

    init(items: [CleanableItem], selection: CleanupRowSelection) {
        for item in items {
            if selection.isSelected(item) {
                count += 1
            } else if !item.selectOnlyByHand && selection.isAvailable(item) {
                canSelectMore = true
            }
        }
    }
}

private struct DashboardItemRow: View {
    let item: CleanableItem
    let available: Bool
    @Binding var selected: Bool
    @State private var expanded = false
    @EnvironmentObject private var appState: AppState

    private var itemURL: URL { URL(fileURLWithPath: item.path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Toggle(item.name, isOn: $selected)
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .disabled(!available)
                    .accessibilityHint(item.selectOnlyByHand ? Text("Select individually") : Text(""))
                InlineDisclosure(isExpanded: $expanded, alignment: .firstTextBaseline, spacing: 3) {
                    rowLabel
                }
            }
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text(LocalizedStringKey(item.category.description))
                    if !item.path.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: item.path).font(.caption.monospaced()).textSelection(.enabled)
                            Spacer(minLength: 8)
                            Button { reveal() } label: { Image(systemName: "arrow.up.forward.square") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help("Reveal in Finder")
                                .accessibilityLabel("Reveal \(item.name) in Finder")
                        }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 38)
                .padding(.vertical, 5)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .contextMenu {
            if !item.path.isEmpty {
                Button("Reveal in Finder") { reveal() }
                Button("Copy path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.path, forType: .string)
                }
                Divider()
                Button("Always exclude from cleanup") { appState.excludeFromCleanup(item) }
                    .disabled(appState.scanState.isActive)
            }
        }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([itemURL])
    }

    private var rowLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(verbatim: item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(item.name)
                    if item.selectOnlyByHand {
                        Image(systemName: "hand.raised")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Select individually")
                            .accessibilityHidden(true)
                    }
                }
                if !available {
                    Text("Changed since review. Scan again to review this item.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(LocalizedStringKey(item.category.rawValue))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 112, alignment: .leading)
            Text(item.formattedSize)
                .monospacedDigit()
                .frame(width: 76, alignment: .trailing)
        }
    }
}

private struct ScanPathTicker: View {
    @ObservedObject var ticker: ScanProgressTicker
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
            Text(ticker.path.isEmpty ? String(localized: "Preparing the next area…") : ticker.path)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.callout.monospaced())
        .foregroundStyle(WorkspacePalette(scheme).secondary)
        .accessibilityLabel("Current scan path")
        .accessibilityValue(ticker.path)
    }
}

struct DashboardSearchKey: Equatable {
    let categories: [UUID]
    let scope: CleaningCategory?
    let text: String
}

struct DashboardSearchResult {
    let key: DashboardSearchKey
    let items: [CleanableItem]
    let matchingIDs: Set<UUID>?
}

actor DashboardResultIndex {
    private var sourceIDs: [UUID] = []
    private var sorted: [CleanableItem] = []

    func match(key: DashboardSearchKey, categories: [CategoryResult]) -> DashboardSearchResult? {
        guard !Task.isCancelled else { return nil }
        if key.categories != sourceIDs {
            let items = categories.flatMap(\.items).sorted { left, right in
                if left.size != right.size { return left.size > right.size }
                let comparison = left.name.localizedStandardCompare(right.name)
                return comparison == .orderedSame ? left.path < right.path : comparison == .orderedAscending
            }
            guard !Task.isCancelled else { return nil }
            sorted = items
            sourceIDs = key.categories
        }
        if key.scope == nil && key.text.isEmpty {
            return DashboardSearchResult(key: key, items: sorted, matchingIDs: nil)
        }
        var items: [CleanableItem] = []
        var ids: Set<UUID> = []
        for item in sorted {
            if Task.isCancelled { return nil }
            guard key.scope == nil || item.category == key.scope else { continue }
            if !key.text.isEmpty && !item.name.localizedStandardContains(key.text) && !item.path.localizedStandardContains(key.text) {
                continue
            }
            items.append(item)
            ids.insert(item.id)
        }
        return DashboardSearchResult(key: key, items: items, matchingIDs: ids)
    }
}

struct DashboardReviewRows {
    let totalCount: Int
    let selected: [CleanableItem]
    let selectedIDs: Set<UUID>
    let selectedBytes: Int64
    let hiddenSelected: Int
    let visible: [CleanableItem]

    init(categories: [CategoryResult], matches: DashboardSearchResult?, selectedOnly: Bool, isSelected: (CleanableItem) -> Bool) {
        totalCount = categories.reduce(0) { $0 + $1.itemCount }
        let chosen = categories.flatMap { $0.items.filter(isSelected) }
        let ids = Set(chosen.map(\.id))
        selected = chosen
        selectedIDs = ids
        selectedBytes = chosen.reduce(0) { $0 + $1.size }
        if let matchingIDs = matches?.matchingIDs {
            hiddenSelected = ids.reduce(0) { $0 + (matchingIDs.contains($1) ? 0 : 1) }
        } else {
            hiddenSelected = 0
        }
        let items = matches?.items ?? []
        visible = selectedOnly ? items.filter { ids.contains($0.id) } : items
    }
}

private struct DashboardCategoryEstimates: View {
    let results: [CategoryResult]
    @Binding var scope: CleaningCategory?

    var body: some View {
        let ranked = results.sorted {
            if $0.totalSize == $1.totalSize { return $0.category.rawValue < $1.category.rawValue }
            return $0.totalSize > $1.totalSize
        }
        let largest = max(ranked.first?.totalSize ?? 0, 1)
        let featured = featuredCategories(ranked)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("Category estimates")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("By category", selection: $scope) {
                    Text("All categories").tag(Optional<CleaningCategory>.none)
                    ForEach(ranked) { result in
                        Text(LocalizedStringKey(result.category.rawValue)).tag(Optional(result.category))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("dashboard.category")
            }
            ForEach(featured) { result in
                let category = result.category
                let focused = category == scope
                Button {
                    scope = focused ? nil : category
                } label: {
                    HStack(spacing: 10) {
                        HStack(spacing: 7) {
                            Image(systemName: focused ? "checkmark" : category.icon)
                                .font(.caption)
                                .foregroundStyle(category.color)
                                .frame(width: 15)
                                .accessibilityHidden(true)
                            Text(LocalizedStringKey(category.rawValue)).lineLimit(1)
                        }
                        .frame(width: 154, alignment: .leading)
                        .foregroundStyle(focused ? Color.accentColor : .primary)
                        GeometryReader { geometry in
                            Rectangle()
                                .fill(category.color)
                                .frame(width: geometry.size.width * CGFloat(result.totalSize) / CGFloat(largest))
                        }
                        .frame(height: 7)
                        .background(category.color.opacity(focused ? 0.20 : 0.08))
                        .clipShape(Capsule())
                        .accessibilityHidden(true)
                        Text(result.formattedSize)
                            .monospacedDigit()
                            .frame(width: 76, alignment: .trailing)
                    }
                    .font(.callout)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(focused ? .isSelected : [])
                .accessibilityIdentifier("dashboard.scope.\(category.id)")
            }
        }
        .help("Each bar compares its category with the largest estimate. Categories can overlap.")
    }

    private func featuredCategories(_ ranked: [CategoryResult]) -> [CategoryResult] {
        var featured = Array(ranked.prefix(3))
        if let scope, !featured.contains(where: { $0.category == scope }),
           let scoped = ranked.first(where: { $0.category == scope }) {
            featured[featured.count - 1] = scoped
        }
        return featured
    }
}

final class DashboardResultsFilters: ObservableObject {
    @Published var query = ""
    @Published var categoryScope: CleaningCategory?
    @Published var selectedOnly = false
    @Published var byCategory = false
    let index = DashboardResultIndex()
    private var lastScanDate: Date?

    func clear() {
        if !query.isEmpty { query = "" }
        if selectedOnly { selectedOnly = false }
        if categoryScope != nil { categoryScope = nil }
    }

    func synchronize(scanDate: Date?) {
        guard lastScanDate != scanDate else { return }
        lastScanDate = scanDate
        clear()
    }
}
