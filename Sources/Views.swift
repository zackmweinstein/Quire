import AppKit

extension NSColor {
    convenience init(hex n: Int) {
        self.init(srgbRed: CGFloat(n >> 16)/255, green: CGFloat((n >> 8) & 255)/255, blue: CGFloat(n & 255)/255, alpha: 1)
    }
}

enum Ink {
    static let paper = NSColor(hex: 0x211f1e), chrome = NSColor(hex: 0x292827)
    static let side = NSColor(hex: 0x262423), tab = NSColor(hex: 0x393532)
    static let rule = NSColor(hex: 0x403d39), text = NSColor(hex: 0xe9e1d6)
    static let subtle = NSColor(hex: 0xaea59a), faint = NSColor(hex: 0x887f76)
    static let accent = NSColor(hex: 0xeca777), sage = NSColor(hex: 0xabc6a2)
    static let rose = NSColor(hex: 0xe48f80), ocean = NSColor(hex: 0x97bfc2)
}

func label(_ text: String, _ size: CGFloat = 12, _ color: NSColor = Ink.text, _ weight: NSFont.Weight = .regular) -> NSTextField {
    let v = NSTextField(labelWithString: text)
    v.textColor = color
    v.font = .systemFont(ofSize: size, weight: weight)
    v.lineBreakMode = .byTruncatingTail
    v.maximumNumberOfLines = 1
    v.sizeToFit()
    return v
}

func symbol(_ name: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

class Block: NSView {
    override var isFlipped: Bool { true }
    var fill: NSColor { didSet { needsDisplay = true } }
    var radius: CGFloat = 0
    var bottomRule = false
    init(_ fill: NSColor = .clear, radius: CGFloat = 0, rule: Bool = false) {
        self.fill = fill
        self.radius = radius
        self.bottomRule = rule
        super.init(frame: .zero)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        if radius == 0 { bounds.fill() }
        else { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
        if bottomRule {
            Ink.rule.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
    }
}

final class DragStrip: Block {
    var moved: ((CGFloat) -> Void)?
    private var last: CGFloat = 0
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { last = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
        let x = event.locationInWindow.x
        moved?(x - last)
        last = x
    }
    override func draw(_ dirtyRect: NSRect) {
        Ink.rule.setFill()
        NSRect(x: floor(bounds.midX), y: 0, width: 1, height: bounds.height).fill()
    }
}

class ToolButton: NSButton {
    var invoke: (ToolButton) -> Void
    var shade: NSColor = .clear { didSet { needsDisplay = true } }
    var normal = Ink.subtle { didSet { updateColor() } }
    var inset: CGFloat = 0
    var radius: CGFloat = 5
    var hideHover = false
    private var hovered = false
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.5 }
    }
    init(_ icon: String? = nil, text: String = "", tip: String, size: CGFloat = 13,
         weight: NSFont.Weight = .medium, action: @escaping (ToolButton) -> Void) {
        self.invoke = action
        super.init(frame: .zero)
        clipsToBounds = true
        setButtonType(.momentaryChange)
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        font = .systemFont(ofSize: size, weight: weight)
        title = text
        image = icon.flatMap { symbol($0, size, weight) }
        imagePosition = image == nil ? .noImage : (text.isEmpty ? .imageOnly : .imageLeading)
        alignment = .center
        toolTip = tip
        setAccessibilityLabel(tip)
        lineBreakMode = .byTruncatingTail
        target = self
        self.action = #selector(runAction)
        updateColor()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func runAction() { invoke(self) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; updateColor() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateColor() }
    override func viewDidMoveToWindow() { hovered = false; updateColor() }
    func updateColor() {
        contentTintColor = normal
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        shade.setFill()
        shape.fill()
        if !hideHover && (hovered || isHighlighted) {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.13 : 0.065).setFill()
            shape.fill()
        }
        let text = title.trimmingCharacters(in:.whitespaces) as NSString
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font:font ?? NSFont.systemFont(ofSize:12), .foregroundColor:normal,.paragraphStyle:style]
        let size = text.size(withAttributes:attrs)
        let icon = image?.withSymbolConfiguration(.init(paletteColors:[normal]))
        let w = icon?.size.width ?? 0
        let step = w + (w > 0 && text.length > 0 ? 7 : 0)
        let left = alignment == .left ? 2 : max(0,floor((bounds.width - step - size.width)/2))
        if let icon {
            let pos = NSRect(x:left,y:floor(bounds.midY-icon.size.height/2),width:w,height:icon.size.height)
            icon.draw(in:pos,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        }
        if text.length > 0 {
            let r = NSRect(x:left+step,y:floor(bounds.midY-size.height/2),
                           width:max(0,bounds.width-(left+step)),height:ceil(size.height)+1)
            text.draw(in:r,withAttributes:attrs)
        }
    }
}

struct TabInfo {
    let name: String
    let path: String
    let icon: String
    let modified: Bool
}

// A drag is local to the strip. The pasteboard carries no project paths.
private final class ProjectTab: ToolButton, NSDraggingSource {
    static let dragType = NSPasteboard.PasteboardType("local.quire.texeditor.project-tab")
    private var press: NSPoint?
    var shift: ((Int) -> Void)?

    func offerMoves(index: Int, count: Int) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var actions = [NSAccessibilityCustomAction]()
        for (title, delta) in [("Move Project Left", -1), ("Move Project Right", 1)] {
            let item = menu.addItem(withTitle: title, action: #selector(step(_:)), keyEquivalent: "")
            item.target = self
            item.tag = delta
            item.isEnabled = (0..<count).contains(index + delta)
            if item.isEnabled {
                actions.append(NSAccessibilityCustomAction(name: title) { [weak self] in
                    guard let shift = self?.shift else { return false }
                    shift(delta)
                    return true
                })
            }
        }
        self.menu = menu
        setAccessibilityCustomActions(actions)
    }
    @objc private func step(_ item: NSMenuItem) { shift?(item.tag) }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        press = event.locationInWindow
        isHighlighted = true
    }
    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        isHighlighted = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            sendAction(action, to: target)
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = press else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        press = nil
        isHighlighted = false
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        let original = shade
        shade = Ink.tab
        cacheDisplay(in: bounds, to: bitmap)
        shade = original
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        let data = NSPasteboardItem()
        data.setString("move", forType: Self.dragType)
        let item = NSDraggingItem(pasteboardWriter: data)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) { alphaValue = 0.35 }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        alphaValue = 1
    }
}

