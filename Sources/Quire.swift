import AppKit

enum DisplayMode: Int { case editor, split, detached }

@MainActor
final class Quire: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let fs = FileManager.default
    let defaults = UserDefaults.standard
    let suggestions = SuggestionController()
    lazy var git = GitUI(self)
    var mainWindow: NSWindow!
    var pdfWindow: NSWindow?
    var handbook: NSWindow?
    var projects: [Project] = []
    var active: Project?
    var current: SourceFile? { active?.current }
    var snippets: SnippetLibrary?
    var enabled = true
    var spell = true
    var numbers = true
    var autos = true
    var textSize: CGFloat = 14
    var sidebar = true
    var sideWidth: CGFloat = 198
    var ratio: CGFloat = 0.535
    var mode = DisplayMode.split
    var pinned: URL?
    var syncID = 0
    var messageID = 0
    var startup = true
    var opening: [URL] = []
    var lastDirectories: [URL] = []
    var recents: NSMenu?
    var templateMenuItem: NSMenuItem?
    var snippetURL: URL { home.appendingPathComponent("latex.hsnips") }
    var home: URL {
        if let path = ProcessInfo.processInfo.environment["QUIRE_TEST_HOME"] {
            return URL(fileURLWithPath:path,isDirectory:true)
        }
        return fs.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Quire",isDirectory:true)
    }
    var resourceDir: URL {
        if let path = ProcessInfo.processInfo.environment["QUIRE_RESOURCES"] {
            return URL(fileURLWithPath:path,isDirectory:true)
        }
        return Bundle.main.resourceURL!
    }

    let stage = Stage(Ink.paper)
    let titleRow = TitleBar(Ink.chrome, rule: true)
    let projectTabs = TabStrip(projects: true)
    let fileTabs = TabStrip(projects: false)
    let rail = Block(Ink.side)
    let railHead = Block(Ink.side,rule: true)
    let railFoot = Block(Ink.side)
    let tree = FileTree()
    let divider = DragStrip()
    let split = DragStrip()
    let outlineLabel = label("FILES", 10.5, Ink.subtle, .semibold)
    let editRow = Block(Ink.chrome,rule: true)
    let editors = Block(Ink.paper)
    let preview = PreviewPane(frame:.zero)
    let foot = Block(Ink.chrome)
    let logScroll = NSScrollView()
    let logText = NSTextView()
    let empty = Block(Ink.paper)
    let emptyTitle = label("Quire",36,Ink.text,.semibold)
    let emptyDetail = label("Open a project folder or start a new LaTeX document.",13,Ink.subtle)
    let cursor = label("",11.5,Ink.subtle)
    let syntaxStatus = label("",11.5,Ink.subtle)
    let titleSep = Block(Ink.rule)
    let modes = Block(Ink.paper,radius:7)
    let gitGroup = Block(Ink.paper,radius:7)
    let gitDivider = Block(Ink.rule)
    lazy var gitPullButton = button("arrow.down.to.line","Pull","Pull changes from Git","gitPull",12)
    lazy var gitPushButton = button("arrow.up.to.line","Push","Commit & Push…","gitPush",12)
    let buildBG = Block(Ink.accent,radius: 6)
    let buildSep = Block(Ink.paper.withAlphaComponent(0.22))
    lazy var sideButton = button("sidebar.left", "", "Toggle sidebar  ⌘B", "sidebar", 15)
    lazy var addProject = button("plus", "", "Open project or file  ⌘O", "open",14)
    lazy var newFile = button("doc.badge.plus","","New file in project  ⌘⇧N","newFile",14)
    lazy var moreFiles = button("ellipsis", "", "Project options", "projectOptions",14)
    lazy var editTemplates = button("doc.on.doc", "   Templates", "Edit document templates", "templates", 12.5)
    lazy var createTemplateButton = button("plus", "New Template", "Create a new template  ⇧⌘N", "newTemplate", 12.5)
    lazy var useTemplateButton = button("doc.badge.plus", "Use Template", "New document from this template  ⌘N", "new", 12.5)
    lazy var editSnips = button("chevron.left.forwardslash.chevron.right", "   Snippets", "Edit snippets  ⌘,", "snippets",12.5)
    lazy var shortcuts = button("keyboard", "   Shortcuts", "Keyboard shortcuts  ⌥⌘/", "help",12.5)
    lazy var only = button("rectangle", "", "Editor only  ⌘1", "only",14)
    lazy var both = button("rectangle.split.2x1", "", "Side by side  ⌘2", "both",14)
    lazy var detach = button("macwindow.on.rectangle", "", "Separate PDF window  ⌘3", "detach",14)
    lazy var buildButton = button("play.fill","  Build","Save and build  ⌘R","buildToggle",12.5)
    lazy var buildOptions = button("chevron.down","","Build options","buildOptions",10)
    lazy var logButton = button("checkmark.circle", "  Ready", "Toggle build log  ⌘⇧L", "logs",11.5)
    lazy var rootButton = button(nil,"","Choose main file","root",11.5)
    lazy var nextPDF = button("arrow.right.to.line","","Show cursor in PDF  ⌘⇧J","forward",13)
    lazy var editOptions = button("ellipsis.circle","","Editor options","editOptions",14)
    lazy var introNew = button("plus","  New document","New document  ⌘N","new",13)
    lazy var introOpen = button("folder","  Open project","Open project  ⌘O","open",13)
    lazy var introClone = button("arrow.down.to.line","  Clone from Git…","Clone a Git project","gitClone",13)
    lazy var introExample = button("book","  Open example","Open example","example",13)

    func button(_ icon: String?, _ title: String, _ tip: String, _ command: String, _ size: CGFloat) -> ToolButton {
        ToolButton(icon,text:title,tip:tip,size:size) { [weak self] button in self?.perform(command, sender:button) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named:.darkAqua)
        NSWindow.allowsAutomaticWindowTabbing = false
        configure()
        setUpWindow()
        menus()
        loadSnippets()
        if opening.isEmpty { restore() } else { for url in opening { openURL(url) } }
        startup = false
        if active == nil && !defaults.bool(forKey:"didStart") { example() }
        defaults.set(true, forKey:"didStart")
        render()
        mainWindow.makeKeyAndOrderFront(nil)
        if mode == .detached && active != nil { display(.detached) }
        NSApp.activate(ignoringOtherApps:true)
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if startup { opening += urls; return }
        mainWindow.makeKeyAndOrderFront(nil)
        for url in urls { openURL(url) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.makeKeyAndOrderFront(nil)
        if mode == .detached { pdfWindow?.orderFront(nil) }
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        guard !startup, !git.busy, let p = active else { return }
        refreshDisk(p)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === pdfWindow { display(.editor); return false }
        if sender === mainWindow { NSApp.terminate(nil); return false }
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !git.busy else { return .terminateCancel }
        guard confirm(projects.flatMap(\.files)) else { return .terminateCancel }
        persist()
        projects.forEach { $0.task?.cancel() }
        return .terminateNow
    }

    func setUpWindow() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1480,height:946)
        let w = min(1590,max(880,screen.width-44)), h = min(1040,max(570,screen.height-38))
        mainWindow = NSWindow(contentRect:NSRect(x:0,y:0,width:w,height:h),styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        mainWindow.titleVisibility = .hidden
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.titlebarSeparatorStyle = .none
        mainWindow.isReleasedWhenClosed = false
        mainWindow.minSize = NSSize(width:820,height:485)
        mainWindow.backgroundColor = Ink.paper
        mainWindow.delegate = self
        mainWindow.isRestorable = false
        mainWindow.title = "Quire"
        mainWindow.center()
        mainWindow.setFrameAutosaveName("QuireWorkspace")
        mainWindow.contentView = stage
        stage.onLayout = { [weak self] in self?.layout() }
        [titleRow,rail,editRow,editors,preview,logScroll,foot,divider,split].forEach { stage.addSubview($0) }
        [sideButton,titleSep,projectTabs,addProject,gitGroup,modes,buildBG,createTemplateButton,useTemplateButton].forEach { titleRow.addSubview($0) }
        gitGroup.isHidden = true
        gitPullButton.isHidden = true
        gitPushButton.isHidden = true
        [gitPullButton,gitDivider,gitPushButton].forEach { gitGroup.addSubview($0) }
        [only,both,detach].forEach { modes.addSubview($0) }
        [buildButton,buildSep,buildOptions].forEach { buildBG.addSubview($0) }
        [railHead,tree,railFoot].forEach { rail.addSubview($0) }
        [outlineLabel,moreFiles,newFile].forEach { railHead.addSubview($0) }
        [editTemplates,editSnips,shortcuts].forEach { railFoot.addSubview($0) }
        [fileTabs,nextPDF,editOptions].forEach { editRow.addSubview($0) }
        [logButton,rootButton,cursor,syntaxStatus].forEach { foot.addSubview($0) }
        [emptyTitle,emptyDetail,introNew,introOpen,introClone,introExample].forEach { empty.addSubview($0) }
        introNew.shade = Ink.accent
        introNew.normal = Ink.paper
        introOpen.shade = Ink.tab
        introOpen.normal = Ink.text
        introClone.normal = Ink.accent
        introExample.normal = Ink.subtle
        emptyTitle.font = NSFont(name:"Baskerville-Italic",size:44) ?? .systemFont(ofSize:36)
        emptyTitle.sizeToFit()
        buildButton.normal = Ink.paper
        buildOptions.normal = Ink.paper
        createTemplateButton.normal = Ink.text
        createTemplateButton.shade = Ink.tab
        useTemplateButton.normal = Ink.paper
        useTemplateButton.shade = Ink.accent
        editTemplates.alignment = .left
        editSnips.alignment = .left
        shortcuts.alignment = .left
        logButton.alignment = .left
        rootButton.alignment = .left
        cursor.alignment = .right
        syntaxStatus.alignment = .right
        sideButton.normal = Ink.text
        logText.isEditable = false
        logText.isRichText = false
        logText.isSelectable = true
        logText.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        logText.backgroundColor = NSColor(hex:0x191817)
        logText.textColor = Ink.text
        logText.textContainerInset = NSSize(width:14,height:9)
        logText.autoresizingMask = .width
        logText.isVerticallyResizable = true
        logText.isHorizontallyResizable = false
        logText.textContainer?.widthTracksTextView = true
        logScroll.documentView = logText
        logScroll.hasVerticalScroller = true
        logScroll.automaticallyAdjustsContentInsets = false
        divider.moved = { [weak self] x in
            guard let self else { return }
            self.sideWidth = min(360,max(154,self.sideWidth + x))
            self.stage.needsLayout = true
        }
        split.moved = { [weak self] x in
            guard let self else { return }
            self.ratio = min(0.78,max(0.28,(self.editors.frame.width+x)/(self.editors.frame.width+self.preview.frame.width)))
            self.stage.needsLayout = true
        }
        projectTabs.select = { [weak self] i in self?.chooseProject(i) }
        projectTabs.move = { [weak self] from, to in
            guard let self, from != to, self.projects.indices.contains(from), self.projects.indices.contains(to) else { return }
            let moving = self.projects.remove(at: from)
            self.projects.insert(moving, at: to)
            self.updateTabs()
            self.persist()
        }
        projectTabs.close = { [weak self] i in self?.closeProject(i) }
        fileTabs.select = { [weak self] i in
            guard let self, let p = self.active, p.files.indices.contains(i) else { return }
            self.chooseFile(p.files[i])
        }
        fileTabs.close = { [weak self] i in self?.closeFile(i) }
        tree.openFile = { [weak self] url in self?.openFile(url) }
        tree.context = { [weak self] url in self?.projectMenu(url) }
        preview.onPickPDF = { [weak self] view in self?.pdfMenu(view) }
        preview.onDetach = { [weak self] in self?.display(self?.mode == .detached ? .split : .detached) }
        preview.onInverse = { [weak self] pdf, page, x, y in self?.inverse(pdf,page,x,y) }
        layout()
    }

    func layout() {
        let w = stage.bounds.width, h = stage.bounds.height
        guard w >= 700,h >= 400 else { return }
        let top: CGFloat = 48, bottom: CGFloat = 27, bar: CGFloat = 38
        let logH = active?.showLog == true ? min(207, floor(h*0.30)) : 0
        let mid = h-top-bottom-logH
        let left = sidebar && active != nil ? min(sideWidth,w * 0.23).rounded() : 0
        let available = w-left
        let docked = mode == .split && active != nil && !editingTemplates
        let editorW = docked ? min(available-288,max(310,floor(available*ratio))) : available
        func place(_ view: NSView, _ x: CGFloat,_ y: CGFloat,_ width: CGFloat,_ height: CGFloat) {
            let r = NSRect(x:x,y:y,width:max(0,width),height:max(0,height))
            if view.frame != r { view.frame = r }
        }
        place(titleRow,0,0,w,top)
        let start: CGFloat = mainWindow.styleMask.contains(.fullScreen) ? 12 : 85
        place(sideButton,start,9,31,29)
        place(titleSep,start+41,13,1,21)
        let compactGit = w < 1100
        let half: CGFloat = compactGit ? 32 : 63
        let gitWidth = 2 * half + 7
        gitGroup.isHidden = gitPullButton.isHidden || active == nil || editingTemplates
        let gitSpace: CGFloat = gitGroup.isHidden ? 0 : gitWidth + 12
        let tabsW = max(0,min(projectTabs.tray.frame.width,w-start-(editingTemplates ? 382 : 340)-gitSpace))
        if !gitGroup.isHidden {
            if gitPullButton.title.isEmpty != compactGit {
                gitPullButton.title = compactGit ? "" : "Pull"
                gitPushButton.title = compactGit ? "" : "Push"
            }
            place(gitGroup,w-235-gitSpace,8,gitWidth,31)
            place(gitPullButton,3,3,half,25)
            place(gitDivider,half+3,7,1,17)
            place(gitPushButton,half+4,3,half,25)
        }
        place(projectTabs,start+54,8,tabsW,32)
        place(addProject,start+tabsW+58,10,28,27)
        place(createTemplateButton,w-(useTemplateButton.isHidden ? 141 : 275),8,126,31)
        place(useTemplateButton,w-141,8,126,31)
        place(modes,w-235,8,104,31)
        place(only,3,3,32,25)
        place(both,36,3,32,25)
        place(detach,69,3,32,25)
        place(buildBG,w-117,8,102,31)
        place(buildButton,0,0,76,31)
        place(buildSep,76,7,1,17)
        place(buildOptions,77,0,25,31)
        rail.isHidden = left == 0
        divider.isHidden = rail.isHidden
        if left > 0 {
            place(rail,0,top,left,mid+logH)
            place(railHead,0,0,left,bar)
            place(outlineLabel,17,12,81,16)
            place(newFile,left-66,6,27,25)
            place(moreFiles,left-36,6,27,25)
            place(tree,0,bar+5,left,rail.frame.height-bar-114)
            place(railFoot,0,rail.frame.height-106,left,106)
            place(editTemplates,15,5,left-30,30)
            place(editSnips,15,36,left-30,30)
            place(shortcuts,15,67,left-30,30)
            place(divider,left-3,top,7,mid+logH)
        }
        let row = active != nil ? bar : 0
        editRow.isHidden = row == 0
        place(editRow,left,top,editorW,bar)
        place(fileTabs,0,0,editorW-76,bar-1)
        place(nextPDF,editorW-68,6,28,26)
        place(editOptions,editorW-37,6,28,26)
        place(editors,left,top+row,editorW,mid-row)
        if let area = current?.area { place(area,0,0,editorW,mid-row) }
        else {
            place(empty,0,0,editorW,mid-row)
            let m = floor(empty.bounds.midX), t = floor(empty.bounds.midY)
            place(emptyTitle,m-emptyTitle.frame.width/2,t-111,emptyTitle.frame.width,56)
            place(emptyDetail,max(5,m-224),t-43,min(editorW-10,448),21)
            emptyDetail.alignment = .center
            place(introNew,m-153,t+5,149,36)
            place(introOpen,m+4,t+5,149,36)
            place(introClone,m-153,t+53,149,29)
            place(introExample,m+4,t+53,149,29)
        }
        if preview.superview === stage {
            preview.isHidden = !docked
            if docked { place(preview,left+editorW,top,available-editorW,mid) }
        }
        split.isHidden = !docked
        place(split,left+editorW-3,top,7,mid)
        logScroll.isHidden = logH == 0
        if logH > 0 {
            place(logScroll,left,top+mid,available,logH)
            logText.setFrameSize(.init(width:logScroll.contentSize.width,height:max(logText.frame.height,logH)))
        }
        place(foot,0,h-bottom,w,bottom)
        let logW = min(max(92,ceil(logButton.intrinsicContentSize.width)+14),w-492)
        place(logButton,14,2,logW,23)
        place(rootButton,22+logW,2,w-logW-340,23)
        place(cursor,w-320,6,165,16)
        place(syntaxStatus,w-151,6,135,16)
        positionTrafficLights()
    }

    func positionTrafficLights() {
        guard !mainWindow.styleMask.contains(.fullScreen) else { return }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let b = mainWindow.standardWindowButton(type),let parent = b.superview, parent.bounds.height > 32 {
                b.setFrameOrigin(.init(x:b.frame.minX, y:parent.isFlipped ? 17 : parent.bounds.height-17-b.frame.height))
            }
        }
    }
}
