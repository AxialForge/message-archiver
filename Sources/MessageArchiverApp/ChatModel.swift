import ArchiveCore
import Foundation
import Observation

/// The open conversation: a window of loaded messages that grows at both ends.
@MainActor @Observable
final class ChatModel {
    let item: ConversationItem
    private(set) var rows: [MessageRow] = []
    private(set) var details: Archive.Details?
    private(set) var safety: SafetyReport.Facts?
    /// Calls after the last message.
    private(set) var lastCalls: [CallItem] = []
    private(set) var problem: String?
    private(set) var isLoaded = false
    /// A search result to point out.
    private(set) var highlighted: Int64?

    /// Adding messages above moves everything down, and at an edge macOS sticks to that edge.
    /// Either way the view must put this message back where it was.
    struct Hold: Equatable {
        let id: Int64
        /// Part of the way down, for both the row and the window: 0 is top to top, 1 is bottom to bottom.
        let fraction: Double
        let serial: Int
    }
    private(set) var hold: Hold?
    /// Where the rows on screen are, kept by the view.
    struct RowFrame: Equatable { let y, height, window: Double }
    @ObservationIgnored var frames: [Int64: RowFrame] = [:]
    @ObservationIgnored private var holds = 0

    private func hold(_ id: Int64, at fraction: Double) {
        holds += 1
        hold = Hold(id: id, fraction: fraction, serial: holds)
    }

    /// Keeps the row nearest the middle exactly where it is now.
    private func holdPlace() {
        let steady = frames.filter { abs($0.value.window - $0.value.height) > 40 }
        guard let (id, f) = steady.min(by: { abs($0.value.y + $0.value.height / 2 - $0.value.window / 2) < abs($1.value.y + $1.value.height / 2 - $1.value.window / 2) })
        else { return }
        // A row at y in a window of height w sits at the fraction where both points meet.
        hold(id, at: f.y / (f.window - f.height))
    }

    @ObservationIgnored var isAtTop = false
    @ObservationIgnored var isAtBottom = false

    @ObservationIgnored private let reader: ArchiveReader
    @ObservationIgnored private let names: NameBook
    @ObservationIgnored private var gaps: [Gap] = []
    /// With this person, oldest first.
    @ObservationIgnored private var calls: [CallItem]
    @ObservationIgnored private var hasOlder = true
    @ObservationIgnored private var hasNewer = false
    @ObservationIgnored private var isLoading = false
    private static let pageSize = 100, margin = 25

    init(item: ConversationItem, calls: [CallItem], reader: ArchiveReader, names: NameBook) {
        self.calls = calls.sorted { $0.startedAt < $1.startedAt }
        self.item = item
        self.reader = reader
        self.names = names
    }

    func open(at guid: String? = nil) async {
        isLoading = true
        do {
            gaps = try await reader.gaps()
            if let guid, let hit = try await reader.row(guid: guid, isGroup: item.isGroup, names: names) {
                let older = try await load(.before(hit.message.cursor)), newer = try await load(.after(hit.message.cursor))
                hasOlder = older.count == Self.pageSize
                hasNewer = newer.count == Self.pageSize
                rows = marked(older + [hit] + newer, after: nil)
                highlighted = hit.id
                hold(hit.id, at: 0.5)
            } else {
                let page = try await load(.latest)
                hasOlder = page.count == Self.pageSize
                rows = marked(page, after: nil)
            }
            findLastCalls()
            details = try await reader.details(of: item.id)
            safety = try await reader.safetyFacts(of: item.id)
        } catch { problem = "\(error)"; (hasOlder, hasNewer) = (false, false) }
        isLoaded = true
        await settle()
    }

