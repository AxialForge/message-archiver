import Foundation

/// Reads the Mac's Phone and FaceTime history (a Core Data store).
enum CallSource {
    struct Call {
        let id: String, address: String?, startedAt: Int64, duration: Double
        let kind: String, outgoing: Bool, answered: Bool, raw: String
    }

    static func calls(path: String) throws -> [Call] {
        let db = try Database(path: path, mode: .readOnly), columns = try db.columns(of: "ZCALLRECORD")
        let missing = ["ZUNIQUE_ID", "ZADDRESS", "ZDATE", "ZDURATION", "ZORIGINATED", "ZANSWERED"].filter { !columns.contains($0) }
        guard missing.isEmpty else { throw ArchiveError.unsupportedSource(missing: missing.map { "ZCALLRECORD.\($0)" }) }
        return try db.rows("SELECT * FROM ZCALLRECORD ORDER BY ZDATE") { row in
            var v: [String: SQLValue] = [:]
            for i in 0..<row.columnCount { v[row.columnName(i)] = row.value(i) }
            func number(_ c: String) -> Double {
                switch v[c] { case .int(let x)?: return Double(x); case .real(let x)?: return x; default: return 0 }
            }
            func string(_ c: String) -> String? {
                var s: String?
                if case .text(let t)? = v[c] { s = t }
                if case .blob(let d)? = v[c] { s = String(data: d, encoding: .utf8) }
                return s?.isEmpty == false ? s : nil
            }
            let provider = string("ZSERVICE_PROVIDER") ?? "", kind: String
            switch Int(number("ZCALLTYPE")) {
            case 1: kind = "phone"
            case 8: kind = "facetime-video"
            case 16: kind = "facetime-audio"
            default: kind = provider.contains("FaceTime") ? "facetime" : provider.contains("Telephony") ? "phone" : "other"
            }
            let start = Int64((number("ZDATE") + Double(AppleTime.epoch)) * 1000)
            return Call(id: string("ZUNIQUE_ID") ?? "\(start)-\(string("ZADDRESS") ?? "")", address: string("ZADDRESS"),
                        startedAt: start, duration: number("ZDURATION"), kind: kind,
                        outgoing: number("ZORIGINATED") == 1, answered: number("ZANSWERED") == 1, raw: RawRow.json(v))
        }
    }
}

/// Keeps every original field, so a parsing mistake can be fixed later without the source.
/// Empty and zero fields are left out.
enum RawRow {
    static func json(_ values: [String: SQLValue]) -> String {
        var object: [String: Any] = [:]
        for (k, v) in values {
            switch v {
            case .null: continue
            case .int(let x): if x != 0 { object[k] = x }
            case .real(let x): if x != 0, x.isFinite { object[k] = x }
            case .text(let s): if !s.isEmpty { object[k] = s }
            case .blob(let d): object[k] = ["base64": d.base64EncodedString()]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
