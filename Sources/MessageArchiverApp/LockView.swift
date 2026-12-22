import SwiftUI

struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock").font(.system(size: 52)).accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Archive locked").font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Checks keep running.").font(.system(size: 14)).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if model.lock.hasTouchID {
                    Button("Use password") { Task { await model.unlock(passwordOnly: true) } }.controlSize(.large)
                    Button("Unlock with Touch ID") { Task { await model.unlock() } }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                } else {
                    Button("Unlock with password") { Task { await model.unlock() } }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                }
            }
            .disabled(model.lock.isAsking)
        }
        // The title bar must not keep the name of the chat that was open.
        .navigationTitle("Message Archiver").navigationSubtitle("")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
