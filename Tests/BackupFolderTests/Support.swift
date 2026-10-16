import Foundation
import Synchronization
@testable import BackupFolder

final class MemoryPersistence: BackupFolderPersistence {
    private let values = Mutex<[String: Data]>([:])
    func data(forKey key: String) -> Data? { values.withLock { $0[key] } }
    func set(_ data: Data?, forKey key: String) { values.withLock { $0[key] = data } }
    var keys: Set<String> { values.withLock { Set($0.keys) } }
}

struct FakeBookmarkError: Error {}

/// Scripted bookmarks: tokens map to folders, can go stale or stop resolving; start/stop calls are counted.
final class FakeBookmarking: SecurityScopedBookmarking {
    private struct State {
        var entries: [String: (url: URL, stale: Bool, resolvable: Bool)] = [:]
        var counter = 0
        var starts = 0
        var stops = 0
        var mintFails = false
    }
    private let state = Mutex(State())

    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
    func setMintFails(_ value: Bool) { state.withLock { $0.mintFails = value } }

    func mint(for url: URL) throws -> Data {
        try state.withLock { s in
            if s.mintFails { throw FakeBookmarkError() }
            s.counter += 1
            let token = "token-\(s.counter)"
            s.entries[token] = (url, false, true)
            return Data(token.utf8)
        }
    }

    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        try state.withLock { s in
            guard let entry = s.entries[String(decoding: data, as: UTF8.self)], entry.resolvable else { throw FakeBookmarkError() }
            return (entry.url, entry.stale)
        }
    }

    func startAccess(_ url: URL) -> Bool { state.withLock { $0.starts += 1; return true } }
    func stopAccess(_ url: URL) { state.withLock { $0.stops += 1 } }

    func markUnresolvable(_ data: Data) {
        state.withLock { s in
            let token = String(decoding: data, as: UTF8.self)
            s.entries[token]?.resolvable = false
        }
    }

    func markStale(_ data: Data) {
        state.withLock { s in
            let token = String(decoding: data, as: UTF8.self)
            s.entries[token]?.stale = true
        }
    }
}

/// A temp directory per test, removed on deinit.
final class Sandbox {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("backupfolder-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func names(in url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }
}

/// `app-yyyyMMdd.zip` -> that day at noon UTC.
let parseTestName: @Sendable (String) -> Date? = { name in
    guard name.hasPrefix("app-"), name.hasSuffix(".zip") else { return nil }
    let stamp = String(name.dropFirst(4).dropLast(4))
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyyMMdd"
    guard let day = f.date(from: stamp), f.string(from: day) == stamp else { return nil }
    return day.addingTimeInterval(12 * 3600)
}

var utcCalendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

func day(_ stamp: String) -> Date { parseTestName("app-\(stamp).zip")! }
