import ArchiveCore
import SwiftUI

struct HomeView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HomeSummary()
                HomeNumbers()
                HomeAttention()
                HomeRecent()
                HomeChecks()
            }
            .padding(24).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
        }
        .navigationTitle("Home").navigationSubtitle("")
    }
}

private struct HomeSummary: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: model.needsAttention ? "exclamationmark.triangle.fill" : "checkmark.seal.fill").font(.system(size: 36))
                .foregroundStyle(model.needsAttention ? .orange : .green).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.status?.archivedThrough.map { "Archived through \(Format.moment($0))" } ?? "Not archived yet").font(.title2.bold())
                if let problem = model.checkProblem { Text(problem).foregroundStyle(Palette.warningText).textSelection(.enabled) } else {
                    NextCheckText(prefix: "Next check ").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct HomeNumbers: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.status {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                Tile(value: s.messages.formatted(), label: "messages and reactions", symbol: "bubble.left.and.bubble.right") { model.section = .conversations }
                Tile(value: s.mediaFiles.formatted(), label: "media files, \(s.mediaBytes.formatted(.byteCount(style: .file)))", symbol: "photo.on.rectangle")
                Tile(value: s.calls.formatted(), label: "calls", symbol: "phone") { model.section = .calls }
                Tile(value: s.deletedButKept.formatted(), label: "deleted from Messages, kept here", symbol: "tray.full")
            }
        }
    }
}

private struct Tile: View {
    let value: String, label: String, symbol: String
    var action: (() -> Void)?

    var body: some View {
        if let action { Button(action: action) { content }.buttonStyle(.plain) } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint).frame(height: 22).accessibilityHidden(true)
            Text(value).font(.title.bold()).monospacedDigit()
            Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10)).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct HomeAttention: View {
    @Environment(AppModel.self) private var model
    @State private var isShowingFiles = false

    var body: some View {
        let l = model.library, unknown = l.conversations.count { $0.category == .unknown && $0.label == nil }
        let gap = l.gaps.last { $0.to > Int64((Date().timeIntervalSince1970 - 30 * 86_400) * 1000) }
        if let status = model.status, model.backup.advice != nil || model.updates.found != nil || status.missingMedia > 0 || !l.suggestions.isEmpty || unknown > 0 || gap != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("Worth a look").font(.headline)
                if let new = model.updates.found {
                    Notice(title: "Version \(new.version) is available", symbol: "arrow.down.circle",
                           detail: "You have \(UpdateModel.current). The page says what changed.", button: "See What's New") { NSWorkspace.shared.open(new.page) }
                }
                if let advice = model.backup.advice {
                    Notice(title: advice, symbol: "externaldrive.badge.exclamationmark",
                           detail: "A backup is encrypted, and only needs your recovery key to be restored.", button: "Open Backup") { model.section = .backup }
                }
                if status.missingMedia > 0 {
                    Notice(title: model.waitingFiles.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "", symbol: "icloud.and.arrow.down",
                           detail: "Open these conversations in Messages to download the files. They are tried again on every check.", button: "Show Files") { isShowingFiles = true }
                }
                if !l.suggestions.isEmpty {
                    Notice(title: "\(Format.count(l.suggestions.count, "person has", "people have")) more than one conversation", symbol: "arrow.triangle.merge",
                           detail: "For example a phone number and an email address on one contact card.", button: "Review") { model.section = .merge }
                }
                if unknown > 0 {
                    Notice(title: Format.count(unknown, "conversation from an unknown sender", "conversations from unknown senders"), symbol: "person.crop.circle.badge.questionmark",
                           detail: "Select several and right-click to mark them as spam.", button: "Review") { model.scope = .unknown; model.sidebar = .label(.uncategorized) }
                }
                if let gap {
                    Notice(title: "No check between \(Format.shortDate(gap.from)) and \(Format.shortDate(gap.to))", symbol: "clock.badge.exclamationmark",
                           detail: "Messages deleted on another device in that time may be missing.")
                }
            }
            .sheet(isPresented: $isShowingFiles) { MissingFilesView() }
        }
    }
}

private struct Notice: View {
    let title: String, symbol: String, detail: LocalizedStringKey
    var button: LocalizedStringKey?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.orange).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let button { Button(button, action: action) }
        }
        .padding(12).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }
}

private struct MissingFilesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection: MissingFile.ID?

    var body: some View {
        let names = Dictionary(model.conversations.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 12) {
            Text("Files not saved yet").font(.title2.bold())
            Table(model.library.missing, selection: $selection) {
                TableColumn("File") { Text($0.name) }
                TableColumn("Conversation") { Text($0.conversation.flatMap { names[$0] } ?? "Unknown") }
                TableColumn("Sent") { Text(Format.brief($0.sentAt)) }.width(90)
                TableColumn("Reason") { Text($0.reason.prefix(1).uppercased() + $0.reason.dropFirst()) }.width(130)
            }
            .frame(height: 320)
            HStack {
                Button("Show Message") {
                    if let f = model.library.missing.first(where: { $0.id == selection }), let c = f.conversation { dismiss(); model.show(conversation: c, at: f.guid) }
                }
                .disabled(selection == nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 680)
    }
}

private struct HomeRecent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let recent = model.conversations.filter { $0.category != .spam }.sorted { $0.lastMessageAt > $1.lastMessageAt }.prefix(5)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent conversations").font(.headline)
                VStack(spacing: 0) {
                    ForEach(recent) { c in
                        Button { model.show(conversation: c.id) } label: {
                            ConversationRow(name: c.name, preview: c.preview, when: Format.brief(c.lastMessageAt), isGroup: c.isGroup, category: c.category, label: c.label)
                                .padding(.horizontal, 12).padding(.vertical, 5).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        if c.id != recent.last?.id { Divider().padding(.leading, 56) }
                    }
                }
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
        }
    }
}

private struct HomeChecks: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let runs = model.library.runs.prefix(8)
        if !runs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent checks").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    GridRow { Text("Time"); Text("Started by"); Text("Messages"); Text("Media"); Text("Result") }.font(.callout).foregroundStyle(.secondary)
                    ForEach(runs) { r in
                        GridRow {
                            Text(Format.moment(r.startedAt)).fontWeight(.medium)
                            Text(r.startedBy)
                            Text(r.newMessages.formatted()).monospacedDigit()
                            Text(r.newMedia.formatted()).monospacedDigit()
                            Badge(r.status == "ok" ? "Complete" : r.status == "running" ? "Running" : r.status.capitalized, r.status == "ok" ? .good : .warning).help(r.note ?? "")
                        }
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            }
        }
    }
}

private extension Archive.Run {
    var startedBy: String {
        switch trigger {
        case "manual", "app": "You"
        case "timer": "Schedule"
        case "wake": "Woke from sleep"
        case "launch": "App opened"
        case "reminder": "Reminder"
        case "settings", "resume": "Settings change"
        default: trigger.capitalized
        }
    }
}
