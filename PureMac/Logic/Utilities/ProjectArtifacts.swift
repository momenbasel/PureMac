import Foundation

/// The "Project Builds" category: build and cache folders inside projects.
///
/// A folder name alone proves nothing, so a folder counts only beside a
/// manifest of its tool. A hidden name belongs to one tool, and the manifest is
/// proof enough. A visible name can also be source or hold the user's own files,
/// so git must ignore it as well, and it goes to the Trash.
///
/// Deliberately absent: `.vercel` (env files), `.wrangler` (local database
/// state), `Pods`, `vendor` and `.venv` (dependencies, not builds).
enum ProjectArtifacts {
    struct Rule {
        let tool: String
        /// File names, or `*.ext` for a name the project chooses.
        let manifests: [String]
        let folders: [String]
    }

    /// The first matching rule wins, so the order is meaningful.
    static let rules: [Rule] = [
        Rule(tool: "Flutter", manifests: ["pubspec.yaml"], folders: ["build", ".dart_tool"]),
        Rule(tool: "Gradle", manifests: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
             folders: ["build", ".gradle", ".cxx"]),
        Rule(tool: "Xcode", manifests: ["*.xcodeproj", "*.xcworkspace"], folders: ["build", "DerivedData"]),
        Rule(tool: "SwiftPM", manifests: ["Package.swift"], folders: [".build"]),
        Rule(tool: "Maven", manifests: ["pom.xml"], folders: ["target"]),
        Rule(tool: ".NET", manifests: ["*.csproj", "*.fsproj", "*.vbproj"], folders: ["bin", "obj"]),
        Rule(tool: "CMake", manifests: ["CMakeLists.txt"], folders: ["build"]),
        Rule(tool: "Elixir", manifests: ["mix.exs"], folders: ["_build"]),
        Rule(tool: "Python", manifests: ["pyproject.toml", "setup.py", "setup.cfg", "tox.ini", "requirements.txt"],
             folders: ["build", "dist", ".mypy_cache", ".ruff_cache", ".pytest_cache", ".tox"]),
        Rule(tool: "Next.js", manifests: ["package.json"], folders: [".next"]),
        Rule(tool: "Nuxt", manifests: ["package.json"], folders: [".nuxt", ".output"]),
        Rule(tool: "SvelteKit", manifests: ["package.json"], folders: [".svelte-kit"]),
        Rule(tool: "Angular", manifests: ["package.json"], folders: [".angular"]),
        Rule(tool: "Astro", manifests: ["package.json"], folders: [".astro"]),
        Rule(tool: "Docusaurus", manifests: ["package.json"], folders: [".docusaurus"]),
        Rule(tool: "Turborepo", manifests: ["package.json"], folders: [".turbo"]),
        Rule(tool: "Parcel", manifests: ["package.json"], folders: [".parcel-cache"]),
        Rule(tool: "Storybook", manifests: ["package.json"], folders: ["storybook-static"]),
        Rule(tool: "JavaScript", manifests: ["package.json"], folders: ["dist", "build", "out"]),
    ]

    private static let rulesByFolder = Dictionary(
        grouping: rules.flatMap { rule in rule.folders.map { (folder: $0, rule: rule) } }, by: { $0.folder }
    ).mapValues { $0.map { $0.rule } }

    /// The walk never yields hidden folders, so it looks them up by manifest.
    static let hiddenFoldersByManifest = Dictionary(
        grouping: rules.flatMap { rule in
            rule.manifests.flatMap { manifest in
                rule.folders.filter { !movesToTrash($0) }.map { (manifest: manifest, folder: $0) }
            }
        }, by: { $0.manifest }
    ).mapValues { $0.map { $0.folder } }

    /// `/usr/bin/git` is left out: without developer tools it is a shim that
    /// opens an install dialog.
    private static let gitPaths = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
    ]

    static func movesToTrash(_ path: String) -> Bool {
        !(path as NSString).lastPathComponent.hasPrefix(".")
    }

    /// True for a folder that cleaning moves to the Trash, so Put Back may
    /// restore it. The folder is gone by then, so only its path is checked.
    static func canPutBack(_ path: String, home: String) -> Bool {
        movesToTrash(path) && path.hasPrefix(home + "/")
            && rulesByFolder[(path as NSString).lastPathComponent] != nil
    }

    /// The tool that made this folder, or nil when it must be left alone.
    /// Shared by the scan and the check right before cleaning.
    static func tool(forFolder path: String, home: String) -> String? {
        let folder = (path as NSString).lastPathComponent
        guard let candidates = rulesByFolder[folder],
              ScanEngine.isProjectArtifactPath(path, named: folder, home: home) else { return nil }
        let project = (path as NSString).deletingLastPathComponent
        guard !project.split(separator: "/").contains("node_modules"),
              let rule = candidates.first(where: { hasManifest($0, in: project) }),
              !movesToTrash(path) || isIgnoredByGit(folder, in: project) else { return nil }
        return rule.tool
    }

    private static func hasManifest(_ rule: Rule, in project: String) -> Bool {
        rule.manifests.contains { manifest in
            guard manifest.hasPrefix("*") else { return ScanEngine.isRegularFile(project + "/" + manifest) }
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: project)) ?? []
            return entries.contains { $0.hasSuffix(manifest.dropFirst()) }
        }
    }

    /// `check-ignore` succeeds only for an ignored folder that holds no tracked
    /// file. When git ignores the whole project, as in a home folder kept in git
    /// with `*` ignored, its answer says nothing about this folder.
    private static func isIgnoredByGit(_ folder: String, in project: String) -> Bool {
        guard let git = gitPaths.first(where: FileManager.default.isExecutableFile(atPath:)) else { return false }
        // A scanned repository is untrusted, and its config can name programs for
        // git to run: an fsmonitor, or a remote that git asks for a missing
        // object. Git before 2.44 ignores GIT_NO_LAZY_FETCH, so the only transport
        // allowed is a random name. The config could define a fixed one.
        func ignores(_ path: String) -> Bool {
            SimulatorRuntimeSupport.runStatus("/usr/bin/env", [
                "GIT_NO_LAZY_FETCH=1", "GIT_ALLOW_PROTOCOL=\(UUID().uuidString)",
                git, "-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit",
                "-C", project, "check-ignore", "-q", "--", path,
            ]) == 0
        }
        return ignores(folder) && !ignores(".")
    }
}
