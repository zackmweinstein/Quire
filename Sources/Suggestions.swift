import AppKit

/// Keep filesystem and parser work isolated from AppKit. Reusing the actor
/// keeps parsed files cached between completion sessions.
private actor SuggestionStore {
    private let index = SuggestionIndex()

    func rows(for snapshot: SuggestionIndex.Snapshot, citations: Bool) -> [Suggestion] {
        guard !Task.isCancelled else { return [] }
        return index.lookup(snapshot, citations: citations)
    }
}

/// A single transient overlay shared by all documents. It never takes keyboard
/// focus from TextKit, so IME, undo and snippet navigation remain with the editor.
@MainActor
final class SuggestionController: NSObject {
    private weak var quire: Quire?
    private weak var editor: TeXEditor?
    private let store = SuggestionStore()
    private var request: Task<Void, Never>?
    private var query: SuggestionQuery?
    private var options = [Suggestion]()
    private var matches = [Suggestion]()
    private var selected = 0
    private var caret = 0
    private var accepting = false
    private var clicks: Any?
    private lazy var panel: SuggestionPanel = {
        let panel = SuggestionPanel(Ink.chrome, radius: 9)
        panel.pick = { [weak self] row in self?.accept(row) }
        panel.step = { [weak self] delta in self?.advance(by: delta) }
        return panel
    }()

    func attach(to app: Quire) {
        dismiss()
        editor?.suggestionKey = nil
        let center = NotificationCenter.default
        center.removeObserver(self)
        quire = app
        editor = nil
        guard let file = app.current, file.url.isTex else { return }
        let view = file.editor
        editor = view
        view.suggestionKey = { [weak self] event in self?.handle(event) == true }
        center.addObserver(self, selector: #selector(changed), name: NSText.didChangeNotification, object: view)
        center.addObserver(self, selector: #selector(moved), name: NSTextView.didChangeSelectionNotification, object: view)
        center.addObserver(self, selector: #selector(dismiss), name: NSText.didEndEditingNotification, object: view)
        center.addObserver(self, selector: #selector(dismiss), name: NSWindow.didResignKeyNotification, object: app.mainWindow)
        center.addObserver(self, selector: #selector(dismiss), name: NSWindow.willStartLiveResizeNotification, object: app.mainWindow)
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: file.area.scroll.contentView)
    }

    @objc private func dismiss() {
        request?.cancel()
        request = nil
        query = nil
        options = []
        matches = []
        hidePanel()
    }

    private func hidePanel() {
        panel.removeFromSuperview()
        if let clicks { NSEvent.removeMonitor(clicks); self.clicks = nil }
    }

    private func currentQuery() -> SuggestionQuery? {
        guard let editor, editor.isEditable, editor.window?.firstResponder === editor,
              editor.selectionCount == 1, editor.selectedRange().length == 0, !editor.hasMarkedText(),
              let text = editor.textStorage?.mutableString else { return nil }
        return SuggestionQuery.at(editor.selectedRange().location, in: text,
                                  lexer: editor.syntax.map { syntax in { syntax.lexer(at: $0) } })
    }

    @objc private func changed() {
        guard !accepting, let app = quire, let project = app.active, let current = app.current,
              current.editor.undoManager?.isUndoing != true, current.editor.undoManager?.isRedoing != true,
              let next = currentQuery() else { if query != nil { dismiss() }; return }
        caret = current.editor.selectedRange().location
        if query?.commandStart == next.commandStart && query?.citations == next.citations {
            query = next
            filter()
            return
        }
        dismiss()
        query = next
        var unsaved = [URL: String]()
        // A nested project may share editors with the outer project.
        for p in app.projects {
            for file in p.files where file.dirty && (next.citations ? file.url.ext == "bib" : file.url.isTex) {
                unsaved[file.url] = file.editor.string
            }
        }
        let snapshot = SuggestionIndex.Snapshot(folder: project.dir, root: project.root ?? current.url,
                                                current: current.url, unsaved: unsaved)
        request = Task { [weak self, store] in
            let rows = await store.rows(for: snapshot, citations: next.citations)
            guard !Task.isCancelled, let self else { return }
            self.request = nil
            guard self.query == self.currentQuery() else { self.dismiss(); return }
            self.options = rows
            self.filter()
        }
    }

    @objc private func moved() {
        guard query != nil else { return }
        // During normal typing TextKit can report a new selection just before
        // didChangeText. Wait for that edit before interpreting caret movement.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.query != nil else { return }
            if self.editor?.selectedRange() != NSRange(location: self.caret, length: 0) { self.dismiss() }
        }
    }

    @objc private func scrolled() {
        guard panel.superview != nil else { return }
        DispatchQueue.main.async { [weak self] in
            if let self, self.panel.superview != nil { self.position() }
        }
    }

    private func filter() {
        guard let query else { return }
        selected = 0
        matches = Suggestion.matching(query.search, in: options)
        guard !matches.isEmpty else { hidePanel(); return }
        position()
    }

    private func position() {
        guard let editor, let window = editor.window, let stage = quire?.stage,
              caret <= editor.textStorage?.length ?? 0, !matches.isEmpty else { dismiss(); return }
        let screen = editor.firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil)
        let insertion = stage.convert(window.convertFromScreen(screen), from: nil)
        let area = stage.convert(editor.visibleRect, from: editor)
        guard NSMouseInRect(NSPoint(x: insertion.minX, y: insertion.midY), area.insetBy(dx: -1, dy: 0), true)
            else { dismiss(); return }

        let width = min(410, max(280, area.width - 16))
        let below = area.maxY - insertion.maxY - 6
        let above = insertion.minY - area.minY - 6
        let count = min(matches.count, 6, max(1, Int((max(below, above) - 8) / panel.rowHeight)))
        let height = CGFloat(count) * panel.rowHeight + 8
        let top = height <= below || below >= above ? insertion.maxY + 4 : insertion.minY - 4 - height
        let x = max(6, min(insertion.minX - 12, max(area.minX + 4, area.maxX - width - 4), stage.bounds.width - width - 6))
        panel.frame = NSRect(x: floor(x), y: floor(top), width: width, height: height)
        panel.displayRows(matches, selected: selected, count: count)
        if panel.superview == nil {
            stage.addSubview(panel, positioned: .above, relativeTo: nil)
            clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return event }
                if event.window !== self.panel.window ||
                    !self.panel.bounds.contains(self.panel.convert(event.locationInWindow, from: nil)) {
                    self.dismiss()
                }
                return event
            }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard query != nil, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if event.keyCode == 48 { dismiss(); return false } // Tab belongs to snippets
        if event.keyCode == 53 {
            let consumed = panel.superview != nil || request != nil
            dismiss()
            return consumed
        }
        guard panel.superview != nil, query == currentQuery() else { return false }
        switch event.keyCode {
        case 125: advance(by: 1)
        case 126: advance(by: -1)
        case 36, 76: accept(selected)
        default: return false
        }
        return true
    }

    private func advance(by step: Int) {
        guard !matches.isEmpty else { return }
        selected = max(0, min(matches.count - 1, selected + step))
        position()
    }

    private func accept(_ row: Int) {
        guard let query, query == currentQuery(), matches.indices.contains(row) else { dismiss(); return }
        let key = matches[row].key
        dismiss()
        accepting = true
        editor?.insertSuggestion(key, in: query.token)
        accepting = false
    }
}

private final class SuggestionPanel: Block {
    let rowHeight: CGFloat = 40
    var pick: ((Int) -> Void)?
    var step: ((Int) -> Void)?
    private var rows = [ToolButton]()
    private var firstRow = 0

    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY != 0 { step?(event.scrollingDeltaY > 0 ? -1 : 1) }
    }

