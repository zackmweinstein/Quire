import AppKit

/// A small stateful scanner shared with snippet matching. Input and emitted
/// ranges both use the editor's UTF-16 coordinates. Start a scan at the top
/// of the file, or resume a saved scanner at the beginning of a line.
struct TeXLexer: Equatable {
    enum Kind {
        case prose, command, environment, math, mathCommand, delimiter, identifier, comment, literal
    }

    private enum Mode: Equatable {
        case math(String), ensureMath(Int), text(Int)
    }
    private enum Argument: Equatable {
        case environment(begin: Bool), identifier(Int), url, text, math, options
    }
    private struct Group: Equatable {
        var argument: Argument
        var optional: Bool
        var depth = 1
        var name = ""
    }

    private var modes = [Mode]()
    private var depth = 0
    private var pending: Argument?
    private var group: Group?
    private var comment = false
    private var drawingDepth = 0
    private var literalEnd: [UInt16]?
    private var verbDelimiter: UInt16?

    var isMath: Bool {
        switch modes.last {
        case .math, .ensureMath: return true
        default: return false
        }
    }

    var suppressSnippets: Bool {
        if case .text = modes.last { return true }
        return comment || literalEnd != nil || verbDelimiter != nil || group != nil
    }

    private static let mathEnvironments: Set<String> = [
        "math", "displaymath", "equation", "align", "flalign", "alignat", "aligned", "alignedat",
        "gather", "gathered", "multline", "multlined", "eqnarray", "split", "cases", "dcases",
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "array",
        "dmath", "dgroup", "IEEEeqnarray"
    ]
    private static let literalEnvironments: Set<String> = [
        "verbatim", "Verbatim", "lstlisting", "minted", "comment", "filecontents"
    ]

    private mutating func closeGroup(_ group: Group) {
        if group.optional {
            pending = group.argument
            return
        }
        switch group.argument {
        case .environment(let begin):
            let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = name.hasSuffix("*") ? String(name.dropLast()) : name
            if ["tikzpicture","pgfpicture","axis","scope","circuitikz"].contains(base) {
                drawingDepth = max(0,drawingDepth + (begin ? 1 : -1))
            }
            if Self.literalEnvironments.contains(base), begin {
                literalEnd = Array("\\end{\(name)}".utf16)
            } else if Self.mathEnvironments.contains(base) {
                if begin {
                    modes.append(.math(name))
                    if ["alignedat", "alignat", "array"].contains(base) { pending = .identifier(1) }
                } else if modes.last == .math(name) {
                    modes.removeLast()
                }
            } else if begin, ["tabular", "tabularx", "thebibliography", "minipage"].contains(base) {
                pending = .identifier(base == "tabularx" || name == "tabular*" ? 2 : 1)
            } else if begin, base == "figure" || base == "table" {
                pending = .options
            }
        case .identifier(let count) where count > 1:
            pending = .identifier(count - 1)
        default: break
        }
    }

    private static func argument(of command: String) -> Argument? {
        switch command {
        case "begin": return .environment(begin: true)
        case "end": return .environment(begin: false)
        case "text", "textrm", "textsf", "textbf", "textit", "textnormal", "texttt", "textup",
             "textsc", "textsl", "textmd", "mbox", "intertext", "shortintertext", "hbox": return .text
        case "url", "path", "nolinkurl", "href": return .url
        case "ensuremath": return .math
        case "newenvironment", "renewenvironment", "definecolor": return .identifier(3)
        case "newcommand", "renewcommand", "providecommand", "DeclareMathOperator",
             "setlength", "addtolength", "setcounter", "addtocounter", "import", "subimport":
            return .identifier(2)
        case "label", "tag", "ref", "eqref", "pageref", "cref", "Cref", "autoref", "nameref",
             "vref", "Vref", "cpageref", "Cpageref", "newtheorem", "bibitem", "bibliography",
             "bibliographystyle", "addbibresource", "includegraphics", "include", "includeonly",
             "input", "subfile", "documentclass", "usepackage", "RequirePackage", "PassOptionsToClass",
             "email", "doi", "graphicspath", "color", "textcolor", "cite",
             "hspace", "vspace", "pagestyle", "thispagestyle", "pagenumbering", "hyphenation",
             "geometry", "hypersetup", "operatorname":
            return .identifier(1)
        case "printbibliography", "item", "hyperref": return .options
        default:
            return command.contains("cite") || command.contains("Cite") ? .identifier(1) : nil
        }
    }

