import AppKit
import ArchiveCore
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Decrypts media. Thumbnails stay in memory. Only a file the user opens is written out.
actor MediaReader {
    private let archive: Archive
    private let cache = NSCache<NSString, CGImage>()
    private static let largestImage: Int64 = 150_000_000

    init(_ archive: Archive) {
        self.archive = archive
        cache.totalCostLimit = 200_000_000
    }

    func forgetThumbnails() { cache.removeAllObjects() }

    static func kind(of a: Archive.Attachment) -> UTType? {
        a.mime.flatMap { UTType(mimeType: $0) } ?? UTType(filenameExtension: (a.name as NSString).pathExtension)
    }

    func thumbnail(_ a: Archive.Attachment) -> CGImage? {
        guard let file = a.files.first, file.size <= Self.largestImage, !Task.isCancelled else { return nil }
        if let hit = cache.object(forKey: file.sha256 as NSString) { return hit }
        var data = Data()
        data.reserveCapacity(Int(file.size))
        guard (try? archive.media.read(file.sha256, { data.append($0) })) != nil,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary)
        else { return nil }
        cache.setObject(image, forKey: file.sha256 as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    /// The whole file, for playing. Voice messages are small, so anything large is not one.
    func audio(_ a: Archive.Attachment) -> Data? {
        guard let file = a.files.first, file.size <= 50_000_000 else { return nil }
        var data = Data()
        return (try? archive.media.read(file.sha256) { data.append($0) }) == nil ? nil : data
    }

    private var lengths: [Int64: Double] = [:]
    /// Nil if this Mac cannot play it.
    func audioLength(_ a: Archive.Attachment) -> Double? {
        if let known = lengths[a.id] { return known }
        guard !Task.isCancelled, let data = audio(a), let player = try? AVAudioPlayer(data: data), player.duration > 0 else { return nil }
        lengths[a.id] = player.duration
        return player.duration
    }

    /// Writes decrypted copies to a private temporary folder and returns them.
    func export(_ a: Archive.Attachment) throws -> [URL] {
        let folder = OpenedFiles.folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try a.files.enumerated().map { n, f in
            // Names come from other people, so they must not lead out of the folder.
            let raw = f.path.isEmpty ? a.name : "\(n)-" + (f.path as NSString).lastPathComponent
            let url = folder.appendingPathComponent(Archive.safeName(raw))
            try archive.media.export(f.sha256, to: url)
            try OpenedFiles.markAsReceived(url)
            return url
        }
    }
}

/// Decrypted copies of files the user opened. Emptied at launch and at quit.
enum OpenedFiles {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MessageArchiver-opened")
    static func removeAll() { try? FileManager.default.removeItem(at: folder) }

    /// Same mark a download gets, so macOS checks the file before anything can run.
    static func markAsReceived(_ file: URL) throws {
        var url = file, values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Message Archiver", kLSQuarantineTypeKey as String: kLSQuarantineTypeInstantMessageAttachment as String]
        try url.setResourceValues(values)
    }

    /// Plain documents open directly. Anything that could run code is only shown in Finder.
    @MainActor static func show(_ urls: [URL]) {
        let safe: [UTType] = [.image, .audiovisualContent, .audio, .pdf, .plainText, .vCard], unsafe: [UTType] = [.sourceCode, .script, .executable]
        if urls.count == 1, let type = UTType(filenameExtension: urls[0].pathExtension),
           safe.contains(where: type.conforms(to:)), !unsafe.contains(where: type.conforms(to:)) {
            NSWorkspace.shared.open(urls[0])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }
}
