import Foundation
import Synchronization

/// The backup destination of one app: the user-picked folder (security-scoped bookmark), the
/// default locations, writing, listing, pruning, and the health of all of it.
///
/// `Sendable` and nonisolated: every method can run from a background task. Nothing here touches the
/// main actor or blocks it; the iCloud container lookup (daemon IPC that Apple forbids on the main
/// thread) runs on a detached utility task and is cached.
///
/// **Access scope.** Security-scoped access is started and stopped inside each call; callers never
/// hold a started scope, so they cannot leak one. Use `withDestination` to read or write several
/// files under one access window.
///
/// **No silent failure (finsumo#575).** A picked folder that stops resolving is never papered over:
/// `status()` reports `.unavailable(reason, fallback:)`, `write` either throws
/// `BackupFolderError.unavailable` or writes to the default location and flags it, per
/// `BackupFolderConfiguration.unavailableFolderPolicy` which the app must choose, and every failed
/// write is persisted (`lastFailure()`) for a banner even when the writer has no UI.
public final class BackupFolderStore: Sendable {
    /// The persisted key names for a prefix (document these in the app's migration).
    public struct Keys: Sendable, Equatable {
        public let bookmark: String
        public let lastBackup: String
        public let lastFailure: String

        public init(prefix: String) {
            bookmark = prefix + "backupFolderBookmark"
            lastBackup = prefix + "backupFolderLastBackup"
            lastFailure = prefix + "backupFolderLastFailure"
        }
    }

    public let configuration: BackupFolderConfiguration
    public let keys: Keys

    private let persistence: any BackupFolderPersistence
    private let bookmarking: any SecurityScopedBookmarking
    private let ubiquityLookup: @Sendable () -> URL?
    private let documentsDirectory: URL
    private let now: @Sendable () -> Date
    private let ubiquity = Mutex(UbiquityState())

    private struct UbiquityState {
        /// `nil` = not looked up yet; `.some(nil)` = looked up, no iCloud.
        var resolved: URL??
        var task: Task<URL?, Never>?
    }

    /// - Parameters:
    ///   - iCloudContainerIdentifier: `nil` = the app's first ubiquity container.
    ///   - ubiquityLookup: replaces the real (blocking) container lookup; must return the
    ///     container's `Documents` folder or `nil`. Tests inject a temp directory.
    ///   - documentsDirectory: replaces the app's Documents directory (tests).
    public init(
        configuration: BackupFolderConfiguration,
        persistence: any BackupFolderPersistence = UserDefaultsBackupPersistence(),
        bookmarking: any SecurityScopedBookmarking = SystemSecurityScopedBookmarking(),
        iCloudContainerIdentifier: String? = nil,
        ubiquityLookup: (@Sendable () -> URL?)? = nil,
        documentsDirectory: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.keys = Keys(prefix: configuration.keyPrefix)
        self.persistence = persistence
        self.bookmarking = bookmarking
        self.ubiquityLookup = ubiquityLookup ?? { Self.systemUbiquityDocuments(containerIdentifier: iCloudContainerIdentifier) }
        self.documentsDirectory = documentsDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.now = now
    }

    // MARK: Choosing the folder

    public var hasCustomFolder: Bool { persistence.data(forKey: keys.bookmark) != nil }

    /// Stores a folder the user picked in the system picker. Throws when the bookmark cannot be
    /// minted. Clears a previous failure record: a fresh pick is a fresh start.
    public func chooseFolder(_ url: URL) throws {
        let granted = bookmarking.startAccess(url)
        defer { if granted { bookmarking.stopAccess(url) } }
        let data = try bookmarking.mint(for: url)
        persistence.set(data, forKey: keys.bookmark)
        persistence.set(nil, forKey: keys.lastFailure)
    }

    /// Forgets the picked folder; writes go to the default locations again (or nowhere, when none
    /// are configured).
    public func clearCustomFolder() {
        persistence.set(nil, forKey: keys.bookmark)
        persistence.set(nil, forKey: keys.lastFailure)
    }

    // MARK: Status

    /// Where backups would go now and whether that works. Resolves the iCloud container off the
    /// main thread when it is a default location, so await it from any context.
    public func status() async -> BackupFolderStatus {
        let needsICloud = configuration.overrideRoot == nil && configuration.defaultLocations.contains(.iCloud)
        return status(ubiquity: needsICloud ? await ubiquityRoot() : nil)
    }

    /// Same answer for a synchronous render path (SwiftUI `body`). Never blocks: until the iCloud
    /// lookup finished it reports as if iCloud were unavailable and starts the lookup, so a later
    /// call is correct.
    public func cachedStatus() -> BackupFolderStatus {
        status(ubiquity: cachedUbiquityRoot())
    }

