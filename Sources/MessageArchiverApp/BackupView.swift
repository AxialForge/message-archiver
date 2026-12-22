import ArchiveCore
import SwiftUI

struct BackupView: View {
    @Environment(AppModel.self) private var model
    @State private var isChoosing = false

    var body: some View {
        let backup = model.backup
        Form {
            if let problem = backup.problem { Text(problem).foregroundStyle(Palette.warningText) }
            if backup.destinations.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No backup yet", systemImage: "externaldrive.badge.plus")
                    } description: {
                        Text("Choose an external drive, a network share or iCloud Drive. Everything in a backup is encrypted, and your recovery key opens it.")
                    } actions: {
                        AddMenu(isChoosing: $isChoosing).menuStyle(.button).fixedSize()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            ForEach(backup.destinations) { DestinationSection(destination: $0) }
            if !backup.destinations.isEmpty { RestorePoints() }
        }
        .formStyle(.grouped)
        .navigationTitle("Backup").navigationSubtitle(subtitle)
        .toolbar {
            Button("Restore…", systemImage: "clock.arrow.circlepath") { model.startRestore() }.help("Restore from a backup")
            AddMenu(isChoosing: $isChoosing)
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { add(url) }
        }
        .task { await backup.readAll() }
    }

    private func add(_ url: URL) {
        model.backup.add(url, archive: model.folder)
        Task { await model.backup.readAll() }
    }

    private var subtitle: String {
        model.backup.destinations.compactMap(\.lastSuccess).max().map { "Last backup: " + Format.moment(Int64($0.timeIntervalSince1970 * 1000)) } ?? ""
    }
}

private struct AddMenu: View {
    @Binding var isChoosing: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu("Add Destination", systemImage: "plus") {
            Button("Drive, Network Share or Folder…") { isChoosing = true }
            if let cloud = BackupModel.iCloudDrive, LaunchOptions.current.usesRealData {
                Button("iCloud Drive") {
                    model.backup.add(cloud, archive: model.folder)
                    Task { await model.backup.readAll() }
                }
            }
        }
        .help("Add a place for backups")
    }
}

private struct DestinationSection: View {
    let destination: BackupDestination
    @Environment(AppModel.self) private var model
    @State private var isRemoving = false

    var body: some View {
        let backup = model.backup, contents = backup.contents[destination.id], running = backup.running?.id == destination.id ? backup.running : nil
        Section {
            LabeledContent("Location") { Text(destination.url.path).textSelection(.enabled).lineLimit(2) }
            Picker(selection: Binding(get: { destination.schedule }, set: { backup.set($0, for: destination.id) })) {
                ForEach(BackupDestination.Schedule.allCases) { Text($0.name).tag($0) }
            } label: {
                Text("Schedule")
                Text("Runs by itself when this Mac is on power and the place can be reached.")
            }
            LabeledContent("Last backup") { Text(destination.lastSuccess.map { Format.moment(Int64($0.timeIntervalSince1970 * 1000)) } ?? "Not yet") }
            if destination.lastSuccess != nil { LabeledContent("Last verified") { Text(destination.verifiedAt.map { Format.moment(Int64($0.timeIntervalSince1970 * 1000)) } ?? "Not yet") } }
            if let contents, contents.size > 0 { LabeledContent("Size") { Text(contents.size.formatted(.byteCount(style: .file))) } }
            if let n = contents?.waitingForUpload, n > 0 { LabeledContent("iCloud") { Text("\(Format.count(n, "file", "files")) still uploading") } }
            if let problem = destination.problem { Text(problem).foregroundStyle(Palette.warningText).textSelection(.enabled) }
            if backup.isSameDisk(destination, as: model.folder) {
                Label("This is the same disk as the archive. It does not help if the disk fails or the Mac is lost.", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.warningText)
            }
            if let results = backup.verified[destination.id] {
                if results.isEmpty { Label("Checked: every restore point and file is whole.", systemImage: "checkmark.seal").foregroundStyle(.green) }
                ForEach(results, id: \.self) { Text($0).foregroundStyle(Palette.warningText) }
            }
            if let running {
                HStack {
                    ProgressView(value: min(running.done, 1)) { Text(running.isStopping ? "Stopping…" : running.work == .backup ? "Backing up…" : "Checking every file…") }
                    Button("Stop", action: backup.cancel).disabled(running.isStopping)
                }
            } else {
                HStack {
                    Button("Back Up Now") { Task { await backup.backUp(destination.id, folder: model.folder) } }.buttonStyle(.borderedProminent)
                    Button("Verify") { Task { await backup.verify(destination.id) } }.disabled(contents?.snapshots.isEmpty ?? true).help("Reads the whole backup to prove it can be restored")
                    Spacer()
                    Button("Show in Finder") { if let f = contents?.folder { NSWorkspace.shared.activateFileViewerSelecting([f]) } }.disabled(contents?.folder == nil)
                    Button("Remove…", role: .destructive) { isRemoving = true }
                }
                .disabled(backup.isRunning)
            }
        } header: {
            HStack {
                Text(destination.name)
                state(contents)
            }
        }
        .confirmationDialog("Stop backing up to \(destination.name)?", isPresented: $isRemoving) {
            Button("Stop Backing Up", role: .destructive) { backup.remove(destination.id) }
        } message: { Text("The backups already there are not deleted.") }
    }

    @ViewBuilder private func state(_ c: BackupModel.Contents?) -> some View {
        if c?.isReachable == false { Badge("Not connected", .plain) }
        else if destination.problem != nil || destination.isLate(Date()) { Badge("Needs attention", .warning) }
        else if destination.lastSuccess != nil { Badge("Up to date", .good) }
    }
}

private struct RestorePoints: View {
    @Environment(AppModel.self) private var model
    private struct Point: Identifiable { let place: String, snapshot: BackupSet.Snapshot, set: URL?; var id: String { place + snapshot.name } }

    var body: some View {
        let points = model.backup.destinations.flatMap { d in
            (model.backup.contents[d.id]?.snapshots ?? []).map { Point(place: d.name, snapshot: $0, set: model.backup.contents[d.id]?.folder) }
        }.sorted { $0.snapshot.createdAt > $1.snapshot.createdAt }
        Section {
            ForEach(points) { p in
                LabeledContent {
                    Button("Restore…") { model.startRestore(from: p.set) }
                } label: {
                    Text(p.snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))
                    Text("\(p.place), \(Format.count(p.snapshot.messages, "message", "messages")), \(Format.count(p.snapshot.mediaFiles, "media file", "media files"))"
                        + (p.snapshot.missingMedia > 0 ? ", \(p.snapshot.missingMedia) missing" : ""))
                }
            }
            if points.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
        } header: { Text("Restore points") } footer: {
            Text("Keeps 7 daily, 4 weekly and 12 monthly restore points. Photos and videos are never removed from a backup.").formFooter()
        }
    }
}
