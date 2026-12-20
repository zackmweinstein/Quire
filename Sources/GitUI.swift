import AppKit

/// One active-project probe, no polling and no network activity until the user
/// requests it. Only the main actor owns editor state and presents dialogs.
@MainActor
final class GitUI {
    private unowned let app: Quire
    private let queue = DispatchQueue(label: "local.quire.git", qos: .userInitiated)
    private weak var project: Project?
    private var repository: GitRepository?
    private var generation = 0
    private(set) var busy = false

    init(_ app: Quire) { self.app = app }

    var available: Bool {
        project != nil && project === app.active && !app.editingTemplates && repository != nil
    }

    // Calling Apple's git shim can prompt to install developer tools. Skip
    // that for ordinary folders. A worktree may have a .git file instead.
    nonisolated private static func probe(_ directory: URL) -> GitRepository? {
        var parent = directory.local
        while true {
            if parent.appendingPathComponent(".git").exists {
                return try? GitRepository.detect(in: directory)
            }
            guard parent.pathComponents.count > 1 else { return nil }
            parent.deleteLastPathComponent()
        }
    }

    func detect(force: Bool = false) {
        let next = app.active
        guard !busy, force || next !== project else { return }
        generation += 1
        let request = generation
        if next !== project { repository = nil }
        project = next
        updateButtons()
        guard let next, !next.isTemplates else { return }
        let directory = next.dir
        queue.async { [weak self] in
            let repo = GitUI.probe(directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.generation else { return }
                self.repository = repo
                self.updateButtons()
            }
        }
    }

    func updateButtons() {
        let visible = available
        let target = repository.map { "\($0.remote) · \($0.branch)" } ?? ""
        for (button, title) in [(app.gitPullButton, "Pull"), (app.gitPushButton, "Commit & Push…")] {
            button.isHidden = !visible
            button.isEnabled = visible && !busy && app.active?.task == nil
            button.toolTip = visible ? "\(title)   \(target)" : title
            button.setAccessibilityLabel(title)
        }
        app.stage.needsLayout = true
    }

