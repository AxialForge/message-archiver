import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

enum ImagePreview {
    /// A JPEG that any browser or PDF reader can show. Nil if the data is not a picture this system can read.
    static func jpeg(from data: Data, longestSide: Int) -> Data? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longestSide] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(target) ? out as Data : nil
        #else
        return nil
        #endif
    }
}

#if canImport(AppKit)
import AppKit
import CoreText

/// Draws the pages directly, one message at a time, so length does not matter. The text can be selected and searched.
final class PDFWriter: ExportWriter {
    let fileName = "conversation.pdf"
    private let context: CGContext
    private let page: CGRect
    private let margin: CGFloat = 54, title: String, path: String
    private let day = DateFormatter(), time = DateFormatter()
    private var y: CGFloat = 0, number = 0, lastDay = ""

    private static let dim = CGColor(gray: 0.35, alpha: 1), black = CGColor(gray: 0.07, alpha: 1), white = CGColor(gray: 1, alpha: 1)
    private static let grey = CGColor(srgbRed: 0.9, green: 0.9, blue: 0.915, alpha: 1)
    private static let blue = CGColor(srgbRed: 0.043, green: 0.373, blue: 0.816, alpha: 1), green = CGColor(srgbRed: 0.122, green: 0.478, blue: 0.216, alpha: 1)