    /// Forgets the cached iCloud answer (e.g. after the user signed in to iCloud).
    public func invalidateICloudCache() {
        ubiquity.withLock { $0 = UbiquityState() }
    }

    // MARK: Last result

    public func lastBackup() -> LastBackup? { decode(LastBackup.self, key: keys.lastBackup) }

    /// The last failed write, cleared by the next successful one.
    public func lastFailure() -> BackupFailure? { decode(BackupFailure.self, key: keys.lastFailure) }

    /// Used by `write`; public so an app can carry a legacy "last backup" record over once.
    public func recordLastBackup(_ record: LastBackup) { encode(record, key: keys.lastBackup) }

    // MARK: Write, list, prune

    /// Writes `data` atomically as `fileName` into the destination (under `subfolder` when given).
    /// Sendable-safe from a background task. On a destination failure it applies the configured
    /// `unavailableFolderPolicy`; a default location that fails (iCloud not writable) falls through
    /// to the next one. Every failure is recorded (`lastFailure()`) before it is thrown.
    ///
    /// - Parameter recordAsLastBackup: `false` for automatic backups, so a background snapshot never
    ///   overwrites the user's own "Last backup" row.
    @discardableResult
    public func write(
        _ data: Data, fileName: String, subfolder: String? = nil, recordAsLastBackup: Bool = true
    ) async throws -> WriteResult {
        do {
            let result: WriteResult = try await perform(subfolder: subfolder, create: true, retryBodyFailure: true) { dest in
                let fileURL = dest.url.appendingPathComponent(fileName, isDirectory: false)
                try data.write(to: fileURL, options: .atomic)
                return WriteResult(destination: dest, fileURL: fileURL)
            }
            if recordAsLastBackup {
                recordLastBackup(LastBackup(date: now(), fileName: fileName, displayPath: result.destination.displayPath))
            }
            persistence.set(nil, forKey: keys.lastFailure)
            return result
        } catch {
            let wrapped: BackupFolderError = (error as? BackupFolderError) ?? .writeFailed(error.localizedDescription)
            encode(BackupFailure(date: now(), message: wrapped.localizedDescription), key: keys.lastFailure)
            throw wrapped
        }
    }

    /// Backup files in the destination folder, newest first. Subfolders and hidden files are
    /// skipped. With `parseDate`, only files whose name it recognizes are returned and their date is
    /// the parsed one (modification times are unreliable under iCloud); without it every regular file
    /// is returned dated by modification time. A folder that does not exist yet yields `[]`.
    /// Throws when the destination is unavailable, so "no backups" is never confused with "no folder".
    public func list(
        subfolder: String? = nil, parseDate: (@Sendable (String) -> Date?)? = nil
    ) async throws -> [BackupFile] {
        try await perform(subfolder: subfolder, create: false, retryBodyFailure: false) { dest in
            Self.files(in: dest.url, parseDate: parseDate)
        }
    }

    /// Deletes the files `policy` expires among those `parseDate` recognizes (an unrecognized name is
    /// never touched). Returns the deleted URLs. Pruning only ever looks into `subfolder`, so keeping
    /// automatic backups in their own subfolder makes hand-made ones structurally unreachable.
    @discardableResult
    public func prune(
        subfolder: String? = nil, policy: RetentionPolicy, parseDate: @escaping @Sendable (String) -> Date?,
        now: Date = Date(), calendar: Calendar = .current
    ) async throws -> [URL] {
        try await perform(subfolder: subfolder, create: false, retryBodyFailure: false) { dest in
            let files = Self.files(in: dest.url, parseDate: parseDate)
            var deleted: [URL] = []
            for file in policy.expired(from: files, now: now, calendar: calendar) {
                if (try? FileManager.default.removeItem(at: file.url)) != nil { deleted.append(file.url) }
            }
            return deleted
        }
    }

    /// Runs `body` with the destination resolved and access started for its whole duration (restore
    /// reads, multi-file writes). Creates the folder when `create`.
    public func withDestination<T: Sendable>(
        subfolder: String? = nil, create: Bool = true, _ body: (Destination) throws -> T
    ) async throws -> T {
        try await perform(subfolder: subfolder, create: create, retryBodyFailure: false, body)
    }

    // MARK: Core

    private struct Candidate {
        var root: URL
        var kind: Destination.Kind
        var displayPath: String
        var isInsideApp = false
        var endAccess: @Sendable () -> Void = {}
    }

