import Foundation

/// The names of what happens in the app, kept in one place.
///
/// **Nothing here leaves the Mac.** CopyWell promises no analytics, and there is
/// none: a release build has no destination for these events at all, so a call
/// returns at once. Development builds print them, which is how a walk through
/// the app is checked against the list of steps it should have produced.
///
/// Values are fixed codes and counts, never anything a person copied, typed or
/// named.
@MainActor
enum Track {
    static func event(_ name: String, _ parameters: [String: any Sendable] = [:]) {
        #if DEBUG
        watcher?(name)
        guard isLogging else { return }
        let values = parameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        print("EVENT \(name) \(values)")
        fflush(stdout)
        #endif
    }

    #if DEBUG
    /// The tests listen here for what a step has produced.
    static var watcher: ((String) -> Void)?
    static let isLogging = CommandLine.arguments.contains("--log-events")
    #endif
}