    init(folder: URL, header: ConversationExporter.Header, timeZone: TimeZone) throws {
        let url = folder.appendingPathComponent(fileName)
        try ConversationExporter.create(url)
        var box = Locale.current.measurementSystem == .us ? CGRect(x: 0, y: 0, width: 612, height: 792) : CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let c = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: header.title, kCGPDFContextCreator: "Message Archiver"] as CFDictionary)
        else { throw ArchiveError.cannotWrite(url.path) }
        (context, page, title, path) = (c, box, header.title, url.path)
        (day.dateStyle, day.timeStyle, day.timeZone) = (.full, .none, timeZone)
        (time.dateStyle, time.timeStyle, time.timeZone) = (.none, .short, timeZone)
        let stamp = DateFormatter()
        (stamp.dateStyle, stamp.timeStyle, stamp.timeZone) = (.long, .short, timeZone)

        newPage()
        text(header.title, size: 20, bold: true)
        text("With " + header.people.joined(separator: ", "), size: 10, color: Self.dim)
        text("Exported from Message Archiver on \(stamp.string(from: header.exportedAt)). Times are \(timeZone.identifier).", size: 10, color: Self.dim)
        for note in header.notes { text(note, size: 10, color: Self.dim) }
        y -= 8
    }

    func add(_ i: ConversationExporter.Item) throws {
        let m = i.message, date = Date(timeIntervalSince1970: Double(m.sentAt) / 1000)
        let today = m.sentAt > 0 ? day.string(from: date) : "Unknown date"
        if today != lastDay {
            y -= 8
            room(for: 60) // keep the day with its first message
            text(today, size: 9, bold: true, color: Self.dim, at: .center)
            lastDay = today
        }
        if let notice = i.notice { return text(notice, size: 9, color: Self.dim, at: .center) }
        let side: NSTextAlignment = m.isFromMe ? .right : .left
        room(for: 34) // keep the start of a message with its time
        if let q = i.quote { text("Reply to: " + (q.count > 160 ? q.prefix(160) + "…" : q), size: 9, color: Self.dim, at: side) }
        for f in i.files {
            if let image = f.image { picture(image, name: f.name, at: side) } else {
                text(f.path.map { "\(f.name), saved as \($0)" } ?? "\(f.name), \(f.isSaved ? "left out of this export" : "not in the archive yet")",
                     size: 10, color: Self.dim, at: side)
            }
        }
        if !m.text.isEmpty {
            text(m.text, size: 11, color: m.isFromMe ? Self.white : Self.black, at: side,
                 bubble: !m.isFromMe ? Self.grey : m.service == "iMessage" ? Self.blue : Self.green)
        }
        if let p = i.placeholder { text(p, size: 10, color: Self.dim, at: side) }
        let meta = [i.isGroup && !m.isFromMe ? i.sender : nil, m.sentAt > 0 ? time.string(from: date) : nil].compactMap { $0 } + i.marks
        text(meta.joined(separator: ", "), size: 8, color: Self.dim, at: side)
        y -= 6
    }

    func finish() throws {
        endPage()
        context.closePDF()
        // Core Graphics does not report a full disk, so check that the file was finished.
        guard let h = FileHandle(forReadingAtPath: path), let size = try? h.seekToEnd(), size > 32,
              (try? h.seek(toOffset: size - 32)) != nil, let tail = try? h.readToEnd(), tail.range(of: Data("%%EOF".utf8)) != nil
        else { throw ArchiveError.cannotWrite(path) }
    }

    // MARK: Drawing

    private func newPage() {
        context.beginPDFPage(nil)
        number += 1
        y = page.height - margin
    }

    private func endPage() {
        let line = CTLineCreateWithAttributedString(styled("\(title), page \(number)", size: 8, bold: false, color: Self.dim))
        context.textPosition = CGPoint(x: margin, y: margin / 2)
        CTLineDraw(line, context)
        context.endPDFPage()
    }

    private func room(for height: CGFloat) {
        if y - height < margin { endPage(); newPage() }
    }

    private func styled(_ s: String, size: CGFloat, bold: Bool, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
                                                   NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    }

    /// Text that does not fit goes on over as many pages as it needs.
    private func text(_ s: String, size: CGFloat, bold: Bool = false, color: CGColor = PDFWriter.black, at side: NSTextAlignment = .left, bubble: CGColor? = nil) {
        let setter = CTFramesetterCreateWithAttributedString(styled(s, size: size, bold: bold, color: color))
        let inset: CGFloat = bubble == nil ? 0 : 9, pad: CGFloat = bubble == nil ? 1 : 5
        let full = page.width - 2 * margin, width = (side == .left && bubble == nil ? full : full * 0.72) - 2 * inset
        let end = (s as NSString).length
        var start = 0
        while start < end {
            room(for: size * 1.5 + 2 * pad)
            var fit = CFRange()
            let limit = CGSize(width: width, height: y - margin - 2 * pad)
            let needed = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: start, length: 0), nil, limit, &fit)
            guard fit.length > 0 else {
                // One line taller than the space left. On a fresh page nothing more can be done.
                if y >= page.height - margin - 1 { return }
                endPage(); newPage()
                continue
            }
            let w = ceil(needed.width) + 1, h = ceil(needed.height)
            let x = switch side {
            case .right: page.width - margin - w - inset
            case .center: (page.width - w) / 2
            default: margin + inset
            }
            let frame = CGRect(x: x, y: y - pad - h, width: w, height: h)
            if let bubble {
                context.setFillColor(bubble)
                let box = frame.insetBy(dx: -inset, dy: -pad), corner = min(9, box.height / 2, box.width / 2)
                context.addPath(CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil))
                context.fillPath()
            }
            // A little extra height, so rounding never drops the last line.
            let area = CGRect(x: frame.minX, y: frame.minY - 2, width: w + 1, height: h + 2)
            CTFrameDraw(CTFramesetterCreateFrame(setter, fit, CGPath(rect: area, transform: nil), nil), context)
            y = frame.minY - pad - 2
            start += fit.length
        }
    }

    private func picture(_ jpeg: Data, name: String, at side: NSTextAlignment) {
        guard let provider = CGDataProvider(data: jpeg as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent), image.width > 0, image.height > 0
        else { return text(name + ", picture could not be shown", size: 10, color: Self.dim, at: side) }
        let scale = min(230 / CGFloat(image.width), 260 / CGFloat(image.height), 1)
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        room(for: size.height + 16)
        let x = side == .right ? page.width - margin - size.width : margin
        context.draw(image, in: CGRect(x: x, y: y - size.height, width: size.width, height: size.height))
        y -= size.height + 4
    }
}
#endif
