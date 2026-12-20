import Foundation

/// All test remotes live inside a fresh temporary folder. No network required.
@main
struct GitTests {
    static let fm = FileManager.default
    static let sandbox = fm.temporaryDirectory.appendingPathComponent("Quire Git \(UUID())", isDirectory: true)
    static func check(_ condition: @autoclosure () throws -> Bool, _ reason: String = "", line: UInt = #line) throws {
        if try !condition() { fatalError("GitTests line \(line): \(reason)") }
    }
    static func shouldFail(_ work: () throws -> Void, line: UInt = #line) {
        do { try work(); fatalError("Expected failure at \(line)") }
        catch { precondition(!error.localizedDescription.isEmpty) }
    }
    @discardableResult
    static func git(_ folder: URL, _ args: String...) throws -> String {
        let process = Process()
        process.currentDirectoryURL = folder
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": sandbox.path, "GIT_TERMINAL_PROMPT": "0"]
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardError = output
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        precondition(process.terminationStatus == 0, text)
        return text.trimmingCharacters(in: .newlines)
    }
    static func configure(_ folder: URL) throws {
        try git(folder, "config", "user.email", "quire@example.invalid")
        try git(folder, "config", "user.name", "Quire Tests")
        try git(folder, "config", "commit.gpgsign", "false")
        try git(folder, "config", "core.hooksPath", "/dev/null")
    }

    static func finderMetadata() throws {
        let repoDir = sandbox.appendingPathComponent("Finder test")
        let remote = sandbox.appendingPathComponent("Finder remote.git")
        try git(sandbox, "init", "-b", "main", repoDir.path)
        try git(sandbox, "init", "--bare", "-b", "main", remote.path)
        try configure(repoDir)
        try git(repoDir, "remote", "add", "origin", remote.path)
        let folder = repoDir.appendingPathComponent("figures")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let metadata = repoDir.appendingPathComponent(".DS_Store")
        let nested = folder.appendingPathComponent(".DS_Store")
        let paper = repoDir.appendingPathComponent("main.tex")
        let staged = repoDir.appendingPathComponent("other.tex")
        let rules = repoDir.appendingPathComponent(".gitignore")
        for url in [metadata, nested, paper, staged] { try Data("original".utf8).write(to: url) }
        let repo = try GitRepository.detect(in: repoDir)!
        try check(!repo.prepareCommit(main: paper).contains { $0.path.hasSuffix(".DS_Store") })
        try git(repoDir, "add", "-f", ".")
        try git(repoDir, "commit", "-m", "Legacy project with Finder data")
        // Even Push Only must protect against a pending commit made elsewhere.
        shouldFail { try repo.push() }
        try check(git(remote, "branch", "--list").isEmpty)
        try git(repoDir, "push", "-u", "origin", "main")
        try Data("local Finder changes".utf8).write(to: metadata)
        try Data("selected".utf8).write(to: paper)
        try Data("separately staged".utf8).write(to: staged)
        try git(repoDir, "add", "other.tex")
        try Data("unstaged draft".utf8).write(to: staged)
        let changes = try repo.prepareCommit(main: paper)
        try check(Set(changes.filter(\.stopsTracking).map(\.path)) == [".DS_Store", "figures/.DS_Store"])
        try check(!fm.fileExists(atPath: rules.path))
        try check(git(repoDir, "diff", "--cached", "--name-only") == "other.tex")
        try repo.commit(changes.filter { $0.path != "other.tex" }, message: "Keep Finder files local")
        try repo.push()
        try check(git(remote, "ls-tree", "-r", "--name-only", "main") == ".gitignore\nmain.tex\nother.tex")
        try check(git(remote, "show", "main:main.tex") == "selected")
        try check(git(remote, "show", "main:other.tex") == "original")
        try check(git(repoDir, "show", ":other.tex") == "separately staged")
        try check(String(contentsOf: staged, encoding: .utf8) == "unstaged draft")
        try check(String(contentsOf: metadata, encoding: .utf8) == "local Finder changes")
        try check(String(contentsOf: nested, encoding: .utf8) == "original")
        try check(git(repoDir, "check-ignore", "--", ".DS_Store", "figures/.DS_Store") == ".DS_Store\nfigures/.DS_Store")
        try check(repo.prepareCommit(main: paper).map(\.path) == ["other.tex"])
        try git(repoDir, "add", "-f", "figures/.DS_Store")
        try check(repo.prepareCommit(main: paper).map(\.path) == ["other.tex"])
        try git(repoDir, "commit", "--only", "-m", "External metadata", "--", "figures/.DS_Store")
        shouldFail { try repo.push() }
        try check(git(remote, "rev-parse", "main") == git(repoDir, "rev-parse", "HEAD^"))
        print("Finder metadata passed — hidden files, untracking, staging isolation and push protection.")
    }

