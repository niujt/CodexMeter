import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class DesktopWidgetController {
    static let shared = DesktopWidgetController()
    @ObservationIgnored private var panel: NSPanel?
    private(set) var isVisible = false

    func toggle(store: UsageStore) {
        if isVisible {
            hide()
        } else {
            show(store: store)
        }
    }

    func show(store: UsageStore) {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            isVisible = true
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 80, y: 110, width: 300, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.setFrameAutosaveName("CodexMeterDesktopWidget")
        panel.contentView = NSHostingView(
            rootView: DesktopWidgetView(store: store) { [weak self] in
                self?.hide()
            }
        )
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        isVisible = true
        Task { await store.refreshIfNeeded() }
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }
}
