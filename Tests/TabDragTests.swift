import AppKit

@MainActor private final class Drop: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .move
    var draggingLocation = NSPoint.zero
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    var draggingPasteboard: NSPasteboard { fatalError("Reordering requires no external data") }
    var draggingSource: Any?
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

@main @MainActor
struct TabDragTests {
    static func main() {
        _ = NSApplication.shared
        let frames = [
            NSRect(x: 0, y: 0, width: 80, height: 32),
            NSRect(x: 83, y: 0, width: 180, height: 32),
            NSRect(x: 266, y: 0, width: 120, height: 32)
        ]
        for i in frames.indices {
            precondition(TabStrip.destination(from: i, at: -3, frames: frames) == 0)
            precondition(TabStrip.destination(from: i, at: frames[i].midX, frames: frames) == i)
            precondition(TabStrip.destination(from: i, at: 390, frames: frames) == 2)
        }
        precondition(TabStrip.destination(from: 0, at: 172, frames: frames) == 0)
        precondition(TabStrip.destination(from: 0, at: 174, frames: frames) == 1)
        precondition(TabStrip.destination(from: 2, at: 172, frames: frames) == 1)
        precondition(TabStrip.destination(from: 2, at: 174, frames: frames) == 2)

        let items = ["Paper", "Research Notes", "Templates"].map {
            TabInfo(name: $0, path: "/\($0)", icon: "folder", modified: false)
        }
        let strip = TabStrip(projects: true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 32),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = strip
        var result = [Int]()
        strip.move = { result = [$0, $1] }
        strip.select = { result = [$0] }
        strip.close = { result = [100 + $0] }
        strip.render(items, active: 1)
        strip.layoutSubtreeIfNeeded()
        let buttons = strip.tray.subviews.compactMap { $0 as? ToolButton }
        precondition(buttons.count == 3)
        let drag = Drop()
        drag.draggingDestinationWindow = window
        drag.draggingSource = buttons[0]
        drag.draggingLocation = strip.tray.convert(NSPoint(x: buttons[2].frame.maxX - 4, y: 16), to: nil)
        precondition(strip.draggingEntered(drag) == .move && strip.tray.subviews.count == 4)
        strip.draggingExited(drag)
        precondition(strip.tray.subviews.count == 3 && result.isEmpty)
        precondition(strip.draggingUpdated(drag) == .move && strip.prepareForDragOperation(drag))
        precondition(strip.performDragOperation(drag))
        precondition(strip.tray.subviews.count == 3 && result == [0, 2])
        drag.draggingSource = buttons[2]
        drag.draggingLocation = strip.tray.convert(NSPoint(x: 4, y: 16), to: nil)
        precondition(strip.performDragOperation(drag) && result == [2, 0])
        drag.draggingSource = NSView()
        precondition(strip.draggingEntered(drag).isEmpty && !strip.performDragOperation(drag))
        let first = buttons[0].menu!, middle = buttons[1].menu!, last = buttons[2].menu!
        precondition(!first.items[0].isEnabled && !last.items[1].isEnabled)
        middle.performActionForItem(at: 0)
        precondition(result == [1, 0])
        middle.performActionForItem(at: 1)
        precondition(result == [1, 2])
        let point = buttons[1].convert(NSPoint(x: 38, y: 10), to: nil)
        precondition(strip.hitTest(point) === buttons[1])
        let close = buttons[2].subviews.last as! ToolButton
        precondition(strip.hitTest(close.convert(NSPoint(x: 8, y: 8), to: nil)) === close)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                               clickCount: 1, pressure: 1)!
        }
        buttons[1].mouseDown(with: event(.leftMouseDown))
        buttons[1].mouseUp(with: event(.leftMouseUp))
        precondition(result == [1])
        close.performClick(nil)
        precondition(result == [102])
        // A narrow strip scrolls when the drag hovers at the right edge.
        window.setContentSize(NSSize(width: 155, height: 32))
        strip.layoutSubtreeIfNeeded()
        let initial = strip.viewport.contentView.bounds.minX
        drag.draggingSource = buttons[1]
        drag.draggingLocation = strip.convert(NSPoint(x: 154, y: 16), to: nil)
        for _ in 0..<24 {
            precondition(strip.draggingUpdated(drag) == .move)
            strip.layoutSubtreeIfNeeded()
        }
        precondition(strip.viewport.contentView.bounds.minX > initial)
        strip.draggingExited(drag)
        strip.render([items[0]], active: 0)
        precondition(strip.tray.subviews.first?.menu == nil)
        // A stale menu cannot reorder tabs after a render or a project close.
        middle.performActionForItem(at: 1)
        precondition(result == [102])

        let files = TabStrip(projects: false)
        files.move = { _, _ in fatalError("File tabs should not reorder") }
        files.render(items, active: 0)
        precondition(files.tray.subviews.allSatisfy { $0.menu == nil })
        print("Project tabs passed — movement, menu actions, selection, close and file isolation.")
    }
}
