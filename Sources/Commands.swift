import AppKit

private extension NSMenu {
    func gap() { addItem(.separator()) }
    @discardableResult
    func system(_ title:String,_ name:String,_ key:String = "",_ flags:NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = addItem(withTitle:title,action:NSSelectorFromString(name),keyEquivalent:key)
        item.keyEquivalentModifierMask = flags
        return item
    }
}

extension Quire: NSMenuItemValidation {
    @discardableResult
    func add(_ menu:NSMenu,_ title:String,_ id:String,_ key:String = "",_ flags:NSEvent.ModifierFlags = [.command],url:URL? = nil) -> NSMenuItem {
        let item = menu.addItem(withTitle:title,action:#selector(menuCommand(_:)),keyEquivalent:key)
        item.target = self
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.representedObject = url
        item.keyEquivalentModifierMask = flags
        return item
    }
    func submenu(_ title:String,_ parent:NSMenu) -> NSMenu {
        let menu = NSMenu(title:title)
        let item = NSMenuItem(title:title,action:nil,keyEquivalent:"")
        parent.addItem(item)
        parent.setSubmenu(menu,for:item)
        return menu
    }
    func menus() {
        let menu = NSMenu()
        let shift:NSEvent.ModifierFlags = [.command,.shift], option:NSEvent.ModifierFlags = [.command,.option]
        let app = submenu("Quire",menu)
        app.system("About Quire","orderFrontStandardAboutPanel:")
        app.gap()
        add(app,"Edit Templates…","templates")
        add(app,"Edit Snippets…","snippets",",")
        add(app,"Keyboard Shortcuts","help","/",option)
        app.gap()
        NSApp.servicesMenu = submenu("Services",app)
        app.gap()
        app.system("Hide Quire","hide:","h")
        app.system("Hide Others","hideOtherApplications:","h",option)
        app.system("Show All","unhideAllApplications:")
        app.gap()
        app.system("Quit Quire","terminate:","q")
        let file = submenu("File",menu)
        add(file,"New Document…","new","n")
        add(file,"Clone from Git…","gitClone")
        add(file,"New File in Project…","newFile","n",shift)
        templateMenuItem = add(file,"New Template…","newTemplate")
        add(file,"Open Project or File…","open","o")
        recents = submenu("Open Recent Project",file)
        updateRecents()
        add(file,"Open Example","example")
        file.gap()
        add(file,"Close File","close","w")
        add(file,"Close Project","closeProject","w",shift)
        file.gap()
        add(file,"Save","save","s")
        add(file,"Save Without Building","saveOnly","s",shift)
        add(file,"Revert to Saved…","revert")
        file.gap()
        add(file,"Reveal in Finder","reveal")
        add(file,"Refresh Files","refresh")
        let edit = submenu("Edit",menu)
        edit.system("Undo","undo:","z")
        edit.system("Redo","redo:","z",shift)
        edit.gap()
        for (action,key) in [("Cut","x"),("Copy","c"),("Paste","v"),("Select All","a")] {
            edit.system(action,action == "Select All" ? "selectAll:" : action.lowercased()+":",key)
        }
        edit.gap()
        add(edit,"Select Next Occurrence","selectMatch","d")
        add(edit,"Toggle Line Comments","comments","/")
        add(edit,"Wrap in Split","wrap","e",shift)
        add(edit,"Wrap in Environment…","env","e",option)
        edit.gap()
        for (name,key,flags,how) in [("Find…","f",NSEvent.ModifierFlags.command,NSTextFinder.Action.showFindInterface),
            ("Find and Replace…","f",option,.showReplaceInterface),("Find Next","g",.command,.nextMatch),("Find Previous","g",shift,.previousMatch)] {
            edit.system(name,"performTextFinderAction:",key,flags).tag = how.rawValue
        }
        add(edit,"Go to Line…","line","l")
        edit.gap()
        add(edit,"Expand Snippets","enable")
        add(edit,"Check Spelling in Prose","spell")
        let view = submenu("View",menu)
        add(view,"Show Sidebar","sidebar","b")
        add(view,"Show Line Numbers","numbers")
        add(view,"Show Build Log","logs","l",shift)
        view.gap()
        add(view,"Editor Only","only","1")
        add(view,"Side by Side","both","2")
        add(view,"Detach PDF","detach","3")
        add(view,"Choose PDF…","choosePDF","o",shift)
        add(view,"Follow Active Project","follow")
        view.gap()
        add(view,"Larger Text","larger","=")
        add(view,"Smaller Text","smaller","-")
        add(view,"Actual Text Size","actual","0")
        let tex = submenu("Typeset",menu)
        add(tex,"Save All and Build","build","r")
        add(tex,"Stop Build","stop",".")
        add(tex,"Build on Save","auto")
        add(tex,"Use Current File as Main","main")
        add(tex,"Detect Main File Automatically","detect")
        tex.gap()
        add(tex,"Show Cursor in PDF","forward","j",shift)
        add(tex,"Show PDF Location in Source","back","j",option)
        let window = submenu("Window",menu)
        window.system("Minimize","performMiniaturize:","m")
        window.system("Zoom","performZoom:")
        window.gap()
        add(window,"Next Project","nextProject","]",shift)
        add(window,"Previous Project","prevProject","[",shift)
        add(window,"Next File","nextFile","\t",[.control])
        add(window,"Previous File","prevFile","\t",[.control,.shift])
        window.gap()
        window.system("Bring All to Front","arrangeInFront:")
        NSApp.windowsMenu = window
        let help = submenu("Help",menu)
        add(help,"Quire Shortcuts and Snippets","help")
        add(help,"Open Example","example")
        NSApp.helpMenu = help
        NSApp.mainMenu = menu
    }
    func updateRecents() {
        guard let m = recents else { return }
        m.removeAllItems()
        if lastDirectories.isEmpty {
            m.addItem(withTitle:"No Recent Projects",action:nil,keyEquivalent:"")
            return
        }
        for dir in lastDirectories {
            let duplicated = lastDirectories.filter { $0.lastPathComponent == dir.lastPathComponent }.count > 1
            let name = duplicated ? dir.deletingLastPathComponent().lastPathComponent + " / " + dir.lastPathComponent : dir.lastPathComponent
            add(m,name,"openRecent",url:dir).toolTip = dir.path
        }
        m.gap()
        add(m,"Clear Menu","clearRecents")
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let id = menuItem.identifier?.rawValue ?? ""
        // The underlying editor must stay stable while Git updates the worktree.
        if git.busy { return false }
        let marks:[String:Bool] = ["spell":spell,"numbers":numbers,"enable":enabled,"sidebar":sidebar,"auto":autos,
             "only":mode == .editor,"both":mode == .split,"detach":mode == .detached,"follow":pinned == nil,
             "detect":active?.namedRoot == nil,"logs":active?.showLog == true]
        if let state = marks[id] { menuItem.state = state ? .on : .off }
        if id == "newFile" { menuItem.title = editingTemplates ? "New Template…" : "New File in Project…" }
        if editingTemplates && ["build","forward","main","detect","logs","back","only","both","detach","follow","choosePDF","stop"].contains(id) { return false }
        switch id {
        case "selectMatch","wrap","env","line","save","saveOnly","revert": return current != nil
        case "comments": return current != nil && current?.editor.isEditable == true && NSApp.keyWindow == mainWindow && mainWindow.firstResponder === current?.editor
        case "gitClone": return !git.busy
        case "gitPull","gitPush": return git.available && !git.busy && active?.task == nil
        case "stop": return active?.task != nil
        case "forward","main": return current?.url.isTex == true
        case "prevProject","nextProject": return projects.count > 1
        case "prevFile","nextFile": return (active?.files.count ?? 0) > 1
        case "newFile","refresh","detect","build","logs","back","only","both","detach","closeProject","follow","reveal": return active != nil
        default: return true
        }
    }
    @objc private func menuCommand(_ item:NSMenuItem) {
        perform(item.identifier?.rawValue ?? "",sender:nil,url:item.representedObject as? URL)
    }
    func popup(_ menu:NSMenu,_ anchor:NSView?) {
        guard let anchor else { return }
        menu.popUp(positioning:nil,at:.init(x:0,y:anchor.isFlipped ? anchor.bounds.height+4 : -4),in:anchor)
    }
    func projectMenu(_ url:URL?) -> NSMenu {
        let m = NSMenu()
        if editingTemplates {
            add(m,"New Template…","newTemplate")
            if let url, url.ext == "tex" { add(m,"Duplicate Template…","duplicateTemplate",url:url) }
            add(m,"Refresh Templates","refresh")
            add(m,"Reveal in Finder","reveal",url:url ?? templatesURL)
            m.gap()
            add(m,"Close Templates","closeProject")
            return m
        }
        if let url, url.isTex { add(m,"Use \(url.lastPathComponent) as Main","setRoot",url:url); m.gap() }
        if let url, url.ext == "pdf" { add(m,"View Across Projects","pin",url:url); m.gap() }
        if git.available {
            add(m,"Pull","gitPull")
            add(m,"Commit & Push…","gitPush")
            m.gap()
        }
        add(m,"New File…","newFile")
        add(m,"Refresh Files","refresh")
        add(m,"Reveal in Finder","reveal",url:url ?? active?.dir)
        m.gap()
        add(m,"Close Project","closeProject")
        return m
    }
    func rootMenu(build:Bool) -> NSMenu {
        let m = NSMenu()
        if build {
            add(m,"Save All and Build","build","r")
            add(m,"Stop Build","stop",".")
            add(m,"Build on Save","auto")
            add(m,"Save Without Building","saveOnly","s",[.command,.shift])
            add(m,"Show Build Log","logs")
            m.gap()
        }
        add(m,"Detect Main File Automatically","detect")
        if let p = active {
            var urls = p.files.map(\.url).filter(\.isTex)
            if let root = p.root,!urls.contains(root) { urls.append(root) }
            for u in urls { add(m,u.lastPathComponent,"setRoot",url:u).state = u == p.namedRoot ? .on : .off }
        }
        return m
    }
    func pdfMenu(_ sender:NSView) {
        let m = NSMenu()
        add(m,"Follow Active Project","follow")
        m.gap()
        var entries = Set<String>()
        for p in projects where !p.isTemplates {
            let choices = [p.pdf,p.lastBuilt] + p.files.map { f in f.url.isTex ? TeXTools.pdf(for:f.url) : nil }
            for pdf in choices.compactMap({$0}) where pdf.exists && entries.insert(pdf.path).inserted {
                let item = add(m,p.name + "  /  " + pdf.lastPathComponent,"pin",url:pdf)
                item.state = pdf == pinned ? .on : .off
            }
        }
        if !entries.isEmpty { m.gap() }
        add(m,"Choose PDF…","choosePDF")
        add(m,"Show Location in Source","back","j",[.command,.option])
        popup(m,sender)
    }
    func perform(_ id:String,sender:NSView?,url:URL? = nil) {
        let p = active
        let editor = current?.editor
        let index = projects.firstIndex { $0 === p }
        let fileIndex = p?.files.firstIndex { $0 === current }
        switch id {
        case "templates": showTemplates()
        case "newTemplate": newTemplate()
        case "duplicateTemplate": newTemplate(basedOn:url)
        case "new": newDocument(inside:false)
        case "newFile": newDocument(inside:true)
        case "gitClone": git.clone()
        case "gitPull": git.pull()
        case "gitPush": git.commitAndPush()
        case "comments": editor?.toggleLineComments()
        case "open": openPanel()
        case "openRecent": if let url { openURL(url) }
        case "clearRecents": lastDirectories = []; updateRecents(); persist()
        case "example": example()
        case "reveal": if let target = url ?? current?.url ?? p?.dir { NSWorkspace.shared.activateFileViewerSelecting([target]) }
        case "close":
            if NSApp.keyWindow === handbook { handbook?.close() }
            else if NSApp.keyWindow === pdfWindow, pdfWindow != nil { display(.editor) }
            else if let fileIndex { closeFile(fileIndex) }
            else if let index { closeProject(index) }
            else { mainWindow.performClose(nil) }
        case "closeProject": if let index { closeProject(index) }
        case "refresh": if let p { refreshDisk(p); updatePreview(reload:true) }
        case "save","saveOnly": save(compile:id == "save" && autos)
        case "revert":
            if let f = current, ask("Revert \(f.url.lastPathComponent)?","Your unsaved edits and this file’s undo history will be discarded.",["Cancel","Revert"]) == 1 {
                do { try f.reload() } catch { alert("Couldn’t revert",error.localizedDescription) }
            }
        case "selectMatch": editor?.selectNextOccurrence(); updateLocation()
        case "wrap": editor?.wrapInSplit()
        case "env":
            if let name = input("Wrap in Environment","Environment name","split"), name.range(of:#"^[a-zA-Z][a-zA-Z0-9@-]*\*?$"#,options:.regularExpression) != nil {
                editor?.wrapInEnvironment(name)
            }
        case "line":
            if let line = input("Go to Line","Line number","\(editor?.cursorLocation.line ?? 1)").flatMap(Int.init) {
                editor?.jumpTo(line:line,column:1)
            }
        case "snippets":
            if active == nil { example() }
            if !snippetURL.exists { loadSnippets() }
            openFile(snippetURL)
            flash("Edit definitions, then press ⌘S to reload")
        case "enable": enabled.toggle(); applySettings()
        case "spell": spell.toggle(); applySettings()
        case "numbers": numbers.toggle(); applySettings()
        case "larger","smaller","actual":
            textSize = id == "actual" ? 14 : min(34,max(10,textSize + (id == "larger" ? 1 : -1)))
            applySettings()
        case "sidebar": sidebar.toggle(); stage.needsLayout = true; persist()
        case "only": display(.editor)
        case "both": display(.split)
        case "detach": display(.detached)
        case "logs":
            if editingTemplates { NSWorkspace.shared.activateFileViewerSelecting([current?.url ?? templatesURL]) }
            else { p?.toggleLog(); updateStatus() }
        case "main","setRoot","detect":
            guard !editingTemplates else { return }
            p?.namedRoot = id == "detect" ? nil : (url ?? current?.url)
            p?.detectRoot()
            render()
        case "auto": autos.toggle(); persist()
        case "build": build(saveAll:true)
        case "buildToggle": if p?.task == nil { build(saveAll:true) } else { stopBuild() }
        case "stop": stopBuild()
        case "forward": forward()
        case "back": back()
        case "pin": pin(url)
        case "follow": pin(nil)
        case "choosePDF": if p == nil { openPanel() } else { openPanel(pdf:true) }
        case "nextProject","prevProject":
            if let index { chooseProject((index+projects.count+(id == "nextProject" ? 1 : -1))%projects.count) }
        case "nextFile","prevFile":
            if let p,let fileIndex { chooseFile(p.files[(fileIndex+p.files.count+(id == "nextFile" ? 1 : -1))%p.files.count]) }
        case "projectOptions": popup(projectMenu(nil),sender)
        case "root","buildOptions": popup(rootMenu(build:id == "buildOptions"),sender)
        case "editOptions":
            let m = NSMenu()
            add(m,"Toggle Line Comments","comments","/")
            add(m,"Wrap in Split","wrap","e",[.command,.shift])
            add(m,"Wrap in Environment…","env","e",[.command,.option])
            m.gap()
            add(m,"Check Spelling in Prose","spell")
            add(m,"Show Line Numbers","numbers")
            add(m,"Expand Snippets","enable")
            add(m,"Edit Snippets…","snippets")
            popup(m,sender)
        case "help": showHelp()
        default: break
        }
    }
    func input(_ title:String,_ question:String,_ value:String) -> String? {
        let prompt = NSAlert()
        prompt.messageText = title
        prompt.informativeText = question
        let box = NSTextField(string:value)
        box.frame = .init(x:0,y:0,width:275,height:24)
        prompt.accessoryView = box
        prompt.addButton(withTitle:"OK")
        prompt.addButton(withTitle:"Cancel")
        prompt.window.initialFirstResponder = box
        return prompt.runModal() == .alertFirstButtonReturn ? box.stringValue : nil
    }
    func showHelp() {
        if let handbook { handbook.makeKeyAndOrderFront(nil); return }
        let panel = NSWindow(contentRect:.init(x:0,y:0,width:540,height:650),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        panel.title = "Quire Shortcuts"
        panel.isReleasedWhenClosed = false
        panel.center()
        let body = Block(Ink.chrome)
        panel.contentView = body
        var y: CGFloat = 16
        for group in [
            ["Projects","⌘N|Create a document from a template or blank file","⌘O|Open files or project folders","⇧⌘N|Add a project file or create a template in Templates","⇧⌘[   ⇧⌘]|Switch projects","⌃Tab|Switch files","⌘B|Toggle the sidebar"],
            ["Writing","⌘/|Comment or uncomment the current or selected lines","↑ ↓   Return|Choose and insert a reference. Esc hides suggestions.","⌘D|Select the next match. Esc returns to one cursor.","⇧⌘E|Wrap the line or selection in split","⌥⌘E|Wrap in another environment","⌘,|Edit snippets. Save to apply changes.","Tab   ⇧Tab|Move between fields. Esc exits the snippet."],
            ["Typesetting","⌘S|Save and build by default","⇧⌘S|Save without building","⌘R|Save project sources and build","⇧⌘L|Show the build log","⌘1   ⌘2   ⌘3|Editor only, split view, detached PDF","⇧⌘J|Show the cursor in the PDF","⌥⌘J|Show the middle of the PDF view in source","⌘-click|Jump from a point in the PDF to source"]
        ] {
            let section = label(group[0],14,Ink.accent,.semibold)
            section.frame.origin = .init(x:24,y:y)
            body.addSubview(section)
            y += 26
            for item in group.dropFirst() {
                let pieces = item.components(separatedBy:"|")
                let key = label(pieces[0],13,Ink.text,.medium)
                let desc = label(pieces[1],13,Ink.text)
                key.frame.origin = .init(x:26,y:y)
                desc.frame.origin = .init(x:134,y:y)
                body.addSubview(key); body.addSubview(desc)
                y += 23
            }
            y += 8
        }
        let tip = label("Choose a PDF by name to keep it visible as you switch projects.",12,Ink.subtle)
        tip.frame.origin = .init(x:24,y:y+5)
        body.addSubview(tip)
        handbook = panel
        panel.makeKeyAndOrderFront(nil)
    }
}
