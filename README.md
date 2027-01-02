<p align="center">
  <img src="screenshots/smart-care.png" alt="PureMac Overview - storage and cleanup review" width="820">
</p>

<p align="center">
  <img src="screenshots/smart-care-dark.png" alt="PureMac Overview in dark appearance" width="820">
</p>

<p align="center">
  <b>English</b> |
  <a href="docs/README.ar.md">العربية</a> |
  <a href="docs/README.es.md">Español</a> |
  <a href="docs/README.ja.md">日本語</a> |
  <a href="docs/README.pt-BR.md">Português (Brasil)</a> |
  <a href="docs/README.zh-Hans.md">简体中文</a> |
  <a href="docs/README.zh-Hant.md">繁體中文</a>
</p>

<h1 align="center">PureMac</h1>

<p align="center">
  <b>Reclaim your Mac.</b><br>
  Free, open-source Mac care: cleanup, app management, storage exploration, and system checks. No subscription or telemetry.
</p>

<p align="center">
  <a href="https://github.com/momenbasel/PureMac/releases/latest"><img src="https://img.shields.io/github/v/release/momenbasel/PureMac?style=flat-square&label=Download" alt="Latest Release"></a>
  <img src="https://img.shields.io/badge/macOS-13.0+-blue?style=flat-square" alt="macOS 13.0+">
  <img src="https://img.shields.io/badge/Signed%20%26%20Notarized-Apple-success?style=flat-square" alt="Signed & Notarized by Apple">
  <img src="https://img.shields.io/badge/telemetry-none-success?style=flat-square" alt="No telemetry">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/momenbasel/PureMac?style=flat-square" alt="MIT License"></a>
  <a href="https://github.com/momenbasel/PureMac/stargazers"><img src="https://img.shields.io/github/stars/momenbasel/PureMac?style=flat-square" alt="Stars"></a>
  <a href="https://github.com/momenbasel/PureMac/releases"><img src="https://img.shields.io/github/downloads/momenbasel/PureMac/total?style=flat-square&label=Downloads" alt="Downloads"></a>
</p>

<p align="center">
  <a href="#install">Install</a> -
  <a href="#why-this-exists">Why this exists</a> -
  <a href="#how-it-compares">How it compares</a> -
  <a href="#our-promise">Our promise</a> -
  <a href="#what-it-does">What it does</a> -
  <a href="#permissions">Permissions</a> -
  <a href="#contributing">Contributing</a>
</p>

<p align="center">
  <sub>Want more open source? Try <a href="https://github.com/momenbasel/pesty"><b>Pesty</b></a> - a free, native clipboard manager for macOS.</sub>
</p>

---

## Install

```bash
brew install --cask puremac
```

