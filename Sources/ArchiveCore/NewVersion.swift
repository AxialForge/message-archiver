import Foundation

/// Reads GitHub's answer about the latest release. The app only asks if the user turned that on.
public struct NewVersion: Codable, Equatable, Sendable {
    public let version: String, page: URL
    public static let source = URL(string: "https://api.github.com/repos/AxialForge/message-archiver/releases/latest")!
    private static let home = "https://github.com/AxialForge/message-archiver/releases/"

    /// Nil if there is nothing newer, or the answer is not one to trust.
    public static func read(_ data: Data, current: String) -> NewVersion? {
        struct Answer: Decodable { let tag_name: String, html_url: String, draft: Bool?, prerelease: Bool? }
        guard data.count < 1_000_000, let a = try? JSONDecoder().decode(Answer.self, from: data), a.draft != true, a.prerelease != true,
              a.html_url.hasPrefix(home), let page = URL(string: a.html_url), let new = numbers(a.tag_name), let old = numbers(current), isNewer(new, old) else { return nil }
        return NewVersion(version: new.map(String.init).joined(separator: "."), page: page)
    }

    static func numbers(_ text: String) -> [Int]? {
        let parts = text.drop { $0 == "v" }.split(separator: ".", omittingEmptySubsequences: false).map { $0.count < 7 ? Int($0) : nil }
        return (1...4).contains(parts.count) && parts.allSatisfy { $0 != nil && $0! >= 0 } ? parts.map { $0! } : nil
    }

    static func isNewer(_ a: [Int], _ b: [Int]) -> Bool {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