    mutating func scan(_ text: NSString, range: NSRange, emit: ((NSRange, Kind) -> Void)? = nil) {
        guard range.length > 0 else { return }
        var units = [UInt16](repeating: 0, count: range.length)
        text.getCharacters(&units, range: range)
        let n = units.count
        var i = 0

        func token(_ start: Int, _ kind: Kind) {
            if i > start {
                let style: Kind = drawingDepth > 0 && kind == .prose ? .literal : kind
                emit?(NSRange(location: range.location + start, length: i - start), style)
            }
        }
        func newline(_ c: UInt16) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 }
        func letter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 64 }

        while i < n {
            let start = i
            let c = units[i]

            if let end = literalEnd {
                while i < n {
                    if units[i] == 92, units[i...].starts(with: end) {
                        literalEnd = nil
                        break
                    }
                    i += 1
                }
                token(start, .literal)
                continue
            }
            if let delimiter = verbDelimiter {
                while i < n {
                    let u = units[i]
                    i += 1
                    if u == delimiter || newline(u) {
                        verbDelimiter = nil
                        break
                    }
                }
                token(start, .literal)
                continue
            }
            if (c == 37 && group?.argument != .url) || comment {  // % outside URL arguments
                while i < n && !newline(units[i]) { i += 1 }
                comment = i == n
                token(start, .comment)
                if i == n { break }
                i += 1
                continue
            }

            if var g = group {
                let open: UInt16 = g.optional ? 91 : 123
                let close: UInt16 = g.optional ? 93 : 125
                while i < n {
                    let u = units[i]
                    if u == 37 && g.argument != .url { break }
                    i += 1
                    if u == 92 && i < n { i += 1; continue }
                    if u == open { g.depth += 1 }
                    if u == close {
                        g.depth -= 1
                        if g.depth == 0 { break }
                    }
                }
                let isClosed = g.depth == 0
                if case .environment = g.argument {
                    let stop = i - (isClosed ? 1 : 0)
                    if g.name.utf8.count < 128 {
                        g.name += String(decoding: units[start..<stop].prefix(128), as: UTF16.self)
                    }
                    token(start, .environment)
                } else {
                    token(start, .identifier)
                }
                group = isClosed ? nil : g
                if isClosed { closeGroup(g) }
                continue
            }

            if let next = pending {
                if c == 32 || c == 9 || newline(c) { i += 1; continue }
                pending = nil
                if c == 91 || (c == 123 && next != .options) {  // [ or {
                    i += 1
                    if c == 123 && (next == .text || next == .math) {
                        depth += 1
                        if next == .math {
                            modes.append(.ensureMath(depth))
                        } else if isMath {
                            modes.append(.text(depth))
                        }
                        token(start, .command)
                    } else {
                        group = Group(argument: next, optional: c == 91)
                        if case .environment = next { token(start, .environment) }
                        else { token(start, .identifier) }
                    }
                    continue
                }
            }

            i += 1
            switch c {
            case 92:  // backslash
                guard i < n else { token(start, .command); break }
                let u = units[i]
                i += 1
                if u == 40 || u == 91 {  // \( and \[
                    modes.append(.math(u == 40 ? ")" : "]"))
                    token(start, .delimiter)
                } else if u == 41 || u == 93 {
                    if modes.last == .math(u == 41 ? ")" : "]") { modes.removeLast() }
                    token(start, .delimiter)
                } else if letter(u) {
                    while i < n && letter(units[i]) { i += 1 }
                    let name = String(decoding: units[(start+1)..<i], as: UTF16.self)
                    if i < n && units[i] == 42 { i += 1 } // optional *
                    if name == "verb", i < n, !newline(units[i]) {
                        verbDelimiter = units[i]
                        i += 1
                    } else {
                        pending = Self.argument(of: name)
                    }
                    token(start, isMath && name != "end" && name != "begin" ? .mathCommand : .command)
                } else {
                    if u >= 0xD800 && u <= 0xDBFF && i < n { i += 1 }
                    token(start, isMath ? .mathCommand : .command)
                }
            case 36: // $ or $$
                let double = i < n && units[i] == 36 && modes.last != .math("$")
                if double { i += 1 }
                let mode = Mode.math(double ? "$$" : "$")
                if modes.last == mode { modes.removeLast() }
                else { modes.append(mode) }
                token(start, .delimiter)
            case 123: // {
                depth += 1
                token(start, isMath ? .math : .prose)
            case 125: // }
                if modes.last == .text(depth) || modes.last == .ensureMath(depth) { modes.removeLast() }
                depth = max(0, depth - 1)
                token(start, isMath ? .math : .prose)
            default:
                while i < n {
                    let u = units[i]
                    if u == 92 || u == 36 || u == 37 || u == 123 || u == 125 { break }
                    i += 1
                }
                token(start, isMath ? .math : .prose)
            }
        }
    }
}

