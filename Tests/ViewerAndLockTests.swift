import AppKit
import Foundation
import Testing
@testable import CopyWell

@Suite("Clip viewer")
@MainActor
struct ClipViewerTests {
    private let room = CGSize(width: 1400, height: 800)

    @Test("A large picture is fitted to the room")
    func large() {
        #expect(ClipViewer.fittedZoom(for: CGSize(width: 2800, height: 1000), in: room) == 0.5)
        #expect(ClipViewer.fittedZoom(for: CGSize(width: 800, height: 1600), in: room) == 0.5)
    }

    @Test("A small picture grows, but never past three times its size")
    func small() {
        #expect(ClipViewer.fittedZoom(for: CGSize(width: 260, height: 100), in: room) == 2)
        #expect(ClipViewer.fittedZoom(for: CGSize(width: 16, height: 16), in: room) == 3)
        #expect(ClipViewer.fittedZoom(for: CGSize(width: 900, height: 500), in: room) == 1)
    }

    @Test("A picture with no size does not break the sum")
    func empty() {
        #expect(ClipViewer.fittedZoom(for: .zero, in: room) == 1)
    }

    @Test("The card's transform puts it exactly over the thumbnail", arguments: [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0.5)])
    func cardTransform(anchor: CGPoint) {
        let frame = CGRect(x: 300, y: 200, width: 600, height: 400)
        let target = CGRect(x: 40, y: 700, width: 36, height: 36)
        let layer = CALayer()
        layer.anchorPoint = anchor
        layer.frame = frame
        layer.transform = ClipViewer.transform(taking: frame, to: target, anchor: anchor)
        #expect(abs(layer.frame.minX - target.minX) < 0.01)
        #expect(abs(layer.frame.minY - target.minY) < 0.01)
        #expect(abs(layer.frame.width - target.width) < 0.01)
        #expect(abs(layer.frame.height - target.height) < 0.01)
    }

    @Test("A huge picture is decoded smaller, an ordinary one as it is")
    func huge() throws {
        #expect(ImageHeader.longestSide(width: 5120, height: 2880) == nil)
        #expect(ImageHeader.longestSide(width: 1500, height: 40_000) == nil)
        let side = try #require(ImageHeader.longestSide(width: 20_000, height: 20_000))
        #expect(Double(side * side) <= ImageHeader.mostPixels)
        #expect(side > 8000)
    }

    @Test("The size is read in points, so a Retina screenshot opens at its size on screen")
    func retina() throws {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = CGSize(width: 100, height: 50)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        let size = try #require(ImageHeader.pointSize(of: data))
        #expect(abs(size.width - 100) < 0.5)
        #expect(abs(size.height - 50) < 0.5)
        #expect(ImageHeader.decode(data).image?.width == 200)
        #expect(ImageHeader.pointSize(of: Data([1, 2, 3])) == nil)
    }
}

@Suite("Touch ID lock")
@MainActor
struct AppLockTests {
    /// A lock with its own settings and an answer decided by the test.
    private func makeLock(enabled: Bool = false, passes: Bool = true, inUse: Bool = false) -> (AppLock, UserDefaults) {
        let defaults = UserDefaults(suiteName: "CopyWellTests.lock.\(UUID().uuidString)")!
        defaults.set(enabled, forKey: "touch_id_lock")
        let lock = AppLock(defaults: defaults)
        lock.canAuthenticate = { true }
        lock.authenticate = { _ in passes }
        lock.isInUse = { inUse }
        return (lock, defaults)
    }

    @Test("Off after installation, and nothing is locked")
    func offByDefault() {
        let (lock, _) = makeLock()
        #expect(!lock.isEnabled)
        #expect(!lock.isLocked)
        lock.lockNow()
        #expect(!lock.isLocked)
    }

    @Test("Switched on, it is locked from the launch")
    func locksAtLaunch() {
        let (lock, _) = makeLock(enabled: true)
        #expect(lock.isLocked)
    }

    @Test("Switching on is remembered and does not lock the person who did it")
    func switchOn() async {
        let (lock, defaults) = makeLock()
        #expect(await lock.setEnabled(true))
        #expect(lock.isEnabled && !lock.isLocked)
        #expect(defaults.bool(forKey: "touch_id_lock"))
    }

    @Test("Switching off asks first, and a refusal leaves it on")
    func switchOffAsks() async {
        let (refused, _) = makeLock(enabled: true, passes: false)
        #expect(await refused.setEnabled(false) == false)
        #expect(refused.isEnabled)

        let (allowed, defaults) = makeLock(enabled: true, passes: true)
        #expect(await allowed.setEnabled(false))
        #expect(!allowed.isEnabled && !allowed.isLocked)
        #expect(!defaults.bool(forKey: "touch_id_lock"))
    }

