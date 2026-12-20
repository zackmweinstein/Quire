import AppKit

@main
@MainActor
struct EditorTests {
    static func main() throws {
        _ = NSApplication.shared
        let library = try SnippetLibrary(String(contentsOfFile: "Resources/latex.hsnips", encoding: .utf8))
        func editor(_ source: String = "") -> TeXEditor {
            let storage = NSTextStorage()
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: .init(width: 800, height: 2000))
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            let view = TeXEditor(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
            view.isRichText = false
            view.allowsUndo = true
            view.library = library
            view.string = source
            view.setSelectedRange(NSRange(location: storage.length, length: 0))
            view.undoManager?.groupsByEvent = false
            return view
        }

        let first = editor("Energy ")
        first.type("mk//;a")
        first.expect(#"Energy $\frac{\alpha}{}$"#)
        first.insertTab(nil)
        first.type("x_1")
        first.expect(#"Energy $\frac{\alpha}{x_{1}}$"#)
        for _ in 0..<3 { first.insertTab(nil) }
        precondition(!first.hasSnippet)
        first.type(" after")
        first.expect(#"Energy $\frac{\alpha}{x_{1}}$ after"#)
        first.undoAll(); first.expect("Energy ")
        first.redoAll(); first.expect(#"Energy $\frac{\alpha}{x_{1}}$ after"#)

        let env = editor()
        env.type("bnequatioX")
        env.event { env.deleteBackward(nil) }
        env.type("n")
        env.expect("\\begin{equation}\n    \n\\end{equation}")
        env.insertTab(nil)
        env.type(#"mu = ;b \label{eq:xx_mu+;a}"#)
        env.expect("\\begin{equation}\n    \\mu = \\beta \\label{eq:xx_mu+;a}\n\\end{equation}")
        let saved = env.string
        env.insertBacktab(nil)
        env.type("align*")
        precondition(env.string.hasPrefix("\\begin{align*}") && env.string.hasSuffix("\\end{align*}"))
        env.undoAll(); env.expect("")
        env.redoAll(); precondition(env.string.hasSuffix("\\end{align*}"))

        let wrap = editor(saved)
        wrap.jumpTo(line: 2, column: 10)
        wrap.event { wrap.wrapInSplit() }
        wrap.expect("\\begin{equation}\n    \\begin{split}\n        \\mu = \\beta \\label{eq:xx_mu+;a}\n    \\end{split}\n\\end{equation}")
        precondition(wrap.cursorLocation == (3, 14))
        wrap.undoAll(); wrap.expect(saved)
        let multiLine = editor("  a\n  b\n  c\n")
        multiLine.setSelectedRange(NSRange(location: 0, length: 8))
        multiLine.event { multiLine.wrapInEnvironment("aligned") }
        multiLine.expect("  \\begin{aligned}\n      a\n      b\n  \\end{aligned}\n  c\n")

        let selected = editor("$γ$ τ")
        selected.setSelectedRange(NSRange(location: 1, length: 1))
        selected.type("hat")
        selected.expect(#"$\hat{γ}$ τ"#)
        selected.insertTab(nil)
        selected.type("_2")
        selected.expect(#"$\hat{γ}_{2}$ τ"#)
        selected.undoAll(); selected.expect("$γ$ τ")

        let multi = editor("$a + a = a$")
        multi.setSelectedRange(NSRange(location: 1, length: 0))
        for _ in 0..<3 { multi.selectNextOccurrence() }
        precondition(multi.selectionCount == 3)
        multi.type(";a_")
        multi.expect("$;a_ + ;a_ = ;a_$")
        precondition(multi.selectionCount == 3 && !multi.hasSnippet)
        multi.event { multi.deleteBackward(nil) }
        multi.expect("$;a + ;a = ;a$")
        multi.undoManager?.undo()
        multi.expect("$;a_ + ;a_ = ;a_$")
        precondition(multi.selectionCount == 3)
        multi.undoAll(); multi.expect("$a + a = a$")
        multi.redoAll(); multi.expect("$;a + ;a = ;a$")
        multi.cancelOperation(nil)
        precondition(multi.selectionCount == 1)
        multi.cancelOperation(nil) // Escape without an active snippet or extra carets
        multi.type("mu")
        multi.expect(#"$;a\mu + ;a = ;a$"#)

        let adjacent = editor("aaa")
        adjacent.setSelectedRange(NSRange(location: 2, length: 1))
        adjacent.selectNextOccurrence()
        adjacent.selectNextOccurrence()
        adjacent.type("bc")
        adjacent.expect("bcbcbc")
        adjacent.undoAll(); adjacent.expect("aaa")
        adjacent.redoAll(); adjacent.expect("bcbcbc")

        let emoji = editor("a😀\nβ\n")
        precondition(emoji.cursorLocation == (3, 1))
        emoji.jumpTo(line: 1, column: 100)
        precondition(emoji.cursorLocation == (1, 4))
        emoji.jumpTo(line: 10, column: 1)
        precondition(emoji.cursorLocation == (3, 1))
        emoji.jumpTo(line: 2, column: 2)
        precondition(emoji.cursorLocation == (2, 2))

        let text = editor()
        text.isTeX = false
        text.type("mk $xx_")
        text.expect("mk $xx_")

        // The '$' expansion can be the first edit in an empty document.
        // Ensure it inherits the editor's font and has a private undo chain.
        let blank = editor()
        blank.font = .monospacedSystemFont(ofSize: 17, weight: .regular)
        blank.type("$")
        blank.expect("$$")
        let font = blank.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        precondition(font?.pointSize == 17)
        let undo = NSMenuItem(title: "Undo", action: #selector(TeXEditor.undoEdit(_:)), keyEquivalent: "z")
        precondition(blank.validateMenuItem(undo))
        precondition(NSApp.sendAction(undo.action!, to: blank, from: undo))
        blank.expect("")
        precondition(!blank.validateMenuItem(undo))
        text.expect("mk $xx_")
        precondition(NSApp.sendAction(#selector(TeXEditor.redoEdit(_:)), to: blank, from: nil))
        blank.expect("$$")
        blank.type("x")
        blank.insertTab(nil)
        blank.type("!")
        blank.expect("$x$!")

        let linked = editor()
        linked.library = try SnippetLibrary("snippet zz wA\n${1}${1}$0\nendsnippet")
        linked.type("zzfoo")
        linked.expect("foofoo")
        linked.insertTab(nil)
        linked.type("!")
        linked.expect("foofoo!")
        linked.undoAll(); linked.expect("")
        linked.redoAll(); linked.expect("foofoo!")

        // Auto-closing, natural typing, snippets, and native text edits
        // all share the same caret coordinates.
        for literal in [#"\section{Introduction}"#, #"\cite[see][p.~4]{key_2025}"#,
                        #"\author{{Émilie} 😀}"#, #"\{abc\} \[x\]"#,
                        #"$a$"#, #"$x^{a}_{b}$"#, #"$x^{{a}}$"#, #"$$x$$"#,
                        #"{foo \} bar}"#, #"{a[😀]b}"#] {
            let input = editor()
            input.type(literal)
            input.expect(literal)
            precondition(input.selectedRange() == NSRange(location: literal.utf16.count, length: 0))
            precondition(!input.hasSnippet)
            input.undoAll()
            input.expect("")
            input.redoAll()
            input.expect(literal)
        }
        let auto = editor()
        auto.type("{")
        auto.expect("{}")
        precondition(auto.cursorLocation == (1, 2))
        auto.type("δ😀")
        auto.event { auto.deleteBackward(nil) }
        auto.expect("{δ}")
        auto.type("}!")
        auto.expect("{δ}!")

        let dollar = editor()
        dollar.type("mka$ outside")
        dollar.expect("$a$ outside")
        precondition(!dollar.hasSnippet)

        let custom = editor()
        custom.library = try SnippetLibrary("snippet opt wA\n[${1}]$0\nendsnippet")
        custom.type("optone]!")
        custom.expect("[one]!")
        precondition(!custom.hasSnippet)

        let exitOnly = editor()
        exitOnly.library = try SnippetLibrary("snippet opt wA\n[$0]\nendsnippet")
        exitOnly.type("optone]!")
        exitOnly.expect("[one]!")

        let existing = editor("}")
        existing.setSelectedRange(NSRange(location: 0, length: 0))
        existing.type("}")
        existing.expect("}}") // A raw delimiter wasn't generated by Quire.
        let paused = editor()
        paused.library = nil
        paused.type("mk{")
        paused.expect("mk{}")
        paused.type("a}!")
        paused.expect("mk{a}!")

        for marker in ["_", "^"] {
            let sub = editor()
            sub.type("$x" + marker)
            sub.expect("$x" + marker + "{}$")
            sub.event { sub.deleteBackward(nil) }
            sub.expect("$x" + marker + "$")
            precondition(sub.cursorLocation == (1, 4))
            sub.type("n$")
            sub.expect("$x" + marker + "n$")
            precondition(!sub.hasSnippet)
            sub.undoAll()
            sub.expect("")
        }
        let empty = editor("pre{}post")
        empty.setSelectedRange(NSRange(location: 4, length: 0))
        empty.event { empty.deleteBackward(nil) }
        empty.expect("prepost")
        empty.undoAll()
        empty.expect("pre{}post")
        let nested = editor()
        nested.type("{{")
        nested.event { nested.deleteBackward(nil) }
        nested.expect("{}")
        nested.undoManager?.undo()
        nested.expect("{{}}")
        nested.type("}}!")
        nested.expect("{{}}!")
        for (left, right) in [("(", ")"), ("[", "]"), ("{", "}")] {
            let selectedText = "a😀\nβ\n"
            let value = editor("x" + selectedText + "y")
            let range = NSRange(location: 1, length: selectedText.utf16.count)
            value.setSelectedRange(range)
            value.type(left)
            value.expect("x" + left + selectedText + right + "y")
            value.undoAll()
            value.expect("x" + selectedText + "y")
            precondition(value.selectedRange() == range)
        }
        let bib = editor()
        bib.isTeX = false
        bib.isBib = true
        bib.library = nil
        bib.type("@article{")
        bib.expect("@article{}")
        bib.type("key, title={mk}}")
        bib.expect("@article{key, title={mk}}")

        let assist = editor()
        assist.type(#"\ref{eq"#)
        assist.event { assist.insertSuggestion("eq:flux", in: NSRange(location: 5,length: 2)) }
        assist.type("}!")
        assist.expect(#"\ref{eq:flux}!"#)
        let group = editor("a + a")
        group.setSelectedRange(NSRange(location: 0,length: 1))
        group.selectNextOccurrence()
        group.type("(")
        group.expect("(a) + (a)")
        group.undoAll()
        group.expect("a + a")

        let lines = "   alpha\n\t%beta😀\n  gamma\nuntouched\n"
        let commented = "   %alpha\n\t%%beta😀\n  %gamma\nuntouched\n"
        for range in [NSRange(location: 4, length: 17),
                      (lines as NSString).range(of: "   alpha\n\t%beta😀\n  gamma\n")] {
            let block = editor(lines)
            block.setSelectedRange(range)
            block.event { block.toggleLineComments() }
            block.expect(commented)
            precondition(block.selectedRange().length > 0)
            block.event { block.toggleLineComments() }
            block.expect(lines)
            precondition(block.selectedRange() == range)
            block.undoManager?.undo()
            block.expect(commented)
            block.undoManager?.undo()
            block.expect(lines)
            precondition(block.selectedRange() == range)
        }
        for (before, after, position) in [("", "%", 0), ("foo\n", "foo\n%", 4),
                                          ("zero\n  line", "zero\n  %line", 7),
                                          ("a\n\t%two\nc", "a\n\ttwo\nc", 5)] {
            let line = editor(before)
            let cursor = NSRange(location: position, length: 0)
            line.setSelectedRange(cursor)
            line.event { line.toggleLineComments() }
            line.expect(after)
            line.event { line.toggleLineComments() }
            line.expect(before)
            precondition(line.selectedRange() == cursor)
        }
        // After removing these markers, neither a leading space nor an
        // empty last line should change what the second toggle restores.
        let trailing = editor("% note\n%")
        trailing.setSelectedRange(NSRange(location: 0, length: 8))
        trailing.event { trailing.toggleLineComments() }
        trailing.expect(" note\n")
        trailing.event { trailing.toggleLineComments() }
        trailing.expect("% note\n%")
        precondition(trailing.selectedRange() == NSRange(location: 0, length: 8))

        let carets = editor("x x\nx")
        carets.setSelectedRange(NSRange(location: 0, length: 1))
        carets.selectNextOccurrence()
        carets.selectNextOccurrence()
        carets.event { carets.toggleLineComments() }
        carets.expect("%x x\n%x")
        carets.event { carets.toggleLineComments() }
        carets.expect("x x\nx")

        print("Editor checks passed")
    }
}

private extension TeXEditor {
    // Reproduce separate user events without depending on a running GUI.
    func event(_ body: () -> Void) {
        undoManager?.beginUndoGrouping()
        body()
        undoManager?.endUndoGrouping()
    }
    func type(_ keys: String) {
        for c in keys {
            event { insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
    }
    func undoAll() { while undoManager?.canUndo == true { undoManager?.undo() } }
    func redoAll() { while undoManager?.canRedo == true { undoManager?.redo() } }
    func expect(_ expected: String, line: Int = #line) {
        precondition(string == expected, "Line \(line) expected \(expected.debugDescription), got \(string.debugDescription)")
    }
}
