import Foundation
import Synchronization
import Testing
import TestSupport
@testable import BackupFolder

/// A store wired to temp directories and fakes.
private struct Harness {
    let sandbox: Sandbox
    let documents: URL
    let persistence = MemoryPersistence()
    let bookmarks = FakeBookmarking()
    let store: BackupFolderStore

    init(
        policy: BackupFolderConfiguration.UnavailableFolderPolicy = .fail,
        defaults: [BackupFolderConfiguration.DefaultLocation] = [.appDocuments],
        defaultSubpath: [String] = ["backup", "app"],
        customSubpath: [String] = [],
        prefix: String = "",
        override: URL? = nil,
        ubiquity: (@Sendable () -> URL?)? = nil
    ) throws {
        sandbox = try Sandbox()
        documents = try sandbox.folder("Documents")
        let config = BackupFolderConfiguration(
            keyPrefix: prefix, defaultLocations: defaults, defaultSubpath: defaultSubpath,
            customFolderSubpath: customSubpath, appFolderName: "App",
            unavailableFolderPolicy: policy, overrideRoot: override, appContainerRoots: []
        )
        store = BackupFolderStore(
            configuration: config, persistence: persistence, bookmarking: bookmarks,
            ubiquityLookup: ubiquity ?? { nil }, documentsDirectory: documents
        )
    }

    var defaultFolder: URL { documents.appendingPathComponent("backup/app", isDirectory: true) }

    /// Picks a folder inside the sandbox through the store, like the system picker would.
    func pick(_ name: String = "Picked") throws -> URL {
        let url = try sandbox.folder(name)
        try store.chooseFolder(url)
        return url
    }
}

struct WriteListPruneTests {
    @Test func writesAtomicallyListsNewestFirstAndPrunes() async throws {
        let h = try Harness()
        for stamp in ["20260101", "20260105", "20260110"] {
            try await h.store.write(Data(stamp.utf8), fileName: "app-\(stamp).zip")
        }
        let files = try await h.store.list(parseDate: parseTestName)
        #expect(files.map(\.name) == ["app-20260110.zip", "app-20260105.zip", "app-20260101.zip"])
        #expect(files.first?.size == 8)
        #expect(h.sandbox.names(in: h.defaultFolder).count == 3)

        let deleted = try await h.store.prune(
            policy: RetentionPolicy(maxAgeDays: 7), parseDate: parseTestName,
            now: day("20260111"), calendar: utcCalendar
        )
        #expect(deleted.map(\.lastPathComponent) == ["app-20260101.zip"])
        #expect(h.sandbox.names(in: h.defaultFolder) == ["app-20260105.zip", "app-20260110.zip"])
    }

    @Test func writeRecordsLastBackupOnlyWhenAsked() async throws {
        let h = try Harness()
        try await h.store.write(Data("a".utf8), fileName: "app-20260101.zip", recordAsLastBackup: false)
        #expect(h.store.lastBackup() == nil)
        let result = try await h.store.write(Data("b".utf8), fileName: "app-20260102.zip")
        let last = try #require(h.store.lastBackup())
        #expect(last.fileName == "app-20260102.zip")
        #expect(last.displayPath == "On My iPhone › App › backup › app")
        #expect(result.destination.kind == .local)
        #expect(!result.usedFallback)
    }

    @Test func overwritingTheSameNameReplacesTheFile() async throws {
        let h = try Harness()
        try await h.store.write(Data("old".utf8), fileName: "app-20260101.zip")
        try await h.store.write(Data("newer".utf8), fileName: "app-20260101.zip")
        let files = try await h.store.list(parseDate: parseTestName)
        #expect(files.count == 1)
        #expect(files[0].size == 5)
    }

    @Test func listOfMissingFolderIsEmptyNotAnError() async throws {
        let h = try Harness()
        #expect(try await h.store.list(subfolder: "auto", parseDate: parseTestName).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: h.defaultFolder.appendingPathComponent("auto").path))
    }
}

