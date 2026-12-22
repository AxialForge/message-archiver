import ArchiveCore
import AVFoundation
import Observation
import SwiftUI

/// Plays one voice message at a time, straight from memory. Nothing decrypted is written to disk.
@MainActor @Observable
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var current: Int64?
    private(set) var isPlaying = false
    @ObservationIgnored private var player: AVAudioPlayer?

    func toggle(_ a: Archive.Attachment, _ media: MediaReader?) async {
        if current == a.id, let player {
            if player.isPlaying { player.pause(); isPlaying = false } else { isPlaying = player.play() }
            return
        }
        stop()
        current = a.id
        guard let data = await media?.audio(a), current == a.id, let p = try? AVAudioPlayer(data: data) else { return stop() }
        p.delegate = self
        player = p
        isPlaying = p.play()
    }

    /// 0 to 1.
    func progress(of id: Int64) -> Double { current == id ? player.map { $0.duration > 0 ? $0.currentTime / $0.duration : 0 } ?? 0 : 0 }

    func stop() {
        player?.stop()
        (player, current, isPlaying) = (nil, nil, false)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { Task { @MainActor in self.stop() } }
}

struct VoiceView: View {
    let attachment: Archive.Attachment
    @Environment(AppModel.self) private var model
    @State private var length: Double?
    @State private var isUnplayable = false

    var body: some View {
        let voice = model.voice, isCurrent = voice.current == attachment.id
        HStack(spacing: 10) {
            Button { Task { if isUnplayable { await model.open(attachment) } else { await voice.toggle(attachment, model.media) } } } label: {
                Image(systemName: isUnplayable ? "arrow.up.forward.app" : isCurrent && voice.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).frame(width: 20, height: 20).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel(isUnplayable ? "Open \(attachment.name)" : isCurrent && voice.isPlaying ? "Pause" : "Play \(attachment.name)")
            TimelineView(.animation(minimumInterval: 0.1, paused: !(isCurrent && voice.isPlaying))) { _ in
                Capsule().fill(.quaternary).frame(width: 150, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: 150 * voice.progress(of: attachment.id), height: 4) }
            }
            .accessibilityHidden(true)
            Text(isUnplayable ? "Audio" : length.map { Duration.seconds($0.rounded(.up)).formatted(.time(pattern: .minuteSecond)) } ?? " ").font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).background(Palette.received, in: .rect(cornerRadius: 18)).help(attachment.name)
        .contextMenu { Button("Open in Another App") { Task { await model.open(attachment) } } }
        .task(id: attachment.id) {
            length = await model.media?.audioLength(attachment)
            isUnplayable = length == nil
        }
    }
}

/// A call between messages.
struct CallLine: View {
    let call: CallItem
    var body: some View {
        Label {
            Text(call.type).fontWeight(.medium) + Text(", " + ([call.duration > 0 ? Format.length(call.duration) : call.result.lowercased()] + [Format.moment(call.startedAt)]).joined(separator: ", ")).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: call.isMissed ? "phone.arrow.down.left" : call.type.contains("video") ? "video" : call.direction == "Outgoing" ? "phone.arrow.up.right" : "phone.arrow.down.left")
                .foregroundStyle(call.isMissed ? .red : .secondary)
        }
        .font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 6)
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }.frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
