import AppKit
import SwiftUI

@MainActor
final class DuplicateFinderViewModel: ObservableObject {
    enum ScreenState: Equatable {
        case idle
        case scanning
        case finished
        case failed(String)
    }

    private let finder: DuplicateFinder
    @Published private(set) var state: ScreenState = .idle
    @Published private(set) var result: DuplicateScanResult? {
        didSet {
            rebuildListRows()
            cloudFileIDs = Set((result?.groups ?? []).lazy.flatMap(\.files).filter { $0.storage != .local }.map(\.url))
        }
    }
    private var cloudFileIDs: Set<URL> = []
    @Published private(set) var selectedFolder: URL?
    @Published private(set) var progress = DuplicateScanProgress(
        phase: .discovering,
        filesInspected: 0,
        filesToHash: 0,
        filesHashed: 0,
        bytesHashed: 0,
        currentURL: nil
    )
    /// Change only through the selection methods below, which keep the totals in step.
    @Published private(set) var selectedIDs: Set<URL> = []
    /// Bytes selected. Every file in a group has the group's size, so this updates per click.
    private(set) var selectedSize: Int64 = 0
    /// Groups whose copies (every file but the keeper) are all selected.
    private var fullySelectedGroupIDs: Set<String> = []
    @Published var expandedGroupIDs: Set<String> = [] {
        didSet { rebuildListRows() }
    }
    /// One entry per list row: a header per group, plus the files of expanded groups.
    /// Kept flat so the List sees one view per element and updates only visible rows.
    private(set) var listRows: [DuplicateListRow] = []
    private var scanGeneration = UUID()
    private(set) var scanTask: Task<Void, Never>?
    private(set) var trashTask: Task<Void, Never>?
    @Published private(set) var isMovingToTrash = false
    @Published var actionMessage: DuplicateActionMessage?

    init(finder: DuplicateFinder = DuplicateFinder()) {
        self.finder = finder
    }

    func groupCandidatesSelected(_ group: DuplicateGroup) -> Bool {
        fullySelectedGroupIDs.contains(group.id)
    }

    enum Removal { case trash, removeDownloads, both }

    /// What the selection does: iCloud copies only lose their download.
    var removal: Removal {
        if cloudFileIDs.isDisjoint(with: selectedIDs) { return .trash }
        return cloudFileIDs.isSuperset(of: selectedIDs) ? .removeDownloads : .both
    }

    func isSelected(_ url: URL) -> Bool {
        selectedIDs.contains(url)
    }

    func toggleGroupSelection(_ group: DuplicateGroup) {
        guard !isMovingToTrash, let group = result?.groups.first(where: { $0.id == group.id }) else { return }
        var selection = selectedIDs
        if fullySelectedGroupIDs.contains(group.id) {
            for file in group.files.dropFirst() where selection.remove(file.url) != nil {
                selectedSize -= group.fileSize
            }
            fullySelectedGroupIDs.remove(group.id)
        } else {
            for file in group.files.dropFirst() where selection.insert(file.url).inserted {
                selectedSize += group.fileSize
            }
            fullySelectedGroupIDs.insert(group.id)
        }
        selectedIDs = selection
    }

    func setSelected(_ url: URL, in group: DuplicateGroup, _ selected: Bool) {
        guard !isMovingToTrash, let group = result?.groups.first(where: { $0.id == group.id }),
              url != group.keeper.url, group.contains(url) else { return }
        var selection = selectedIDs
        if selected {
            guard selection.insert(url).inserted else { return }
            selectedSize += group.fileSize
        } else {
            guard selection.remove(url) != nil else { return }
            selectedSize -= group.fileSize
        }
        selectedIDs = selection
        refreshFullySelected(group)
    }

    func selectAllCopies() {
        guard !isMovingToTrash, let result else { return }
        fullySelectedGroupIDs = Set(result.groups.map(\.id))
        selectedSize = result.reclaimableSize
        selectedIDs = Set(result.groups.flatMap { $0.files.dropFirst().map(\.url) })
    }