struct SubfolderTests {
    @Test func subfolderKeepsAutomaticBackupsApartFromManualOnes() async throws {
        let h = try Harness()
        try await h.store.write(Data("m".utf8), fileName: "app-20250101.zip")
        let auto = try await h.store.write(Data("a".utf8), fileName: "app-20250102.zip", subfolder: "auto")
        #expect(auto.destination.url.lastPathComponent == "auto")
        #expect(auto.destination.root == h.defaultFolder)

        // Pruning the subfolder cannot see the old manual backup in the root.
        let deleted = try await h.store.prune(
            subfolder: "auto", policy: RetentionPolicy(maxAgeDays: 7), parseDate: parseTestName,
            now: day("20260601"), calendar: utcCalendar
        )
        #expect(deleted.map(\.lastPathComponent) == ["app-20250102.zip"])
        #expect(h.sandbox.names(in: h.defaultFolder).contains("app-20250101.zip"))
        #expect(try await h.store.list(parseDate: parseTestName).map(\.name) == ["app-20250101.zip"])
    }

    @Test func unrecognizedNamesAreNeverListedOrPruned() async throws {
        let h = try Harness()
        try await h.store.write(Data("x".utf8), fileName: "notes.txt")
        try await h.store.write(Data("x".utf8), fileName: "app-20200101.zip")
        let deleted = try await h.store.prune(
            policy: RetentionPolicy(maxAgeDays: 1), parseDate: parseTestName, now: day("20260601"), calendar: utcCalendar
        )
        #expect(deleted.map(\.lastPathComponent) == ["app-20200101.zip"])
        #expect(h.sandbox.names(in: h.defaultFolder) == ["notes.txt"])
    }
}

struct RetentionTests {
    private func files(_ stamps: [String]) -> [BackupFile] {
        stamps.map { BackupFile(url: URL(fileURLWithPath: "/x/app-\($0).zip"), name: "app-\($0).zip", date: day($0), size: 1) }
    }

    @Test func ageBoundaryDayItselfIsPurged() {
        // now = 20260108 noon; cutoff = 20260101 noon; a file dated exactly then is purged.
        let policy = RetentionPolicy(maxAgeDays: 7)
        let expired = policy.expired(from: files(["20260101", "20260102"]), now: day("20260108"), calendar: utcCalendar)
        #expect(expired.map(\.name) == ["app-20260101.zip"])
    }

    @Test func keepNewestCountDeletesTheRest() {
        let policy = RetentionPolicy(maxCount: 2)
        let expired = policy.expired(from: files(["20260101", "20260103", "20260102", "20260104"]), now: day("20260110"))
        #expect(Set(expired.map(\.name)) == ["app-20260101.zip", "app-20260102.zip"])
    }

    @Test func minimumKeptSurvivesAgeEvenWhenEverythingIsOld() {
        let policy = RetentionPolicy(maxAgeDays: 7, minimumKept: 2)
        let expired = policy.expired(from: files(["20250101", "20250102", "20250103"]), now: day("20260601"), calendar: utcCalendar)
        #expect(expired.map(\.name) == ["app-20250101.zip"])
    }

    @Test func ageAndCountCombine() {
        let policy = RetentionPolicy(maxAgeDays: 30, maxCount: 3)
        let list = files(["20260101", "20260102", "20260103", "20260104", "20260105"])
        // all within 30 days of 20260110: only the count rule removes the two oldest
        let expired = policy.expired(from: list, now: day("20260110"), calendar: utcCalendar)
        #expect(Set(expired.map(\.name)) == ["app-20260101.zip", "app-20260102.zip"])
    }

    @Test func emptyPolicyAndEmptyListDeleteNothing() {
        #expect(RetentionPolicy().expired(from: files(["20200101"]), now: day("20260101")).isEmpty)
        #expect(RetentionPolicy(maxAgeDays: 1).expired(from: [], now: day("20260101")).isEmpty)
    }

    @Test func sameDateTiesAreStable() {
        let tied = ["a", "b", "c"].map { BackupFile(url: URL(fileURLWithPath: "/x/\($0)"), name: $0, date: day("20260101"), size: 1) }
        let expired = RetentionPolicy(maxCount: 1).expired(from: tied, now: day("20260110"))
        #expect(expired.map(\.name) == ["b", "a"])
    }
}

