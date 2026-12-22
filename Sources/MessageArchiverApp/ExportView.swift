import ArchiveCore
import SwiftUI

struct ExportView: View {
    let export: ExportModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Export \(export.title)").font(.system(size: 22, weight: .bold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            switch export.phase {
            case .choosing: ExportChoices(export: export)
            case .running(let done, let total): ExportProgress(done: done, total: total, cancel: export.cancel)
            case .finished(let result): ExportDone(result: result)
            case .failed(let problem):
                Text(problem).foregroundStyle(Palette.warningText)
                HStack {
                    Spacer()
                    Button("Close") { dismiss() }
                    Button("Try again") { export.tryAgain() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        }
        .font(.system(size: 14)).foregroundStyle(.primary).padding(28).frame(width: 520)
        // Escape must not hide an export that is still being written.
        .interactiveDismissDisabled(export.isRunning)
    }
}

private struct ExportChoices: View {
    @Bindable var export: ExportModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if export.item == nil { Text("Every chat in its own folder, and the call log as a table.") }
            Text(summary).foregroundStyle(.secondary).task(id: export.key) { await export.measure() }

            Picker("Format", selection: $export.options.format) {
                FormatLabel(name: "Web page", detail: "Looks like the conversation and opens in any browser.").tag(ExportOptions.Format.webPage)
                FormatLabel(name: "PDF", detail: "Best for printing or sharing as a record. Videos and files are saved next to it.").tag(ExportOptions.Format.pdf)
                FormatLabel(name: "JSON", detail: "For scripts and other apps. Includes Apple's original fields if phone numbers are on.").tag(ExportOptions.Format.json)
            }
            .pickerStyle(.radioGroup)

            HStack(spacing: 24) {
                DatePicker("From", selection: $export.first, in: export.range.lowerBound...export.last, displayedComponents: .date)
                DatePicker("To", selection: $export.last, in: export.first...export.range.upperBound, displayedComponents: .date)
            }
            .fixedSize()

            VStack(alignment: .leading, spacing: 8) {
                Text("Include").fontWeight(.semibold)
                Toggle("Photos, videos and files", isOn: $export.options.includesMedia)
                Toggle("Items deleted in the Messages app", isOn: $export.options.includesDeleted)
                Toggle("Phone numbers and email addresses", isOn: $export.options.includesAddresses)
                if export.item == nil { Toggle("Spam", isOn: $export.includesSpam) }
            }

            Label("An export is not encrypted. Anyone who can open the folder can read it.", systemImage: "lock.open")
                .font(.system(size: 13)).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).controlSize(.large)
                Button("Export…") { export.chooseFolderAndRun() }.buttonStyle(.borderedProminent).controlSize(.large).disabled((export.estimate?.messages ?? 0) == 0)
            }
        }
    }

    private var summary: String {
        guard let e = export.estimate else { return "Counting…" }
        let messages = "\(e.messages.formatted()) \(e.messages == 1 ? "message" : "messages")"
        guard e.mediaFiles > 0 else { return messages }
        return messages + " and \(e.mediaFiles.formatted()) media \(e.mediaFiles == 1 ? "file" : "files"), about \(e.mediaBytes.formatted(.byteCount(style: .file)))"
    }
}

private struct FormatLabel: View {
    let name: LocalizedStringKey, detail: LocalizedStringKey
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).fontWeight(.semibold)
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
    }
}

private struct ExportProgress: View {
    let done: Int, total: Int, cancel: () -> Void
    var body: some View {
        ProgressView(value: Double(done), total: Double(max(total, done, 1))) { Text("\(done.formatted()) of \(total.formatted()) messages") }
        HStack {
            Spacer()
            Button("Cancel", action: cancel).controlSize(.large)
        }
    }
}

private struct ExportDone: View {
    let result: ConversationExporter.Result
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Text("\(result.messages.formatted()) \(result.messages == 1 ? "message" : "messages") saved in “\(result.folder.lastPathComponent)”.")
        if result.missingFiles > 0 {
            Text("\(result.missingFiles.formatted()) \(result.missingFiles == 1 ? "file is" : "files are") not in the archive yet, so the export only names \(result.missingFiles == 1 ? "it" : "them").")
                .foregroundStyle(Palette.warningText)
        }
        HStack {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }
    }
}
