import AppKit
import UniformTypeIdentifiers

// Switch from the ordinary save panel to the clone workflow without
// making a temporary document or nesting modal panels.
@MainActor
private final class CloneRequest: NSObject {
    weak var panel: NSSavePanel?
    var requested = false
    @objc func chooseClone(_ sender: NSButton) {
        requested = true
        panel?.cancel(sender)
    }
}

extension Quire {
    func configure() {
        defaults.register(defaults: ["spell":true,"autos":true,"enabled":true,"numbers":true,
            "sidebar":true,"mode":1,"sideWidth":198.0,"ratio":0.535,"size":14.0])
        spell = defaults.bool(forKey:"spell")
        autos = defaults.bool(forKey:"autos")
        enabled = defaults.bool(forKey:"enabled")
        numbers = defaults.bool(forKey:"numbers")
        sidebar = defaults.bool(forKey:"sidebar")
        mode = DisplayMode(rawValue:defaults.integer(forKey:"mode")) ?? .split
        sideWidth = CGFloat(defaults.double(forKey:"sideWidth"))
        ratio = CGFloat(defaults.double(forKey:"ratio"))
        textSize = CGFloat(defaults.double(forKey:"size"))
        lastDirectories = (defaults.stringArray(forKey:"recent") ?? []).map { URL(fileURLWithPath:$0,isDirectory:true) }
    }
    func persist() {
        guard !startup else { return }
        let prefs: [String:Any] = ["spell":spell,"autos":autos,"enabled":enabled,"numbers":numbers,
                "sidebar":sidebar,"mode":mode.rawValue,"sideWidth":sideWidth,"ratio":ratio,"size":textSize]
        for (key,value) in prefs { defaults.set(value,forKey:key) }
        let paths: [[String:Any]] = projects.map { p in
            ["dir":p.dir.path,"files":p.files.map { $0.url.path },"file":p.current?.url.path ?? "",
             "root":p.namedRoot?.path ?? "","expanded":Array(p.expanded)]
        }
        defaults.set(paths,forKey:"workspace")
        defaults.set(active?.dir.path,forKey:"selected")
        defaults.set(pinned?.path,forKey:"pinned")
        defaults.set(lastDirectories.map(\.path),forKey:"recent")
    }
    func restore() {
        let saved = defaults.array(forKey:"workspace") as? [[String:Any]] ?? []
        for entry in saved {
            guard let path = entry["dir"] as? String else { continue }
            let dir = URL(fileURLWithPath:path,isDirectory:true)
            guard dir.isFolder else { continue }
            let p = Project(dir, isTemplates: inTemplates(dir))
            projects.append(p)
            if !p.isTemplates, let path = entry["root"] as? String, !path.isEmpty {
                let u = URL(fileURLWithPath:path)
                if u.exists && u.isInside(dir) && !inTemplates(u) { p.namedRoot = u }
            }
            p.expanded = Set(entry["expanded"] as? [String] ?? [])
            for path in entry["files"] as? [String] ?? [] {
                let url = URL(fileURLWithPath:path)
                if url.exists && (url.isInside(dir) || url == snippetURL) { _ = try? buffer(url,in:p) }
            }
            p.current = p.files.first { $0.url.path == entry["file"] as? String } ?? p.files.first
            if p.current == nil, let main = p.main { p.current = try? buffer(main,in:p) }
            p.detectRoot()
        }
        active = projects.first { $0.dir.path == defaults.string(forKey:"selected") } ?? projects.first
        if let path = defaults.string(forKey:"pinned") {
            let url = URL(fileURLWithPath:path)
            if url.exists { pinned = url }
        }
        if active == nil && mode == .detached { mode = .split }
    }

