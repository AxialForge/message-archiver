import Foundation

/// When the window locks. It guards the window only: background checks go on.
public enum LockRule: String, CaseIterable, Sendable {
    case fiveMinutes = "5min", oneMinute = "1min", closingWindow = "close", never

    /// Anything missing or unreadable locks. Tampering must not open the archive.
    public init(stored: String?) { self = stored.flatMap(Self.init(rawValue:)) ?? .fiveMinutes }

    public enum Event: Sendable {
        case launched, windowClosed
        /// The Mac slept, its screen locked, or another user took over.
        case leftMac
    }

    public func locks(on event: Event) -> Bool {
        switch event {
        case .launched, .leftMac: self != .never
        case .windowClosed: self == .closingWindow
        }
    }

    /// Seconds without use before it locks. Nil: time alone does not lock it.
    public var idleLimit: TimeInterval? {
        switch self {
        case .fiveMinutes: 300
        case .oneMinute: 60
        case .closingWindow, .never: nil
        }
    }

    /// Changing to a looser rule needs the owner. `closingWindow` can stay open for hours, so it is looser than any time limit.
    public func isLooser(than other: LockRule) -> Bool {
        let order: [LockRule] = [.oneMinute, .fiveMinutes, .closingWindow, .never]
        return order.firstIndex(of: self)! > order.firstIndex(of: other)!
    }
}