    private enum CustomResolution {
        case resolved(Candidate)
        case unavailable(UnavailableReason)
    }

    private func perform<T: Sendable>(
        subfolder: String?, create: Bool, retryBodyFailure: Bool, _ body: (Destination) throws -> T
    ) async throws -> T {
        var queue: [Candidate] = []
        var customFailure: UnavailableReason?
        var defaultsAllowed = true
        let fallbackAllowed = configuration.unavailableFolderPolicy == .fallBackToDefaultLocation
            && !configuration.defaultLocations.isEmpty

        if let override = configuration.overrideRoot {
            queue = [overrideCandidate(override)]
            defaultsAllowed = false
        } else if let resolution = resolveCustom() {
            switch resolution {
            case .resolved(let candidate): queue = [candidate]
            case .unavailable(let reason): customFailure = reason
            }
            defaultsAllowed = fallbackAllowed
        }

        var lastError: Error?
        var defaultsTried = false
        var index = 0
        while true {
            if index >= queue.count {
                guard defaultsAllowed, !defaultsTried else { break }
                defaultsTried = true
                queue += await defaultCandidates()
                if index >= queue.count { break }
            }
            let candidate = queue[index]
            index += 1

            var destination = Destination(
                url: candidate.root, root: candidate.root, kind: candidate.kind,
                displayPath: candidate.displayPath, isInsideApp: candidate.isInsideApp,
                fallbackReason: candidate.kind == .custom ? nil : customFailure
            )
            let folder = subfolder.map { candidate.root.appendingPathComponent($0, isDirectory: true) } ?? candidate.root
            destination.url = folder

            do {
                if create { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            } catch {
                candidate.endAccess()
                lastError = error
                if candidate.kind == .custom { customFailure = .notWritable(error.localizedDescription) }
                continue
            }
            do {
                let value = try body(destination)
                candidate.endAccess()
                return value
            } catch {
                candidate.endAccess()
                if !retryBodyFailure { throw error }
                lastError = error
                if candidate.kind == .custom { customFailure = .notWritable(error.localizedDescription) }
            }
        }

        if let lastError, queue.contains(where: { $0.kind != .custom }) {
            throw BackupFolderError.writeFailed(lastError.localizedDescription)
        }
        if let customFailure { throw BackupFolderError.unavailable(customFailure) }
        if let lastError { throw BackupFolderError.writeFailed(lastError.localizedDescription) }
        throw BackupFolderError.noDestination
    }

    private func status(ubiquity ubiquityRoot: URL?) -> BackupFolderStatus {
        if let override = configuration.overrideRoot {
            return .ready(destination(for: overrideCandidate(override)))
        }
        func firstDefault() -> Destination? {
            defaultCandidates(ubiquity: ubiquityRoot).first.map(destination(for:))
        }
        guard let resolution = resolveCustom() else {
            return firstDefault().map(BackupFolderStatus.ready) ?? .noDestination
        }
        switch resolution {
        case .resolved(let candidate):
            candidate.endAccess()
            return .ready(destination(for: candidate))
        case .unavailable(let reason):
            let fallbackAllowed = configuration.unavailableFolderPolicy == .fallBackToDefaultLocation
            var fallback = fallbackAllowed ? firstDefault() : nil
            fallback?.fallbackReason = reason
            return .unavailable(reason, fallback: fallback)
        }
    }

    private func destination(for candidate: Candidate) -> Destination {
        Destination(
            url: candidate.root, root: candidate.root, kind: candidate.kind,
            displayPath: candidate.displayPath, isInsideApp: candidate.isInsideApp
        )
    }

    // MARK: Candidates

    private func overrideCandidate(_ url: URL) -> Candidate {
        Candidate(root: url, kind: .local, displayPath: [configuration.labels.localRoot, configuration.appFolderName, url.lastPathComponent].joined(separator: configuration.labels.separator))
    }

    private func defaultCandidates() async -> [Candidate] {
        defaultCandidates(ubiquity: configuration.defaultLocations.contains(.iCloud) ? await ubiquityRoot() : nil)
    }

    private func defaultCandidates(ubiquity ubiquityRoot: URL?) -> [Candidate] {
        let sub = configuration.defaultSubpath
        let sep = configuration.labels.separator
        let joined = sub.isEmpty ? "" : sep + sub.joined(separator: sep)
        func appended(_ base: URL) -> URL { sub.reduce(base) { $0.appendingPathComponent($1, isDirectory: true) } }
        var result: [Candidate] = []
        for location in configuration.defaultLocations {
            switch location {
            case .iCloud:
                if let ubiquityRoot {
                    result.append(Candidate(root: appended(ubiquityRoot), kind: .iCloud, displayPath: configuration.labels.iCloudRoot + joined))
                }
            case .appDocuments:
                result.append(Candidate(
                    root: appended(documentsDirectory), kind: .local,
                    displayPath: configuration.labels.localRoot + sep + configuration.appFolderName + joined
                ))
            }
        }
        return result
    }

    /// Resolves the stored bookmark, refreshing it in place when stale. `nil` = no folder picked.
    /// On success access is STARTED; the candidate's `endAccess` must be called.
    private func resolveCustom() -> CustomResolution? {
        guard let data = persistence.data(forKey: keys.bookmark) else { return nil }
        let picked: URL
        let isStale: Bool
        do {
            (picked, isStale) = try bookmarking.resolve(data)
        } catch {
            return .unavailable(.bookmarkNotResolving(error.localizedDescription))
        }
        let bookmarking = self.bookmarking
        let granted = bookmarking.startAccess(picked)
        let end: @Sendable () -> Void = { if granted { bookmarking.stopAccess(picked) } }

        if isStale, let fresh = try? bookmarking.mint(for: picked) {
            // Minting counts as using the URL: it must happen inside the access window.
            persistence.set(fresh, forKey: keys.bookmark)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: picked.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            end()
            return .unavailable(.folderMissing)
        }
        // A bookmark follows a moved folder and Finder's delete MOVES to the Trash: backups would
        // keep landing there and vanish on Empty Trash.
        if picked.standardizedFileURL.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) {
            end()
            return .unavailable(.inTrash)
        }
        let root = customRoot(for: picked)
        return .resolved(Candidate(
            root: root, kind: .custom,
            displayPath: BackupFolderDisplay.path(
                for: root, appContainer: configuration.appContainerRoots.first, appFolderName: configuration.appFolderName,
                labels: configuration.labels
            ),
            isInsideApp: configuration.appContainerRoots.contains { BackupFolderDisplay.isInside(picked, of: $0) },
            endAccess: end
        ))
    }

