# PureMac CLI

Choose what to clean. See where your space goes.

A native Swift command-line companion to [PureMac](https://github.com/momenbasel/PureMac), with a keyboard-driven workspace, individual file selection, and an interactive storage explorer. Free, open source, and no telemetry.

![PureMac CLI reviewing project artifacts with individual selections and a running size total](screenshots/clean.png)

Captured from the running CLI using sample projects.

## Install

```bash
brew install momenbasel/tap/puremac-cli
puremac
```

![PureMac CLI workspace with cleanup, storage, and system tools](screenshots/workspace.png)

Already installed?

```bash
brew update
brew upgrade momenbasel/tap/puremac-cli
```

The release contains a universal binary for Apple Silicon and Intel, signed with Developer ID and submitted to Apple for notarization. Standalone command-line executables cannot carry stapled tickets; the release includes Apple's notarization result.

## Select, review, confirm

Run `puremac` to choose a task, or go straight to a scan:

```bash
puremac clean dev
puremac purge ~/Projects
puremac analyze ~/Projects
```

Cleanup opens a selection screen. Nothing is selected when the interactive review begins. Move through the list, choose individual paths, and check the running size total. Press Return to review the selection, then confirm permanent deletion separately.

| Key | Action |
|---|---|
| Up / Down | Move through the results |
| Space | Toggle the focused item |
| A / N | Select matching results / clear the selection |
| / | Search the results |
| Return | Review the selection |
| Esc / Q | Cancel |

Use Left and Right to scroll a long focused path. The final confirmation prints every selected path in full. Selection is by path, including recent project artifacts that earlier versions only displayed.

Prefer an ordinary scrolling terminal? Use `--plain` for numbered selection and a text review:

```bash
puremac purge ~/Projects --plain
```

The interface adapts to terminal size. `NO_COLOR` disables color. Redirected output and `TERM=dumb` use plain output.

## Explore storage

`puremac analyze` opens a read-only browser sorted by size. Move into a folder with Return or Right, go back with Left or Backspace, and quit with Q. Browsing does not remove anything.

```bash
puremac analyze ~/Projects
puremac analyze ~/Library --plain --depth 2
puremac analyze ~/Projects --json
```

## Commands

| Command | What it does |
|---|---|
| `puremac` | Open the interactive workspace |
| `puremac clean` | Scan developer caches, user junk, AI-tool caches, and Trash |
| `puremac clean dev` | Review package-manager and build-tool caches |
| `puremac clean junk` | Review user logs and generated Xcode files |
| `puremac clean ai` | Review AI-tool caches and logs |
| `puremac sessions` | Review archived local AI chat sessions by harness |
| `puremac clean trash` | Review user and mounted-volume Trash |
| `puremac purge [path]` | Find generated artifacts inside project folders; `--worktrees` adds git worktrees |
| `puremac analyze [path]` | Browse disk usage without modifying files |
| `puremac optimize` | Show factual memory and disk status |
| `puremac ignore add <path>` | Protect a path from cleanup |
| `puremac ignore remove <path>` | Remove that protection |
| `puremac ignore list` | List protected paths |
| `puremac config` | Show settings and their storage locations |

Run `puremac <command> --help` for every option.

## Previews and scripts

`--dry-run` and `--json` never delete files. They do not open the interactive interface, including when combined with `--force`.

```bash
puremac clean dev --dry-run
puremac purge ~/Projects --json
```

`--force` is an explicit unattended cleanup option. It skips selection and confirmation and permanently removes the scanner's default selection. Preview first. For project artifacts, the default selection uses the age threshold, seven days unless configured otherwise; recent artifacts remain excluded.

```bash
puremac purge ~/Projects --older-than 30 --dry-run
puremac purge ~/Projects --older-than 30 --force
```

Without `--force`, a noninteractive cleanup does not delete anything.

## AI session cleanup

`puremac sessions` reviews supported local chat records older than two days. The default providers are Claude Desktop, Claude Code, Kimi Code, Cursor, Goose, and OpenCode. A record must have the explicit archive marker understood by its reader and a valid, old activity timestamp. Unknown layouts and individual malformed or unreadable records are skipped; this is not a complete account-wide inventory.

Qwen and Gemini do not expose the same archive marker. Their age-matched local chats require `--include-unarchived`. That flag also enables an Antigravity dry-run preview, but Antigravity cleanup is unavailable because its age-wide command cannot be restricted to the exact reviewed records. Codex is excluded from automatic scans and cleanup: its provider deletion API can affect descendant threads and synchronized state, so it does not meet this command's local archived-record boundary.

```bash
puremac sessions --dry-run
puremac sessions --older-than 30 --json
puremac sessions --older-than 30 --include-unarchived --dry-run
puremac sessions --force
```

Interactive review starts with every supported harness unselected, followed by a separate confirmation. Cleanup is permanent. Without `--force`, a noninteractive invocation does not delete. `--dry-run` and `--json` remain read-only even with `--force`. Antigravity preview rows cannot be selected; a forced cleanup aborts if the preview contains such rows.

Missing providers are normal. Database or provider-command scan errors are reported instead of becoming an empty success; JSON includes `failures` and `readOnlyHarnesses`, and incomplete reports return a nonzero exit status. A cleanup invocation aborts before deletion when the initial scan reports an error. Individual record parsing and directory enumeration can still skip unavailable entries.

Close the relevant AI applications before cleanup. Each selected session is rescanned before its own removal, and changed review records are rejected. SQL cleanup rechecks archive and activity metadata inside a write transaction; conflicting Cursor/OpenCode representations are excluded. Supported Claude/Qwen PID markers and detected symlinks are also checked. These are conservative checks, not an atomic lock across another application's files and processes.

Harness roots and database files stay in place. SQL row backups are written before mutation under `~/.local/share/puremac/session-backups/`, in private directories (0700) and files (0600). Each JSON backup records its format version, provider, source database, session ID, and rows. Backups can contain private conversation data; there is no automated restore command. They cover SQL rows, not deleted transcript files. Database record deletion does not guarantee that SQLite or APFS releases physical disk space; reported sizes are file estimates, and database-only recovery is unknown.

Filesystem removal, database commit, and metadata/journal updates are not one transaction. An I/O failure can leave partial cleanup; SQL rollback cannot restore removed transcript files. Errors return a nonzero exit status. The command does not sign in or issue a cloud-chat deletion request.

## What gets scanned

Developer cleanup covers precise cache locations for Homebrew, npm, Yarn, pnpm, pip, Cargo, Go, CocoaPods, Maven, Gradle, Poetry, uv, Bun, Deno, mise, Flutter/Dart, NuGet, Swift Package Manager, Puppeteer and Playwright browser downloads, node-gyp headers, Electron download caches, editor caches, and supported Docker/OrbStack cache paths. It does not invoke a broad Docker prune operation.

Project cleanup finds artifacts such as `node_modules`, `.next`, `.nuxt`, `.turbo`, `.svelte-kit`, `target`, `.build`, `DerivedData`, `Pods`, `.venv`, `__pycache__`, and test/tool caches. Source directories are not artifact targets. Review virtual environments and dependencies before removing them; recreating them may require downloads.

### Git worktrees

`puremac purge ~/Developer --worktrees` also lists linked git worktrees, including those under `.claude/worktrees`, `.orc`, `.supacode` and `~/.supacode`. Folders whose repository metadata is gone are never listed or removed; `git worktree repair` reconnects a moved repository.

- Preselected: clean worktrees whose commits all exist on a remote and that are older than the age threshold.
- Listed but unchecked, with the reason shown: uncommitted changes, unpushed commits, locked, recent.
- Removal runs `git worktree remove` without `--force`, then `git worktree prune`, so git refuses anything with uncommitted changes and repository metadata stays consistent. Branches are never deleted. Detached worktrees with commits on no branch or remote are skipped.
- Artifacts nested inside a worktree are listed separately and the worktree size excludes them, so nothing is counted twice.

The CLI has its own scan engine and safety checks. Its coverage is separate from the Mac app.

## Cleanup boundaries

- Cleanup is permanent. The selection review lists the exact paths before confirmation.
- Critical filesystem roots, credential/configuration roots, and recognized cloud-provider state are protected.
- Symlink checks and ignore-list checks run again before deletion.
- A path containing an ignored descendant is also protected from removal.
- Failures are reported with paths and a nonzero exit status. Scan sizes are estimates, not a guarantee of a matching increase in available disk space.

Protect a project or folder:

```bash
puremac ignore add ~/Projects/important
```

PureMac does not claim to boost RAM or reliably reclaim APFS purgeable space. macOS manages both; `optimize` reports their state without forcing cleanup.

## Build from source

Requires macOS 11 or later and a Swift 5.9+ toolchain.

```bash
cd cli
swift test
swift build -c release
.build/release/puremac
```

See [the local release script](../scripts/release-cli-local.sh) for universal builds, signing, and Apple notarization. Publishing also requires updating the Homebrew formula to the checksum of the released archive.