struct CustomFolderTests {
    @Test func writesIntoThePickedFolderAndBalancesAccess() async throws {
        let h = try Harness()
        let picked = try h.pick()
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.kind == .custom)
        #expect(result.destination.root == picked)
        #expect(h.sandbox.names(in: picked) == ["app-20260101.zip"])
        #expect(h.sandbox.names(in: h.defaultFolder).isEmpty)
        #expect(h.bookmarks.starts == h.bookmarks.stops)
        #expect(h.bookmarks.starts > 0)
    }

    @Test func customSubpathIsAppendedUnlessThePickAlreadyEndsWithIt() async throws {
        let h = try Harness(customSubpath: ["backup", "app"])
        let parent = try h.pick("Parent")
        try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(h.sandbox.names(in: parent.appendingPathComponent("backup/app")) == ["app-20260101.zip"])

        let exact = try h.sandbox.folder("Drive/Backup/App")
        try h.store.chooseFolder(exact)
        try await h.store.write(Data("y".utf8), fileName: "app-20260102.zip")
        #expect(h.sandbox.names(in: exact) == ["app-20260102.zip"])
    }

    @Test func clearingTheFolderReturnsToTheDefaultLocation() async throws {
        let h = try Harness()
        _ = try h.pick()
        #expect(h.store.hasCustomFolder)
        h.store.clearCustomFolder()
        #expect(!h.store.hasCustomFolder)
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.kind == .local)
    }

    @Test func mintFailureIsThrownAndStoresNothing() throws {
        let h = try Harness()
        h.bookmarks.setMintFails(true)
        #expect(throws: FakeBookmarkError.self) { try h.store.chooseFolder(h.sandbox.root) }
        #expect(!h.store.hasCustomFolder)
        #expect(h.bookmarks.starts == h.bookmarks.stops)
    }

    @Test func pickInsideTheAppContainerIsFlagged() async throws {
        let sandbox = try Sandbox()
        let docs = try sandbox.folder("Documents")
        let outside = try Sandbox()
        let config = BackupFolderConfiguration(
            defaultLocations: [], unavailableFolderPolicy: .fail, appContainerRoots: [sandbox.root]
        )
        let bookmarks = FakeBookmarking()
        let store = BackupFolderStore(
            configuration: config, persistence: MemoryPersistence(), bookmarking: bookmarks, documentsDirectory: docs
        )
        try store.chooseFolder(docs)
        guard case .ready(let inside) = await store.status() else { Issue.record("expected ready"); return }
        #expect(inside.isInsideApp)
        try store.chooseFolder(outside.root)
        guard case .ready(let other) = await store.status() else { Issue.record("expected ready"); return }
        #expect(!other.isInsideApp)
    }

    @Test func overrideRootBypassesEverything() async throws {
        let target = try Sandbox()
        let h = try Harness(override: target.root.appendingPathComponent("redirect", isDirectory: true))
        _ = try h.pick()
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.root.lastPathComponent == "redirect")
        #expect(target.names(in: target.root.appendingPathComponent("redirect")) == ["app-20260101.zip"])
        #expect(h.sandbox.names(in: h.defaultFolder).isEmpty)
    }
}

struct UnavailableFolderTests {
    @Test func unresolvableBookmarkIsReportedNotSilentUnderFail() async throws {
        let h = try Harness(policy: .fail)
        _ = try h.pick()
        h.bookmarks.markUnresolvable(try #require(h.persistence.data(forKey: h.store.keys.bookmark)))

        guard case .unavailable(let reason, let fallback) = await h.store.status() else {
            Issue.record("status must be .unavailable"); return
        }
        if case .bookmarkNotResolving = reason {} else { Issue.record("wrong reason \(reason)") }
        #expect(fallback == nil)
        if case .unavailable = h.store.cachedStatus() {} else { Issue.record("cachedStatus must agree") }

        await #expect(throws: BackupFolderError.self) {
            try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        }
        // Nothing written anywhere else, and the failure is persisted for a banner.
        #expect(h.sandbox.names(in: h.defaultFolder).isEmpty)
        let failure = try #require(h.store.lastFailure())
        #expect(!failure.message.isEmpty)
        await #expect(throws: BackupFolderError.self) { try await h.store.list(parseDate: parseTestName) }
    }

