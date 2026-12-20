import Foundation

/// Shared, non-executing scanner for citation suggestions and syntax colors.
/// TextKit ranges use UTF-16. Values may contain nested groups, quoted strings,
/// commas, equals signs and even strings that look like field names.
enum BibTeX {
    struct Entry: Sendable, Equatable {
        let key, title, author, year: String
    }

    struct Token: Sendable, Equatable {
        enum Kind { case type, field }
        let range: NSRange
        let kind: Kind
    }

    static func entries(in source: String) -> [Entry] {
        var scanner = Scanner(source, metadata: true)
        scanner.scan()
        return scanner.entries
    }

    static func tokens(in source: String) -> [Token] {
        var scanner = Scanner(source, metadata: false)
        scanner.scan()
        return scanner.tokens
    }

    private struct Scanner {
        let text: [UInt16]
        let metadata: Bool
        var offset = 0
        var entries: [Entry] = []
        var tokens: [Token] = []

        init(_ source: String, metadata: Bool) {
            text = Array(source.utf16)
            self.metadata = metadata
        }

        var current: UInt16 { offset < text.count ? text[offset] : 0 }
        var atEnd: Bool { offset >= text.count }

        func string(_ start: Int, _ end: Int) -> String {
            String(decoding: text[start..<end], as: UTF16.self)
        }

        mutating func skipSpace() {
            while !atEnd {
                if current == 37 { // % outside a value
                    while !atEnd && current != 10 && current != 13 { offset += 1 }
                } else if current <= 32 {
                    offset += 1
                } else { break }
            }
        }

        mutating func name() {
            while !atEnd {
                switch current {
                case 65...90, 97...122, 48...57, 45, 95, 46, 58: offset += 1
                default: return
                }
            }
        }

        mutating func scan() {
            while !atEnd {
                skipSpace()
                guard current == 64 else { if !atEnd { offset += 1 }; continue } // @
                let start = offset
                offset += 1
                name()
                let end = offset
                guard end > start + 1 else { continue }
                skipSpace()
                guard current == 123 || current == 40 else { continue } // { or (
                if !metadata {
                    tokens.append(Token(range: NSRange(location: start, length: end - start), kind: .type))
                }
                switch string(start + 1, end).lowercased() {
                case "comment", "preamble", "string":
                    _ = delimited()
                default:
                    entry()
                }
            }
        }

        mutating func entry() {
            let close: UInt16 = current == 40 ? 41 : 125
            offset += 1
            skipSpace()
            let keyStart = offset
            while !atEnd && current > 32 && current != 44 && current != close { offset += 1 }
            let keyEnd = offset
            var title = "", author = "", year = "", date = ""
            while !atEnd {
                skipSpace()
                if atEnd || current == 64 { break }
                if current == close { offset += 1; break }
                if current == 44 { offset += 1; continue }
                let start = offset
                name()
                let end = offset
                guard end > start else { offset += 1; continue }
                skipSpace()
                guard current == 61 else { continue } // =
                if !metadata {
                    tokens.append(Token(range: NSRange(location: start, length: end - start), kind: .field))
                }
                offset += 1
                let field = metadata ? string(start, end).lowercased() : ""
                let capture = field == "title" || field == "author" || field == "year" || field == "date"
                var value = ""
                repeat {
                    skipSpace()
                    let range: Range<Int>
                    if current == 123 || current == 34 {
                        range = delimited()
                    } else {
                        let begin = offset
                        while current > 32 && current != close && current != 44 &&
                                current != 35 && current != 37 && current != 64 { offset += 1 }
                        range = begin..<offset
                    }
                    if capture { value += string(range.lowerBound, range.upperBound) }
                    skipSpace()
                    guard current == 35 else { break } // # concatenation
                    offset += 1
                } while !atEnd
                if capture {
                    // Strip case-protection braces and normalize wrapped lines for a single preview row.
                    let plain = value.filter { $0 != "{" && $0 != "}" }
                        .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                    switch field {
                    case "title": title = plain
                    case "author": author = plain
                    case "year": year = plain
                    case "date": date = plain
                    default: break
                    }
                }
            }
            if metadata && keyEnd > keyStart {
                if year.isEmpty && date.prefix(4).count == 4 && date.prefix(4).allSatisfy({ $0.isNumber }) {
                    year = String(date.prefix(4))
                }
                entries.append(Entry(key: string(keyStart, keyEnd), title: title, author: author, year: year))
            }
        }

        /// Consume a braced, parenthesized or quoted span, returning its inner range.
        /// Quoted values can have literal quotes protected by nested braces.
        mutating func delimited() -> Range<Int> {
            let open = current
            let close: UInt16 = open == 123 ? 125 : (open == 40 ? 41 : 34)
            offset += 1
            let start = offset
            var depth = 0
            while !atEnd {
                let c = current
                offset += 1
                if c == 92 && !atEnd { offset += 1; continue }
                if c == close && depth == 0 { return start..<(offset - 1) }
                if c == 123 || (open == 40 && c == 40) { depth += 1 }
                if depth > 0 && (c == 125 || (open == 40 && c == 41)) { depth -= 1 }
            }
            return start..<offset
        }
    }
}
