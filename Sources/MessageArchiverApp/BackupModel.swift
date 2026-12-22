import ArchiveCore
import Foundation
import Observation
import UserNotifications

/// One place backups go to.
struct BackupDestination: Codable, Identifiable, Equatable {
    enum Schedule: String, Codable, CaseIterable, Identifiable {
        case daily, weekly, manual
        var id: Self { self }
        var name: String {
            switch self {
            case .daily: "Every day"
            case .weekly: "Every week"
            case .manual: "Only when I ask"
            }
        }
        var interval: TimeInterval? {
            switch self {
            case .daily: 86_400
            case .weekly: 7 * 86_400
            case .manual: nil
            }
        }
    }

    var id = UUID()
    var name: String
    var path: String
    /// Finds the folder again after a drive or share gets another name.
    var bookmark: Data?
    var style: BackupSet.Style
    var schedule: Schedule
    var addedAt = Date()
    var lastSuccess: Date?
    var lastTry: Date?
    var problem: String?
    var hasWarned = false
    /// When the whole backup was last read back without a problem.
    var verifiedAt: Date?

    /// Never brings up a password question or connects a share by itself.
    var url: URL {
        var isStale = false
        if let bookmark, let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale) { return found }
        return URL(fileURLWithPath: path)
    }
    var isReachable: Bool { FileManager.default.fileExists(atPath: url.path) }

    func isDue(_ now: Date) -> Bool {
        let last = lastTry.map { CheckSchedule.Attempt(startedAt: $0, succeeded: problem == nil) }
        return CheckSchedule(interval: schedule.interval).isDue(after: last, now: now)
    }
    /// Three days past the time it should have run.
    func isLate(_ now: Date) -> Bool {
        guard let interval = schedule.interval else { return false }
        return now.timeIntervalSince(lastSuccess ?? addedAt.addingTimeInterval(-interval)) > interval + 3 * 86_400
    }
}

@MainActor @Observable
final class BackupModel {
    enum Work: Equatable { case backup, verify }
    struct Running: Equatable { let id: UUID, work: Work; var done: Double, isStopping = false }
    /// Read from the destination, off the main thread.
    struct Contents: Equatable, Sendable { var snapshots: [BackupSet.Snapshot] = [], size: Int64 = 0, waitingForUpload = 0, isReachable = false, folder: URL? }

    private(set) var destinations: [BackupDestination] { didSet { save() } }
    private(set) var running: Running?
    private(set) var contents: [UUID: Contents] = [:]
    private(set) var verified: [UUID: [String]] = [:]
    private(set) var problem: String?

    @ObservationIgnored private let options: LaunchOptions
    @ObservationIgnored private let stop = StopFlag()

    init(options: LaunchOptions) {
        self.options = options
        destinations = options.defaults.data(forKey: "backupDestinations").flatMap { try? JSONDecoder().decode([BackupDestination].self, from: $0) } ?? []
    }

    private func save() { options.defaults.set(try? JSONEncoder().encode(destinations), forKey: "backupDestinations") }

    var isRunning: Bool { running != nil }
    var isLate: Bool { destinations.contains { $0.isLate(Date()) } }
    /// For Home. Nil if all is well.
    var advice: String? {
        if destinations.isEmpty { return "Your archive has no backup" }
        if let late = destinations.first(where: { $0.isLate(Date()) }) {
            return late.lastSuccess.map { "No backup to \(late.name) since \(Format.shortDate(Int64($0.timeIntervalSince1970 * 1000)))" } ?? "\(late.name) has no backup yet"
        }
        return destinations.first { $0.problem != nil }.map { "The last backup to \($0.name) failed" }
    }

    static var iCloudDrive: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Destinations

