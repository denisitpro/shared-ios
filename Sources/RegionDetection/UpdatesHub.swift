import Foundation
import Synchronization

/// Fan-out of values to any number of `AsyncStream` subscribers.
final class UpdatesHub<Element: Sendable>: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Element>.Continuation]>([:])

    func makeStream() -> AsyncStream<Element> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations.withLock { $0[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.continuations.withLock { $0[id] = nil }
            }
        }
    }

    func yield(_ element: Element) {
        let all = continuations.withLock { Array($0.values) }
        for continuation in all { continuation.yield(element) }
    }
}
