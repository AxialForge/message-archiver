import AppKit
import ArchiveCore
import Contacts
import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case starting, setup, recovery(String), needsKey, failed(String), ready }
    enum Section: String, CaseIterable, Identifiable {
        case home = "Home", conversations = "Conversations", calls = "Calls", media = "Media", merge = "Merge", backup = "Backup", settings = "Settings"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .home: "house"
            case .conversations: "bubble.left.and.bubble.right"
            case .calls: "phone"
            case .media: "photo.on.rectangle.angled"
            case .merge: "arrow.triangle.merge"
            case .backup: "externaldrive.badge.timemachine"
            case .settings: "gearshape"
            }
        }
    }
    /// Which senders a list shows.
    enum Scope: String, CaseIterable, Identifiable {
        case all = "All except spam", known = "Known senders", unknown = "Unknown senders", spam = "Spam"
        var id: Self { self }
        func includes(_ c: SenderCategory) -> Bool {
            switch self {
            case .all: c != .spam
            case .known: c == .known
            case .unknown: c == .unknown
            case .spam: c == .spam
            }
        }
    }
    /// Which category a list shows.
    enum LabelFilter: Hashable {
        case all, uncategorized, label(Int64)
        func includes(_ label: Archive.Label?) -> Bool {
            switch self {
            case .all: true
            case .uncategorized: label == nil
            case .label(let id): label?.id == id
            }
        }
    }
    /// What the sidebar can select. A category is the conversation list, filtered.
    enum SidebarItem: Hashable { case section(Section), label(LabelFilter) }

    /// A row in the conversation list.
    enum RowID: Hashable { case conversation(Int64), hit(Int64) }

    private(set) var phase = Phase.starting
    var section = Section.home
    private(set) var library = Library()
    var conversations: [ConversationItem] { library.conversations }
    var scope = Scope.all
    var callScope = Scope.all
    var labelFilter = LabelFilter.all
    var callLabelFilter = LabelFilter.all
    /// The category being made or changed. A new one is given to `senders`.
    var labelEdit: LabelEdit?
    var sidebar: SidebarItem? {
        get { section == .conversations && labelFilter != .all ? .label(labelFilter) : .section(section) }
        set {
            switch newValue {
            case .section(let s): (section, labelFilter) = (s, .all)
            case .label(let f): (section, labelFilter) = (.conversations, f)
            case nil: break
            }
        }
    }
    var selection: Set<RowID> = [] { didSet { if selection != oldValue { selectionChanged() } } }
    private(set) var hits: [SearchHit] = []
    private(set) var isSearching = false
    private(set) var status: Archive.Status?
    private(set) var lastRun: Archive.Run?
    private(set) var names = NameBook()
    private(set) var chat: ChatModel?
    private(set) var isChecking = false
    /// The export on screen, or running behind the lock screen.
    var export: ExportModel? { didSet { if let export { latestExport = export } } }
    /// Kept apart from the sheet: when the app quits, macOS closes the sheet before asking whether it may.
    @ObservationIgnored private(set) var latestExport: ExportModel?
    private(set) var checkProblem: String?
    let settings = AppSettings(defaults: LaunchOptions.current.defaults)
    let lock = ArchiveLock(options: LaunchOptions.current)
    var openProblem: String?
    var actionProblem: String?
    /// Conversations waiting for a yes in the merge sheet.
    var mergeRequest: [ConversationItem]?
    var query = ""
    /// Narrows the search, also without words.
    var choices = SearchChoices()
    let voice = VoicePlayer()
    let updates = UpdateModel(options: LaunchOptions.current)
    var sort = Archive.Sort.recent
    private(set) var folder = LaunchOptions.current.archiveFolder

    let backup = BackupModel(options: LaunchOptions.current)
    var restore: RestoreModel? { didSet { if let restore { latestRestore = restore } } }
    @ObservationIgnored private(set) var latestRestore: RestoreModel?

    @ObservationIgnored private var reader: ArchiveReader?
    @ObservationIgnored private(set) var media: MediaReader?
    @ObservationIgnored private let options = LaunchOptions.current
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var isWindowOpen = false
    @ObservationIgnored private var hasNames = false
    @ObservationIgnored private var contactsReload: Task<Void, Never>?
    /// The chat to return to after unlocking.
    @ObservationIgnored private var lastChat: Int64?
    /// Covers checks that failed before the archive could note them.
    private var lastAttempt: CheckSchedule.Attempt?

    init() {
        lock.onLock = { [weak self] in self?.forgetContent() }
        NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.contactsChanged() }
        }
    }

    // MARK: Opening and setting up

    /// Safe to call from anywhere, any number of times.
    func start() async {
        if starting == nil {
            starting = Task {
                if Archive.exists(at: folder) { await open() }
                else if options.hasRememberedFolder { phase = .failed("There is no archive in \(folder.path). If it is on another drive, attach that drive. Message Archiver keeps trying.") }
                else { phase = .setup }
            }
        }
        await starting?.value
    }

    private func open() async {
        do {
            // Two connections, so decrypting pictures never holds up the message list.
            let folder = folder, options = options
            (reader, media) = try await Task.detached {
                (ArchiveReader(try Archive.open(at: folder, keyStore: options.keyStore)), MediaReader(try Archive.open(at: folder, keyStore: options.keyStore)))
            }.value
            phase = .ready
            await refreshStatus()
            if isWindowOpen { await windowOpened() }
        } catch ArchiveError.keyMissing { phase = .needsKey } catch { phase = .failed("\(error)") }
    }

    /// Lists and contact names are only read while there is an unlocked window to show them in.
    func windowOpened() async {
        isWindowOpen = true
        guard phase == .ready else { return }
        if lock.isLocked { await unlock() } else { await loadContent() }
    }

    func unlock(passwordOnly: Bool = false) async {
        guard await lock.unlock(passwordOnly: passwordOnly) else { return }
        await loadContent()
        if let lastChat { selection = [.conversation(lastChat)] }
        lastChat = nil
    }

    /// Locking drops what was read, so nothing private is left behind the lock screen.
    private func forgetContent() {
        voice.stop()
        lastChat = chat?.item.id
        selection = []
        choices = SearchChoices()
        chat = nil
        library = Library()
        (hits, query, openProblem, actionProblem, mergeRequest, labelEdit) = ([], "", nil, nil, nil, nil)
        if restore?.isUnderWay != true { restore = nil } // one that has finished still has to be decided on
        names = NameBook()
        hasNames = false
        // One that is running, or has just finished, is shown again after unlocking.
        if export?.phase == .choosing { export = nil }
        OpenedFiles.removeAll()
        if let media { Task { await media.forgetThumbnails() } }
    }

    private func loadContent() async {
        await refresh()
        await refreshChat()
        if !hasNames {
            hasNames = true
            await loadNames()
        }
    }

    private func loadNames() async {
        let book: NameBook = if let home = options.home { .demo(home: home) } else { await .load() }
        guard !lock.isLocked, book != names else { return }
        names = book
        await refresh()
        // The open chat took its names from the old book.
        if let id = chat?.item.id { open(conversation: id, force: true) }
    }

    /// macOS sends this in bursts while contacts sync.
    private func contactsChanged() async {
        guard hasNames, isWindowOpen, !lock.isLocked else { return }
        contactsReload?.cancel()
        contactsReload = Task {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            await loadNames()
        }
    }

    func windowClosed() {
        voice.stop()
        isWindowOpen = false
        lock.cancel()
        lock.handle(.windowClosed)
    }

    /// Nil if the owner did not confirm.
    func recoveryKey() async -> String? {
        guard let id = reader?.archiveID, await lock.confirm("show the recovery key") else { return nil }
        return try? options.keyStore(id).load()?.recoveryKey
    }

    func choose(folder new: URL) -> String? {
        let path = new.resolvingSymlinksInPath().path
        let isLocal = (try? new.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        if !isLocal || path.contains("/Library/Mobile Documents") || path.contains("/Library/CloudStorage") {
            return "Choose a folder on this Mac or an attached drive. Shared and cloud folders are for backups only."
        }
        folder = Archive.exists(at: new) ? new : new.appendingPathComponent("Message Archive")
        return nil
    }

    /// Makes a new archive, or opens the one already in the chosen folder.
    func createArchive() async {
        if Archive.exists(at: folder) {
            options.remember(folder: folder)
            await open()
            return await check()
        }
        do {
            phase = .recovery(try Archive.create(at: folder, keyStore: options.keyStore).key.recoveryKey)
            options.remember(folder: folder)
        } catch { phase = .failed("\(error)") }
    }

    func recoveryKeySaved() async {
        lock.openWithoutAsking() // a new, empty archive, and its maker is here
        await open()
        guard phase == .ready else { return }
        // On by default, as the setup screen says. The Settings screen turns it off.
        LoginItem.set(true)
        await check()
    }

    func unlock(with recoveryKey: String) async -> String? {
        do {
            let key = try MasterKey(recoveryKey: recoveryKey)
            try options.keyStore(Archive.open(at: folder, key: key).id).save(key)
        } catch { return "\(error)" }
        lock.openWithoutAsking() // the recovery key is stronger proof than a fingerprint
        await open()
        return nil
    }

    /// Whether macOS lets this app read Messages (Full Disk Access).
    func canReadMessages() -> Bool {
        guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: options.sources.messages)) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 1)) != nil
    }

    // MARK: Restoring

    func startRestore(from set: URL? = nil) {
        restore = RestoreModel(options: options, near: folder, source: set)
    }

    /// Makes a restored archive the one this app uses. The old one stays where it is.
    func use(_ restored: URL, typedKey: MasterKey?) async -> String? {
        guard !isChecking, !backup.isRunning else { return "Wait until the check or backup that is running has finished." }
        do {
            // On a new Mac the key is not in the Keychain yet.
            if let typedKey {
                let id = try Archive.open(at: restored, key: typedKey).id
                if try options.keyStore(id).load() == nil { try options.keyStore(id).save(typedKey) }
            }
        } catch { return "\(error)" }
        if phase == .setup { LoginItem.set(true) } // as setting up a new archive does
        forgetContent()
        lastChat = nil
        (reader, media, status, lastRun, lastAttempt) = (nil, nil, nil, nil, nil)
        folder = restored
        options.remember(folder: restored)
        phase = .starting
        if typedKey != nil { lock.openWithoutAsking() } // the recovery key is stronger proof than a fingerprint
        await open()
        return nil
    }

    // MARK: Reading

    func refresh() async {
        guard let reader else { return }
        guard !lock.isLocked else { return await refreshStatus() }
        do {
            let fresh = try await reader.library(sort: sort, names: names)
            // It may have locked while reading.
            if !lock.isLocked, fresh != library { library = fresh }
        } catch { checkProblem = "\(error)" }
        await refreshStatus()
    }

    private func refreshStatus() async {
        guard let reader, let (status, run) = try? await reader.status() else { return }
        self.status = status
        lastRun = run
    }

    func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let choices = choices
        guard let reader, !text.isEmpty || choices.isActive else { hits = []; isSearching = false; return }
        isSearching = true
        // Wait for a pause in typing.
        guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
        let found = (try? await reader.search(text, choices, names: names)) ?? []
        if !Task.isCancelled, !lock.isLocked { hits = found; isSearching = false }
    }

    private func selectionChanged() {
        guard selection.count == 1, let row = selection.first else {
            if selection.count > 1 { chat = nil }
            return
        }
        switch row {
        case .conversation(let id): open(conversation: id)
        case .hit(let id): if let hit = hits.first(where: { $0.id == id }) { open(conversation: hit.conversation, at: hit.guid) }
        }
    }

    /// From another screen: shows the conversation, whatever filter is on.
    func show(conversation id: Int64, at guid: String? = nil) {
        guard let item = conversations.first(where: { $0.id == id }) else { return }
        query = ""
        choices = SearchChoices()
        if !labelFilter.includes(item.label) { labelFilter = .all }
        if !scope.includes(item.category) { scope = item.category == .spam ? .spam : .all }
        section = .conversations
        selection = [.conversation(id)]
        if guid != nil { open(conversation: id, at: guid) }
    }

    private func open(conversation id: Int64, at guid: String? = nil, force: Bool = false) {
        guard !lock.isLocked, let reader, let item = conversations.first(where: { $0.id == id }), force || guid != nil || chat?.item.id != id else { return }
        voice.stop()
        let model = ChatModel(item: item, calls: calls(with: item), reader: reader, names: names)
        chat = model
        Task { await model.open(at: guid) }
    }

    // MARK: Spam and merging

    /// The conversation with one phone number or email, for the call list.
    func conversation(with address: String) -> Int64? {
        guard !address.isEmpty else { return nil }
        let key = Archive.senderKey(address)
        return conversations.first { !$0.isGroup && $0.addresses.contains { Archive.senderKey($0) == key } }?.id
    }

    /// Calls with the person of a chat, from any number on their contact card.
    private func calls(with item: ConversationItem) -> [CallItem] {
        guard !item.isGroup else { return [] }
        let keys = Set(item.addresses.map(Archive.senderKey)), cards = Set(item.addresses.compactMap(names.card(for:)))
        return library.calls.filter { c in !c.address.isEmpty && (keys.contains(Archive.senderKey(c.address)) || names.card(for: c.address).map(cards.contains) == true) }
    }

    private func refreshChat() async {
        guard let chat else { return }
        await chat.refresh(calls: calls(with: conversations.first { $0.id == chat.item.id } ?? chat.item))
    }

    func gallery(_ kind: SearchFilter.Kind?, offset: Int) async -> [Archive.MediaItem] {
        guard !lock.isLocked, let reader else { return [] }
        return (try? await reader.gallery(kind, without: conversations.filter { $0.category == .spam }.map(\.id), offset: offset)) ?? []
    }

    var selectedConversations: [ConversationItem] {
        conversations.filter { selection.contains(.conversation($0.id)) }
    }

    func mark(_ senders: [String], spam: Bool?) async { await change { try await $0.mark(senders, spam: spam) } }
    func setLabel(_ id: Int64?, for senders: [String]) async { await change { try await $0.setLabel(id, for: senders) } }
    func removeLabel(_ id: Int64) async {
        if labelFilter == .label(id) { labelFilter = .all }
        if callLabelFilter == .label(id) { callLabelFilter = .all }
        await change { try await $0.removeLabel(id) }
    }
    /// Returns what is wrong with the name, if anything.
    func save(_ edit: LabelEdit) async -> String? {
        guard !lock.isLocked, let reader else { return nil }
        do {
            if let id = edit.id { try await reader.changeLabel(id, name: edit.name, color: edit.color) } else {
                let id = try await reader.addLabel(edit.name, color: edit.color)
                if !edit.senders.isEmpty { try await reader.setLabel(id, for: edit.senders) }
            }
        } catch { return "\(error)" }
        await change { _ in }
        return nil
    }
    func merge(_ ids: [Int64], into target: Int64) async { await change { try await $0.merge(ids, into: target) } }
    func split(_ address: String) async { await change { try await $0.split(address) } }
    func keepApart(_ ids: [Int64]) async { await change { try await $0.keepApart(ids) } }

    private func change(_ body: (ArchiveReader) async throws -> Void) async {
        guard !lock.isLocked, let reader else { return }
        do { try await body(reader) } catch { actionProblem = "\(error)" }
        await refresh()
        // A merge can take away the open conversation, or change what is in it.
        guard let id = chat?.item.id else { return }
        if let item = conversations.first(where: { $0.id == id }) {
            if item != chat?.item { open(conversation: id, force: true) }
        } else {
            chat = nil
            selection = []
        }
    }

    func open(_ attachment: Archive.Attachment) async {
        guard !lock.isLocked, let media, attachment.isSaved else { return }
        do {
            let files = try await media.export(attachment)
            if lock.isLocked { OpenedFiles.removeAll() } else { OpenedFiles.show(files) }
        } catch { openProblem = "\(error)" }
    }

    func exportOpenChat() {
        guard section == .conversations, let chat else { return }
        startExport(of: chat.item, from: chat.details?.firstMessageAt)
    }

    func exportEverything() {
        Task { startExport(of: nil, from: (try? await reader?.firstMessageAt()) ?? nil) }
    }

    private func startExport(of item: ConversationItem?, from first: Int64?) {
        guard !lock.isLocked, phase == .ready, export == nil, latestExport?.isRunning != true, let reader else { return }
        let folder = folder, options = options, spam = Set(conversations.filter { $0.category == .spam }.map(\.id))
        export = ExportModel(item: item, firstMessageAt: first, spam: spam, reader: reader, names: names) {
            try Archive.open(at: folder, keyStore: options.keyStore)
        }
    }

    // MARK: Checking

    /// The latest try, whether or not the archive could write it down.
    private var latest: CheckSchedule.Attempt? {
        [lastRun?.attempt, lastAttempt].compactMap { $0 }.max { $0.startedAt < $1.startedAt }
    }

    /// Called at launch, on wake and by the timer.
    func checkIfDue(trigger: String) async {
        // A drive that was missing may be back.
        if case .failed = phase, Archive.exists(at: folder) { await open() }
        guard phase == .ready, !isChecking else { return }
        let now = Date()
        // Files that waited for power should not wait for the next check too.
        let canCopyWaiting = (status?.postponedMedia ?? 0) > 0 && !postponesLargeFiles && !settings.isPaused && settings.interval != .never
            && (latest?.succeeded ?? true)
        if canCopyWaiting || settings.schedule.isDue(after: latest, now: now) { await check(trigger: trigger) }
        // After the check, so a backup has the latest.
        backup.runIfDue(folder: folder)
        updates.lookIfDue()
    }

    private var postponesLargeFiles: Bool { !settings.copiesLargeMediaOnBattery && Power.isOnBattery }

    func check(trigger: String = "manual") async {
        guard !isChecking, phase == .ready else { return }
        isChecking = true
        defer { isChecking = false }
        let folder = folder, options = options, startedAt = Date()
        let copiesLarge = settings.copiesLargeMediaOnBattery
        // Keeps macOS from slowing the check down while no window is open. The Mac may still sleep.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Archiving messages")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var hasNews = false
        do {
            let summary = try await Task.detached(priority: .utility) {
                let importer = Importer(archive: try Archive.open(at: folder, keyStore: options.keyStore), paths: options.sources)
                // Asked for each file, so unplugging halfway through is noticed.
                importer.postpone = { size in !copiesLarge && size > Power.largeFile && Power.isOnBattery }
                return try importer.run(trigger: trigger)
            }.value
            lastAttempt = .init(startedAt: startedAt, succeeded: true)
            hasNews = summary.newMessages + summary.changedMessages + summary.newMedia + summary.newCalls > 0
            checkProblem = nil
        } catch ArchiveError.alreadyRunning {
            // Another copy, such as the command line tool, is doing it.
            lastAttempt = .init(startedAt: startedAt, succeeded: false)
        } catch {
            lastAttempt = .init(startedAt: startedAt, succeeded: false)
            checkProblem = "\(error)"
        }
        await refreshStatus()
        if lastAttempt?.succeeded == true { await bookReminder() }
        if isWindowOpen, hasNews || trigger == "manual" {
            await refresh()
            await refreshChat()
        }
    }

    // MARK: The reminder

    private var lastGoodCheck: Date? { status?.archivedThrough.map(Date.init(ms:)) }

    func bookReminder() async {
        guard settings.reminderDays > 0, let lastGoodCheck else { return Reminder.cancel() }
        // macOS asks only once. Do it while the user is looking, not from the background.
        if isWindowOpen, options.usesRealData { await Reminder.askPermission() }
        await Reminder.book(lastCheck: lastGoodCheck, days: settings.reminderDays)
    }

    func remindTomorrow() async {
        if let lastGoodCheck { await Reminder.remindTomorrow(lastCheck: lastGoodCheck) }
    }

    // MARK: Words for the sidebar and the menu bar

    var needsAttention: Bool {
        if checkProblem != nil || backup.isLate { return true }
        switch phase {
        case .failed, .needsKey: return true
        default: return false
        }
    }

    func nextCheckText(now: Date) -> String {
        if isChecking { return "running now" }
        if settings.isPaused { return "paused" }
        guard let next = settings.schedule.next(after: latest, now: now) else { return "when you ask" }
        let minutes = Int((next.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return "in a moment" }
        return minutes < 60 ? "in \(minutes) min" : "in \(Int((Double(minutes) / 60).rounded())) hr"
    }

    var lastCheckText: String {
        guard let lastRun else { return "None yet" }
        switch lastRun.status {
        case "ok":
            let messages = lastRun.newMessages, files = lastRun.newMedia
            let parts = [messages > 0 ? "\(messages.formatted()) new \(messages == 1 ? "message" : "messages")" : nil,
                         files > 0 ? "\(files.formatted()) \(files == 1 ? "file" : "files")" : nil].compactMap { $0 }
            return parts.isEmpty ? "Nothing new" : parts.joined(separator: ", ")
        case "running": return isChecking ? "Running" : "Interrupted"
        default: return lastRun.status.capitalized
        }
    }

    /// "2 files not on this Mac, 1 waiting for power", or nil if every file is archived.
    var waitingFiles: String? {
        guard let status, status.missingMedia > 0 else { return nil }
        let away = status.missingMedia - status.postponedMedia
        return [away > 0 ? "\(away) \(away == 1 ? "file" : "files") not on this Mac" : nil,
                status.postponedMedia > 0 ? "\(status.postponedMedia) \(status.postponedMedia == 1 ? "file" : "files") waiting for power" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}
