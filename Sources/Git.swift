import Foundation

private struct GitError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }

    // Neither a remote's full URL nor its arbitrary output belongs in an alert.
    static func failure(_ text: String, _ action: String) -> GitError {
        let log = text.lowercased()
        func mentions(_ values: String...) -> Bool { values.contains { log.contains($0) } }
        if mentions("authentication", "permission denied", "could not read username", "askpass", "could not read password", "host key verification", "credential", "403", "401") {
            return GitError("Git needs access to the remote. Verify your HTTPS credentials or SSH key in Terminal. For Overleaf, use a Git authentication token with your credential helper.")
        }
        if mentions("not possible to fast-forward", "diverging branches") {
            return GitError("You and your collaborators both have new commits. Reconcile them in Terminal and retry the push.")
        }
        if mentions("non-fast-forward", "need to specify how to reconcile", "fetch first", "stale info") {
            return GitError("The remote has changes missing here. Pull first. If both sides have commits, reconcile them in Terminal and retry the push.")
        }
        if mentions("would be overwritten", "local changes", "unmerged", "conflict") {
            return GitError("Local work needs attention. Save or move affected files and resolve any conflicts in Terminal first.")
        }
        if mentions("could not resolve", "unable to access", "connection refused", "timed out", "could not read from remote", "repository not found", "does not appear to be a git repository", "couldn't find remote ref") {
            return GitError("Git couldn’t reach the requested repository or branch. Check the address, network connection and repository access.")
        }
        if mentions("identity unknown", "auto-detect email", "empty ident", "user.name", "user.email") {
            return GitError("Set your Git user.name and user.email in Terminal before committing.")
        }
        if mentions("index.lock", "another git process") {
            return GitError("Another Git operation is using this repository. Wait for it to finish, then try again.")
        }
        if mentions("nothing to commit", "no changes added") {
            return GitError("No selected changes remain. Review the current files and try again.")
        }
        return GitError("Git couldn’t \(action). Check the repository in Terminal for details.")
    }
}

/// Called from a background queue. Data for machine-readable queries never
/// includes stderr. Network operations use installed credentials, without a TTY.
private enum Git {
    static func run(_ arguments: [String], in folder: URL, action: String? = nil,
                    accepting: Set<Int32> = [], index: URL? = nil) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.currentDirectoryURL = folder
        task.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false"] +
            (arguments.first == "check-ignore" ? [] : ["--literal-pathspecs"]) + arguments
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/false"
        env["GIT_SSH_COMMAND"] = "/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=20"
        env["GIT_ALLOW_PROTOCOL"] = "https:ssh:file"
        env["GIT_EDITOR"] = "/usr/bin/false"
        if let index { env["GIT_INDEX_FILE"] = index.path }
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = action == nil ? FileHandle.nullDevice : pipe
        do { try task.run() }
        catch { throw GitError("Can’t start Git. Check the project folder and the macOS command line tools.") }
        let timeout = DispatchWorkItem { [weak task] in
            guard let task, task.isRunning else { return }
            let pid = task.processIdentifier
            if pid > 1, getpgid(pid) == pid { kill(-pid, SIGTERM) }
            else { task.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: timeout)
        defer { timeout.cancel() }
        var data = Data()
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if action != nil, data.count > 131_072 { data.removeFirst(data.count - 65_536) }
        }
        task.waitUntilExit()
        if task.terminationReason == .uncaughtSignal {
            throw GitError("The Git operation was interrupted or timed out. Check its result before trying again.")
        }
        guard task.terminationStatus == 0 || accepting.contains(task.terminationStatus) else {
            throw GitError.failure(String(decoding: data, as: UTF8.self), action ?? "inspect this project")
        }
        guard let output = String(data: data, encoding: .utf8) else {
            if action != nil { return "" }
            throw GitError("A Git filename isn’t valid UTF-8. Review the files in Terminal.")
        }
        return output.hasSuffix("\n") ? String(output.dropLast()) : output
    }
}