    func displayRows(_ options: [Suggestion], selected: Int, count: Int) {
        if rows.isEmpty {
            wantsLayer = true
            layer?.cornerRadius = radius
            layer?.borderWidth = 1
            layer?.borderColor = Ink.faint.withAlphaComponent(0.65).cgColor
            for slot in 0..<6 {
                let button = ToolButton(tip: "") { [weak self] _ in
                    if let self { self.pick?(self.firstRow + slot) }
                }
                addSubview(button)
                rows.append(button)
            }
        }
        firstRow = min(max(firstRow, selected - count + 1), selected, options.count - count)
        for i in rows.indices {
            let row = rows[i]
            row.isHidden = i >= count
            if row.isHidden { continue }
            let pos = firstRow + i
            let option = options[pos]
            row.frame = NSRect(x: 4, y: 4 + CGFloat(i) * rowHeight, width: bounds.width - 8, height: rowHeight)
            row.shade = pos == selected ? Ink.accent.withAlphaComponent(0.17) : .clear
            row.toolTip = option.key + "\n" + option.detail
            row.setAccessibilityLabel(option.key + ", " + option.detail)
            row.setAccessibilitySelected(pos == selected)
            row.subviews.forEach { $0.removeFromSuperview() }
            let key = label(option.key, 13, pos == selected ? Ink.accent : Ink.text, .medium)
            key.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            key.frame = NSRect(x: 9, y: option.detail.isEmpty ? 11 : 3, width: row.bounds.width - 18, height: 17)
            row.addSubview(key)
            if !option.detail.isEmpty {
                let detail = label(option.detail, 11.5, Ink.subtle)
                detail.frame = NSRect(x: 9, y: 21, width: row.bounds.width - 18, height: 16)
                row.addSubview(detail)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return rows.first { hit === $0 || hit.isDescendant(of: $0) } ?? hit
    }
}
