import AppKit
import SwiftUI
import Testing
@testable import CopyWell

/// The first-run guide, Reduce Motion and the reading direction, tried on real
/// screens in windows nobody sees. The clicks go straight to the window, so the
/// person at the Mac keeps their mouse, keyboard and clipboard.
@Suite("Screens", .serialized)
@MainActor
struct ScreensTests {
    /// Answers clicks the way the window in front does.
    private final class FrontWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    private func open(_ view: some View, size: CGSize) -> NSWindow {
        let window = FrontWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                                 backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view
            .environment(AppSettings.shared)
            .environment(ClipboardStore.shared)
            .environment(AppCoordinator.shared)
            .environment(SubscriptionManager.shared)
            .environment(\.controlActiveState, .key))
        window.comeForward()
        return window
    }

    private func guide(at step: SetupWizard.Step) -> NSWindow {
        open(SetupWizard(startingAt: step) {}, size: CGSize(width: 660, height: 600))
    }

    /// `point` from the top left corner, as one reads a screen.
    private func click(_ window: NSWindow, _ point: CGPoint) async throws {
        let place = CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 0) - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    private func wait(_ seconds: Double = 5, until done: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 20) where !done() { try await Task.sleep(for: .milliseconds(50)) }
    }

    private func picture(of window: NSWindow) throws -> Data {
        let view = try #require(window.contentView)
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.tiffRepresentation)
    }

    // MARK: The guide

    @Test("The tests stay out of the way of whoever is at the Mac")
    func quiet() {
        #expect(TestRun.isActive)
        #expect(PasteService.board.name != NSPasteboard.general.name)
        #expect(!NSApp.isActive)
        #expect(NSApp.windows.filter { $0.isVisible && !$0.className.contains("StatusBar") }.allSatisfy { $0.alphaValue == 0 })
    }

    @Test("A click on a card in the guide copies it and shows it in the history")
    func cards() async throws {
        var events: [String] = []
        Track.watcher = { events.append($0) }
        let window = guide(at: .copy)
        defer { Track.watcher = nil; window.close() }
        try await Task.sleep(for: .seconds(1))
        let started = Date()

        // The row of three cards is under the question; how far depends on the words.
        var height = 110.0
        while !events.contains("onboarding_copy"), height < 260 {
            height += 12
            try await click(window, CGPoint(x: 120, y: height))
        }
        try #require(events.contains("onboarding_copy"), "no card answered")
        height += 12

        for (x, text) in [(120.0, L("Welcome to CopyWell")), (330, "https://www.apple.com"), (540, "#2F9E8F")] {
            try await click(window, CGPoint(x: x, y: height))
            try await wait { ClipboardStore.shared.items.first?.text == text }
            #expect(PasteService.board.string(forType: .string) == text)
            #expect(ClipboardStore.shared.items.first?.text == text)
        }
        #expect(ClipboardStore.shared.items.filter { $0.createdAt >= started.addingTimeInterval(-10) }.count == 3)
    }

    @Test("A clip picked in the palette can be pasted into the guide's field")
    func paste() async throws {
        var events: [String] = []
        Track.watcher = { events.append($0) }
        let window = guide(at: .paste)
        defer { Track.watcher = nil; window.close() }
        try await wait { QuickPastePanel.shared.onPracticePick != nil }
        #expect(QuickPastePanel.shared.onPracticePick != nil)

        let clip = ClipboardItem(contentType: .text, contentHash: "guide-paste", text: "picked in the palette")
        QuickPastePanel.shared.commit(clip, plainText: false)
        #expect(events.contains("onboarding_pick"))
        #expect(PasteService.board.string(forType: .string) == "picked in the palette")

        // The field takes the keyboard by itself, so that ⌘V is the next thing.
        try await wait { window.firstResponder is NSTextView }
        let editor = try #require(window.firstResponder as? NSTextView, "the field did not take the keyboard")
        #expect(!events.contains("onboarding_paste"))
        // What ⌘V does, from the tests' own clipboard instead of the Mac's.
        #expect(editor.readSelection(from: PasteService.board))
        try await wait { events.contains("onboarding_paste") }
        #expect(events.contains("onboarding_paste"))
        #expect(editor.string == "picked in the palette")
    }

    // MARK: Reduce Motion

    /// How many different pictures a screen shows while nobody touches it.
    private func pictures(of window: NSWindow, seconds: Double) async throws -> Int {
        // The arrival is over; what moves from here on moves by itself.
        try await Task.sleep(for: .seconds(2))
        var seen = Set<Data>()
        for _ in 0..<Int(seconds / 0.15) {
            seen.insert(try picture(of: window))
            try await Task.sleep(for: .milliseconds(150))
        }
        return seen.count
    }

    @Test("With Reduce Motion nothing in the guide moves by itself", arguments: [SetupWizard.Step.welcome, .paste])
    func still(step: SetupWizard.Step) async throws {
        defer { Motion.pretended = nil }
        // The caret of the text field blinks with or without Reduce Motion, so
        // the field is not given the keyboard here.
        Motion.pretended = false
        let moving = guide(at: step)
        let many = try await pictures(of: moving, seconds: 3)
        moving.close()
        #expect(many > 1, "the check sees no movement at all")

        Motion.pretended = true
        let quiet = guide(at: step)
        let one = try await pictures(of: quiet, seconds: 3)
        quiet.close()
        #expect(one == 1)
    }

    /// How far the viewer's layers are asked to travel, grow or shrink.
    private func travel(in view: NSView?) -> Double {
        // By views as well as by layers: a view's layer joins its parent's only
        // when the window is first drawn, which is later than this looks.
        var layers: [ObjectIdentifier: CALayer] = [:]
        func gather(_ layer: CALayer?) {
            guard let layer, layers.updateValue(layer, forKey: ObjectIdentifier(layer)) == nil else { return }
            layer.sublayers?.forEach(gather)
        }
        func gather(_ view: NSView?) {
            gather(view?.layer)
            view?.subviews.forEach(gather)
        }
        gather(view)
        let animations = layers.values.flatMap { layer in
            (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) as? CABasicAnimation }
        }
        return animations.map { animation -> Double in
            guard let from = animation.fromValue as? NSValue, let to = animation.toValue as? NSValue else { return 0 }
            switch animation.keyPath {
            case "position": return hypot(from.pointValue.x - to.pointValue.x, from.pointValue.y - to.pointValue.y)
            case "bounds": return abs(from.rectValue.width - to.rectValue.width) + abs(from.rectValue.height - to.rectValue.height)
            case "transform": return CATransform3DEqualToTransform(from.caTransform3DValue, to.caTransform3DValue) ? 0 : 1
            default: return 0
            }
        }.reduce(0, +)
    }

    @Test("With Reduce Motion the viewer fades in and out where it stands", arguments: [ContentType.image, .text])
    func viewer(type: ContentType) throws {
        let name = "test-reduce-motion.png"
        let clip: ClipboardItem
        if type == .image {
            let image = NSImage(size: CGSize(width: 400, height: 300), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
            let data = try #require(ImageStore.png(from: image, maxSize: nil))
            #expect(ImageStore.write(data: data, fileName: name))
            clip = ClipboardItem(contentType: .image, contentHash: name, imageFileName: name)
        } else {
            clip = ClipboardItem(contentType: .text, contentHash: "test-reduce-motion", text: "A line to read")
        }
        defer {
            Motion.pretended = nil
            ClipViewer.vanish()
            ImageStore.remove(fileName: name)
        }
        for reduced in [false, true] {
            Motion.pretended = reduced
            ClipViewer.show(clip)
            let viewer = try #require(ClipViewer.current)
            #expect(viewer.model.isPicture == (type == .image))
            let opening = travel(in: viewer.panel.contentView)
            viewer.close()
            let closing = travel(in: viewer.panel.contentView)
            #expect((opening == 0) == reduced, "opening travels \(opening)")
            #expect((closing == 0) == reduced, "closing travels \(closing)")
            ClipViewer.vanish()
        }
    }

    // MARK: Direction

    @Test("Arabic, Hebrew and Urdu turn the window's own buttons round at the next launch")
    func direction() throws {
        let settings = AppSettings.shared
        let before = settings.preferredLanguage
        defer { settings.preferredLanguage = before }
        func stored() throws -> [Bool?] {
            let id = try #require(Bundle.main.bundleIdentifier)
            let own = try #require(UserDefaults.standard.persistentDomain(forName: id))
            return AppSettings.directionKeys.map { own[$0] as? Bool }
        }
        for code in ["ar", "he", "ur"] {
            settings.preferredLanguage = code
            #expect(try stored() == [true, true], "\(code)")
            settings.preferredLanguage = "ru"
            #expect(try stored() == [false, false], "after \(code)")
        }
        settings.preferredLanguage = nil
        #expect(try stored() == [nil, nil])
    }
}
