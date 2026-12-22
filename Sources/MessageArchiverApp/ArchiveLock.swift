import ArchiveCore
import Foundation
import LocalAuthentication
import Observation
import Security

/// Locks the window. The archive files have their own protection: encryption, with the key in the Keychain.
@MainActor @Observable
final class ArchiveLock {
    private(set) var isLocked: Bool
    private(set) var rule: LockRule
    private(set) var isAsking = false
    /// False if the account has no password: then there is nothing to ask for.
    private(set) var isAvailable = true

    @ObservationIgnored var onLock: () -> Void = {}
    @ObservationIgnored private let options: LaunchOptions
    @ObservationIgnored private var context: LAContext?
    @ObservationIgnored private var lastUse = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(options: LaunchOptions) {
        self.options = options
        let rule = LockSetting.load(options)
        self.rule = rule
        isLocked = rule.locks(on: .launched)
        isAvailable = Self.hasPassword
        if !isAvailable { isLocked = false }
        watchIdleTime()
    }

    var hasTouchID: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    private static var hasPassword: Bool {
        var problem: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) || problem?.code != LAError.passcodeNotSet.rawValue
    }

    // MARK: Locking

    func handle(_ event: LockRule.Event) { if rule.locks(on: event) { lockNow() } }

    func lockNow() {
        cancel()
        isAvailable = Self.hasPassword
        guard !isLocked, isAvailable else { return }
        isLocked = true
        watch?.cancel()
        onLock()
    }

    /// The user did something in the window.
    func noteUse() { lastUse = ProcessInfo.processInfo.systemUptime }

    /// Uptime, not the clock, so changing the time does not keep it open. Uptime stops during sleep, but sleep locks.
    private func watchIdleTime() {
        watch?.cancel()
        guard !isLocked, let limit = rule.idleLimit else { return }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let left = self.map({ limit - (ProcessInfo.processInfo.systemUptime - $0.lastUse) }) else { return }
                if left <= 0 { self?.lockNow(); return }
                try? await Task.sleep(for: .seconds(left + 0.1))
            }
        }
    }

    // MARK: Unlocking

    func unlock(passwordOnly: Bool = false) async -> Bool {
        guard isLocked, await confirm("open your message archive", passwordOnly: passwordOnly) else { return false }
        openWithoutAsking()
        return true
    }

    func openWithoutAsking() {
        isLocked = false
        noteUse()
        watchIdleTime()
    }

    /// Takes away a question that is on screen.
    func cancel() { context?.invalidate() }

    /// Asks for Touch ID or the Mac password. macOS shows "Message Archiver is trying to <reason>".
    func confirm(_ reason: String, passwordOnly: Bool = false) async -> Bool {
        guard !isAsking else { return false }
        if options.fakesUnlock { return true }
        let context = LAContext()
        self.context = context
        isAsking = true
        defer { isAsking = false; self.context = nil }
        do {
            if passwordOnly, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .devicePasscode, nil) {
                return try await context.evaluateAccessControl(access, operation: .useItem, localizedReason: reason)
            }
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch { return false }
    }

    // MARK: The setting

    /// For the switch in Settings. Turning it back on starts with the default.
    var isRequired: Bool {
        get { rule != .never }
        set { chosenRule = newValue ? .fiveMinutes : .never }
    }

    /// For the picker in Settings. A looser choice takes effect once the owner confirms it.
    var chosenRule: LockRule {
        get { rule }
        set {
            guard newValue != rule else { return }
            Task {
                if newValue.isLooser(than: rule) { guard await confirm("change when the archive locks") else { return } }
                guard LockSetting.save(newValue, options) else { return }
                rule = newValue
                noteUse()
                watchIdleTime()
            }
        }
    }
}

/// Kept in the Keychain, where other programs cannot quietly change it, unlike a preference.
/// Deleting it only brings back the default, which locks.
private enum LockSetting {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: "message-archiver.lock", kSecAttrAccount as String: "rule"]
    private static let demoKey = "lockRule"

    /// Tests with a key file never touch the Keychain. An archive opened with the Keychain key always uses the real setting.
    static func load(_ options: LaunchOptions) -> LockRule {
        if options.keyFile != nil { return LockRule(stored: options.defaults.string(forKey: demoKey)) }
        var q = query, item: CFTypeRef?
        q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return LockRule(stored: nil) }
        return LockRule(stored: String(data: data, encoding: .utf8))
    }

    static func save(_ rule: LockRule, _ options: LaunchOptions) -> Bool {
        if options.keyFile != nil { options.defaults.set(rule.rawValue, forKey: demoKey); return true }
        let value = [kSecValueData as String: Data(rule.rawValue.utf8)]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query.merging(value) { $1 }.merging([kSecAttrLabel as String: "Message Archiver lock setting"]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
