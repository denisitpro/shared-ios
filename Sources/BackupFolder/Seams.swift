import Foundation

/// Key/value storage for the bookmark and the status records. Injectable; tests use a memory store.
public protocol BackupFolderPersistence: Sendable {
    func data(forKey key: String) -> Data?
    /// `nil` removes the key.
    func set(_ data: Data?, forKey key: String)
}

/// `UserDefaults`-backed persistence.
public struct UserDefaultsBackupPersistence: BackupFolderPersistence {
    private let suiteName: String?

    /// - Parameter suiteName: `nil` = `.standard`.
    public init(suiteName: String? = nil) { self.suiteName = suiteName }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }

    public func set(_ data: Data?, forKey key: String) {
        if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// The seam over security-scoped bookmarks: an unsigned test host cannot mint a real one.
public protocol SecurityScopedBookmarking: Sendable {
    /// Creates bookmark data for `url`. Called with access to `url` already started.
    func mint(for url: URL) throws -> Data
    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool)
    /// `true` when access was started and must be balanced with `stopAccess`.
    func startAccess(_ url: URL) -> Bool
    func stopAccess(_ url: URL)
}

/// Real bookmarks. iOS: default options minted while the picked URL's scoped access is active (a
/// `.minimalBookmark` drops the sandbox extension and later resolves to an unwritable URL,
/// sigma-tracker#428). macOS: `.withSecurityScope` (needs the app-scope bookmarks entitlement).
public struct SystemSecurityScopedBookmarking: SecurityScopedBookmarking {
    public init() {}

    public func mint(for url: URL) throws -> Data {
        #if os(macOS)
        try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    public func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        let url = try URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }

    public func startAccess(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    public func stopAccess(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}
