import Foundation
import UserNotifications

/// One notification, always booked ahead. Each good check moves it forward, so it
/// appears when checks have stopped, even if this app is not running.
enum Reminder {
    static let run = "run", snooze = "snooze"
    private static let category = "no-check"
    /// Made-up data gets its own reminder.
    private static let id = LaunchOptions.current.usesRealData ? "no-check" : "no-check-demo"
    private static var center: UNUserNotificationCenter { .current() }

    static func register() {
        center.setNotificationCategories([UNNotificationCategory(identifier: category, actions: [
            UNNotificationAction(identifier: run, title: "Run now"),
            UNNotificationAction(identifier: snooze, title: "Remind me tomorrow"),
        ], intentIdentifiers: [])])
    }

    static func askPermission() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    static func isDenied() async -> Bool { await center.notificationSettings().authorizationStatus == .denied }

    /// The day the booked reminder will appear.
    static func booked() async -> Date? {
        let request = await center.pendingNotificationRequests().first { $0.identifier == id }
        return (request?.content.userInfo["fires"] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// Replaces the booked reminder and clears one that is showing.
    static func book(lastCheck: Date, days: Int, now: Date = Date()) async {
        await book(at: max(lastCheck.addingTimeInterval(Double(days) * 86_400), now.addingTimeInterval(60)), lastCheck: lastCheck, now: now)
    }

    static func remindTomorrow(lastCheck: Date) async {
        await book(at: Date().addingTimeInterval(86_400), lastCheck: lastCheck, now: Date())
    }

    private static func book(at date: Date, lastCheck: Date, now: Date) async {
        cancel()
        let days = max(1, Int((date.timeIntervalSince(lastCheck) / 86_400).rounded()))
        let content = UNMutableNotificationContent()
        content.title = days == 1 ? "No check in a day" : "No check in \(days) days"
        content.body = "Messages since \(lastCheck.formatted(.dateTime.month(.abbreviated).day())) are not archived yet. Run a check before deleting any."
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["fires": date.timeIntervalSince1970]
        // A date, not a countdown, so time spent asleep counts.
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
    }

    static func cancel() {
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }
}
