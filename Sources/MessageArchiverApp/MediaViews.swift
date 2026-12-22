import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

/// An attachment inside a conversation.
struct AttachmentView: View {
    let attachment: Archive.Attachment
    @Environment(AppModel.self) private var model

    var body: some View {
        if !attachment.isSaved {
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.name).fontWeight(.semibold)
                Text(attachment.problem == "waiting for power" ? "Large file. Will be copied when this Mac is on power."
                    : "Not on this Mac, probably still in iCloud. Will retry on the next check.")
            }
            .font(.system(size: 13)).foregroundStyle(Palette.warningText).padding(.horizontal, 16).padding(.vertical, 14)
            .background(Palette.warning.opacity(0.5), in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.warningText.opacity(0.6), style: .init(dash: [4, 3])) }
        } else if MediaReader.kind(of: attachment)?.conforms(to: .audio) == true {
            VoiceView(attachment: attachment)
        } else {
            Button { Task { await model.open(attachment) } } label: {
                if MediaReader.kind(of: attachment)?.conforms(to: .image) == true {
                    // The height is fixed, so nothing moves when the picture arrives.
                    Thumbnail(attachment: attachment).frame(height: 200).clipShape(.rect(cornerRadius: 18))
                } else {
                    Label(attachment.name, systemImage: attachment.symbol).font(.system(size: 14)).lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 10).background(Palette.received, in: .rect(cornerRadius: 18))
                }
            }
            .buttonStyle(.plain).help("Open \(attachment.name)").accessibilityLabel("Open \(attachment.name)")
        }
    }
}

struct Thumbnail: View {
    let attachment: Archive.Attachment
    @Environment(AppModel.self) private var model
    @State private var image: CGImage?
    @State private var isDone = false

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Palette.received.frame(width: 200)
                if isDone { Label(attachment.name, systemImage: attachment.symbol).lineLimit(1).padding(8).frame(width: 200) }
            }
        }
        .task(id: attachment.id) {
            image = await model.media?.thumbnail(attachment)
            isDone = true
        }
    }
}

extension Archive.Attachment {
    var symbol: String {
        guard let kind = MediaReader.kind(of: self) else { return "doc" }
        if kind.conforms(to: .image) { return "photo" }
        if kind.conforms(to: .movie) { return "play.rectangle" }
        if kind.conforms(to: .audio) { return "waveform" }
        if kind.conforms(to: .vCard) { return "person.crop.circle" }
        return "doc"
    }
}

struct MediaGrid: View {
    let chat: ChatModel
    @State private var items: [Archive.MediaItem] = []
    @State private var isDone = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(items) { item in
                    MediaTile(item: item).onAppear { if item.id == items.last?.id { Task { await more() } } }
                }
            }
            .padding(24)
        }
        .overlay { if isDone, items.isEmpty { ContentUnavailableView("No media in this conversation", systemImage: "photo.on.rectangle") } }
        .task { await more() }
    }

    private func more() async {
        guard !isDone else { return }
        let start = items.count, page = await chat.media(offset: start)
        guard items.count == start else { return } // another call got there first
        items += page
        isDone = page.count < 200
    }
}

struct MediaTile: View {
    let item: Archive.MediaItem
    /// Shown where media of many chats is mixed.
    var chat: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        let a = item.attachment
        Button { Task { await model.open(a) } } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    a.isSaved ? Palette.received : Palette.warning
                    if !a.isSaved { Text("Not saved yet").fontWeight(.semibold).foregroundStyle(Palette.warningText) }
                    else if MediaReader.kind(of: a)?.conforms(to: .image) == true { Thumbnail(attachment: a) }
                    else { Image(systemName: a.symbol).font(.system(size: 28)).foregroundStyle(.secondary) }
                }
                .frame(height: 112).clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 1) {
                    if let chat { Text(chat).fontWeight(.semibold).lineLimit(1) }
                    Text(a.name).fontWeight(chat == nil ? .semibold : .regular).lineLimit(chat == nil ? 2 : 1).truncationMode(.middle)
                    Text(info).foregroundStyle(.secondary)
                }
                .font(.system(size: 13))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine)
        .contextMenu {
            if a.isSaved { Button("Open") { Task { await model.open(a) } } }
            Button("Show in Chat") { model.show(conversation: item.conversation, at: a.messageGUID) }
        }
    }

    private var info: String {
        let size = item.attachment.files.reduce(0) { $0 + $1.size }
        return Format.shortDate(item.sentAt) + (size > 0 ? ", " + size.formatted(.byteCount(style: .file)) : "")
    }
}