final class TabStrip: Block {
    var select: ((Int) -> Void)?
    var close: ((Int) -> Void)?
    var move: ((Int, Int) -> Void)?
    let projects: Bool
    private let marker = Block(Ink.accent, radius: 1.5)
    let viewport = NSScrollView()
    let tray = Block()
    var items: [TabInfo] = []
    var active = -1
    private var activeRect = NSRect.zero
    init(projects: Bool) {
        self.projects = projects
        super.init()
        viewport.drawsBackground = false
        viewport.hasHorizontalScroller = false
        viewport.documentView = tray
        viewport.automaticallyAdjustsContentInsets = false
        addSubview(viewport)
        if projects { registerForDraggedTypes([ProjectTab.dragType]) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        viewport.frame = bounds
        tray.setFrameSize(.init(width: tray.frame.width, height: bounds.height))
        if !activeRect.isEmpty { tray.scrollToVisible(activeRect) }
    }
    func render(_ items: [TabInfo], active: Int) {
        self.items = items
        self.active = active
        tray.subviews = []
        let height: CGFloat = projects ? 32 : 37
        var left: CGFloat = 0
        activeRect = .zero
        for (index, item) in items.enumerated() {
            let on = index == active
            let font: NSFont = .systemFont(ofSize: projects ? 13 : 12, weight: on ? .medium : .regular)
            let w = min(projects ? 225 : 200, (item.name as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 70)
            let choose: (ToolButton) -> Void = { [weak self] _ in self?.select?(index) }
            let tab: ToolButton
            if projects && items.count > 1 && move != nil {
                let project = ProjectTab(tip: item.path, action: choose)
                project.offerMoves(index: index, count: items.count)
                project.shift = { [weak self, weak project] delta in
                    guard let self, let project, project.superview === self.tray,
                          self.items.indices.contains(index + delta) else { return }
                    self.move?(index, index + delta)
                }
                tab = project
            } else {
                tab = ToolButton(tip: item.path, action: choose)
            }
            tab.radius = projects ? 7 : 0
            tab.frame = NSRect(x: left, y: 0, width: w, height: height)
            tab.shade = on ? (projects ? Ink.tab : Ink.paper) : .clear
            let icon = NSImageView(image: symbol(item.icon, 13) ?? NSImage())
            icon.contentTintColor = on ? Ink.accent : Ink.faint
            icon.frame = NSRect(x: 11, y: floor((height-18)/2), width: 17, height: 18)
            let title = label(item.name, font.pointSize, on ? Ink.text : Ink.subtle, on ? .medium : .regular)
            title.frame = NSRect(x: 34, y: floor((height-title.frame.height)/2), width: w-62, height: title.frame.height)
            let box = Passthrough()
            box.frame = tab.bounds
            box.addSubview(title)
            box.addSubview(icon)
            if !projects && on {
                let line = Block(Ink.accent)
                line.frame = .init(x: 0, y: height-2, width: w, height: 2)
                box.addSubview(line)
            }
            tab.addSubview(box)
            let x = ToolButton(item.modified ? "circle.fill" : "xmark", tip: item.modified ? "Unsaved changes · Close" : "Close", size: item.modified ? 8 : 9) { [weak self] _ in self?.close?(index) }
            x.normal = item.modified ? Ink.accent : Ink.faint
            x.frame = NSRect(x: w-25, y: floor((height-19)/2), width: 19, height: 19)
            tab.addSubview(x)
            tray.addSubview(tab)
            if on { activeRect = tab.frame }
            left += w + (projects ? 3 : 1)
        }
        tray.frame = .init(x: 0, y: 0, width: left, height: height)
        needsLayout = true
    }

    // Count the other tabs whose midpoint the pointer has crossed. Excluding
    // the source yields the final array index in both directions.
    static func destination(from source: Int, at x: CGFloat, frames: [NSRect]) -> Int {
        frames.indices.filter { $0 != source && frames[$0].midX < x }.count
    }
    private func drop(_ sender: NSDraggingInfo, scrolling: Bool) -> (Int, Int)? {
        guard projects, move != nil, let source = sender.draggingSource as? ProjectTab,
              source.superview === tray else { return nil }
        let tabs = tray.subviews.compactMap { $0 as? ProjectTab }
        guard let from = tabs.firstIndex(of: source) else { return nil }
        if scrolling {
            let x = convert(sender.draggingLocation, from: nil).x
            let step: CGFloat = x < 16 ? -12 : x > bounds.width - 16 ? 12 : 0
            if step != 0 {
                let clip = viewport.contentView
                let limit = tray.frame.width - clip.bounds.width
                clip.scroll(to: NSPoint(x: max(0, min(limit, clip.bounds.minX + step)), y: 0))
                viewport.reflectScrolledClipView(clip)
            }
        }
        let x = tray.convert(sender.draggingLocation, from: nil).x
        let to = Self.destination(from: from, at: x, frames: tabs.map(\.frame))
        if from == to {
            marker.removeFromSuperview()
        } else {
            let target = tabs[to].frame
            let edge = to < from ? target.minX - 3 : target.maxX
            marker.frame = NSRect(x: max(0, edge), y: 4, width: 3, height: target.height - 8)
            if marker.superview == nil { tray.addSubview(marker) }
        }
        return (from, to)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        drop(sender, scrolling: true) == nil ? [] : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { marker.removeFromSuperview() }
    override func draggingEnded(_ sender: NSDraggingInfo) { marker.removeFromSuperview() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        drop(sender, scrolling: false) != nil
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { marker.removeFromSuperview() }
        guard let (from, to) = drop(sender, scrolling: false) else { return false }
        if from != to { move?(from, to) }
        return true
    }
}

final class Passthrough: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class TitleBar: Block {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) }
        else { window?.performDrag(with: event) }
    }
}

final class Stage: Block {
    var onLayout: (() -> Void)?
    override func layout() { super.layout(); onLayout?() }
}
