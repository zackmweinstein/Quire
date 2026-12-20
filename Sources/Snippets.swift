import Foundation

struct SnippetExpansion {
    /// Original UTF-16 range to replace, before the triggering keystroke.
    let range: NSRange
    let text: String
    /// UTF-16 ranges relative to inserted text. Repeated indices are
    /// linked fields. The last group always contains the exit position.
    let stops: [[NSRange]]
}

private struct SnippetError: LocalizedError {
    let line: Int
    let message: String
    init(_ line: Int, _ message: String) { self.line = line; self.message = message }
    var errorDescription: String? { "Line \(line) — \(message)" }
}

/// The literal, automatic subset of HyperSnips. No JavaScript is evaluated.
struct SnippetLibrary {
    private struct Rule {
        let trigger: String
        let units: [UInt16]
        let priority: Int
        let word: Bool
        let math: Bool
        let template: SnippetTemplate
    }
    private let rulesBySuffix: [UInt16: [Rule]]
    private let simpleCommands: Set<String>
    let count: Int

    init(_ source: String) throws {
        let header = try NSRegularExpression(pattern: #"^snippet\s+(\S+)(?:\s+"(?:[^"\\]|\\.)*")?(?:\s+([A-Za-z]+))?$"#)
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var rules: [Rule] = []
        var commands = Set<String>()
        var seen = Set<String>()
        var priority: Int?
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            i += 1
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.first == "priority" {
                guard priority == nil, fields.count == 2, let value = Int(fields[1]) else {
                    throw SnippetError(i, "Use one integer priority before a snippet.")
                }
                priority = value
                continue
            }
            let ns = line as NSString
            guard let match = header.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                throw SnippetError(i, #"Expected snippet trigger "description" wA."#)
            }
            let trigger = ns.substring(with: match.range(at: 1))
            let flags = match.range(at: 2).location == NSNotFound ? "wA" : ns.substring(with: match.range(at: 2))
            guard flags.allSatisfy({ "wiAm".contains($0) }), flags.contains("A"),
                  !(flags.contains("i") && flags.contains("w")) else {
                throw SnippetError(i, "Use wA or iA. Append m for math only.")
            }
            guard seen.insert(trigger).inserted else {
                throw SnippetError(i, "The trigger “\(trigger)” is already defined.")
            }
            let start = i
            while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != "endsnippet" {
                if lines[i].hasPrefix("snippet ") { break }
                i += 1
            }
            guard i < lines.count, lines[i].trimmingCharacters(in: .whitespaces) == "endsnippet" else {
                throw SnippetError(start, "Missing endsnippet for “\(trigger)”.")
            }
            let body = lines[start..<i].joined(separator: "\n")
            let template = try SnippetTemplate(body, line: start + 1)
            if body.hasPrefix("\\"), body.utf16.count > 1, body.utf16.dropFirst().allSatisfy(Self.letter) {
                commands.insert(body)
            }
            rules.append(Rule(trigger: trigger, units: Array(trigger.utf16), priority: priority ?? 0,
                              word: !flags.contains("i"), math: flags.contains("m"), template: template))
            priority = nil
            i += 1
        }
        if priority != nil { throw SnippetError(i, "Missing snippet after priority.") }
        rules.sort {
            $0.priority != $1.priority ? $0.priority > $1.priority : $0.units.count > $1.units.count
        }
        count = rules.count
        simpleCommands = commands
        rulesBySuffix = Dictionary(grouping: rules, by: { $0.units.last! })
    }

    func canStart(with prefix: String) -> Bool {
        rulesBySuffix.values.contains { $0.contains { $0.trigger.hasPrefix(prefix) } }
    }

    func expansion(in text: NSString, caret: Int, visual: String = "") -> SnippetExpansion? {
        expansion(in: text, replacing: NSRange(location: caret, length: 0), with: "", visual: visual)
    }

    /// Match directly against the unmodified text store. The common case
    /// checks only a few nearby code units, without copying the document.
    func expansion(in text: NSString, replacing range: NSRange, with typed: String,
                   visual: String = "", context: ((Int) -> TeXLexer)? = nil) -> SnippetExpansion? {
        guard range.location >= 0, range.location <= text.length,
              range.length >= 0, range.length <= text.length - range.location else { return nil }
        let last: UInt16
        if let unit = typed.utf16.last { last = unit }
        else if range.location > 0 { last = text.character(at: range.location - 1) }
        else { return nil }
        guard let candidates = rulesBySuffix[last] else { return nil }
        for rule in candidates {
            let prefix = rule.units.count - typed.utf16.count
            let start = range.location - prefix
            guard prefix >= 0, start >= 0, rule.units.dropFirst(prefix).elementsEqual(typed.utf16),
                  (0..<prefix).allSatisfy({ text.character(at: start + $0) == rule.units[$0] }) else { continue }
            if rule.word && start > 0 {
                let previous = text.character(at: start - 1)
                if previous == 95 || UnicodeScalar(previous).map(CharacterSet.alphanumerics.contains) == true {
                    continue
                }
            }
            if isManualCommand(in: text, at: start, first: rule.units[0]) { continue }
            var state = context?(start) ?? TeXLexer()
            if context == nil { state.scan(text, range: NSRange(location: 0, length: start)) }
            if state.suppressSnippets || (rule.math && !state.isMath) { continue }
            // Preserve a closing dollar and avoid nesting math starters.
            if state.isMath && !rule.math && ["$", "mk", "dm"].contains(rule.trigger) { continue }
            let replacement = NSRange(location: start, length: prefix + range.length)
            let indent = rule.template.multiline ? indentation(in: text, at: start) : ""
            return rule.template.render(range: replacement, indent: indent, visual: visual)
        }
        return nil
    }

