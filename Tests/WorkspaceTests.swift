import AppKit
// Unit boundary for a display-less build host. Real latexmk and synctex
// still run. PDFKit drawing and page hit-testing need the WindowServer.
final class PreviewPane: NSView {
    var pdfURL: URL?
    var onPickPDF: ((NSView)->Void)?
    var onDetach: (()->Void)?
    var onInverse: ((URL,Int,Double,Double)->Void)?
    var detached = false
    var revealed = 0
    func show(_ url:URL?, forceReload:Bool = false) { pdfURL = url }
    func reveal(page:Int,x:Double,y:Double) { revealed = page }
    func inverseAtCenter() {
        if let pdfURL { onInverse?(pdfURL,1,322.68,288.07) }
    }
}


@main @MainActor
struct WorkspaceTests {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.appearance = NSAppearance(named:.darkAqua)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("Quire QA \(UUID())",isDirectory:true)
        try fm.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at: temp) }
        let root = URL(fileURLWithPath:fm.currentDirectoryPath)
        let assets = root.appendingPathComponent("outputs/Quire.app/Contents/Resources")
        setenv("QUIRE_TEST_HOME",temp.path,1)
        setenv("QUIRE_RESOURCES",assets.path,1)
        let q = Quire()
        q.spell = false
        q.startup = true
        q.setUpWindow()
        q.menus()
        q.loadSnippets()
        q.mainWindow.setContentSize(NSSize(width:1440,height:900))
        q.example()
        guard let first = q.current, let project = q.active, let pdf = project.pdf else { fatalError("No example") }
        precondition(pdf.exists)
        func settle(_ seconds: Double) {
            let stop = Date(timeIntervalSinceNow:seconds)
            while Date()<stop {
                _ = RunLoop.main.run(mode:.default,before:Date(timeIntervalSinceNow:0.01))
            }
        }
        settle(0.25)
        precondition(NSApp.mainMenu != nil)
        precondition(q.mainWindow.firstResponder === first.editor)
        precondition(first.editor.font?.pointSize == 14)
        precondition(q.snippets?.count == 72)
        try checkTemplates(q, home:temp, assets:assets)
        precondition(q.projects.count == 1 && q.current === first && q.active === project)
        precondition(!q.editingTemplates && !first.dirty)
        let folder = temp.appendingPathComponent("Other project",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let tex = folder.appendingPathComponent("main.tex")
        let original = "\\documentclass{article}\r\n\\begin{document}\r\nTesting.\r\n\\end{document}\r\n"
        let raw = Data([239,187,191]) + Data(original.utf8)
        try raw.write(to:tex)
        q.openURL(folder)
        guard let second = q.current else { fatalError() }
        precondition(q.projects.count == 2 && q.active !== project)
        // Reordering retains the active project, its open editor and undo stack.
        q.projectTabs.move?(1, 0)
        precondition(q.projects.first === q.active && q.projects.last === project && q.current === second)
        q.projectTabs.move?(0, 1)
        precondition(q.projects.first === project && q.current === second)
        let commands = NSApp.mainMenu!.items.compactMap(\.submenu).flatMap(\.items)
        let slash = commands.filter { $0.keyEquivalent == "/" && $0.keyEquivalentModifierMask == .command }
        precondition(slash.count == 1 && slash.first?.identifier?.rawValue == "comments")
        precondition(commands.contains { $0.identifier?.rawValue == "gitClone" })
        precondition(q.gitPullButton.isHidden && q.gitPushButton.isHidden)
        let bib = folder.appendingPathComponent("refs.bib")
        let generated = folder.appendingPathComponent("mainNotes.bib")
        let unrelated = folder.appendingPathComponent("otherNotes.bib")
        let entry = "@article{Smith1990, title={Title}, year={1990}}"
        try entry.write(to: bib, atomically: true, encoding: .utf8)
        try entry.write(to: unrelated, atomically: true, encoding: .utf8)
        try "@CONTROL{REVTEX42Control}".write(to: generated, atomically: true, encoding: .utf8)
        precondition(generated.buildFile && !bib.buildFile && !unrelated.buildFile)
        q.openFile(bib)
        guard let b = q.current, let layout = b.editor.layoutManager else { fatalError() }
        precondition(b.editor.isBib && !b.editor.isTeX)
        let typeColor = layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor
        let titleColor = layout.temporaryAttribute(.foregroundColor, atCharacterIndex: (entry as NSString).range(of: "title").location, effectiveRange: nil) as? NSColor
        precondition(typeColor != nil && titleColor != nil && titleColor != typeColor)
        q.closeFile(1)
        precondition(q.current === second)
        let e = second.editor
        e.setSelectedRange((e.string as NSString).range(of: "Testing"))
        q.perform("comments", sender:nil)
        precondition(e.string.contains("%Testing."))
        q.perform("comments", sender:nil)
        precondition(!second.dirty && e.string.contains("Testing."))
        settle(0.05)
        e.undoManager?.removeAllActions()
        e.jumpTo(line:3,column:9)
        for k in " mk;a" {
            e.insertText(String(k),replacementRange:NSRange(location:NSNotFound,length:0))
            settle(0.005)
        }
        precondition(e.string.contains("Testing. $\\alpha$"),e.string)
        precondition(second.dirty && !first.dirty)
        q.save(compile:false)
        precondition(q.active?.task == nil && !second.dirty && q.active?.pdf?.exists == false)
        while e.undoManager?.canUndo == true { e.undoManager?.undo() }
        q.save(compile:false)
        let roundTrip = try Data(contentsOf:tex)
        precondition(roundTrip == raw)
        q.pin(pdf)
        // Exercise the actual compiler and callback, including a second failed retry.
        guard let other = q.active else { fatalError() }
        func waitForBuild() {
            let deadline = Date(timeIntervalSinceNow: 40)
            while other.task != nil && Date() < deadline { settle(0.02) }
            precondition(other.task == nil)
            q.stage.layoutSubtreeIfNeeded()
        }
        try #"\documentclass{article}\begin{document}\missingQuireCommand\end{document}"#.write(to:tex, atomically:true, encoding:.utf8)
        try second.reload()
        for _ in 0..<2 {
            q.build()
            waitForBuild()
            precondition(other.success == false && other.showLog && !q.logScroll.isHidden)
        }
        try raw.write(to:tex)
        try second.reload()
        q.save(compile:true)
        let limit = Date(timeIntervalSinceNow:40)
        while q.active?.task != nil && Date()<limit { settle(0.02) }
        precondition(q.active?.success == true,q.active?.log ?? "No build")
        q.stage.layoutSubtreeIfNeeded()
        precondition(q.preview.pdfURL == pdf && !other.showLog && q.logScroll.isHidden)
        other.toggleLog()
        other.finishLog(success: true, cancelled: false)
        precondition(other.showLog, "Leave a manually opened log visible.")
        other.toggleLog()
        print("UI checks passed — tab order, comment command, bibliography grouping and colors, automatic log recovery.")
        q.forward()
        settle(0.5)
        precondition(q.preview.revealed == 1 && q.pinned == nil && q.preview.pdfURL == q.active?.pdf)
        q.pin(pdf)
        settle(0.3)
        q.back()
        settle(0.5)
        precondition(q.current === first && q.active === project)
        precondition(first.editor.cursorLocation.line > 8)
        q.perform("snippets",sender:nil)
        guard let snippet = q.current else { fatalError() }
        precondition(snippet.url == q.snippetURL && snippet.editor.library == nil)
        snippet.editor.insertText("\nsnippet zz wA\nTest\nendsnippet\n",replacementRange:NSRange(location:0,length:0))
        q.save(compile:true)
        precondition(q.active?.task == nil && q.snippets?.count == 73)
        q.chooseFile(first)
        q.closeProject(1)
        q.closeFile(1)
        precondition(q.projects.count == 1 && q.current === first)
        q.display(.editor)
        q.render()
        precondition(q.preview.pdfURL == nil)
        q.forward()
        settle(0.25)
        precondition(q.mode == .split && q.preview.pdfURL == pdf)
        print("Workspace passed — save, undo, CRLF/BOM round trip, build, pin, both sync directions across projects, snippet reload, hidden preview.")
    }

    private static func checkTemplates(_ q: Quire, home: URL, assets: URL) throws {
        precondition(q.templatesURL.isInside(home) && !q.editingTemplates)
        let seeded = try q.availableTemplates()
        precondition(Set(seeded.map(\.lastPathComponent)) == ["Note.tex","APS.tex"])
        for file in seeded {
            let original = try Data(contentsOf:assets.appendingPathComponent(file.lastPathComponent))
            let editable = try Data(contentsOf:file)
            precondition(file.isInside(q.templatesURL) && editable == original)
        }
        q.showTemplates()
        guard let templates = q.active, let note = q.current else { fatalError("No template editor") }
        precondition(q.editingTemplates && note.url.lastPathComponent == "Note.tex")
        precondition(q.projects.count == 2 && note.editor.isTeX)
        let original = try q.templateText(note.url)
        let prefix = "% Edited note template\n"
        note.editor.insertText(prefix,replacementRange:NSRange(location:0,length:0))
        precondition(note.dirty)
        q.save(compile:true)
        precondition(!note.dirty && templates.task == nil)
        _ = try q.availableTemplates()
        let edited = try q.templateText(note.url)
        precondition(edited == prefix + original, "Reopening the picker reset the saved template")

        let draft = try q.createTemplate(named:"APS draft",copying:note.url)
        let copied = try q.templateText(draft)
        precondition(copied == edited && draft.lastPathComponent == "APS draft.tex")
        let fresh = try q.createTemplate(named:"Seminar notes")
        let blank = try q.templateText(fresh)
        precondition(blank.isEmpty && fresh.lastPathComponent == "Seminar notes.tex")
        for invalid in ["", "   ", "../escape", "folder/nested", ".hidden", "APS draft"] {
            do {
                try q.createTemplate(named:invalid)
                fatalError("Unexpectedly accepted template name \(invalid.debugDescription)")
            } catch { /* No overwriting existing files or escaping the templates directory. */ }
        }
        let preserved = try q.templateText(draft)
        precondition(preserved == copied)
        precondition(!home.appendingPathComponent("escape.tex").exists)

        q.showTemplates(fresh)
        guard let file = q.current else { fatalError("No new template") }
        precondition(q.active === templates && file.url.local == fresh.local, "Selected \(file.url.local) for \(fresh.local) in \(q.active === templates)")
        let text = "\\documentclass{article}\n\\begin{document}\nSeminar\n\\end{document}\n"
        file.editor.insertText(text,replacementRange:NSRange(location:0,length:0))
        q.perform("save",sender:nil)
        let saved = try q.templateText(fresh)
        precondition(saved == text && !file.dirty && templates.task == nil)
        q.build(saveAll:true)
        q.forward()
        q.back()
        precondition(templates.task == nil && templates.nextBuild == nil && templates.lastBuilt == nil)
        let listed = try q.availableTemplates()
        let files = try FileManager.default.contentsOfDirectory(atPath:q.templatesURL.path)
        let expected: Set<String> = ["Note.tex","APS.tex","APS draft.tex","Seminar notes.tex"]
        precondition(Set(listed.map(\.lastPathComponent)) == expected)
        precondition(Set(files.filter { !$0.hasPrefix(".") }) == expected, "Template editing created build files")
        let picker = q.templatePicker(listed, selected: fresh)
        precondition(picker.numberOfItems == 5 && picker.titleOfSelectedItem == "Seminar notes")
        let chosen = picker.selectedItem?.representedObject as? URL
        precondition(chosen?.path == fresh.path)
        try q.createDocument(at: home.appendingPathComponent("From Template.tex"), template: chosen, inNewFolder: true, local: false)
        guard let paper = q.active, let paperFile = q.current else { fatalError("Missing document") }
        precondition(!q.editingTemplates && paperFile.editor.string == text && paperFile.url != file.url)
        let deadline = Date(timeIntervalSinceNow:40)
        while paper.task != nil && Date()<deadline {
            _ = RunLoop.main.run(mode:.default,before:Date(timeIntervalSinceNow:0.02))
        }
        precondition(paper.success == true && paper.pdf?.exists == true, paper.log)
        let afterBuild = try FileManager.default.contentsOfDirectory(atPath:q.templatesURL.path)
        precondition(Set(afterBuild.filter { !$0.hasPrefix(".") }) == expected)
        q.closeProject(q.projects.firstIndex { $0 === paper }!)
        q.openURL(fresh)
        precondition(q.editingTemplates && q.current === file)
        q.chooseProject(0)
        guard let index = q.projects.firstIndex(where:{ $0 === templates }) else { fatalError() }
        q.closeProject(index)
        print("Templates passed — editable defaults, creation, copying, name validation and no typesetting.")
    }
}
