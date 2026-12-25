import AppKit

/// The app is the host of its own tests, and somebody may be working on the
/// same Mac meanwhile. A test run keeps out of the way: its windows are not
/// drawn and never take the keyboard, it leaves the clipboard and the global
/// shortcuts alone, and its history is kept in memory.
@MainActor
enum TestRun {
    #if DEBUG
    nonisolated static let isActive = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }

    /// SwiftUI orders its own windows and sheets in, so they are caught here.
    static func stayBehind() {
        guard isActive else { return }
        // An app with this policy cannot be brought forward by anybody.
        NSApp.setActivationPolicy(.prohibited)
        for name in [NSWindow.didUpdateNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.willBeginSheetNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { NSApp.windows.forEach(hide) }
            }
        }
    }

    static func hide(_ window: NSWindow) {
        guard window.alphaValue != 0, !window.className.contains("StatusBar") else { return }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
    }
    #else
    nonisolated static let isActive = false
    #endif
}

extension NSWindow {
    /// To the front, with the keyboard.
    func comeForward() {
        #if DEBUG
        if TestRun.isActive {
            TestRun.hide(self)
            orderFront(nil)
            return
        }
        #endif
        makeKeyAndOrderFront(nil)
    }
}
