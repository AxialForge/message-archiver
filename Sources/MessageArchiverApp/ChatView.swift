import ArchiveCore
import SwiftUI

struct ChatPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chosen = model.selectedConversations
        if chosen.count > 1 { SeveralChosen(items: chosen) } else if let chat = model.chat {
            ChatView(chat: chat).id(ObjectIdentifier(chat))
        } else {
            ContentUnavailableView("Choose a conversation", systemImage: "bubble.left.and.bubble.right", description: Text("Select several to mark or merge them together."))
        }
    }
}

private struct SeveralChosen: View {
    let items: [ConversationItem]
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("\(items.count) conversations selected", systemImage: "checklist")
        } actions: {
            SpamButtons(senders: items.flatMap(\.addresses), categories: Set(items.map(\.category)), hasMark: false)
            if !items.contains(where: \.isGroup) { Button("Merge…") { model.mergeRequest = items } }
        }
    }
}

extension ChatModel {
    var subtitle: String {
        var parts = [Format.count(Int(details?.messages ?? item.messageCount), "message", "messages")
            + (details?.firstMessageAt.map { " since " + Date(ms: $0).formatted(.dateTime.month(.abbreviated).year()) } ?? "")]
        if item.isGroup { parts.append("\(item.people) people") }
        if item.addresses.count > 1 { parts.append("\(item.addresses.count) merged") }
        return parts.joined(separator: ", ")
    }
}

private struct ChatView: View {
    enum Tab: String, CaseIterable, Identifiable { case messages = "Messages", media = "Media", details = "Details"; var id: Self { self } }
    let chat: ChatModel
    @State private var tab = Tab.messages

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, 8)
            Divider()
            if chat.item.category != .known { SenderBar(item: chat.item) }
            switch tab {
            case .messages: MessageList(chat: chat).background(Color(nsColor: .textBackgroundColor))
            case .media: MediaGrid(chat: chat)
            case .details: DetailsView(chat: chat)
            }
        }
    }
}

/// Offers the choice where it is needed: in chats with unknown senders and spam.
private struct SenderBar: View {
    let item: ConversationItem
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Label(item.category == .spam ? (item.mark == true ? "You marked this as spam" : "Messages filed this as junk") : "Not in your contacts, and you never replied",
                  systemImage: item.category == .spam ? "exclamationmark.octagon" : "person.crop.circle.badge.questionmark")
            Spacer()
            SpamButtons(senders: item.addresses, categories: [item.category], hasMark: false)
        }
        .font(.callout).padding(.horizontal, 16).padding(.vertical, 8).background(Palette.warning)
    }
}

private struct MessageList: View {
    private struct Edges: Equatable { let top: Bool, bottom: Bool }
    let chat: ChatModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(chat.rows) { row in
                        MessageRowView(row: row, chat: chat, isHighlighted: chat.highlighted == row.id)
                            .onAppear { chat.rowAppeared(row.id) }
                            .onDisappear { chat.frames[row.id] = nil }
                            .onGeometryChange(for: ChatModel.RowFrame?.self) {
                                let f = $0.frame(in: .scrollView), window = $0.bounds(of: .scrollView)?.height ?? 0
                                return f.maxY > 0 && f.minY < window ? .init(y: f.minY, height: f.height, window: window) : nil
                            } action: { chat.frames[row.id] = $0 }
                    }
                    ForEach(chat.lastCalls) { CallLine(call: $0) }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .onGeometryChange(for: Edges.self) {
                    let content = $0.frame(in: .scrollView), visible = $0.bounds(of: .scrollView)?.height ?? 0
                    return Edges(top: content.minY > -40, bottom: content.maxY < visible + 40)
                } action: { chat.isAtTop = $0.top; chat.isAtBottom = $0.bottom }
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: chat.hold) { _, hold in
                if let hold { proxy.scrollTo(hold.id, anchor: UnitPoint(x: 0.5, y: hold.fraction)) }
            }
        }
        .overlay {
            if let problem = chat.problem {
                ContentUnavailableView("These messages could not be read", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if !chat.isLoaded { ProgressView() }
        }
    }
}

private struct MessageRowView: View {
    let row: MessageRow, chat: ChatModel, isHighlighted: Bool

