#if DEBUG
import AppKit
import SwiftUI

/// `--demo-content --diagnose-image-viewer`: opens clips from the real main
/// window and checks the whole trip — out of the thumbnail, zoom, keys, clicks,
/// and back into the thumbnail.
extension ClipViewer {
    static var isDiagnosing: Bool { CommandLine.arguments.contains("--diagnose-image-viewer") }

    static func diagnose() {
        Task { @MainActor in
            AppSettings.shared.hasCompletedOnboarding = true
            try? await Task.sleep(for: .seconds(2.5))
            await runChecks()
        }
    }

    private static func key(_ code: UInt16, _ characters: String, command: Bool = true) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private static func runChecks() async {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "PASS  " : "FAIL  ") + what)
            fflush(stdout)
            if !ok { failures += 1 }
        }
        func settle(_ seconds: Double = 1.1) async { try? await Task.sleep(for: .seconds(seconds)) }

        let pictures = ClipboardStore.shared.items.filter { $0.type == .image }
        guard let big = pictures.max(by: { $0.pixelWidth < $1.pixelWidth }),
              let small = pictures.min(by: { $0.pixelWidth < $1.pixelWidth }),
              let text = ClipboardStore.shared.items.first(where: { $0.type == .text }) else {
            print("RESULT: run with --demo-content"); exit(2)
        }

        let anchor = ViewerAnchorView.find(big.id)
        check(anchor?.screenRect != nil, "the row's thumbnail is found on screen")
        let thumbnail = anchor?.screenRect ?? .zero

        show(big)
        guard let viewer = current else { print("RESULT: did not open"); exit(2) }
        check(ViewerState.shared.liftedID == big.id, "the thumbnail stands empty while the picture is out")
        check(viewer.panel.isVisible && viewer.panel.isKeyWindow, "the panel is up and has the keyboard")
        check(viewer.panel.frame == (anchor?.window?.screen?.frame ?? .zero), "it covers the thumbnail's screen")
        await settle()
        check(viewer.phase == .open, "it lands")
        check(abs(viewer.model.zoom - viewer.fitted) < 0.01, "opens fitted (\(viewer.model.zoom))")

        _ = viewer.handle(key(29, "0")); await settle(0.5)
        check(abs(viewer.model.zoom - 1) < 0.01, "⌘0: actual size")
        _ = viewer.handle(key(27, "-")); await settle(0.5)
        check(abs(viewer.model.zoom - 0.8) < 0.01, "⌘−: zooms out (\(viewer.model.zoom))")
        _ = viewer.handle(key(24, "=")); await settle(0.5)
        check(abs(viewer.model.zoom - 1) < 0.01, "⌘=: zooms in")
        _ = viewer.handle(key(25, "9")); await settle(0.5)
        check(abs(viewer.model.zoom - viewer.fitted) < 0.01, "⌘9: fits again")

        viewer.model.copyClip()
        check(NSPasteboard.general.canReadObject(forClasses: [NSImage.self]), "Copy puts the picture on the clipboard")

        _ = viewer.handle(key(49, " ", command: false))
        check(!isPresented, "Space closes")
        await settle()
        check(current == nil && ViewerState.shared.liftedID == nil, "it is gone and the thumbnail is back")
        check(ViewerAnchorView.find(big.id)?.screenRect == thumbnail, "the row has not moved")

        show(big); await settle(0.12)
        _ = viewer.panel
        current?.close(); await settle(0.8)
        check(current == nil, "closing in mid-flight works")

        show(big); show(big); await settle(0.8)
        check(current == nil, "asking twice closes it")

        show(small); await settle()
        check((current?.model.zoom ?? 0) > 1, "a small picture is brought up to a readable size (\(current?.model.zoom ?? 0))")
        _ = current?.handle(key(13, "ц")); await settle(0.8)
        check(current == nil, "⌘W closes on a Russian layout")

        show(text); await settle()
        check(current?.phase == .open && current?.model.isPicture == false, "a text clip opens as a reading card")
        _ = current?.handle(key(53, "\u{1b}", command: false)); await settle(0.8)
        check(current == nil, "Esc closes")

        let missing = ClipboardItem(contentType: .image, contentHash: "diagnose-missing", imageFileName: "diagnose-missing.png")
        show(missing); await settle(0.6)
        check(current?.model.isPicture == false, "a picture whose file is gone says so")
        current?.close(); await settle(0.8)

        print("RESULT: \(failures == 0 ? "all passed" : "\(failures) failed")")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
