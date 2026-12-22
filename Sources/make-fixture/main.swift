import ArchiveTestSupport
import Foundation

// make-fixture <folder> [messages]
// make-fixture <folder> demo     a few chats that show every kind of message, plus one of 50,000
// make-fixture <folder> demo-short   the same without the long one
// Writes a made-up home folder. Then try:
//   message-archiver run --home <folder> --messages <folder>/Library/Messages/chat.db \
//     --calls "<folder>/Library/Application Support/CallHistoryDB/CallHistory.storedata" --archive <a> --key-file <k>
let arguments = CommandLine.arguments
guard arguments.count > 1 else { print("make-fixture <folder> [messages]"); exit(1) }
if arguments.count > 2, arguments[2].hasPrefix("demo") {
    try makeDemo(at: URL(fileURLWithPath: arguments[1]), withLongChat: arguments[2] == "demo")
    exit(0)
}
let total = arguments.count > 2 ? Int(arguments[2]) ?? 1000 : 1000
let f = try Fixture(at: URL(fileURLWithPath: arguments[1]))
let people = (0..<max(1, min(200, total / 50))).map { "+1555010\(String(format: "%04d", $0))" }
let chats = try people.map { try f.chat($0) }
let words = "dinner parking shelf walnut bracket lake cabin grill firewood invite code saturday torque wrench meeting running late".split(separator: " ")
var random = SystemRandomNumberGenerator()
try f.db.execute("BEGIN")
for i in 0..<total {
    let c = i % 7 == 0 ? 0 : Int.random(in: 0..<chats.count, using: &random) // one very long chat
    let text = (0..<Int.random(in: 1...14, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " ")
    try f.message("M\(i)", in: chats[c], from: i % 2 == 0 ? people[c] : nil, text: i % 3 == 0 ? text : nil, body: i % 3 == 0 ? nil : text)
    if i % 100 == 0 { try f.attachment("A\(i)", on: "M\(i)", name: "IMG_\(i).HEIC", data: i % 1000 == 0 ? nil : Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* (i + 1)) })) }
}
try f.db.execute("COMMIT")
for i in 0..<20 { try f.call("C\(i)", people[i % people.count], type: [1, 8, 16][i % 3], seconds: Double(i % 4) * 90) }
print("\(total) messages in \(arguments[1])")