private struct IgnoreUpdate {
    let original: Data?
    let contents: Data
}

/// Recheck the user's preview before staging, even when git status would
/// still call a file "modified". Do not read the contents of large figures.
private struct WorkingVersion: Equatable {
    let modified: Date?
    let size: UInt64?
    let inode: UInt64?

    init(_ file: URL) throws {
        let attributes: [FileAttributeKey:Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: file.path) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { attributes = [:] }
        guard attributes[.type] as? FileAttributeType != .typeDirectory else {
            throw GitError("Review the nested repository or folder replacement in Terminal before committing.")
        }
        modified = attributes[.modificationDate] as? Date
        size = (attributes[.size] as? NSNumber)?.uint64Value
        inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}

struct GitChange {
    let path: String        // Relative to the repository root, even for a subproject.
    let status: String
    let generated: Bool
    fileprivate let code: String
    fileprivate let ignore: IgnoreUpdate?
    fileprivate let version: WorkingVersion?
    fileprivate var untrackFrom: String?
    var stopsTracking: Bool { untrackFrom != nil }
    var updatesIgnore: Bool { ignore != nil }
}

struct GitRepository: Equatable {
    let root: URL
    let branch: String
    let remote: String
    private let project: URL
    private let gitDir: URL
    private let target: String

    /// Read only. No fetch and no credential request when opening a project.
    static func detect(in directory: URL) throws -> GitRepository? {
        let project = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard let result = try? Git.run(["rev-parse", "--show-toplevel", "--absolute-git-dir"], in: project) else { return nil }
        let paths = result.components(separatedBy: "\n")
        guard paths.count == 2 else { return nil }
        let root = URL(fileURLWithPath: paths[0], isDirectory: true).resolvingSymlinksInPath()
        guard project.pathComponents.starts(with: root.pathComponents) else { return nil }
        let remotes = try Git.run(["remote"], in: root).split(separator: "\n").map(String.init)
        guard let first = remotes.first else { return nil }
        let branch = try Git.run(["branch", "--show-current"], in: root)
        var remote = remotes.contains("origin") ? "origin" : first
        var target = "refs/heads/" + branch
        if !branch.isEmpty {
            let format = "%(upstream:remotename)%00%(upstream:remoteref)"
            let tracking = try Git.run(["for-each-ref", "--format=" + format, "refs/heads/" + branch], in: root)
                .components(separatedBy: "\0")
            if tracking.count == 2, !tracking[0].isEmpty {
                remote = tracking[0]
                target = tracking[1]
            } else if remotes.count > 1 && !remotes.contains("origin") {
                remote = ""
            }
        }
        return GitRepository(root: root, branch: branch, remote: remote, project: project,
                             gitDir: URL(fileURLWithPath: paths[1], isDirectory: true), target: target)
    }

    private func checkState() throws {
        guard !branch.isEmpty, !remote.isEmpty, remote != ".", target.hasPrefix("refs/heads/") else {
            throw GitError("Choose a local branch and configure its upstream remote in Terminal first.")
        }
        guard try Self.detect(in: project) == self else {
            throw GitError("Your Git branch or remote changed. Reopen the project and try again.")
        }
        let markers = ["MERGE_HEAD", "REVERT_HEAD", "CHERRY_PICK_HEAD", "rebase-merge", "rebase-apply", "sequencer"]
        if markers.contains(where: { FileManager.default.fileExists(atPath: gitDir.appendingPathComponent($0).path) }) {
            throw GitError("Finish the Git merge, rebase or other operation in Terminal first.")
        }
    }

    private var scope: String {
        let parts = project.pathComponents.dropFirst(root.pathComponents.count)
        return parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
    }

    private static let buildSuffixes = [
        ".aux", ".bbl", ".bcf", ".blg", ".dvi", ".fdb_latexmk", ".fls", ".idx", ".ilg", ".ind",
        ".lof", ".log", ".lot", ".nav", ".out", ".run.xml", ".snm", ".synctex", ".synctex.gz", ".toc", ".vrb"
    ]

