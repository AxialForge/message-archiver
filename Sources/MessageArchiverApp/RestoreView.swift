import ArchiveCore
import Observation
import SwiftUI

/// Restoring into a new folder, then switching to it if the user wants. The current archive is never touched.
@MainActor @Observable
final class RestoreModel: Identifiable {
    enum Phase: Equatable { case choosing, running(done: Int, total: Int), finished(Restorer.Result), failed(String) }

    private(set) var phase = Phase.choosing
    private(set) var set: BackupSet?
    private(set) var snapshots: [BackupSet.Snapshot] = []
    var chosen: String?
    var typedKey = ""
    private(set) var needsKey = false
    private(set) var problem: String?
    var parent: URL

    @ObservationIgnored private let options: LaunchOptions
    @ObservationIgnored private let stop = StopFlag()
    /// Set if the user typed the recovery key.
    @ObservationIgnored private(set) var usedKey: MasterKey?

    init(options: LaunchOptions, near archive: URL, source: URL?) {
        self.options = options
        let folder = archive.deletingLastPathComponent()
        parent = FileManager.default.fileExists(atPath: folder.path) ? folder : FileManager.default.homeDirectoryForCurrentUser
        if let source { look(in: source) }
    }

    var isRunning: Bool { if case .running = phase { true } else { false } }

    var isUnderWay: Bool {
        switch phase {
        case .running, .finished: true
        default: false
        }
    }

    func look(in url: URL) {
        problem = nil
        do {
            let found = try BackupSet(at: url)
            (set, snapshots) = (found, found.snapshots())
            chosen = snapshots.first?.name
            needsKey = (try? options.keyStore(found.archiveID).load()) == nil
            if snapshots.isEmpty { problem = "This backup has no complete restore point." }
        } catch { (set, snapshots, problem) = (nil, [], "\(error)") }
    }

    var canStart: Bool { chosen != nil && (!needsKey || !typedKey.isEmpty) }

    func run() async {
        guard let set, let snapshot = snapshots.first(where: { $0.name == chosen }) else { return }
        let key: MasterKey
        do {
            if needsKey {
                key = try MasterKey(recoveryKey: typedKey)
                usedKey = key
            } else if let saved = try options.keyStore(set.archiveID).load() { key = saved } else { throw ArchiveError.keyMissing }
        } catch { problem = "\(error)"; return }
        problem = nil
        phase = .running(done: 0, total: snapshot.mediaFiles)
        stop.clear()
        let base = "Restored Archive " + snapshot.createdAt.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let folder = (1...999).lazy.map { [parent] n in parent.appendingPathComponent(n == 1 ? base : "\(base) \(n)") }.first { !FileManager.default.fileExists(atPath: $0.path) }!
        let stop = stop
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Restoring the archive")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        do {
            phase = .finished(try await Task.detached(priority: .userInitiated) { [weak self] in
                let r = try Restorer(set, key: key)
                r.isCancelled = { stop.isSet }
                r.progress = { done, total in Task { @MainActor in if self?.isRunning == true { self?.phase = .running(done: done, total: total) } } }
                return try r.restore(snapshot, to: folder)
            }.value)
        } catch is Cancelled { phase = .choosing } catch ArchiveError.wrongKey {
            (phase, problem) = (.choosing, "That key does not open this backup.")
        } catch { phase = .failed("\(error)") }
    }

    func cancel() { stop.set() }
    func startOver() { phase = .choosing }
}

struct RestoreView: View {
    let restore: RestoreModel
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var switchProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore from a backup").font(.title2.bold())
            switch restore.phase {
            case .choosing: RestoreChoices(restore: restore)
            case .running(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, done, 1))) { Text(total == 0 ? "Restoring…" : "\(done.formatted()) of \(total.formatted()) media files") }
                HStack { Spacer(); Button("Cancel", action: restore.cancel) }
            case .finished(let r):
                Text("\(Format.count(r.messages, "message", "messages")) restored to “\(r.folder.lastPathComponent)”.")
                if r.lostMedia > 0 { Text("\(Format.count(r.lostMedia, "media file was", "media files were")) damaged or missing in the backup.").foregroundStyle(Palette.warningText) }
                Text(model.phase == .setup ? "It is ready to use on this Mac." : "Your current archive has not changed. If you switch, checks continue in the restored one, and the current one stays where it is.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let switchProblem { Text(switchProblem).foregroundStyle(Palette.warningText) }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.folder]) }
                    Spacer()
                    Button("Not Now") { dismiss() }
                    Button(model.phase == .setup ? "Use This Archive" : "Use Restored Archive") {
                        Task {
                            switchProblem = await model.use(r.folder, typedKey: restore.usedKey)
                            if switchProblem == nil { dismiss() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .failed(let text):
                Text(text).foregroundStyle(Palette.warningText).textSelection(.enabled)
                HStack { Spacer(); Button("Close") { dismiss() }; Button("Try Again", action: restore.startOver).buttonStyle(.borderedProminent) }
            }
        }
        .padding(20).frame(width: 520).interactiveDismissDisabled(restore.isRunning)
    }
}

private struct RestoreChoices: View {
    @Bindable var restore: RestoreModel
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LabeledContent("Backup") {
                Text(restore.set?.folder.path ?? "None chosen").foregroundStyle(restore.set == nil ? .secondary : .primary).lineLimit(2)
                Button("Choose…") { choose("Choose the backup, or the drive that holds it.", restore.look(in:)) }
            }
            if !restore.snapshots.isEmpty {
                Picker("Restore point", selection: $restore.chosen) {
                    ForEach(restore.snapshots) { s in
                        Text("\(s.createdAt.formatted(date: .abbreviated, time: .shortened)), \(Format.count(s.messages, "message", "messages"))").tag(Optional(s.name))
                    }
                }
            }
            if restore.set != nil {
                LabeledContent("Put it in") {
                    Text(restore.parent.path).lineLimit(2)
                    Button("Choose…") { choose("A new folder will be made here.") { restore.parent = $0 } }
                }
            }
            if restore.needsKey {
                TextField("Recovery key", text: $restore.typedKey, axis: .vertical).lineLimit(2, reservesSpace: true).font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
                Text("This Mac does not have the key for this backup. Type the recovery key you saved.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = restore.problem { Text(problem).foregroundStyle(Palette.warningText) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore") { Task { await restore.run() } }.keyboardShortcut(.defaultAction).disabled(!restore.canStart)
            }
        }
        .onAppear {
            // The first known backup is the likely one.
            if restore.set == nil, restore.problem == nil, let d = model.backup.destinations.first(where: \.isReachable), d.lastSuccess != nil { restore.look(in: d.url) }
        }
    }

    private func choose(_ message: String, _ use: (URL) -> Void) {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories, panel.message) = (true, false, true, message)
        if panel.runModal() == .OK, let url = panel.url { use(url) }
    }
}
