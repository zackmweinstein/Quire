import AppKit

extension Quire {
    func render() {
        git.detect()
        let p = active
        mainWindow.title = [current?.url.lastPathComponent,p?.name,"Quire"].compactMap { $0 }.joined(separator:" — ")
        mainWindow.representedURL = current?.url
        updateTabs()
        tree.reload(p)
        tree.focusFile()
        let next: NSView = current?.area ?? empty
        if editors.subviews.first !== next { editors.subviews = [next] }
        updateStatus()
        updateLocation()
        updatePreview()
        stage.needsLayout = true
        stage.layoutSubtreeIfNeeded()
        if let current { mainWindow.makeFirstResponder(current.editor) }
        suggestions.attach(to: self)
        persist()
    }
    func updateTabs() {
        projectTabs.render(projects.map { TabInfo(name:$0.name,path:$0.dir.path,icon:$0.isTemplates ? "doc.on.doc" : "folder",modified:$0.changed) },
                           active:projects.firstIndex { $0 === active } ?? -1)
        let docs = active?.files ?? []
        fileTabs.render(docs.map { TabInfo(name:$0.url.lastPathComponent,path:$0.url.path,icon:$0.url.displayIcon,modified:$0.dirty) },
                        active:docs.firstIndex { $0 === current } ?? -1)
        mainWindow.isDocumentEdited = current?.dirty == true
        stage.needsLayout = true
    }
    func updateLocation() {
        guard let f = current else { cursor.stringValue = ""; syntaxStatus.stringValue = ""; return }
        let e = f.editor
        let pos = e.cursorLocation
        cursor.stringValue = e.selectionCount > 1 ? "\(e.selectionCount) cursors" : "Ln \(pos.line), Col \(pos.column)"
        var mode = f.url.isTex ? "LaTeX" : (f.url.ext == "bib" ? "BibTeX" : "Plain text")
        if f.url == snippetURL { mode = "\(snippets?.count ?? 0) snippets" }
        else if e.selectionCount > 1 || (f.url.isTex && !enabled) { mode = "Snippets off" }
        else if e.hasSnippet { mode = "Tab  →  Next field" }
        else { mode += "     UTF-8" }
        syntaxStatus.stringValue = mode
        syntaxStatus.textColor = e.hasSnippet || e.selectionCount > 1 ? Ink.accent : Ink.subtle
    }
    func updateStatus() {
        git.updateButtons()
        let p = active
        messageID += 1
        let running = p?.task != nil
        let ready = p?.status == "Ready" && p?.pdf?.exists == true
        buildButton.title = running ? "  Stop" : "  Build"
        buildButton.image = symbol(running ? "stop.fill" : "play.fill",11,.semibold)
        buildButton.toolTip = running ? "Stop compilation" : "Save and build  ⌘R"
        buildBG.fill = running ? Ink.rose : Ink.accent
        let templateMode = editingTemplates
        templateMenuItem?.isHidden = templateMode
        buildBG.isHidden = active == nil || templateMode
        modes.isHidden = active == nil || templateMode
        nextPDF.isHidden = templateMode || current?.url.isTex != true
        createTemplateButton.isHidden = !templateMode
        useTemplateButton.isHidden = !templateMode || current?.url.ext != "tex"
        outlineLabel.stringValue = templateMode ? "TEMPLATES" : "FILES"
        editTemplates.normal = templateMode ? Ink.accent : Ink.subtle
        newFile.toolTip = templateMode ? "New template  ⇧⌘N" : "New file in project  ⇧⌘N"
        newFile.setAccessibilityLabel(newFile.toolTip)
        logButton.toolTip = templateMode ? "Show templates in Finder" : "Toggle build log  ⇧⌘L"
        logButton.setAccessibilityLabel(logButton.toolTip)
        rootButton.isHidden = templateMode
        logButton.title = "  " + (ready ? "PDF ready" : (p?.status ?? "Ready")) + (p?.showLog == true ? "  ⌄" : "")
        logButton.normal = running ? Ink.accent : ready ? Ink.sage : p?.success == nil ? Ink.subtle : p?.success == true ? Ink.sage : Ink.rose
        logButton.image = symbol(running ? "arrow.triangle.2.circlepath" : ready ? "checkmark.circle" : p?.success == nil ? "terminal" : p?.success == true ? "checkmark.circle" : "exclamationmark.triangle",12)
        rootButton.title = p?.root.map { "  " + $0.lastPathComponent + "   ⌄" } ?? ""
        rootButton.toolTip = p?.root?.path ?? "No main file selected"
        if templateMode {
            logButton.title = "Templates  ·  Save without building"
            logButton.normal = Ink.subtle
            logButton.image = symbol("doc.on.doc",12)
        }
        if let p, p.showLog {
            logText.string = p.log.isEmpty ? "Save a TeX file or press ⌘R to build." : p.log
            logText.scrollToEndOfDocument(nil)
        }
        stage.needsLayout = true
    }
    func flash(_ message:String,error:Bool = false) {
        messageID += 1
        let id = messageID
        logButton.image = symbol(error ? "exclamationmark.triangle" : "checkmark.circle",12)
        logButton.title = "  " + message
        logButton.normal = error ? Ink.rose : Ink.sage
        stage.needsLayout = true
        DispatchQueue.main.asyncAfter(deadline:.now() + (error ? 7 : 3)) { [weak self] in
            if self?.messageID == id { self?.updateStatus() }
        }
    }
    func build(saveAll:Bool = false, then: (() -> Void)? = nil) {
        guard let p = active, !p.isTemplates else { return }
        if saveAll {
            for file in p.files where file.dirty && file.url != snippetURL && !file.url.buildFile && !inTemplates(file.url) {
                if !write(file) { return }
            }
        }
        p.detectRoot()
        guard let root = p.root else { flash("Open a TeX document to build.",error:true); return }
        p.afterBuild = then
        if p.task != nil {
            p.nextBuild = root
            p.status = "Rebuild queued"
            updateStatus()
            return
        }
        start(p,root)
    }
    func start(_ p:Project,_ root:URL) {
        guard !p.isTemplates, !inTemplates(root) else { return }
        let started = Date()
        p.status = "Building \(root.lastPathComponent)…"
        p.success = nil
        p.log = "Running latexmk on \(root.lastPathComponent)…"
        p.task = TeXTools.compile(root:root) { [weak self,weak p] result in
            guard let self,let p, self.projects.contains(where:{ $0 === p }) else { return }
            p.task = nil
            if let again = p.nextBuild {
                p.nextBuild = nil
                self.start(p,again)
                return
            }
            let done = p.afterBuild
            p.afterBuild = nil
            let stopped = result.log == "Compilation stopped."
            p.success = stopped ? nil : result.success
            p.log = result.log
            p.status = stopped ? "Build stopped" : result.success ? String(format:"Built in %.1f s",Date().timeIntervalSince(started)) : "Build failed"
            if result.success { p.lastBuilt = result.pdf }
            p.finishLog(success: result.success, cancelled: stopped)
            if p === self.active {
                self.tree.reload(p)
                self.updateStatus()
            }
            if result.success {
                if self.preview.pdfURL?.path == result.pdf.path ||
                    (self.pinned == nil && self.active?.pdf?.path == result.pdf.path) {
                    self.updatePreview(reload:true)
                }
                done?()
            }
        }
        if p === active { updateStatus() }
    }
    func stopBuild() {
        guard let p = active else { return }
        p.nextBuild = nil
        p.afterBuild = nil
        p.task?.cancel()
    }

