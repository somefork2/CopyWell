import Foundation
import Observation
import Security

/// The free trial: everything unlocked for 30 days from first launch.
///
/// Not a StoreKit introductory offer, which would require committing to a
/// subscription before trying the app. This is a plain local period: no payment,
/// no account, nothing to cancel. When it ends the app locks and asks for a
/// subscription; nothing the user saved is deleted.
///
/// The start date lives in the keychain rather than in preferences, because a
/// keychain item survives deleting the app. In preferences a reinstall would
/// hand out a fresh 30 days forever.
@MainActor
@Observable
final class TrialManager {
    static let shared = TrialManager()

    static let duration: TimeInterval = 30 * 24 * 60 * 60

    private static let service = "CopyWell"
    #if DEBUG
    /// The login keychain is shared by every build on this Mac, and the tests
    /// move this date. A record of their own keeps them away from the trial of
    /// the copy bought from the App Store.
    private static let account = "com.copywell.trialStart.debug"
    #else
    private static let account = "com.copywell.trialStart"
    #endif

    private(set) var startDate: Date

    private init() {
        #if DEBUG
        DebugKeychain.forgetEarlierBuilds(service: Self.service, account: Self.account)
        #endif
        switch Self.readStartDate(service: Self.service, account: Self.account) {
        case .found(let stored):
            startDate = stored
        case .missing:
            let now = Date()
            startDate = now
            Self.writeStartDate(now, service: Self.service, account: Self.account)
        case .failed:
            // The keychain is locked or said no. That is not a first launch:
            // the date that is there must not be written over.
            startDate = Date()
        }
    }

    var endDate: Date { startDate.addingTimeInterval(Self.duration) }
    var isActive: Bool { Date() < endDate }

    /// Whole days left, rounded up, so the last partial day still reads as "1".
    var daysRemaining: Int {
        guard isActive else { return 0 }
        return max(1, Int(ceil(endDate.timeIntervalSinceNow / 86_400)))
    }

    var summary: String {
        guard isActive else {
            return L("Your 30-day trial has ended. Subscribe to carry on using CopyWell.")
        }
        let days = daysRemaining
        return days == 1
            ? L("Last day of your trial — everything is unlocked.")
            : L("\(days) days left in your trial — everything is unlocked.")
    }

    // MARK: - Keychain

    private enum Lookup {
        case found(Date)
        case missing
        case failed
    }

    private static func readStartDate(service: String, account: String) -> Lookup {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return status == errSecItemNotFound ? .missing : .failed }
        guard let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              let seconds = TimeInterval(text) else { return .missing }
        return .found(Date(timeIntervalSince1970: seconds))
    }

    @discardableResult
    private static func writeStartDate(_ date: Date, service: String, account: String) -> Bool {
        let data = Data(String(date.timeIntervalSince1970).utf8)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        SecItemDelete(item as CFDictionary)
        #if DEBUG
        let marked = item.merging([kSecAttrComment as String: DebugKeychain.build]) { $1 }
        return SecItemAdd(marked as CFDictionary, nil) == errSecSuccess
        #else
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        #endif
    }

    #if DEBUG
    /// Development only: move the start date so the expired state can be seen.
    func simulateStart(daysAgo: Int) {
        let moved = Date().addingTimeInterval(-Double(daysAgo) * 86_400)
        startDate = moved
        Self.writeStartDate(moved, service: Self.service, account: Self.account)
    }
    #endif
}
