/// Counts consecutive taps toward a secret action (developer mode).
public struct TapCounter: Sendable, Equatable {
    public let threshold: Int
    public private(set) var count = 0

    public init(threshold: Int = 7) {
        self.threshold = max(1, threshold)
    }

    /// Registers a tap. Returns `true` (and resets) when the threshold is reached.
    public mutating func registerTap() -> Bool {
        count += 1
        guard count >= threshold else { return false }
        count = 0
        return true
    }
}
