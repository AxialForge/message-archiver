import Foundation

/// Decides when a check is due. One rule covers launch, wake and the timer: if a check is overdue, run it.
public struct CheckSchedule: Equatable, Sendable {
    /// Seconds between checks. Nil means only when the user asks.
    public var interval: TimeInterval?
    public var isPaused: Bool
    /// A failed or interrupted check is tried again after this long, or sooner if the interval is shorter.
    public static let retry: TimeInterval = 15 * 60

    public init(interval: TimeInterval?, isPaused: Bool = false) {
        self.interval = interval
        self.isPaused = isPaused
    }

    public struct Attempt: Equatable, Sendable {
        public let startedAt: Date, succeeded: Bool
        public init(startedAt: Date, succeeded: Bool) {
            self.startedAt = startedAt
            self.succeeded = succeeded
        }
    }

    /// Nil: no automatic check is coming.
    public func next(after last: Attempt?, now: Date) -> Date? {
        guard let interval, !isPaused else { return nil }
        // A check in the future means the clock was changed. Do not wait for it to catch up.
        guard let last, last.startedAt <= now else { return now }
        return last.startedAt.addingTimeInterval(last.succeeded ? interval : min(interval, Self.retry))
    }

    public func isDue(after last: Attempt?, now: Date) -> Bool { next(after: last, now: now).map { $0 <= now } ?? false }
}
