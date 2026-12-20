import Foundation

@main
enum SnippetTests {
    static func main() throws {
        let source = try String(contentsOfFile: "Resources/latex.hsnips", encoding: .utf8)
        let library = try SnippetLibrary(source)
        precondition(library.count == 72)
        func expand(_ text: String, _ visual: String = "") -> SnippetExpansion? {
            library.expansion(in: text as NSString, caret: text.utf16.count, visual: visual)
        }
        func point(_ i: Int) -> NSRange { NSRange(location: i, length: 0) }
        func expect(_ condition: Bool, _ message: String) {
            precondition(condition, message)
        }
        // Exercise both the pre-keystroke editor path and the direct path
        // for each bundled definition, including every math trigger.
        for line in source.split(separator: "\n") where line.hasPrefix("snippet ") {
            let key = String(line.split(separator: " ")[1])
            let math = line.hasSuffix("m")
            let start = math ? "A 🪐 $ " : "A 🪐 "
            let full = start + key
            guard let after = expand(full),
                  let before = library.expansion(in: String(full.dropLast()) as NSString,
                      replacing: point(full.utf16.count - 1), with: String(key.suffix(1))) else {
                fatalError("Did not expand \(key)")
            }
            expect(after.text == before.text && after.stops == before.stops, key)
            expect(after.range == NSRange(location: start.utf16.count, length: key.utf16.count), key)
            expect(before.range == NSRange(location: start.utf16.count, length: key.utf16.count - 1), key)
            expect(after.stops.last == [point(after.text.utf16.count)], key)
            expect(!after.text.contains("${") && !after.text.contains("$0"), key)
            expect(expand(#"\begin{equation}\label{eq: "# + key) == nil, "Label triggered \(key)")
            if math { expect(expand("Plain " + key) == nil, "Prose triggered \(key)") }
        }
        for prefix in ["$", "$$", #"\("#, #"\["#, #"\begin{equation}"#, #"\begin{align*}"#,
                       #"\begin{equation}\begin{split}x\\ "#, #"\ensuremath{"#, #"$\text{foo $"#,
                       #"$\label{eq:p_i}"#, #"$\% "#, "% $ comment\n$"] {
            expect(expand(prefix + ";a")?.text == #"\alpha"#, "Missing math after \(prefix)")
        }
        for prefix in [#"$\label{"#, #"$\label {a{b}:"# , #"$\eqref{"#, #"$\cref{"#,
                       #"$\cite[see][x]{"#, #"$\text{"#, #"$\begin{"#, #"$\end{"#, #"$\tag{"#,
                       #"$\operatorname{"#, #"$\verb|"#, #"$ % "#, #"\begin{verbatim}$"#,
                       #"\$"#, #"\[x\]"#, #"\begin{equation}\end{equation}"#, "$x$"] {
            for key in ["_", "pi", ";a", "//"] {
                expect(expand(prefix + key) == nil, "Unwanted expansion at \(prefix + key)")
            }
        }
        for text in [#"$\pi"#, #"$\_"#, #"$\cdot"#, #"$\arcsin"#, #"$\hbar"#, #"$\epsi"#,
                     #"\$"#, "$x $", "bookmarkmk", "dmk", "x_1bn", "% mk"] {
            expect(expand(text) == nil, "Unwanted expansion at \(text)")
        }
        expect(expand("$xpi")?.text == #"\pi"#, "In-word expansion")
        expect(expand(#"$\munu"#)?.text == #"\nu"#, "Consecutive Greek letters")
        expect(expand("$hbar")?.text == #"\hbar"#, "Priority")
        expect(expand("$arcsin")?.text == #"\arcsin"#, "Longest match")
        expect(expand("$")?.stops == [[point(1)], [point(2)]], "Dollar")
        expect(expand("mk")?.text == "$$", "Inline math")
        expect(expand("  dm")?.text == "\\begin{equation}\n      \n  \\end{equation}\n  ", "Indent")
        let begin = expand("\tbn")!
        expect(begin.text == "\\begin{}\n\t    \n\t\\end{}", "Environment")
        expect(begin.stops == [[point(7), point(21)], [point(14)], [point(22)]], "Mirrors")
        let fraction = expand("$//", "𝔸")!
        expect(fraction.text == #"\frac{𝔸}{}"#, "Visual selection")
        expect(fraction.stops == [[NSRange(location: 6, length: 2)], [point(10)], [point(11)]], "UTF16")
        let selected = NSRange(location: 1, length: 4)
        let subscripted = library.expansion(in: "$abcd$" as NSString, replacing: selected, with: "_", visual: "abcd")
        expect(subscripted?.text == "_{abcd}" && subscripted?.range == selected, "Selected text")
        var calls: [Int] = []
        let context = { (offset: Int) -> TeXLexer in
            calls.append(offset)
            var state = TeXLexer()
            state.scan("$", range: NSRange(location: 0, length: 1))
            return state
        }
        _ = library.expansion(in: "abc", replacing: point(3), with: "Q", context: context)
        let hit = library.expansion(in: "abc/", replacing: point(4), with: "/", context: context)
        expect(hit?.text == #"\frac{}{}"# && calls == [3], "Cached lexer context")

        let custom = try SnippetLibrary(#"""
        # An editable definition with numbered fields out of order.
        snippet qq "custom" wA
        $2 ${1:\hat{x}} $1 $0.
        endsnippet
        """#)
        let result = custom.expansion(in: "qq", caret: 2)!
        expect(result.text == #" \hat{x} \hat{x} ."#, "Default with nested braces")
        expect(result.stops.map(\.count) == [2, 1, 1] && result.stops.last == [point(17)], "Tab order")
        for bad in ["snippet f wA\nx", "priority oops", "snippet f wA\n${1\nendsnippet",
                    "snippet f x\nfoo\nendsnippet", "snippet f wA\n$0$0\nendsnippet"] {
            do {
                _ = try SnippetLibrary(bad)
                fatalError("Accepted invalid definition \(bad)")
            } catch {
                expect(error.localizedDescription.hasPrefix("Line "), "Diagnostic")
            }
        }
        print("Snippet tests passed for \(library.count) bundled definitions, contexts, fields and edits.")
    }
}
