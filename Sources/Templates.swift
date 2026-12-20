import AppKit

extension Quire {
    var templatesURL: URL {
        home.appendingPathComponent("Templates", isDirectory: true).local
    }
    var editingTemplates: Bool { active?.isTemplates == true }

    // Never compile anything in this directory, even when opened through a
    // parent folder or selected as the main file in an ordinary project.
    func inTemplates(_ url: URL) -> Bool {
        url.local.isInside(templatesURL)
    }

    func availableTemplates() throws -> [URL] {
        let folder = templatesURL
        let bundled = ["Note.tex", "APS.tex"]
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in bundled {
            let dest = folder.appendingPathComponent(name)
            if !dest.exists {
                try fs.copyItem(at: resourceDir.appendingPathComponent(name), to: dest)
            }
        }
        let files = try fs.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                               options: [.skipsHiddenFiles])
        return files.filter { url in
            guard url.ext == "tex",
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return info.isRegularFile == true && info.isSymbolicLink != true
        }.map(\.local).sorted { left, right in
            let a = bundled.firstIndex(of: left.lastPathComponent) ?? bundled.count
            let b = bundled.firstIndex(of: right.lastPathComponent) ?? bundled.count
            if a != b { return a < b }
            return left.lastPathComponent.localizedStandardCompare(right.lastPathComponent) == .orderedAscending
        }
    }

    func templateText(_ url: URL) throws -> String {
        guard url.ext == "tex", url.local.deletingLastPathComponent().path == templatesURL.path else {
            throw QuireError("Choose a .tex file from Templates.")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    @discardableResult
    func createTemplate(named name: String, copying source: URL? = nil) throws -> URL {
        var stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.lowercased().hasSuffix(".tex") {
            stem = String(stem.dropLast(4)).trimmingCharacters(in: .whitespaces)
        }
        guard !stem.isEmpty, !stem.hasPrefix("."), !stem.hasSuffix("."),
              !stem.contains("/"), !stem.contains("\\"), !stem.contains(":"),
              stem.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw QuireError("Enter a template name without folders, for example “Lecture notes”.")
        }
        let target = templatesURL.appendingPathComponent(stem + ".tex")
        let choices = try availableTemplates()
        if target.exists || choices.contains(where: { $0.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame }) {
            throw QuireError("A template named “\(stem)” already exists. Choose a different name.")
        }
        let text = try source.map { try templateText($0) } ?? ""
        try Data(text.utf8).write(to: target, options: .withoutOverwriting)
        return target
    }

    // A normal editor tab in a separate project preserves each paper's
    // current file, undo stack, layout and main document.
    func showTemplates(_ choice: URL? = nil) {
        do {
            let templates = try availableTemplates()
            let p = projects.first(where: { $0.isTemplates }) ?? Project(templatesURL, isTemplates: true)
            let selected = choice?.local ?? p.current?.url
            guard let url = templates.first(where: { $0.path == selected?.path }) ?? templates.first else {
                throw QuireError("No readable templates were found.")
            }
            let file = try buffer(url, in: p)
            if !projects.contains(where: { $0 === p }) { projects.append(p) }
            active = p
            syncID += 1
            chooseFile(file)
            mainWindow.makeKeyAndOrderFront(nil)
        } catch { alert("Couldn’t open Templates", error.localizedDescription) }
    }

    func templatePicker(_ templates: [URL], selected: URL? = nil) -> NSPopUpButton {
        let picker = NSPopUpButton()
        picker.autoenablesItems = false
        picker.addItem(withTitle: "Blank file")
        for url in templates {
            let name = url.deletingPathExtension().lastPathComponent
            let display = name.caseInsensitiveCompare("Blank file") == .orderedSame ? url.lastPathComponent : name
            let item = NSMenuItem(title: display, action: nil, keyEquivalent: "")
            item.representedObject = url
            picker.menu?.addItem(item)
            if url.path == selected?.path { picker.select(item) }
        }
        picker.cell?.lineBreakMode = .byTruncatingTail
        return picker
    }

    func confirmTemplateSource(_ url: URL?) -> Bool {
        guard let url, let f = projects.flatMap(\.files).first(where: { $0.url.path == url.path }), f.dirty else {
            return true
        }
        let action = ask("Save changes to “\(url.lastPathComponent)”?",
                         "The new file will start with the saved version of this template.",
                         ["Save and Use", "Cancel", "Use Last Saved"])
        return action == 2 || (action == 0 && write(f))
    }

    func newTemplate(basedOn source: URL? = nil) {
        do {
            let choices = try availableTemplates()
            let panel = NSAlert()
            panel.messageText = "New Template"
            panel.informativeText = "Save with ⌘S. Your template will appear under New Document."
            let fields = NSView(frame: NSRect(x: 0, y: 0, width: 314, height: 74))
            let name = NSTextField(frame: NSRect(x: 90, y: 42, width: 220, height: 24))
            name.placeholderString = "Lecture notes"
            if let source { name.stringValue = source.deletingPathExtension().lastPathComponent + " copy" }
            let picker = templatePicker(choices, selected: source)
            picker.frame = NSRect(x: 87, y: 5, width: 226, height: 26)
            for (title, y) in [("Name", 45), ("Start with", 10)] {
                let label = NSTextField(labelWithString: title)
                label.frame = NSRect(x: 0, y: y, width: 85, height: 18)
                fields.addSubview(label)
            }
            fields.addSubview(name)
            fields.addSubview(picker)
            panel.accessoryView = fields
            panel.addButton(withTitle: "Create")
            panel.addButton(withTitle: "Cancel")
            panel.window.initialFirstResponder = name
            while panel.runModal() == .alertFirstButtonReturn {
                let from = picker.selectedItem?.representedObject as? URL
                guard confirmTemplateSource(from) else { return }
                do {
                    let url = try createTemplate(named: name.stringValue, copying: from)
                    showTemplates(url)
                    return
                } catch {
                    panel.informativeText = error.localizedDescription
                    name.selectText(nil)
                }
            }
        } catch { alert("Couldn’t load templates", error.localizedDescription) }
    }
}
