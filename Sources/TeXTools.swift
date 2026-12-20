import Foundation

struct BuildResult {
    let success: Bool
    let log: String
    let pdf: URL
}

/// SyncTeX uses one-based positions and PDF points measured from the top left.
struct TeXPoint { let page: Int; let x: Double; let y: Double }
struct TeXSource { let file: URL; let line: Int; let column: Int }

private struct TeXError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class BuildTask {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        guard let process, process.isRunning else { return }
        // latexmk launches the engine and bibliography tools as children.
        let pid = process.processIdentifier
        if pid > 1, getpgid(pid) == pid {
            kill(-pid, SIGTERM)
        } else {
            process.terminate()
        }
    }

    fileprivate func start(_ command: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { throw TeXError("Compilation stopped.") }
        try command.run()
        process = command
    }

    fileprivate func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        process = nil
        if cancelled { throw TeXError("Compilation stopped.") }
    }
}

enum TeXTools {
    private static let fm = FileManager.default
    private static let queue = DispatchQueue.global(qos: .userInitiated)
    private static let toolPaths = [
        "/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin",
        "/usr/bin", "/bin", "/usr/sbin", "/sbin"
    ]
    private static func isTeX(_ url: URL) -> Bool {
        ["tex", "ltx"].contains(url.pathExtension.lowercased())
    }

