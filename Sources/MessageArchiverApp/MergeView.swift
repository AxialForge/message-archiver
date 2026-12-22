import ArchiveCore
import SwiftUI

struct MergeView: View {
    @Environment(AppModel.self) private var model
    @State private var isChoosing = false

    var body: some View {
        let library = model.library
        Form {
            Section {
                ForEach(library.suggestions) { SuggestionRow(group: $0) }
                if library.suggestions.isEmpty { Text("No suggestions. New ones appear here when two conversations belong to one contact.").foregroundStyle(.secondary) }
            } header: { Text("Suggested") } footer: {
                Text("Same contact card, or the same number written differently. Nothing is merged until you say so.").formFooter()
            }
            Section {
                ForEach(library.merged) { MergedRow(group: $0) }
                if library.merged.isEmpty { Text("No merged conversations.").foregroundStyle(.secondary) }
            } header: { Text("Merged") } footer: {
                Text("New messages from any of these addresses join the merged conversation. Separating one takes its messages back out, and nothing is lost.").formFooter()
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Merge").navigationSubtitle("")
        .toolbar { Button("Merge Conversations…", systemImage: "plus") { isChoosing = true }.help("Choose conversations to merge") }
        .sheet(isPresented: $isChoosing) { MergeChooser() }
    }
}

private struct SuggestionRow: View {
    let group: MergeGroup
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(group.conversations.first?.name ?? "").font(.headline)
            HStack(alignment: .top, spacing: 12) { ForEach(group.conversations) { ThreadCard(item: $0, threads: group.threads[$0.id] ?? []) } }
            HStack {
                Spacer()
                Button("Keep Separate") { Task { await model.keepApart(group.id) } }
                Button("Merge…") { model.mergeRequest = group.conversations }.buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct ThreadCard: View {
    let item: ConversationItem, threads: [Archive.Thread]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.addresses.map(Format.phone).joined(separator: ", ")).fontWeight(.medium).lineLimit(2)
            Text(Format.count(Int(item.messageCount), "message", "messages")).foregroundStyle(.secondary)
            Text(span).foregroundStyle(.secondary)
            if !item.preview.isEmpty { Text(item.preview).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5).background(Palette.received, in: .rect(cornerRadius: 12)).padding(.top, 4) }
        }
        .font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private var span: String {
        let first = threads.compactMap(\.firstAt).min(), last = threads.compactMap(\.lastAt).max()
        guard let first, let last else { return "No dates" }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).year(), a = Date(ms: first).formatted(style), b = Date(ms: last).formatted(style)
        return a == b ? a : "\(a) to \(b)"
    }
}

private struct MergedRow: View {
    let group: MergeGroup
    @Environment(AppModel.self) private var model

    var body: some View {
        if let c = group.conversations.first {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(c.name).font(.headline)
                    Spacer()
                    Button("Show Conversation") { model.show(conversation: c.id) }
                }
                ForEach(group.threads[c.id] ?? []) { t in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Format.phone(t.chatKey))
                            Text(Format.count(Int(t.messages), "message", "messages")).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if t.isMergedIn {
                            Button("Separate") { Task { await model.split(t.chatKey) } }.accessibilityLabel("Separate \(Format.phone(t.chatKey))")
                        } else { Text("Main conversation").foregroundStyle(.secondary) }
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }
}

/// Confirms a merge and asks which conversation stays.
struct MergeConfirm: View {
    let items: [ConversationItem]
    @State private var target: Int64
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    init(items: [ConversationItem]) {
        self.items = items
        // The longest one is the likely main conversation.
        _target = State(initialValue: items.max { $0.messageCount < $1.messageCount }?.id ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Merge \(items.count) conversations?").font(.title2.bold())
            Text("Their messages are shown together in date order, and new ones join them. You can separate them again in the Merge tab.").foregroundStyle(.secondary)
            Picker("Keep the name and place of", selection: $target) {
                ForEach(items) { c in
                    Text("\(c.name), \(c.addresses.map(Format.phone).joined(separator: ", ")), \(Format.count(Int(c.messageCount), "message", "messages"))").tag(c.id)
                }
            }
            .pickerStyle(.radioGroup)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Merge") {
                    dismiss()
                    Task { await model.merge(items.map(\.id), into: target) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520)
    }
}

/// Picks any conversations by hand.
private struct MergeChooser: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var chosen: Set<Int64> = []

    var body: some View {
        let people = model.conversations.filter { !$0.isGroup }
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose conversations to merge").font(.title2.bold())
            TextField("Name or number", text: $query).textFieldStyle(.roundedBorder)
            List(people.filter { query.isEmpty || $0.matches(query) || chosen.contains($0.id) }) { c in
                Toggle(isOn: $chosen[contains: c.id]) {
                    Text(c.name)
                    Text("\(c.addresses.map(Format.phone).joined(separator: ", ")), \(Format.count(Int(c.messageCount), "message", "messages"))")
                }
            }
            .listStyle(.bordered).frame(height: 300)
            HStack {
                Text("Groups cannot be merged.").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue…") {
                    let items = people.filter { chosen.contains($0.id) }
                    dismiss()
                    // One sheet has to close before the next can open.
                    Task { try? await Task.sleep(for: .milliseconds(400)); model.mergeRequest = items }
                }
                .keyboardShortcut(.defaultAction).disabled(chosen.count < 2)
            }
        }
        .padding(20).frame(width: 520)
    }
}

private extension Set<Int64> {
    subscript(contains id: Int64) -> Bool {
        get { contains(id) }
        set { if newValue { insert(id) } else { remove(id) } }
    }
}
