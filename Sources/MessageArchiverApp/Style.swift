import AppKit
import SwiftUI

/// System colors, so the app follows light, dark, contrast and accent settings by itself.
/// Only the message bubbles have colors of their own.
enum Palette {
    static let received = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 0.23, green: 0.23, blue: 0.24, alpha: 1) : NSColor(srgbRed: 0.9, green: 0.9, blue: 0.915, alpha: 1)
    })
    static let sentSMS = Color(red: 0.122, green: 0.478, blue: 0.216)
    static let warningText = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0.8, blue: 0.45, alpha: 1) : NSColor(srgbRed: 0.55, green: 0.3, blue: 0, alpha: 1)
    })
    static let warning = Color.orange.opacity(0.15)
}

enum BubbleColor: String, CaseIterable, Identifiable {
    case blue, accent, graphite
    var id: Self { self }
    var name: LocalizedStringKey {
        switch self {
        case .blue: "Blue"
        case .accent: "macOS accent color"
        case .graphite: "Graphite"
        }
    }
    var fill: Color {
        switch self {
        case .blue: Color(red: 0.043, green: 0.373, blue: 0.816)
        case .accent: Color(nsColor: .controlAccentColor)
        case .graphite: Color(red: 0.32, green: 0.32, blue: 0.35)
        }
    }
    /// A yellow accent needs dark text.
    var text: Color { self == .accent ? Color(nsColor: .alternateSelectedControlTextColor) : .white }
}

enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var name: LocalizedStringKey {
        switch self {
        case .system: "Match macOS"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension Date { init(ms: Int64) { self.init(timeIntervalSince1970: Double(ms) / 1000) } }

enum Format {
    static func time(_ ms: Int64) -> String { Date(ms: ms).formatted(date: .omitted, time: .shortened) }
    static func shortDate(_ ms: Int64) -> String { Date(ms: ms).formatted(.dateTime.month(.abbreviated).day()) }
    static func longDate(_ ms: Int64) -> String { Date(ms: ms).formatted(date: .long, time: .omitted) }

    static func day(_ ms: Int64) -> String {
        let d = Date(ms: ms)
        if ms <= 0 { return "Unknown date" }
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(date: .complete, time: .omitted)
    }

    /// "9:32 PM" today, "Fri" this week, then a date.
    static func brief(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let d = Date(ms: ms), age = Date().timeIntervalSince(d)
        if Calendar.current.isDateInToday(d) { return time(ms) }
        if age > 0, age < 6 * 86_400 { return d.formatted(.dateTime.weekday(.abbreviated)) }
        return d.formatted(date: .numeric, time: .omitted)
    }

    static func moment(_ ms: Int64) -> String {
        let d = Date(ms: ms)
        if Calendar.current.isDateInToday(d) { return "Today, \(time(ms))" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday, \(time(ms))" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    static func length(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        return Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }

    /// "+1 (216) 555-0142" for US and Canadian numbers. Anything else stays as it was stored.
    static func phone(_ s: String) -> String {
        let d = s.filter(\.isNumber)
        guard !s.contains("@"), !s.contains(where: \.isLetter), d.count == 10 && !s.hasPrefix("+") || d.count == 11 && d.hasPrefix("1") else { return s }
        let n = Array(d.suffix(10))
        return (d.count == 11 ? "+1 " : "") + "(\(String(n[0..<3]))) \(String(n[3..<6]))-\(String(n[6...]))"
    }

    static func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }
}

extension View {
    /// Notes under a form section. macOS would put them on the right.
    func formFooter() -> some View { foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }
}

struct Badge: View {
    enum Kind { case good, warning, plain }
    let text: String, kind: Kind
    init(text: String, isGood: Bool) { self.init(text, isGood ? .good : .warning) }
    init(_ text: String, _ kind: Kind) { (self.text, self.kind) = (text, kind) }

    var body: some View {
        Text(text).font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(kind == .good ? AnyShapeStyle(.green) : kind == .warning ? AnyShapeStyle(Palette.warningText) : AnyShapeStyle(.secondary))
            .background(kind == .good ? AnyShapeStyle(.green.opacity(0.15)) : kind == .warning ? AnyShapeStyle(Palette.warning) : AnyShapeStyle(.quaternary), in: .capsule)
    }
}

/// Initials, or a symbol for groups, numbers and spam.
struct Avatar: View {
    let name: String, isGroup: Bool, category: String
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            Circle().fill(category == "spam" ? AnyShapeStyle(.orange.gradient) : AnyShapeStyle(Color.gray.gradient))
            if let initials { Text(initials).font(.system(size: size * 0.4, weight: .medium, design: .rounded)) } else {
                Image(systemName: category == "spam" ? "exclamationmark" : isGroup ? "person.2.fill" : "person.fill").font(.system(size: size * 0.42))
            }
        }
        .foregroundStyle(.white).frame(width: size, height: size).accessibilityHidden(true)
    }

    private var initials: String? {
        guard category != "spam", !isGroup, !name.contains("@") else { return nil }
        let words = name.split(separator: " ").compactMap(\.first).filter(\.isLetter)
        return words.isEmpty ? nil : String(words.prefix(2)).uppercased()
    }
}