    func display(_ newMode:DisplayMode) {
        mode = newMode
        if mode == .detached {
            if pdfWindow == nil {
                let window = NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:845),styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
                window.center()
                window.minSize = NSSize(width:315,height:340)
                window.setFrameAutosaveName("QuirePDF")
                window.isReleasedWhenClosed = false
                window.isRestorable = false
                window.delegate = self
                pdfWindow = window
            }
            if preview.superview === stage {
                preview.removeFromSuperview()
                preview.autoresizingMask = [.height,.width]
                pdfWindow?.contentView = preview
            }
            preview.isHidden = false
            pdfWindow?.orderFront(nil)
        } else {
            if preview.superview !== stage {
                pdfWindow?.orderOut(nil)
                pdfWindow?.contentView = nil
                preview.autoresizingMask = []
                stage.addSubview(preview,positioned:.below,relativeTo:split)
            }
            mainWindow.makeKeyAndOrderFront(nil)
        }
        updatePreview()
        stage.needsLayout = true
        stage.layoutSubtreeIfNeeded()
        persist()
    }
    func updatePreview(reload:Bool = false) {
        for (i,b) in [only,both,detach].enumerated() {
            b.normal = i == mode.rawValue ? Ink.accent : Ink.subtle
            b.shade = i == mode.rawValue ? Ink.rule : .clear
        }
        preview.detached = mode == .detached
        if editingTemplates { return }
        let url = pinned ?? active?.pdf
        let valid = url?.exists == true ? url : nil
        pdfWindow?.title = [valid?.lastPathComponent,valid.flatMap { owner(of:$0)?.name }].compactMap { $0 }.joined(separator:" — ")
        preview.show(mode == .editor ? nil : valid,forceReload:reload)
    }
    func pin(_ url:URL?) {
        syncID += 1
        pinned = url
        if mode == .editor { display(.split) } else { updatePreview(); persist() }
        if let url { flash("Viewing \(url.lastPathComponent) across projects") }
    }
    func forward() {
        guard !editingTemplates else { return }
        guard let f = current, f.url.isTex, let p = active else { flash("Choose a TeX file to synchronize.",error:true); return }
        p.detectRoot()
        guard let pdf = p.pdf else { flash("Choose a main TeX file first.",error:true); return }
        let pos = f.editor.cursorLocation
        pinned = nil
        syncID += 1
        let id = syncID
        if mode == .editor { display(.split) } else { updatePreview(); persist() }
        if mode == .detached { pdfWindow?.orderFront(nil) }
        let jump = { [weak self,weak p] in
            guard let self,self.syncID == id,p === self.active else { return }
            TeXTools.forward(file:f.url,line:pos.line,column:pos.column,pdf:pdf) { [weak self] result in
                guard let self, self.syncID == id, self.preview.pdfURL?.path == pdf.path else { return }
                switch result {
                case .success(let dest): self.preview.reveal(page:dest.page,x:dest.x,y:dest.y)
                case .failure(let error): self.flash(error.localizedDescription,error:true)
                }
            }
        }
        let base = pdf.deletingPathExtension()
        let map = base.appendingPathExtension("synctex.gz").exists || base.appendingPathExtension("synctex").exists
        let builtAt = (try? pdf.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let changed = p.files.contains { doc in
            guard doc.url.isTex || doc.url.ext == "bib" else { return false }
            let date = (try? doc.url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return doc.dirty || date > builtAt
        }
        if !map || !pdf.exists || changed { build(saveAll:true,then:jump) }
        else if p.task != nil { p.afterBuild = jump }
        else { jump() }
    }
    func back() {
        guard !editingTemplates else { return }
        if mode == .editor { display(.split) }
        guard preview.pdfURL != nil else {
            if active?.root != nil {
                build(saveAll:true) { [weak self] in self?.preview.inverseAtCenter() }
            } else { flash("Choose a PDF to synchronize.",error:true) }
            return
        }
        preview.inverseAtCenter()
    }
    func inverse(_ pdf:URL,_ page:Int,_ x:Double,_ y:Double) {
        syncID += 1
        let id = syncID
        TeXTools.inverse(pdf:pdf,page:page,x:x,y:y) { [weak self] result in
            guard let self,self.syncID == id else { return }
            switch result {
            case .failure(let error):
                self.mainWindow.orderFront(nil)
                self.flash(error.localizedDescription,error:true)
            case .success(let dest):
                let source = dest.file.local
                guard ["ltx","tex","bib","sty","cls"].contains(source.ext) else {
                    self.flash("This location has no editable TeX source.",error:true)
                    return
                }
                self.mainWindow.makeKeyAndOrderFront(nil)
                if let p = self.projects.first(where:{ $0.pdf?.path == pdf.path && source.isInside($0.dir) }) ?? self.owner(of:source) {
                    self.active = p
                    self.openFile(source)
                } else if source.isInside(pdf.deletingLastPathComponent()) {
                    self.openURL(source)
                } else {
                    guard self.ask("Open source outside the project?",source.path,["Open","Cancel"]) == 0 else { return }
                    self.openURL(source)
                }
                guard let doc = self.current,doc.url.path == source.path else { return }
                doc.editor.jumpTo(line:dest.line,column:dest.column)
                self.updateLocation()
            }
        }
    }
}
