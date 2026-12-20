import AppKit

/// Exercise the assembled editor, its overlay and the context-sensitive toolbar
/// with an isolated local repository. No user project, network or defaults writes.
@main @MainActor
struct InteractionTests {
    static func runLoop(_ timeout: TimeInterval, until ready: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !ready() && Date() < end {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }
    static func main() throws {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named:.darkAqua)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Quire Interaction \(UUID())", isDirectory:true).local
        try fm.createDirectory(at:dir, withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        let upstream = dir.appendingPathComponent("Origin", isDirectory:true)
        let paper = dir.appendingPathComponent("Spin chains", isDirectory:true)
        try fm.createDirectory(at:upstream, withIntermediateDirectories:true)
        func git(_ args:String...) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath:"/usr/bin/git")
            task.currentDirectoryURL = upstream
            task.environment = ["HOME":dir.path, "PATH":"/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM":"1"]
            task.arguments = ["-c","user.name=Test","-c","user.email=test@example.org","-c","core.hooksPath=/dev/null"] + args
            try task.run()
            task.waitUntilExit()
            precondition(task.terminationStatus == 0)
        }
        try git("init","-q","-b","main")
        let source = #"""
        \documentclass{article}
        \begin{document}
        \section{Spin chains}
        \begin{equation}
            H = - J \sum_i Z_i Z_{i+1} \label{eq:hamiltonian}
        \end{equation}
        \input{appendix}

        See also
        \end{document}
        """#
        try source.write(to:upstream.appendingPathComponent("main.tex"), atomically:true, encoding:.utf8)
        try #"\label{eq:effective_hamiltonian}"#.write(to:upstream.appendingPathComponent("appendix.tex"), atomically:true, encoding:.utf8)
        try "@book{First, title={An example}}".write(to:upstream.appendingPathComponent("refs.bib"), atomically:true, encoding:.utf8)
        try git("add",".")
        try git("commit","-q","-m","First draft")
        try GitRepository.clone(url:upstream.path, into:paper)
        let assets = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("outputs/Quire.app/Contents/Resources")
        setenv("QUIRE_TEST_HOME",dir.path,1)
        setenv("QUIRE_RESOURCES",assets.path,1)
        let q = Quire()
        q.spell = false
        q.startup = true
        q.setUpWindow()
        q.menus()
        q.loadSnippets()
        q.mainWindow.setContentSize(.init(width:1240,height:780))
        q.openURL(paper)
        runLoop(6) { q.git.available }
        q.stage.layoutSubtreeIfNeeded()
        precondition(q.git.available && !q.gitGroup.isHidden && !q.gitPullButton.isHidden && !q.gitPushButton.isHidden)
        precondition(q.gitPullButton.title == "Pull" && q.gitPushButton.title == "Push")
        precondition(q.gitGroup.frame.maxX < q.modes.frame.minX && q.addProject.frame.maxX < q.gitGroup.frame.minX)
        guard let main = q.current, main.url.lastPathComponent == "main.tex" else { fatalError("No main.tex") }
        let incoming = source + "\n% Collaborator's change\n"
        try incoming.write(to:upstream.appendingPathComponent("main.tex"), atomically:true, encoding:.utf8)
        try git("commit","-q","-am","Remote change")
        q.gitPullButton.performClick(nil)
        runLoop(12) { !q.git.busy }
        precondition(main.editor.string == incoming && !main.dirty && q.mainWindow.attachedSheet == nil)
        q.openFile(paper.appendingPathComponent("refs.bib"))
        let bib = q.current!
        bib.editor.insertText("\n@article{Ising25, author={E. Ising}, title={Ferromagnetism}, year={1925}}",
                              replacementRange:NSRange(location:bib.storage.length,length:0))
        precondition(bib.dirty)
        q.chooseFile(main)
        let editor = main.editor
        let after = NSMaxRange((editor.string as NSString).range(of:"See also"))
        editor.setSelectedRange(NSRange(location:after,length:0))
        func type(_ keys: String) {
            for c in keys { editor.insertText(String(c), replacementRange:NSRange(location:NSNotFound,length:0)) }
        }
        func key(_ code:UInt16) -> Bool {
            let press = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                 windowNumber:q.mainWindow.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",
                 isARepeat:false,keyCode:code)!
            return editor.suggestionKey?(press) == true
        }
        func visible(_ name:String) -> Bool {
            q.stage.subviews.contains { overlay in
                overlay.subviews.contains { row in
                    row is ToolButton && !row.isHidden && row.toolTip?.hasPrefix(name + "\n") == true
                }
            }
        }
        func expect(_ name: String) {
            runLoop(4) { visible(name) }
            precondition(visible(name), "Missing \(name) in \(editor.string)")
            precondition(q.mainWindow.firstResponder === editor)
        }
        type(#" \eqref{ham"#)
        expect("eq:hamiltonian")
        expect("eq:effective_hamiltonian")
        precondition(key(125) && key(36))
        type(#"} and \cite{First, ferro"#)
        expect("Ising25")
        precondition(key(36))
        type("}.")
        precondition(editor.string.contains(#"See also \eqref{eq:effective_hamiltonian} and \cite{First, Ising25}."#),editor.string)
        type(#" \ref{"#)
        expect("eq:hamiltonian")
        precondition(key(53) && !visible("eq:hamiltonian"))
        q.mainWindow.setContentSize(.init(width:820,height:500))
        q.stage.layoutSubtreeIfNeeded()
        precondition(q.gitPullButton.title.isEmpty && q.gitPullButton.image != nil)
        precondition(q.gitGroup.frame.maxX < q.modes.frame.minX && q.addProject.frame.maxX < q.gitGroup.frame.minX)
        q.openURL(upstream)
        precondition(q.gitGroup.isHidden && q.gitPullButton.isHidden)
        print("Interaction checks passed — local clone, Git toolbar, window sizes, live references and unsaved bibliography suggestions, navigation, acceptance, dismissal and paired closers.")
    }
}
