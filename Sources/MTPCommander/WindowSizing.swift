import AppKit
import Combine
import SwiftUI

/// Maximize within this desktop, keeping the menu bar and Dock accessible.
@MainActor
final class WindowSizing: ObservableObject {
    @Published private(set) var maximized = false
    @Published private(set) var fullScreen = false
    private weak var window: NSWindow?
    private var previous: NSRect?
    private var observations = Set<AnyCancellable>()

    func attach(to window: NSWindow?) {
        guard self.window !== window else { return }
        observations.removeAll()
        self.window = window
        previous = UserDefaults.standard.string(forKey: "window.beforeMaximize").map(NSRectFromString)
        guard let window else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &observations)
        }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    private func refresh() {
        guard let window, let screen = window.screen else { return }
        let full = window.styleMask.contains(.fullScreen)
        let filled = !full && Self.fills(window.frame, screen.visibleFrame)
        if fullScreen != full { fullScreen = full }
        if maximized != filled { maximized = filled }
    }

    func toggle() {
        guard let window, let bounds = window.screen?.visibleFrame,
              !window.styleMask.contains(.fullScreen), window.attachedSheet == nil else { return }
        if Self.fills(window.frame, bounds) {
            window.setFrame(Self.restore(previous, in: bounds, minimum: window.minSize), display: true)
            previous = nil
            UserDefaults.standard.removeObject(forKey: "window.beforeMaximize")
        } else {
            previous = window.frame
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: "window.beforeMaximize")
            window.setFrame(bounds, display: true)
        }
        refresh()
    }

    nonisolated static func fills(_ rect: NSRect, _ bounds: NSRect) -> Bool {
        abs(rect.minX - bounds.minX) <= 1 && abs(rect.maxX - bounds.maxX) <= 1 &&
        abs(rect.minY - bounds.minY) <= 1 && abs(rect.maxY - bounds.maxY) <= 1
    }

    nonisolated static func restore(_ saved: NSRect?, in bounds: NSRect, minimum: NSSize) -> NSRect {
        if let saved, saved.intersects(bounds) {
            let width = min(bounds.width, max(minimum.width, saved.width))
            let height = min(bounds.height, max(minimum.height, saved.height))
            let rect = NSRect(x: min(max(bounds.minX, saved.minX), bounds.maxX - width),
                              y: min(max(bounds.minY, saved.minY), bounds.maxY - height),
                              width: width, height: height)
            if !fills(rect, bounds) { return rect }
        }
        // The window may have reopened maximized or moved to another display.
        let width = min(bounds.width, max(minimum.width, min(1220, bounds.width * 0.85)))
        let height = min(bounds.height, max(minimum.height, min(742, bounds.height * 0.85)))
        return NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height).integral
    }
}

/// Handle only the title and its empty space. All toolbar controls retain their own clicks.
struct WindowTitleArea: NSViewRepresentable {
    let sizing: WindowSizing

    func makeNSView(context: Context) -> TitleView {
        let view = TitleView()
        view.sizing = sizing
        return view
    }
    func updateNSView(_ nsView: TitleView, context: Context) {}

    final class TitleView: NSView {
        weak var sizing: WindowSizing?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sizing?.attach(to: window)
        }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { sizing?.toggle() }
            else { window?.performDrag(with: event) }
        }
    }
}

/// Give each native split a stable identity across changes of layout and window.
struct SplitPosition: NSViewRepresentable {
    let name: String
    init(_ name: String) { self.name = "commander." + name }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.name = name
        view.attach()
    }

    final class Anchor: NSView {
        var name = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            guard window != nil, !name.isEmpty else { return }
            var ancestor = superview
            while let parent = ancestor {
                if let split = parent as? NSSplitView {
                    if split.autosaveName != name { split.autosaveName = name }
                    return
                }
                ancestor = parent.superview
            }
        }
    }
}