    @Test func fallbackPolicyWritesToDefaultAndFlagsIt() async throws {
        let h = try Harness(policy: .fallBackToDefaultLocation)
        _ = try h.pick()
        h.bookmarks.markUnresolvable(try #require(h.persistence.data(forKey: h.store.keys.bookmark)))

        guard case .unavailable(_, let fallback?) = await h.store.status() else {
            Issue.record("expected .unavailable with a fallback"); return
        }
        #expect(fallback.kind == .local)

        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.usedFallback)
        if case .bookmarkNotResolving? = result.fallbackReason {} else { Issue.record("reason must be carried") }
        #expect(h.sandbox.names(in: h.defaultFolder) == ["app-20260101.zip"])
        // The state is not hidden by the successful fallback write: the status still says unavailable.
        if case .unavailable = await h.store.status() {} else { Issue.record("status must stay unavailable") }
        #expect(h.store.lastFailure() == nil)
    }

    @Test func fallbackPolicyWithoutDefaultLocationsBehavesLikeFail() async throws {
        let h = try Harness(policy: .fallBackToDefaultLocation, defaults: [])
        _ = try h.pick()
        h.bookmarks.markUnresolvable(try #require(h.persistence.data(forKey: h.store.keys.bookmark)))
        await #expect(throws: BackupFolderError.self) {
            try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        }
    }

    @Test func deletedFolderIsFolderMissing() async throws {
        let h = try Harness()
        let picked = try h.pick()
        try FileManager.default.removeItem(at: picked)
        #expect(await h.store.status() == .unavailable(.folderMissing, fallback: nil))
        do {
            try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
            Issue.record("must throw")
        } catch {
            #expect(error as? BackupFolderError == .unavailable(.folderMissing))
        }
        #expect(h.bookmarks.starts == h.bookmarks.stops)
    }

    @Test func folderInTheTrashIsUnavailable() async throws {
        let h = try Harness()
        let trashed = try h.sandbox.folder(".Trash/Backups")
        try h.store.chooseFolder(trashed)
        #expect(await h.store.status() == .unavailable(.inTrash, fallback: nil))
        #expect(h.bookmarks.starts == h.bookmarks.stops)
    }

    @Test func notWritableFolderIsUnavailableNotAWriteCrash() async throws {
        let h = try Harness(customSubpath: ["blocked"])
        let picked = try h.pick()
        // A FILE where the custom subpath folder must be created makes createDirectory fail.
        try Data("x".utf8).write(to: picked.appendingPathComponent("blocked"))
        do {
            try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
            Issue.record("must throw")
        } catch {
            guard case .unavailable(.notWritable)? = error as? BackupFolderError else {
                Issue.record("expected unavailable(.notWritable), got \(error)"); return
            }
        }
        #expect(h.store.lastFailure() != nil)
    }

    @Test func nextSuccessfulWriteClearsTheFailureRecord() async throws {
        let h = try Harness()
        let picked = try h.pick()
        let token = try #require(h.persistence.data(forKey: h.store.keys.bookmark))
        h.bookmarks.markUnresolvable(token)
        _ = try? await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(h.store.lastFailure() != nil)
        try h.store.chooseFolder(picked)   // the user re-picks: fresh bookmark
        #expect(h.store.lastFailure() == nil)
        try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(h.store.lastFailure() == nil)
    }

    @Test func noDestinationWhenNothingChosenAndNoDefaults() async throws {
        let h = try Harness(defaults: [])
        #expect(await h.store.status() == .noDestination)
        await #expect(throws: BackupFolderError.noDestination) {
            try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        }
        #expect(h.store.lastFailure() != nil)
    }
}

struct StaleBookmarkTests {
    @Test func staleBookmarkIsRefreshedInPlaceAndStillUsable() async throws {
        let h = try Harness()
        let picked = try h.pick()
        let before = try #require(h.persistence.data(forKey: h.store.keys.bookmark))
        h.bookmarks.markStale(before)

        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.root == picked)
        let after = try #require(h.persistence.data(forKey: h.store.keys.bookmark))
        #expect(after != before)
        // The refreshed bookmark resolves and is no longer stale.
        #expect(try h.bookmarks.resolve(after).isStale == false)
        #expect(h.bookmarks.starts == h.bookmarks.stops)
    }

    @Test func failedRefreshKeepsTheOldBookmarkAndStillWrites() async throws {
        let h = try Harness()
        let picked = try h.pick()
        let before = try #require(h.persistence.data(forKey: h.store.keys.bookmark))
        h.bookmarks.markStale(before)
        h.bookmarks.setMintFails(true)
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.root == picked)
        #expect(h.persistence.data(forKey: h.store.keys.bookmark) == before)
    }
}

