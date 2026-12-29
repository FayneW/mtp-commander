import AppKit

/// SwiftUI can refresh the hosting view's cursor after mouseEntered. Answer AppKit's
/// cursorUpdate on the handle itself, including while its frame moves under a drag.
class HandleCursorView: NSView {
    private var area: NSTrackingArea?
    private static weak var owner: HandleCursorView?
    private var applied: NSCursor?
    private(set) var hovered = false
    private(set) var pressed = false
    var handleCursor: NSCursor { pressed ? .closedHand : .openHand }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited,
                                            .mouseMoved, .cursorUpdate],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    private func applyCursor() {
        let cursor = handleCursor
        Self.owner = self
        applied = cursor
        cursor.set()
    }

    private func releaseCursor() {
        defer { applied = nil }
        guard Self.owner === self else { return }
        Self.owner = nil
        // A neighbouring control may already have installed its own cursor.
        if NSCursor.current === applied { NSCursor.arrow.set() }
    }

    private func setHover(_ inside: Bool) {
        if hovered != inside {
            hovered = inside
            needsDisplay = true
        }
        if inside || pressed { applyCursor() } else { releaseCursor() }
    }

    override func cursorUpdate(with event: NSEvent) { setHover(true) }
    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }
    override func mouseMoved(with event: NSEvent) {
        if !hovered || Self.owner !== self || NSCursor.current !== applied { setHover(true) }
    }

    func beginPress() {
        pressed = true
        setHover(true)
    }

    func maintainPress() {
        if pressed { applyCursor() }
    }

    func endPress(at point: NSPoint) {
        pressed = false
        setHover(window?.isKeyWindow == true && visibleRect.contains(convert(point, from: nil)))
    }

    func relinquishCursor() {
        pressed = false
        setHover(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { relinquishCursor() }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// Some SwiftUI layouts deliver a move to the window without sending mouseEntered
/// to the embedded view. Use the actual hit target, including native split dividers.
@MainActor
final class WindowCursorRouter {
    private weak var previous: NSView?
    private var installed: NSCursor?

    func moved(in window: NSWindow, event: NSEvent) {
        guard event.window === window, window.attachedSheet == nil, NSApp.modalWindow == nil,
              let content = window.contentView else { return }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        let hit = content.hitTest(point)
        if previous !== hit {
            if let handle = previous as? HandleCursorView, !handle.pressed { handle.relinquishCursor() }
            if previous is NSSplitView, NSCursor.current === installed { NSCursor.arrow.set() }
            previous = nil
            installed = nil
        }
        let cursor: NSCursor
        if let handle = hit as? HandleCursorView {
            cursor = handle.handleCursor
        } else if let split = hit as? NSSplitView {
            cursor = Self.dividerCursor(vertical: split.isVertical)
        } else { return }

        if previous === hit, installed === cursor, NSCursor.current === cursor { return }
        previous = hit
        installed = cursor
        if let handle = hit as? HandleCursorView { handle.mouseMoved(with: event) }
        else { cursor.set() }
        // The hosting view can install its arrow later in this event dispatch.
        DispatchQueue.main.async { [weak self, weak hit] in
            guard let hit, self?.previous === hit, self?.installed === cursor,
                  let window = hit.window, window.isKeyWindow, window.attachedSheet == nil,
                  NSCursor.current === NSCursor.arrow else { return }
            if let handle = hit as? HandleCursorView, !handle.hovered && !handle.pressed { return }
            cursor.set()
        }
    }

    static func dividerCursor(vertical: Bool) -> NSCursor {
        #if compiler(>=6.0)
        if #available(macOS 15.0, *) { return vertical ? .columnResize : .rowResize }
        #endif
        return vertical ? .resizeLeftRight : .resizeUpDown
    }
}
