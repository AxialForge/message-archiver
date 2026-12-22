import AppKit
import SwiftUI
import UserNotifications

@main
struct MessageArchiverApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(openArchive: delegate.openWindow).environment(delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Archive", action: delegate.openWindow).keyboardShortcut("0")
                CheckNowCommand(model: delegate.model)
                ExportCommand(model: delegate.model)
                Button("Export Everything…") { delegate.model.exportEverything() }.disabled(delegate.model.phase != .ready || delegate.model.lock.isLocked || delegate.model.export != nil)
                LockCommand(model: delegate.model)
            }
            CommandMenu("Conversation") { ConversationCommands().environment(delegate.model) }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { delegate.show(.settings) }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Link("Message Archiver Guide", destination: URL(string: "https://github.com/AxialForge/message-archiver/blob/main/docs/Guide.md")!)
                // The app never goes online by itself, so it cannot tell when there is a new version.
                Link("Look for a New Version", destination: URL(string: "https://github.com/AxialForge/message-archiver/releases/latest")!)
                Button("Licenses") { if let file = Bundle.main.url(forResource: "Licenses", withExtension: "txt") { NSWorkspace.shared.open(file) } }
            }
            CommandGroup(before: .sidebar) {
                ForEach(Array(AppModel.Section.allCases.dropLast().enumerated()), id: \.element) { n, section in
                    Button(section.rawValue) { delegate.show(section) }.keyboardShortcut(KeyEquivalent(Character("\(n + 1)")))
                }
                Divider()
            }
        }
    }
}

private struct MenuBarLabel: View {
    let model: AppModel
    var body: some View {
        Image(systemName: model.needsAttention ? "exclamationmark.triangle" : model.settings.isPaused ? "pause.circle" : "archivebox")
            .accessibilityLabel(model.needsAttention ? "Message Archiver, needs attention" : model.settings.isPaused ? "Message Archiver, paused" : "Message Archiver")
    }
}

private struct CheckNowCommand: View {
    let model: AppModel
    var body: some View {
        Button("Check Now") { Task { await model.check() } }
            .keyboardShortcut("r").disabled(model.isChecking || model.phase != .ready)
    }
}

private struct ExportCommand: View {
    let model: AppModel
    var body: some View {
        Button("Export Conversation…") { model.exportOpenChat() }
            .keyboardShortcut("e").disabled(model.chat == nil || model.export != nil || model.section != .conversations)
    }
}

/// What the right-click menu offers, for the chats that are selected.
private struct ConversationCommands: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let chosen = model.section == .conversations ? model.selectedConversations : []
        if chosen.isEmpty { Text("Select a conversation first") } else {
            LabelMenu(senders: chosen.flatMap(\.addresses), current: chosen.map { $0.isLabelChosen ? $0.label?.id : nil })
            SpamButtons(senders: chosen.flatMap(\.addresses), categories: Set(chosen.map(\.category)), hasMark: chosen.contains { $0.mark != nil })
            if chosen.count > 1, !chosen.contains(where: \.isGroup) { Button("Merge…") { model.mergeRequest = chosen } }
        }
    }
}

private struct LockCommand: View {
    let model: AppModel
    var body: some View {
        Button("Lock Archive") { model.lock.lockNow() }
            .keyboardShortcut("l").disabled(model.lock.isLocked || model.phase != .ready)
    }
}

