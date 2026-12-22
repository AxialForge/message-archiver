import ArchiveCore
import SwiftUI

private struct SearchKey: Equatable { let query: String, choices: SearchChoices }

struct ConversationsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HSplitView {
            ConversationListView().frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
            ChatPane().frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $model.query, prompt: "Search all messages")
        .task(id: SearchKey(query: model.query, choices: model.choices)) { await model.search() }
        .onChange(of: model.sort) { Task { await model.refresh() } }
        .navigationTitle(model.chat?.item.name ?? model.labelFilterName)
        .navigationSubtitle(model.chat?.subtitle ?? "")
        .toolbar { ConversationToolbar() }
    }
}

private struct ConversationToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup {
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker("Sort by", selection: $model.sort) {
                    Text("Most Recent").tag(Archive.Sort.recent)
                    Text("Contact Name").tag(Archive.Sort.name)
                    Text("Number or Email").tag(Archive.Sort.number)
                }
                .pickerStyle(.inline)
            }
            .help("Sort conversations")
            FilterButton()
            if let chat = model.chat {
                SafetyButton(chat: chat)
                Menu("Category", systemImage: "tag") { LabelChoices(senders: chat.item.addresses, current: [chat.item.isLabelChosen ? chat.item.label?.id : nil]) }
                    .help("Category: \(chat.item.label?.name ?? "none")")
            }
            Button("Export", systemImage: "square.and.arrow.up", action: model.exportOpenChat).disabled(model.chat == nil).help("Export this conversation")
        }
    }
}

private struct ConversationListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ScopePicker(scope: $model.scope, count: { s in model.conversations.count { s.includes($0.category) && model.labelFilter.includes($0.label) } })
                .labelsHidden().padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            ConversationRows()
        }
    }
}

private struct ConversationRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = Dictionary(model.conversations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A filter asks for messages, so whole chats are not listed then.
        let isFiltered = model.choices.isActive, isLooking = !query.isEmpty || isFiltered
        let shown = isFiltered ? [] : model.conversations.filter { model.scope.includes($0.category) && model.labelFilter.includes($0.label) && (query.isEmpty || $0.matches(query)) }
        let hits = model.hits.filter { items[$0.conversation].map { model.scope.includes($0.category) && model.labelFilter.includes($0.label) } ?? false }, elsewhere = !isLooking ? 0 : model.hits.count - hits.count
        List(selection: $model.selection) {
            ForEach(shown) { c in
                ConversationRow(name: c.name, preview: c.preview, when: Format.brief(c.lastMessageAt), isGroup: c.isGroup, category: c.category, label: c.label).tag(AppModel.RowID.conversation(c.id))
            }
            if isLooking, !hits.isEmpty {
                Section("Messages") {
                    ForEach(hits) { h in
                        ConversationRow(name: items[h.conversation]?.name ?? "", preview: h.text, when: Format.brief(h.sentAt),
                                        isGroup: items[h.conversation]?.isGroup ?? false, category: items[h.conversation]?.category ?? .known).tag(AppModel.RowID.hit(h.id))
                    }
                }
            }
            if elsewhere > 0 { Text("\(Format.count(elsewhere, "more message", "more messages")) in other conversations. Change the category or filter to see them.").foregroundStyle(.secondary).font(.callout) }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: AppModel.RowID.self) { rows in
            let chosen = model.conversations.filter { rows.contains(.conversation($0.id)) }
            if !chosen.isEmpty {
                SpamButtons(senders: chosen.flatMap(\.addresses), categories: Set(chosen.map(\.category)), hasMark: chosen.contains { $0.mark != nil })
                LabelMenu(senders: chosen.flatMap(\.addresses), current: chosen.map { $0.isLabelChosen ? $0.label?.id : nil })
                if chosen.count > 1, !chosen.contains(where: \.isGroup) {
                    Divider()
                    Button("Merge \(chosen.count) Conversations…") { model.mergeRequest = chosen }
                }
            }
        }
        .overlay {
            if shown.isEmpty, hits.isEmpty, elsewhere == 0, !model.isSearching {
                if isFiltered { ContentUnavailableView("No messages match the filter", systemImage: "line.3.horizontal.decrease.circle") }
                else if query.isEmpty { ContentUnavailableView(model.conversations.isEmpty ? "Nothing archived yet" : "No conversations here", systemImage: "bubble.left.and.bubble.right") }
                else { ContentUnavailableView.search(text: query) }
            }
        }
    }
}

extension ConversationItem {
    /// A name, or part of a number in any spelling.
    func matches(_ query: String) -> Bool {
        if name.localizedStandardContains(query) || addresses.contains(where: { $0.localizedStandardContains(query) }) { return true }
        let digits = query.filter(\.isNumber)
        return digits.count >= 3 && !query.contains(where: \.isLetter) && !isGroup && addresses.contains { $0.filter(\.isNumber).contains(digits) }
    }
}

struct ConversationRow: View {
    let name: String, preview: String, when: String, isGroup: Bool, category: SenderCategory
    var label: Archive.Label?

    var body: some View {
        HStack(spacing: 10) {
            Avatar(name: name, isGroup: isGroup, category: category.rawValue)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(name).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Text(when).font(.caption).foregroundStyle(.secondary).layoutPriority(1)
                }
                HStack(spacing: 5) {
                    Text(preview.isEmpty ? "No text" : preview).font(.callout).foregroundStyle(.secondary)
                    if let label {
                        Spacer(minLength: 0)
                        LabelDot(label: label)
                    }
                }
            }
            .lineLimit(1)
        }
        .padding(.vertical, 3).accessibilityElement(children: .combine)
    }
}
