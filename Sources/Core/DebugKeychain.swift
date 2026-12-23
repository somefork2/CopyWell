#if DEBUG
import Foundation
import Security

/// The keychain lets only the build that made a record read it. A test build is
/// signed anew each time, so macOS would stop the next one with a question —
/// and with the Mac locked nobody is there to answer, and the app hangs.
///
/// Records made by an earlier test build are forgotten before they are read.
/// The two records of the copy from the App Store are never touched.
enum DebugKeychain {
    private static let fromTheStore = ["com.copywell.trialStart", "com.copywell.contentKey"]

    /// Differs from build to build: signing writes the executable anew.
    static let build: String = {
        let path = Bundle.main.executablePath ?? ""
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return "build \(date?.timeIntervalSince1970 ?? 0)"
    }()

    static func forgetEarlierBuilds(service: String, account: String) {
        guard !fromTheStore.contains(account) else { return }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        // Attributes only: reading them never asks, reading the secret does.
        var query = item
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let found = result as? [String: Any],
              found[kSecAttrComment as String] as? String != build else { return }
        SecItemDelete(item as CFDictionary)
    }
}
#endif
