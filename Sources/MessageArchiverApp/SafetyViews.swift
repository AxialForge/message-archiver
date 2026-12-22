import ArchiveCore
import SwiftUI

extension AppModel {
    /// The open chat's facts are read with the chat. The state of checks and backups can change after that, so it is taken fresh.
    func safety(of chat: ChatModel) -> SafetyReport? {
        guard var facts = chat.safety else { return nil }
        facts.archivedThrough = status?.archivedThrough
        facts.lastCheckWasGood = lastRun?.status == "ok" && checkProblem == nil
        return .evaluate(facts, backups: backup.places(archive: folder))
    }
}

/// The shield in the toolbar.
struct SafetyButton: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var model
    @State private var isOpen = false

    var body: some View {
        let report = model.safety(of: chat)
        Button { isOpen = true } label: {
            Label("Safe to Delete?", systemImage: report?.isSafe == true ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                .foregroundStyle(report?.isSafe == true ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
        }
        .help(report?.isSafe == true ? "Safe to delete from Messages" : "See what is needed before you delete this chat from Messages")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { SafetyDetails(chat: chat).padding(18).frame(width: 380) }
    }
}

struct SafetyDetails: View {
    let chat: ChatModel
    @Environment(AppModel.self) private var model

    var body: some View {
        if let report = model.safety(of: chat) {
            VStack(alignment: .leading, spacing: 14) {
                Label(report.isSafe ? "Safe to delete from Messages" : "Not yet safe to delete", systemImage: report.isSafe ? "checkmark.shield.fill" : "exclamationmark.shield")
                    .font(.headline).foregroundStyle(report.isSafe ? AnyShapeStyle(.green) : AnyShapeStyle(Palette.warningText))
                ForEach(report.checks) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: c.passed ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(c.passed ? .green : .orange).accessibilityLabel(c.passed ? "Yes" : "No")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.kind.title).fontWeight(.medium)
                            Text(c.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text(report.isSafe
                    ? "Deleting a chat in Messages also deletes it on your iPhone and other devices. It cannot be put back into Messages, only read here."
                    : "This only looks at what is on this Mac. Messages that have not synced to it yet cannot be seen.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if report.checks.contains(where: { $0.kind != .backup && !$0.passed }) { Button("Check Now") { Task { await model.check() } }.disabled(model.isChecking) }
                    if report.checks.contains(where: { $0.kind == .backup && !$0.passed }) { Button("Open Backup") { model.section = .backup } }
                }
            }
        } else { ProgressView() }
    }
}

private extension SafetyReport.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .archived: "Messages archived"
        case .files: "Files saved"
        case .backup: "In a verified backup"
        }
    }
}
