import Foundation

/// Files-app breadcrumbs derived from a folder URL (iOS exposes no provider display name).
public enum BackupFolderDisplay {
    /// True when `url` is `root` or lies under it, by whole components, symlink-resolved (so the
    /// Simulator's `/var` vs `/private/var` cannot hide a match).
    public static func isInside(_ url: URL, of root: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// The folder as Files shows it, storage root first:
    /// - `…/com~apple~CloudDocs/…` is iCloud Drive's own root.
    /// - `…/Mobile Documents/iCloud~a~b/Documents/…` is an app's iCloud folder: *iCloud Drive › b*.
    /// - `…/CloudStorage/<Provider>-<account>/…` names the provider before the first dash.
    /// - `…/com.apple.filesystems.UserFS.FileProvider/…` and `…/File Provider Storage/…` are On My iPhone.
    /// - Under `appContainer`, the app's folder on On My iPhone relative to its `Documents`.
    /// - Anything else: the last four components.
    public static func path(
        for url: URL, appContainer: URL? = nil, appFolderName: String = BackupFolderConfiguration.bundleAppName()
    ) -> String {
        let sep = " › "
        let parts = url.standardizedFileURL.pathComponents.filter { $0 != "/" }
        func after(_ index: Int) -> [String] { Array(parts.dropFirst(index + 1)) }

        if let i = parts.firstIndex(of: "com~apple~CloudDocs") {
            return (["iCloud Drive"] + after(i)).joined(separator: sep)
        }
        if let i = parts.firstIndex(of: "Mobile Documents"), parts.indices.contains(i + 1) {
            let app = parts[i + 1].split(separator: "~").last.map(String.init) ?? parts[i + 1]
            var rest = after(i + 1)
            if rest.first == "Documents" { rest.removeFirst() }
            return (["iCloud Drive", app] + rest).joined(separator: sep)
        }
        if let i = parts.firstIndex(of: "CloudStorage"), parts.indices.contains(i + 1) {
            let provider = parts[i + 1].split(separator: "-", maxSplits: 1).first.map(String.init) ?? parts[i + 1]
            return ([provider] + after(i + 1)).joined(separator: sep)
        }
        if let i = parts.firstIndex(of: "com.apple.filesystems.UserFS.FileProvider") {
            return (["On My iPhone"] + after(i)).joined(separator: sep)
        }
        if let i = parts.firstIndex(of: "File Provider Storage") {
            return (["On My iPhone"] + after(i)).joined(separator: sep)
        }
        if let appContainer, isInside(url, of: appContainer) {
            let base = appContainer.resolvingSymlinksInPath().standardizedFileURL.pathComponents.count
            var rest = Array(url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.dropFirst(base))
            if let d = rest.firstIndex(of: "Documents") { rest = Array(rest.dropFirst(d + 1)) }
            return (["On My iPhone", appFolderName] + rest).joined(separator: sep)
        }
        return (["…"] + parts.suffix(4)).joined(separator: sep)
    }
}
