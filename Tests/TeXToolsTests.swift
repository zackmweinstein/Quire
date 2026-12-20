import Foundation

/// Integration test. Requires latexmk, pdflatex, bibtex and synctex.
@main
struct TeXToolsTests {
    static func wait<T>(_ work: (@escaping (T) -> Void) -> Void) -> T {
        var value: T?
        let deadline = Date().addingTimeInterval(45)
        work {
            precondition(Thread.isMainThread)
            value = $0
        }
        while value == nil, Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        guard let value else { fatalError("Timed out waiting for TeX tools") }
        return value
    }

    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("TeX test \(UUID())", isDirectory: true)
        let chapters = folder.appendingPathComponent("sub directory", isDirectory: true)
        try fm.createDirectory(at: chapters, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let root = folder.appendingPathComponent("draft with spaces.tex")
        let other = folder.appendingPathComponent("main.tex")
        let chapter = chapters.appendingPathComponent("next.tex")
        let bib = folder.appendingPathComponent("refs.bib")
        let pdf = TeXTools.pdf(for: root)
        try #"""
        % !TeX program = pdflatex
        \documentclass{article}
        \begin{document}
        First page.
        \clearpage
        \input{sub directory/next}
        \cite{smith}
        \bibliographystyle{plain}
        \bibliography{refs}
        \end{document}
        """#.write(to: root, atomically: true, encoding: .utf8)
        try "\u{feff}\\documentclass{article}\n% \\input{sub directory/next}\n% \\bibliography{refs}\n"
            .write(to: other, atomically: true, encoding: .utf8)
        try "Second page.\n\nThird line here.\n".write(to: chapter, atomically: true, encoding: .utf8)
        try #"@book{smith,author={John Smith},title={Test},publisher={Press},year={2025}}"#
            .write(to: bib, atomically: true, encoding: .utf8)
        // A project's Perl configuration must never run.
        try #"die "Should not run";"#.write(to: folder.appendingPathComponent(".latexmkrc"),
                                           atomically: true, encoding: .utf8)
        precondition(TeXTools.root(for: root, in: folder)?.path == root.path)
        precondition(TeXTools.root(for: other, in: folder)?.path == other.path)
        precondition(TeXTools.root(for: chapter, in: folder)?.path == root.path)
        precondition(TeXTools.root(for: bib, in: folder)?.path == root.path)
        let magic = chapters.appendingPathComponent("preface.tex")
        try "% !TEX root = \"../draft with spaces.tex\"\n\\documentclass{article}"
            .write(to: magic, atomically: true, encoding: .utf8)
        precondition(TeXTools.root(for: magic, in: folder)?.path == root.path)
        precondition(TeXTools.root(for: magic, in: chapters)?.path == magic.path)
        let compile: (URL) -> BuildResult = { file in
            wait { done in TeXTools.compile(root: file, completion: done) }
        }
        let result = compile(root)
        precondition(result.success && result.pdf == pdf, result.log)
        precondition(fm.fileExists(atPath: root.deletingPathExtension().appendingPathExtension("bbl").path))

        for (file, line, page) in [(root, 4, 1), (chapter, 3, 2)] {
            let point = try wait { done in
                TeXTools.forward(file: file, line: line, column: 1, pdf: pdf, completion: done)
            }.get()
            precondition(point.page == page && point.x > 0 && point.y > 0)
            let hit = try wait { done in
                TeXTools.inverse(pdf: pdf, page: point.page, x: point.x, y: point.y, completion: done)
            }.get()
            precondition(hit.file.resolvingSymlinksInPath() == file.resolvingSymlinksInPath(), "\(hit)")
            precondition(hit.line == line && hit.column >= 1, "\(hit)")
        }

        // Missing SyncTeX data should be reported even if the PDF exists and
        // regenerated when latexmk would otherwise consider it up to date.
        let map = pdf.deletingPathExtension().appendingPathExtension("synctex.gz")
        try fm.removeItem(at: map)
        if case .success = wait({ done in
            TeXTools.forward(file: root, line: 4, column: 1, pdf: pdf, completion: done)
        }) { fatalError("Unexpected SyncTeX match") }
        precondition(compile(root).success && fm.fileExists(atPath: map.path))
        let bad = compile(other)
        precondition(!bad.success && !bad.log.isEmpty)
        try #"\documentclass{article}\begin{document}\newcount\numtest\loop\advance\numtest by1\ifnum\numtest<6000000\repeat Done.\end{document}"#
            .write(to: other, atomically: true, encoding: .utf8)
        let cancelled: BuildResult = wait { done in
            let task = TeXTools.compile(root: other, completion: done)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { task.cancel() }
        }
        precondition(!cancelled.success && cancelled.log == "Compilation stopped.", cancelled.log)
        print("TeX project roots, compilation, BibTeX, both SyncTeX directions, missing map, errors and cancellation passed.")
    }
}
