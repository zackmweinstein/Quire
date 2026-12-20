import AppKit

struct QuireError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension URL {
    var ext: String { pathExtension.lowercased() }
    var isTex: Bool { ["tex","ltx"].contains(ext) }
    var isFolder: Bool { (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    func isInside(_ folder: URL) -> Bool {
        resolvingSymlinksInPath().pathComponents.starts(with: folder.resolvingSymlinksInPath().pathComponents)
    }
    var local: URL { standardizedFileURL.resolvingSymlinksInPath() }
    var displayIcon: String {
        switch ext {
        case "tex", "ltx": return "doc.text"
        case "bib", "bbl", "bst": return "books.vertical"
        case "jpg", "jpeg", "png", "svg", "eps", "gif", "tif", "tiff": return "photo"
        case "pdf": return "doc.richtext"
        case "log", "txt", "md": return "text.alignleft"
        case "sty", "cls", "hsnips", "py", "sh": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
    // REVTeX names its notes database after the TeX job, even when it has
    // no entries. Avoid sweeping unrelated bibliographies into Build files.
    private var isNotesOutput: Bool {
        guard ext == "bib" else { return false }
        let job = deletingPathExtension().lastPathComponent
        guard job.hasSuffix("Notes"), job.count > 5 else { return false }
        let stem = deletingLastPathComponent().appendingPathComponent(String(job.dropLast(5)))
        return stem.appendingPathExtension("tex").exists || stem.appendingPathExtension("ltx").exists
    }
    var buildFile: Bool {
        ["aux","fdb_latexmk","log","blg","bbl","bcf","fls","out","toc","nav","vrb","lof","lot","snm","synctex","dvi","idx","ind","ilg"].contains(ext) ||
        lastPathComponent.hasSuffix(".synctex.gz") || lastPathComponent.hasSuffix(".run.xml") || isNotesOutput
    }
}

@MainActor
final class Project {
    let dir: URL
    let isTemplates: Bool
    var files: [SourceFile] = []
    var current: SourceFile?
    var namedRoot: URL?
    var inferredRoot: URL?
    var root: URL? { isTemplates ? nil : (namedRoot ?? inferredRoot) }
    var pdf: URL? { root.map { TeXTools.pdf(for: $0) } }
    var name: String { dir.lastPathComponent }
    var expanded = Set<String>()
    var task: BuildTask?
    var nextBuild: URL?
    var afterBuild: (() -> Void)?
    var log = ""
    var status = "Ready"
    var success: Bool?
    var changed: Bool { files.contains { $0.dirty } }
    var showLog = false
    private var logOpenedForError = false
    func toggleLog() {
        logOpenedForError = false
        showLog.toggle()
    }
    func finishLog(success: Bool, cancelled: Bool) {
        guard !cancelled else { return }
        if !success {
            logOpenedForError = true
            showLog = true
        } else if logOpenedForError {
            logOpenedForError = false
            showLog = false
        }
    }
    var lastBuilt: URL?
    init(_ dir: URL, isTemplates: Bool = false) {
        self.dir = dir
        self.isTemplates = isTemplates
    }
    var main: URL? {
        let urls = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.isTex }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let main = urls.first { $0.lastPathComponent.lowercased() == "main.tex" }
        return main ?? urls.first { $0.deletingPathExtension().lastPathComponent == name } ?? urls.first
    }

    func detectRoot() {
        guard !isTemplates else { return }
        if let file = current, file.url.isTex || file.url.ext == "bib" {
            inferredRoot = TeXTools.root(for: file.url, in: dir) ?? inferredRoot
        } else if inferredRoot == nil, let main {
            inferredRoot = TeXTools.root(for: main, in: dir)
        }
    }
}

final class Gutter: Block {
    weak var editor: TeXEditor?
    private let lineFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    private var firstOffset = 0
    private var firstLine = 1
    func changed() {
        firstLine = 1
        firstOffset = 0
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let e = editor, let manager = e.layoutManager, let container = e.textContainer else { return }
        let content = e.textStorage?.mutableString ?? (e.string as NSString)
        let origin = e.textContainerOrigin
        let visible = e.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        let selected = e.selectedRange().location
        let current = content.lineRange(for: NSRange(location: min(content.length, selected), length: 0)).location
        var number = firstLine
        var last = firstOffset
        var needFirst = true
        func drawNumber(_ start: Int, _ y: CGFloat, _ height: CGFloat) {
            guard y + height >= -2, y < self.bounds.height + 2 else { return }
            if let row = e.syntax?.lineStart(at:start) {
                number = row.line
                last = start
            } else if last != start {
                let sign = last < start ? 1 : -1
                var p = min(start,last)
                let end = max(start,last)
                while p < end {
                    var q = 0
                    content.getLineStart(nil, end: &q, contentsEnd: nil, for: NSRange(location: p, length: 0))
                    guard q > p else { break }
                    p = q
                    number += sign
                }
                last = start
            }
            if needFirst { firstOffset = start; firstLine = number; needFirst = false }
            let s = "\(number)" as NSString
            let attrs: [NSAttributedString.Key:Any] = [.font: lineFont, .foregroundColor: start == current ? Ink.accent : Ink.faint]
            let size = s.size(withAttributes: attrs)
            s.draw(at: .init(x: bounds.width-size.width-6, y: floor(y+(height-size.height)/2)), withAttributes: attrs)
        }
        manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            let start = manager.characterIndexForGlyph(at: range.location)
            if start == 0 || (start <= content.length && content.character(at: start-1) == 10) {
                drawNumber(start, rect.minY - visible.minY, rect.height)
            }
        }
        if manager.extraLineFragmentTextContainer != nil {
            let r = manager.extraLineFragmentRect
            drawNumber(content.length, r.minY - visible.minY, r.height)
        }
    }
}

final class SourceArea: Block {
    let scroll = NSScrollView()
    let gutter = Gutter(Ink.paper)
    var showNumbers = true { didSet { needsLayout = true } }
    weak var editor: TeXEditor?
    init(_ view: TeXEditor) {
        super.init(Ink.paper)
        frame = .init(x: 0,y: 0,width: 580,height: 700)
        editor = view
        gutter.editor = view
        scroll.drawsBackground = true
        scroll.backgroundColor = Ink.paper
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.documentView = view
        addSubview(scroll)
        addSubview(gutter)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll),
             name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func didScroll() { gutter.needsDisplay = true }
    override func layout() {
        super.layout()
        let w: CGFloat = showNumbers ? 44 : 4
        gutter.isHidden = !showNumbers
        gutter.frame = NSRect(x: 0,y: 0,width: w,height: bounds.height)
        scroll.frame = .init(x: w,y: 0,width: max(0,bounds.width-w),height: bounds.height)
        if let editor {
            editor.minSize = NSSize(width: 0,height: scroll.contentSize.height)
            if editor.frame.width != scroll.contentSize.width {
                editor.setFrameSize(.init(width: scroll.contentSize.width,height: max(scroll.contentSize.height,editor.frame.height)))
            }
        }
        gutter.needsDisplay = true
    }
}

@MainActor
final class SourceFile: NSObject, NSTextViewDelegate {
    let url: URL
    let editor: TeXEditor
    let area: SourceArea
    let storage = NSTextStorage()
    private var baseline: Data
    private var cleanLength = 0
    private var clean: String = "" { didSet { cleanLength = clean.utf16.count } }
    private var bom = false
    private var crlf = false
    private var applying = false
    private var highlighter: TeXHighlighter?
    private var bibHighlighter: BibHighlighter?
    var dirty = false
    var onEdit: ((Bool) -> Void)?
    var onMove: (() -> Void)?
    var spell: Bool = true { didSet { highlighter?.spellChecking = spell } }
    var changedOnDisk: Bool { (try? Data(contentsOf: url)) != baseline }

    init(_ url: URL, snippets: SnippetLibrary?, size: CGFloat, check: Bool) throws {
        self.url = url
        let data = try Data(contentsOf: url)
        baseline = data
        let lm = NSLayoutManager()
        let tc = NSTextContainer(containerSize: NSSize(width: 580, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        editor = TeXEditor(frame: NSRect(x: 0,y: 0,width: 580,height: 700), textContainer: tc)
        area = SourceArea(editor)
        super.init()
        let v = editor
        v.isRichText = false
        v.importsGraphics = false
        v.isEditable = true
        v.isSelectable = true
        v.isTeX = url.isTex
        v.isBib = url.ext == "bib"
        v.library = url.isTex ? snippets : nil
        v.usesFindBar = true
        v.isIncrementalSearchingEnabled = true
        v.allowsUndo = true
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isAutomaticSpellingCorrectionEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.isGrammarCheckingEnabled = false
        v.isAutomaticLinkDetectionEnabled = false
        v.isAutomaticDataDetectionEnabled = false
        v.isAutomaticTextCompletionEnabled = false
        if #available(macOS 15.0, *) { v.writingToolsBehavior = .none }
        v.smartInsertDeleteEnabled = false
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        v.isVerticallyResizable = true
        v.isHorizontallyResizable = false
        v.autoresizingMask = [.width]
        v.textContainerInset = .init(width: 11,height: 15)
        v.backgroundColor = Ink.paper
        v.insertionPointColor = Ink.accent
        v.selectedTextAttributes = [.backgroundColor: NSColor(hex: 0x594336), .foregroundColor: Ink.text]
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.26
        style.tabStops = []
        style.defaultTabInterval = size * 2.4
        style.lineBreakMode = .byCharWrapping
        v.defaultParagraphStyle = style
        v.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        v.textColor = Ink.text
        try load(data)
        v.delegate = self
        if url.isTex {
            highlighter = TeXHighlighter(editor: v)
            editor.syntax = highlighter
            spell = check
            highlighter?.spellChecking = check
            highlighter?.refresh()
        } else if url.ext == "bib" {
            bibHighlighter = BibHighlighter(editor: v)
            bibHighlighter?.refresh()
        }
    }

    private func load(_ data: Data) throws {
        let prefix = data.starts(with: [0xef, 0xbb, 0xbf])
        guard !data.contains(0), let text = String(data: data.dropFirst(prefix ? 3 : 0), encoding: .utf8) else {
            throw QuireError("“\(url.lastPathComponent)” is not a UTF-8 text file. It was left unchanged.")
        }
        applying = true
        defer { applying = false }
        bom = prefix
        crlf = text.contains("\r\n")
        clean = text.replacingOccurrences(of: "\r\n",with: "\n")
        baseline = data
        editor.cancelSnippet()
        editor.string = clean
        editor.setSelectedRange(.init(location:0,length:0))
        editor.textColor = Ink.text
        editor.undoManager?.removeAllActions()
        area.gutter.changed()
        dirty = false
        highlighter?.refresh()
        bibHighlighter?.refresh()
    }

    func reload() throws {
        let pos = editor.selectedRange().location
        try load(Data(contentsOf: url))
        editor.setSelectedRange(NSRange(location: min(pos,storage.length),length: 0))
        onEdit?(true)
    }

    func save() throws {
        let text = editor.string
        let output = crlf ? text.replacingOccurrences(of: "\n",with: "\r\n") : text
        var data = bom ? Data([0xef, 0xbb, 0xbf]) : Data()
        data.append(contentsOf: output.utf8)
        try data.write(to: url, options: .atomic)
        editor.breakUndoCoalescing()
        baseline = data
        clean = text
        dirty = false
        onEdit?(true)
    }

    func textDidChange(_ notification: Notification) {
        guard !applying else { return }
        let old = dirty
        dirty = !(storage.length == cleanLength && editor.string.utf8.elementsEqual(clean.utf8))
        area.gutter.changed()
        highlighter?.didChange()
        bibHighlighter?.didChange()
        onEdit?(old != dirty)
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        area.gutter.needsDisplay = true
        onMove?()
    }
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        highlighter?.spellingMenu(menu, at: charIndex) ?? menu
    }
}