/// Keep lexical state at each line boundary. An ordinary keystroke only
/// repaints its line. Edits to delimiters can propagate further, stopping as
/// soon as the unchanged suffix has the same incoming state as before.
@MainActor
final class TeXHighlighter: NSObject {
    private struct Line {
        var start: Int
        let incoming: TeXLexer
        let prose: [NSRange] // relative to this line
    }

    fileprivate static let colors: [TeXLexer.Kind: NSColor] = [
        .command:     NSColor(srgbRed: 0.92, green: 0.65, blue: 0.46, alpha: 1),
        .environment: NSColor(srgbRed: 0.94, green: 0.80, blue: 0.52, alpha: 1),
        .math:        NSColor(srgbRed: 0.62, green: 0.80, blue: 0.79, alpha: 1),
        .mathCommand: NSColor(srgbRed: 0.77, green: 0.85, blue: 0.65, alpha: 1),
        .delimiter:   NSColor(srgbRed: 0.95, green: 0.61, blue: 0.53, alpha: 1),
        .identifier:  NSColor(srgbRed: 0.81, green: 0.68, blue: 0.62, alpha: 1),
        .comment:     NSColor(srgbRed: 0.58, green: 0.64, blue: 0.54, alpha: 1),
        .literal:     NSColor(srgbRed: 0.74, green: 0.69, blue: 0.62, alpha: 1)
    ]

    private weak var editor: NSTextView?
    private var lines = [Line]()
    private var length = 0
    private var changed: NSRange?
    private var pendingCheck: NSRange?
    private var revision = 0
    private var debounce: DispatchWorkItem?

    var spellChecking = true {
        didSet {
            guard oldValue != spellChecking, let editor else { return }
            editor.isContinuousSpellCheckingEnabled = false
            pendingCheck = nil
            scheduleCheck(NSRange(location: 0, length: length), delta: 0)
        }
    }

    init(editor: NSTextView) {
        self.editor = editor
        super.init()
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(storageEdited(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: editor.textStorage)
    }

    @objc private func storageEdited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        changed = merging(changed, with: storage.editedRange, delta: storage.changeInLength)
    }

    // Include all intervening edits, even when replacements happen in reverse
    // order (multiple selections). The returned range is in new coordinates.
    private func merging(_ old: NSRange?, with new: NSRange, delta: Int) -> NSRange {
        guard let old else { return new }
        let low = min(old.location, new.location)
        let high = max(NSMaxRange(old) + delta, NSMaxRange(new))
        return NSRange(location: low, length: high - low)
    }

