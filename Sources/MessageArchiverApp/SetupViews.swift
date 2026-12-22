import SwiftUI

struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var canRead = false
    @State private var folderProblem: String?
    @State private var isChoosing = false
    /// Opened from the disk image, or run by macOS from a hidden copy because it was never moved.
    private static let mustMove = ["/Volumes/", "/AppTranslocation/"].contains { Bundle.main.bundlePath.contains($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Set up your archive").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Message Archiver reads Messages and never changes it. Your archive stays on this Mac.")
                .foregroundStyle(.secondary).padding(.top, 4).padding(.bottom, 18)
            if Self.mustMove {
                Label("Move Message Archiver to your Applications folder first, then open it from there. macOS ties Full Disk Access to where the app is.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Palette.warningText).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Palette.warning, in: .rect(cornerRadius: 8))
            }
            SetupStep(number: 1, title: "Turn on Messages in iCloud", detail: "Do this on your iPhone and this Mac so the full history syncs here.") { EmptyView() }
            SetupStep(number: 2, title: "Allow Full Disk Access", detail: "macOS requires this to read the Messages database. Reopen the app after turning it on.") {
                if canRead { Badge(text: "Done", isGood: true) } else {
                    Link("Open System Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
            SetupStep(number: 3, title: "Choose the archive folder", detail: folderProblem ?? model.folder.path) {
                Button("Choose") { isChoosing = true }.controlSize(.large)
            }
            HStack {
                Text("The first archive can take a while. After that, the app starts at login and checks from the menu bar.").foregroundStyle(.secondary)
                Spacer()
                Button("Start archiving") { Task { await model.createArchive() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!canRead || Self.mustMove)
            }
            .padding(.top, 28)
            Button("Restore from a backup instead…") { model.startRestore() }.buttonStyle(.link).padding(.top, 12).disabled(Self.mustMove)
        }
        .font(.system(size: 14)).frame(maxWidth: 680).padding(36)
        .task {
            // Notices the permission as soon as macOS grants it.
            while !Task.isCancelled {
                canRead = model.canReadMessages()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
            if case .success(let url) = $0 { folderProblem = model.choose(folder: url) }
        }
    }
}

private struct SetupStep<Action: View>: View {
    let number: Int, title: LocalizedStringKey, detail: String
    @ViewBuilder let action: Action

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(number, format: .number).font(.system(size: 20, weight: .bold)).frame(width: 30, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer()
                action
            }
            .padding(.vertical, 16)
            Divider()
        }
    }
}

struct RecoveryKeyView: View {
    let key: String
    @Environment(AppModel.self) private var model
    @State private var isSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save your recovery key").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("If this Mac is lost or its Keychain is erased, this key is the only way to open your archive. Write it down or put it in a password manager, not only on this Mac.")
                .foregroundStyle(.secondary)
            Text(key).font(.system(size: 17, design: .monospaced)).textSelection(.enabled).padding(16)
                .frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: .rect(cornerRadius: 10))
            Toggle("I have saved this key somewhere other than this Mac", isOn: $isSaved)
            HStack {
                Spacer()
                Button("Continue") { Task { await model.recoveryKeySaved() } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!isSaved)
            }
        }
        .font(.system(size: 14)).frame(maxWidth: 620).padding(36)
    }
}

struct EnterKeyView: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter your recovery key").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("The key for \(model.folder.path) is not in this Mac's Keychain.").foregroundStyle(.secondary)
            TextField("Recovery key", text: $text, axis: .vertical).lineLimit(2, reservesSpace: true).font(.system(size: 15, design: .monospaced)).textFieldStyle(.roundedBorder)
            if let problem { Text(problem).foregroundStyle(Palette.warningText) }
            HStack {
                Spacer()
                Button("Open archive") { Task { problem = await model.unlock(with: text) } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(text.isEmpty)
            }
        }
        .font(.system(size: 14)).frame(maxWidth: 620).padding(36)
    }
}