    private static func finderMetadata(_ path: String) -> Bool {
        path == ".DS_Store" || path.hasSuffix("/.DS_Store")
    }

    private func outputs(_ main: URL?) -> [String] {
        guard let main else { return [] }
        let source = main.standardizedFileURL.resolvingSymlinksInPath()
        guard source.pathComponents.starts(with: project.pathComponents),
              ["tex", "ltx"].contains(source.pathExtension.lowercased()),
              FileManager.default.fileExists(atPath: source.path) else { return [] }
        let base = source.deletingPathExtension().pathComponents.dropFirst(project.pathComponents.count).joined(separator: "/")
        guard !base.isEmpty, !base.contains(where: { $0.isNewline }) else { return [] }
        return [base + ".pdf", base + "Notes.bib"]
    }

    private var ignoreFile: URL { project.appendingPathComponent(".gitignore") }

    private func readIgnore() throws -> Data? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: ignoreFile.path) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw GitError("Quire can only update a regular .gitignore file. Review it in Terminal.")
        }
        return try Data(contentsOf: ignoreFile)
    }

    private func proposedIgnore(_ products: [String]) throws -> IgnoreUpdate? {
        let existing = try readIgnore()
        let text = String(decoding: existing ?? Data(), as: UTF8.self)
        let lines = Set(text.split(whereSeparator: \.isNewline).map(String.init))
        let rules = [".DS_Store"] + Self.buildSuffixes.map { "*" + $0 }
        var missing = rules.filter { !lines.contains($0) }
        for product in products {
            let escaped = product.map { "\\[]*?".contains($0) ? "\\" + String($0) : String($0) }.joined()
            if !lines.contains(escaped) && !lines.contains("/" + escaped) { missing.append("/" + escaped) }
        }
        guard !missing.isEmpty else { return nil }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var data = existing ?? Data()
        if !text.isEmpty && text.last?.isNewline != true { data.append(contentsOf: newline.utf8) }
        data.append(contentsOf: (missing.joined(separator: newline) + newline).utf8)
        return IgnoreUpdate(original: existing, contents: data)
    }

    // Treat a rename as delete + add. With -z, spaces, quotes and embedded
    // newlines are unambiguous and no pathname is ever interpreted by a shell.
    private func status() throws -> [(String, String)] {
        let raw = try Git.run(["status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all",
                               "--", scope.isEmpty ? "." : scope], in: root)
        var seen = Set<String>()
        return try raw.split(separator: "\0").compactMap { item in
            let code = String(item.prefix(2)), path = String(item.dropFirst(3))
            guard !code.contains("U"), code != "AA", code != "DD" else {
                throw GitError("Resolve the merge conflicts in Terminal before committing.")
            }
            // Even Select All must never stage Finder data. A staged deletion
            // and its untracked local copy may appear as two rows here.
            if Self.finderMetadata(path) { return nil }
            guard seen.insert(path).inserted else {
                throw GitError("A file is both removed from the index and present on disk. Review it in Terminal.")
            }
            guard !path.isEmpty, path.hasPrefix(scope), !path.hasSuffix("/") else {
                throw GitError("Review the nested repository or unusual path in Terminal before committing.")
            }
            return (path, code)
        }
    }

    /// No worktree or index changes until the user confirms this selection.
    func prepareCommit(main: URL?) throws -> [GitChange] {
        try checkState()
        let products = outputs(main)
        let ignorePath = scope + ".gitignore"
        var rows = try status()
        let deleted = rows.contains { $0.0 == ignorePath && $0.1.contains("D") }
        let ignored = try Git.run(["check-ignore", "--", ".gitignore"], in: project, accepting: [1])
        let ignore = deleted || !ignored.isEmpty ? nil : try proposedIgnore(products)
        if ignore != nil && !rows.contains(where: { $0.0 == ignorePath }) { rows.append((ignorePath, "")) }
        var changes = try rows.compactMap { path, code -> GitChange? in
            let generated = Self.buildSuffixes.contains(where: path.hasSuffix) || products.contains(String(path.dropFirst(scope.count)))
            if generated && code == "??" { return nil }
            let update = path == ignorePath ? ignore : nil
            let status: String
            if update != nil { status = "Build rules" }
            else if code.last == "D" || code == "D " { status = "Deleted" }
            else if code == "??" || code.hasPrefix("A") { status = "Added" }
            else { status = "Modified" }
            let version = try WorkingVersion(root.appendingPathComponent(path))
            return GitChange(path: path, status: status, generated: generated, code: code, ignore: update, version: version)
        }
        // Include clean, previously committed files too. Only offer to remove
        // their Git entries, never to commit their current contents.
        let head = try Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: root, accepting: [1])
        if !head.isEmpty {
            let paths = try Git.run(["ls-tree", "-rz", "--name-only", head, "--", scope.isEmpty ? "." : scope], in: root)
            for path in paths.split(separator: "\0").map(String.init) where Self.finderMetadata(path) {
                changes.append(GitChange(path: path, status: "Stop tracking", generated: false, code: "",
                                         ignore: nil, version: nil, untrackFrom: head))
            }
        }
        return changes.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func commit(_ changes: [GitChange], message: String) throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !changes.isEmpty, !message.isEmpty, !message.contains("\0") else {
            throw GitError("Select files and enter a commit message.")
        }
        try checkState()
        let rows = Dictionary(uniqueKeysWithValues: try status())
        let ignorePath = scope + ".gitignore"
        let removals = changes.filter(\.stopsTracking)
        let files = changes.filter { !$0.stopsTracking }
        if !removals.isEmpty {
            let head = try Git.run(["rev-parse", "--verify", "HEAD"], in: root)
            guard removals.allSatisfy({ $0.untrackFrom == head && $0.path.hasPrefix(scope) && Self.finderMetadata($0.path) }) else {
                throw GitError("The repository changed during review. Check the current files and try again.")
            }
        }
        for change in files {
            let current = rows[change.path]
            let pending = change.path == ignorePath && change.updatesIgnore && change.code.isEmpty
            guard current == change.code || (current == nil && pending),
                  try WorkingVersion(root.appendingPathComponent(change.path)) == change.version else {
                throw GitError("The working files changed during review. Check the current files and try again.")
            }
        }
        if let update = changes.first(where: { $0.path == ignorePath })?.ignore {
            guard try readIgnore() == update.original else {
                throw GitError(".gitignore changed during review. Review the files again.")
            }
            try update.contents.write(to: ignoreFile, options: update.original == nil ? .withoutOverwriting : .atomic)
        }
        if !removals.isEmpty {
            try commitRemovingMetadata(files: files.map(\.path), removals: removals.map(\.path), message: message)
            return
        }
        // A deleted file already staged for deletion no longer matches 'add'.
        let stage = changes.filter { $0.code != "D " || $0.updatesIgnore }.map(\.path)
        if !stage.isEmpty {
            _ = try Git.run(["add", "--all", "--"] + stage, in: root, action: "stage these files")
        }
        // --only keeps unrelated staged work out of this commit and in the index.
        _ = try Git.run(["commit", "--only", "-m", message, "--"] + changes.map(\.path),
                        in: root, action: "commit the selected files")
    }

    // A path-limited commit reads from disk and would re-add a file after
    // "rm --cached". Use a private index so Finder keeps its files and the
    // user's other staged changes never enter the commit.
    private func commitRemovingMetadata(files: [String], removals: [String], message: String) throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("QuireIndex-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let index = scratch.appendingPathComponent("index")
        _ = try Git.run(["read-tree", "HEAD"], in: root, index: index)
        if !files.isEmpty {
            _ = try Git.run(["add", "--all", "--"] + files, in: root, action: "stage these files", index: index)
        }
        _ = try Git.run(["update-index", "--force-remove", "--"] + removals, in: root, index: index)
        _ = try Git.run(["commit", "-m", message], in: root, action: "commit the selected files", index: index)
        do {
            _ = try Git.run(["reset", "-q", "HEAD", "--"] + files + removals, in: root)
        } catch {
            throw GitError("The commit was saved locally. Check the staging area in Terminal before pushing.")
        }
    }

    private func trackingCommit() throws -> String {
        let shared = "refs/remotes/" + remote + "/" + target.dropFirst("refs/heads/".count)
        return try Git.run(["rev-parse", "--verify", "--quiet", shared], in: root, accepting: [1])
    }

    func hasUnpushedCommits() throws -> Bool {
        guard !branch.isEmpty, !remote.isEmpty else { return false }
        let head = try Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: root, accepting: [1])
        guard !head.isEmpty else { return false }
        let tracking = try trackingCommit()
        guard !tracking.isEmpty else { return true }
        return try Git.run(["rev-list", "--count", tracking + ".." + head], in: root) != "0"
    }

    func pull() throws {
        try checkState()
        let edits = try Git.run(["status", "--porcelain=v1", "-z", "--untracked-files=no"], in: root)
        guard edits.isEmpty else {
            throw GitError("This repository has uncommitted changes. Commit or stash them in Terminal before pulling.")
        }
        _ = try Git.run(["pull", "--ff-only", "--no-rebase", "--no-recurse-submodules", "--no-autostash",
                         "--no-edit", "--", remote, target], in: root, action: "pull changes")
    }

    func push() throws {
        try checkState()
        // Push Only and retries also send commits made outside Quire. A later
        // deletion cannot remove metadata from an earlier unpublished commit.
        let tracking = try trackingCommit()
        let range = tracking.isEmpty ? "HEAD" : tracking + "..HEAD"
        let paths = try Git.run(["log", "--format=", "--name-only", "-z", "--no-renames", "--root",
                                 "--diff-merges=first-parent", "--diff-filter=AMT", range, "--"], in: root)
        if paths.split(separator: "\0").contains(where: { Self.finderMetadata(String($0)) }) {
            throw GitError("A pending commit contains .DS_Store data. Review the unpublished commits in Terminal before pushing. Your history is unchanged.")
        }
        _ = try Git.run(["push", "--set-upstream", "--no-follow-tags", "--", remote, "HEAD:" + target],
                        in: root, action: "push your commits")
    }

    /// Clone into a fresh sibling, then atomically claim the chosen name. A
    /// failed clone never overwrites an existing directory, even an empty one.
    static func clone(url: String, into destination: URL) throws {
        let source = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard destination.isFileURL, !source.isEmpty, !source.hasPrefix("-"),
              source.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw GitError("Enter a Git clone URL or an absolute local repository path.")
        }
        var address = source
        if source.hasPrefix("/") || source.hasPrefix("~/") {
            address = (source as NSString).expandingTildeInPath
        } else if source.contains("://") {
            guard let parts = URLComponents(string: source), parts.password == nil,
                  parts.query == nil, parts.fragment == nil,
                  (["https","ssh"].contains(parts.scheme?.lowercased() ?? "") && !(parts.host ?? "").isEmpty)
                    || (parts.scheme == "file" && (parts.host ?? "").isEmpty && parts.path.hasPrefix("/")) else {
                throw GitError("Use an HTTPS, SSH or local clone URL without a password. Configure credentials in Terminal.")
            }
        } else if source.range(of: #"^(?:[A-Za-z0-9._-]+@)?[A-Za-z0-9][A-Za-z0-9.-]*:[^: ].*$"#,
                               options: .regularExpression) == nil {
            throw GitError("Enter an HTTPS or SSH clone URL, or a full local path.")
        }
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".quire-clone-" + UUID().uuidString, isDirectory: true)
        let collision = GitError("This project name is already in use. Choose another name or location.")
        guard !fm.fileExists(atPath: destination.path) else { throw collision }
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        _ = try Git.run(["clone", "--no-local", "--", address, stage.path], in: parent, action: "clone the repository")
        guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw collision }
            throw GitError("Couldn’t create the project folder. Check the destination and try another location.")
        }
    }
}
