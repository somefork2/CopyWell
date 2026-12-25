import AppKit
import LocalAuthentication
import Observation
import SwiftUI

/// How long CopyWell stays open after it was last in use.
enum LockDelay: Int, CaseIterable, Identifiable {
    case none = 0
    case oneMinute = 1
    case fiveMinutes = 5
    case fifteenMinutes = 15

    var id: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }

    var title: String {
        self == .none ? L("Right away") : L("After \(rawValue) min")
    }
}

/// The Touch ID lock.
///
/// Off by default. Switched on, the history cannot be seen or pasted from until
/// the owner of the Mac passes Touch ID — or types the Mac's password, so that
/// nobody is ever locked out of their own clips. It locks at launch, when
/// CopyWell is left, and at once when the screen goes off or the user switches.
///
/// Copying goes on being recorded while it is locked: the lock is about who can
/// look, not about what is kept.
@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()

    /// Asks the person at the Mac to prove who they are. Replaced in tests.
    @ObservationIgnored var authenticate: @MainActor (_ reason: String) async -> Bool = AppLock.systemAuthentication
    /// Whether this Mac has anything to ask for: a password at the least.
    @ObservationIgnored var canAuthenticate: @MainActor () -> Bool = {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }
    /// Whether that is because the Mac has no password at all, as opposed to a
    /// passing trouble of the system's. Replaced in tests.
    @ObservationIgnored var macHasNoPassword: @MainActor () -> Bool = {
        var error: NSError?
        guard !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        return error?.domain == LAError.errorDomain && error?.code == LAError.passcodeNotSet.rawValue
    }
    /// Whether CopyWell is being used this moment. Replaced in tests.
    @ObservationIgnored var isInUse: @MainActor () -> Bool = {
        NSApp.isActive || AppLock.shared.hasSomethingFloating
    }

    /// The parts of CopyWell that show clips without it being the active app.
    private var hasSomethingFloating: Bool {
        QuickPastePanel.shared.isVisible || popoverIsOpen || ClipViewer.isPresented
    }
    /// Whether any of it can be seen: active or not, a closed window is closed.
    private var isOnScreen: Bool {
        hasSomethingFloating || NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
    }

    private let defaults: UserDefaults
    private(set) var isEnabled: Bool
    private(set) var isLocked: Bool
    private(set) var isAsking = false
    var delay: LockDelay {
        didSet {
            defaults.set(delay.rawValue, forKey: Self.delayKey)
            Track.event("lock_delay", ["minutes": delay.rawValue])
        }
    }

    /// Set by the menu bar popover, which has no window of its own to ask.
    @ObservationIgnored var popoverIsOpen = false {
        didSet { if oldValue && !popoverIsOpen { left() } }
    }

    /// When the last question was answered. The system's own dialog takes the
    /// focus away and gives it back, and neither is the person leaving.
    @ObservationIgnored private(set) var lastAnswer = Date.distantPast
    @ObservationIgnored private var pendingLock: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private static let enabledKey = "touch_id_lock"
    private static let delayKey = "touch_id_lock_delay"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let enabled = defaults.bool(forKey: Self.enabledKey)
        isEnabled = enabled
        isLocked = enabled
        delay = LockDelay(rawValue: defaults.integer(forKey: Self.delayKey)) ?? .none
    }

    func start() {
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { AppLock.shared.left() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { _ in
            // Closing the window is leaving, even with the app still in front.
            DispatchQueue.main.async { MainActor.assumeIsolated { AppLock.shared.windowClosed() } }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppLock.shared.lockNow() }
            })
        }
        // The screen locked by hand or by the screen saver stays lit, and none
        // of the above is sent.
        for name in [Self.screenLocked, Self.screenSaverStarted] {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: name, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated { AppLock.shared.lockNow() } })
        }
    }

    private static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    private static let screenSaverStarted = Notification.Name("com.apple.screensaver.didstart")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    /// Dark, or behind the Mac's own lock: no moment to ask anybody anything.
    static var screenIsAway: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    // MARK: Locking

    /// Locks at once, whatever the delay says.
    func lockNow() {
        pendingLock?.cancel()
        guard isEnabled, !isLocked else { return }
        isLocked = true
        ClipViewer.vanish()
        QuickPastePanel.shared.hideForLock()
        // Export and "Save Image As" would otherwise wait for the next passer-by.
        (NSApp.modalWindow as? NSSavePanel)?.cancel(nil)
        Track.event("lock")
    }

    /// CopyWell has just been left: its window, the palette or the popover.
    func left() {
        guard isEnabled, !isLocked, !isAsking else { return }
        // Just unlocked, and the system's dialog is still handing the focus
        // back. Look again in a moment rather than lock what was just opened.
        let settling = max(0, 1.5 - Date().timeIntervalSince(lastAnswer))
        scheduleLock(after: max(delay.seconds, settling))
    }

    private func windowClosed() {
        guard !isOnScreen else { return }
        guard isEnabled, !isLocked, !isAsking else { return }
        if delay == .none { lockNow() } else { scheduleLock(after: delay.seconds, evenIfActive: true) }
    }

    private func scheduleLock(after seconds: TimeInterval, evenIfActive: Bool = false) {
        pendingLock?.cancel()
        guard seconds > 0 else {
            if evenIfActive || !isInUse() { lockNow() }
            return
        }
        pendingLock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            // Come back in the meantime: leaving again will start the clock anew.
            if !self.isInUse() || (evenIfActive && !self.isOnScreen) { self.lockNow() }
        }
    }

    // MARK: Unlocking

    @discardableResult
    func unlock(source: String) async -> Bool {
        guard isLocked else { return true }
        guard await ask(LanguageBundle.inMacLanguage("open your clipboard history")) else {
            Track.event("unlock", ["source": source, "result": "refused"])
            return false
        }
        isLocked = false
        Track.event("unlock", ["source": source, "result": "ok"])
        // The question may have closed the popover it was asked from. Unlocked
        // and used by nobody, it must not stay open for the next passer-by.
        scheduleLock(after: max(delay.seconds, 30))
        return true
    }

    /// Runs `action` now, or after the person has passed.
    func whenUnlocked(source: String, _ action: @escaping @MainActor () -> Void) {
        guard isLocked else { return action() }
        Task { if await unlock(source: source) { action() } }
    }

    // MARK: The switch

    /// Switching on needs only a Mac that can ask. Switching off asks first, or
    /// anyone at an open Mac could simply turn the lock off.
    @discardableResult
    func setEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != isEnabled else { return true }
        if enabled {
            guard canAuthenticate() else { return false }
        } else {
            guard await ask(LanguageBundle.inMacLanguage("turn off the lock")) else {
                // The person may have gone while the question stood, and going
                // is not noticed during a question.
                left()
                return false
            }
        }
        isEnabled = enabled
        isLocked = false
        pendingLock?.cancel()
        defaults.set(enabled, forKey: Self.enabledKey)
        Track.event("lock_switch", ["on": enabled])
        return true
    }

    #if DEBUG
    func simulateLastAnswer(_ date: Date) { lastAnswer = date }
    #endif

    private func ask(_ reason: String) async -> Bool {
        guard !isAsking else { return false }
        // The Mac's password has been removed since the lock was switched on.
        // There is nothing left to ask for, and refusing would lock the owner
        // out of their own history for good.
        guard canAuthenticate() else { return macHasNoPassword() }
        isAsking = true
        let passed = await authenticate(reason)
        isAsking = false
        lastAnswer = Date()
        return passed
    }

    private static func systemAuthentication(reason: String) async -> Bool {
        let context = LAContext()
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// "Touch ID" where the Mac has it, the password where it does not.
    static var hasTouchID: Bool {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        return context.biometryType == .touchID
    }
}

