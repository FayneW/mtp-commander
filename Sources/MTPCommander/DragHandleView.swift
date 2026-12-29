import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DragHandleView: NSViewRepresentable {
    let urls: [URL]
    let deviceIds: [UInt32]?

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView()
        view.urls = urls
        view.deviceIds = deviceIds
        return view
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.urls = urls
        nsView.deviceIds = deviceIds
    }
}

final class DragHandleNSView: HandleCursorView, NSDraggingSource {
    var urls: [URL] = []
    var deviceIds: [UInt32]?
    private var startPoint: NSPoint?
    private var dragStarted = false

    override var acceptsFirstResponder: Bool {
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        (hovered || pressed ? NSColor.brand : NSColor.tertiaryLabelColor).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        let width: CGFloat = 8
        let startX = (bounds.width - width) / 2
        for index in 0..<3 {
            let y = bounds.midY + CGFloat(index - 1) * 4 - 0.5
            path.move(to: NSPoint(x: startX, y: y))
            path.line(to: NSPoint(x: startX + width, y: y))
        }
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        beginPress()
        startPoint = convert(event.locationInWindow, from: nil)
        dragStarted = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragStarted, let start = startPoint else {
            return
        }
        let current = convert(event.locationInWindow, from: nil)
        let dx = current.x - start.x
        let dy = current.y - start.y
        if dx * dx + dy * dy < 9 {
            return
        }
        dragStarted = true
        relinquishCursor() // The system drag session supplies the copy or forbidden cursor.
        beginDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        endPress(at: event.locationInWindow)
        startPoint = nil
        dragStarted = false
    }

    private func beginDrag(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let frame = NSRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16)
        let icon = dragImage()
        var items: [NSDraggingItem] = []
        if let ids = deviceIds, let data = try? JSONEncoder().encode(ids) {
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setData(data, forType: NSPasteboard.PasteboardType(UTType.deviceItems.identifier))
            let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
            draggingItem.setDraggingFrame(frame, contents: icon)
            items.append(draggingItem)
        } else {
            for url in urls {
                let pasteboardItem = NSPasteboardItem()
                pasteboardItem.setString(url.absoluteString, forType: .fileURL)
                let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
                draggingItem.setDraggingFrame(frame, contents: icon)
                items.append(draggingItem)
            }
        }
        if items.isEmpty {
            return
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    private func dragImage() -> NSImage {
        if let image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) {
            return image
        }
        return NSImage(size: NSSize(width: 16, height: 16))
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let window, window.isKeyWindow { endPress(at: window.convertPoint(fromScreen: screenPoint)) }
        startPoint = nil
        dragStarted = false
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        return true
    }
}

enum DropLoader {
    static func load(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) -> Bool {
        if let batch = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.localItems.identifier) }) {
            batch.loadDataRepresentation(forTypeIdentifier: UTType.localItems.identifier) { data, _ in
                guard let data, let urls = try? JSONDecoder().decode([URL].self, from: data),
                      urls.allSatisfy(\.isFileURL) else { return }
                DispatchQueue.main.async { completion(urls) }
            }
            return true
        }
        let sources = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !sources.isEmpty else { return false }
        let group = DispatchGroup()
        var urls: [URL] = []
        for provider in sources {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url, url.isFileURL { urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { if !urls.isEmpty { completion(urls) } }
        return true
    }
}
