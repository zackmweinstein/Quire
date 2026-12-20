import Foundation

/// Only a short window around the caret is inspected while typing. The editor
/// supplies the incoming lexer state so commented and literal commands stay quiet.
struct SuggestionQuery: Equatable {
    let citations: Bool
    let commandStart: Int
    let token: NSRange
    let search: String

    private static let opener = try! NSRegularExpression(
        pattern: #"\\(ref|eqref|pageref|autoref|cref|Cref|cite|citet|citep|textcite|parencite|autocite)\*?\s*(?:\[[^\]]*\]\s*){0,2}\{\z"#)
    private static let boundaries = CharacterSet(charactersIn: "{}%\\")
    private static let separators = boundaries.union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: ","))

    static func at(_ caret: Int, in text: NSString, lexer: ((Int) -> TeXLexer)? = nil) -> Self? {
        guard caret > 0, caret <= text.length else { return nil }
        let lower = max(0, caret - 4096)
        let brace = text.rangeOfCharacter(from: boundaries, options: .backwards,
            range: NSRange(location: lower, length: caret - lower)).location
        guard brace != NSNotFound, text.character(at: brace) == 123 else { return nil }
        let start = max(0, brace - 512)
        let before = text.substring(with: NSRange(location: start, length: brace + 1 - start))
        guard let match = opener.firstMatch(in: before, range: NSRange(location: 0, length: before.utf16.count)) else { return nil }
        let commandStart = start + match.range.location
        var slash = commandStart
        while slash > 0 && text.character(at: slash - 1) == 92 { slash -= 1 }
        guard (commandStart - slash) % 2 == 0 else { return nil }
        var scanner = lexer?(commandStart) ?? TeXLexer()
        if lexer == nil { scanner.scan(text, range: NSRange(location: 0, length: commandStart)) }
        var live = false
        scanner.scan(text, range: NSRange(location: commandStart, length: match.range(at: 1).length + 1)) { _, kind in
            live = kind == .command || kind == .mathCommand
        }
        guard live else { return nil }

        let name = (before as NSString).substring(with: match.range(at: 1))
        let citations = name.contains("cite")
        let preceding = NSRange(location: brace + 1, length: caret - brace - 1)
        let comma = text.range(of: ",", options: .backwards, range: preceding)
        guard comma.location == NSNotFound || citations || name.lowercased() == "cref" else { return nil }
        var from = comma.location == NSNotFound ? brace + 1 : NSMaxRange(comma)
        while from < caret && [9, 10, 13, 32].contains(text.character(at: from)) { from += 1 }
        let end = text.rangeOfCharacter(from: separators, options: [],
            range: NSRange(location: caret, length: text.length - caret)).location
        let to = end == NSNotFound ? text.length : end
        let prefix = text.substring(with: NSRange(location: from, length: caret - from))
        return Self(citations: citations, commandStart: commandStart, token: NSRange(location: from, length: to - from),
                    search: prefix)
    }
}

struct Suggestion {
    let key: String
    let detail: String
    private let foldedKey: String
    private let terms: String

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    init(_ key: String, detail: String, metadata: String = "") {
        self.key = key
        self.detail = detail
        foldedKey = Self.fold(key)
        terms = Self.fold(metadata)
    }

    static func matching(_ query: String, in rows: [Self]) -> [Self] {
        let search = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        if search.isEmpty { return rows }
        let words = search.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var prefix = [Self](), other = [Self](), metadata = [Self]()
        for row in rows {
            if row.foldedKey.hasPrefix(search) { prefix.append(row) }
            else if row.foldedKey.range(of: search, options: .literal) != nil { other.append(row) }
            else if !row.terms.isEmpty && words.allSatisfy({
                row.terms.range(of: $0, options: .literal) != nil || row.foldedKey.range(of: $0, options: .literal) != nil
            }) { metadata.append(row) }
        }
        return prefix + other + metadata
    }
}

/// The window’s SuggestionStore actor serializes file reads and indexing.
/// A new popup rechecks changed files. Typing within a key only filters its rows.
final class SuggestionIndex {
    struct Snapshot {
        let folder: URL
        let root: URL
        let current: URL
        let unsaved: [URL: String]
    }

    private struct Contents {
        var rows = [Suggestion]()
        var includes = [String]()
    }
    private enum Stamp: Equatable {
        case disk(Date, Int)
        case buffer(String)
    }
    private struct Cached {
        let stamp: Stamp
        let contents: Contents
    }
    private var cache = [URL: Cached]()
    private var folder: URL?