    /// A document-modal sheet prevents a save or tab switch during checkout
    /// while leaving AppKit responsive. Git works entirely off the main thread.
    private func run<T>(_ title: String, task: @escaping () throws -> T,
                        done: @escaping (Result<T,Error>) -> Void) {
        guard !busy, let window = app.mainWindow else { return }
        guard window.attachedSheet == nil else {
            app.flash("Finish the open dialog and try again.", error: true)
            return
        }
        busy = true
        generation += 1
        updateButtons()
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 388, height: 78),
                            styleMask: [.titled], backing: .buffered, defer: false)
        let indicator = NSProgressIndicator(frame: NSRect(x: 24, y: 28, width: 22, height: 22))
        indicator.style = .spinning
        indicator.isIndeterminate = true
        let caption = label(title, 13, Ink.text, .medium)
        caption.frame = NSRect(x: 60, y: 28, width: 305, height: 21)
        sheet.contentView?.addSubview(indicator)
        sheet.contentView?.addSubview(caption)
        sheet.isReleasedWhenClosed = false
        indicator.startAnimation(nil)
        var result: Result<T,Error>?
        window.beginSheet(sheet) { [weak self] _ in
            // AppKit can still report this sheet as attached inside its completion
            // handler. Finish dismissal before review, commit, or retry starts.
            DispatchQueue.main.async { [weak self, result] in
                guard let self else { return }
                self.busy = false
                self.updateButtons()
                if let result { done(result) }
                self.detect()
            }
        }
        queue.async {
            let value = Result { try task() }
            DispatchQueue.main.async {
                result = value
                window.endSheet(sheet)
            }
        }
    }

    /// A pull applies to the entire worktree, including any other open
    /// projects under that root. Never discard a dirty buffer, even on retry.
    private func ready(_ repo: GitRepository, in p: Project, pulling: Bool) -> Bool {
        if app.projects.contains(where: { $0.task != nil && $0.root?.isInside(repo.root) == true }) {
            app.alert("A build is running", "Wait for the build to finish or stop it before using Git.")
            return false
        }
        let nested = p.dir.local.path != repo.root.local.path
        if pulling && nested {
            guard app.ask("Pull the entire repository?",
                          "This will also update files outside “\(p.name)” in \(repo.root.path).",
                          ["Pull", "Cancel"]) == 0 else { return false }
        }
        let directory = pulling ? repo.root : p.dir
        let changed = Set(app.projects.flatMap(\.files).filter { $0.dirty && $0.url.isInside(directory) })
        if !changed.isEmpty {
            let names = changed.map { $0.url.lastPathComponent }.sorted().joined(separator: ", ")
            if pulling {
                app.alert("Save changes before pulling", "You have unsaved edits in \(names). Save your work, then commit or stash tracked changes before pulling.")
                return false
            }
            guard app.ask("Save before reviewing changes?", "These files will be saved to disk.\n\n\(names)",
                          ["Save All", "Cancel"]) == 0 else { return false }
            for file in changed where !app.write(file) { return false }
        }
        return true
    }

    func pull() {
        guard available, !busy, let p = project, let repo = repository, ready(repo, in: p, pulling: true) else { return }
        run("Pulling changes into \(p.name)…", task: { try repo.pull() }) { [self] result in
            refresh(repo)
            switch result {
            case .success: app.flash("Pull complete · \(p.name)")
            case .failure(let error): report("Couldn’t pull changes", error, repo)
            }
        }
    }

    func commitAndPush() {
        guard available, !busy, let p = project, let repo = repository, ready(repo, in: p, pulling: false) else { return }
        let main = p.root
        run("Checking changes in \(p.name)…", task: {
            (try repo.prepareCommit(main: main), try repo.hasUnpushedCommits())
        }) { [self] result in
            guard app.active === p else { return }
            switch result {
            case .failure(let error): report("Couldn’t check changes", error, repo)
            case .success(let (changes, pending)):
                if changes.isEmpty && !pending { app.flash("No changes to push"); return }
                let nested = p.dir.local.path != repo.root.local.path
                let dialog = CommitDialog(changes: changes, pending: pending)
                guard let choice = dialog.review(repo, nested: nested) else { return }
                push(repo, commit: choice)
            }
        }
    }

    private func push(_ repo: GitRepository, commit: CommitChoice) {
        let retry = commit.files.isEmpty
        let title = retry ? "Pushing local commits…" : "Committing and pushing changes…"
        // The inner result distinguishes a successful local commit followed
        // by a rejected push, so retry never stages or commits files again.
        run(title, task: {
            if !retry { try repo.commit(commit.files, message: commit.message) }
            return Result { try repo.push() }
        }) { [self] result in
            if !retry { refresh(repo) }
            switch result {
            case .failure(let error): report("Couldn’t commit changes", error, repo)
            case .success(.success): app.flash("Pushed \(repo.branch) to \(repo.remote)")
            case .success(.failure(let error)):
                report("Committed locally, but the push failed", error, repo, retry: true)
            }
        }
    }

    private func report(_ title: String, _ error: Error, _ repo: GitRepository, retry: Bool = false) {
        let options = retry ? ["Retry Push", "Cancel", "Open in Terminal"] : ["OK", "Open in Terminal"]
        let response = app.ask(title, error.localizedDescription, options)
        if retry && response == 0 { push(repo, commit: .pushOnly) }
        if response == options.count - 1 {
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                app.alert("Terminal wasn’t found", repo.root.path)
                return
            }
            NSWorkspace.shared.open([repo.root], withApplicationAt: terminal,
                                    configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
                if let error {
                    DispatchQueue.main.async { [weak self] in self?.app.alert("Couldn’t open Terminal", error.localizedDescription) }
                }
            }
        }
        detect(force: true)
    }

    private func refresh(_ repo: GitRepository) {
        var problems: [String] = []
        for p in app.projects where !p.isTemplates {
            let affected = p.files.filter { $0.url.standardizedFileURL.pathComponents.starts(with: repo.root.standardizedFileURL.pathComponents) }
            guard !affected.isEmpty || p.dir.isInside(repo.root) else { continue }
            for file in affected where !file.dirty {
                let url = file.url
                // A checkout may remove a file or replace it with a symlink.
                // Drop stale tabs so a later Save can't recreate them.
                guard url.exists, url.local.path == url.standardizedFileURL.path, !url.isFolder else {
                    p.files.removeAll { $0 === file }
                    if p.current === file { p.current = p.files.first }
                    continue
                }
                if file.changedOnDisk {
                    do { try file.reload() }
                    catch { problems.append(error.localizedDescription) }
                }
            }
            if p.namedRoot?.exists == false { p.namedRoot = nil }
            p.inferredRoot = nil
            p.detectRoot()
        }
        app.render()
        if !problems.isEmpty { app.alert("Some tabs couldn’t refresh", problems.joined(separator: "\n")) }
    }

    func clone() {
        guard !busy else { return }
        let base = app.active?.dir
        let suggested = (app.editingTemplates || base?.isInside(app.home) == true) ? nil : base?.deletingLastPathComponent()
        showClone(CloneDialog(directory: suggested))
    }

    private func showClone(_ dialog: CloneDialog) {
        guard let (link, destination) = dialog.details(in: app) else { return }
        run("Cloning \(destination.lastPathComponent)…", task: {
            try GitRepository.clone(url: link, into: destination)
        }) { [self] result in
            switch result {
            case .success:
                app.openURL(destination)
                app.flash("Cloned \(destination.lastPathComponent)")
            case .failure(let error):
                if app.ask("Couldn’t clone the project", error.localizedDescription, ["Edit Details…", "Cancel"]) == 0 {
                    showClone(dialog)
                }
            }
        }
    }
}