    func add(_ url: URL, archive: URL) {
        problem = nil
        let path = url.resolvingSymlinksInPath().path
        guard !(path + "/").hasPrefix(archive.resolvingSymlinksInPath().path + "/") else { problem = "That folder is inside the archive. Choose another place."; return }
        guard !destinations.contains(where: { $0.url.resolvingSymlinksInPath().path == path }) else { problem = "That place is already in the list."; return }
        let isCloud = path.contains("/Library/Mobile Documents") || path.contains("/Library/CloudStorage")
        let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeIsRootFileSystemKey])
        let name = url.path == Self.iCloudDrive?.path ? "iCloud Drive" : values?.volumeIsRootFileSystem == true || isCloud ? url.lastPathComponent : values?.volumeName ?? url.lastPathComponent
        destinations.append(BackupDestination(name: name, path: url.path, bookmark: try? url.bookmarkData(), style: isCloud ? .packs : .files, schedule: isCloud ? .weekly : .daily))
    }

    /// Forgets the place. The backups in it stay.
    func remove(_ id: UUID) {
        guard running?.id != id else { return }
        destinations.removeAll { $0.id == id }
        contents[id] = nil
    }

    func set(_ schedule: BackupDestination.Schedule, for id: UUID) { change(id) { $0.schedule = schedule; $0.hasWarned = false } }

    private func change(_ id: UUID, _ body: (inout BackupDestination) -> Void) {
        guard let i = destinations.firstIndex(where: { $0.id == id }) else { return }
        var d = destinations[i]
        body(&d)
        destinations[i] = d
    }

    /// On the Mac's own disk a backup does not help if the disk fails.
    func isSameDisk(_ d: BackupDestination, as archive: URL) -> Bool {
        guard d.style == .files else { return false }
        func disk(_ u: URL) -> NSObject? { (try? u.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject }
        return disk(d.url).map { $0.isEqual(disk(archive)) } ?? false
    }

    /// For the question whether a chat can be deleted.
    func places(archive: URL) -> [SafetyReport.Backup] {
        destinations.map { SafetyReport.Backup(name: $0.name, startedAt: $0.lastSuccess, verifiedAt: $0.verifiedAt, isOnSameDisk: isSameDisk($0, as: archive)) }
    }

    // MARK: Running

    /// Called by the same timer as the checks. Quietly waits for drives that are not there.
    func runIfDue(folder: URL) {
        let now = Date()
        warnIfLate(now)
        guard running == nil, !Power.isOnBattery, let next = destinations.first(where: { $0.isDue(now) && $0.isReachable }) else { return }
        Task { await backUp(next.id, folder: folder) }
    }

    func backUp(_ id: UUID, folder: URL) async {
        guard running == nil, let d = destinations.first(where: { $0.id == id }) else { return }
        problem = nil
        running = Running(id: id, work: .backup, done: 0)
        stop.clear()
        let options = options, url = d.url, style = d.style, stop = stop, started = Date()
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Backing up the archive")
        defer { ProcessInfo.processInfo.endActivity(activity); running = nil }
        do {
            _ = try await Task.detached(priority: .utility) { [weak self] in
                let runner = BackupRunner(archive: try Archive.open(at: folder, keyStore: options.keyStore), into: url, style: style)
                runner.isCancelled = { stop.isSet }
                runner.progress = { done, total in Task { @MainActor in self?.report(Double(done) / Double(max(total, 1))) } }
                return try runner.run()
            }.value
            change(id) { ($0.lastTry, $0.lastSuccess, $0.problem, $0.hasWarned) = (started, started, nil, false) }
            verified[id] = nil
            center.removeDeliveredNotifications(withIdentifiers: [Self.warning])
        } catch is Cancelled {} catch { change(id) { ($0.lastTry, $0.problem) = (started, "\(error)") } }
        await read(id)
    }

    func verify(_ id: UUID) async {
        guard running == nil, let d = destinations.first(where: { $0.id == id }) else { return }
        problem = nil
        running = Running(id: id, work: .verify, done: 0)
        stop.clear()
        defer { running = nil }
        let options = options, url = d.url, stop = stop, started = Date()
        do {
            verified[id] = try await Task.detached(priority: .utility) { [weak self] in
                let set = try BackupSet(at: url)
                guard let key = try options.keyStore(set.archiveID).load() else { throw ArchiveError.keyMissing }
                let r = try Restorer(set, key: key)
                r.isCancelled = { stop.isSet }
                r.progress = { done, total in Task { @MainActor in self?.report(Double(done) / Double(max(total, 1))) } }
                return try r.verify()
            }.value
            change(id) { $0.verifiedAt = self.verified[id]?.isEmpty == true ? started : nil }
        } catch is Cancelled {} catch { verified[id] = ["\(error)"]; change(id) { $0.verifiedAt = nil } }
    }

    private func report(_ done: Double) { running?.done = done }

    func cancel() {
        guard running != nil else { return }
        running?.isStopping = true
        stop.set()
    }

    // MARK: Looking

    func readAll() async { for d in destinations { await read(d.id) } }

    private func read(_ id: UUID) async {
        guard let d = destinations.first(where: { $0.id == id }) else { return }
        let url = d.url, isCloud = d.style == .packs
        contents[id] = await Task.detached(priority: .utility) {
            var c = Contents()
            c.isReachable = FileManager.default.fileExists(atPath: url.path)
            guard let set = try? BackupSet(at: url) else { return c }
            (c.snapshots, c.size, c.folder) = (set.snapshots(), set.size(), set.folder)
            if isCloud { c.waitingForUpload = Self.waitingForUpload(in: set.folder) }
            return c
        }.value
    }

    private nonisolated static func waitingForUpload(in folder: URL) -> Int {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.ubiquitousItemIsUploadedKey])?.allObjects as? [URL] ?? []
        return all.count { !$0.hasDirectoryPath && (try? $0.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]))?.ubiquitousItemIsUploaded == false }
    }

    // MARK: Warning

    private static let warning = "backup-late"
    private var center: UNUserNotificationCenter { .current() }

    /// Once per delay, not on every tick.
    private func warnIfLate(_ now: Date) {
        for d in destinations where d.isLate(now) && !d.hasWarned {
            change(d.id) { $0.hasWarned = true }
            let content = UNMutableNotificationContent()
            content.title = "No recent backup to \(d.name)"
            content.body = d.isReachable ? d.problem ?? "Connect this Mac to power to let it run." : "It has not been reachable. Connect it, and the backup runs by itself."
            center.add(UNNotificationRequest(identifier: Self.warning, content: content, trigger: nil))
        }
    }
}
