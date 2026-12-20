import AppKit
import PDFKit

/// PDFKit passes most mouse events to its inner document view. Route only a
/// Command-click to the preview, leaving text selection and PDF links alone.
private final class SyncPDFView: PDFView {
    var onCommandClick: ((NSPoint) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown,
           event.modifierFlags.contains(.command) { return self }
        return hit
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event?.modifierFlags.contains(.command) == true || super.acceptsFirstMouse(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            onCommandClick?(convert(event.locationInWindow, from: nil))
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// A transient stripe on the document view, never embedded in the PDF.
private final class SyncStripe: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class PreviewPane: NSView {
    private(set) var pdfURL: URL?
    var onPickPDF: ((NSView) -> Void)?
    var onDetach: (() -> Void)?
    var onInverse: ((URL, Int, Double, Double) -> Void)?
    var detached = false { didSet { updateDockButton() } }

    private struct ReadingPosition {
        let index: Int
        let point: NSPoint
        let zoom: CGFloat?
    }
    private var positions = [URL: ReadingPosition]()
    private var requestID = 0
    private var loading = false
    private var pendingJump: (() -> Void)?
    private let pdf = SyncPDFView(frame: .zero)
    private weak var stripe: SyncStripe?
    private weak var observedClip: NSClipView?

    private static func color(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private let muted = PreviewPane.color(0xAEA59A)
    private let foreground = PreviewPane.color(0xE6DFD4)
    private let accent = PreviewPane.color(0xECA777)

    private let picker = NSButton()
    private let previous = NSButton()
    private let next = NSButton()
    private let pages = NSTextField(labelWithString: "")
    private let smaller = NSButton()
    private let larger = NSButton()
    private let percent = NSTextField(labelWithString: "")
    private let fit = NSButton()
    private let dock = NSButton()
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyDetail = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        pdf.displayMode = .singlePageContinuous
        pdf.pageBreakMargins = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        pdf.backgroundColor = Self.color(0x383634)
        pdf.autoScales = true
        pdf.onCommandClick = { [weak self] point in self?.inverse(at: point, nearest: false) }
        addSubview(pdf)

        configure(picker, "chevron.down", "Choose a PDF", #selector(pick), size: 9)
        picker.imagePosition = .imageRight
        picker.font = .systemFont(ofSize: 12, weight: .medium)
        picker.cell?.lineBreakMode = .byTruncatingMiddle
        picker.contentTintColor = foreground
        configure(previous, "chevron.up", "Previous page", #selector(back))
        configure(next, "chevron.down", "Next page", #selector(ahead))
        configure(smaller, "minus", "Zoom out", #selector(zoomOut))
        configure(larger, "plus", "Zoom in", #selector(zoomIn))
        configure(fit, "arrow.left.and.right", "Fit to width", #selector(fitWidth), size: 13)
        configure(dock, "macwindow.on.rectangle", "Detach PDF", #selector(toggleDock), size: 14)
        updateDockButton()
        for label in [pages, percent, emptyTitle, emptyDetail] {
            label.alignment = .center
            label.textColor = muted
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        pages.textColor = foreground
        emptyIcon.image = symbol("doc.text", size: 33)
        emptyIcon.contentTintColor = accent
        addSubview(emptyIcon)
        emptyTitle.font = .systemFont(ofSize: 15, weight: .medium)
        emptyTitle.textColor = foreground
        emptyDetail.font = .systemFont(ofSize: 12)

        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(updateReadout),
                                                   name: name, object: pdf)
        }
        show(nil)
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    private func configure(_ button: NSButton, _ icon: String, _ title: String,
                           _ action: Selector, size: CGFloat = 12) {
        button.title = ""
        button.image = symbol(icon, size: size)
        button.imagePosition = .imageOnly
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.contentTintColor = foreground
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.target = self
        button.action = action
        addSubview(button)
    }

    private func updateDockButton() {
        dock.image = symbol(detached ? "rectangle.split.2x1" : "macwindow.on.rectangle", size: 14)
        dock.toolTip = detached ? "Dock PDF beside editor" : "Detach PDF"
        dock.setAccessibilityLabel(dock.toolTip)
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.color(0x292827).setFill()
        bounds.fill()
        Self.color(0x403D39).setFill()
        NSRect(x: 0, y: bounds.height - 38, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = max(0, bounds.height - 38)
        pdf.frame = NSRect(x: 0, y: 0, width: w, height: h)

        // Collapse secondary readouts first as the editor divider moves.
        var right = w - 8
        func place(_ view: NSView, width: CGFloat = 25, visible: Bool = true) {
            view.isHidden = !visible
            guard visible else { return }
            right -= width
            let height: CGFloat = view is NSTextField ? 16 : 26
            view.frame = NSRect(x: right, y: h + 19 - height / 2, width: width, height: height)
        }
        place(dock, width: 28)
        let hasPDF = pdf.document != nil
        right -= 10
        place(fit, visible: hasPDF && w >= 340)
        place(larger, visible: hasPDF && w >= 260)
        place(percent, width: 42, visible: hasPDF && w >= 450)
        place(smaller, visible: hasPDF && w >= 260)
        right -= 10
        place(next, visible: hasPDF && w >= 230)
        place(pages, width: max(39, ceil(pages.intrinsicContentSize.width) + 4), visible: hasPDF && w >= 185)
        place(previous, visible: hasPDF && w >= 230)
        picker.frame = NSRect(x: 7, y: h + 6, width: max(0, min(right - 16, picker.intrinsicContentSize.width + 8)), height: 26)

        let middle = floor(h / 2)
        emptyIcon.frame = NSRect(x: floor(w / 2) - 23, y: middle + 6, width: 46, height: 46)
        emptyTitle.frame = NSRect(x: 8, y: middle - 24, width: max(0, w - 16), height: 21)
        emptyDetail.frame = NSRect(x: 8, y: middle - 45, width: max(0, w - 16), height: 18)
    }

    // In continuous mode PDFKit sometimes calls the thin sliver at the top
    // "current". Use the same midpoint for page controls and reverse search.
    private var centerPage: PDFPage? {
        pdf.page(for: NSPoint(x:pdf.bounds.midX, y:pdf.bounds.midY), nearest:true) ?? pdf.currentPage
    }
    private func watchScrolling() {
        if let old = observedClip {
            NotificationCenter.default.removeObserver(self,name:NSView.boundsDidChangeNotification,object:old)
        }
        guard let clip = pdf.documentView?.enclosingScrollView?.contentView else { return }
        observedClip = clip
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(updateReadout),name:NSView.boundsDidChangeNotification,object:clip)
    }
    @objc private func updateReadout() {
        guard let document = pdf.document, let page = centerPage else { return }
        let index = document.index(for: page)
        guard index < document.pageCount else { return }
        let counter = "\(index + 1) / \(document.pageCount)"
        let zoom = "\(Int((pdf.scaleFactor * 100).rounded()))%"
        if counter != pages.stringValue || zoom != percent.stringValue { needsLayout = true }
        pages.stringValue = counter
        percent.stringValue = zoom
        previous.isEnabled = index > 0
        next.isEnabled = index + 1 < document.pageCount
        smaller.isEnabled = pdf.canZoomOut
        larger.isEnabled = pdf.canZoomIn
        fit.contentTintColor = pdf.autoScales ? accent : foreground
    }

    @objc private func pick() { onPickPDF?(picker) }
    @objc private func toggleDock() { onDetach?() }
    private func movePage(_ delta: Int) {
        guard let doc = pdf.document, let page = centerPage else { return }
        let index = doc.index(for: page)
        guard index < doc.pageCount, (0..<doc.pageCount).contains(index+delta),
              let target = doc.page(at:index+delta) else { return }
        pdf.go(to: target)
        updateReadout()
    }
    @objc private func back() { movePage(-1) }
    @objc private func ahead() { movePage(1) }
    @objc private func zoomIn() { pdf.zoomIn(nil) }
    @objc private func zoomOut() { pdf.zoomOut(nil) }
    @objc private func fitWidth() { pdf.autoScales = true; updateReadout() }

    private func rememberPosition() {
        guard let url = pdfURL, let document = pdf.document,
              let destination = pdf.currentDestination, let page = destination.page else { return }
        positions[url] = ReadingPosition(index: document.index(for: page), point: destination.point,
                                         zoom: pdf.autoScales ? nil : pdf.scaleFactor)
    }

    private func placeholder(_ title: String, _ detail: String) {
        pdf.document = nil
        pdf.isHidden = true
        emptyTitle.stringValue = title
        emptyDetail.stringValue = detail
        emptyIcon.isHidden = false
        emptyTitle.isHidden = false
        emptyDetail.isHidden = false
        needsLayout = true
    }

    func show(_ url: URL?, forceReload: Bool = false) {
        let sameFile = url == pdfURL
        guard !sameFile || forceReload || (!loading && pdf.document == nil) else { return }
        if !sameFile {
            rememberPosition()
            pendingJump = nil
        }
        pdfURL = url
        requestID &+= 1
        let request = requestID
        loading = url != nil
        picker.title = url?.lastPathComponent ?? "PDF preview"
        picker.setAccessibilityLabel("Choose PDF, \(picker.title)")
        picker.toolTip = url?.path ?? "Choose a PDF"
        needsLayout = true
        guard let url else {
            placeholder("No PDF yet", "Build a document or choose a PDF above.")
            return
        }
        if !sameFile || pdf.document == nil { placeholder("Opening PDF…", url.lastPathComponent) }

        // A TeX run may truncate its output in place. Keep an immutable copy of
        // the previous build for PDFKit's lazy rendering until the next is ready.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = try? Data(contentsOf: url)
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.requestID else { return }
                self.loading = false
                guard let data, let document = PDFDocument(data: data), document.pageCount > 0 else {
                    self.pendingJump = nil
                    self.rememberPosition()
                    if data == nil {
                        self.placeholder("PDF unavailable", "Build the document or choose another PDF.")
                    } else {
                        self.placeholder("Couldn’t open PDF", "The file may be locked or incomplete.")
                    }
                    return
                }
                self.install(document, for: url)
            }
        }
    }

    private func install(_ document: PDFDocument, for url: URL) {
        rememberPosition()
        stripe?.removeFromSuperview()
        emptyTitle.isHidden = true
        emptyDetail.isHidden = true
        emptyIcon.isHidden = true
        pdf.isHidden = false
        layoutSubtreeIfNeeded()
        pdf.document = document
        watchScrolling()
        let last = positions[url]
        pdf.autoScales = last?.zoom == nil
        if let scale = last?.zoom { pdf.scaleFactor = scale }
        if let last, let page = document.page(at: min(last.index, document.pageCount - 1)) {
            pdf.go(to: PDFDestination(page: page, at: last.point))
        }
        updateReadout()
        let jump = pendingJump
        pendingJump = nil
        jump?()
    }

    func reveal(page number: Int, x: Double, y: Double) {
        if loading {
            pendingJump = { [weak self] in self?.reveal(page: number, x: x, y: y) }
            return
        }
        guard let doc = pdf.document, number >= 1, number <= doc.pageCount,
              let page = doc.page(at: number - 1), x.isFinite, y.isFinite else { return }
        let box = page.bounds(for: .mediaBox)
        let point = NSPoint(x: box.minX + x, y: box.maxY - y)
        updateReadout()
        guard let canvas = pdf.documentView else { return }
        let location = canvas.convert(pdf.convert(point, from: page), from: pdf)
        let size = canvas.visibleRect.size
        canvas.scrollToVisible(NSRect(x: location.x - size.width / 2, y: location.y - size.height / 2,
                                      width: size.width, height: size.height))
        let line = NSRect(x: box.minX + 6, y: point.y - 4, width: box.width - 12, height: 15)
        let stripeFrame = canvas.convert(pdf.convert(line, from: page), from: pdf)
        stripe?.removeFromSuperview()
        let highlight = SyncStripe(frame: stripeFrame)
        highlight.wantsLayer = true
        highlight.layer?.backgroundColor = Self.color(0xF79840).withAlphaComponent(0.32).cgColor
        highlight.layer?.cornerRadius = 3
        canvas.addSubview(highlight)
        stripe = highlight
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) { [weak highlight] in
            guard let highlight else { return }
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.35
                highlight.animator().alphaValue = 0
            } completionHandler: { highlight.removeFromSuperview() }
        }
    }

    func inverseAtCenter() {
        if loading {
            pendingJump = { [weak self] in self?.inverseAtCenter() }
            return
        }
        inverse(at: NSPoint(x: pdf.bounds.midX, y: pdf.bounds.midY), nearest: true)
    }

    private func inverse(at point: NSPoint, nearest: Bool) {
        guard let url = pdfURL, let doc = pdf.document,
              let page = pdf.page(for: point, nearest: nearest) else { return }
        let index = doc.index(for: page)
        guard index < doc.pageCount else { return }
        let value = pdf.convert(point, to: page), box = page.bounds(for: .mediaBox)
        let x = max(0, min(value.x - box.minX, box.width))
        let y = max(0, min(box.maxY - value.y, box.height))
        onInverse?(url, index + 1, x, y)
    }
}