    func lookup(_ snapshot: Snapshot, citations: Bool) -> [Suggestion] {
        let base = snapshot.folder.standardizedFileURL.resolvingSymlinksInPath()
        if folder != base { cache.removeAll(); folder = base }
        var unsaved = [URL: String]()
        for (url, text) in snapshot.unsaved {
            let file = url.standardizedFileURL.resolvingSymlinksInPath()
            if file.pathComponents.starts(with: base.pathComponents) { unsaved[file] = text }
        }
        let fm = FileManager.default
        var visited = Set<URL>()
        var results = [Suggestion]()
        func read(_ source: URL) -> Contents? {
            let url = source.standardizedFileURL.resolvingSymlinksInPath()
            guard url.pathComponents.starts(with: base.pathComponents) else { return nil }
            guard (url.pathExtension.lowercased() == "bib") == citations,
                  !visited.contains(url) else { return nil }
            let stamp: Stamp
            if let current = unsaved[url] { stamp = .buffer(current) }
            else {
                guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                      attrs.isRegularFile == true, let size = attrs.fileSize, let date = attrs.contentModificationDate else { return nil }
                stamp = .disk(date, size)
            }
            visited.insert(url)
            if let cached = cache[url], cached.stamp == stamp { return cached.contents }
            guard let text = unsaved[url] ?? (try? String(contentsOf: url, encoding: .utf8)) else { return nil }
            let path = url.pathComponents.dropFirst(base.pathComponents.count).joined(separator: "/")
            let parsed = citations ? Self.bibliography(text) : Self.latex(text, path: path)
            cache[url] = Cached(stamp: stamp, contents: parsed)
            return parsed
        }
        if citations {
            var bibs = Set(unsaved.keys.filter { $0.pathExtension.lowercased() == "bib" })
            if let children = fm.enumerator(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let url as URL in children {
                    if Task.isCancelled { return [] }
                    if url.pathExtension.lowercased() == "bib" {
                        bibs.insert(url.standardizedFileURL.resolvingSymlinksInPath())
                    }
                }
            }
            var keys = Set<String>()
            for url in bibs.sorted(by: { $0.path < $1.path }) {
                if Task.isCancelled { return [] }
                guard url.pathComponents.starts(with: base.pathComponents) else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                if stem.hasSuffix("Notes") {
                    let job = url.deletingLastPathComponent().appendingPathComponent(String(stem.dropLast(5)))
                    if ["tex", "ltx"].contains(where: { fm.fileExists(atPath: job.appendingPathExtension($0).path) }) { continue }
                }
                if let parsed = read(url) { results += parsed.rows.filter { keys.insert($0.key).inserted } }
            }
        } else {
            let root = snapshot.root.deletingLastPathComponent()
            var pending = [snapshot.root, snapshot.current]
            var next = 0
            while next < pending.count {
                if Task.isCancelled { return [] }
                let url = pending[next]
                next += 1
                guard let parsed = read(url) else { continue }
                results += parsed.rows
                for include in parsed.includes {
                    let raw = URL(fileURLWithPath: include, relativeTo: root).absoluteURL
                    let path = raw.pathExtension.isEmpty ? include + ".tex" : include
                    guard ["tex","ltx"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) else { continue }
                    // TeX normally resolves relative to the main document. Also
                    // support chapter-local includes, commonly used in subfiles.
                    var target = URL(fileURLWithPath: path, relativeTo: root).absoluteURL
                    if !target.standardizedFileURL.resolvingSymlinksInPath().pathComponents.starts(with: base.pathComponents) ||
                        !fm.fileExists(atPath: target.path) {
                        target = URL(fileURLWithPath: path, relativeTo: url.deletingLastPathComponent()).absoluteURL
                    }
                    pending.append(target)
                }
            }
        }
        cache = cache.filter { ($0.key.pathExtension.lowercased() == "bib") != citations || visited.contains($0.key) }
        return results
    }

    private static func bibliography(_ text: String) -> Contents {
        let rows = BibTeX.entries(in: text).map { entry in
            let authors = entry.author.components(separatedBy: " and ")
            var author = authors.first ?? ""
            if authors.count > 1 { author += " et al." }
            let credit = [author, entry.year].filter { !$0.isEmpty }.joined(separator: " ")
            let detail = [credit, entry.title].filter { !$0.isEmpty }.joined(separator: " · ")
            return Suggestion(entry.key, detail: detail, metadata: entry.author + " " + entry.year + " " + entry.title)
        }
        return Contents(rows: rows)
    }

    private static let argument = try! NSRegularExpression(pattern: #"\s*\{([^{}%\\]+)\}"#)
    private static let simpleInput = try! NSRegularExpression(pattern: #"\s+([^\s{}%\\]+)"#)
    private static let kinds = [
        "equation":"Equation", "eq":"Equation", "align":"Equation", "alignat":"Equation", "multline":"Equation",
        "gather":"Equation", "eqnarray":"Equation", "figure":"Figure", "fig":"Figure", "table":"Table",
        "tab":"Table", "theorem":"Theorem", "thm":"Theorem", "lemma":"Lemma", "sec":"Section",
        "section":"Section", "app":"Appendix", "chapter":"Chapter", "algorithm":"Algorithm"
    ]
    private static func latex(_ text: String, path: String) -> Contents {
        let ns = text as NSString
        var result = Contents()
        var lexer = TeXLexer()
        var line = 1, last = 0
        var stack = [String]()
        lexer.scan(ns, range: NSRange(location: 0, length: ns.length)) { range, kind in
            guard kind == .command || kind == .mathCommand else { return }
            let command = ns.substring(with: range)
            guard ["\\label", "\\input", "\\include", "\\subfile", "\\begin", "\\end"].contains(command) else { return }
            let tail = NSRange(location: NSMaxRange(range), length: ns.length - NSMaxRange(range))
            let match = argument.firstMatch(in: text, options: .anchored, range: tail)
                ?? (command == "\\input" ? simpleInput.firstMatch(in: text, options: .anchored, range: tail) : nil)
            guard let match else { return }
            let value = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            switch command {
            case "\\begin": stack.append(value.trimmingCharacters(in: CharacterSet(charactersIn: "*")))
            case "\\end":
                if !stack.isEmpty { stack.removeLast() }
            case "\\label":
                while last < range.location {
                    if ns.character(at: last) == 10 { line += 1 }
                    last += 1
                }
                let prefix = String(value.prefix { $0 != ":" && $0 != "_" && $0 != "-" }).lowercased()
                let category = stack.reversed().lazy.compactMap { kinds[$0] }.first ?? kinds[prefix]
                let detail = (category.map { $0 + " · " } ?? "") + path + ":" + String(line)
                result.rows.append(Suggestion(value, detail: detail))
            default: result.includes.append(value)
            }
        }
        return result
    }
}