    func clearSelection() {
        guard !isMovingToTrash else { return }
        resetSelection()
    }

    func keep(_ url: URL, in groupID: String) {
        guard !isMovingToTrash, var updated = result,
              let index = updated.groups.firstIndex(where: { $0.id == groupID }),
              let group = updated.groups[index].keeping(url) else { return }
        if selectedIDs.contains(url) {
            selectedIDs.remove(url)
            selectedSize -= group.fileSize
        }
        updated.groups[index] = group
        result = updated
        refreshFullySelected(group)
    }

    private func refreshFullySelected(_ group: DuplicateGroup) {
        if group.files.dropFirst().allSatisfy({ selectedIDs.contains($0.url) }) {
            fullySelectedGroupIDs.insert(group.id)
        } else {
            fullySelectedGroupIDs.remove(group.id)
        }
    }

    private func resetSelection() {
        selectedSize = 0
        fullySelectedGroupIDs.removeAll()
        if !selectedIDs.isEmpty { selectedIDs.removeAll() }
    }

    /// Full recount, for the rare changes that touch many groups at once.
    private func recountSelection() {
        let groups = result?.groups ?? []
        var size: Int64 = 0
        var full: Set<String> = []
        for group in groups {
            let selectedCopies = group.files.dropFirst().filter { selectedIDs.contains($0.url) }.count
            size += Int64(selectedCopies) * group.fileSize
            if selectedCopies == group.files.count - 1 { full.insert(group.id) }
        }
        selectedSize = size
        fullySelectedGroupIDs = full
    }

    func cancelScan() {
        guard state == .scanning else { return }
        scanGeneration = UUID()
        scanTask?.cancel()
        scanTask = nil
        state = .idle
    }

    func leaveReview() {
        resetSelection()
        trashTask?.cancel()
    }

