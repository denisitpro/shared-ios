import Foundation

/// Everything app-specific about a backup destination. File names, formats,
/// retention numbers, copy strings and accessibility ids are NOT here: the app
/// owns them and passes them per call.
public struct BackupFolderConfiguration: Sendable {
    /// Where backups go when the user has not picked a folder, in preference order.
    public enum DefaultLocation: Sendable, Equatable {
        /// The app's iCloud ubiquity container (`<container>/Documents/<defaultSubpath>`),
        /// used only when iCloud Drive is signed in and the container resolves.
        case iCloud
        /// The app's own `Documents/<defaultSubpath>` (Files › On My iPhone when file sharing is on).
        case appDocuments
    }

    /// What happens when the user HAS picked a folder and it cannot be used.
    /// There is no default on purpose: the app must decide, and a silent
    /// "backups stopped" is never one of the options (finsumo#575).
    public enum UnavailableFolderPolicy: Sendable, Equatable {
        /// Refuse: `write` throws `BackupFolderError.unavailable(reason)` and nothing is
        /// written anywhere else. The app shows `status()` / `lastFailure()`.
        case fail
        /// Write into the first working default location instead and flag the result
        /// (`WriteResult.fallbackReason`, `BackupFolderStatus.unavailable(_, fallback:)`).
        /// With no `defaultLocations` this behaves like `.fail`.
        case fallBackToDefaultLocation
    }

    /// Prefix for every persisted key: `<keyPrefix>backupFolderBookmark` and friends
    /// (see `BackupFolderStore.Keys`). Pick the prefix that reproduces the app's existing key.
    public var keyPrefix: String
    public var defaultLocations: [DefaultLocation]
    /// Folders under the default location root (finsumo: `["backup", "finsumo"]`). Keep them lowercase.
    public var defaultSubpath: [String]
    /// Folders appended under the user-picked folder, unless the pick already ends with exactly
    /// these components. Empty = write straight into the picked folder.
    public var customFolderSubpath: [String]
    /// First segment of the human path for the app's own Documents ("On My iPhone › <name> › ...").
    public var appFolderName: String
    public var unavailableFolderPolicy: UnavailableFolderPolicy
    /// Forces every write, list and prune into this folder and bypasses bookmark and defaults. For
    /// UI tests (the app derives it from its own launch argument); `nil` in production.
    public var overrideRoot: URL?
    /// Roots whose contents die with the app. A picked folder inside one is reported with
    /// `Destination.isInsideApp`. Default: the home directory on iOS, none on macOS.
    public var appContainerRoots: [URL]
    /// The words in `Destination.displayPath`; pass the app's localized strings.
    public var labels: DisplayLabels

    public init(
        keyPrefix: String = "",
        defaultLocations: [DefaultLocation],
        defaultSubpath: [String] = [],
        customFolderSubpath: [String] = [],
        appFolderName: String = BackupFolderConfiguration.bundleAppName(),
        unavailableFolderPolicy: UnavailableFolderPolicy,
        overrideRoot: URL? = nil,
        appContainerRoots: [URL] = BackupFolderConfiguration.defaultAppContainerRoots(),
        labels: DisplayLabels = .english
    ) {
        self.labels = labels
        self.keyPrefix = keyPrefix
        self.defaultLocations = defaultLocations
        self.defaultSubpath = defaultSubpath
        self.customFolderSubpath = customFolderSubpath
        self.appFolderName = appFolderName
        self.unavailableFolderPolicy = unavailableFolderPolicy
        self.overrideRoot = overrideRoot
        self.appContainerRoots = appContainerRoots
    }

    /// `CFBundleDisplayName`, then `CFBundleName`, as Files itself resolves the app's folder name.
    public static func bundleAppName() -> String {
        let info = Bundle.main.infoDictionary
        if let name = info?["CFBundleDisplayName"] as? String, !name.isEmpty { return name }
        if let name = info?["CFBundleName"] as? String, !name.isEmpty { return name }
        return "App"
    }

    public static func defaultAppContainerRoots() -> [URL] {
        #if os(iOS)
        [URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)]
        #else
        []
        #endif
    }
}