    func loadSnippets() {
        let builtin = resourceDir.appendingPathComponent("latex.hsnips")
        do {
            try fs.createDirectory(at:home,withIntermediateDirectories:true)
            if !snippetURL.exists { try fs.copyItem(at:builtin,to:snippetURL) }
            let source = try String(contentsOf:snippetURL,encoding:.utf8)
            snippets = try SnippetLibrary(source)
        } catch {
            if snippets == nil { snippets = try? SnippetLibrary(String(contentsOf:builtin,encoding:.utf8)) }
            alert("Couldn’t load your snippets", error.localizedDescription + "\nThe previous definitions are still active.")
        }
        applySettings()
    }
    func applySettings() {
        for file in projects.flatMap(\.files) {
            file.area.showNumbers = numbers
            file.spell = spell
            file.editor.library = enabled && file.url.isTex ? snippets : nil
            if file.editor.font?.pointSize != textSize {
                file.editor.font = .monospacedSystemFont(ofSize:textSize,weight:.regular)
                file.area.gutter.needsDisplay = true
            }
        }
        updateLocation()
        persist()
    }
    func example() {
        let dir = home.appendingPathComponent("Wave Packet",isDirectory:true)
        do {
            try fs.createDirectory(at:dir,withIntermediateDirectories:true)
            let source = dir.appendingPathComponent("WavePacket.tex")
            let fresh = !source.exists
            if fresh {
                for ext in ["tex","pdf","synctex.gz"] {
                    let url = resourceDir.appendingPathComponent("Example/WavePacket." + ext)
                    let out = dir.appendingPathComponent(url.lastPathComponent)
                    if url.exists && !out.exists { try fs.copyItem(at:url,to:out) }
                }
            }
            openURL(source)
            if fresh && active?.dir.path == dir.path && active?.pdf?.exists == true {
                active?.success = true
                active?.status = "PDF ready"
                updateStatus()
            }
        } catch { alert("Couldn’t open the example",error.localizedDescription) }
    }
    func openPanel(pdf: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = !pdf
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = !pdf
        panel.title = pdf ? "Choose a PDF" : "Open a project folder or file"
        if pdf { panel.allowedContentTypes = [.pdf]; panel.directoryURL = active?.dir }
        if panel.runModal() == .OK {
            for url in panel.urls {
                if pdf { pin(url.local) } else { openURL(url) }
            }
        }
    }
    func newDocument(inside: Bool) {
        if inside && editingTemplates { newTemplate(); return }
        let panel = NSSavePanel()
        let local = inside && active != nil
        let templates: [URL]
        do { templates = try availableTemplates() }
        catch { alert("Couldn’t load templates", error.localizedDescription); return }
        panel.title = local ? "New file" : "New document"
        panel.prompt = "Create"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = local ? "section.tex" : "Notes.tex"
        panel.isExtensionHidden = false
        panel.canSelectHiddenExtension = false
        let accessory = NSStackView()
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 9
        accessory.edgeInsets = NSEdgeInsets(top:10,left:18,bottom:12,right:18)
        let row = NSStackView()
        row.spacing = 12
        row.addArrangedSubview(NSTextField(labelWithString:"Start with"))
        let selected = editingTemplates && current?.url.ext == "tex" ? current?.url : templates.first
        let formats = templatePicker(templates, selected: local ? nil : selected)
        formats.widthAnchor.constraint(equalToConstant: 220).isActive = true
        row.addArrangedSubview(formats)
        accessory.addArrangedSubview(row)
        let folder = NSButton(checkboxWithTitle:"Create a project folder with the same name",target:nil,action:nil)
        folder.state = local ? .off : .on
        accessory.addArrangedSubview(folder)
        let cloneRequest = CloneRequest()
        if !local {
            cloneRequest.panel = panel
            let clone = NSButton(title:"Clone from Git…", target:cloneRequest, action:#selector(CloneRequest.chooseClone(_:)))
            clone.bezelStyle = .rounded
            clone.isEnabled = !git.busy
            accessory.addArrangedSubview(clone)
        }
        accessory.frame = NSRect(x:0,y:0,width:366,height:local ? 86 : 120)
        panel.accessoryView = accessory
        if local { panel.directoryURL = active?.dir }
        let result = panel.runModal()
        if cloneRequest.requested { git.clone(); return }
        guard result == .OK, var out = panel.url else { return }
        if out.pathExtension.isEmpty { out.appendPathExtension("tex") }
        let choice = formats.selectedItem?.representedObject as? URL
        guard confirmTemplateSource(choice) else { return }
        do {
            try createDocument(at: out, template: choice, inNewFolder: folder.state == .on, local: local)
        } catch { alert("Couldn’t create the file",error.localizedDescription) }
    }

    func createDocument(at destination: URL, template choice: URL?, inNewFolder: Bool, local: Bool) throws {
        var out = destination
        guard !inTemplates(out) else {
            throw QuireError("Choose a project folder outside Templates. To add a template, use New Template.")
        }
        let body = try choice.map { try templateText($0) } ?? ""
        if inNewFolder {
            let dir = out.deletingPathExtension()
            if dir.exists { throw QuireError("A file or folder named “\(dir.lastPathComponent)” already exists. Pick another name.") }
            try fs.createDirectory(at:dir,withIntermediateDirectories:false)
            out = dir.appendingPathComponent(out.lastPathComponent)
        }
        try Data(body.utf8).write(to:out,options:.withoutOverwriting)
        let url = out.local
        if local, !inNewFolder, let active, url.isInside(active.dir) { tree.reload(active); openFile(url) }
        else { openURL(url) }
        if choice != nil, !body.isEmpty, let file = current, file.url.isTex, file.url.path == url.path {
            let source = file.editor.string
            if let title = try? NSRegularExpression(pattern: #"(?m)^\s*\\title\s*\{([^{}\n]*)\}"#)
                .firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) {
                file.editor.setSelectedRange(title.range(at: 1))
                file.editor.scrollRangeToVisible(title.range(at: 1))
            }
            if autos { build() }
        }
    }

    func openURL(_ url: URL) {
        let u = url.local
        guard u.exists else { alert("File not found",u.path); return }
        if inTemplates(u) {
            showTemplates(u.isFolder ? nil : u)
            return
        }
        let dir = u.isFolder ? u : u.deletingLastPathComponent()
        let existing = projects.first { $0.dir.path == dir.path } ?? (u.isFolder ? nil : owner(of:u))
        let p = existing ?? Project(dir)
        if existing == nil {
            projects.append(p)
            if dir.path != home.path {
                lastDirectories.removeAll { $0.path == dir.path }
                lastDirectories.insert(dir,at:0)
                lastDirectories = Array(lastDirectories.prefix(12))
                updateRecents()
            }
        }
        active = p
        if u.isFolder || u.ext == "pdf" {
            if p.current == nil, let main = p.main {
                let root = TeXTools.root(for: main,in:p.dir) ?? main
                do { p.current = try buffer(root,in:p) }
                catch { alert("Couldn’t open \(root.lastPathComponent)",error.localizedDescription) }
            }
            p.detectRoot()
            render()
            if u.ext == "pdf" { pin(u) }
        } else { openFile(u); if p.current == nil || editors.subviews.first !== p.current?.area { render() } }
    }
    func owner(of url: URL) -> Project? {
        projects.filter { url.isInside($0.dir) }.max { a,b in a.dir.path.count < b.dir.path.count }
    }
    func openFile(_ url: URL) {
        guard let p = active else { openURL(url); return }
        let u = url.local
        if inTemplates(u), !p.isTemplates { showTemplates(u); return }
        if u.ext == "pdf" { pin(u); return }
        if ["jpg","jpeg","png","gif","avif","heic","tif","tiff","webp","bmp","eps","svg","dvi","gz","zip","ps"].contains(u.ext) {
            NSWorkspace.shared.open(u)
            return
        }
        guard u.isInside(p.dir) || u == snippetURL else {
            if ask("Open a file outside this project?",u.path,["Open","Cancel"]) == 0 { openURL(u) }
            return
        }
        do { chooseFile(try buffer(u,in:p)) }
        catch { alert("Couldn’t open \(u.lastPathComponent)",error.localizedDescription) }
    }
    func buffer(_ u: URL, in p: Project) throws -> SourceFile {
        if let file = p.files.first(where: { $0.url.path == u.path }) { return file }
        // A shared source file has a single buffer, even across nested projects.
        if let file = projects.flatMap(\.files).first(where: { $0.url.path == u.path }) {
            p.files.append(file)
            return file
        }
        let file = try SourceFile(u,snippets:enabled ? snippets : nil,size:textSize,check:spell)
        file.area.showNumbers = numbers
        file.onEdit = { [weak self] changed in
            if changed { self?.updateTabs() }
            self?.updateLocation()
        }
        file.onMove = { [weak self] in self?.updateLocation() }
        p.files.append(file)
        return file
    }
    func chooseFile(_ file: SourceFile) {
        guard let p = active else { return }
        p.current = file
        if !file.dirty, file.url.exists, file.changedOnDisk {
            try? file.reload()
            if file.url == snippetURL { loadSnippets() }
        }
        p.detectRoot()
        render()
    }
    func chooseProject(_ index: Int) {
        guard projects.indices.contains(index) else { return }
        active = projects[index]
        refreshDisk(projects[index])
        render()
    }
    func refreshDisk(_ p: Project) {
        if p === active { git.detect(force: true) }
        tree.reload(p)
        if let f = p.current, f.url.exists, f.changedOnDisk {
            if !f.dirty {
                try? f.reload()
                if f.url == snippetURL { loadSnippets() }
                p.detectRoot()
                updatePreview()
            } else { flash("Also modified on disk. Review before saving.",error:true) }
        }
    }
    func closeProject(_ index: Int) {
        guard projects.indices.contains(index) else { return }
        let p = projects[index]
        let others = projects.filter { $0 !== p }.flatMap(\.files)
        guard confirm(p.files.filter { !others.contains($0) }) else { return }
        p.task?.cancel()
        projects.remove(at:index)
        if active === p { active = projects.isEmpty ? nil : projects[min(index,projects.count-1)] }
        if active == nil { pinned = nil; display(.split) }
        render()
    }
    func closeFile(_ index: Int) {
        guard let p = active,p.files.indices.contains(index) else { return }
        let f = p.files[index]
        guard projects.contains(where: { $0 !== p && $0.files.contains(f) }) || confirm([f]) else { return }
        if p.isTemplates, p.files.count == 1, let tab = projects.firstIndex(where:{ $0 === p }) {
            p.files.removeAll()
            closeProject(tab)
            return
        }
        p.files.remove(at:index)
        if p.current === f { p.current = p.files.isEmpty ? nil : p.files[min(index,p.files.count-1)] }
        p.detectRoot()
        render()
    }
    func confirm(_ files: [SourceFile]) -> Bool {
        for f in files where f.dirty {
            switch ask("Save changes to “\(f.url.lastPathComponent)”?",f.url.path,["Save","Cancel","Don’t Save"]) {
            case 0: if !write(f) { return false }
            case 2: continue
            default: return false
            }
        }
        return true
    }
    @discardableResult func write(_ f: SourceFile) -> Bool {
        do {
            var lib: SnippetLibrary?
            if f.url == snippetURL { lib = try SnippetLibrary(f.editor.string) }
            if f.changedOnDisk {
                guard ask("The file changed on disk", "Saving will replace the version of “\(f.url.lastPathComponent)” on disk with the text in Quire.",["Cancel","Replace on Disk"]) == 1 else { return false }
            }
            try f.save()
            if let lib { snippets = lib; applySettings(); flash("\(lib.count) snippets loaded") }
            return true
        } catch {
            alert(f.url == snippetURL ? "Snippets weren’t saved" : "Couldn’t save \(f.url.lastPathComponent)",error.localizedDescription)
            return false
        }
    }
    func save(compile: Bool) {
        guard let f = current, let p = active, write(f) else { return }
        if f.url == snippetURL { return }
        if p.isTemplates || inTemplates(f.url) {
            flash("Template saved · Available in New Document")
            return
        }
        p.detectRoot()
        if compile && p.root != nil && !f.url.buildFile { build() }
        else { flash("Saved \(f.url.lastPathComponent)"); updatePreview() }
    }
    func alert(_ title:String,_ detail:String) { _ = ask(title,detail,["OK"]) }
    func ask(_ title:String,_ detail:String,_ buttons:[String]) -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        for name in buttons { alert.addButton(withTitle:name) }
        if let cancel = buttons.firstIndex(of:"Cancel") { alert.buttons[cancel].keyEquivalent = "\u{1b}" }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}
