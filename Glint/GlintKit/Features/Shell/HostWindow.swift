// GlintFeatures · HostWindow: which AppKit window a SwiftUI scene's content lives in, so a scene can tell its own
// window's notifications (a sheet attached to the main window, the menu bar window becoming key) from every other's.
import AppKit
import SwiftUI

/// The window a view is in, held weakly (the window owns the view, so a strong reference would keep both alive).
final class HostWindowBox {
    weak var window: NSWindow?

    /// The notification is about this window.
    func owns(_ notification: Notification) -> Bool {
        guard let window, let other = notification.object as? NSWindow else { return false }
        return other === window
    }
}

/// An invisible view that records its window in `box` whenever it moves into (or out of) one. It writes no SwiftUI
/// state, so recording during a layout pass never invalidates the view graph.
struct HostWindowReader: NSViewRepresentable {
    let box: HostWindowBox

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.box = box
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.box = box
        if let window = view.window { box.window = window }
    }

    final class ReaderView: NSView {
        var box: HostWindowBox?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box?.window = window
        }
    }
}