Or download the signed, notarized `.dmg` from [Releases](https://github.com/momenbasel/PureMac/releases/latest) and drag PureMac into `/Applications`. No Gatekeeper warnings, no quarantine workaround.

### Build from source

```bash
brew install xcodegen
git clone https://github.com/momenbasel/PureMac.git
cd PureMac
xcodegen generate
xcodebuild -project PureMac.xcodeproj -scheme PureMac -configuration Release \
  -derivedDataPath build build
open build/Build/Products/Release/PureMac.app
```

### Command line

Open `puremac` for a keyboard-driven workspace. Select individual cache paths,
review project artifacts, or browse your storage by size. Cleanup shows the exact
selection and asks for confirmation before permanently removing it.

```bash
brew install momenbasel/tap/puremac-cli
puremac
```

![PureMac CLI with individual selections and a running size total](cli/screenshots/clean.png)

Use `puremac clean dev --dry-run` for a preview or `--json` for scripts. See
[`cli/README.md`](cli/README.md) for controls, commands, and cleanup boundaries.

## How it compares

|  | **PureMac** | CleanMyMac | Pearcleaner | Mole | OnyX |
|---|:---:|:---:|:---:|:---:|:---:|
| Price | **Free** | $40+/yr | Free | CLI free / GUI paid | Free |
| Open source | **Yes (MIT)** | No | Source-available¹ | CLI only | No |
| Native Mac GUI | **Yes** | Yes | Yes | Terminal-first | Yes |
| No telemetry | **Yes** | No | Yes | Yes | Yes |
| No subscription | **Yes** | No | Yes | — | Yes |
| Signed + notarized | **Yes** | Yes | Yes | — | Yes |
| App uninstaller + orphans | **Yes** | Yes | Yes | Partial | No |
| App-uninstall Trash support | **Yes** | Partial | Yes | Partial | No |
| Honest about purgeable space | **Yes** | No | n/a | n/a | n/a |

<sub>¹ Pearcleaner is Apache 2.0 **+ Commons Clause** - source-available but not OSI-approved (you may not sell it). PureMac is true MIT. Comparison reflects publicly documented features as of 2026; corrections welcome via PR.</sub>

## Our promise

A Mac cleaner asks for the deepest permission macOS grants - Full Disk Access - and then deletes your files. That demands a level of trust the category has spent twenty years burning. Here's the contract PureMac holds itself to, and you can verify every line of it in the source:

- **Deletion behavior is explicit.** App uninstalls, orphan removal, and exact-duplicate removal use the Trash at user level. Dashboard/category cleanup, scheduled auto-clean, Trash emptying, Docker/Xcode runtime cleanup, administrator-authorized removal, local snapshot deletion, and CLI cleanup can permanently delete data. Review selections carefully and use CLI dry runs.
- **No telemetry, ever.** No analytics, no crash reporting, no "anonymous usage stats," no network calls to us. The app doesn't know you exist.
- **No fake urgency.** No dramatized "47 GB of junk detected!" badge, no red alarm counters, no "your Mac is at risk." We show you neutral facts and let you decide.
- **No overpromising.** We don't claim to "reclaim purgeable space," "boost RAM," or "speed up your Mac" - things no app can reliably do. See the purgeable-space note below.
- **Reviewable selection.** Manual cleanup, app-file removal, orphan removal, duplicate removal, and local snapshot deletion require confirmation. Cleanup filters show when selected items are hidden. The Smart Scan header checkbox acts on all matching results, including those below **Show more items**. Scheduled auto-clean remains unattended once enabled.
- **Auditable.** It's MIT. The exact code that decides what gets removed is in [`PureMac/Services`](PureMac/Services) and [`PureMac/Logic/Scanning`](PureMac/Logic/Scanning). Read it. Fork it. Ship your own.

If PureMac ever adds telemetry, a paywall on core features, or a fear-based scan, it will have become the thing it was built to replace. Hold us to this.

## Why this exists

Apple sells base-model Macs with 256 GB SSDs that you can't upgrade. The Mac mini, the Air, every entry-level MacBook Pro - the drive is soldered down. The next storage tier costs more than a midrange Windows laptop. Once you've paid it, every gigabyte you've already bought matters.

Most Mac cleaners are subscription apps that hide their disk usage behind a paywall, ship telemetry by default, and trade on FUD ("47 GB of junk detected!"). PureMac is the opposite:

- **One-time install.** No subscription, no trial, no account.
- **No telemetry.** It never phones home. It doesn't even know you exist.
- **Open source under MIT.** Read the code, fork it, audit it.
- **Honest scans.** "Junk" means actually-junk: cache directories the OS itself would purge, orphaned files left by apps you've already deleted, broken installer receipts, that 4 GB Xcode DerivedData blob from 2023.
- **Real uninstalls.** Drag an app, see every preference plist, cache folder, container, launch agent and log file it dropped across your library, remove all of it at once.

## What it does

### Overview

Choose **Scan this Mac** to review accessible locations. A beam crosses the display as each scan category finishes. The percentage stays visible with Reduce Motion enabled. **Stop scan** keeps the results from completed categories. Results show the largest items first. Choose a category in the size breakdown, search for a filename or path, or show only selected items. Filtering keeps your selections. The review includes the full selection and shows the operation for each path.

Click a row to expand its details. Click its checkbox to change the selection. **Select All** skips items marked with a hand, including downloaded Mail attachments. Select these individually. **Deselect All** clears all matching selections. After cleaning a category, the remaining results and **Cleanup receipt** stay available.

The receipt separates files moved to the Trash from permanent removals and tool-managed cleanup. Choose **Put Back** on a supported Trash entry to restore it to its original folder. If that location is occupied, PureMac leaves both items where they are. **Save receipt…** writes all outcomes to a local text file. Choose **Return to results** to continue reviewing. Press **⌘K** to find a tool. Use **Back** or **⌘[** to return to the previous section.

### App Uninstaller
Discovers everything in `/Applications` and `~/Applications`, then uses a 10-level matching engine (bundle ID, team identifier, entitlements, Spotlight metadata, container discovery, company-name heuristics, partial path matches) to find related files on your disk. Matching is heuristic. Review the exact paths before moving them to the Trash. Protected items that require permanent removal have a separate confirmation. PureMac measures their folder contents in the background. Incomplete measurements stay unknown. Shared APFS blocks can make the space freed smaller than the estimate. Three sensitivity tiers - Strict, Enhanced, Deep - let you choose how aggressive that match is. Apple system apps are excluded from the uninstall list automatically. You can also right-click any app in Finder and choose **Services → Uninstall with PureMac** to jump straight into its related-files scan.

### Orphan Finder
Walks `~/Library` and surfaces files left behind by apps that no longer exist on disk. The matcher compares against bundle identifiers and normalized names of every installed app, so a leftover `~/Library/Containers/com.foo.bar` from an app you deleted in 2022 shows up clearly.

### System Cleaner
Smart Scan checks each category in sequence and reports progress as files are found. You can stop a scan and keep the categories already completed:

- **System Junk** - system caches, logs, temp files
- **User Cache** - dynamically discovered, no hardcoded app list
- **AI Apps** - Ollama and LM Studio logs, caches, opt-in history cleanup
- **Mail Files** - downloaded attachments, included in cleanup only when you select them individually
- **Trash Bins** - empties all bins, including external volumes
- **Large & Old Files** - >100 MB or older than 1 year (never auto-selected)
- **Xcode Junk** - DerivedData, Archives, simulator caches, downloaded simulator runtimes (deleted via `simctl runtime delete`; never auto-selected), and XcodeBuildMCP or MobileBuildMCP DerivedData (never auto-selected, so scheduled cleanup leaves it alone; manual cleanup moves it to the Trash while holding the tool's storage lock, which does not detect a running build)
- **Brew Cache** - Homebrew download caches within approved cache locations
- **Node Cache** - npm, yarn classic, pnpm content-addressable store
- **Dev Tool Caches** - Bun, uv, pip, Poetry, CocoaPods, Swift Package Manager, Gradle, Cargo, Go, Deno, Dart pub, Playwright, Puppeteer, node-gyp, and Electron download or build caches, one row per cache location; Maven and NuGet are listed but never auto-selected. uv and Go are cleaned with their own commands, and Gradle is skipped while it is running. See [Dev Tool Caches](docs/DEV-TOOL-CACHES.md)
- **Project Builds** - build and cache folders inside your projects: web (`.next`, `.nuxt`, `.svelte-kit`, `.angular`, `.astro`, `.turbo`, `dist`, `build`, `out` and others), backend (Maven `target`, .NET `bin` and `obj`, Python `build`, `dist` and tool caches, CMake `build`, Elixir `_build`), iOS (Xcode `build` and `DerivedData`, SwiftPM `.build`) and Android and Flutter (Gradle `build`, `.gradle` and `.cxx`, Flutter `build` and `.dart_tool`). A folder counts only beside its project file. Hidden folders are permanently deleted. Folders with visible names go to the Trash, and are listed only when git ignores them and tracks nothing inside, which needs git from the Command Line Tools, Xcode or Homebrew. Never auto-selected
- **Docker Cache** - images, containers, build cache

> **On "purgeable space":** PureMac shows your APFS purgeable space in the storage breakdown for transparency, but it deliberately does **not** list it as junk to delete. Purgeable space is reserved and reclaimed by macOS itself - no third-party app can reliably free it, and even the Finder's purgeable figure is known to be inaccurate. Cleaners that claim to "reclaim purgeable space" are overpromising. We'd rather be honest than impressive.

### Storage and file review

**Apple Features** brings together the supported controls for Siri, Apple Intelligence, Image Playground, Genmoji, writing assistance, summaries, inline predictions, analytics, and personalized ads. Instructions follow the installed macOS version and open the relevant Settings pane or app. PureMac cannot reliably read or change these protected switches itself; opening Settings never marks a feature disabled.

The **Storage** tab in Apple Features measures known model assets, downloaded screen savers, GarageBand support files, Apple Loops, and local device backups. Missing, inaccessible, and partial results are distinguished. System-managed content is shown for review and is excluded from cleanup totals. Model storage is not promised as recoverable space. See the [Apple controls and storage research](docs/APPLE-FEATURES.md) for sources and version limits.

Local iPhone and iPad backups have a separate manual review. Nothing is preselected or scheduled. Selected backups move to the Trash after confirmation and fresh checks for changes, symbolic links, and exclusions. Keep any backup you may need to restore a device; space is not reclaimed until the Trash is emptied.

**Space Explorer** measures the allocated space inside a folder you choose. Press **⌘F** to find an entry in the current folder. Drill into directories, use Back to return to the previous folder and its filter, or start a duplicate search there. Choose **Rescan** to compare allocated space with the previous scan of that folder. **Changes only** shows newly listed paths and size changes. **No longer listed** shows previous measurements for missing paths, including those that may have become inaccessible. Comparisons stay in memory. Hard links and fully shared APFS clones count once per scanned tree. Allocated size is an estimate of what a deletion could release. Packages are measured without exposing their contents as navigable folders. Skipped and inaccessible items are reported.

**Duplicate Finder** skips empty files and groups nonempty files with matching sizes and SHA-256 content hashes. Hard links are not counted as separate recoverable copies. Choose which copy to keep. Selected extras move to the Trash only after confirmation and a fresh check of both the keeper and the selected files. Emptying the Trash is a separate step.

**Similar Photos** compares image thumbnails using perceptual hashes, color, and aspect ratio. Review likely matches side by side and reveal them in Finder. Similarity is an estimate, so this tool does not remove photos. Each scan checks up to 500 images and 10,000 directory entries, with a visible notice when a limit is reached. Photo libraries, app packages, symbolic links, and cloud-only files are skipped.

Individual cleanup categories support name/path search, size and age filters, sorting, and selection of visible rows. Right-click a cleanup result to always exclude its path. Exclusions also protect containing folders from cleanup and apply to scheduled runs; manage them in Settings.

### Protection and performance

**Protection** checks Gatekeeper, FileVault, the application firewall, System Integrity Protection, and installed XProtect metadata. A failed or unavailable check stays unknown. It also provides shortcuts to privacy and permission settings. This is a configuration audit, not an antivirus or malware scanner.

**Performance** includes a collapsible CPU–Memory card with live app/process usage, app icons, sorting, search and helper grouping. CPU percentages use the Mac’s total capacity; memory shows resident usage, so shared pages can appear in more than one process. The card stops sampling processes when closed or when the Performance window loses focus. Summary sampling also stops outside the active Performance page unless the menu-bar system monitor is enabled. Startup/background items have their own collapsible card, and local snapshots are listed separately. A launch definition is not proof that a process is running. You can open Login Items or Activity Monitor and delete a specific Time Machine local snapshot after confirmation. Snapshot sizes are not estimated, and system update snapshots cannot be removed here.

### App updates

Check for updates to Homebrew-managed cask apps and choose which ones to upgrade. PureMac runs Homebrew with analytics disabled and shows command failures. These actions use the network and Homebrew's package sources. Apps installed outside Homebrew are not covered; an App Store shortcut is provided for those managed by Apple.

### Scheduled Cleaning
Set an interval in Settings to scan while PureMac is running. The next run updates when you change the interval. A pending manual review defers the scheduled run until you finish. Auto-clean is a separate setting with a minimum size threshold. Emptying the Trash requires a manual review.

### Settings

Open **Settings** using the gear in the sidebar or the standard macOS Settings command. Under **General**, choose System, Light or Dark appearance and turn **Animate interface transitions** on or off. PureMac also respects macOS Reduce Motion. General settings include language, Full Disk Access status, startup, sound and safety.

Under **Menu Bar**, turn on the optional system monitor to see CPU, memory, disk usage and network rates. Open the menu to see the busiest processes and jump back into a scan or an existing review. Temperature readings use an undocumented IOKit interface on supported Apple silicon Macs and can be unavailable. The ring counts available readings within your thresholds.

**Usage alerts** flag sustained high usage after 30 seconds. You can set a memory limit per app and opt into Notification Center alerts separately. The monitor keeps PureMac running when you close the window. Measurements stay on your Mac.

The **Updates** tab shows the installed version and build and checks official GitHub app releases on request. CLI releases, drafts and prereleases are excluded. Choose the update method for Homebrew instructions or a DMG/ZIP download link. The check reports availability; it does not install an update or run Homebrew.

## Permissions

PureMac needs **Full Disk Access** to read the locations macOS hides from every app by default - Mail downloads, Safari data, the TCC database, protected app containers. Without it, some cleanup categories and app-container scans will be incomplete. The locations available depend on your macOS version and permissions.

You can start your first scan from Overview with the access PureMac already has. Use the access controls in scan results or Settings to include protected locations. The setup guide is also available from the Help menu.

What PureMac does *not* do:
- It does not collect telemetry, crash reports, or usage analytics.
- Local scans and cleanup work offline. Checking for or installing Homebrew app updates requires a network connection.
- It does not upload or transmit scanned paths or deleted data.

## Troubleshooting

### Launchpad / Dock shows a stale or dull PureMac icon

macOS aggressively caches app icons in LaunchServices. After a Homebrew **reinstall or upgrade** the Dock and Launchpad can keep showing the old cached icon. If a stale icon persists, re-register only PureMac and restart the Dock (adjust the app path if you installed it elsewhere):

```bash
/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister \
  -f "/Applications/PureMac.app"
killall Dock
```

Give it a minute to re-seed, then open PureMac once. If it still sticks, a restart (or Safe Mode boot) forces a full rebuild.

## Screenshots

| Overview | Dark appearance |
|---|---|
| ![Overview](screenshots/smart-care.png) | ![Dark appearance](screenshots/smart-care-dark.png) |

![Scan results showing category estimates, individual file selections and the review action](screenshots/scan-results.png)

| Apple Features | Apple Storage |
|---|---|
| ![Apple Features](screenshots/apple-features.png) | ![Apple Storage](screenshots/apple-storage.png) |

| Space Explorer | Duplicate Finder |
|---|---|
| ![Space Explorer](screenshots/space-explorer.png) | ![Duplicate Finder](screenshots/duplicate-finder.png) |

| Protection | App Updates |
|---|---|
| ![Protection](screenshots/protection.png) | ![App Updates](screenshots/app-updates.png) |

<p align="center">
  <img src="screenshots/similar-photos.png" alt="Similar Photos comparing sample images for manual review" width="820">
</p>

Overview and scan results use sample data rendered in the native Mac views. File tools use sample files and images.

## Architecture

```
PureMac/
  Logic/Scanning/     - Heuristic scan engine, locations database, conditions
  Logic/Utilities/    - Structured logging
  Models/             - Data models, typed errors
  Services/           - Scanning, cleanup, file tools, protection, updates, scheduler
  ViewModels/         - Centralized app state
  Views/              - Native SwiftUI views
    Apps/             - App uninstaller views
    Components/       - Shared components (FDA demo, permission sheet, theme)
    Orphans/          - Orphan finder
    Tools/            - Space, duplicates, similar photos, protection, performance, updates
    Settings/         - Native Form-based settings
```

Key components:
- **AppPathFinder** - 10-level heuristic matching engine for discovering app-related files
- **Locations** - 120+ macOS filesystem search paths
- **Conditions** - 25 per-app matching rules for edge cases (Xcode, Chrome, VS Code, etc.)
- **PermissionCoordinator** - Single source of truth for FDA prompts, polling, and post-grant retries
- **FullDiskAccessManager** - TCC probe + registration; broad probe paths (Mail, Safari, Messages, AddressBook, Calendars) so macOS catalogs the bundle reliably
- **CleaningEngine** - Symlink-resistant deletion with an allow-list, NSAppleScript-based admin escalation for root-owned items, NUL-separated path staging for xargs

## Security

- Core-cleaner symlink-risk reduction: `CleaningEngine` resolves paths before validation and again near user-level deletion. Because final removal remains path-based, this narrows but cannot eliminate every TOCTOU race; other removal workflows have separate checks.
- Core-cleaner allow-list: `CleaningEngine` refuses a user-level path outside its explicit safe roots. App-uninstaller and orphan flows use their own policies.
- Admin escalation is gated by its own explicit allow-list; root-owned items outside those permitted roots are refused.
- System app protection: Apple's bundles cannot be uninstalled, regardless of selection.
- Manual destructive workflows require confirmation. Exact duplicates retain one protected copy and recheck files before moving extras to the Trash. Scheduled auto-clean remains unattended after enablement.

If you find a vulnerability, please open a private security advisory rather than a public issue.

## Contributing

Pull requests welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

Especially welcome:
- Per-category size and date filter presets
- Wider XCTest coverage for `AppState` and the scan engine
- Translations beyond the current set (en, ar, de, el, es, fa, fr, it, ja, pl, pt-BR, ru, uk, zh-Hans, zh-Hant)
- App icon design

## Acknowledgments

- **[@nguyenhuy158](https://github.com/nguyenhuy158)** - Search and filter feature ([#18](https://github.com/momenbasel/PureMac/issues/18), [#29](https://github.com/momenbasel/PureMac/pull/29))
- **[@edufalcao](https://github.com/edufalcao)** - Cleaning safety guards and confirmation dialogs ([#30](https://github.com/momenbasel/PureMac/pull/30))
- **[@zeck00](https://github.com/zeck00)** - UI overhaul ([#31](https://github.com/momenbasel/PureMac/pull/31)), app uninstaller with system app protection ([#32](https://github.com/momenbasel/PureMac/pull/32)), onboarding experience ([#33](https://github.com/momenbasel/PureMac/pull/33))
- **[@0x-man](https://github.com/0x-man)** - Symlink security vulnerability report ([#25](https://github.com/momenbasel/PureMac/issues/25))
- **[@ansidev](https://github.com/ansidev)** - Checkbox interaction bug report ([#34](https://github.com/momenbasel/PureMac/issues/34))
- **[@fengcheng01](https://github.com/fengcheng01)** - App uninstaller feature request ([#28](https://github.com/momenbasel/PureMac/issues/28))
- **[@scholzfuni](https://github.com/scholzfuni)** - Modularization proposal ([#23](https://github.com/momenbasel/PureMac/issues/23))
- **[@Zonharo](https://github.com/Zonharo)** - In-app auto-update request ([#94](https://github.com/momenbasel/PureMac/issues/94))

## Star History

If PureMac saved you some disk space, a star helps other people find it.

<a href="https://github.com/momenbasel/PureMac/stargazers">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/star-history-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="assets/star-history.svg" />
    <img alt="PureMac star history chart" src="assets/star-history.svg" width="720" />
  </picture>
</a>

## More open source

- **[Pesty](https://github.com/momenbasel/pesty)** - a free, open-source clipboard manager for macOS. Color-coded history, pinboards, instant search, keyboard-fast paste. Signed, notarized, `brew install --cask momenbasel/pesty/pesty`.

## Also try

[JMacy](https://jmacy.xyz) - the best and fastest downloader for macOS. Multi-connection segmented downloads that saturate your line, plus browser capture and torrents.

## License

MIT. See [LICENSE](LICENSE). Use it, fork it, ship it under your own name if you want - the only thing the license asks is that the notice stays.
