import ArchiveTestSupport
import Foundation

/// Made-up chats that show everything the viewer can draw.
func makeDemo(at folder: URL, withLongChat: Bool) throws {
    let f = try Fixture(at: folder)
    let maya = "+12165550142", sam = "+12165550111", priya = "priya@example.com", dad = "+12165550177"
    try f.db.execute("BEGIN")

    if withLongChat {
        let long = try f.chat("+12165550199", name: "Fifty Thousand")
        for i in 0..<50_000 {
            try f.message("L\(i)", in: long, from: i % 3 == 0 ? nil : "+12165550199", text: "Message \(i). " + String(repeating: "More words to wrap. ", count: i % 7))
        }
    }

    let dentist = try f.chat("55544", service: "SMS")
    try f.message("D1", in: dentist, from: "55544", text: "Reminder: appointment Jan 6 at 8:15 AM. Reply C to confirm.")
    try f.message("D2", in: dentist, text: "C")

    let father = try f.chat(dad)
    try f.message("F1", in: father, from: dad, text: "Call me when you get a minute")
    try f.message("F2", in: father, text: "Leaving now, 20 minutes")

    let lake = try f.chat("chat100", people: [sam, priya, dad], name: "Lake weekend", group: true)
    try f.message("G1", in: lake, from: sam, text: "Cabin is booked for the 16th")
    try f.message("G2", in: lake, from: priya, body: "I can bring the grill")
    try f.message("G3", in: lake, from: sam, reactTo: "p:0/G2", reactType: 2001)
    try f.message("G4", in: lake, reactTo: "p:0/G2", reactType: 2006, emoji: "🔥")
    try f.message("G5", in: lake, text: "I have firewood covered")

    let m = try f.chat(maya)
    try f.message("M1", in: m, from: maya, text: "Did the shelf brackets hold?")
    try f.message("M2", in: m, body: "\u{FFFC}")
    try f.attachment("P1", on: "M2", name: "Shelf.bmp", mime: "image/bmp", data: picture(width: 640, height: 430))
    try f.message("M3", in: m, body: "Solid. Walnut came out darker than I expected")
    try f.message("M4", in: m, from: maya, body: "That looks great! Send me the cut list?")
    try f.message("M5", in: m, reactTo: "p:0/M4", reactType: 2000)
    try f.message("M6", in: m, text: "\u{FFFC}")
    try f.attachment("P2", on: "M6", name: "Cut list v3.txt", mime: "text/plain", data: Data("Shelf 1200 x 250\nBracket 2 off\n".utf8))
    try f.message("M7", in: m, from: maya, text: "\u{FFFC}")
    try f.attachment("P3", on: "M7", name: "IMG_4471.MOV", mime: "video/quicktime", data: nil)
    try f.message("M8", in: m, from: maya, text: "Moving the dinner to 7")
    try f.edit("M8", to: "Moving the dinner to 7:30, same place")
    try f.message("M9", in: m, text: "Works for me", replyTo: "M8")
    try f.message("M10", in: m, from: maya, text: "Parking code is on the invite")
    try f.moveToRecentlyDeleted("M10")
    try f.message("M11", in: m, from: maya, text: "gone")
    try f.unsend("M11")
    try f.message("M12", in: m, from: maya, text: "https://example.com/shelves")
    try f.attachment("P4", on: "M12", name: "6F1D.pluginPayloadAttachment", mime: "", data: Data(count: 900))

    try f.message("M13", in: m, from: maya, text: "\u{FFFC}")
    try f.attachment("P5", on: "M13", name: "Audio Message.wav", mime: "audio/wav", data: tone(seconds: 4))

    // The same person by email: a merge suggestion, once contacts.json is read.
    let mail = try f.chat("maya@example.com")
    try f.message("E1", in: mail, from: "maya@example.com", text: "New phone, texting from my laptop")
    try f.message("E2", in: mail, text: "Got it")

    let codes = try f.chat("+18335550160", service: "SMS")
    try f.message("U1", in: codes, from: "+18335550160", text: "Your package arrives today between 2 and 4 PM")
    let wrong = try f.chat("+14405550123")
    try f.message("U2", in: wrong, from: "+14405550123", text: "Hey is this still Jordan's number?")
    let toll = try f.chat("+639175550188")
    try f.message("S1", in: toll, from: "+639175550188", text: "FINAL NOTICE: unpaid toll. Pay now to avoid fees")
    try f.set("is_filtered", .int(2), onChat: toll)
    let win = try f.chat("prizes@mail.example")
    try f.message("S2", in: win, from: "prizes@mail.example", text: "You have been selected! Claim your gift card")
    try f.set("is_blackholed", .int(1), onChat: win)
    let login = try f.chat("72955", service: "SMS")
    try f.message("V1", in: login, from: "72955", text: "Your Example Bank verification code is 482913")
    try f.message("V2", in: login, from: "72955", text: "G-204817 is your sign-in code. Do not share it")
    let wireless = try f.chat("+12165550190", service: "SMS")
    try f.message("W1", in: wireless, from: "+12165550190", text: "Your Example Wireless bill of $84.20 is ready")
    try f.db.execute("COMMIT")

    try f.call("C1", dad, type: 1, seconds: 0)
    try f.call("C2", dad, type: 1, seconds: 372, outgoing: true)
    try f.call("C3", maya, type: 8, seconds: 1440)
    try f.call("C4", priya, type: 16, seconds: 0, outgoing: true)
    try f.call("C5", "+13125550100", type: 1, seconds: 0)
    try f.set("ZNAME", .text("Spam Risk"), onCall: "C5")
    try f.call("C6", "+12145550171", type: 1, seconds: 4)
    try f.set("ZJUNKCONFIDENCE", .int(2), onCall: "C6")
    try f.call("C7", "+12165550133", type: 1, seconds: 0)
    try f.call("C8", "", type: 1, seconds: 0)
    for (id, place) in [("C1", "Cleveland, OH"), ("C2", "Cleveland, OH"), ("C5", "Chicago, IL"), ("C6", "Dallas, TX"), ("C7", "Cleveland, OH")] {
        try f.set("ZLOCATION", .text(place), onCall: id)
        try f.set("ZISO_COUNTRY_CODE", .text("us"), onCall: id)
        try f.set("ZREAD", .int(1), onCall: id)
    }
    try f.call("C9", "+18005550122", type: 1, seconds: 95)
    try JSONEncoder().encode([maya: "Maya Torres", "maya@example.com": "Maya Torres", dad: "Dad", sam: "Sam Reyes", priya: "Priya Shah", "+12165550190": "Example Wireless Inc."])
        .write(to: folder.appendingPathComponent("contacts.json"))
    print("Demo chats in \(folder.path)")
}