    var body: some View {
        VStack(spacing: 8) {
            ForEach(row.calls) { CallLine(call: $0) }
            if let gap = row.gap {
                Text(gap).font(.system(size: 13)).multilineTextAlignment(.center).foregroundStyle(Palette.warningText)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(Palette.warning, in: .rect(cornerRadius: 8)).frame(maxWidth: 440)
            }
            if let day = row.day {
                Text(day).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 8)
            }
            if row.message.itemType != 0 {
                Text(notice).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                MessageBubble(row: row, chat: chat, isHighlighted: isHighlighted)
                    .frame(maxWidth: .infinity, alignment: row.message.isFromMe ? .trailing : .leading)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var notice: String {
        if let t = row.message.groupTitle { return "Conversation named “\(t)”" }
        return "Conversation changed, \(Format.time(row.message.sentAt))"
    }
}

private struct MessageBubble: View {
    let row: MessageRow, chat: ChatModel, isHighlighted: Bool
    @Environment(AppModel.self) private var model
    private var isSMS: Bool { row.message.service == "SMS" || row.message.service == "RCS" }

    var body: some View {
        let m = row.message, side: HorizontalAlignment = m.isFromMe ? .trailing : .leading
        VStack(alignment: side, spacing: 3) {
            if let quote = row.quote {
                Text(quote).font(.system(size: 13)).lineLimit(2).foregroundStyle(.secondary).padding(.horizontal, 11).padding(.vertical, 5)
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }.accessibilityLabel("Reply to: \(quote)")
            }
            ForEach(row.attachments) { AttachmentView(attachment: $0) }
            if !m.text.isEmpty {
                Text(m.text).font(.system(size: 15)).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 8)
                    .foregroundStyle(!m.isFromMe ? .primary : isSMS ? .white : model.settings.bubbleColor.text)
                    .background(!m.isFromMe ? Palette.received : isSMS ? Palette.sentSMS : model.settings.bubbleColor.fill, in: .rect(cornerRadius: 18))
                    .overlay { if isHighlighted { RoundedRectangle(cornerRadius: 18).strokeBorder(.orange, lineWidth: 2) } }
            } else if row.attachments.isEmpty {
                Text(placeholder).font(.system(size: 13)).italic().foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
                    .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.separator) }
            }
            HStack(spacing: 4) {
                Text(meta)
                if m.editedAt != nil { EditHistoryButton(messageID: m.id, chat: chat) }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
        .frame(maxWidth: 440, alignment: m.isFromMe ? .trailing : .leading)
    }

    private var placeholder: String {
        if row.message.unsentAt != nil { return "Unsent before it was archived" }
        return row.message.service == nil ? "Empty message" : "App or handwritten message. Its data is kept."
    }

    private var meta: String {
        let m = row.message
        var parts = [row.sender, Format.time(m.sentAt)].compactMap { $0 }
        if m.isFromMe {
            if let read = m.readAt { parts.append("read \(Format.time(read))") } else if m.deliveredAt != nil { parts.append("delivered") }
        }
        if m.service == "SMS" || m.service == "RCS" { parts.append(m.service!) }
        if let r = row.reactions { parts.append(r) }
        if m.unsentAt != nil, !m.text.isEmpty { parts.append("unsent, kept here") }
        if m.deletedSeenAt != nil { parts.append("deleted from Messages, kept here") }
        return parts.joined(separator: ", ")
    }
}

private struct EditHistoryButton: View {
    let messageID: Int64, chat: ChatModel
    @State private var versions: Loaded<[String]>?

    var body: some View {
        Button("Edited") { Task { versions = Loaded(value: await chat.versions(of: messageID)) } }
            .buttonStyle(.link).font(.system(size: 12))
            .popover(item: $versions) { shown in
                VStack(alignment: .leading, spacing: 8) {
                    Text("Earlier versions").font(.headline)
                    if !shown.value.isEmpty {
                        ForEach(Array(shown.value.enumerated()), id: \.offset) { Text($0.element).textSelection(.enabled) }
                    } else { Text("It was edited before the first check, so only this text was seen.") }
                }
                .padding().frame(maxWidth: 360, alignment: .leading)
            }
    }
}

private struct DetailsView: View {
    let chat: ChatModel

    var body: some View {
        ScrollView {
            if let d = chat.details {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 14) {
                    line("First message", d.firstMessageAt.map(Format.longDate) ?? "Unknown")
                    line("Messages", d.messages.formatted())
                    line("Addresses", d.addresses.map(Format.phone).joined(separator: "\n"))
                    line("Merged from", d.addresses.count > 1 ? "\(d.addresses.count) threads" : "None")
                    line("Deleted from Messages, kept here", d.deletedButKept.formatted())
                }
                .font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading).padding(24)
                SafetyDetails(chat: chat).padding(18).frame(maxWidth: 520, alignment: .leading).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
    }

    private func line(_ name: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold).textSelection(.enabled)
        }
    }
}
