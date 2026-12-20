import AppKit

private final class Entry: NSObject {
    let url: URL
    let isGroup: Bool
    let folder: Bool
    var id: String { url.path + (isGroup ? "/.build-files" : "") }
    var title: String { isGroup ? "Build files" : url.lastPathComponent }
    private var cached: [Entry]?
    init(_ url: URL, group: [Entry]? = nil) {
        self.url = url
        self.isGroup = group != nil
        self.folder = group != nil || url.isFolder
        self.cached = group
    }
    var children: [Entry] {
        if let cached { return cached }
        guard folder else { return [] }
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let entries = urls.map { Entry($0) }.sorted { a,b in
            if a.folder != b.folder { return a.folder }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        let build = entries.filter { !$0.folder && $0.url.buildFile }
        var rows = entries.filter { $0.folder || !$0.url.buildFile }
        if !build.isEmpty { rows.append(Entry(url, group: build)) }
        cached = rows
        return rows
    }
}

private final class FileRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor(hex: 0x43372f).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4,dy: 1),xRadius: 5,yRadius: 5).fill()
    }
}

private final class FileTable: NSOutlineView {
    var context: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        context?(row(at: convert(event.locationInWindow, from: nil)))
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 && selectedRow >= 0 {
            if let action { sendAction(action, to: target) }
        } else { super.keyDown(with: event) }
    }
}

final class FileTree: Block, NSOutlineViewDelegate, NSOutlineViewDataSource {
    private let table = FileTable()
    private let scroll = NSScrollView()
    private var root: Entry?
    private weak var project: Project?
    private var restoring = false
    var openFile: ((URL) -> Void)?
    var context: ((URL?) -> NSMenu?)?

    override init(_ fill: NSColor = Ink.side, radius: CGFloat = 0, rule: Bool = false) {
        super.init(fill)
        let column = NSTableColumn(identifier: .init("file"))
        column.minWidth = 40
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.outlineTableColumn = column
        table.autoresizesOutlineColumn = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.focusRingType = .none
        table.allowsEmptySelection = true
        table.indentationPerLevel = 13
        table.style = .plain
        table.rowHeight = 29
        table.intercellSpacing = .init(width: 0,height: 0)
        table.backgroundColor = fill
        table.floatsGroupRows = false
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(chosen)
        table.context = { [weak self] index in
            guard let self else { return nil }
            let entry = self.table.item(atRow: index) as? Entry
            return self.context?(entry?.url)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = table
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        table.tableColumns.first?.width = scroll.contentSize.width
    }
    func reload(_ p: Project?) {
        restoring = true
        project = p
        root = p.map { Entry($0.dir) }
        table.reloadData()
        func restore(_ item: Entry) {
            for child in item.children where child.folder && (p?.expanded.contains(child.id) ?? false) {
                table.expandItem(child)
                restore(child)
            }
        }
        if let root { restore(root) }
        restoring = false
        focusFile(reveal: false)
    }
    func focusFile(reveal: Bool = true) {
        guard let current = project?.current?.url, let root else { table.deselectAll(nil); return }
        if reveal {
            var parent = root
            for _ in 0..<50 {
                guard let next = parent.children.first(where: { $0.folder && !$0.isGroup && current.path.hasPrefix($0.url.path + "/") }) else { break }
                table.expandItem(next)
                parent = next
            }
            if current.buildFile, let build = parent.children.first(where: { $0.isGroup }) { table.expandItem(build) }
        }
        for row in 0..<table.numberOfRows {
            if let v = table.item(atRow: row) as? Entry, !v.isGroup && (v.url.path == current.path || (v.url.lastPathComponent == current.lastPathComponent && v.url.local.path == current.path)) {
                table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
                if reveal { table.scrollRowToVisible(row) }
                return
            }
        }
        table.deselectAll(nil)
    }
    @objc private func chosen() {
        guard let node = table.item(atRow: table.selectedRow) as? Entry else { return }
        if node.folder {
            if table.isItemExpanded(node) { table.collapseItem(node) } else { table.expandItem(node) }
            focusFile(reveal:false)
        } else { openFile?(node.url); focusFile(reveal:false) }
    }
    func outlineViewItemDidExpand(_ notification: Notification) {
        if !restoring, let e = notification.userInfo?["NSObject"] as? Entry { project?.expanded.insert(e.id) }
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        if !restoring, let e = notification.userInfo?["NSObject"] as? Entry { project?.expanded.remove(e.id) }
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? Entry) ?? root)?.children.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? Entry) ?? root)!.children[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Entry)?.folder ?? false
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { FileRow() }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Entry else { return nil }
        let v = NSTableCellView(frame: NSRect(x: 0,y: 0,width: 150,height: 29))
        let muted = node.isGroup || node.url.buildFile
        let iconName = node.isGroup ? "archivebox" : (node.folder ? "folder" : node.url.displayIcon)
        let icon = NSImageView(image: symbol(iconName, 13) ?? NSImage())
        let ext = node.url.ext
        icon.contentTintColor = muted ? Ink.faint : (node.folder ? Ink.subtle : (node.url.isTex ? Ink.accent : (ext == "pdf" ? Ink.rose : ext == "bib" ? Ink.sage : Ink.ocean)))
        icon.frame = .init(x: 0,y: 6,width: 17,height: 17)
        v.addSubview(icon)
        let title = label(node.title, 12.5, muted ? Ink.subtle : Ink.text)
        title.frame = .init(x: 24,y: 6,width: 119,height: 17)
        title.autoresizingMask = .width
        v.addSubview(title)
        v.toolTip = node.url.path
        return v
    }
}
