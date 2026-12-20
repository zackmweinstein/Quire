import Foundation

@main
struct SuggestionTests {
    static func main() throws {
        func query(_ marked: String) -> SuggestionQuery? {
            let parts = marked.components(separatedBy: "|")
            precondition(parts.count == 2)
            return SuggestionQuery.at(parts[0].utf16.count, in: parts.joined() as NSString)
        }
        precondition(query(#"\ref{|}"#)?.search == "")
        precondition(query(#"🧮 \eqref{ham|}"#)?.search == "ham")
        precondition(query(#"\cite{ab|"#)?.citations == true)
        precondition(query(#"\cite[p. 2]{first, new|}"#)?.search == "new")
        precondition(query("\\cite{first,\n    |}")?.search == "")
        precondition(query(#"\cite{first,|}"#)?.search == "")
        precondition(query(#"before \ref{key} |"#) == nil)
        precondition(query(#"\label{|}"#) == nil)
        precondition(query(#"\cite{x} \literal{|}"#) == nil)
        precondition(query(#"\verb+\ref{a|}+"#) == nil)
        precondition(query(#"\begin{verbatim}\cite{|}"#) == nil)
        precondition(query(#"\url{\ref{abc|}}"#) == nil)
        precondition(query(#"\\ref{|}"#) == nil)
        precondition(query(#"\% \ref{|}"#) != nil)
        precondition(query(#"50% \ref{|}"#) == nil)
        let input = #"é 🧮 \cite{first,  be|ll ,last}"#
        let replacement = query(input)!
        precondition((input.replacingOccurrences(of: "|", with: "") as NSString)
            .replacingCharacters(in: replacement.token, with: "Bell1964") == #"é 🧮 \cite{first,  Bell1964 ,last}"#)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Quire Suggestions \(UUID())", isDirectory: true)
        let sub = root.appendingPathComponent("Chapters", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("paper.tex")
        let chapter = sub.appendingPathComponent("theory.tex")
        let extra = sub.appendingPathComponent("details.tex")
        let bib = sub.appendingPathComponent("refs.bib")
        let notes = root.appendingPathComponent("paperNotes.bib")
        let other = root.appendingPathComponent("unrelated.tex")
        func write(_ text: String, _ url: URL) throws { try text.write(to: url, atomically: true, encoding: .utf8) }

        try write(#"""
        \documentclass{article}
        \begin{document}
        \input{Chapters/theory}
        % \label{hidden}
        \begin{verbatim}
        \label{hidden2}
        \end{verbatim}
        \verb+\label{hidden3}+
        \begin{figure*}
        \label{fig:🦆}
        \end{figure*}
        \end{document}
        """#, main)
        try write(#"\include{details.tex}\label{sec:theory}"#, chapter)
        try write(#"\begin{align}\label{eq:Hamiltonian}\end{align}\input{paper}"#, extra)
        try write(#"\label{obsolete}"#, other)
        try write(#"@book{Notes, title={Omited}}"#, notes)
        try write(#"""
        @article{EPR35, title={Can {Quantum} Mechanical Description be Complete?}, author={Einstein, Albert and Podolsky and Rosen}, year=1935}
        @article{Bell64, title={On the Einstein Podolsky Rosen paradox}, author={Bell}, year=1964}
        """#, bib)
        let index = SuggestionIndex()
        func lookup(_ drafts: [URL: String] = [:], citations: Bool = false) -> [Suggestion] {
            index.lookup(.init(folder: root, root: main, current: chapter, unsaved: drafts), citations: citations)
        }
        let refs = lookup()
        precondition(refs.map(\.key) == ["fig:🦆", "sec:theory", "eq:Hamiltonian"], refs.map(\.key).description)
        precondition(refs[0].detail == "Figure · paper.tex:10", refs[0].detail)
        precondition(refs[2].detail == "Equation · Chapters/details.tex:1", refs[2].detail)
        precondition(Suggestion.matching("IltoN", in: refs).map(\.key) == ["eq:Hamiltonian"])
        let changed = lookup([chapter: #"\label{changed}"#])
        precondition(changed.map(\.key) == ["fig:🦆", "changed"])
        precondition(lookup().map(\.key) == refs.map(\.key))
        let citations = lookup(citations: true)
        precondition(citations.map(\.key) == ["EPR35", "Bell64"], citations.map(\.key).description)
        precondition(citations[0].detail.contains("Einstein") && citations[0].detail.contains("1935") &&
                     citations[0].detail.contains("Quantum"))
        precondition(Suggestion.matching("Podolsky complete", in: citations).map(\.key) == ["EPR35"])
        precondition(Suggestion.matching("PR3", in: citations).map(\.key) == ["EPR35"])
        precondition(Suggestion.matching("éInstein", in: citations).count == 2)
        precondition(lookup([bib: "@article{new, author={Alice}}"], citations: true).map(\.key) == ["new"])
        try write("@article{later, author={Bob}}", bib)
        precondition(lookup(citations: true).map(\.key) == ["later"])
        try FileManager.default.removeItem(at: bib)
        precondition(lookup(citations: true).isEmpty)
        print("Suggestion tests passed — commands, UTF-16 keys, comments, multi-cite, nested includes, unsaved sources and citation filters.")
    }
}