    private static func prefix(_ url: URL, bytes: Int = 32_768) -> String {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: bytes) else { return "" }
        return String(decoding: data.dropFirst(data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0), as: UTF8.self)
    }

    private static func directive(_ key: String, in source: String) -> String? {
        let pattern = #"(?im)^[\t ]*%[\t ]*!\s*tex[\t ]+"# + key + #"[\t ]*=[\t ]*(.+?)\s*$"#
        let head = String(source.prefix(8192))
        guard let match = try? NSRegularExpression(pattern: pattern)
            .firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
              let value = Range(match.range(at: 1), in: head) else { return nil }
        return head[value].trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
    }

    private static func isDocument(_ source: String) -> Bool {
        source.range(of: #"(?m)^[\t ]*\\(?:documentclass|documentstyle)\b"#, options: .regularExpression) != nil
    }

    private static func inputPattern(for file: URL, in folder: URL) -> NSRegularExpression? {
        let path = file.pathComponents.dropFirst(folder.pathComponents.count).joined(separator: "/")
        let base = NSRegularExpression.escapedPattern(for: (path as NSString).deletingPathExtension)
        let ext = NSRegularExpression.escapedPattern(for: file.pathExtension)
        let pattern = #"(?m)^[^%\r\n]*\\(?:input|include|subfile|bibliography|addbibresource)\s*(?:\[[^\]]*\])?\s*\{(?:[^{}]*,)?\s*(?:\./)?"# +
            base + #"(?:\."# + ext + #")?\s*[,}]"#
        return try? NSRegularExpression(pattern: pattern)
    }

    // Look only in the file's directory and its ancestors inside the project.
    // This keeps opening a chapter cheap even in projects with large figure trees.
    static func root(for file: URL, in directory: URL) -> URL? {
        let folder = directory.standardizedFileURL
        let source = file.standardizedFileURL
        let projectPath = folder.resolvingSymlinksInPath().pathComponents
        func insideProject(_ url: URL) -> Bool {
            url.resolvingSymlinksInPath().pathComponents.starts(with: projectPath)
        }
        guard insideProject(source) else { return nil }
        if isTeX(source) || source.pathExtension.lowercased() == "bib" {
            let text = prefix(source)
            if let name = directive("root", in: text) {
                var target = URL(fileURLWithPath: name, relativeTo: source.deletingLastPathComponent())
                    .absoluteURL.standardizedFileURL
                if target.pathExtension.isEmpty { target.appendPathExtension("tex") }
                if isTeX(target), insideProject(target), fm.isReadableFile(atPath: target.path) {
                    return target
                }
            }
            if isTeX(source), isDocument(text) { return source }
        }

        var cursor = source.deletingLastPathComponent()
        var fallback: (score: Int, url: URL)?
        let names = ["main.tex", folder.lastPathComponent.lowercased() + ".tex"]
        func score(_ url: URL) -> Int { names.firstIndex(of: url.lastPathComponent.lowercased()) ?? 2 }
        while insideProject(cursor) {
            // Directory enumeration can resolve e.g. /var to /private/var. Preserve
            // the project's original URL spelling for the app's document identity.
            let files = (try? fm.contentsOfDirectory(atPath: cursor.path)) ?? []
            let candidates = files.filter { !$0.hasPrefix(".") }
                .map { cursor.appendingPathComponent($0, isDirectory: false) }
                .filter { isTeX($0) && $0.path != source.path }
                .sorted { a, b in
                    if score(a) != score(b) { return score(a) < score(b) }
                    return a.lastPathComponent < b.lastPathComponent
                }
            let pattern = inputPattern(for: source, in: cursor)
            for candidate in candidates.prefix(100) where insideProject(candidate) {
                let text = prefix(candidate)
                guard isDocument(text) else { continue }
                // Prefer the root which explicitly mentions this input or bibliography.
                if pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                    return candidate
                }
                if score(candidate) < (fallback?.score ?? Int.max) { fallback = (score(candidate), candidate) }
            }
            if cursor.pathComponents.count <= folder.pathComponents.count { break }
            cursor.deleteLastPathComponent()
        }
        return fallback?.url ?? (isTeX(source) ? source : nil)
    }

    static func pdf(for root: URL) -> URL { root.deletingPathExtension().appendingPathExtension("pdf") }

    private static func hasMap(_ pdf: URL) -> Bool {
        let base = pdf.deletingPathExtension()
        return ["synctex.gz", "synctex"].contains { fm.isReadableFile(atPath: base.appendingPathExtension($0).path) }
    }

    /// Drain both output streams before waiting. Long TeX logs can fill a pipe.
    private static func run(_ name: String, _ arguments: [String], in folder: URL,
                            task: BuildTask = BuildTask()) throws -> (ok: Bool, log: String) {
        guard let binary = toolPaths.map({ $0 + "/" + name }).first(where: fm.isExecutableFile(atPath:)) else {
            throw TeXError("Couldn’t find \(name). Install it with MacTeX or TeX Live and try again.")
        }
        let command = Process()
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = toolPaths.joined(separator: ":")
        env["SYNCTEX_VIEWER"] = nil
        env["SYNCTEX_EDITOR"] = nil
        env["LC_ALL"] = nil
        env["LC_NUMERIC"] = "C"
        command.executableURL = URL(fileURLWithPath: binary)
        command.currentDirectoryURL = folder
        command.arguments = arguments
        command.environment = env
        command.standardInput = FileHandle.nullDevice
        let output = Pipe()
        command.standardOutput = output
        command.standardError = output
        try task.start(command)
        var log = Data()
        var truncated = false
        while true {
            let data = output.fileHandleForReading.availableData
            if data.isEmpty { break }
            log.append(data)
            if log.count > 1_048_576 {
                log.removeFirst(log.count - 786_432)
                truncated = true
            }
        }
        command.waitUntilExit()
        try task.finish()
        return (command.terminationStatus == 0,
                (truncated ? "(Earlier output omitted)\n" : "") + String(decoding: log, as: UTF8.self))
    }

    @discardableResult
    static func compile(root: URL, completion: @escaping (BuildResult) -> Void) -> BuildTask {
        let task = BuildTask()
        queue.async {
            let output = pdf(for: root)
            let result: BuildResult
            do {
                let name = root.lastPathComponent
                guard isTeX(root), fm.isReadableFile(atPath: root.path) else {
                    throw TeXError("Couldn’t read \(name). Check the project’s main TeX file.")
                }
                // latexmk quotes names when it launches TeX. Reject shell substitutions
                // and ambiguous option names before they reach its command templates.
                guard !name.hasPrefix("-"), !name.hasPrefix("&"),
                      name.rangeOfCharacter(from: CharacterSet(charactersIn: "$%\\~\"\u{60}\r\n\t")) == nil else {
                    throw TeXError("Rename \(name) to a simple TeX filename. Spaces are fine.")
                }
                let program = directive("(?:TS-)?program", in: prefix(root, bytes: 8192))?.lowercased()
                let engine = ["lualatex": "-pdflua", "xelatex": "-pdfxe"][program ?? ""] ?? "-pdf"
                var args = ["-norc", engine, "-synctex=1", "-file-line-error", "-interaction=nonstopmode",
                            "-halt-on-error", "-no-shell-escape"]
                // An existing PDF may be up to date in latexmk but lack a SyncTeX map.
                if !hasMap(output) { args.append("-g") }
                args.append(name)
                let (ok, log) = try run("latexmk", args, in: root.deletingLastPathComponent(), task: task)
                let missing = ok && !fm.isReadableFile(atPath: output.path)
                result = BuildResult(success: ok && !missing,
                                     log: missing ? log + "\nNo PDF was produced. Check that the document has content." : log,
                                     pdf: output)
            } catch {
                result = BuildResult(success: false, log: error.localizedDescription, pdf: output)
            }
            DispatchQueue.main.async { completion(result) }
        }
        return task
    }

    private static func sync<Value>(pdf: URL, arguments: [String], error: String,
                                    parse: @escaping ([String: String]) -> Value?,
                                    completion: @escaping (Result<Value, Error>) -> Void) {
        queue.async {
            let result = Result<Value, Error> {
                guard fm.isReadableFile(atPath: pdf.path), hasMap(pdf) else {
                    throw TeXError("No SyncTeX data for \(pdf.lastPathComponent). Compile the project first.")
                }
                let (ok, output) = try run("synctex", arguments, in: pdf.deletingLastPathComponent())
                guard ok else { throw TeXError(error) }
                // The command can return several matches. Preserve each record's
                // fields together, in the order SyncTeX ranks them.
                var fields = [String: String]()
                for line in output.split(whereSeparator: \.isNewline) {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = String(line[..<colon])
                    if key == "Output" {
                        if let value = parse(fields) { return value }
                        fields.removeAll(keepingCapacity: true)
                    }
                    fields[key] = String(line[line.index(after: colon)...])
                }
                guard let value = parse(fields) else { throw TeXError(error) }
                return value
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func forward(file: URL, line: Int, column: Int, pdf: URL,
                        completion: @escaping (Result<TeXPoint, Error>) -> Void) {
        let args = ["view", "-i", "\(max(1, line)):\(max(1, column)):\(file.path)", "-o", pdf.path]
        sync(pdf: pdf, arguments: args, error: "No typeset location for this line. Try a nearby line or recompile.",
             parse: { fields in
            guard let page = Int(fields["Page"] ?? ""), page >= 1,
                  let x = Double(fields["x"] ?? ""), let y = Double(fields["y"] ?? ""),
                  x.isFinite, y.isFinite else { return nil }
            return TeXPoint(page: page, x: x, y: y)
        }, completion: completion)
    }

    static func inverse(pdf: URL, page: Int, x: Double, y: Double,
                        completion: @escaping (Result<TeXSource, Error>) -> Void) {
        let args = ["edit", "-o", "\(max(1, page)):\(x):\(y):\(pdf.path)"]
        sync(pdf: pdf, arguments: args, error: "No source found here. Try a point on the text or recompile.",
             parse: { fields in
            guard let path = fields["Input"], !path.isEmpty,
                  let line = Int(fields["Line"] ?? ""), line > 0 else { return nil }
            let url = URL(fileURLWithPath: path, relativeTo: pdf.deletingLastPathComponent()).absoluteURL.standardizedFileURL
            guard fm.isReadableFile(atPath: url.path) else { return nil }
            let column = max(1, Int(fields["Column"] ?? "") ?? 1)
            return TeXSource(file: url, line: line, column: column)
        }, completion: completion)
    }
}