    /// The picked folder plus `customFolderSubpath`, unless the pick already ends with it.
    private func customRoot(for picked: URL) -> URL {
        let sub = configuration.customFolderSubpath
        guard !sub.isEmpty else { return picked }
        let tail = picked.pathComponents.suffix(sub.count).map { $0.lowercased() }
        if tail == sub.map({ $0.lowercased() }) { return picked }
        return sub.reduce(picked) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    // MARK: iCloud container (never on the main thread)

    private func ubiquityRoot() async -> URL? {
        let (cached, task) = ubiquity.withLock { state -> (URL??, Task<URL?, Never>?) in
            if let resolved = state.resolved { return (.some(resolved), nil) }
            if let task = state.task { return (nil, task) }
            let lookup = ubiquityLookup
            let task = Task.detached(priority: .utility) { lookup() }
            state.task = task
            return (nil, task)
        }
        if let cached { return cached }
        let value = await task?.value
        ubiquity.withLock { state in
            state.resolved = .some(value)
            state.task = nil
        }
        return value
    }

    private func cachedUbiquityRoot() -> URL? {
        let (value, shouldStart) = ubiquity.withLock { state -> (URL?, Bool) in
            if let resolved = state.resolved { return (resolved, false) }
            return (nil, state.task == nil)
        }
        if shouldStart { Task.detached(priority: .utility) { [self] in _ = await ubiquityRoot() } }
        return value
    }

    /// The real lookup: `<container>/Documents`, or `nil` when iCloud Drive is off or the container
    /// root is a file. Blocking IPC to the iCloud daemon; call only off the main thread.
    private static func systemUbiquityDocuments(containerIdentifier: String?) -> URL? {
        guard let root = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier) else { return nil }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            return nil
        }
        return root.appendingPathComponent("Documents", isDirectory: true)
    }

    // MARK: Files

    private static func files(in folder: URL, parseDate: (@Sendable (String) -> Date?)?) -> [BackupFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [BackupFile] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            let date: Date
            if let parseDate {
                guard let parsed = parseDate(name) else { continue }
                date = parsed
            } else {
                date = values?.contentModificationDate ?? .distantPast
            }
            result.append(BackupFile(url: url, name: name, date: date, size: Int64(values?.fileSize ?? 0)))
        }
        return result.sorted { $0.date != $1.date ? $0.date > $1.date : $0.name > $1.name }
    }

    // MARK: Records

    private func encode<T: Encodable>(_ value: T, key: String) {
        persistence.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        persistence.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