    private func lineIndex(at offset: Int) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= offset { low = middle + 1 }
            else { high = middle }
        }
        return max(0, low - 1)
    }

    func lineStart(at offset: Int) -> (line: Int, start: Int)? {
        guard let source = editor?.textStorage?.mutableString, changed == nil,
              length == source.length, offset >= 0, offset <= length else { return nil }
        if lines.isEmpty { return (1, 0) }
        if offset == length && source.lineRange(for: NSRange(location: offset, length: 0)).length == 0 {
            return (lines.count + 1, length)
        }
        let index = lineIndex(at: offset)
        return (index + 1, lines[index].start)
    }

    func lexer(at offset: Int) -> TeXLexer {
        guard let source = editor?.textStorage?.mutableString else { return TeXLexer() }
        let end = max(0, min(offset, source.length))
        var start = 0
        var lexer = TeXLexer()
        if !lines.isEmpty, changed == nil, length == source.length {
            let line = lines[lineIndex(at: end)]
            start = line.start
            lexer = line.incoming
        }
        lexer.scan(source, range: NSRange(location: start, length: end - start))
        return lexer
    }

    func refresh() {
        lines.removeAll(keepingCapacity: true)
        length = 0
        pendingCheck = nil
        changed = nil
        didChange()
    }

    func didChange() {
        guard let source = editor?.textStorage?.mutableString,
              let layout = editor?.layoutManager else { return }
        let total = source.length
        let delta = total - length
        let dirty = changed ?? NSRange(location: 0, length: total)
        changed = nil
        // Start one character earlier to handle CR/LF joins and splits.
        let first = lineIndex(at: max(0, dirty.location - 1))
        var position = lines.isEmpty ? 0 : lines[first].start
        var lexer = lines.isEmpty ? TeXLexer() : lines[first].incoming
        let start = position
        var last = first
        var updated = [Line]()
        var colored = [(NSRange, NSColor)]()

        while position < total {
            if position > start, position >= NSMaxRange(dirty) {
                while last < lines.count && lines[last].start < position - delta { last += 1 }
                if last < lines.count, lines[last].start == position - delta,
                   lines[last].incoming == lexer { break }
            }

            let end = NSMaxRange(source.lineRange(for: NSRange(location: position, length: 0)))
            let incoming = lexer
            let range = NSRange(location: position, length: end - position)
            var prose = [NSRange]()
            lexer.scan(source, range: range) { [position] span, kind in
                if let color = Self.colors[kind] {
                    if let previous = colored.last, previous.1 === color, NSMaxRange(previous.0) == span.location {
                        colored[colored.count - 1].0.length += span.length
                    } else {
                        colored.append((span, color))
                    }
                } else {
                    prose.append(NSRange(location: span.location - position, length: span.length))
                }
            }
            updated.append(Line(start: position, incoming: incoming, prose: prose))
            position = end
        }

        if position >= total { last = lines.count }
        if delta != 0 {
            for i in last..<lines.count { lines[i].start += delta }
        }
        lines.replaceSubrange(first..<last, with: updated)
        length = total

        let redraw = NSRange(location: start, length: position - start)
        if redraw.length > 0 {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: redraw)
            for (range, color) in colored {
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
            }
        }
        scheduleCheck(redraw, delta: delta)
    }

    // Never feed TeX source to the spelling service. Replace non-prose with
    // spaces of identical UTF-16 length, preserving the checker's coordinates.
    private func scheduleCheck(_ range: NSRange, delta: Int, clear: Bool = true) {
        revision &+= 1
        debounce?.cancel()
        if clear, range.length > 0 { editor?.setSpellingState(0, range: range) }
        guard spellChecking, length > 0 else { pendingCheck = nil; return }
        pendingCheck = merging(pendingCheck, with: range, delta: delta)
        let item = DispatchWorkItem { [weak self] in self?.checkNextChunk() }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    // TeX accents can split a single surname into two bogus misspellings.
    private static let accentedWord = try! NSRegularExpression(
        pattern: #"\p{L}*\{?\\["'~^\x60=.]\{?\p{L}\}?\}?\p{L}*"#)
    func maskedProse(in range: NSRange) -> String? {
        guard let source = editor?.textStorage?.mutableString, !lines.isEmpty,
              range.length > 0, NSMaxRange(range) <= length,
              changed == nil, source.length == length else { return nil }
        let first = lineIndex(at: range.location)
        let last = lineIndex(at: NSMaxRange(range) - 1)
        var mask = [UInt16](repeating: 32, count: range.length)
        var containsProse = false
        mask.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for line in lines[first...last] {
                for relative in line.prose {
                    let absolute = NSRange(location: line.start + relative.location, length: relative.length)
                    let span = NSIntersectionRange(absolute, range)
                    if span.length == 0 { continue }
                    source.getCharacters(base.advanced(by: span.location - range.location), range: span)
                    containsProse = true
                }
            }
        }
        guard containsProse else { return nil }
        let raw = source.substring(with: range)
        for hit in Self.accentedWord.matches(in:raw,range:NSRange(location:0,length:range.length)) {
            for i in hit.range.location..<NSMaxRange(hit.range) { mask[i] = 32 }
        }
        return String(decoding: mask, as: UTF16.self)
    }

    private func checkNextChunk() {
        guard let editor, let check = pendingCheck, check.length > 0, !lines.isEmpty,
              changed == nil, length == editor.textStorage?.length, spellChecking else { return }

        let start = lines[lineIndex(at: check.location)].start
        let last = lineIndex(at: min(NSMaxRange(check), start + 16_384) - 1) + 1
        let end = last < lines.count ? lines[last].start : length
        let range = NSRange(location: start, length: end - start)
        let generation = revision
        let finished: ([NSRange]) -> Void = { [weak self] ranges in
            DispatchQueue.main.async {
                guard let self, self.revision == generation, self.changed == nil,
                      self.editor?.textStorage?.length == self.length else { return }
                for word in ranges where word.location != NSNotFound && NSMaxRange(word) <= end - start {
                    self.editor?.setSpellingState(1, range: NSRange(location: start + word.location, length: word.length))
                }
                if end < NSMaxRange(check) {
                    self.pendingCheck = NSRange(location: end, length: NSMaxRange(check) - end)
                    self.checkNextChunk()
                } else { self.pendingCheck = nil }
            }
        }
        guard let prose = maskedProse(in: range) else { finished([]); return }
        NSSpellChecker.shared.requestChecking(of: prose,
            range: NSRange(location: 0, length: range.length), types: NSTextCheckingResult.CheckingType.spelling.rawValue,
            options: [:], inSpellDocumentWithTag: editor.spellCheckerDocumentTag) { _, results, _, _ in
                finished(results.filter { $0.resultType == .spelling }.map(\.range))
            }
    }

    private enum SpellingAction {
        case replace(String), ignore, learn
    }
    private struct Correction {
        let range: NSRange
        let word: String
        let action: SpellingAction
    }

    /// TextKit normally clears only the word at the insertion point. Clear
    /// every matching underline now and invalidate older asynchronous results.
    /// The next check can add marks without blinking unrelated ones off.
    func refreshSpelling(afterLearning word: String) {
        guard spellChecking, !word.isEmpty, let editor,
              let source = editor.textStorage?.mutableString, let layout = editor.layoutManager,
              source.length == length, changed == nil else { return }
        let document = NSRange(location: 0, length: length)
        var offset = 0
        while offset < length {
            var span = NSRange()
            let state = layout.temporaryAttribute(.spellingState, atCharacterIndex: offset,
                longestEffectiveRange: &span, in: document) as? NSNumber
            if let state, state.intValue & 1 != 0,
               source.compare(word, options: .caseInsensitive, range: span) == .orderedSame {
                editor.setSpellingState(state.intValue & ~1, range: span)
            }
            offset = max(offset + 1, NSMaxRange(span))
        }
        scheduleCheck(document, delta: 0, clear: false)
    }

    func spellingMenu(_ menu: NSMenu, at index: Int) -> NSMenu {
        guard spellChecking, index < length, index >= 0, let editor,
              let source = editor.textStorage?.mutableString, length == source.length else { return menu }
        var range = NSRange()
        guard let flag = editor.layoutManager?.temporaryAttribute(.spellingState, atCharacterIndex: index,
            longestEffectiveRange: &range, in: NSRange(location: 0, length: length)) as? NSNumber,
              flag.intValue & 1 != 0 else { return menu }
        let menu = (menu.copy() as? NSMenu) ?? menu
        let word = source.substring(with: range)
        // AppKit can route its spelling menu through either the text view or a
        // text-checking controller. Reuse the localized items in either case.
        func native(_ action: String) -> NSMenuItem? {
            menu.items.first { item in
                guard let selector = item.action else { return false }
                let name = NSStringFromSelector(selector).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
                return name.hasPrefix(action)
            }
        }
        func attach(_ item: NSMenuItem?, _ title: String, _ action: SpellingAction) {
            let choice = item ?? NSMenuItem(title: title, action: nil, keyEquivalent: "")
            choice.action = #selector(correct(_:))
            choice.target = self
            choice.representedObject = Correction(range: range, word: word, action: action)
            if item == nil { menu.insertItem(choice, at: 0) }
        }
        let ignore = native("ignoreSpelling")
        let learn = native("learnSpelling") ?? native("learnWord")
        if ignore == nil && learn == nil { menu.insertItem(.separator(), at: 0) }
        attach(learn, "Learn Spelling", .learn)
        attach(ignore, "Ignore Spelling", .ignore)
        if ignore == nil && learn == nil {
            let guesses = NSSpellChecker.shared.guesses(forWordRange: NSRange(location: 0, length: range.length),
                in: word, language: nil, inSpellDocumentWithTag: editor.spellCheckerDocumentTag) ?? []
            for guess in guesses.prefix(6).reversed() { attach(nil, guess, .replace(guess)) }
        }
        return menu
    }

    @objc private func correct(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Correction,
              let editor, let storage = editor.textStorage, NSMaxRange(choice.range) <= storage.length,
              storage.mutableString.substring(with: choice.range) == choice.word else { return }
        switch choice.action {
        case .replace(let replacement):
            guard editor.shouldChangeText(in: choice.range, replacementString: replacement) else { return }
            storage.replaceCharacters(in: choice.range, with: replacement)
            editor.setSelectedRange(NSRange(location: choice.range.location + replacement.utf16.count, length: 0))
            editor.didChangeText()
        case .ignore:
            NSSpellChecker.shared.ignoreWord(choice.word, inSpellDocumentWithTag: editor.spellCheckerDocumentTag)
            refreshSpelling(afterLearning: choice.word)
        case .learn:
            NSSpellChecker.shared.learnWord(choice.word)
            refreshSpelling(afterLearning: choice.word)
        }
    }
}

