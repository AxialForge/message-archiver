import Foundation

/// A field Apple keeps for calls. The names are Apple's and undocumented, so a readable name is only given where the meaning is clear.
struct CallField: Identifiable, Equatable, Hashable, Sendable {
    let name: String, count: Int
    var id: String { name }

    private static let titles = [
        "ZNAME": "Caller ID name", "ZLOCATION": "Location", "ZISO_COUNTRY_CODE": "Country", "ZSERVICE_PROVIDER": "Service",
        "ZREAD": "Seen", "ZDISCONNECTED_CAUSE": "Reason it ended", "ZJUNKCONFIDENCE": "Junk confidence", "ZJUNKIDENTIFICATIONCATEGORY": "Junk category",
        "ZBLOCKEDBYEXTENSION": "Blocked by an app", "ZFILTERED_OUT_REASON": "Filter reason", "ZVERIFICATIONSTATUS": "Number verified",
        "ZHANDLE_TYPE": "Address kind", "ZCALL_CATEGORY": "Call category", "ZHASMESSAGE": "Has voicemail", "ZEMERGENCYMEDIATYPE": "Emergency media",
    ]
    /// Shown by the app's own columns, or Core Data bookkeeping.
    private static let hidden: Set<String> = ["Z_PK", "Z_ENT", "Z_OPT", "ZADDRESS", "ZDATE", "ZDURATION", "ZORIGINATED", "ZANSWERED", "ZCALLTYPE", "ZUNIQUE_ID"]

    var isUseful: Bool { !Self.hidden.contains(name) }
    var title: String { Self.title(of: name) }

    static func title(of name: String) -> String {
        if let t = titles[name] { return t }
        let words = (name.hasPrefix("Z") ? String(name.dropFirst()) : name).replacingOccurrences(of: "_", with: " ").lowercased()
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Yes and no for fields that are clearly switches.
    static func text(_ value: String?, of name: String) -> String {
        guard let value else { return "" }
        if ["ZREAD", "ZBLOCKEDBYEXTENSION", "ZHASMESSAGE"].contains(name) { return value == "0" ? "No" : "Yes" }
        return value
    }
}
