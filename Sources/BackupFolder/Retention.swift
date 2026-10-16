import Foundation

/// Which backups to delete. All limits are optional and combine: a file is deleted when it is
/// older than `maxAgeDays` OR ranks beyond the `maxCount` newest, unless it is among the
/// `minimumKept` newest, which are never deleted (so a long outage of the writer cannot age the
/// last good backups away).
public struct RetentionPolicy: Sendable, Equatable {
    /// Files dated `maxAgeDays` or more before `now` are deleted: the boundary itself goes,
    /// as in finsumo and sigma-tracker.
    public var maxAgeDays: Int?
    public var maxCount: Int?
    public var minimumKept: Int

    public init(maxAgeDays: Int? = nil, maxCount: Int? = nil, minimumKept: Int = 0) {
        self.maxAgeDays = maxAgeDays
        self.maxCount = maxCount
        self.minimumKept = minimumKept
    }

    /// The files this policy deletes. Pure: no file system.
    public func expired(
        from files: [BackupFile], now: Date = Date(), calendar: Calendar = .current
    ) -> [BackupFile] {
        let newestFirst = files.sorted { $0.date != $1.date ? $0.date > $1.date : $0.name > $1.name }
        let cutoff = maxAgeDays.flatMap { calendar.date(byAdding: .day, value: -$0, to: now) }
        var expired: [BackupFile] = []
        for (rank, file) in newestFirst.enumerated() {
            if rank < minimumKept { continue }
            let tooOld = cutoff.map { file.date <= $0 } ?? false
            let tooMany = maxCount.map { rank >= $0 } ?? false
            if tooOld || tooMany { expired.append(file) }
        }
        return expired
    }
}