    @Test("A refusal keeps the clips locked, a pass opens them")
    func unlocking() async {
        let (refused, _) = makeLock(enabled: true, passes: false)
        #expect(await refused.unlock(source: "test") == false)
        #expect(refused.isLocked)

        let (passed, _) = makeLock(enabled: true)
        #expect(await passed.unlock(source: "test"))
        #expect(!passed.isLocked)
    }

    @Test("It locks when CopyWell is left, and not while it is in use")
    func leaving() async {
        let (left, _) = makeLock()
        await left.setEnabled(true)
        left.simulateLastAnswer(.distantPast)
        left.left()
        #expect(left.isLocked)

        let (used, _) = makeLock(inUse: true)
        await used.setEnabled(true)
        used.simulateLastAnswer(.distantPast)
        used.left()
        #expect(!used.isLocked)
    }

    @Test("Left during the question about switching it off, it locks all the same")
    func leavingDuringTheQuestion() async throws {
        let (lock, _) = makeLock(passes: false)
        await lock.setEnabled(true)
        #expect(!lock.isLocked)
        #expect(await lock.setEnabled(false) == false)
        // A moment is allowed for the system's dialog to hand the focus back.
        for _ in 0..<60 where !lock.isLocked { try await Task.sleep(for: .milliseconds(100)) }
        #expect(lock.isLocked && lock.isEnabled)
    }

    @Test("With a delay it does not lock at once, but sleep still locks it")
    func delay() async {
        let (lock, defaults) = makeLock()
        await lock.setEnabled(true)
        lock.delay = .fiveMinutes
        lock.simulateLastAnswer(.distantPast)
        lock.left()
        #expect(!lock.isLocked)
        lock.lockNow()
        #expect(lock.isLocked)
        #expect(AppLock(defaults: defaults).delay == .fiveMinutes)
    }

    @Test("A Mac whose password was removed does not lock its owner out")
    func noPassword() async {
        let (lock, _) = makeLock(enabled: true, passes: false)
        lock.canAuthenticate = { false }
        lock.macHasNoPassword = { true }
        #expect(await lock.unlock(source: "test"))

        // Any other trouble is not a reason to open.
        let (trouble, _) = makeLock(enabled: true, passes: true)
        trouble.canAuthenticate = { false }
        trouble.macHasNoPassword = { false }
        #expect(await trouble.unlock(source: "test") == false)
        #expect(trouble.isLocked)

        let (off, _) = makeLock()
        off.canAuthenticate = { false }
        #expect(await off.setEnabled(true) == false)
        #expect(!off.isEnabled)
    }

    @Test("Work asked for while locked waits for the answer")
    func waiting() async throws {
        let (lock, _) = makeLock(enabled: true)
        var ran = false
        lock.whenUnlocked(source: "test") { ran = true }
        #expect(!ran)
        for _ in 0..<50 where !ran { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ran)
    }
}

@Suite("Interface")
@MainActor
struct InterfaceTests {
    @Test("Arabic, Hebrew and Urdu keep shortcuts and Latin words in order")
    func rightToLeft() {
        // Starts with a Latin word: the line must still run right to left.
        #expect(RightToLeft.arrange("CopyWell ננעל") == "\u{200F}CopyWell ננעל")
        // A shortcut keeps its own order and nothing else is touched.
        #expect(RightToLeft.arrange("הדביקו כאן עם ⌘V") == "הדביקו כאן עם \u{2066}⌘V\u{2069}")
        #expect(RightToLeft.arrange("⌥⌘V ובחרו") == "\u{200F}\u{2066}⌥⌘V\u{2069} ובחרו")
        #expect(RightToLeft.arrange("מרחב") == "מרחב")
    }

    @Test("File sizes are written in the interface's language")
    func fileSizes() {
        #expect(!Int64(612_000).fileSize.isEmpty)
    }

    @Test("Types with the same count keep their places in Statistics")
    func tally() {
        let types: [ContentType] = [.code, .image, .url, .text, .code, .url, .image, .text, .text, .email]
        for _ in 0..<5 {
            let rows = StatisticsView.tally(types.shuffled())
            #expect(rows.map(\.type) == [.text, .url, .image, .code, .email])
            #expect(rows.map(\.count) == [3, 2, 2, 2, 1])
        }
    }

    @Test("The subscription screen lists every feature once")
    func features() {
        #expect(Set(PremiumFeature.byWeight) == Set(PremiumFeature.allCases))
        #expect(PremiumFeature.byWeight.count == PremiumFeature.allCases.count)
    }

    @Test("Every string is translated into every language on offer")
    func catalogue() throws {
        let english = try #require(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)))
        let keys = ["Your clips are locked", "Unlock", "Get it back", "Lock again", "Copy something"]
        for code in AppSettings.availableLanguages where code != "en" {
            let bundle = try #require(Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
                #expect(value != "MISSING" && value != english.localizedString(forKey: key, value: nil, table: nil),
                        "\(code): \(key)")
            }
        }
    }
}