struct DefaultLocationTests {
    @Test func iCloudComesFirstWhenAvailable() async throws {
        let cloud = try Sandbox()
        let docsURL = cloud.root.appendingPathComponent("Documents", isDirectory: true)
        let h = try Harness(defaults: [.iCloud, .appDocuments], ubiquity: { docsURL })
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.kind == .iCloud)
        #expect(result.destination.displayPath == "iCloud Drive › backup › app")
        #expect(cloud.names(in: docsURL.appendingPathComponent("backup/app")) == ["app-20260101.zip"])
    }

    @Test func noICloudFallsToAppDocuments() async throws {
        let h = try Harness(defaults: [.iCloud, .appDocuments], ubiquity: { nil })
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.kind == .local)
        #expect(!result.usedFallback)   // a default-order step, not a failed custom folder
    }

    @Test func unwritableICloudContainerFallsToAppDocuments() async throws {
        let cloud = try Sandbox()
        let blocker = cloud.root.appendingPathComponent("Documents")
        try Data("x".utf8).write(to: blocker)   // a file where the container's Documents folder should be
        let h = try Harness(defaults: [.iCloud, .appDocuments], ubiquity: { blocker })
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.kind == .local)
        #expect(h.sandbox.names(in: h.defaultFolder) == ["app-20260101.zip"])
    }

    @Test func ubiquityLookupRunsOnceAndOffTheMainThread() async throws {
        let calls = Mutex<[Bool]>([])
        let h = try Harness(defaults: [.iCloud], ubiquity: {
            calls.withLock { $0.append(Thread.isMainThread) }
            return nil
        })
        _ = await h.store.status()
        _ = await h.store.status()
        _ = try? await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(calls.withLock { $0 } == [false])
        h.store.invalidateICloudCache()
        _ = await h.store.status()
        #expect(calls.withLock { $0 } == [false, false])
    }

    @Test func cachedStatusNeverBlocksAndCatchesUpAfterTheLookup() async throws {
        let cloud = try Sandbox()
        let docsURL = cloud.root.appendingPathComponent("Documents", isDirectory: true)
        let h = try Harness(defaults: [.iCloud, .appDocuments], ubiquity: { docsURL })
        // First call: lookup not finished, reports the local default.
        guard case .ready(let first) = h.store.cachedStatus() else { Issue.record("expected ready"); return }
        #expect(first.kind == .local)
        _ = await h.store.status()   // lookup done
        guard case .ready(let second) = h.store.cachedStatus() else { Issue.record("expected ready"); return }
        #expect(second.kind == .iCloud)
    }
}

struct PersistenceTests {
    @Test func keysAreNamespacedByThePrefix() async throws {
        let h = try Harness(prefix: "app.sigma9.SigmaTracker.")
        _ = try h.pick()
        try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(h.store.keys.bookmark == "app.sigma9.SigmaTracker.backupFolderBookmark")
        #expect(h.persistence.keys.allSatisfy { $0.hasPrefix("app.sigma9.SigmaTracker.") })
        #expect(h.persistence.keys.contains("app.sigma9.SigmaTracker.backupFolderBookmark"))
    }

    @Test func emptyPrefixReproducesTheLegacyBookmarkKey() throws {
        #expect(BackupFolderStore.Keys(prefix: "").bookmark == "backupFolderBookmark")
    }

    @Test func legacyBookmarkUnderTheSameKeyIsPickedUp() async throws {
        let h = try Harness()
        let picked = try h.sandbox.folder("Legacy")
        // An app's pre-existing bookmark, stored by the app itself under the same key.
        h.persistence.set(try h.bookmarks.mint(for: picked), forKey: "backupFolderBookmark")
        #expect(h.store.hasCustomFolder)
        let result = try await h.store.write(Data("x".utf8), fileName: "app-20260101.zip")
        #expect(result.destination.root == picked)
    }

    @Test func recordLastBackupCarriesALegacyRecordOver() throws {
        let h = try Harness()
        let record = LastBackup(date: Date(timeIntervalSince1970: 100), fileName: "old.zip", displayPath: "X")
        h.store.recordLastBackup(record)
        #expect(h.store.lastBackup() == record)
    }