/// A soft beep, as a WAV file.
private func tone(seconds: Int) -> Data {
    let rate = 8000, count = rate * seconds
    var d = Data()
    func put(_ v: Int, _ bytes: Int) { for i in 0..<bytes { d.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
    d += Data("RIFF".utf8); put(36 + count * 2, 4); d += Data("WAVEfmt ".utf8)
    put(16, 4); put(1, 2); put(1, 2); put(rate, 4); put(rate * 2, 4); put(2, 2); put(16, 2)
    d += Data("data".utf8); put(count * 2, 4)
    for i in 0..<count { put(Int(1500 * sin(Double(i) * 2 * .pi * 440 / Double(rate))), 2) }
    return d
}

/// An uncompressed BMP, so no image library is needed.
private func picture(width: Int, height: Int) -> Data {
    let row = (width * 3 + 3) / 4 * 4, size = row * height
    var d = Data("BM".utf8)
    func put(_ v: Int, _ bytes: Int) { for i in 0..<bytes { d.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
    put(54 + size, 4); put(0, 4); put(54, 4); put(40, 4); put(width, 4); put(height, 4); put(1, 2); put(24, 2)
    put(0, 4); put(size, 4); put(2835, 4); put(2835, 4); put(0, 4); put(0, 4)
    for y in 0..<height { // bottom row first
        var line = [UInt8](repeating: 0, count: row)
        for x in 0..<width {
            let shelf = (190..<215).contains(y) && (90..<550).contains(x), book = (215..<330).contains(y) && (140..<290).contains(x)
            let c: (UInt8, UInt8, UInt8) = shelf ? (44, 79, 122) : book ? (UInt8(x % 100 + 60), 70, 164 - UInt8(x % 60)) : y < 90 ? (138, 160, 179) : (224, 220, 213)
            (line[x * 3], line[x * 3 + 1], line[x * 3 + 2]) = c
        }
        d.append(contentsOf: line)
    }
    return d
}
