import ArchiveCore
import SwiftUI

/// What the filter button offers. Turned into a `SearchFilter` when searching.
struct SearchChoices: Equatable {
    enum Who: Hashable { case anyone, me, someone }
    var kind: SearchFilter.Kind?
    var who = Who.anyone
    var person = ""
    var hasStart = false, hasEnd = false
    var start = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date(), end = Date()

    var isActive: Bool { kind != nil || who == .me || who == .someone && !person.trimmingCharacters(in: .whitespaces).isEmpty || hasStart || hasEnd }

    /// Whole days. The last one is included.
    var filter: SearchFilter {
        var f = SearchFilter()
        let calendar = Calendar.current
        func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
        f.kind = kind
        if who == .me { f.fromMe = true }
        if hasStart { f.from = ms(calendar.startOfDay(for: start)) }
        if hasEnd, let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) { f.to = ms(next) }
        return f
    }
}

extension SearchFilter.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .photo: "Photos"
        case .video: "Videos"
        case .audio: "Voice and audio"
        case .file: "Other files"
        case .link: "Links"
        }
    }
}

struct FilterButton: View {
    @Environment(AppModel.self) private var model
    @State private var isOpen = false

    var body: some View {
        @Bindable var model = model
        Button("Filter", systemImage: model.choices.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") { isOpen = true }
            .help(model.choices.isActive ? "Search filter is on" : "Filter the search")
            .popover(isPresented: $isOpen, arrowEdge: .bottom) {
                Form {
                    Picker("Only", selection: $model.choices.kind) {
                        Text("Everything").tag(SearchFilter.Kind?.none)
                        ForEach(SearchFilter.Kind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    Picker("Sent by", selection: $model.choices.who) {
                        Text("Anyone").tag(SearchChoices.Who.anyone)
                        Text("Me").tag(SearchChoices.Who.me)
                        Text("Someone").tag(SearchChoices.Who.someone)
                    }
                    if model.choices.who == .someone { TextField("Name or number", text: $model.choices.person) }
                    Toggle("Starting on a date", isOn: $model.choices.hasStart)
                    if model.choices.hasStart { DatePicker("First day", selection: $model.choices.start, displayedComponents: .date) }
                    Toggle("Ending on a date", isOn: $model.choices.hasEnd)
                    if model.choices.hasEnd { DatePicker("Last day", selection: $model.choices.end, displayedComponents: .date) }
                    Button("Clear Filter") { model.choices = SearchChoices() }.disabled(model.choices == SearchChoices())
                }
                .formStyle(.grouped).frame(width: 320).fixedSize(horizontal: false, vertical: true)
            }
    }
}

/// Media of every chat.
struct GalleryView: View {
    @Environment(AppModel.self) private var model
    @State private var kind: SearchFilter.Kind?
    @State private var items: [Archive.MediaItem] = []
    @State private var isDone = false

    var body: some View {
        let names = Dictionary(model.conversations.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(items) { item in
                    MediaTile(item: item, chat: names[item.conversation] ?? "").onAppear { if item.id == items.last?.id { Task { await more() } } }
                }
            }
            .padding(24)
        }
        .overlay { if isDone, items.isEmpty { ContentUnavailableView("Nothing here", systemImage: "photo.on.rectangle.angled", description: Text(kind == nil ? "Photos and files appear here after a check." : "Try another type.")) } }
        .navigationTitle("Media").navigationSubtitle(isDone ? Format.count(items.count, "item", "items") : "")
        .toolbar {
            Picker("Type", selection: $kind) {
                Text("All types").tag(SearchFilter.Kind?.none)
                ForEach([SearchFilter.Kind.photo, .video, .audio, .file], id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.menu).help("Spam is left out")
        }
        // Again after a check has added something.
        .task(id: [kind?.rawValue ?? "", "\(model.status?.mediaFiles ?? 0)"]) {
            (items, isDone) = ([], false)
            await more()
        }
    }

    private func more() async {
        guard !isDone else { return }
        let start = items.count, wanted = kind, page = await model.gallery(kind, offset: start)
        guard items.count == start, kind == wanted else { return } // something else got there first
        items += page
        isDone = page.count < 200
    }
}