/// Keeps the app running in the menu bar. The window is made here, not by SwiftUI,
/// so that starting at login does not open it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    let model = AppModel()
    private var window: NSWindow?
    private var timer: Timer?

    func show(_ section: AppModel.Section) {
        if !model.lock.isLocked { model.section = section }
        openWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.settings.theme.apply()
        OpenedFiles.removeAll()
        UNUserNotificationCenter.current().delegate = self
        Reminder.register()

        // The same question at launch, on wake and on a timer: is a check overdue?
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        let leaving = #selector(didLeaveMac)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: leaving, name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: leaving, name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved]) { [model] event in
            model.lock.noteUse()
            return event
        }
        let timer = Timer(timeInterval: 30, repeats: true) { [model] _ in Task { @MainActor in await model.checkIfDue(trigger: "timer") } }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if atLogin || LaunchOptions.current.startsInBackground {
            Task {
                await model.start()
                // Without an archive there is nothing to do in the background.
                if model.phase == .setup { openWindow() }
                await model.checkIfDue(trigger: "launch")
            }
        } else {
            openWindow()
            Task {
                await model.start()
                await model.checkIfDue(trigger: "launch")
            }
        }
    }

    @objc private func didLeaveMac() { model.lock.handle(.leftMac) }
    @objc private func didWake() { Task { await model.checkIfDue(trigger: "wake") } }

    /// Quitting in the middle would leave an unencrypted, half-written folder behind.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let export = model.latestExport, backup = model.backup, restore = model.latestRestore
        guard export?.isRunning == true || backup.isRunning || restore?.isRunning == true else { return .terminateNow }
        export?.cancel()
        backup.cancel()
        restore?.cancel()
        Task {
            while export?.isRunning == true || backup.isRunning || restore?.isRunning == true { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { OpenedFiles.removeAll() }

    // MARK: The window

    func openWindow() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { await model.windowOpened() }
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(rootView: RootView().environment(model).frame(minWidth: 900, minHeight: 560))
        host.sceneBridgingOptions = [.toolbars, .title]
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: host)
        window.title = "Message Archiver"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.isRestorable = false // macOS would save a picture of the messages
        window.acceptsMouseMovedEvents = true // moving over the window counts as using it
        window.delegate = self
        window.setContentSize(NSSize(width: 1200, height: 820))
        window.center()
        window.setFrameAutosaveName("main")
        return window
    }

    /// Closing the window leaves only the menu bar item. Checks go on.
    func windowWillClose(_ notification: Notification) {
        model.windowClosed()
        OpenedFiles.removeAll()
        NSApp.setActivationPolicy(.accessory)
    }

    /// By default an open sheet refuses to let the app quit, which also blocks a restart.
    func windowWillBeginSheet(_ notification: Notification) {
        Task { window?.attachedSheet?.preventsApplicationTerminationWhenModal = false }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openWindow()
        return false
    }

    // MARK: The reminder's buttons

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await model.start()
        switch response.actionIdentifier {
        case Reminder.run: await model.check(trigger: "reminder")
        case Reminder.snooze: await model.remindTomorrow()
        case UNNotificationDefaultActionIdentifier: openWindow()
        default: break
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            switch model.phase {
            case .starting: ProgressView()
            case .setup: SetupView()
            case .recovery(let key): RecoveryKeyView(key: key)
            case .needsKey: EnterKeyView()
            case .failed(let text): ContentUnavailableView("The archive could not be opened", systemImage: "exclamationmark.triangle", description: Text(text))
            // The content is taken away, not covered.
            case .ready: if model.lock.isLocked { LockView() } else { MainView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Also reachable from setup, on a new Mac.
        .sheet(item: Bindable(model).restore) { RestoreView(restore: $0) }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView().navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 280)
        } detail: {
            switch model.section {
            case .home: HomeView()
            case .conversations: ConversationsView()
            case .calls: CallsView()
            case .media: GalleryView()
            case .merge: MergeView()
            case .backup: BackupView()
            case .settings: SettingsView()
            }
        }
        .toolbar {
            // On every screen, so the window's top keeps one height.
            ToolbarItemGroup(placement: .primaryAction) {
                Button { Task { await model.check() } } label: {
                    if model.isChecking { ProgressView().controlSize(.small) } else { Label("Check Now", systemImage: "arrow.clockwise") }
                }
                .disabled(model.isChecking).help(model.isChecking ? "Checking for new messages" : "Check for new messages now")
                Button("Lock", systemImage: "lock") { model.lock.lockNow() }.help("Lock the archive")
            }
        }
        .sheet(item: $model.mergeRequest.loaded) { MergeConfirm(items: $0.value) }
        .alert("That did not work", isPresented: $model.actionProblem.isPresent) {} message: { Text(model.actionProblem ?? "") }
        .sheet(item: $model.labelEdit) { LabelEditor(edit: $0) }
        .sheet(item: $model.export) { ExportView(export: $0) }
        .alert("The file could not be opened", isPresented: $model.openProblem.isPresent) {} message: { Text(model.openProblem ?? "") }
    }
}

/// Something loaded for a sheet or popover. Passing it as the `item` hands the content
/// its value. With `isPresented` the content can be built from the old, empty one.
struct Loaded<Value>: Identifiable {
    let id = UUID()
    let value: Value
}

struct MergeItems: Identifiable {
    let value: [ConversationItem]
    var id: [Int64] { value.map(\.id) }
}

extension [ConversationItem]? {
    var loaded: MergeItems? {
        get { map(MergeItems.init) }
        set { self = newValue?.value }
    }
}

extension Optional {
    var isPresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebar) {
            ForEach(AppModel.Section.allCases) { s in
                Label(s.rawValue, systemImage: s.symbol).fontWeight(.regular).badge(s == .merge ? model.library.suggestions.count : 0).tag(AppModel.SidebarItem.section(s))
            }
            LabelSidebarSection()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { CheckStatusView() }
    }
}

struct CheckStatusView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Divider().padding(.bottom, 6)
            Text("Archived through").fontWeight(.semibold)
            Text(model.status?.archivedThrough.map(Format.moment) ?? "Never checked")
            NextCheckText(prefix: "Next check ").foregroundStyle(.secondary)
            if model.checkProblem != nil { Text("The last check failed. See Home.").foregroundStyle(Palette.warningText) }
            else if let waiting = model.waitingFiles { Text(waiting).foregroundStyle(Palette.warningText) }
        }
        .font(.callout).padding(.horizontal, 16).padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "in 12 min", kept current.
struct NextCheckText: View {
    let prefix: String
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let text = model.nextCheckText(now: context.date)
            Text(prefix.isEmpty ? text.prefix(1).uppercased() + text.dropFirst() : prefix + text)
        }
    }
}
