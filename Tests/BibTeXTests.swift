import AppKit

@main @MainActor
struct BibTeXTests {
    static func main() {
        _ = NSApplication.shared
        let source = #"""
        % @book{ignored, title = {Also ignored}}
        @String{journal = "Some Journal"}
        @preamble{"abc"}
        @comment{Foo @book{nope,title="No"}}
        @article{Café2025,
            AuThor = {Doe, Jane and
                      Schrödinger, Erwin},
            title = {{A} {nested} result,
                    and a 🔬 inside {a field = test} with @,–x},
            note = "ignore title= and {nested \" groups}",
            year = 2025, journal = journal
        }
        @Book ( άλλος:2,
          title="A {Title}" # " continued", author={A. Other}, date={2013-12-10},
          file = {a,b;c=d;e=title=bar}
        )
        @misc{db:title,v = 100, % @Book{x, author = {Nobody}}
              author={Foo}, title={title before year = 7}, year="1994"}
        """#
        let entries = BibTeX.entries(in: source)
        precondition(entries.count == 3, "Wrong number of records: \(entries)")
        precondition(entries[0].key == "Café2025" && entries[0].year == "2025")
        precondition(entries[0].author == "Doe, Jane and Schrödinger, Erwin")
        precondition(entries[0].title == "A nested result, and a 🔬 inside a field = test with @,–x")
        precondition(entries[1] == BibTeX.Entry(key: "άλλος:2", title: "A Title continued", author: "A. Other", year: "2013"))
        precondition(entries[2] == BibTeX.Entry(key: "db:title", title: "title before year = 7", author: "Foo", year: "1994"))
        let tokens = BibTeX.tokens(in: source)
        let fields = tokens.filter { $0.kind == .field }.map { (source as NSString).substring(with: $0.range) }
        precondition(fields == ["AuThor", "title", "note", "year", "journal", "title", "author", "date", "file", "v", "author", "title", "year"], "\(fields)")
        let types = tokens.filter { $0.kind == .type }.map { (source as NSString).substring(with: $0.range) }
        precondition(types == ["@String", "@preamble", "@comment", "@article", "@Book", "@misc"])
        // Unsaved edits can end at any point in a record.
        for end in source.indices {
            let partial = String(source[..<end])
            let spans = BibTeX.tokens(in: partial)
            _ = BibTeX.entries(in: partial)
            precondition(spans.allSatisfy { $0.range.length > 0 && NSMaxRange($0.range) <= partial.utf16.count })
        }

        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: .init(width: 800, height: 2000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        view.isRichText = false
        view.string = source
        let style = BibHighlighter(editor: view)
        let snapshot = NSAttributedString(attributedString: storage)
        style.refresh()
        func color(_ substring: String) -> NSColor? {
            let location = storage.mutableString.range(of: substring).location
            precondition(location != NSNotFound, substring)
            return layout.temporaryAttribute(.foregroundColor, atCharacterIndex: location, effectiveRange: nil) as? NSColor
        }
        precondition(storage.isEqual(to: snapshot))
        precondition(color("@article") != nil && color("AuThor") != nil)
        precondition(color("@article") != color("AuThor"))
        precondition(color("Café2025") == nil && color("field = test") == nil)
        precondition(color("year = 2025") == color("AuThor"))
        storage.replaceCharacters(in: storage.mutableString.range(of: "AuThor ="), with: "MissingEquals")
        style.didChange()
        precondition(color("MissingEquals") == nil)
        precondition(color("@article") != nil && color("date=") != nil)
        print("BibTeX tokens, metadata, truncated entries and non-destructive coloring passed")
    }
}
