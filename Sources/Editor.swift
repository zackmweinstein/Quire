import AppKit

private extension NSRange {
    var end: Int { NSMaxRange(self) }
    func includes(_ other: NSRange) -> Bool { location <= other.location && other.end <= end }
    func shifted(_ by: Int) -> NSRange { NSRange(location: location + by, length: length) }
    static func point(_ p: Int) -> NSRange { NSRange(location: p, length: 0) }
}

/// A plain TextKit 1 view. Positions in the file, including those in snippet
/// fields, are UTF-16 offsets so they can be used directly by NSTextStorage.
final class TeXEditor: NSTextView {
    weak var syntax: TeXHighlighter?
    var library: SnippetLibrary? { didSet { cancelSnippet() } }
    var isTeX = true { didSet { if !isTeX { cancelSnippet() } } }

    var isBib = false
    private var pairsEnabled: Bool { isTeX || isBib }

    var suggestionKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if suggestionKey?(event) != true { super.keyDown(with: event) }
    }

    func insertSuggestion(_ key: String, in range: NSRange) {
        guard isEditable, !hasMarkedText(), selectionCount == 1,
              range.location >= 0, range.end <= source.length, range.includes(selectedRange()) else { return }
        replaceField(range, with: key)
    }

    private let history = UndoManager()
    override var undoManager: UndoManager? { history }
    // Resolve standard menu actions at the active text view. NSWindow's
    // default manager is shared by tabs, and is not the one that typed here.
    @objc(undo:) func undoEdit(_ sender: Any?) { if history.canUndo { history.undo() } }
    @objc(redo:) func redoEdit(_ sender: Any?) { if history.canRedo { history.redo() } }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undoEdit(_:)): return history.canUndo
        case #selector(redoEdit(_:)): return history.canRedo
        default: return super.validateMenuItem(menuItem)
        }
    }

    private var source: NSString { textStorage?.mutableString ?? string as NSString }
    private var applying = false
    private var fields: [Session] = []
    private var visual: (start: Int, prefix: String, value: String)?
    var hasSnippet: Bool { !fields.isEmpty }

    // NSTextView collapses multiple empty ranges to a single insertion point.
    // Keep the other points here, and show native selections when possible.
    private var points: [NSRange] = []
    private var lastMatch: Int?
    private var wholeWords = false
    private var selections: [NSRange] {
        if points.count > 1, points.first == selectedRange(), let last = points.last, last.end <= source.length {
            return points
        }
        return selectedRanges.map(\.rangeValue)
    }
    var selectionCount: Int { selections.count }

    override var string: String {
        get { super.string }
        set {
            cancelSnippet()
            clearPoints()
            closers.removeAll()
            pendingOpener = nil
            previousComment = nil
            super.string = newValue
        }
    }

    func cancelSnippet() {
        fields.removeAll()
        visual = nil
    }

    private func clearPoints() {
        if !points.isEmpty { points.removeAll(); needsDisplay = true }
        wholeWords = false
        lastMatch = nil
    }

    private func select(_ ranges: [NSRange], reveal: NSRange? = nil) {
        guard let first = ranges.first else { return }
        let repaint = !points.isEmpty || ranges.count > 1
        points = ranges.count > 1 ? ranges : []
        if ranges.count > 1 && ranges.allSatisfy({ $0.length > 0 })
            && zip(ranges, ranges.dropFirst()).allSatisfy({ $0.end < $1.location }) {
            selectedRanges = ranges.map(NSValue.init(range:))
        } else {
            setSelectedRange(first)
        }
        scrollRangeToVisible(reveal ?? first)
        if repaint { needsDisplay = true }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        // A native navigation/find command can also move the selection.
        // Never resurrect an old group of carets by moving back to that spot.
        if let primary = points.first, primary != ranges.first?.rangeValue { clearPoints() }
        if !applying && hasSnippet, let first = ranges.first { validateFields(for: first.rangeValue) }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: flag)
    }

    override func mouseDown(with event: NSEvent) {
        clearPoints()
        visual = nil
        super.mouseDown(with: event)
        validateFields(for: selectedRange())
    }

    override func cancelOperation(_ sender: Any?) {
        if selectionCount > 1 || hasSnippet || visual != nil {
            let range = selectedRange()
            clearPoints()
            cancelSnippet()
            setSelectedRange(range)
        } else if enclosingScrollView?.isFindBarVisible == true {
            enclosingScrollView?.isFindBarVisible = false
        } else if selectedRange().length > 0 {
            setSelectedRange(.point(selectedRange().end))
        }
    }

    override func didChangeText() {
        // Native undo, drag, a find operation, spelling correction or IME
        // composition may have changed text outside the current placeholders.
        previousComment = nil
        if !applying { cancelSnippet(); clearPoints() }
        super.didChangeText()
    }

    // MARK: - Delimiter pairing

    // Only step through a delimiter we supplied, never one that happened
    // to be present in the user's source. Offsets are UTF-16, as in TextKit.
    private var closers = Set<Int>()
    private var pendingOpener: Int?
    private var observingEdits = false

    private func adjustClosers(replacing range: NSRange, delta: Int) {
        guard !closers.isEmpty else { return }
        closers = Set(closers.compactMap { position in
            if position < range.location { return position }
            if position < range.end { return nil }
            return position + delta
        })
    }

    // Track ordinary typing and native edits (including undo) as well as
    // explicit Quire commands, which are handled individually in apply().
    @objc private func storageWillProcessEdit(_ note: Notification) {
        guard !applying, let storage = note.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        pendingOpener = nil
        var range = storage.editedRange
        range.length -= storage.changeInLength
        adjustClosers(replacing: range, delta: storage.changeInLength)
    }

    private func escaped(at location: Int) -> Bool {
        var p = location
        while p > 0 && source.character(at: p - 1) == 92 { p -= 1 }
        return (location - p) % 2 == 1
    }

    private static let matches = ["{": "}", "[": "]", "(": ")"]

    private func skipGenerated(_ text: String, at range: NSRange) -> Bool {
        defer { pendingOpener = nil }
        let p = range.location
        guard range.length == 0, p < source.length, closers.contains(p), !escaped(at: p) else { return false }
        let next = source.character(at: p)
        // After ^ or _ expanded, typing the conventional opening brace
        // immediately should also work. A second { can still start a group.
        if text == "{", pendingOpener == p, next == 125 { return true }
        guard text.utf16.count == 1, next == text.utf16.first else { return false }
        closers.remove(p)
        visual = nil
        select([.point(p+1)])
        return true
    }

    // MARK: - Local, reversible edits

    private struct Change {
        let range: NSRange
        let text: String
        var length: Int { text.utf16.count }
        var delta: Int { length - range.length }
        init(_ range: NSRange, _ text: String) { self.range = range; self.text = text }
    }

    /// Each explicit command registers one inverse, containing only replaced
    /// slices and the selections. Native undo for disjoint edits otherwise
    /// selects everything *between* the carets after undoing a replacement.
    private func apply(_ changes: [Change], _ action: String,
                       selecting result: [NSRange]? = nil, sessions: [Session] = [],
                       newClosers: [Int] = [], restoring: Set<Int>? = nil, rememberComment: Bool = false) {
        guard isEditable, let storage = textStorage, !changes.isEmpty else { return }
        let old = selections, previous = fields
        let original = source
        var inverse: [Change] = []
        var offset = 0, end = 0
        for change in changes {
            let range = change.range
            guard range.location >= end, range.end <= original.length else { return }
            let new = NSRange(location: range.location + offset, length: change.length)
            inverse.append(Change(new, original.substring(with: range)))
            offset += change.delta
            end = range.end
        }
        let proposed = result ?? inverse.map { NSRange.point($0.range.end) }
        var after: [NSRange] = []
        for range in proposed where range != after.last {
            guard range.location >= 0, range.end <= original.length + offset else { return }
            after.append(range)
        }
        guard !after.isEmpty else { return }
        breakUndoCoalescing()
        if !history.isUndoing && !history.isRedoing {
            // Run AppKit validation and notifications, suppressing only its
            // automatic, duplicate undo item during shouldChangeText.
            history.disableUndoRegistration()
            let ok = shouldChangeText(inRanges: changes.map { NSValue(range: $0.range) },
                                      replacementStrings: changes.map(\.text))
            history.enableUndoRegistration()
            guard ok else { return }
        }
        if allowsUndo {
            let oldClosers = closers
            history.registerUndo(withTarget: self) { view in
                view.apply(inverse, action, selecting: old, sessions: previous, restoring: oldClosers)
            }
            history.setActionName(action)
        }
        applying = true
        pendingOpener = nil
        if let restoring {
            closers = restoring
        } else {
            for edit in changes.reversed() { adjustClosers(replacing: edit.range, delta: edit.delta) }
            closers.formUnion(newClosers)
        }
        if !closers.isEmpty && !observingEdits {
            observingEdits = true
            NotificationCenter.default.addObserver(self, selector: #selector(storageWillProcessEdit(_:)),
                name: NSTextStorage.willProcessEditingNotification, object: storage)
        }
        clearPoints()
        visual = nil
        fields = isTeX && library != nil ? sessions : []
        // The very first edit in a blank buffer has no prior character from
        // which NSTextStorage can inherit this editor's font and text color.
        let attributes = typingAttributes
        storage.beginEditing()
        for edit in changes.reversed() {
            storage.replaceCharacters(in: edit.range,
                                      with: NSAttributedString(string: edit.text, attributes: attributes))
        }
        storage.endEditing()
        select(after)
        didChangeText()
        applying = false
        if rememberComment { previousComment = (after, inverse, old) }
        breakUndoCoalescing()
    }

    // MARK: - Snippets

    /// An outer session remains on the stack when a snippet is typed inside
    /// another snippet's field. A field can also have mirrored copies (bn).
    private struct Session {
        var stops: [[NSRange]]
        var index = 0
        var active: [NSRange] { stops[index] }

        mutating func adjust(for edits: [Change]) {
            for group in stops.indices {
                for copy in stops[group].indices {
                    if group == index && active.count == edits.count {
                        // Distinguish adjacent empty mirrors at the same offset.
                        stops[group][copy].location += edits.prefix(copy).reduce(0) { $0 + $1.delta }
                        stops[group][copy].length += edits[copy].delta
                        continue
                    }
                    let old = stops[group][copy]
                    for edit in edits {
                        if group == index && old.includes(edit.range) {
                            stops[group][copy].length += edit.delta
                        } else if edit.range.end <= old.location &&
                                    (edit.range.location < old.location || group > index) {
                            stops[group][copy].location += edit.delta
                        }
                    }
                }
            }
        }
    }

    private func validateFields(for range: NSRange) {
        while let top = fields.last, !top.active[0].includes(range) || top.active[0].end > source.length {
            fields.removeLast()
        }
    }

    private func replaceField(_ range: NSRange, with text: String, snippet: SnippetExpansion? = nil,
                              pair: Bool = false) {
        validateFields(for: range)
        let edits: [Change]
        if let mirrors = fields.last?.active, mirrors.count > 1 {
            edits = mirrors.map { Change(range.shifted($0.location - mirrors[0].location), text) }
        } else { edits = [Change(range, text)] }
        var stack = fields
        for i in stack.indices { stack[i].adjust(for: edits) }
        var next: NSRange = .point(range.location + text.utf16.count)
        var newClosers: [Int] = []
        if pair {
            next.location -= 1
            var delta = 0
            for edit in edits {
                newClosers.append(edit.range.location + delta + 1)
                delta += edit.delta
            }
        }
        if let snippet {
            let stops = snippet.stops.filter { !$0.isEmpty }.map { $0.map { $0.shifted(range.location) } }
            let output = text as NSString
            // Only mark the closers adjacent to editable fields, never
            // delimiters embedded in a selected string or pasted content.
            for stop in stops.flatMap({ $0 }) {
                let offset = stop.end - range.location
                if offset < output.length, [36, 93, 125].contains(output.character(at: offset)) {
                    newClosers.append(stop.end)
                }
            }
            if let first = stops.first?.first { next = first }
            if stops.count > 1 { stack.append(Session(stops: stops)) }
        }
        apply(edits, snippet == nil ? "Typing" : "Expand Snippet", selecting: [next], sessions: stack,
              newClosers: newClosers)
        if snippet != nil && (text == "^{}" || text == "_{}") { pendingOpener = next.location }
    }

    private func visitField(back: Bool) -> Bool {
        validateFields(for: selectedRange())
        guard var session = fields.popLast() else { return false }
        session.index = max(0, session.index + (back ? -1 : 1))
        if session.index < session.stops.count - 1 {
            fields.append(session)
        } else {
            for stop in session.stops.dropLast().flatMap({ $0 }) { closers.remove(stop.end) }
        }
        visual = nil
        select([session.active[0]])
        return true
    }

    override func insertTab(_ sender: Any?) {
        if selectionCount > 1 { replaceAll(with: "\t") }
        else if !visitField(back: false) { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if selectionCount > 1 { return }
        if !visitField(back: true) { super.insertBacktab(sender) }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let plain = (insertString as? NSAttributedString)?.string ?? (insertString as? String)
        guard isEditable, !hasMarkedText(), let text = plain else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        if selectionCount > 1 {
            let ranges = selections
            if pairsEnabled, let closing = Self.matches[text], ranges.allSatisfy({ $0.length > 0 }) {
                apply(ranges.map { Change($0, text + source.substring(with: $0) + closing) }, "Wrap Selections")
            } else { replaceAll(with: text) }
            return
        }
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        guard range == selectedRange(), range.end <= source.length, pairsEnabled else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        validateFields(for: range)
        if skipGenerated(text, at: range) { return }
        if range.length > 0, let closing = Self.matches[text] {
            replaceField(range, with: text + source.substring(with: range) + closing)
            return
        }
        var pending = visual
        if range.length > 0 {
            pending = library?.canStart(with: text) == true ? (range.location, "", source.substring(with: range)) : nil
        }
        if let v = pending, v.start + v.prefix.utf16.count != range.location { pending = nil }
        if isTeX, text.count == 1, fields.last?.active.count ?? 1 == 1,
           let expansion = library?.expansion(in: source, replacing: range, with: text, visual: pending?.value ?? "",
                                             context: syntax.map { syntax in { syntax.lexer(at: $0) } }) {
            replaceField(expansion.range, with: expansion.text, snippet: expansion)
            return
        }
        if (text == "{" || text == "["), !escaped(at: range.location), let closing = Self.matches[text] {
            replaceField(range, with: text + closing, pair: true)
            return
        }
        if hasSnippet { replaceField(range, with: text) }
        else { super.insertText(insertString, replacementRange: replacementRange) }
        if let v = pending, library?.canStart(with: v.prefix + text) == true {
            visual = (v.start, v.prefix + text, v.value)
        } else { visual = nil }
    }

    override func insertNewline(_ sender: Any?) {
        if selectionCount > 1 { replaceAll(with: "\n"); return }
        validateFields(for: selectedRange())
        if hasSnippet || isTeX {
            let selection = selectedRange()
            let start = source.lineRange(for: .point(selection.location)).location
            let before = source.substring(with: NSRange(location: start, length: selection.location - start))
            let indent = before.prefix { $0 == " " || $0 == "\t" }
            if !indent.isEmpty || hasSnippet {
                replaceField(selection, with: "\n" + indent)
                return
            }
        }
        super.insertNewline(sender)
    }

    // MARK: - Multiple cursors

    private static let word = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
    private func wordRange(at caret: Int) -> NSRange {
        let s = source
        let split = Self.word.inverted
        let left = s.rangeOfCharacter(from: split, options: .backwards, range: NSRange(location: 0, length: caret))
        let right = s.rangeOfCharacter(from: split, range: NSRange(location: caret, length: s.length - caret))
        let start = left.location == NSNotFound ? 0 : left.end
        let end = right.location == NSNotFound ? s.length : right.location
        if start == end && caret < s.length { return s.rangeOfComposedCharacterSequence(at: caret) }
        return NSRange(location: start, length: end - start)
    }

    func selectNextOccurrence() {
        guard !hasMarkedText() else { return }
        cancelSnippet()
        let s = source
        let current = selections
        guard let first = current.first else { return }
        if first.length == 0 {
            let range = wordRange(at: first.location)
            guard range.length > 0 else { return }
            clearPoints()
            wholeWords = s.rangeOfCharacter(from: Self.word, range: range).location != NSNotFound
            lastMatch = range.location
            select([range])
            return
        }
        if !current.contains(where: { $0.location == lastMatch }) { wholeWords = false }
        let needle = s.substring(with: first)
        let start = current.first(where: { $0.location == lastMatch })?.end ?? first.end
        for region in [NSRange(location: start, length: s.length - start), NSRange(location: 0, length: start)] {
            var p = region.location
            while p < region.end {
                let search = NSRange(location: p, length: region.end - p)
                let hit = s.range(of: needle, options: .literal, range: search)
                if hit.location == NSNotFound { break }
                if (!wholeWords || wordRange(at: hit.location) == hit)
                    && !current.contains(where: { NSIntersectionRange($0, hit).length > 0 }) {
                    lastMatch = hit.location
                    select((current + [hit]).sorted { $0.location < $1.location }, reveal: hit)
                    return
                }
                p = hit.end
            }
        }
    }

    private func replaceAll(with text: String) {
        apply(selections.map { Change($0, text) }, "Edit Selections")
    }

    private func removeCharacters(back: Bool) -> Bool {
        let ranges = selections
        let s = source
        func betweenBraces(_ range: NSRange) -> Bool {
            let p = range.location
            return back && pairsEnabled && range.length == 0 && p > 0 && p < s.length &&
                s.character(at: p - 1) == 123 && s.character(at: p) == 125 && !escaped(at: p - 1)
        }
        if ranges.count == 1 && !hasSnippet && !betweenBraces(ranges[0]) { return false }
        var edits: [Change] = []
        for range in ranges {
            let p = back ? range.location - 1 : range.location
            let target: NSRange
            if betweenBraces(range) { target = NSRange(location: p, length: 2) }
            else if range.length > 0 || p < 0 || p >= s.length { target = range }
            else { target = s.rangeOfComposedCharacterSequence(at: p) }
            if let last = edits.last, last.range.end >= target.location {
                edits[edits.count-1] = Change(NSUnionRange(last.range, target), "")
            } else { edits.append(Change(target, "")) }
        }
        if ranges.count > 1 { apply(edits, "Delete") }
        else if let edit = edits.first, edit.range.length > 0 { replaceField(edit.range, with: "") }
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        if !removeCharacters(back: true) { super.deleteBackward(sender) }
    }
    override func deleteForward(_ sender: Any?) {
        if !removeCharacters(back: false) { super.deleteForward(sender) }
    }

    private func moveCarets(right: Bool) -> Bool {
        guard selectionCount > 1 else { return false }
        let s = source
        var result: [NSRange] = []
        for selection in selections {
            var pos = right ? selection.end : selection.location
            if selection.length == 0 {
                if right && pos < s.length { pos = s.rangeOfComposedCharacterSequence(at: pos).end }
                if !right && pos > 0 { pos = s.rangeOfComposedCharacterSequence(at: pos - 1).location }
            }
            if result.last?.location != pos { result.append(.point(pos)) }
        }
        clearPoints()
        select(result)
        return true
    }

    override func moveLeft(_ sender: Any?) {
        if !moveCarets(right: false) { super.moveLeft(sender) }
    }
    override func moveRight(_ sender: Any?) {
        if !moveCarets(right: true) { super.moveRight(sender) }
    }

    override func copy(_ sender: Any?) {
        guard selectionCount > 1 else { super.copy(sender); return }
        let strings = selections.map { source.substring(with: $0) }
        guard strings.contains(where: { !$0.isEmpty }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(strings.joined(separator: "\n"), forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard selectionCount > 1 else { super.cut(sender); return }
        copy(sender)
        if selections.contains(where: { $0.length > 0 }) { replaceAll(with: "") }
    }

    override func paste(_ sender: Any?) {
        guard let plain = NSPasteboard.general.string(forType: .string) else { super.paste(sender); return }
        if selectionCount > 1 {
            let ranges = selections
            let lines = plain.components(separatedBy: "\n")
            if lines.count == ranges.count {
                apply(zip(ranges, lines).map { Change($0, $1) }, "Paste")
            } else { replaceAll(with: plain) }
        } else { replaceField(selectedRange(), with: plain) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard points.count > 1, selectedRanges.count == 1, selectedRange() == points.first,
              let lm = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        for range in points.dropFirst() where range.end <= source.length {
            if range.length > 0 {
                let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let color = (selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor)
                color.withAlphaComponent(0.5).setFill()
                lm.enumerateEnclosingRects(forGlyphRange: glyphs,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    rect.offsetBy(dx: origin.x, dy: origin.y).fill()
                }
                continue
            }
            // Ask TextKit for the insertion rect in screen coordinates. This
            // handles wrapped lines, variable glyph widths and the final line.
            guard let window else { continue }
            let screen = firstRect(forCharacterRange: range, actualRange: nil)
            var rect = convert(window.convertFromScreen(screen), from: nil)
            rect.size.width = 1.5
            insertionPointColor.setFill()
            rect.fill()
        }
    }

    // MARK: - Line comments

    // Removing a % can expose extra indentation or erase the only selected
    // character on the last line. Keep the exact inverse for the next toggle,
    // invalidated by any intervening text edit.
    private var previousComment: (ranges: [NSRange], edits: [Change], original: [NSRange])?

    func toggleLineComments() {
        guard isEditable, !hasMarkedText() else { return }
        let s = source, ranges = selections
        if let previous = previousComment, previous.ranges == ranges {
            apply(previous.edits, "Toggle Line Comments", selecting: previous.original, rememberComment: true)
            return
        }
        var positions: [Int] = []
        for range in ranges {
            var p = s.lineRange(for: .point(range.location)).location
            repeat {
                var end = p, contentEnd = p
                s.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: .point(p))
                var first = p
                while first < contentEnd && (s.character(at: first) == 32 || s.character(at: first) == 9) {
                    first += 1
                }
                if positions.last != first { positions.append(first) }
                if end <= p { break }
                p = end
            } while p < range.end
        }
        // A mixed selection receives one new layer, including lines which
        // already have a %. Toggling a second time removes exactly that layer.
        let uncomment = positions.allSatisfy { $0 < s.length && s.character(at: $0) == 37 }
        let edits = positions.map { Change(NSRange(location: $0, length: uncomment ? 1 : 0), uncomment ? "" : "%") }
        // Map both boundaries in document order. A selection ending at the
        // next line's start should never affect that next line.
        var count = 0
        func mapped(_ offset: Int, caret: Bool = false) -> Int {
            while count < positions.count &&
                (positions[count] < offset || (caret && !uncomment && positions[count] == offset)) { count += 1 }
            return offset + (uncomment ? -count : count)
        }
        let updated: [NSRange] = ranges.map { range in
            if range.length == 0 { return .point(mapped(range.location, caret: true)) }
            let start = mapped(range.location)
            return NSRange(location: start, length: mapped(range.end) - start)
        }
        apply(edits, "Toggle Line Comments", selecting: updated, rememberComment: true)
    }

    // MARK: - Equations and navigation

    func wrapInSplit() { wrapInEnvironment("split") }

    func wrapInEnvironment(_ name: String) {
        guard isTeX, selectionCount == 1, !hasMarkedText(),
              name.range(of: #"^[a-zA-Z][a-zA-Z0-9*:@_-]*$"#, options: .regularExpression) != nil else {
            NSSound.beep()
            return
        }
        let s = source, selection = selectedRange()
        var start = 0, end = 0, contentsEnd = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: selection)
        let body = s.substring(with: NSRange(location: start, length: contentsEnd - start))
        let indent = String(body.prefix { $0 == " " || $0 == "\t" })
        let newline = end - contentsEnd == 2 ? "\r\n" : "\n"
        let opening = indent + "\\begin{\(name)}" + newline + "    "
        let lines = body.components(separatedBy: "\n")
        let text = opening + lines.joined(separator: "\n    ") + newline + indent + "\\end{\(name)}"
        let location = selection.location + opening.utf16.count
        let length = min(selection.end, contentsEnd) - selection.location + (lines.count - 1) * 4
        apply([Change(NSRange(location: start, length: contentsEnd - start), text)], "Wrap in Environment",
              selecting: [NSRange(location: location, length: max(0, length))])
    }

    var cursorLocation: (line: Int, column: Int) {
        let s = source, caret = min(selectedRange().location, source.length)
        if let row = syntax?.lineStart(at: caret) { return (row.line, caret - row.start + 1) }
        var line = 1, start = 0
        while start < caret {
            let end = s.lineRange(for: .point(start)).end
            if end > caret || end == start { break }
            if end == s.length && s.rangeOfCharacter(from: .newlines,
                range: NSRange(location: end - 1, length: 1)).location == NSNotFound { break }
            line += 1
            start = end
        }
        return (line, caret - start + 1)
    }

    func jumpTo(line: Int, column: Int) {
        cancelSnippet()
        clearPoints()
        let s = source
        var start = 0, end = 0, contentEnd = 0, row = 1
        while start < s.length {
            s.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: .point(start))
            if row >= line || end <= start { break }
            row += 1
            start = end
        }
        let p = start + min(max(1, column) - 1, max(0, contentEnd - start))
        let caret = p < s.length ? s.rangeOfComposedCharacterSequence(at: p).location : p
        window?.makeFirstResponder(self)
        select([.point(caret)])
        if window != nil && contentEnd > start {
            showFindIndicator(for: NSRange(location: start, length: contentEnd - start))
        }
    }
}
