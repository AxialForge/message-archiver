import ArchiveCore
import SwiftUI

/// A category being made or changed.
struct LabelEdit: Identifiable, Equatable {
    var id: Int64?
    var name = "", color = "green"
    var senders: [String] = []
}

extension Archive.Label {
    static let colors = ["blue", "purple", "teal", "red", "green", "orange", "pink", "yellow", "brown", "gray"]
    static func tint(_ color: String) -> Color {
        switch color {
        case "purple": .purple
        case "teal": .teal
        case "red": .red
        case "green": .green
        case "orange": .orange
        case "pink": .pink
        case "yellow": .yellow
        case "brown": .brown
        case "gray": .gray
        default: .blue
        }
    }
    var tint: Color { Self.tint(color) }
    var symbol: String {
        switch kind {
        case .personal: "person"
        case .work: "briefcase"
        case .services: "building.2"
        case .security: "key"
        case nil: "tag"
        }
    }
}

extension AppModel {
    var labelFilterName: String {
        switch labelFilter {
        case .all: "Conversations"
        case .uncategorized: "Uncategorized"
        case .label(let id): library.labels.first { $0.id == id }?.name ?? "Conversations"
        }
    }
}

struct LabelDot: View {
    let label: Archive.Label
    var body: some View { Circle().fill(label.tint).frame(width: 8, height: 8).accessibilityLabel(label.name).help(label.name) }
}

struct LabelSidebarSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Spam is never counted here. It has its own filter.
        let shown = model.conversations.filter { $0.category != .spam }
        Section("Categories") {
            ForEach(model.library.labels) { l in
                Label { Text(l.name).fontWeight(.regular) } icon: { Image(systemName: l.symbol).foregroundStyle(l.tint) }
                    .badge(shown.count { $0.label?.id == l.id }).tag(AppModel.SidebarItem.label(.label(l.id)))
                    .contextMenu {
                        Button("Edit…") { model.labelEdit = LabelEdit(id: l.id, name: l.name, color: l.color) }
                        if l.kind == nil { Button("Delete", role: .destructive) { Task { await model.removeLabel(l.id) } } }
                    }
            }
            Label { Text("Uncategorized").fontWeight(.regular) } icon: { Image(systemName: "questionmark.circle").foregroundStyle(.secondary) }
                .badge(shown.count { $0.label == nil }).tag(AppModel.SidebarItem.label(.uncategorized))
            Button("New Category…", systemImage: "plus") { model.labelEdit = LabelEdit() }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }
}

/// `current` is what the user chose for each sender. Nil: the app sorts it.
struct LabelMenu: View {
    let senders: [String], current: [Int64?]
    var body: some View { Menu("Category") { LabelChoices(senders: senders, current: current) } }
}

struct LabelChoices: View {
    let senders: [String], current: [Int64?]
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.library.labels) { l in
            Toggle(l.name, isOn: Binding(get: { current.allSatisfy { $0 == l.id } }, set: { _ in Task { await model.setLabel(l.id, for: senders) } }))
        }
        Divider()
        Toggle("Automatic", isOn: Binding(get: { current.allSatisfy { $0 == nil } }, set: { _ in Task { await model.setLabel(nil, for: senders) } }))
        Button("New Category…") { model.labelEdit = LabelEdit(senders: senders) }
    }
}

struct LabelPicker: View {
    @Binding var filter: AppModel.LabelFilter
    @Environment(AppModel.self) private var model

    var body: some View {
        Picker("Category", selection: $filter) {
            Text("All categories").tag(AppModel.LabelFilter.all)
            ForEach(model.library.labels) { Text($0.name).tag(AppModel.LabelFilter.label($0.id)) }
            Text("Uncategorized").tag(AppModel.LabelFilter.uncategorized)
        }
        .pickerStyle(.menu)
    }
}

struct LabelEditor: View {
    @State private var edit: LabelEdit
    @State private var problem: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    init(edit: LabelEdit) { _edit = State(initialValue: edit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(edit.id == nil ? "New category" : "Edit category").font(.title2.bold())
            TextField("Name, for example School", text: $edit.name).textFieldStyle(.roundedBorder).onSubmit(save)
            HStack(spacing: 8) {
                ForEach(Archive.Label.colors, id: \.self) { c in
                    Button { edit.color = c } label: {
                        Circle().fill(Archive.Label.tint(c)).frame(width: 20, height: 20)
                            .overlay { if edit.color == c { Circle().strokeBorder(.primary, lineWidth: 2).padding(-3) } }
                    }
                    .buttonStyle(.plain).accessibilityLabel(c.capitalized).accessibilityAddTraits(edit.color == c ? .isSelected : [])
                }
            }
            if let problem { Text(problem).foregroundStyle(Palette.warningText) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(edit.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 380)
    }

    private func save() {
        Task {
            problem = await model.save(edit)
            if problem == nil { dismiss() }
        }
    }
}
