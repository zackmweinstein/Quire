import AppKit

@main @MainActor
struct HighlightTests {
    static func main() {
        _ = NSApplication.shared
        let source = #"""
        \documentclass[12pt]{article}
        \begin{document}
        Prose α∫ 🔬 and $F=ma$, \[x+y\] or \(z\).
        \begin{align*}
          x &= \alpha + \beta \label{eq:particle_mu}\\
          y &= x \text{with words} + z
        \end{align*}
        More \emph{prose}! \cite[see]{reference}, \ref{eq:particle_mu}.
        \href{https://example.org/a%20b}{Linked text}
        \verb|$\label{x}| % comment
        \begin{verbatim}
        $text \[ xx
        \end{verbatim}
        \begin{tikzpicture}[x=0.92cm]
        \draw[thick,black] (0,1) -- (2,3);
        \end{tikzpicture}
        Schr\"odinger
        Last line.
        """#
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: .init(width: 800, height: 2000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        view.isRichText = false
        view.allowsUndo = true
        view.string = source
        let snapshot = NSAttributedString(attributedString: storage)
        let syntax = TeXHighlighter(editor: view)
        syntax.spellChecking = false
        syntax.refresh()
        precondition(storage.isEqual(to: snapshot))
        let text = storage.mutableString
        func index(_ token: String) -> Int {
            let value = text.range(of: token).location
            precondition(value != NSNotFound, token)
            return value
        }
        func color(_ token: String) -> NSColor? {
            layout.temporaryAttribute(.foregroundColor, atCharacterIndex: index(token), effectiveRange: nil) as? NSColor
        }
        precondition(color("Prose") == nil && color("with words") == nil && color("Last line") == nil)
        precondition(color("article") != nil && color("reference") != nil)
        precondition(color("F=ma") == color("x+y") && color("x+y") == color("x &="))
        precondition(color("F=ma") != nil && color("F=ma") != color("align*"))
        precondition(color("align*") != color(#"\begin"#) && color("comment") != color("Last line"))
        precondition(syntax.lexer(at: index("particle_mu")).suppressSnippets)
        precondition(syntax.lexer(at: index("with words")).suppressSnippets)
        precondition(!syntax.lexer(at: index("with words")).isMath)
        precondition(syntax.lexer(at: index("x &=")).isMath)
        precondition(syntax.lexer(at: index("xx")).suppressSnippets)
        let mask = syntax.maskedProse(in: NSRange(location: 0, length: text.length))! as NSString
        precondition(mask.length == text.length)
        for word in ["Prose", "🔬", "with words", "More", "prose", "Linked text", "Last line"] {
            precondition(mask.range(of: word) == text.range(of: word), word)
        }
        for ignored in ["article", "12pt", "F=ma", "alpha", "particle_mu", "reference", "example.org", "comment", "verbatim", "xx","thick","0.92cm","Schr","odinger"] {
            precondition(mask.range(of: ignored).location == NSNotFound, ignored)
        }

        // Compare cached context against scanning from the start after edits
        // that can change lines, environment names, and math delimiters.
        func verify() {
            var offset = 0
            var row = 1
            while offset <= text.length {
                var full = TeXLexer()
                full.scan(text, range: NSRange(location: 0, length: offset))
                precondition(full == syntax.lexer(at: offset), "stale lexer at \(offset)\n\(text)")
                let location = syntax.lineStart(at: offset)!
                precondition(location.line == row && location.start == offset)
                if offset == text.length { break }
                let range = text.lineRange(for: NSRange(location: offset, length: 0))
                offset = NSMaxRange(range)
                if offset == text.length && text.character(at: offset - 1) != 10 { break }
                row += 1
            }
        }

        verify()
        let two = [index("F=ma") - 1, index("F=ma") + 4]
        for offset in two.reversed() {
            storage.replaceCharacters(in: NSRange(location: offset, length: 1), with: "")
        }
        syntax.didChange()
        verify()
        precondition(color("F=ma") == nil)
        for piece in ["$\n", #"\text{#"#, "}\n", "% \n", "a\n\n", ""] {
            storage.replaceCharacters(in: NSRange(location: index("Prose"), length: 0), with: piece)
            syntax.didChange()
            verify()
        }
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "")
        syntax.didChange()
        verify()
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "A\nB\n\n")
        syntax.didChange()
        verify()
        // Simulate outstanding spelling results without changing any system
        // dictionary. Capitalization, repeated occurrences and unrelated
        // misspellings must be handled in the same pass.
        view.string = "Quireword fictional\n🔬 quireword Quirewords Quireword"
        syntax.refresh()
        syntax.spellChecking = true
        let words = ["Quireword", "fictional", "quireword", "Quirewords", "Quireword"]
        var spans: [NSRange] = []
        var position = 0
        for word in words {
            let span = text.range(of: word, range: NSRange(location: position, length: text.length - position))
            view.setSpellingState(1, range: span)
            spans.append(span)
            position = NSMaxRange(span)
        }
        func marked(_ index: Int) -> Bool {
            let value = layout.temporaryAttribute(.spellingState, atCharacterIndex: spans[index].location, effectiveRange: nil)
            return (value as? NSNumber)?.intValue == 1
        }
        precondition(spans.indices.allSatisfy { marked($0) })
        let menu = NSMenu()
        menu.addItem(withTitle: "Ignore", action: NSSelectorFromString("ignoreSpelling:"), keyEquivalent: "")
        menu.addItem(withTitle: "Learn", action: NSSelectorFromString("learnSpelling:"), keyEquivalent: "")
        let updated = syntax.spellingMenu(menu, at: 1)
        precondition(updated.items.count == 2 && updated.items.allSatisfy { $0.target === syntax })
        syntax.refreshSpelling(afterLearning: "Quireword")
        precondition(!marked(0) && marked(1) && !marked(2) && marked(3) && !marked(4))
        precondition(view.string == "Quireword fictional\n🔬 quireword Quirewords Quireword")
        print("Syntax, prose filtering, incremental edits, cached context and spelling refresh passed")
    }
}
