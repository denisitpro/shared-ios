import Darwin
import Foundation

/// Isolated `UserDefaults` for tests from a small set of fixed domains (#37).
///
/// Every distinct domain a test writes costs cfprefsd something `removePersistentDomain` does not give back: on a
/// simulator or phone a directory handle (300 unique suites reach its 256 limit, after which no process on the
/// device can read a preference), on the Mac a handle and an orphan plist in `~/Library/Preferences`. So a test
/// never names a suite with a UUID: it leases the lowest free `<prefix>-N`, wiped on lease and on release.
///
/// The lease is an exclusive `flock`, because on the Mac the domains are per user and two `swift test` processes
/// would otherwise share them; the kernel drops it when a process dies. The lease lasts as long as the returned
/// object: a test that passes only the domain name on keeps the object alive (`withExtendedLifetime`).
public enum TestDefaults {
    public static func make(prefix: String = "shared-ios-test-pool") -> UserDefaults {
        var index = 1
        while true {
            let name = "\(prefix)-\(index)"
            let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).lock")
            let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
            precondition(descriptor >= 0, "Could not open UserDefaults test pool lock")
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                let defaults = LeasedDefaults(domain: name, lockDescriptor: descriptor)
                defaults.removePersistentDomain(forName: name)
                return defaults
            }
            close(descriptor)
            index += 1
        }
    }

    /// The domain name behind a leased object, for code that takes a suite name.
    public static func domain(of defaults: UserDefaults) -> String {
        (defaults as! LeasedDefaults).domain
    }

    private final class LeasedDefaults: UserDefaults, @unchecked Sendable {
        let domain: String
        private let lockDescriptor: Int32

        init(domain: String, lockDescriptor: Int32) {
            self.domain = domain
            self.lockDescriptor = lockDescriptor
            super.init(suiteName: domain)!
        }

        deinit {
            // Never touch `self` here: removePersistentDomain posts a change notification carrying
            // the receiver, delivered later on the main run loop, and a deallocating receiver crashes.
            UserDefaults.standard.removePersistentDomain(forName: domain)
            close(lockDescriptor)
        }
    }
}