    private static func letter(_ c: UInt16) -> Bool {
        (65...90).contains(c) || (97...122).contains(c) || c == 64
    }

    private func isManualCommand(in text: NSString, at start: Int, first: UInt16) -> Bool {
        var i = start
        if Self.letter(first) {
            while i > 0 && Self.letter(text.character(at: i - 1)) { i -= 1 }
        }
        let end = i
        while i > 0 && text.character(at: i - 1) == 92 { i -= 1 }
        guard (end - i) % 2 == 1 else { return false }
        // Protect hand-typed \pi and \cdot, but allow typing "munu"
        // without pausing after the first expansion to \mu.
        if end == start { return true }
        let previous = text.substring(with: NSRange(location: end - 1, length: start - end + 1))
        return !simpleCommands.contains(previous)
    }

    private func indentation(in text: NSString, at start: Int) -> String {
        let line = text.lineRange(for: NSRange(location: start, length: 0)).location
        var i = line
        while i < start && (text.character(at: i) == 32 || text.character(at: i) == 9) { i += 1 }
        return text.substring(with: NSRange(location: line, length: i - line))
    }
}

private struct SnippetTemplate {
    private enum Piece { case text(String), stop(Int) }
    private var pieces: [Piece] = []
    private var defaults: [Int: String] = [:]
    let multiline: Bool

    // Only dollars followed by a numeric field are consumed. Other dollars
    // stay in the text as literal inline math delimiters.
    private static let field = try! NSRegularExpression(pattern: #"\$(\{?)([0-9]+)"#)

    init(_ body: String, line: Int) throws {
        multiline = body.contains("\n")
        let text = body as NSString
        var i = 0
        var exitSeen = false
        while i < text.length {
            let rest = NSRange(location: i, length: text.length - i)
            guard let match = Self.field.firstMatch(in: body, range: rest) else {
                pieces.append(.text(text.substring(from: i)))
                break
            }
            if match.range.location > i {
                pieces.append(.text(text.substring(with: NSRange(location: i, length: match.range.location - i))))
            }
            guard let index = Int(text.substring(with: match.range(at: 2))) else {
                throw SnippetError(line, "Tab stop number is too large.")
            }
            if index == 0 {
                if exitSeen { throw SnippetError(line, "Use only one final tab stop ($0).") }
                exitSeen = true
            }
            i = NSMaxRange(match.range)
            if match.range(at: 1).length > 0 {
                if i < text.length && text.character(at: i) == 58 { // default after colon
                    i += 1
                    let start = i
                    var depth = 0
                    while i < text.length {
                        let c = text.character(at: i)
                        if c == 125 && depth == 0 { break }
                        if c == 123 { depth += 1 }
                        if c == 125 { depth -= 1 }
                        if c == 92 && i + 1 < text.length { i += 1 }
                        i += 1
                    }
                    defaults[index] = text.substring(with: NSRange(location: start, length: i - start))
                }
                guard i < text.length && text.character(at: i) == 125 else {
                    throw SnippetError(line, "Expected a closing brace for tab stop \(index).")
                }
                i += 1
            }
            pieces.append(.stop(index))
        }
    }

    func render(range: NSRange, indent: String, visual: String) -> SnippetExpansion {
        var result = ""
        var fields: [Int: [NSRange]] = [:]
        func fill(_ value: String) -> String {
            let indented = indent.isEmpty ? value : value.replacingOccurrences(of: "\n", with: "\n" + indent)
            return indented.replacingOccurrences(of: "${VISUAL}", with: visual)
        }
        for piece in pieces {
            switch piece {
            case .text(let text):
                result += fill(text)
            case .stop(let index):
                let value = defaults[index].map(fill) ?? ""
                fields[index, default: []].append(NSRange(location: result.utf16.count, length: value.utf16.count))
                result += value
            }
        }
        let exit = fields.removeValue(forKey: 0) ?? [NSRange(location: result.utf16.count, length: 0)]
        let stops = fields.keys.sorted().compactMap { fields[$0] } + [exit]
        return SnippetExpansion(range: range, text: result, stops: stops)
    }
}
