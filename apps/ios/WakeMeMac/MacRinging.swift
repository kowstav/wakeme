import Foundation

/// Whether the account's routines ring on this Mac too. Nil until the person chooses; then a Mac
/// rings only if the account has no phone that does (`macRingsRoutines`).
@MainActor
enum MacRinging {
    private static let key = "mac.ringRoutines"
    static var choice: Bool? {
        get { UserDefaults.standard.object(forKey: key) as? Bool }
        set { if let newValue { UserDefaults.standard.set(newValue, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
    }
}