    /// Reads the loaded messages again after a check: new ones, edits, reactions and files that arrived.
    func refresh(calls: [CallItem]) async {
        while isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        self.calls = calls.sorted { $0.startedAt < $1.startedAt }
        guard let first = rows.first, let last = rows.last else { return await open() }
        isLoading = true
        defer { isLoading = false }
        do {
            gaps = try await reader.gaps()
            var fresh = try await reader.row(guid: first.message.guid, isGroup: item.isGroup, names: names).map { [$0] } ?? []
            var reachedEnd = false
            while let from = fresh.last, !reachedEnd, !hasNewer || from.id != last.id {
                let page = try await reader.page(.after(from.message.cursor), of: item.id, isGroup: item.isGroup, names: names, limit: 500)
                reachedEnd = page.count < 500
                // While reading older messages, stop where the loaded part stops.
                if hasNewer, let end = page.firstIndex(where: { $0.id == last.id }) { fresh += page[...end] } else { fresh += page }
            }
            fresh = marked(fresh, after: nil)
            if fresh != rows { rows = fresh }
            findLastCalls()
            details = try await reader.details(of: item.id)
            safety = try await reader.safetyFacts(of: item.id)
        } catch { problem = "\(error)" }
    }

    /// Loads the next page a little before the user gets there.
    func rowAppeared(_ id: Int64) {
        guard !isLoading else { return }
        if hasOlder, rows.prefix(Self.margin).contains(where: { $0.id == id }) { Task { await loadOlder() } }
        else if hasNewer, rows.suffix(Self.margin).contains(where: { $0.id == id }) { Task { await loadNewer() } }
    }

    /// Lets the list settle, then loads on if the user is still at the edge.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(150))
        isLoading = false
        if hasOlder, isAtTop { await loadOlder() } else if hasNewer, isAtBottom { await loadNewer() }
    }

    private func loadOlder() async {
        guard !isLoading, let first = rows.first else { return }
        isLoading = true
        do {
            let page = try await load(.before(first.message.cursor))
            hasOlder = page.count == Self.pageSize
            guard let last = page.last else { isLoading = false; return }
            // The old first message may no longer be the first of its day.
            let seam = marked([first], after: last)
            holdPlace()
            rows.replaceSubrange(0..<1, with: marked(page, after: nil) + seam)
        } catch { problem = "\(error)"; hasOlder = false }
        await settle()
    }

    private func loadNewer() async {
        guard !isLoading, let last = rows.last else { return }
        isLoading = true
        do {
            let page = try await load(.after(last.message.cursor))
            hasNewer = page.count == Self.pageSize
            defer { findLastCalls() }
            if isAtBottom { hold(last.id, at: 1) }
            if !page.isEmpty { rows += marked(page, after: last) }
        } catch { problem = "\(error)"; hasNewer = false }
        await settle()
    }

    func versions(of message: Int64) async -> [String] { (try? await reader.versions(of: message)) ?? [] }
    func media(offset: Int) async -> [Archive.MediaItem] { (try? await reader.media(in: item.id, offset: offset)) ?? [] }

    private func load(_ page: ArchiveReader.Page) async throws -> [MessageRow] {
        try await reader.page(page, of: item.id, isGroup: item.isGroup, names: names, limit: Self.pageSize)
    }

    private func findLastCalls() {
        let end = rows.last?.message.sentAt ?? .min
        lastCalls = hasNewer ? [] : calls.filter { $0.startedAt >= end }
    }

    private func marked(_ page: [MessageRow], after previous: MessageRow?) -> [MessageRow] {
        var out = page, before = previous?.message.sentAt
        for i in out.indices {
            let at = out[i].message.sentAt
            // Before the first loaded message there may be more to load. Then its calls are not known yet.
            let start = before ?? (hasOlder ? at : .min)
            out[i].calls = calls.filter { $0.startedAt >= start && $0.startedAt < at }
            let sameDay = before.map { Calendar.current.isDate(Date(ms: $0), inSameDayAs: Date(ms: at)) } ?? false
            out[i].day = sameDay ? nil : Format.day(at)
            out[i].gap = before.flatMap { b in gaps.first { b < $0.to && at >= $0.to } }.map {
                "No check ran between \(Format.shortDate($0.from)) and \(Format.shortDate($0.to)). Messages deleted during that time may be missing."
            }
            before = at
        }
        return out
    }
}