// MARK: - What a locked CopyWell shows

/// The cover: nothing of the history, one button.
struct LockView: View {
    /// Where it stands, for the events: "window", "menu" or "settings".
    let source: String
    var compact = false

    @State private var lock = AppLock.shared
    @State private var shown = false
    @State private var refused = 0

    var body: some View {
        VStack(spacing: compact ? 14 : 20) {
            Image(systemName: AppLock.hasTouchID ? "touchid" : "lock.fill")
                .font(.system(size: compact ? 38 : 54, weight: .light))
                .foregroundStyle(Theme.accent)
                .symbolEffect(.pulse, options: .repeating, isActive: lock.isAsking && !Motion.isReduced)
                .scaleEffect(shown || Motion.isReduced ? 1 : 0.8)

            VStack(spacing: 6) {
                Text(L("Your clips are locked"))
                    .font(compact ? .headline : .title2.weight(.semibold))
                Text(L("CopyWell keeps recording what you copy."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            // A width of its own: asked for its smallest size the text used to
            // answer with one word a line, and the window grew to match.
            .frame(width: compact ? 284 : 380)
            .fixedSize(horizontal: false, vertical: true)

            Button(L("Unlock")) { ask() }
                .buttonStyle(.borderedProminent)
                .controlSize(compact ? .regular : .large)
                .keyboardShortcut(.defaultAction)
                .disabled(lock.isAsking)
                .modifier(Shake(count: refused))
        }
        .opacity(shown ? 1 : 0)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .onAppear {
            withAnimation(Motion.spring) { shown = true }
            // The cover also goes up as the app is being left, and a question
            // about it then would land on top of another app.
            if NSApp.isActive || compact { ask(automatic: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !compact { ask(automatic: true) }
        }
        // CopyWell was in front when the screen went dark, so it does not
        // "become active" when the person is back.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in
            if NSApp.isActive { ask(automatic: true) }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: AppLock.screenUnlocked)) { _ in
            if NSApp.isActive { ask(automatic: true) }
        }
    }

    private func ask(automatic: Bool = false) {
        // The dialog's own closing brings the app forward again. Without this a
        // "Cancel" would be answered with the same question.
        if automatic, Date().timeIntervalSince(lock.lastAnswer) < 1.5 || AppLock.screenIsAway { return }
        guard !lock.isAsking else { return }
        Task {
            if !(await lock.unlock(source: source)), !automatic {
                withAnimation(Motion.isReduced ? nil : .linear(duration: 0.35)) { refused += 1 }
            }
        }
    }
}

/// The small shake of a wrong password.
private struct Shake: GeometryEffect {
    var animatableData: CGFloat

    init(count: Int) { animatableData = CGFloat(count) }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: sin(animatableData * .pi * 6) * 5, y: 0))
    }
}

/// Puts the cover over a window's content while CopyWell is locked. The content
/// is not only hidden but gone, so nothing of it can show through a preview,
/// Mission Control or VoiceOver.
struct LockGate<Content: View>: View {
    let source: String
    @ViewBuilder let content: () -> Content

    @State private var lock = AppLock.shared

    var body: some View {
        ZStack {
            if lock.isLocked {
                LockView(source: source).transition(.opacity)
            } else {
                content().transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: lock.isLocked)
    }
}
