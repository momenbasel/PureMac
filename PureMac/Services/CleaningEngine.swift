import Foundation

actor CleaningEngine {
    private let fileManager = FileManager.default
    /// Always symlink-resolved so allow-listed roots agree with ScanEngine and
    /// XcodeBuildMCPDerivedDataSupport path checks on symlinked homes.
    private let homeDirectory: URL
    private let binaryThinner = BinaryThinner()
    private let devTools: DevToolCacheEnvironment
    private let cloudFiles: CloudFiles

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        devToolEnvironment: DevToolCacheEnvironment = .live,
        cloudFiles: CloudFiles = .live
    ) {
        self.cloudFiles = cloudFiles
        self.homeDirectory = XcodeBuildMCPDerivedDataSupport.canonicalHomeDirectory(homeDirectory)
        self.devTools = devToolEnvironment
    }

    struct CleaningResult {
        var freedSpace: Int64 = 0
        var itemsCleaned: Int = 0
        var errors: [String] = []
        var cleanedPaths: Set<String> = []
        /// Destination paths returned by FileManager.trashItem. Keeping these
        /// lets callers and tests distinguish recoverable Trash moves from
        /// irreversible removals.
        var trashedPaths: Set<String> = []
        // Items that user-level FileManager.removeItem refused with EACCES /
        // EPERM. These are root-owned and need an admin-privileged second
        // pass via cleanWithAdminPrivileges(items:).
        var requiresAdmin: [CleanableItem] = []
        // Paths skipped because they are SIP-protected or immutable (see
        // FileProtection). Deleting these fails even as root, so they are
        // recorded here — not in errors — and must never trigger the
        // "Couldn't clean everything" alert.
        var protectedPaths: Set<String> = []
        var skippedProtected: Int { protectedPaths.count }
        // Paths deliberately left alone because the owning tool is busy (uv
        // cache locked, Gradle running). The reason is in `errors`; unlike a
        // survivor, Full Disk Access cannot fix these, so they must not raise
        // the Grant Access prompt.
        var skippedPaths: Set<String> = []
        var receiptRows: [CleanupReceipt.Row] = []
        var permissionDenied: Set<UUID> = []

        mutating func merge(_ other: Self) {
            freedSpace += other.freedSpace
            itemsCleaned += other.itemsCleaned
            errors.append(contentsOf: other.errors)
            cleanedPaths.formUnion(other.cleanedPaths)
            trashedPaths.formUnion(other.trashedPaths)
            protectedPaths.formUnion(other.protectedPaths)
            skippedPaths.formUnion(other.skippedPaths)
            permissionDenied.formUnion(other.permissionDenied)
            requiresAdmin.append(contentsOf: other.requiresAdmin)
            receiptRows.append(contentsOf: other.receiptRows)
        }
    }

    // MARK: - Public API

    func cleanItems(_ items: [CleanableItem], progressHandler: @Sendable (Double) -> Void) async -> CleaningResult {
        var result = CleaningResult()
        let exclusions = CleanupExclusions.paths()
        for (index, item) in items.enumerated() {
            var single = checkedIdentityResult(for: item) ?? CleaningResult()
            if single.receiptRows.isEmpty {
                single = await cleanItem(item, exclusions: exclusions)
                if single.requiresAdmin.isEmpty && single.receiptRows.isEmpty {
                    let disposition: CleanupDisposition
                    if single.protectedPaths.contains(item.path) {
                        disposition = .protected
                    } else if single.skippedPaths.contains(item.path) || CleanupExclusions.excludes(item.path, paths: exclusions) {
                        disposition = .skipped
                    } else if !single.errors.isEmpty {
                        disposition = .failed
                    } else if single.cleanedPaths.contains(item.path) {
                        let operation = CleanupOperation(item, homeDirectory: homeDirectory)
                        if operation == .trash && single.itemsCleaned > 0 {
                            disposition = .trashed
                        } else if single.itemsCleaned > 0 || item.isActionItem {
                            disposition = operation == .delete ? .removed : .completed
                        } else {
                            disposition = .missing
                        }
                    } else {
                        disposition = .skipped
                    }
                    single.receiptRows.append(.init(
                        item: item, disposition: disposition,
                        bytes: disposition == .trashed ? item.size : single.freedSpace,
                        detail: single.errors.first, trashPath: single.trashedPaths.first
                    ))
                }
            }
            result.merge(single)
            progressHandler(Double(index + 1) / Double(items.count))
        }
        return result
    }

    func putBack(_ recovery: TrackedTrashMove) throws {
        let path = recovery.originalURL.path
        guard XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(path, homeDirectory: homeDirectory) else {
            throw TrackedTrashMove.Failure.unavailable
        }
        if XcodeBuildMCPDerivedDataSupport.workspaceKey(forManagedDerivedDataPath: path, homeDirectory: homeDirectory) != nil {
            guard let lock = XcodeBuildMCPDerivedDataSupport.acquireLifecycleLock(
                forManagedDerivedDataPath: path, homeDirectory: homeDirectory, createParentIfMissing: false
            ) else { throw TrackedTrashMove.Failure.workspaceBusy }
            defer { XcodeBuildMCPDerivedDataSupport.releaseLifecycleLock(lock) }
            try recovery.putBack()
        } else {
            try recovery.putBack()
        }
    }

    private func checkedIdentityResult(for item: CleanableItem) -> CleaningResult? {
        guard let expected = item.reviewedIdentity else { return nil }
        let current = CleanupFileIdentity.read(item)
        var result = CleaningResult()
        if current == .missing {
            result.cleanedPaths.insert(item.path)
            result.receiptRows = [.init(item: item, disposition: .missing)]
        } else if current == .unreadable || expected == .unreadable || current != expected {
            return changedResult(for: item, unreadable: current == .unreadable || expected == .unreadable)
        } else {
            return nil
        }
        return result
    }

    private func changedResult(for item: CleanableItem, unreadable: Bool) -> CleaningResult {
        let detail = unreadable
            ? String(localized: "Could not verify this item.")
            : String(localized: "Changed since review. Scan again to review this item.")
        var result = CleaningResult()
        result.skippedPaths.insert(item.path)
        result.receiptRows = [.init(item: item, disposition: .skipped, detail: detail, requiresRescan: true)]
        return result
    }

    /// Handles an item that is in iCloud. nil means it is only on this Mac and
    /// may be deleted. The state read now decides, so an item that joined iCloud
    /// after the scan is never deleted, and a failure leaves it as it was.
    private func resultUnlessLocal(_ item: CleanableItem) -> CleaningResult? {
        guard CleaningCategory.inUserFolders.contains(item.category) else { return nil }
        let url = URL(fileURLWithPath: item.path)
        let storage = cloudFiles.storage(url)
        guard storage == item.storage, storage != .cloudOnly else {
            return changedResult(for: item, unreadable: storage == nil)
        }
        if storage == .local { return nil }
        var result = CleaningResult()
        do {
            let removed = try cloudFiles.removeDownload(url)
            result.freedSpace = removed.freed
            result.itemsCleaned = 1
            result.cleanedPaths.insert(item.path)
            result.receiptRows = [.init(item: item, disposition: .keptInCloud, bytes: removed.freed, detail: removed.note)]
        } catch {
            let detail = error.localizedDescription
            Logger.shared.log("Remove local copy failed: \(item.path): \(error)", level: .warning)
            result.skippedPaths.insert(item.path)
            result.receiptRows = [.init(item: item, disposition: .skipped, detail: detail)]
        }
        return result
    }

    private func cleanItem(_ item: CleanableItem, exclusions: [String]) async -> CleaningResult {
        var result = CleaningResult()
        if CleanupExclusions.excludes(item.path, paths: exclusions) {
            result.errors.append(String(localized: "Excluded from cleanup: \(item.name)"))
            return result
        }

        if item.category == .aiApps, !isSupportedAIAppPath(item.path) {
            result.errors.append("Unsupported AI app cleanup path: \(item.path)")
            return result
        }

        if item.category == .purgeableSpace {
            let purged = await purgePurgeableSpace()
            result.freedSpace += purged
            if purged > 0 { result.itemsCleaned += 1 }
            // Purgeable space is a one-shot reclaim action, not a file
            // unlink. Mark it handled so it isn't later mistaken for an
            // item that "couldn't be removed" (the purge ran regardless of
            // how much APFS chose to release). See issue #112.
            result.cleanedPaths.insert(item.path)
            return result
        }

        if item.category == .universalBinaries {
            // Thinning is a lipo rewrite plus re-sign, not a file unlink,
            // so it bypasses the delete path entirely. The item path is
            // the app bundle; the per-binary work list is re-derived here
            // so a stale scan can't strip slices that no longer exist.
            let thinOutcome = await thinUniversalBinaryItem(item)
            result.freedSpace += thinOutcome.freed
            if thinOutcome.cleaned {
                result.itemsCleaned += 1
                result.cleanedPaths.insert(item.path)
            }
            if let error = thinOutcome.error {
                result.errors.append(error)
            }
            return result
        }

        if item.category == .languageFiles {
            // Localizations are sealed into the bundle's CodeResources; a
            // plain unlink would break the app's code signature, so the
            // folder is removed through BinaryThinner's staged re-sign
            // flow instead of the delete path.
            let lprojOutcome = await removeLanguageFileItem(item)
            result.freedSpace += lprojOutcome.freed
            if lprojOutcome.cleaned {
                result.itemsCleaned += 1
                result.cleanedPaths.insert(item.path)
            }
            if let error = lprojOutcome.error {
                result.errors.append(error)
            }
            return result
        }

        if item.category == .devToolCaches {
            // Developer tool caches never take the generic unlink path:
            // each root is validated by exact match, and tools that manage
            // their own cache (uv, go) are cleaned through their CLI.
            let outcome = await cleanDevToolCache(item)
            result.freedSpace += outcome.freed
            if outcome.removed { result.itemsCleaned += 1 }
            if outcome.handled { result.cleanedPaths.insert(item.path) }
            if outcome.skipped { result.skippedPaths.insert(item.path) }
            if let error = outcome.error { result.errors.append(error) }
            return result
        }

        if item.category == .dockerCache && item.path.isEmpty {
            // The virtual "Docker prune" entry (empty path, like
            // purgeableSpace) reclaims space inside the Docker/OrbStack VM
            // via `docker system prune -f` — there is no file to unlink.
            let pruneOutcome = await pruneDockerSystem()
            result.freedSpace += pruneOutcome.freed
            if pruneOutcome.freed > 0 { result.itemsCleaned += 1 }
            if pruneOutcome.error == nil { result.cleanedPaths.insert(item.path) }
            if let error = pruneOutcome.error {
                result.errors.append(error)
            }
            return result
        }

        if item.category == .rustTargets {
            // `cargo clean` rather than an unlink, as requested for Rust
            // projects: cargo knows its own layout and lock files.
            if CleanupFileIdentity.read(item) == .missing {
                result.cleanedPaths.insert(item.path)
                result.receiptRows = [.init(item: item, disposition: .missing)]
                return result
            }
            if !hasUnexpectedSymlink(in: item.path), let kept = resultUnlessLocal(item) { return kept }
            let cargoOutcome = await cargoClean(item)
            result.freedSpace += cargoOutcome.freed
            if cargoOutcome.cleaned {
                result.itemsCleaned += 1
                result.cleanedPaths.insert(item.path)
            }
            if let error = cargoOutcome.error {
                result.errors.append(error)
            }
            return result
        }

        if let runtimeID = item.simctlRuntimeIdentifier {
            // Simulator runtimes live in CoreSimulator's secure storage;
            // deleting the mount path by hand leaves orphaned disk images.
            // Always go through `xcrun simctl runtime delete`.
            let deleteOutcome = await deleteSimulatorRuntime(identifier: runtimeID, reportedSize: item.size)
            result.freedSpace += deleteOutcome.freed
            if deleteOutcome.cleaned {
                result.itemsCleaned += 1
                result.cleanedPaths.insert(item.path)
            }
            if let error = deleteOutcome.error {
                result.errors.append(error)
            }
            return result
        }

        do {
            let itemURL = URL(fileURLWithPath: item.path)
            guard !hasUnexpectedSymlink(in: item.path) else {
                let msg = String(localized: "Skipped symlink or unsafe path: \(item.path)")
                Logger.shared.log(msg, level: .warning)
                result.errors.append(msg)
                return result
            }
            guard fileManager.fileExists(atPath: item.path) else {
                result.cleanedPaths.insert(item.path)
                return result
            }
            let resolvedURL = itemURL.resolvingSymlinksInPath()
            let resolved = resolvedURL.path

            // Large files surfaced by scanLargeFiles are per-file items
            // under Downloads/Documents/Desktop; those get a narrower check
            // instead of the whole-subtree allow-list.
            // languageFiles never reaches here — it is handled above via
            // the staged re-sign flow, not the delete path.
            let pathAccepted = isSafeToDelete(item: item, resolvedPath: resolved)
            guard pathAccepted else {
                let msg = String(localized: "Skipped symlink or unsafe path: \(item.path) -> \(resolved)")
                Logger.shared.log(msg, level: .warning)
                result.errors.append(msg)
                return result
            }

            // Narrow the TOCTOU window: re-resolve right before the delete
            // and require the resolved path to still match. Any concurrent
            // swap between check and delete aborts the operation.
            let reResolved = itemURL.resolvingSymlinksInPath().path
            guard reResolved == resolved, !hasUnexpectedSymlink(in: item.path) else {
                let msg = String(localized: "Aborting delete: path resolution changed between check and unlink for \(item.path)")
                Logger.shared.log(msg, level: .warning)
                result.errors.append(msg)
                return result
            }

            let isManagedDerivedData = XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
                item.path,
                homeDirectory: homeDirectory
            ) || XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
                resolved,
                homeDirectory: homeDirectory
            )
            if isManagedDerivedData {
                // The legacy shared root predates XcodeBuildMCP's
                // per-workspace lock, so only workspace DerivedData waits
                // for the lock before moving to the Trash.
                var lifecycleLock: XcodeBuildMCPDerivedDataSupport.LifecycleLock?
                if XcodeBuildMCPDerivedDataSupport.workspaceKey(
                    forManagedDerivedDataPath: resolved,
                    homeDirectory: homeDirectory
                ) != nil {
                    guard let acquired = XcodeBuildMCPDerivedDataSupport.acquireLifecycleLock(
                        forManagedDerivedDataPath: resolved,
                        homeDirectory: homeDirectory,
                        fileManager: fileManager
                    ) else {
                        let detail = String(localized: "Skipped XcodeBuildMCP DerivedData: lifecycle lock is unavailable: \(item.path)")
                        Logger.shared.log(detail, level: .warning)
                        result.errors.append(detail)
                        return result
                    }
                    lifecycleLock = acquired
                }
                defer {
                    if let lifecycleLock {
                        XcodeBuildMCPDerivedDataSupport.releaseLifecycleLock(
                            lifecycleLock,
                            fileManager: fileManager
                        )
                    }
                }
                // PureMac's safety contract is Trash-only for recoverable
                // cleanup. XcodeBuildMCP DerivedData must not be unlinked.
                if let change = checkedIdentityResult(for: item) { return change }
                let move = try TrackedTrashMove.moveToTrash(resolvedURL)
                if let trashedPath = move.trashURL?.path { result.trashedPaths.insert(trashedPath) }
                result.receiptRows.append(.init(item: item, disposition: .trashed, bytes: item.size,
                                                trashPath: move.trashURL?.path, recovery: move.recovery))
            } else {
                if let change = checkedIdentityResult(for: item) { return change }
                if let kept = resultUnlessLocal(item) { return kept }
                // With "Measure actual disk usage" off, item.size is the full size.
                let freed = item.category == .largeFiles ? FileAllocation(at: itemURL)?.bytes : nil
                try fileManager.removeItem(at: itemURL)
                result.freedSpace += freed ?? item.size
            }
            result.itemsCleaned += 1
            result.cleanedPaths.insert(item.path)
        } catch {
            let nsError = error as NSError
            let isPermissionDenied =
                (nsError.domain == NSCocoaErrorDomain &&
                    (nsError.code == NSFileWriteNoPermissionError ||
                     nsError.code == NSFileReadNoPermissionError)) ||
                (nsError.domain == NSPOSIXErrorDomain &&
                    (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)))
            if isPermissionDenied {
                result.permissionDenied.insert(item.id)
                if item.category == .nodeModules {
                    // Project folders belong to the user; a root rm -rf
                    // inside a source tree is never worth an auth prompt.
                    let detail = "node_modules cleanup requires access as the current user: \(item.path)"
                    result.errors.append(detail)
                    Logger.shared.log(detail, level: .warning)
                    return result
                }
                if item.category == .aiApps {
                    let detail = "AI app cleanup requires access as the current user: \(item.path)"
                    result.errors.append(detail)
                    Logger.shared.log(detail, level: .warning)
                    return result
                }
                if XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
                    item.path,
                    homeDirectory: homeDirectory
                ) {
                    let detail = String(localized: "Refusing administrator escalation for XcodeBuildMCP DerivedData: \(item.path)")
                    result.errors.append(detail)
                    Logger.shared.log(detail, level: .warning)
                    return result
                }
                // SIP-protected/immutable entries fail even as root, so
                // escalating them just wastes an auth prompt and produces
                // a bogus "survived admin removal" error. Record and move on.
                if FileProtection.isProtectedFromDeletion(path: item.path) {
                    result.protectedPaths.insert(item.path)
                    Logger.shared.log("Skipping SIP-protected path: \(item.path)", level: .info)
                    return result
                }
                // Defer to the admin pass — these are typically root-owned
                // system caches that the user-level process can't unlink.
                result.requiresAdmin.append(item)
                Logger.shared.log("Deferring to admin pass: \(item.path)", level: .info)
            } else {
                let detail = String(localized: "\(item.name) at \(item.path): \(error.localizedDescription)")
                result.errors.append(detail)
                Logger.shared.log("Clean failed: \(detail)", level: .error)
            }
        }

        return result
    }

    func cleanCategory(_ result: CategoryResult, progressHandler: @Sendable (Double) -> Void) async -> CleaningResult {
        let selectedItems = result.items.filter { $0.isSelected }
        return await cleanItems(selectedItems, progressHandler: progressHandler)
    }

    func cleanWithAdminPrivileges(items: [CleanableItem]) async -> CleaningResult {
        var result = CleaningResult()
        var verified: [CleanableItem] = []
        for item in items {
            if let change = checkedIdentityResult(for: item) {
                result.merge(change)
            } else {
                verified.append(item)
            }
        }
        guard !verified.isEmpty else { return result }
        var elevated = await performAdminPass(items: verified)
        let recorded = Set(elevated.receiptRows.map(\.id))
        for item in verified where !recorded.contains(item.id) {
            let disposition: CleanupDisposition
            if elevated.protectedPaths.contains(item.path) {
                disposition = .protected
            } else if elevated.skippedPaths.contains(item.path) {
                disposition = .skipped
            } else if elevated.cleanedPaths.contains(item.path) {
                disposition = .removed
            } else {
                disposition = .failed
            }
            elevated.receiptRows.append(.init(item: item, disposition: disposition,
                                               bytes: disposition == .removed ? item.size : 0))
        }
        result.merge(elevated)
        return result
    }

    private func performAdminPass(items: [CleanableItem]) async -> CleaningResult {
        var result = CleaningResult()

        Logger.shared.log("Admin pass starting with \(items.count) item(s)", level: .info)

        // Re-validate. Don't trust the caller — anything not on the allow-list
        // refuses to escalate.
        let exclusions = CleanupExclusions.paths()
        let validated: [(item: CleanableItem, resolved: String)] = items.compactMap { item in
            guard item.category != .aiApps else {
                result.errors.append("Administrator cleanup is unavailable for AI app data: \(item.name)")
                return nil
            }
            // Read again: the batch can take long enough for a file to join iCloud.
            guard item.storage == .local,
                  item.category != .largeFiles || cloudFiles.storage(URL(fileURLWithPath: item.path)) == .local else {
                result.errors.append("Administrator cleanup is unavailable for iCloud files: \(item.name)")
                return nil
            }
            guard item.category != .nodeModules, item.category != .rustTargets else {
                result.errors.append("Administrator cleanup is unavailable for project folders: \(item.name)")
                return nil
            }
            guard item.category != .devToolCaches else {
                result.errors.append("Administrator cleanup is unavailable for developer tool caches: \(item.name)")
                return nil
            }
            guard !CleanupExclusions.excludes(item.path, paths: exclusions) else { return nil }
            guard !hasUnexpectedSymlink(in: item.path) else {
                Logger.shared.log("Refusing admin escalation for symlinked path: \(item.path)", level: .warning)
                return nil
            }
            let resolved = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path
            let isManaged = XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
                item.path,
                homeDirectory: homeDirectory
            ) || XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
                resolved,
                homeDirectory: homeDirectory
            )
            guard !isManaged else {
                Logger.shared.log(
                    "Refusing administrator escalation for XcodeBuildMCP DerivedData: \(item.path)",
                    level: .warning
                )
                return nil
            }
            // languageFiles is deliberately absent: an admin rm -rf of an
            // .lproj would break the bundle's signature seal with no re-sign,
            // so those items never escalate.
            let accepted = isSafeToDelete(
                item: item,
                resolvedPath: resolved,
                includeUninstallPaths: true
            )
            if !accepted {
                Logger.shared.log("Refusing admin escalation for unsafe path: \(item.path)", level: .warning)
            }
            return accepted ? (item, resolved) : nil
        }
        guard !validated.isEmpty else {
            Logger.shared.log("Admin pass: no items survived validation", level: .warning)
            return result
        }

        let targets = validated.map { entry in
            (url: URL(fileURLWithPath: entry.resolved), identity: entry.item.reviewedIdentity ?? CleanupFileIdentity.read(entry.item))
        }
        let outcomes = guardedAdminRemoval(targets)
        for (item, resolved) in validated {
            switch outcomes[URL(fileURLWithPath: resolved)] {
            case .deleted:
                result.cleanedPaths.insert(item.path)
                result.itemsCleaned += 1
                result.freedSpace += item.size
            case .missing:
                result.receiptRows.append(.init(item: item, disposition: .missing, bytes: 0))
            case .changed:
                result.skippedPaths.insert(item.path)
                result.receiptRows.append(.init(item: item, disposition: .skipped,
                                                detail: String(localized: "Changed since review. Scan again to review this item."),
                                                requiresRescan: true))
            case .blocked:
                result.skippedPaths.insert(item.path)
            default:
                if FileProtection.isProtectedFromDeletion(path: resolved) {
                    result.protectedPaths.insert(item.path)
                } else {
                    result.errors.append(String(localized: "\(item.name) at \(item.path) survived admin removal"))
                }
            }
        }
        return result
    }

    func isEligibleForReviewedDeletion(_ file: AppRemovalFile, source: AppRemovalSource) -> Bool {
        let resolved = file.url.resolvingSymlinksInPath().path
        guard file.disposition(source: source, exclusions: CleanupExclusions.paths()) == .ready,
              cloudFiles.storage(file.url) == .local,
              !hasUnexpectedSymlink(in: file.url.path),
              !FileProtection.isProtectedFromDeletion(path: resolved),
              !XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(resolved, homeDirectory: homeDirectory)
        else { return false }
        let item = CleanableItem(name: file.url.lastPathComponent, path: file.url.path,
                                 size: 0, category: .systemJunk, isSelected: true, lastModified: nil)
        return isSafeToDelete(item: item, resolvedPath: resolved, includeUninstallPaths: true)
    }

    func removeReviewedAppFiles(_ files: [AppRemovalFile], source: AppRemovalSource) -> [URL: AppRemovalOutcome] {
        var outcomes: [URL: AppRemovalOutcome] = [:]
        var verified: [(url: URL, identity: CleanupFileIdentity)] = []
        let exclusions = CleanupExclusions.paths()
        for file in files {
            let disposition = file.disposition(source: source, exclusions: exclusions)
            guard disposition == .ready else {
                outcomes[file.url] = disposition
                continue
            }
            guard file.outcome == .needsAdmin, isEligibleForReviewedDeletion(file, source: source) else {
                outcomes[file.url] = .blocked
                continue
            }
            verified.append((file.url, file.identity))
        }
        outcomes.merge(guardedAdminRemoval(verified)) { _, new in new }
        return outcomes
    }

    private func guardedAdminRemoval(_ files: [(url: URL, identity: CleanupFileIdentity)]) -> [URL: AppRemovalOutcome] {
        var outcomes = Dictionary(files.map { ($0.url, AppRemovalOutcome.failed) }, uniquingKeysWith: { first, _ in first })
        var batch: [String] = []
        var length = 0
        for (index, file) in files.enumerated() {
            guard let key = file.identity.adminKey else {
                outcomes[file.url] = file.identity == .missing ? .missing : .blocked
                continue
            }
            let path = shellSingleQuoted(file.url.resolvingSymlinksInPath().path)
            let invocation = "remove_reviewed \(index) \(path) \(shellSingleQuoted(key))"
            if length + invocation.utf8.count > 64_000 && !batch.isEmpty {
                guard runAdminBatch(batch, files: files, outcomes: &outcomes) else { return outcomes }
                batch = []
                length = 0
            }
            batch.append(invocation)
            length += invocation.utf8.count + 1
        }
        if !batch.isEmpty { _ = runAdminBatch(batch, files: files, outcomes: &outcomes) }
        return outcomes
    }

    static let reviewedRemovalFunction = """
    remove_reviewed() {
      if [ ! -e "$2" ] && [ ! -L "$2" ]; then
        echo "$1 missing"
      elif [ "$(/usr/bin/stat -f '%d:%i:%z:%m:%B' "$2" 2>/dev/null)" != "$3" ]; then
        echo "$1 changed"
      elif /bin/rm -rf -- "$2" >/dev/null 2>&1; then
        echo "$1 deleted"
      else
        echo "$1 failed"
      fi
    }
    """

    private func runAdminBatch(_ invocations: [String], files: [(url: URL, identity: CleanupFileIdentity)],
                               outcomes: inout [URL: AppRemovalOutcome]) -> Bool {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "on run argv\nreturn do shell script (item 1 of argv) with administrator privileges\nend run",
                          ([Self.reviewedRemovalFunction] + invocations).joined(separator: "\n")]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return false }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: { $0.isNewline }) {
                let parts = line.split(separator: " ")
                guard parts.count == 2, let index = Int(parts[0]), files.indices.contains(index) else { continue }
                switch parts[1] {
                case "deleted": outcomes[files[index].url] = .deleted
                case "changed": outcomes[files[index].url] = .changed
                case "missing": outcomes[files[index].url] = .missing
                default: break
                }
            }
            return true
        } catch {
            Logger.shared.log("Could not start reviewed administrator removal: \(error.localizedDescription)", level: .error)
            return false
        }
    }

    // MARK: - Docker

    /// Runs `docker system prune -f` (no -a: tagged images and running
    /// containers survive) and reports the bytes Docker says it reclaimed.
    /// This is the clean action behind the virtual "Docker prune" item —
    /// with a VM-based runtime (Docker Desktop, OrbStack) the junk lives
    /// inside the VM disk, unreachable by any file unlink from the host.
    /// Returns a friendly error when no CLI is installed or the daemon is
    /// not running — common with OrbStack, which only runs on demand.
    func pruneDockerSystem() async -> (freed: Int64, error: String?) {
        let dockerBinPaths = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker"]
        guard let dockerBin = dockerBinPaths.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            return (0, String(localized: "Docker CLI not found — install Docker Desktop or OrbStack"))
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: dockerBin)
        task.arguments = ["system", "prune", "-f"]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        task.standardOutput = stdoutPipe
        task.standardError = stderrPipe
        do {
            try task.run()
        } catch {
            Logger.shared.log("docker system prune failed to launch: \(error.localizedDescription)", level: .error)
            return (0, String(localized: "Couldn't run docker system prune: \(error.localizedDescription)"))
        }
        // Drain both pipes BEFORE waiting: prune lists every deleted object
        // and can overflow the 64 KB pipe buffer, deadlocking waitUntilExit.
        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            let stderrText = String(data: errData, encoding: .utf8) ?? ""
            if stderrText.contains("Cannot connect") || stderrText.contains("dial unix")
                || stderrText.contains("daemon") {
                return (0, String(localized: "Docker isn't running — start Docker Desktop or OrbStack, then clean again"))
            }
            Logger.shared.log("docker system prune exited \(task.terminationStatus): \(stderrText)", level: .error)
            return (0, String(localized: "docker system prune failed (exit \(task.terminationStatus))"))
        }

        // Final line reads "Total reclaimed space: 1.234GB" ("0B" when idle).
        let output = String(data: outData, encoding: .utf8) ?? ""
        if let line = output.split(separator: "\n").last(where: { $0.contains("Total reclaimed space:") }),
           let raw = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces),
           let bytes = parseDockerBytes(raw) {
            Logger.shared.log("docker system prune reclaimed \(bytes) bytes", level: .info)
            return (bytes, nil)
        }
        return (0, nil)
    }

    // MARK: - Rust

    /// Runs `cargo clean --manifest-path <project>/Cargo.toml` for one Rust
    /// target item. The path is re-validated first so a stale or replayed
    /// item list can't point cargo somewhere else. GUI apps don't inherit the
    /// shell PATH, so cargo is looked up in rustup's and Homebrew's bin dirs.
    func cargoClean(_ item: CleanableItem) async -> (freed: Int64, cleaned: Bool, error: String?) {
        let home = homeDirectory.path
        let target = (item.path as NSString).standardizingPath
        guard !hasUnexpectedSymlink(in: target) else {
            return (0, false, "Skipped symlink or unsafe path: \(item.path)")
        }
        guard fileManager.fileExists(atPath: target) else {
            // Already cleaned (by cargo or by hand) since the scan.
            return (0, true, nil)
        }
        guard ScanEngine.isRustTargetDirectory(target, home: home) else {
            let msg = "Skipped path that is not a Rust target folder: \(item.path)"
            Logger.shared.log(msg, level: .warning)
            return (0, false, msg)
        }

        let cargoPaths = ["\(home)/.cargo/bin/cargo", "/opt/homebrew/bin/cargo", "/usr/local/bin/cargo"]
        guard let cargo = cargoPaths.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            return (0, false, "cargo not found — install Rust with rustup to clean \(item.name)")
        }

        let manifest = (target as NSString).deletingLastPathComponent + "/Cargo.toml"
        var environment = ProcessInfo.processInfo.environment
        let cargoDir = (cargo as NSString).deletingLastPathComponent
        environment["PATH"] = [cargoDir, environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")

        do {
            let output = try await BrewProcessRunner.run(
                executableURL: URL(fileURLWithPath: cargo),
                arguments: ["clean", "--manifest-path", manifest, "--target-dir", target],
                timeout: 600,
                environment: environment
            )
            guard output.status == 0 else {
                let stderr = String(decoding: output.stderr, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                Logger.shared.log("cargo clean \(manifest) exited \(output.status): \(stderr)", level: .error)
                return (0, false, "cargo clean failed for \(item.name) (exit \(output.status))")
            }
        } catch is CancellationError {
            return (0, false, nil)
        } catch {
            Logger.shared.log("cargo clean failed to run: \(error.localizedDescription)", level: .error)
            return (0, false, "Couldn't run cargo clean for \(item.name): \(error.localizedDescription)")
        }

        // A workspace member's manifest cleans the workspace target dir, and
        // a custom target-dir cleans elsewhere — only report what actually went.
        guard !fileManager.fileExists(atPath: target) else {
            return (0, false, "cargo clean ran but \(item.name)/target is still present")
        }
        Logger.shared.log("cargo clean removed \(target) (~\(item.size) bytes)", level: .info)
        return (item.size, true, nil)
    }

    // MARK: - Developer Tool Caches

    private struct DevToolOutcome {
        /// Bytes removed (the scan-time size) when `removed`.
        var freed: Int64 = 0
        /// The cache was emptied by this call.
        var removed = false
        /// Nothing is left to do for this row (removed, or already gone).
        var handled = false
        /// Left alone on purpose because the tool is busy; not a failure.
        var skipped = false
        var error: String?
    }

    /// Cleans one `.devToolCaches` row. The path must equal a root in
    /// `DevToolCaches.roots`; symlinked roots are refused; tools that manage
    /// their cache (uv, go) are cleaned through their own CLI; nothing here
    /// escalates to administrator rights.
    private func cleanDevToolCache(_ item: CleanableItem) async -> DevToolOutcome {
        let home = homeDirectory.path
        guard let root = DevToolCaches.root(forPath: item.path, home: home) else {
            let msg = "Unsupported developer tool cache path: \(item.path)"
            Logger.shared.log(msg, level: .warning)
            return DevToolOutcome(error: msg)
        }
        guard !DevToolCaches.hasSymlinkBelowHome(item.path, home: home),
              URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path == item.path,
              isSafeToDelete(resolvedPath: item.path) else {
            let msg = "Skipped symlink or unsafe path: \(item.path)"
            Logger.shared.log(msg, level: .warning)
            return DevToolOutcome(error: msg)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: item.path, isDirectory: &isDirectory) else {
            return DevToolOutcome(handled: true)
        }
        guard isDirectory.boolValue else {
            let msg = "Skipped \(item.name): \(item.path) is not a directory"
            Logger.shared.log(msg, level: .warning)
            return DevToolOutcome(error: msg)
        }

        switch root.removal {
        case .unlink:
            return unlinkDevToolCache(item)
        case .unlinkUnlessGradleRunning:
            if devTools.isGradleRunning() {
                let msg = "Skipped \(item.name): a Gradle daemon or build is running. Run `gradle --stop`, then clean again."
                Logger.shared.log(msg, level: .info)
                return DevToolOutcome(skipped: true, error: msg)
            }
            return unlinkDevToolCache(item)
        case .uvCacheClean:
            guard let uv = devTools.locate("uv", home: home, fileManager: fileManager) else {
                return unlinkDevToolCache(item)
            }
            return await runUVCacheClean(uv: uv, item: item)
        case .goCleanCache:
            guard let go = devTools.locate("go", home: home, fileManager: fileManager) else {
                return unlinkDevToolCache(item)
            }
            return await runGoClean(go: go, flag: "-cache", envName: "GOCACHE", item: item)
        case .goCleanModcache:
            guard let go = devTools.locate("go", home: home, fileManager: fileManager) else {
                // Module files are read-only; a plain removal would fail midway.
                let msg = "Skipped \(item.name): `go` was not found, so the module cache was left untouched"
                Logger.shared.log(msg, level: .info)
                return DevToolOutcome(skipped: true, error: msg)
            }
            return await runGoClean(go: go, flag: "-modcache", envName: "GOMODCACHE", item: item)
        }
    }

    private func unlinkDevToolCache(_ item: CleanableItem) -> DevToolOutcome {
        // Narrow the TOCTOU window: the root must still be a real directory
        // right before the unlink. A same-user process can still swap a link
        // in between this check and removeItem (see docs/DEV-TOOL-CACHES.md).
        devTools.beforeUnlinkRecheck(item.path)
        guard isUnchangedDevToolRoot(item.path) else {
            let msg = "Aborting delete: path resolution changed between check and unlink for \(item.path)"
            Logger.shared.log(msg, level: .warning)
            return DevToolOutcome(error: msg)
        }
        do {
            try fileManager.removeItem(atPath: item.path)
            return DevToolOutcome(freed: item.size, removed: true, handled: true)
        } catch {
            let msg = "\(item.name) at \(item.path): \(error.localizedDescription)"
            Logger.shared.log("Clean failed: \(msg)", level: .error)
            return DevToolOutcome(error: msg)
        }
    }

    /// True while `path` is still a real directory chain below the home
    /// directory: no symlink on the way and the resolved path equals the path.
    private func isUnchangedDevToolRoot(_ path: String) -> Bool {
        !DevToolCaches.hasSymlinkBelowHome(path, home: homeDirectory.path)
            && URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path
    }

    /// `uv cache clean --cache-dir <root>`. Never `--force`. uv waits for a
    /// lock another uv process holds instead of failing, so only a run that
    /// outlives the timeout counts as busy. Any non-zero exit is a real error
    /// and its stderr is shown in the local error dialog.
    private func runUVCacheClean(uv: String, item: CleanableItem) async -> DevToolOutcome {
        let busy = "Skipped \(item.name): uv did not finish in time; the cache may be locked by another uv process. Close it, then clean again."
        guard isUnchangedDevToolRoot(item.path) else {
            let msg = "Aborting uv cache clean: path resolution changed for \(item.path)"
            Logger.shared.log(msg, level: .warning)
            return DevToolOutcome(error: msg)
        }
        do {
            let output = try await BrewProcessRunner.run(
                executableURL: URL(fileURLWithPath: uv),
                arguments: ["cache", "clean", "--cache-dir", item.path],
                timeout: devTools.commandTimeout
            )
            if output.status == 0 {
                Logger.shared.log("uv cache clean removed \(item.path)", level: .info)
                return DevToolOutcome(freed: item.size, removed: true, handled: true)
            }
            let stderr = String(decoding: output.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            Logger.shared.log("uv cache clean exited \(output.status)", level: .error)
            let detail = stderr.isEmpty ? "" : ": \(String(stderr.prefix(300)))"
            return DevToolOutcome(error: "Couldn't clean \(item.name): uv cache clean failed (exit \(output.status))\(detail)")
        } catch ApplicationUpdaterError.timedOut {
            Logger.shared.log("uv cache clean timed out; treating the cache as busy (\(item.path))", level: .info)
            return DevToolOutcome(skipped: true, error: busy)
        } catch {
            Logger.shared.log("uv cache clean failed to run: \(error.localizedDescription)", level: .error)
            return DevToolOutcome(error: "Couldn't run uv: \(error.localizedDescription)")
        }
    }

    /// `go clean -cache` / `go clean -modcache`. `go` cleans whatever
    /// GOCACHE / GOMODCACHE currently point at, which can differ from the row
    /// the user reviewed (an exported variable, `go env -w`). The variable is
    /// read first and the clean runs only when it names exactly this row.
    private func runGoClean(go: String, flag: String, envName: String, item: CleanableItem) async -> DevToolOutcome {
        var environment = ProcessInfo.processInfo.environment
        environment["GOTOOLCHAIN"] = "local"
        do {
            let probe = try await BrewProcessRunner.run(
                executableURL: URL(fileURLWithPath: go),
                arguments: ["env", envName],
                timeout: 60,
                environment: environment
            )
            let reported = String(decoding: probe.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard probe.status == 0, !reported.isEmpty else {
                let msg = "Couldn't clean \(item.name): `go env \(envName)` failed"
                Logger.shared.log(msg, level: .error)
                return DevToolOutcome(error: msg)
            }
            // `go env` may have taken a while: compare go's directory in
            // canonical form and re-check the root right before `go clean`.
            let canonicalReported = URL(fileURLWithPath: (reported as NSString).standardizingPath)
                .resolvingSymlinksInPath().path
            guard reported.hasPrefix("/"), canonicalReported == item.path else {
                let msg = "Skipped \(item.name): go uses \(reported), not \(item.path)"
                Logger.shared.log(msg, level: .warning)
                return DevToolOutcome(skipped: true, error: msg)
            }
            guard isUnchangedDevToolRoot(item.path) else {
                let msg = "Aborting go clean: path resolution changed for \(item.path)"
                Logger.shared.log(msg, level: .warning)
                return DevToolOutcome(error: msg)
            }
            let output = try await BrewProcessRunner.run(
                executableURL: URL(fileURLWithPath: go),
                arguments: ["clean", flag],
                timeout: devTools.commandTimeout,
                environment: environment
            )
            guard output.status == 0 else {
                Logger.shared.log("go clean \(flag) exited \(output.status)", level: .error)
                return DevToolOutcome(error: "Couldn't clean \(item.name): go clean \(flag) failed (exit \(output.status))")
            }
            Logger.shared.log("go clean \(flag) removed \(item.path)", level: .info)
            return DevToolOutcome(freed: item.size, removed: true, handled: true)
        } catch ApplicationUpdaterError.timedOut {
            let msg = "Couldn't clean \(item.name): go did not finish in time"
            Logger.shared.log(msg, level: .warning)
            return DevToolOutcome(error: msg)
        } catch {
            Logger.shared.log("go failed to run: \(error.localizedDescription)", level: .error)
            return DevToolOutcome(error: "Couldn't run go: \(error.localizedDescription)")
        }
    }

    // MARK: - Simulator Runtimes

    /// Deletes one simulator runtime disk image via
    /// `xcrun simctl runtime delete <identifier>`. Uses the scan-time size as
    /// the freed estimate — simctl does not print reclaimable bytes.
    /// When `xcrun` is missing, returns a clear error and does not attempt
    /// a Process launch (avoids a cryptic "No such file" failure).
    func deleteSimulatorRuntime(identifier: String, reportedSize: Int64) async -> (freed: Int64, cleaned: Bool, error: String?) {
        guard SimulatorRuntimeSupport.isXcrunAvailable() else {
            return (0, false, SimulatorRuntimeSupport.missingXcrunMessage)
        }

        let result = SimulatorRuntimeSupport.runXcrun(["simctl", "runtime", "delete", identifier])
        guard result.status == 0 else {
            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            if detail == SimulatorRuntimeSupport.missingXcrunMessage {
                return (0, false, SimulatorRuntimeSupport.missingXcrunMessage)
            }
            if detail.localizedCaseInsensitiveContains("CoreSimulator")
                || detail.localizedCaseInsensitiveContains("simdiskimaged") {
                return (0, false, String(localized: "Simulator services unavailable — open Xcode once, then try again"))
            }
            Logger.shared.log("simctl runtime delete \(identifier) exited \(result.status): \(detail)", level: .error)
            return (0, false, String(localized: "Couldn't delete simulator runtime \(identifier)"))
        }

        Logger.shared.log("Deleted simulator runtime \(identifier) (~\(reportedSize) bytes)", level: .info)
        return (reportedSize, true, nil)
    }

    /// Parse Docker's compact size format ("1.23GB", "456MB", "789kB", "0B").
    private func parseDockerBytes(_ s: String) -> Int64? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let units: [(String, Double)] = [
            ("TB", 1_000_000_000_000),
            ("GB", 1_000_000_000),
            ("MB", 1_000_000),
            ("kB", 1_000),
            ("KB", 1_000),
            ("B", 1),
        ]
        for (suffix, multiplier) in units {
            if trimmed.hasSuffix(suffix) {
                let numberPart = String(trimmed.dropLast(suffix.count))
                if let value = Double(numberPart) {
                    return Int64(value * multiplier)
                }
            }
        }
        return nil
    }

    // MARK: - Purgeable Space

    func purgePurgeableSpace() async -> Int64 {
        // Get current purgeable space first
        let beforeFree = getCurrentFreeSpace()

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        task.arguments = ["apfs", "purgePurgeable", "/"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            task.waitUntilExit()

            let afterFree = getCurrentFreeSpace()
            let freedSpace = afterFree - beforeFree
            return max(0, freedSpace)
        } catch {
            Logger.shared.log("diskutil purge failed: \(error.localizedDescription)", level: .error)
            return 0
        }
    }

    // MARK: - Trash

    func emptyTrash() async -> Int64 {
        let home = fileManager.homeDirectoryForCurrentUser.path
        let trashPath = "\(home)/.Trash"
        var totalFreed: Int64 = 0

        do {
            let contents = try fileManager.contentsOfDirectory(atPath: trashPath)
            for item in contents {
                let fullPath = (trashPath as NSString).appendingPathComponent(item)
                if let attrs = try? fileManager.attributesOfItem(atPath: fullPath) {
                    totalFreed += (attrs[.size] as? Int64) ?? 0
                }
                try fileManager.removeItem(atPath: fullPath)
            }
        } catch {
            Logger.shared.log("Trash cleanup incomplete: \(error.localizedDescription)", level: .warning)
        }

        return totalFreed
    }

    // MARK: - Helpers

    private func isSafeToDelete(
        item: CleanableItem,
        resolvedPath: String,
        includeUninstallPaths: Bool = false
    ) -> Bool {
        // Keep these roots on the dedicated route even under broader roots
        // such as ~/Library/Caches or if the caller labels the row differently.
        let home = homeDirectory.path
        guard !DevToolCaches.contains(item.path, home: home),
              !DevToolCaches.contains(resolvedPath, home: home) else { return false }
        if item.category == .aiApps {
            return item.path == resolvedPath && isSupportedAIAppPath(resolvedPath)
        }
        if item.category == .nodeModules {
            return item.path == resolvedPath
                && ScanEngine.isNodeModulesDirectory(resolvedPath, home: homeDirectory.path)
        }
        if item.category == .rustTargets {
            // Rust targets are cleaned by cargo, never by the delete paths.
            return false
        }
        let originalIsManaged = XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
            item.path,
            homeDirectory: homeDirectory
        )
        let resolvedIsManaged = XcodeBuildMCPDerivedDataSupport.isManagedDerivedDataPath(
            resolvedPath,
            homeDirectory: homeDirectory
        )

        // A managed path must remain managed after symlink resolution. Do not
        // fall through to broader roots such as Application Support: that
        // would turn a symlinked XcodeBuildMCP root into an allow-list bypass.
        if originalIsManaged || resolvedIsManaged {
            let original = (item.path as NSString).standardizingPath
            let resolved = (resolvedPath as NSString).standardizingPath
            return originalIsManaged && resolvedIsManaged && original == resolved
        }
        if item.category == .largeFiles {
            return isExplicitSingleFileDeletable(resolvedPath: resolvedPath)
        }
        return isSafeToDelete(resolvedPath: resolvedPath)
            || (includeUninstallPaths && isSafeUninstallEscalationPath(resolvedPath))
    }

    private func isSupportedAIAppPath(_ path: String) -> Bool {
        guard !path.utf8.contains(0), path == (path as NSString).standardizingPath else { return false }
        let home = homeDirectory.path
        return [
            "\(home)/.ollama/logs",
            "\(home)/.ollama/history",
            "\(home)/.lmstudio/server-logs",
            "\(home)/.lmstudio/conversations",
            "\(home)/Library/Caches/ollama",
            "\(home)/Library/Caches/com.electron.ollama",
            "\(home)/Library/WebKit/com.electron.ollama",
            "\(home)/Library/Saved Application State/com.electron.ollama.savedState",
        ].contains(path)
    }

    /// Validates that a resolved path is safe to delete.
    /// Prevents symlink attacks where a link in ~/Library/Caches points to ~/.ssh.
    /// Downloads, Documents, and Desktop are intentionally NOT whole-subtree
    /// allow-listed - scanLargeFiles emits per-file items instead, so those
    /// deletions can still happen through the explicit per-item flow.
    private func isSafeToDelete(resolvedPath: String) -> Bool {
        let home = homeDirectory.path
        // Cloud File Provider state is never deletable, whatever category asked
        // and whichever allowed root it happens to sit under (issue #142).
        // Checked before the allowlist because several provider directories live
        // inside ~/Library/Caches and ~/Library/Application Support, which are
        // themselves allowed roots.
        if ProviderPaths.isProviderOwned(resolvedPath, homeDirectory: homeDirectory) {
            Logger.shared.log(
                "Refusing to delete cloud provider state: \(resolvedPath)",
                level: .warning
            )
            return false
        }

        let allowedRoots = Self.allowedDeletionRoots(home: home)
        // Either the path equals an allow-listed root (whole-subtree wipe by
        // the scanner that emits the root itself, e.g. DerivedData) or it
        // sits strictly inside one. The trailing "/" on the prefix match
        // prevents siblings like "/tmpfoo" from sneaking past "/tmp".
        let normalized = (resolvedPath as NSString).standardizingPath
        return allowedRoots.contains { root in
            if normalized == root { return true }
            let rootWithSeparator = root.hasSuffix("/") ? root : root + "/"
            return normalized.hasPrefix(rootWithSeparator)
        }
    }

    /// Roots under which the generic delete path may remove items.
    nonisolated static func allowedDeletionRoots(home: String) -> [String] {
        [
            "\(home)/Library/Caches",
            "\(home)/Library/Logs",
            "\(home)/Library/Saved Application State",
            "\(home)/Library/HTTPStorages",
            "\(home)/Library/WebKit",
            "\(home)/Library/Containers",
            "\(home)/Library/Group Containers",
            "\(home)/Library/Application Support",
            "\(home)/Library/Preferences",
            "\(home)/Library/LaunchAgents",
            "\(home)/Library/Mail Downloads",
            "\(home)/Library/Developer/Xcode/DerivedData",
            "\(home)/Library/Developer/Xcode/Archives",
            "\(home)/Library/Developer/CoreSimulator/Caches",
            "\(home)/Library/Developer/Xcode/iOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/watchOS DeviceSupport",
            "\(home)/Library/Developer/Xcode/tvOS DeviceSupport",
            "\(home)/Library/Developer/XCTestDevices",
            "\(home)/Library/Developer/Xcode/UserData/Previews",
            "\(home)/Library/org.swift.swiftpm",
            "\(home)/Library/pnpm/store",
            "\(home)/.Trash",
            "\(home)/.npm",
            "\(home)/.pnpm-store",
            "\(home)/.cache",
            "\(home)/.local/share/pnpm/store",
            "\(home)/Library/Containers/com.docker.docker",
            // Docker/OrbStack cache + log roots surfaced by scanDockerCache.
            // Without these the items scan fine but every delete is refused
            // as "unsafe path" — the category looked broken. Narrow roots
            // only; ~/.docker itself holds config.json and TLS certs, and
            // ~/.orbstack/data is the VM disk, so neither is allow-listed.
            "\(home)/.docker/cli-plugins/.cache",
            "\(home)/.docker/buildx/cache",
            "\(home)/.orbstack/log",
            "/Library/Caches",
            "/Library/Logs",
            "/opt/homebrew/Library/Caches",
            "/usr/local/Homebrew/Library/Caches",
            "/private/var/log",
            "/private/var/tmp",
            "/private/tmp",
            // /var is a symlink to /private/var, and resolvingSymlinksInPath
            // gives the /var form. Both spellings must be allow-listed or
            // every system log/tmp deletion silently fails the safety check.
            "/var/log",
            "/var/tmp",
            "/tmp",
            // Developer tool cache roots surfaced by scanDevToolCaches: exact
            // directories only (see DevToolCaches.roots). Without them roots
            // outside ~/Library/Caches and ~/.cache, such as ~/.bun and
            // ~/.cargo/registry/cache, would be refused as unsafe. Parents
            // (~/.cargo, ~/.gradle, ~/.m2, ~/go) are never allow-listed.
        ] + DevToolCaches.absolutePaths(home: home)
    }

    /// A removable localization folder inside an installed app bundle:
    /// /Applications/.../<App>.app/Contents/Resources/<lang>.lproj (or the
    /// same shape under ~/Applications), where <lang> is neither in the
    /// scanner's keep-set (user-preferred languages plus en/English/Base)
    /// nor the bundle's development region. Everything else — including any
    /// other path inside an app bundle — stays blocked.
    private func isRemovableLprojPath(_ path: String) -> Bool {
        let normalized = (path as NSString).standardizingPath
        guard (normalized as NSString).pathExtension.lowercased() == "lproj" else { return false }

        let home = fileManager.homeDirectoryForCurrentUser.path
        guard isInside(normalized, root: "/Applications") || isInside(normalized, root: "\(home)/Applications") else {
            return false
        }

        // Must sit exactly at <bundle>.app/Contents/Resources/<lang>.lproj.
        let resources = (normalized as NSString).deletingLastPathComponent
        let contents = (resources as NSString).deletingLastPathComponent
        let bundle = (contents as NSString).deletingLastPathComponent
        guard (resources as NSString).lastPathComponent == "Resources",
              (contents as NSString).lastPathComponent == "Contents",
              (bundle as NSString).lastPathComponent.lowercased().hasSuffix(".app") else {
            return false
        }

        let language = ((normalized as NSString).lastPathComponent as NSString)
            .deletingPathExtension
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        // Same keep-set as the scanner (user-preferred languages plus the
        // en/English/Base fallbacks), so a stale or replayed item list can
        // never delete a localization the user's current settings depend on.
        if LanguageFilesScanner().keepLanguages.contains(language) { return false }
        // The bundle's development region is its last-resort fallback
        // localization — often the only complete one. Deleting it leaves
        // NSLocalizedString returning raw keys or breaks nib loading.
        if let plist = NSDictionary(contentsOfFile: bundle + "/Contents/Info.plist"),
           let region = plist["CFBundleDevelopmentRegion"] as? String {
            let normalizedRegion = region.lowercased().replacingOccurrences(of: "_", with: "-")
            if language == normalizedRegion { return false }
            if let base = normalizedRegion.split(separator: "-").first, language == String(base) {
                return false
            }
        }
        return true
    }

    /// Runs BinaryThinner for one .universalBinaries item (path = app
    /// bundle). Re-scans the bundle first so the lipo work list reflects the
    /// bundle's current state, not the possibly stale scan result.
    private func thinUniversalBinaryItem(_ item: CleanableItem) async -> (freed: Int64, cleaned: Bool, error: String?) {
        let resolved = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path
        guard isAppBundlePath((resolved as NSString).standardizingPath, rootedAt: "/Applications")
            || isAppBundlePath((resolved as NSString).standardizingPath, rootedAt: "\(fileManager.homeDirectoryForCurrentUser.path)/Applications") else {
            let msg = String(localized: "Skipped unsafe path for thinning: \(item.path) -> \(resolved)")
            Logger.shared.log(msg, level: .warning)
            return (0, false, msg)
        }

        guard let finding = UniversalBinaryScanner().finding(forAppAt: resolved) else {
            // Nothing fat left — the app was thinned or replaced since the
            // scan. Count it handled so it doesn't surface as a failure.
            Logger.shared.log("No removable slices left in \(item.path); marking handled", level: .info)
            return (0, true, nil)
        }

        switch await binaryThinner.thin(finding) {
        case .success(let freed):
            return (freed, true, nil)
        case .failure(let error):
            if case BinaryThinner.ThinningError.needsAdmin = error {
                let msg = String(localized: "\(item.name): needs administrator access to thin; skipped")
                Logger.shared.log(msg, level: .warning)
                return (0, false, msg)
            }
            let msg = String(localized: "Couldn't thin \(item.name): \(error.localizedDescription)")
            Logger.shared.log(msg, level: .error)
            return (0, false, msg)
        }
    }

    /// Routes one .languageFiles item (path = .lproj folder) through
    /// BinaryThinner's staged clone / re-sign / verify / swap flow. The
    /// folder is validated against the same .lproj predicate as before,
    /// then removed from a staged copy of the bundle so the signature seal
    /// stays consistent with the bundle's contents.
    private func removeLanguageFileItem(_ item: CleanableItem) async -> (freed: Int64, cleaned: Bool, error: String?) {
        let resolved = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path
        let normalized = (resolved as NSString).standardizingPath
        guard isRemovableLprojPath(normalized) else {
            let msg = String(localized: "Skipped symlink or unsafe path: \(item.path) -> \(resolved)")
            Logger.shared.log(msg, level: .warning)
            return (0, false, msg)
        }

        guard fileManager.fileExists(atPath: normalized) else {
            // Already gone (app updated or reinstalled since the scan) —
            // count it handled so it doesn't surface as a failure.
            return (0, true, nil)
        }

        // <lang>.lproj -> Resources -> Contents -> bundle; the shape was
        // just validated by isRemovableLprojPath.
        let bundle = (((normalized as NSString).deletingLastPathComponent as NSString)
            .deletingLastPathComponent as NSString).deletingLastPathComponent

        switch await binaryThinner.removeLproj(at: normalized, fromAppAt: bundle) {
        case .success:
            return (item.size, true, nil)
        case .failure(let error):
            if case BinaryThinner.ThinningError.needsAdmin = error {
                let msg = String(localized: "\(item.name): needs administrator access to modify the app; skipped")
                Logger.shared.log(msg, level: .warning)
                return (0, false, msg)
            }
            let msg = String(localized: "Couldn't remove localization \(item.name): \(error.localizedDescription)")
            Logger.shared.log(msg, level: .error)
            return (0, false, msg)
        }
    }

    /// Allows the app uninstaller to escalate only the protected roots it owns:
    /// app bundles, package receipts, and launch plists. This intentionally
    /// stays narrower than the normal cleaner allow-list.
    private func isSafeUninstallEscalationPath(_ path: String) -> Bool {
        let normalized = (path as NSString).standardizingPath
        let home = homeDirectory.path

        return isAppBundlePath(normalized, rootedAt: "/Applications")
            || isAppBundlePath(normalized, rootedAt: "\(home)/Applications")
            || isReceiptPath(normalized, rootedAt: "/private/var/db/receipts")
            || isReceiptPath(normalized, rootedAt: "/var/db/receipts")
            || isPlistUnder(normalized, root: "/Library/LaunchDaemons")
            || isPlistUnder(normalized, root: "/Library/LaunchAgents")
    }

    private func isAppBundlePath(_ path: String, rootedAt root: String) -> Bool {
        guard isInside(path, root: root) else { return false }
        let normalizedRoot = (root as NSString).standardizingPath
        guard path != normalizedRoot else { return false }
        let rootWithSeparator = normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/"
        let relative = String(path.dropFirst(rootWithSeparator.count))
        return relative.split(separator: "/").contains { component in
            component.lowercased().hasSuffix(".app")
        }
    }

    private func isReceiptPath(_ path: String, rootedAt root: String) -> Bool {
        let parent = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
        guard parent == (root as NSString).standardizingPath else { return false }
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "plist" || ext == "bom"
    }

    private func isPlistUnder(_ path: String, root: String) -> Bool {
        let parent = ((path as NSString).deletingLastPathComponent as NSString).standardizingPath
        return parent == (root as NSString).standardizingPath && (path as NSString).pathExtension.lowercased() == "plist"
    }

    private func isInside(_ path: String, root: String) -> Bool {
        let normalizedRoot = (root as NSString).standardizingPath
        if path == normalizedRoot { return true }
        let rootWithSeparator = normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/"
        return path.hasPrefix(rootWithSeparator)
    }

    private func hasUnexpectedSymlink(in path: String) -> Bool {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        while url.path != "/" {
            let current = url.path
            let type = (try? fileManager.attributesOfItem(atPath: current)[.type]) as? FileAttributeType
            if type == .typeSymbolicLink, current != "/tmp", current != "/var" {
                return true
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == current { break }
            url = parent
        }
        return false
    }

    private func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Allow a single-file delete under Downloads/Documents/Desktop when it
    /// was explicitly surfaced by a scanner (e.g. scanLargeFiles). Whole-subtree
    /// deletion of those roots remains blocked.
    func isExplicitSingleFileDeletable(resolvedPath: String) -> Bool {
        let home = homeDirectory.path
        let perFileRoots = [
            "\(home)/Downloads/",
            "\(home)/Documents/",
            "\(home)/Desktop/",
        ]
        let normalized = (resolvedPath as NSString).standardizingPath
        return perFileRoots.contains { normalized.hasPrefix($0) }
    }

    private func getCurrentFreeSpace() -> Int64 {
        do {
            let attrs = try fileManager.attributesOfFileSystem(forPath: "/")
            return (attrs[.systemFreeSize] as? Int64) ?? 0
        } catch {
            Logger.shared.log("Cannot read filesystem attributes: \(error.localizedDescription)", level: .warning)
            return 0
        }
    }
}