    func startScan(_ folder: URL) {
        guard !isMovingToTrash else { return }
        scanTask?.cancel()
        actionMessage = nil
        let generation = UUID()
        scanGeneration = generation
        selectedFolder = folder.standardizedFileURL
        resetSelection()
        expandedGroupIDs.removeAll()
        result = nil
        progress = DuplicateScanProgress(
            phase: .discovering,
            filesInspected: 0,
            filesToHash: 0,
            filesHashed: 0,
            bytesHashed: 0,
            currentURL: folder
        )
        state = .scanning
        scanTask = Task { @MainActor [self] in
            let usesScopedAccess = folder.startAccessingSecurityScopedResource()
            defer {
                if usesScopedAccess {
                    folder.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let scanResult = try await finder.scan(folder: folder) { [self] update in
                    await MainActor.run {
                        guard self.scanGeneration == generation else { return }
                        self.progress = update
                    }
                }
                try Task.checkCancellation()
                guard scanGeneration == generation else { return }
                result = scanResult
                expandedGroupIDs = Set(scanResult.groups.prefix(3).map(\.id))
                state = .finished
            } catch is CancellationError {
                guard scanGeneration == generation else { return }
                state = .idle
            } catch {
                guard scanGeneration == generation else { return }
                state = .failed(error.localizedDescription)
            }
            if scanGeneration == generation {
                scanTask = nil
            }
        }
    }

    func moveSelectedToTrash() {
        guard !isMovingToTrash, let currentResult = result, !selectedIDs.isEmpty else { return }
        let generation = scanGeneration
        let folder = currentResult.folder
        let selectionSnapshot = selectedIDs
        isMovingToTrash = true
        trashTask = Task { @MainActor [self] in
            let usesScopedAccess = currentResult.folder.startAccessingSecurityScopedResource()
            defer {
                if usesScopedAccess {
                    currentResult.folder.stopAccessingSecurityScopedResource()
                }
                if scanGeneration == generation {
                    isMovingToTrash = false
                    trashTask = nil
                }
            }
            var movedFiles: [DuplicateFile] = []
            var keptInCloud: [DuplicateFile] = []
            var bytesFreedFromCloudFiles: Int64 = 0
            var failures: [String] = []
            for group in currentResult.groups {
                if Task.isCancelled { break }
                let groupSelection = Set(group.files.lazy.map(\.url).filter { selectionSnapshot.contains($0) })
                guard !groupSelection.isEmpty else { continue }
                do {
                    let report = try await finder.moveToTrash(group: group, selectedIDs: groupSelection)
                    movedFiles.append(contentsOf: report.trashedFiles)
                    keptInCloud.append(contentsOf: report.keptInCloud)
                    bytesFreedFromCloudFiles += report.bytesFreedFromCloudFiles
                    failures.append(contentsOf: report.failures.map { "\($0.url.lastPathComponent): \($0.message)" })
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            guard scanGeneration == generation,
                  selectedFolder == folder,
                  result?.folder == folder else { return }
            applyTrashResult(movedFiles + keptInCloud)
            let doneTitle = movedFiles.isEmpty && !keptInCloud.isEmpty
                ? String(localized: "Kept in iCloud only") : String(localized: "Moved to Trash")
            let cloudDetail = keptInCloud.isEmpty ? nil : String(localized: "\(keptInCloud.count) files were kept in iCloud. Removing their copies freed \(format(bytesFreedFromCloudFiles)) on this Mac.")
            if Task.isCancelled {
                var lines: [String] = []
                if !movedFiles.isEmpty {
                    let count = String(localized: "\(movedFiles.count) files")
                    let size = format(movedFiles.reduce(0) { $0 + $1.size })
                    lines.append("\(count) · \(size)")
                }
                if let cloudDetail { lines.append(cloudDetail) }
                if !lines.isEmpty {
                    lines.append(String(localized: "The operation was cancelled."))
                    actionMessage = DuplicateActionMessage(
                        title: doneTitle,
                        detail: lines.joined(separator: "\n")
                    )
                }
                return
            }
            if failures.isEmpty {
                let movedDetail = movedFiles.isEmpty ? nil : String(localized: "\(movedFiles.count) files totaling \(format(movedFiles.reduce(0) { $0 + $1.size })) were moved. Every protected copy remains in place.")
                actionMessage = DuplicateActionMessage(
                    title: doneTitle,
                    detail: [movedDetail, cloudDetail].compactMap { $0 }.joined(separator: "\n")
                )
            } else {
                actionMessage = DuplicateActionMessage(
                    title: movedFiles.isEmpty && keptInCloud.isEmpty ? String(localized: "Nothing was moved") : String(localized: "Some files were not moved"),
                    detail: ([cloudDetail].compactMap { $0 } + failures).joined(separator: "\n")
                )
            }
        }
    }

    private func applyTrashResult(_ movedFiles: [DuplicateFile]) {
        guard let currentResult = result else { return }
        let movedIDs = Set(movedFiles.map(\.url))
        let remainingGroups = currentResult.groups.compactMap { group -> DuplicateGroup? in
            let remaining = group.files.filter { !movedIDs.contains($0.url) }
            guard remaining.count > 1 else { return nil }
            return DuplicateGroup(digest: group.digest, files: remaining)
        }
        result = DuplicateScanResult(
            folder: currentResult.folder,
            groups: remainingGroups,
            skippedFiles: currentResult.skippedFiles,
            filesInspected: currentResult.filesInspected,
            bytesHashed: currentResult.bytesHashed
        )
        selectedIDs.subtract(movedIDs)
        recountSelection()
        expandedGroupIDs.formIntersection(Set(remainingGroups.map(\.id)))
    }

    private func rebuildListRows() {
        guard let groups = result?.groups else {
            listRows = []
            return
        }
        var rows: [DuplicateListRow] = []
        rows.reserveCapacity(groups.count)
        for group in groups {
            rows.append(DuplicateListRow(
                id: "group:" + group.id,
                group: group,
                file: nil,
                title: group.keeper.url.lastPathComponent
            ))
            guard expandedGroupIDs.contains(group.id) else { continue }
            for file in group.files {
                rows.append(DuplicateListRow(
                    id: "file:" + group.id + ":" + file.url.path,
                    group: group,
                    file: file,
                    title: file.url.lastPathComponent
                ))
            }
        }
        listRows = rows
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct DuplicateListRow: Identifiable {
    let id: String
    let group: DuplicateGroup
    /// nil for the group header row.
    let file: DuplicateFile?
    let title: String
}

struct DuplicateFinderView: View {
    @Environment(\.interfaceMotionEnabled) private var motionEnabled
    @ObservedObject var model: DuplicateFinderViewModel
    @State private var showsTrashConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            content
            if model.result?.groups.isEmpty == false {
                Divider()
                selectionBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Duplicate Finder")
        .confirmationDialog(
            model.removal == .trash ? "Move selected duplicates to Trash?" : "Remove selected copies from this Mac?",
            isPresented: $showsTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button(role: model.removal == .removeDownloads ? nil : .destructive) {
                model.moveSelectedToTrash()
            } label: {
                removalLabel
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            switch model.removal {
            case .trash:
                Text("\(model.selectedIDs.count) files totaling \(format(model.selectedSize)) will be moved to Trash. The protected copy in every group stays in place.")
            case .removeDownloads:
                Text("Only the copies on this Mac are removed. The files stay in iCloud and download again when you open them.")
            case .both:
                Text("Files in iCloud stay in iCloud, and only their copies on this Mac are removed. Other files move to Trash.")
            }
        }
        .alert(item: $model.actionMessage) { message in
            Alert(
                title: Text(message.title),
                message: Text(message.detail),
                dismissButton: .default(Text("OK"))
            )
        }
    }

    @ViewBuilder private var removalLabel: some View {
        switch model.removal {
        case .trash: Text("Move to Trash")
        case .removeDownloads: Text("Remove Local Copy Only")
        case .both: Text("Remove Selected (\(model.selectedIDs.count))")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ToolArtwork(section: .duplicates, size: 49)
            VStack(alignment: .leading, spacing: 4) {
                Text("Duplicate Finder").font(.title2.weight(.semibold))
                if let folder = model.selectedFolder {
                    Label(folder.path, systemImage: "folder")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                }
            }
            Spacer(minLength: 16)
            if model.state == .scanning {
                Button("Cancel", role: .cancel) {
                    model.cancelScan()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .accessibilityHint("Stops scanning without changing any files")
            } else {
                Button {
                    chooseFolder()
                } label: {
                    Label(model.result == nil ? "Choose Folder" : "Scan Another Folder", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .disabled(model.isMovingToTrash)
                .accessibilityHint("Opens a folder picker")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle:
            idleState
        case .scanning:
            scanningState
        case .failed(let message):
            failureState(message)
        case .finished:
            if let result = model.result, result.groups.isEmpty {
                emptyResult(result)
            } else if let result = model.result {
                resultContent(result)
            } else {
                idleState
            }
        }
    }

    private var idleState: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
            Text("Find copies that are exactly the same").font(.headline)
            Text("Choose a folder. PureMac compares file sizes and SHA-256 content hashes. Nothing is selected or removed automatically.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 390)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var scanningState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.progress.phase == .discovering ? "Looking through files" : "Verifying possible matches")
                .font(.headline)
            ProgressView(value: model.progress.fractionCompleted)
                .progressViewStyle(.linear)
            Text(progressSummary).font(.callout.monospacedDigit())
            if let currentURL = model.progress.currentURL {
                Text(verbatim: currentURL.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: 460)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failureState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Label("Scan could not finish", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let folder = model.selectedFolder {
                Button("Try Again") { model.startScan(folder) }
                    .disabled(model.isMovingToTrash)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func emptyResult(_ result: DuplicateScanResult) -> some View {
        VStack(spacing: 8) {
            Label("No exact duplicates found", systemImage: "checkmark.circle")
                .font(.headline)
            Text("Inspected \(result.filesInspected.formatted()) files in \(result.folder.lastPathComponent). \(skippedSummary(result.skippedFiles))")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Button("Scan Again") { model.startScan(result.folder) }
                .disabled(model.isMovingToTrash)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func resultContent(_ result: DuplicateScanResult) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(String(localized: "\(format(result.reclaimableSize)) reviewable"))
                    .font(.headline)
                LabeledContent("Duplicate groups", value: result.groups.count.formatted())
                    .fixedSize()
                LabeledContent("Matching files", value: result.duplicateFileCount.formatted())
                    .fixedSize()
                Spacer(minLength: 2)
                Button {
                    model.startScan(result.folder)
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(model.isMovingToTrash)
            }
            .font(.callout)
            .monospacedDigit()
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            Divider()
            List {
                ForEach(model.listRows) { row in
                    if let file = row.file {
                        fileRow(file, in: row.group)
                            .listRowSeparator(.visible)
                    } else {
                        groupHeader(row)
                            .listRowBackground(Color.primary.opacity(0.045))
                    }
                }
                if !result.skippedFiles.isEmpty {
                    skippedItems(result.skippedFiles)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 32)
        }
    }

    private func groupHeader(_ row: DuplicateListRow) -> some View {
        let group = row.group
        return DuplicateGroupHeader(
            title: row.title,
            fileCount: group.files.count,
            fileSize: group.fileSize,
            isExpanded: model.expandedGroupIDs.contains(group.id),
            copiesSelected: model.groupCandidatesSelected(group),
            isDisabled: model.isMovingToTrash,
            motionEnabled: motionEnabled,
            toggleExpanded: { toggleExpanded(group) },
            toggleSelection: { model.toggleGroupSelection(group) }
        )
        .equatable()
    }

    private func fileRow(_ file: DuplicateFile, in group: DuplicateGroup) -> some View {
        let keeper = file.url == group.keeper.url
        return HStack(spacing: 9) {
            if keeper {
                Image(systemName: "lock")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityLabel("Protected copy")
            } else {
                Toggle("", isOn: selectionBinding(for: file.url, in: group))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .frame(width: 18)
                    .disabled(model.isMovingToTrash)
                    .accessibilityLabel("Select \(file.url.lastPathComponent)")
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.url.lastPathComponent)
                    .font(.body)
                    .lineLimit(1)
                Text(verbatim: file.url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file.url.path)
            }
            Spacer(minLength: 4)
            if file.storage != .local {
                Image(systemName: "icloud")
                    .foregroundStyle(.secondary)
                    .help("In iCloud")
                    .accessibilityLabel("In iCloud")
            }
            if let modifiedAt = file.modifiedAt {
                Text(modifiedAt, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Group {
                if keeper {
                    Text("Protected copy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Keep This Copy") {
                        withAnimation(motionEnabled ? MotionTokens.snappy : nil) {
                            model.keep(file.url, in: group.id)
                        }
                    }
                    .accessibilityValue(Text(verbatim: file.url.path))
                    .controlSize(.small)
                    .disabled(model.isMovingToTrash)
                }
            }
            .frame(minWidth: 84, alignment: .trailing)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Image(systemName: "arrow.forward.square")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Reveal \(file.url.lastPathComponent) in Finder")
            .help("Reveal in Finder")
        }
        .padding(.leading, 14)
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func skippedItems(_ skippedFiles: [DuplicateSkippedFile]) -> some View {
        DisclosureGroup {
            VStack(spacing: 8) {
                ForEach(skippedFiles) { file in
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(Tint.orange)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.url.path)
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(file.detail.map { "\(file.reason.label): \($0)" } ?? file.reason.label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([file.url])
                        } label: {
                            Image(systemName: "arrow.forward.square")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reveal skipped item in Finder")
                    }
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Skipped items")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(skippedFiles.count) unsafe or unavailable items were not scanned")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.selectedIDs.isEmpty ? "Nothing selected" : "\(model.selectedIDs.count) selected")
                    .font(.callout.weight(.medium))
                if !model.selectedIDs.isEmpty {
                    Group {
                        if model.removal == .trash {
                            Text("\(format(model.selectedSize)) will move to Trash")
                        } else {
                            Text("\(format(model.selectedSize)) · Files in iCloud stay in iCloud")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            Spacer(minLength: 4)
            Button("Select All Copies") { model.selectAllCopies() }
                .disabled(model.isMovingToTrash)
            if !model.selectedIDs.isEmpty {
                Button("Clear Selection") { model.clearSelection() }
                    .disabled(model.isMovingToTrash)
            }
            Button(role: .destructive) {
                showsTrashConfirmation = true
            } label: {
                if model.isMovingToTrash {
                    ProgressView().controlSize(.small)
                } else {
                    Label { removalLabel } icon: {
                        Image(systemName: model.removal == .removeDownloads ? "icloud" : "trash")
                    }
                }
            }
            .disabled(model.selectedIDs.isEmpty || model.isMovingToTrash || model.state == .scanning)
            .accessibilityHint("Shows a confirmation before moving the selected copies")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private var progressSummary: String {
        switch model.progress.phase {
        case .discovering:
            return String(localized: "\(model.progress.filesInspected.formatted()) files inspected")
        case .hashing:
            return String(localized: "\(model.progress.filesHashed.formatted()) of \(model.progress.filesToHash.formatted()) candidates · \(format(model.progress.bytesHashed)) verified")
        }
    }

    private func selectionBinding(for url: URL, in group: DuplicateGroup) -> Binding<Bool> {
        Binding(
            get: { model.isSelected(url) },
            set: { model.setSelected(url, in: group, $0) }
        )
    }

    private func toggleExpanded(_ group: DuplicateGroup) {
        withAnimation(motionEnabled ? MotionTokens.gentle : nil) {
            if model.expandedGroupIDs.contains(group.id) {
                model.expandedGroupIDs.remove(group.id)
            } else {
                model.expandedGroupIDs.insert(group.id)
            }
        }
    }

    private func chooseFolder() {
        guard !model.isMovingToTrash else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a folder to check for duplicate files")
        panel.prompt = String(localized: "Scan Folder")
        panel.message = String(localized: "PureMac reads the selected folder and does not change anything during a scan.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let folder = panel.url {
            model.startScan(folder)
        }
    }

    private func skippedSummary(_ skippedFiles: [DuplicateSkippedFile]) -> String {
        skippedFiles.isEmpty
            ? String(localized: "Every eligible file was checked.")
            : String(localized: "\(skippedFiles.count) unsafe or unavailable items were skipped.")
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// A group's header row. Equatable on its displayed values, so SwiftUI skips the
/// body of every header a click did not change.
///
/// `==` ignores the closures, so a skipped header keeps the closures from an
/// earlier render. Anything those closures read besides the group must be a
/// compared field, as `motionEnabled` is for `toggleExpanded`.
private struct DuplicateGroupHeader: View, Equatable {
    let title: String
    let fileCount: Int
    let fileSize: Int64
    let isExpanded: Bool
    let copiesSelected: Bool
    let isDisabled: Bool
    let motionEnabled: Bool
    let toggleExpanded: () -> Void
    let toggleSelection: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title
            && lhs.fileCount == rhs.fileCount
            && lhs.fileSize == rhs.fileSize
            && lhs.isExpanded == rhs.isExpanded
            && lhs.copiesSelected == rhs.copiesSelected
            && lhs.isDisabled == rhs.isDisabled
            && lhs.motionEnabled == rhs.motionEnabled
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggleExpanded) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(isExpanded ? .degrees(90) : .zero)
                        .frame(width: 12)
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse duplicate group" : "Expand duplicate group")
            .accessibilityValue(Text(verbatim: title))
            Text("\(fileCount) exact copies · \(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)) each")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(copiesSelected ? "Clear" : "Select copies", action: toggleSelection)
                .controlSize(.small)
                .disabled(isDisabled)
        }
        .padding(.vertical, 3)
    }
}

struct DuplicateActionMessage: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
}