    @Test func userDefaultsPersistenceRoundTrips() {
        let defaults = TestDefaults.make()
        let suite = TestDefaults.domain(of: defaults)
        let p = UserDefaultsBackupPersistence(suiteName: suite)
        withExtendedLifetime(defaults) {
            p.set(Data([1, 2]), forKey: "k")
            #expect(p.data(forKey: "k") == Data([1, 2]))
            p.set(nil, forKey: "k")
            #expect(p.data(forKey: "k") == nil)
        }
    }
}

struct DisplayPathTests {
    private func path(_ s: String, container: String? = nil) -> String {
        BackupFolderDisplay.path(
            for: URL(fileURLWithPath: s), appContainer: container.map { URL(fileURLWithPath: $0) }, appFolderName: "Finsumo"
        )
    }

    @Test func recognizesStorageRoots() {
        #expect(path("/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/backup/finsumo") == "iCloud Drive › backup › finsumo")
        #expect(path("/private/var/mobile/Library/Mobile Documents/iCloud~com~a~b/Documents/backup") == "iCloud Drive › b › backup")
        #expect(path("/private/var/mobile/Library/CloudStorage/Box-Box/backup/finsumo") == "Box › backup › finsumo")
        #expect(path("/private/var/mobile/Library/Application Support/File Provider Storage/Backups") == "On My iPhone › Backups")
        #expect(path("/private/var/mobile/Containers/Data/Application/ABC/Documents/backup/finsumo", container: "/private/var/mobile/Containers/Data/Application/ABC")
            == "On My iPhone › Finsumo › backup › finsumo")
        #expect(path("/a/b/c/d/e/f") == "… › c › d › e › f")
    }

    @Test func customLabelsReplaceEveryUserVisibleWord() async throws {
        let labels = DisplayLabels(localRoot: "Na iPhone", iCloudRoot: "iCloud Disk", unknownRoot: "~", separator: " / ")
        #expect(BackupFolderDisplay.path(
            for: URL(fileURLWithPath: "/x/Mobile Documents/com~apple~CloudDocs/backup"), labels: labels) == "iCloud Disk / backup")
        #expect(BackupFolderDisplay.path(for: URL(fileURLWithPath: "/a/b"), labels: labels) == "~ / a / b")

        let sandbox = try Sandbox()
        let cloud = try Sandbox()
        let cloudRoot = cloud.root
        let config = BackupFolderConfiguration(
            defaultLocations: [.iCloud, .appDocuments], defaultSubpath: ["backup", "app"], appFolderName: "App",
            unavailableFolderPolicy: .fail, overrideRoot: nil, appContainerRoots: [], labels: labels
        )
        let icloud = BackupFolderStore(
            configuration: config, persistence: MemoryPersistence(), bookmarking: FakeBookmarking(),
            ubiquityLookup: { cloudRoot }, documentsDirectory: sandbox.root
        )
        guard case .ready(let c) = await icloud.status() else { Issue.record("expected ready"); return }
        #expect(c.displayPath == "iCloud Disk / backup / app")
        let local = BackupFolderStore(
            configuration: config, persistence: MemoryPersistence(), bookmarking: FakeBookmarking(),
            ubiquityLookup: { nil }, documentsDirectory: sandbox.root
        )
        guard case .ready(let l) = await local.status() else { Issue.record("expected ready"); return }
        #expect(l.displayPath == "Na iPhone / App / backup / app")

        var override = config
        override.overrideRoot = sandbox.root.appendingPathComponent("redirect")
        let redirected = BackupFolderStore(configuration: override, persistence: MemoryPersistence(), bookmarking: FakeBookmarking())
        guard case .ready(let o) = await redirected.status() else { Issue.record("expected ready"); return }
        #expect(o.displayPath == "Na iPhone / App / redirect")
    }

    @Test func defaultLabelsReproduceFinsumoStrings() {
        #expect(DisplayLabels.english == DisplayLabels(localRoot: "On My iPhone", iCloudRoot: "iCloud Drive", unknownRoot: "…", separator: " › "))
    }

    @Test func insideComparesWholeComponents() {
        #expect(BackupFolderDisplay.isInside(URL(fileURLWithPath: "/a/b/c"), of: URL(fileURLWithPath: "/a/b")))
        #expect(!BackupFolderDisplay.isInside(URL(fileURLWithPath: "/a/bc"), of: URL(fileURLWithPath: "/a/b")))
    }
}