/// Where a backup lives (or would live) right now.
public struct Destination: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable { case iCloud, local, custom }

    /// Final folder, including the requested subfolder.
    public var url: URL
    /// The destination root, without the subfolder.
    public var root: URL
    public var kind: Kind
    /// Human path of the ROOT as Files shows it, e.g. `iCloud Drive › backup › finsumo`.
    /// Words come from `BackupFolderConfiguration.labels` (English by default).
    public var displayPath: String
    /// `kind == .custom` and the folder lies under `appContainerRoots`: it is deleted with the app.
    public var isInsideApp: Bool
    /// Set when the user's folder was unusable and this default location was used instead.
    public var fallbackReason: UnavailableReason?

    public init(
        url: URL, root: URL, kind: Kind, displayPath: String,
        isInsideApp: Bool = false, fallbackReason: UnavailableReason? = nil
    ) {
        self.url = url
        self.root = root
        self.kind = kind
        self.displayPath = displayPath
        self.isInsideApp = isInsideApp
        self.fallbackReason = fallbackReason
    }

    /// `displayPath › fileName`, for "saved to ..." messages.
    public func fullDisplayPath(fileName: String) -> String { "\(displayPath) › \(fileName)" }
}

/// Why a user-picked folder cannot be used.
public enum UnavailableReason: Sendable, Equatable, Codable {
    /// The stored bookmark no longer resolves (folder deleted, drive or account removed).
    case bookmarkNotResolving(String)
    /// The bookmark resolved but the folder is gone or is not a directory.
    case folderMissing
    /// The folder was moved to a Trash (Finder "delete" moves it): it would vanish on Empty Trash.
    case inTrash
    /// The folder exists but creating directories or writing in it failed.
    case notWritable(String)

    public var message: String {
        switch self {
        case .bookmarkNotResolving(let detail): "The chosen backup folder can no longer be opened (\(detail))."
        case .folderMissing: "The chosen backup folder no longer exists."
        case .inTrash: "The chosen backup folder is in the Trash."
        case .notWritable(let detail): "The chosen backup folder is not writable (\(detail))."
        }
    }
}

/// Health of the destination, for the Settings row and any "backups stopped" banner.
public enum BackupFolderStatus: Sendable, Equatable {
    /// No folder picked and no default location configured: nothing will be written.
    case noDestination
    /// Backups would be written here.
    case ready(Destination)
    /// A folder was picked but cannot be used. `fallback` is where writes would go instead under
    /// `.fallBackToDefaultLocation`, `nil` under `.fail` (nothing is written).
    case unavailable(UnavailableReason, fallback: Destination?)
}

public enum BackupFolderError: Error, Equatable, Sendable, LocalizedError {
    case noDestination
    case unavailable(UnavailableReason)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDestination: "No backup folder is chosen."
        case .unavailable(let reason): reason.message
        case .writeFailed(let detail): "The backup could not be written (\(detail))."
        }
    }
}

public struct WriteResult: Sendable, Equatable {
    public var destination: Destination
    public var fileURL: URL
    /// `true` when the user's folder was unusable and a default location took the file.
    public var usedFallback: Bool { destination.fallbackReason != nil }
    public var fallbackReason: UnavailableReason? { destination.fallbackReason }
}

/// A backup file found in a destination folder.
public struct BackupFile: Sendable, Equatable {
    public var url: URL
    public var name: String
    /// Parsed from the name by the app's parser; the modification date when no parser was given.
    public var date: Date
    public var size: Int64

    public init(url: URL, name: String, date: Date, size: Int64) {
        self.url = url
        self.name = name
        self.date = date
        self.size = size
    }
}

/// The last successful write, persisted for a "Last backup" row.
public struct LastBackup: Sendable, Equatable, Codable {
    public var date: Date
    public var fileName: String
    public var displayPath: String

    public init(date: Date, fileName: String, displayPath: String) {
        self.date = date
        self.fileName = fileName
        self.displayPath = displayPath
    }
}

/// The last failed write; cleared by the next successful one. Lets the app show that backups
/// stopped even when the failing writer (an auto backup) has no UI.
public struct BackupFailure: Sendable, Equatable, Codable {
    public var date: Date
    public var message: String
}
