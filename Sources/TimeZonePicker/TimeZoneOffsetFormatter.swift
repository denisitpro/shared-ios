import Foundation

/// Formats a UTC offset given in seconds as `GMT±N` / `UTC±N`.
///
/// Pure and locale-free: it never reads the device locale or time zone.
/// Whole hours print without minutes (`+3`), others with them (`+5:30`,
/// `+5:45`, `-2:30`); zero prints `+0`. Sub-minute remainders are dropped.
public enum TimeZoneOffsetFormatter {
    /// `GMT+3`, `GMT+5:30`, `GMT-2:30`, `GMT+0`.
    public static func gmt(seconds: Int) -> String { "GMT" + compact(seconds: seconds) }

    /// `UTC+3`, `UTC+5:30`, `UTC-2:30`, `UTC+0`.
    public static func utc(seconds: Int) -> String { "UTC" + compact(seconds: seconds) }

    /// The signed part shared by both labels: `+3`, `+5:30`, `-2:30`, `+0`.
    public static func compact(seconds: Int) -> String {
        let totalMinutes = abs(seconds) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        let sign = seconds < 0 && totalMinutes > 0 ? "-" : "+"
        guard minutes != 0 else { return "\(sign)\(hours)" }
        return "\(sign)\(hours):" + (minutes < 10 ? "0\(minutes)" : "\(minutes)")
    }
}
