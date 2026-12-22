import Foundation

/// One page that works without a network, scripts or this app.
final class WebPageWriter: ExportWriter {
    let fileName = "index.html"
    private let out: TextFile
    private let day = DateFormatter(), time = DateFormatter()
    private var lastDay = ""

    init(folder: URL, header: ConversationExporter.Header, timeZone: TimeZone) throws {
        out = try TextFile(folder.appendingPathComponent(fileName))
        (day.dateStyle, day.timeStyle, day.timeZone) = (.full, .none, timeZone)
        (time.dateStyle, time.timeStyle, time.timeZone) = (.none, .short, timeZone)
        let stamp = DateFormatter()
        (stamp.dateStyle, stamp.timeStyle, stamp.timeZone) = (.long, .short, timeZone)
        // The policy blocks scripts and anything from the network, whatever a message contains.
        try out.write("""
            <!doctype html>
            <html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file:; media-src 'self' file:; style-src 'unsafe-inline'">
            <meta name="viewport" content="width=device-width, initial-scale=1"><meta name="referrer" content="no-referrer">
            <title>\(Self.escape(header.title))</title>
            <style>
            :root{color-scheme:light dark;--bg:#fff;--fg:#111;--dim:#55555b;--them:#e6e6e9;--line:#c9c9ce}
            @media(prefers-color-scheme:dark){:root{--bg:#1c1c1e;--fg:#f2f2f4;--dim:#b0b0b6;--them:#3a3a3d;--line:#4a4a50}}
            body{margin:0 auto;max-width:760px;padding:24px;background:var(--bg);color:var(--fg);font:15px/1.4 -apple-system,system-ui,sans-serif}
            header{border-bottom:1px solid var(--line);padding-bottom:14px}h1{font-size:22px;margin:0 0 4px}header p,.meta{color:var(--dim);font-size:13px;margin:2px 0}
            h2,.notice{font-size:12px;color:var(--dim);text-align:center;margin:20px 0 8px}
            .m{display:flex;flex-direction:column;align-items:flex-start;margin:8px 0;content-visibility:auto;contain-intrinsic-size:auto 60px}.me{align-items:flex-end}
            .b{background:var(--them);border-radius:18px;padding:8px 14px;max-width:75%;white-space:pre-wrap;overflow-wrap:anywhere;unicode-bidi:isolate}
            .me .b{background:#0b5fd0;color:#fff}.me.sms .b{background:#1f7a37}.b a{color:inherit}
            .q{border:1px solid var(--line);border-radius:14px;color:var(--dim);font-size:13px;padding:5px 11px;max-width:75%;margin-bottom:3px;overflow-wrap:anywhere}
            .f{border:1px solid var(--line);border-radius:14px;padding:8px 14px;font-size:14px;margin-bottom:3px;max-width:75%;overflow-wrap:anywhere}
            .p,video{max-width:min(75%,360px);margin-bottom:3px}.p img{display:block;max-width:100%}.p img,video{max-height:360px;border-radius:18px}.meta{font-size:12px;padding:0 6px}
            @media print{.m{break-inside:avoid;content-visibility:visible}}
            </style></head><body><header><h1>\(Self.escape(header.title))</h1>
            <p>With \(Self.escape(header.people.joined(separator: ", ")))</p>
            <p>Exported from Message Archiver on \(Self.escape(stamp.string(from: header.exportedAt))). Times are \(Self.escape(timeZone.identifier)).</p>
            \(header.notes.map { "<p>\(Self.escape($0))</p>" }.joined(separator: "\n"))
            </header><main>

            """)
    }

    func add(_ i: ConversationExporter.Item) throws {
        let m = i.message, date = Date(timeIntervalSince1970: Double(m.sentAt) / 1000)
        let today = m.sentAt > 0 ? day.string(from: date) : "Unknown date"
        var html = ""
        if today != lastDay { html += "<h2>\(Self.escape(today))</h2>\n"; lastDay = today }
        if let notice = i.notice { return try out.write(html + "<p class=\"notice\">\(Self.escape(notice))</p>\n") }
        html += "<div class=\"m\(m.isFromMe ? " me" : "")\(m.service == "iMessage" ? "" : " sms")\">"
        if let q = i.quote { html += "<div class=\"q\" dir=\"auto\">\(Self.escape(q))</div>" }
        for f in i.files { html += Self.file(f) }
        if !m.text.isEmpty { html += "<div class=\"b\" dir=\"auto\">\(Self.linked(m.text))</div>" }
        if let p = i.placeholder { html += "<div class=\"f\"><em>\(Self.escape(p))</em></div>" }
        let meta = [i.isGroup && !m.isFromMe ? i.sender : nil, m.sentAt > 0 ? time.string(from: date) : nil].compactMap { $0 } + i.marks
        try out.write(html + "<div class=\"meta\">\(Self.escape(meta.joined(separator: ", ")))</div></div>\n")
    }

    func finish() throws {
        try out.write("</main></body></html>\n")
        try out.close()
    }

    private static func file(_ f: ConversationExporter.Item.File) -> String {
        guard let path = f.path else {
            return "<div class=\"f\">\(escape(f.name)), \(f.isSaved ? "left out of this export" : "not in the archive yet")</div>"
        }
        let link = address(path)
        if let p = f.preview { return "<a class=\"p\" href=\"\(link)\"><img loading=\"lazy\" src=\"\(address(p))\" alt=\"\(escape(f.name))\"></a>" }
        let name = "<div class=\"f\"><a href=\"\(link)\" download>\(escape(f.name))</a></div>"
        if f.mime?.hasPrefix("video/") == true { return "<video controls preload=\"none\" src=\"\(link)\"></video>" + name }
        if f.mime?.hasPrefix("audio/") == true { return "<audio controls preload=\"none\" src=\"\(link)\"></audio>" + name }
        return name
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            case "\0": continue
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    private static func address(_ path: String) -> String {
        escape(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
    }

    /// Makes web links work. Only http and https: nothing else in a message may become a link.
    static func linked(_ text: String) -> String {
        var out = "", rest = Substring(text)
        while let start = rest.range(of: #"https?://[^\s<>"]+"#, options: [.regularExpression, .caseInsensitive]) {
            var link = String(rest[start])
            while let last = link.last, ".,;:!?)]}'".contains(last) { link.removeLast() }
            let end = rest.index(start.lowerBound, offsetBy: link.count)
            out += escape(String(rest[..<start.lowerBound])) + "<a href=\"\(escape(link))\" rel=\"noreferrer noopener\">\(escape(link))</a>"
            rest = rest[end...]
        }
        return out + escape(String(rest))
    }
}
