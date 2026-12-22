import ArchiveCore
import Foundation
import Observation
import SwiftUI

/// The user's choices. Saved as they are made.
@MainActor @Observable
final class AppSettings {
    enum Interval: Int, CaseIterable, Identifiable {
        case quarterHour = 900, fiveMinutes = 300, minute = 60, day = 86_400, never = 0
        var id: Self { self }
        var name: String {
            switch self {
            case .quarterHour: "Every 15 minutes"
            case .fiveMinutes: "Every 5 minutes"
            case .minute: "Every minute"
            case .day: "Once a day"
            case .never: "Only when I ask"
            }
        }
    }

    var interval: Interval { didSet { defaults.set(interval.rawValue, forKey: "checkInterval") } }
    var isPaused: Bool { didSet { defaults.set(isPaused, forKey: "checksPaused") } }
    var copiesLargeMediaOnBattery: Bool { didSet { defaults.set(copiesLargeMediaOnBattery, forKey: "largeMediaOnBattery") } }
    /// 0 means never.
    var reminderDays: Int { didSet { defaults.set(reminderDays, forKey: "reminderDays") } }

    var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: "theme"); theme.apply() } }
    var bubbleColor: BubbleColor { didSet { defaults.set(bubbleColor.rawValue, forKey: "bubbleColor") } }
    /// Which columns the call list shows, in what order and how wide.
    var callColumns: TableColumnCustomization<CallItem> { didSet { defaults.set(try? JSONEncoder().encode(callColumns), forKey: "callColumns") } }
    /// Apple's own fields the user added as columns.
    var callFieldColumns: [String] { didSet { defaults.set(callFieldColumns, forKey: "callFieldColumns") } }

    var schedule: CheckSchedule { CheckSchedule(interval: interval == .never ? nil : TimeInterval(interval.rawValue), isPaused: isPaused) }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        interval = (defaults.object(forKey: "checkInterval") as? Int).flatMap(Interval.init) ?? .quarterHour
        isPaused = defaults.bool(forKey: "checksPaused")
        copiesLargeMediaOnBattery = defaults.bool(forKey: "largeMediaOnBattery")
        theme = defaults.string(forKey: "theme").flatMap(Theme.init) ?? .system
        bubbleColor = defaults.string(forKey: "bubbleColor").flatMap(BubbleColor.init) ?? .blue
        callColumns = defaults.data(forKey: "callColumns").flatMap { try? JSONDecoder().decode(TableColumnCustomization<CallItem>.self, from: $0) } ?? .init()
        callFieldColumns = defaults.stringArray(forKey: "callFieldColumns") ?? []
        reminderDays = defaults.object(forKey: "reminderDays") as? Int ?? 3
    }
}
