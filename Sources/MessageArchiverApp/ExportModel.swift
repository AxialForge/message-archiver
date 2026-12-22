import AppKit
import ArchiveCore
import Foundation
import Observation

/// One export, from the choices to the finished folder. It outlives a lock: the lock hides it, the work goes on.
@MainActor @Observable
final class ExportModel: Identifiable {
    enum Phase: Equatable { case choosing, running(done: Int, total: Int), finished(ConversationExporter.Result), failed(String) }

    /// Nil: every chat and the call log.
    let item: ConversationItem?
    var includesSpam = false
    @ObservationIgnored private let spam: Set<Int64>
    private(set) var phase = Phase.choosing
    private(set) var estimate: Archive.ExportEstimate?
    private(set) var freeSpaceProblem: String?
    var options = ExportOptions()
    /// Whole days. `last` is included.
    var first: Date
    var last: Date
    let range: ClosedRange<Date>

    @ObservationIgnored private let reader: ArchiveReader
    @ObservationIgnored private let names: NameBook
    @ObservationIgnored private let open: @Sendable () throws -> Archive
    @ObservationIgnored private let stop = StopFlag()

    init(item: ConversationItem?, firstMessageAt: Int64?, spam: Set<Int64>, reader: ArchiveReader, names: NameBook, open: @escaping @Sendable () throws -> Archive) {
        self.item = item
        self.spam = spam
        self.reader = reader
        self.names = names
        self.open = open
        let end = max(Date(), Date(ms: item?.lastMessageAt ?? 0))
        // Without a known first message, a day before iMessage existed.
        let start = min(firstMessageAt.map(Date.init(ms:)) ?? Date(timeIntervalSince1970: 978_307_200), end)
        first = start
        last = end
        range = start...end
    }

    var isRunning: Bool { if case .running = phase { true } else { false } }

    /// The choices, with the days turned into times. A date left at its limit adds no limit, so messages without a date stay in.
    var finalOptions: ExportOptions {
        var o = options
        let calendar = Calendar.current
        o.from = calendar.isDate(first, inSameDayAs: range.lowerBound) ? nil : Int64(calendar.startOfDay(for: first).timeIntervalSince1970 * 1000)
        o.to = calendar.isDate(last, inSameDayAs: range.upperBound) ? nil
            : calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)).map { Int64($0.timeIntervalSince1970 * 1000) }
        return o
    }

    func measure() async {
        let found: Archive.ExportEstimate? = if let item { try? await reader.exportEstimate(of: item.id, finalOptions) }
            else { try? await reader.exportEstimate(without: skipped, finalOptions) }
        if !Task.isCancelled { estimate = found }
    }

    var title: String { item?.name ?? "Everything" }
    private var skipped: Set<Int64> { includesSpam ? [] : spam }
    /// Anything that changes the numbers.
    struct Key: Equatable { let options: ExportOptions, spam: Bool }
    var key: Key { Key(options: finalOptions, spam: includesSpam) }

    /// Asks where to put it, then starts.
    func chooseFolderAndRun() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.prompt = "Export here"
        panel.message = "A new folder will be made for this export. It is not encrypted."
        if let folder = LaunchOptions.current.exportFolder { panel.directoryURL = URL(fileURLWithPath: folder) }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await run(into: folder) }
    }

    func run(into parent: URL) async {
        let needed = estimate?.mediaBytes ?? 0
        if let free = (try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage,
           free > 0, free < needed {
            phase = .failed("There is not enough free space. This export needs about \(needed.formatted(.byteCount(style: .file))).")
            return
        }
        phase = .running(done: 0, total: estimate?.messages ?? 0)
        let item = item, options = finalOptions, names = names, open = open, stop = stop, skipped = skipped
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Exporting messages")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            let result = try await Task.detached(priority: .userInitiated) { [weak self] in
                guard let item else {
                    let all = ArchiveExporter(archive: try open(), options: options, skip: skipped, nameFor: names.name(for:))
                    all.isCancelled = { stop.isSet }
                    all.didWriteFile = { try? OpenedFiles.markAsReceived($0) }
                    all.progress = { done, total in Task { @MainActor in self?.report(done, total) } }
                    return try all.run(into: parent)
                }
                let exporter = ConversationExporter(archive: try open(), conversation: item.id, options: options, nameFor: names.name(for:))
                exporter.isCancelled = { stop.isSet }
                exporter.didWriteFile = { try? OpenedFiles.markAsReceived($0) }
                exporter.progress = { done, total in Task { @MainActor in self?.report(done, total) } }
                return try exporter.run(into: parent)
            }.value
            phase = .finished(result)
        } catch is ConversationExporter.Cancelled { phase = .choosing; stop.clear() } catch { phase = .failed("\(error)") }
    }

    private func report(_ done: Int, _ total: Int) { if isRunning { phase = .running(done: done, total: total) } }

    /// Removes what was written so far.
    func cancel() { stop.set() }
    func tryAgain() { phase = .choosing }
}

/// Read by the export on its own thread.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
    func clear() { lock.withLock { value = false } }
}