private struct CommitChoice {
    let files: [GitChange]
    let message: String
    static let pushOnly = CommitChoice(files: [], message: "")
}

@MainActor
private final class CommitDialog: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let changes: [GitChange]
    private let pending: Bool
    private var selected: IndexSet
    private let message = NSTextField()
    private let table = NSTableView()
    private let summary = label("", 12, Ink.subtle)
    private let all = NSButton(checkboxWithTitle: "Select all", target: nil, action: nil)
    private let alert = NSAlert()

    init(changes: [GitChange], pending: Bool) {
        self.changes = changes
        self.pending = pending
        selected = IndexSet(changes.indices.filter { !changes[$0].generated })
        super.init()
    }

    func review(_ repo: GitRepository, nested: Bool) -> CommitChoice? {
        let target = "\(repo.branch) → \(repo.remote)"
        let scope = nested ? "\nPushing updates the entire branch, including commits outside this project." : ""
        if changes.isEmpty {
            alert.messageText = "Push pending commits?"
            alert.informativeText = "\(target)\nYour changes are already committed locally.\(scope)"
            alert.addButton(withTitle: "Push")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            return alert.runModal() == .alertFirstButtonReturn ? .pushOnly : nil
        }
        alert.messageText = "Commit & Push"
        let cleanup = changes.contains(where: \.stopsTracking) ?
            "\n“Stop tracking” removes Finder metadata from Git and keeps local files." : ""
        alert.informativeText = target + "\nCommit the full contents of each selected file." + cleanup +
            (pending ? "\nPush Only sends existing commits without committing these files." : "") + scope
        let height = CGFloat(min(7, changes.count)) * 28 + 4
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 424, height: height + 80))
        message.frame = NSRect(x: 0, y: 8, width: 424, height: 25)
        message.placeholderString = "Commit message"
        message.setAccessibilityLabel("Commit message")
        message.delegate = self
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 46, width: 424, height: height))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: .init("changes"))
        column.width = 400
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 28
        table.intercellSpacing = .zero
        table.delegate = self
        table.dataSource = self
        table.backgroundColor = Ink.paper
        table.selectionHighlightStyle = .none
        table.setAccessibilityLabel("Changed files")
        scroll.documentView = table
        all.frame = NSRect(x: 1, y: height + 53, width: 120, height: 20)
        all.target = self
        all.action = #selector(toggleAll)
        summary.alignment = .right
        summary.frame = NSRect(x: 132, y: height + 54, width: 292, height: 18)
        for control in [message, scroll, all, summary] as [NSView] { view.addSubview(control) }
        alert.accessoryView = view
        alert.addButton(withTitle: "Commit & Push")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        if pending { alert.addButton(withTitle: "Push Only") }
        alert.window.initialFirstResponder = message
        update()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard !selected.isEmpty, !text.isEmpty else { return nil }
            return CommitChoice(files: selected.map { changes[$0] }, message: text)
        case .alertThirdButtonReturn where pending: return .pushOnly
        default: return nil
        }
    }

    private var text: String { message.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func numberOfRows(in tableView: NSTableView) -> Int { changes.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = changes[row]
        let cell = NSView(frame: NSRect(x: 0, y: 0, width: tableColumn?.width ?? 390, height: 28))
        let button = NSButton(checkboxWithTitle: item.path, target: self, action: #selector(toggle(_:)))
        button.tag = row
        button.state = selected.contains(row) ? .on : .off
        button.font = .systemFont(ofSize: 12)
        button.lineBreakMode = .byTruncatingMiddle
        button.toolTip = item.path
        let status = label(item.updatesIgnore ? "Add ignore rules" : item.status, 11, item.generated ? Ink.subtle : Ink.accent)
        if item.updatesIgnore { status.toolTip = "Ignore Finder metadata, LaTeX build files and the output PDF" }
        if item.stopsTracking { status.toolTip = "Remove this file from Git and keep it on this Mac" }
        let width = cell.bounds.width
        let right = min(115, ceil(status.frame.width)) + 6
        button.frame = NSRect(x: 8, y: 3, width: width - right - 20, height: 22)
        button.autoresizingMask = [.width]
        status.frame = NSRect(x: width - right - 9, y: 6, width: right, height: 16)
        status.alignment = .right
        status.autoresizingMask = [.minXMargin]
        cell.addSubview(button)
        cell.addSubview(status)
        return cell
    }

    @objc private func toggle(_ sender: NSButton) {
        if sender.state == .on { selected.insert(sender.tag) } else { selected.remove(sender.tag) }
        update()
    }

    @objc private func toggleAll() {
        selected = selected.count == changes.count ? [] : IndexSet(changes.indices)
        table.reloadData()
        update()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    private func update() {
        all.state = selected.count == changes.count ? .on : .off
        summary.stringValue = "\(selected.count) of \(changes.count) selected"
        alert.buttons.first?.isEnabled = !selected.isEmpty && !text.isEmpty
    }
}

@MainActor
private final class CloneDialog: NSObject {
    private let link = NSTextField()
    private let name = NSTextField()
    private let path = label("", 12)
    private var directory: URL

    init(directory: URL?) {
        self.directory = directory ??
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ??
            FileManager.default.homeDirectoryForCurrentUser
        super.init()
    }

    @objc private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.title = "Choose a parent folder"
        panel.prompt = "Choose"
        panel.directoryURL = directory
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { directory = url.local; displayPath() }
    }

    private func displayPath() {
        path.stringValue = (directory.path as NSString).abbreviatingWithTildeInPath
        path.toolTip = directory.path
    }

    func details(in app: Quire) -> (String, URL)? {
        let alert = NSAlert()
        alert.messageText = "Clone from Git"
        alert.informativeText = "Quire will create and open a folder with your project name. Use a trusted repository and your existing Git credentials."
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 411, height: 114))
        for (caption, y) in [("Clone URL", 81), ("Project name", 45), ("Save in", 9)] {
            let title = NSTextField(labelWithString: caption)
            title.frame = NSRect(x: 0, y: y, width: 94, height: 19)
            view.addSubview(title)
        }
        link.frame = NSRect(x: 95, y: 78, width: 315, height: 25)
        link.placeholderString = "https://git.overleaf.com/…"
        link.setAccessibilityLabel("Clone URL")
        name.frame = NSRect(x: 95, y: 42, width: 315, height: 25)
        name.placeholderString = "My paper"
        name.setAccessibilityLabel("Project name")
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseLocation))
        choose.frame = NSRect(x: 312, y: 3, width: 102, height: 29)
        path.frame = NSRect(x: 97, y: 9, width: 211, height: 19)
        path.lineBreakMode = .byTruncatingMiddle
        displayPath()
        for control in [link, name, path, choose] as [NSView] { view.addSubview(control) }
        alert.accessoryView = view
        alert.addButton(withTitle: "Clone")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = link
        link.nextKeyView = name
        while alert.runModal() == .alertFirstButtonReturn {
            let text = link.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let folder = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                alert.informativeText = "Enter a Git clone URL."
                continue
            }
            guard !folder.isEmpty, !folder.hasPrefix("."), !folder.contains("/"), !folder.contains("\\"),
                  !folder.contains(":"), folder.rangeOfCharacter(from: .controlCharacters) == nil else {
                alert.informativeText = "Enter a project name without folders, such as “Quantum dynamics”."
                alert.window.initialFirstResponder = name
                continue
            }
            let destination = directory.appendingPathComponent(folder, isDirectory: true)
            if destination.exists {
                alert.informativeText = "“\(folder)” already exists. Choose another name or location."
                alert.window.initialFirstResponder = name
                continue
            }
            if app.inTemplates(destination) {
                alert.informativeText = "Choose a location outside the Templates folder."
                continue
            }
            return (text, destination)
        }
        return nil
    }
}