    static func main() throws {
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sandbox) }
        let initial = sandbox.appendingPathComponent("work", isDirectory: true)
        let remote = sandbox.appendingPathComponent("local remote.git", isDirectory: true)
        try git(sandbox, "init", "-b", "main", initial.path)
        try check(GitRepository.detect(in: initial) == nil)
        try git(sandbox, "init", "--bare", "-b", "main", remote.path)
        try configure(initial)
        try git(initial, "remote", "add", "origin", remote.path)
        let project = initial.appendingPathComponent("My work", isDirectory: true)
        try fm.createDirectory(at: project, withIntermediateDirectories: false)
        let ignore = project.appendingPathComponent(".gitignore")
        let main = project.appendingPathComponent("paper[1].tex")
        let repo = try GitRepository.detect(in: project)!
        try check(repo.root.path == initial.resolvingSymlinksInPath().path && repo.branch == "main" && repo.remote == "origin")
        func write(_ string: String, _ file: URL) throws {
            try Data(string.utf8).write(to: file)
        }
        try check(repo.hasUnpushedCommits() == false)
        try check(repo.prepareCommit(main: nil).map(\.path) == ["My work/.gitignore"])
        try check(!fm.fileExists(atPath: ignore.path))
        try write("keep staged", initial.appendingPathComponent("external.tex"))
        try git(initial, "add", "external.tex")
        try write("Paper", main)
        let previous = "# User comment\r\n*.aux\r\n*.sty"
        try write(previous, ignore)
        for file in ["refs.bib", "figure.pdf", "paper[1].pdf", "paper[1]Notes.bib", "MyNotes.bib", "paper.aux",
                     "paper.log", "paper.synctex.gz", "paper.run.xml", "x*.tex", "x2.tex", "--help", "two\nlines.tex"] {
            try write("v1", project.appendingPathComponent(file))
        }
        let rows = try repo.prepareCommit(main: main)
        try check(rows.filter(\.updatesIgnore).count == 1)
        try check(Set(rows.map(\.path)) == Set([".gitignore","paper[1].tex","refs.bib","MyNotes.bib","figure.pdf","x*.tex","x2.tex","--help","two\nlines.tex"].map { "My work/" + $0 }), "\(rows.map(\.path))")
        try check(String(contentsOf: ignore, encoding: .utf8) == previous)
        try write("intervening edits", ignore)
        shouldFail { try repo.commit(rows, message: "The ignore file changed during review") }
        try check(String(contentsOf: ignore, encoding: .utf8) == "intervening edits")
        try write(previous, ignore)
        let message = "Test 'quoted' message with $(false) and ;"
        let selected = try repo.prepareCommit(main: main).filter { !$0.path.hasSuffix("x2.tex") }
        try repo.commit(selected, message: message)
        try check(git(initial, "log", "-1", "--format=%s") == message)
        try check(git(initial, "diff", "--cached", "--name-only") == "external.tex")
        try check(git(initial, "ls-files", "--", "My work/x2.tex") == "")
        try check(git(initial, "ls-files", "--", "My work/figure.pdf") == "My work/figure.pdf")
        let rules = try String(contentsOf: ignore, encoding: .utf8)
        try check(rules.hasPrefix(previous + "\r\n"), rules)
        try check(rules.components(separatedBy: "*.aux").count == 2 && !rules.contains("*.pdf"))
        try check(repo.prepareCommit(main: main).map(\.path) == ["My work/x2.tex"])
        try check(git(project, "check-ignore", "--", "paper[1].pdf", "paper[1]Notes.bib", "figure.pdf") == "paper[1].pdf\npaper[1]Notes.bib")
        try check(repo.hasUnpushedCommits())
        try repo.push()
        try check(!repo.hasUnpushedCommits())
        try git(initial, "commit", "-m", "Include external file separately")
        try repo.push()
        print("Git preview, ignored files, staged work and selected paths passed.")

        let second = sandbox.appendingPathComponent("Chosen name", isDirectory: true)
        try fm.createDirectory(at: second, withIntermediateDirectories: false)
        shouldFail { try GitRepository.clone(url: remote.path, into: second) }
        try check(fm.contentsOfDirectory(atPath: second.path).isEmpty)
        try fm.removeItem(at: second)
        shouldFail { try GitRepository.clone(url: "ext::unsafe", into: second) }
        shouldFail { try GitRepository.clone(url: "--some-option", into: second) }
        shouldFail { try GitRepository.clone(url: "https://git:token@overleaf.example/abc", into: second) }
        shouldFail { try GitRepository.clone(url: sandbox.appendingPathComponent("missing.git").path, into: second) }
        try check(!fm.fileExists(atPath: second.path))
        try GitRepository.clone(url: remote.path, into: second)
        shouldFail { try GitRepository.clone(url: remote.path, into: second) }
        try configure(second)
        let other = try GitRepository.detect(in: second)!
        try check(other.remote == "origin" && other.branch == "main")
        let otherMain = second.appendingPathComponent("My work/paper[1].tex")
        try write("Collaborator", otherMain)
        try git(second, "commit", "-a", "-m", "Remote change")
        try other.push()
        try write("Local dirty", main)
        shouldFail { try repo.pull() }
        try check(String(contentsOf: main, encoding: .utf8) == "Local dirty")
        try write("Paper", main)
        try repo.pull()
        try check(String(contentsOf: main, encoding: .utf8) == "Collaborator")

        try git(project, "rm", ".gitignore")
        let removal = try repo.prepareCommit(main: main).filter { $0.path.hasSuffix(".gitignore") }
        try check(removal.count == 1 && !removal[0].updatesIgnore && removal[0].status == "Deleted")
        try repo.commit(removal, message: "Deliberately remove build rules")
        try check(!fm.fileExists(atPath: ignore.path))
        try repo.push()
        try other.pull()
        try check(!fm.fileExists(atPath: second.appendingPathComponent("My work/.gitignore").path))
        print("Git clone, collision, local edits and fast-forward pull passed.")

        try write("This draft will change while being reviewed", main)
        let old = try repo.prepareCommit(main: main).filter { $0.path.hasSuffix("paper[1].tex") }
        try write("A different paragraph.", main)
        shouldFail { try repo.commit(old, message: "Stale preview") }
        let select = try repo.prepareCommit(main: main).filter { $0.path.hasSuffix("paper[1].tex") }
        try repo.commit(select, message: "Preserve my local edits")
        try check(!fm.fileExists(atPath: ignore.path))
        try write("Different upstream changes", otherMain)
        try git(second, "commit", "-a", "-m", "Incoming")
        try other.push()
        shouldFail { try repo.push() }
        let saved = try git(initial, "rev-parse", "HEAD")
        try check(repo.hasUnpushedCommits())
        shouldFail { try repo.pull() }
        try check(git(initial, "rev-parse", "HEAD") == saved)
        try check(String(contentsOf: main, encoding: .utf8) == "A different paragraph.")
        try check(String(contentsOf: otherMain, encoding: .utf8) == "Different upstream changes")
        print("Git divergence and stale preview safety passed.")

        let otherProject = second.appendingPathComponent("My work", isDirectory: true)
        let subrepo = try GitRepository.detect(in: otherProject)!
        let absentRoot = otherProject.appendingPathComponent("My.tex")
        try write("Maintained notes", otherProject.appendingPathComponent("MyNotes.bib"))
        let restore = try subrepo.prepareCommit(main: absentRoot)
        try check(restore.contains { $0.path == "My work/MyNotes.bib" })
        try subrepo.commit(restore, message: "Restore build rules")
        let newRules = try String(contentsOf: otherProject.appendingPathComponent(".gitignore"), encoding: .utf8)
        try check(newRules.contains("*.synctex.gz") && !newRules.contains("MyNotes.bib"))
        let offline = sandbox.appendingPathComponent("unavailable.git")
        try fm.moveItem(at: remote, to: offline)
        shouldFail { try subrepo.push() }
        let retryID = try git(second, "rev-parse", "HEAD")
        try fm.moveItem(at: offline, to: remote)
        let reopened = try GitRepository.detect(in: otherProject)!
        try check(reopened.hasUnpushedCommits())
        try reopened.push()
        try check(!reopened.hasUnpushedCommits())
        try check(git(remote, "rev-parse", "HEAD") == retryID)
        print("Git first-time .gitignore and retry push without a second commit passed.")
        try finderMetadata()
    }
}