/// Share the TeX palette, never modifying the actual attributed string.
/// Large bibliographies are parsed off the main thread after typing pauses.
@MainActor
final class BibHighlighter {
    private weak var editor: NSTextView?
    private var pending: DispatchWorkItem?
    private var revision = 0

    init(editor: NSTextView) { self.editor = editor }

    func refresh() { update(immediate: true) }
    func didChange() { update(immediate: false) }

    private func update(immediate: Bool) {
        pending?.cancel()
        revision &+= 1
        guard let editor, let storage = editor.textStorage else { return }
        if storage.length <= 64_000 {
            paint(BibTeX.tokens(in: editor.string))
            return
        }
        let generation = revision
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.revision == generation, let source = self.editor?.string else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let tokens = BibTeX.tokens(in: source)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revision == generation else { return }
                    self.paint(tokens)
                }
            }
        }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediate ? 0 : 0.20), execute: task)
    }

    private func paint(_ tokens: [BibTeX.Token]) {
        guard let layout = editor?.layoutManager, let length = editor?.textStorage?.length, length > 0 else { return }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        for token in tokens where NSMaxRange(token.range) <= length {
            let role: TeXLexer.Kind = token.kind == .type ? .command : .math
            if let color = TeXHighlighter.colors[role] {
                layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: token.range)
            }
        }
    }
}
