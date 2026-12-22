import ArchiveCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $settings.theme) { ForEach(Theme.allCases) { Text($0.name).tag($0) } }
                Picker("Sent bubble color", selection: $settings.bubbleColor) { ForEach(BubbleColor.allCases) { Text($0.name).tag($0) } }
            }
            SecuritySection()
            Section("Archiving") {
                Picker(selection: $settings.interval) { ForEach(AppSettings.Interval.allCases) { Text($0.name).tag($0) } } label: {
                    Text("Check for new messages")
                    Text("Overdue checks run at login and after sleep.")
                }
                StartAtLoginRow()
                Toggle(isOn: $settings.copiesLargeMediaOnBattery) {
                    Text("Copy large media on battery")
                    Text("When off, files over 50 MB wait for power.")
                }
                ReminderRow()
            }
            Section("Archive") {
                LabeledContent("Location") { Text(model.folder.path).textSelection(.enabled) }
                LabeledContent {
                    Button("Export…", action: model.exportEverything)
                } label: {
                    Text("Export everything")
                    Text("Every chat and the call log, readable without this app. Not encrypted.")
                }
            }
            UpdateSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Settings").navigationSubtitle("")
        .onChange(of: settings.interval) { Task { await model.checkIfDue(trigger: "settings") } }
    }
}

private struct SecuritySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var lock = model.lock
        Section {
            Toggle(isOn: $lock.isRequired) {
                Text(lock.hasTouchID ? "Require Touch ID to open" : "Require your password to open")
                Text(lock.isAvailable ? "Your Mac password always works too." : "This Mac account has no password, so the archive cannot be locked.")
            }
            .disabled(!lock.isAvailable)
            if lock.rule != .never {
                Picker(selection: $lock.chosenRule) {
                    Text("1 minute").tag(LockRule.oneMinute)
                    Text("5 minutes").tag(LockRule.fiveMinutes)
                    Text("Only when the window closes").tag(LockRule.closingWindow)
                } label: {
                    Text("Lock when not used for")
                    Text("It also locks when the Mac sleeps or its screen locks.")
                }
                LabeledContent("Lock it right now") { Button("Lock") { lock.lockNow() } }
            }
            RecoveryKeyRow()
        } header: { Text("Security") } footer: {
            Label("Checks keep running while locked. Only seeing the messages needs you.", systemImage: "arrow.triangle.2.circlepath").formFooter()
        }
    }
}

private struct UpdateSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var updates = model.updates
        Section {
            Toggle(isOn: $updates.isOn) {
                Text("Look for new versions")
                Text("Asks GitHub once a day. This is the only time the app goes online by itself.")
            }
            if updates.isOn {
                LabeledContent("This is version \(UpdateModel.current)") {
                    if let new = updates.found { Link("Version \(new.version) is available", destination: new.page) }
                    else if let problem = updates.problem { Text(problem) } else if updates.isLooking { ProgressView().controlSize(.small) } else { Text("No newer version found") }
                }
            }
        } header: { Text("Updates") } footer: {
            Text("GitHub sees your internet address, as with any website. Nothing about you or your archive is sent. Nothing is downloaded or installed by itself.").formFooter()
        }
    }
}

private struct StartAtLoginRow: View {
    @State private var isOn = false
    @State private var problem: String?

    var body: some View {
        // macOS keeps this setting. It can also be changed in System Settings, so read it, never assume it.
        Toggle(isOn: $isOn) {
            Text("Start at login")
            Text(problem ?? "Keeps the menu bar item running.")
        }
        .disabled(!LaunchOptions.current.usesRealData)
        .onAppear { isOn = LoginItem.isOn }
        .onChange(of: isOn) { _, on in
            guard on != LoginItem.isOn else { return }
            problem = LoginItem.set(on)
            isOn = LoginItem.isOn
        }
    }
}

@MainActor enum LoginItem {
    static var isOn: Bool { LaunchOptions.current.usesRealData && SMAppService.mainApp.status == .enabled }

    /// Returns what went wrong, if anything.
    @discardableResult static func set(_ on: Bool) -> String? {
        guard LaunchOptions.current.usesRealData else { return nil }
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { return error.localizedDescription }
        return SMAppService.mainApp.status == .requiresApproval ? "Allow Message Archiver in System Settings > General > Login Items." : nil
    }
}

private struct RecoveryKeyRow: View {
    @Environment(AppModel.self) private var model
    @State private var key: Loaded<String>?

    var body: some View {
        LabeledContent {
            Button("Show…") { Task { key = await model.recoveryKey().map { Loaded(value: $0) } } }
        } label: {
            Text("Recovery key")
            Text("Opens the archive if this Mac or its Keychain is lost. Keep it somewhere else.")
        }
        .sheet(item: $key) { shown in
            VStack(alignment: .leading, spacing: 14) {
                Text("Recovery key").font(.headline)
                Text(shown.value).font(.system(size: 15, design: .monospaced)).textSelection(.enabled)
                Text("Write it down or put it in a password manager. Anyone who has it can open a copy of your archive.").foregroundStyle(.secondary)
                HStack { Spacer(); Button("Done") { key = nil }.keyboardShortcut(.defaultAction) }
            }
            .padding(20).frame(width: 460)
        }
    }
}

private struct ReminderRow: View {
    @Environment(AppModel.self) private var model
    @State private var booked: Date?
    @State private var isDenied = false

    var body: some View {
        @Bindable var settings = model.settings
        Picker(selection: $settings.reminderDays) {
            Text("1 day").tag(1)
            Text("3 days").tag(3)
            Text("7 days").tag(7)
            Text("Never").tag(0)
        } label: {
            Text("Remind me when no check has run for")
            Text(detail)
        }
        // Only a change books it again: just looking must not undo "Remind me tomorrow".
        .onChange(of: settings.reminderDays) {
            Task {
                await model.bookReminder()
                await read()
            }
        }
        .task(id: model.status?.archivedThrough) { await read() }
    }

    private func read() async {
        isDenied = await Reminder.isDenied()
        booked = await Reminder.booked()
    }

    private var detail: String {
        if isDenied { return "Notifications are off for Message Archiver. Turn them on in System Settings > Notifications." }
        if model.settings.reminderDays > 0, let booked { return "Set for \(booked.formatted(date: .abbreviated, time: .shortened)). Every check moves it forward." }
        return "Works with or without a schedule. The reminder has a Run now button."
    }
}
