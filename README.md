# Message Archiver

<img src="docs/images/icon.png" width="96" align="right" alt="Message Archiver icon">

Message Archiver keeps a **permanent, encrypted copy of your Mac's Messages history**, so a chat you delete in Messages is still there when you need it. It reads iMessage, SMS and RCS chats, their photos and files, and your call log. Everything stays on your Mac.

**[Download the latest version](https://github.com/AxialForge/message-archiver/releases/latest/download/MessageArchiver.dmg)** · [Website](https://axialforge.github.io/message-archiver/) · [Guide](docs/Guide.md) · [Privacy](docs/Privacy.md) · [Releases](https://github.com/AxialForge/message-archiver/releases)

![Conversations](docs/images/conversations.jpg)

> **This is a beta.** It has been used on one person's real history so far. Keep a backup, and read [Before you delete anything](docs/Guide.md#before-you-delete-anything) before you rely on it.

## What it does
- **Archives by itself** from the menu bar: every 15 minutes, after sleep and at login. Later checks only add. Nothing in the archive is removed by one.
- **Keeps what Messages drops:** deleted messages, unsent messages it saw in time, and earlier versions of edited ones.
- **Shows it like a chat:** replies, reactions, photos, voice messages and calls in one timeline. Search everything by word, person, date or type.
- **Tells you when a chat is safe to delete** from Messages: archived, files saved, and in a verified backup.
- **Sorts senders** into Personal, Work, Services, Security and your own categories, and separates spam texts and calls.
- **Merges** chats that belong to one person, and separates them again.
- **Exports** one chat, or everything, as a web page, PDF or JSON.
- **Backs up**, encrypted, to a drive, a network share or iCloud Drive, and restores with only your recovery key.
- **Locks** behind Touch ID or your Mac password, while checks keep running.

## What it cannot do
- Save something you deleted before the first check, or while this Mac was off.
- Fetch files that exist only in iCloud. It lists them, and tries again on every check.
- Put messages back into Messages.
- Archive call audio. It only keeps who, when and how long.

## Requirements
- macOS 14.4 or later, on Apple silicon or Intel. So far it has been used on macOS 27 with Apple silicon.
- **Full Disk Access.** macOS protects the Messages database, and this is the only way to read it.
- Messages in iCloud turned on, if you want the history from your iPhone.

## Install
1. [Download MessageArchiver.dmg](https://github.com/AxialForge/message-archiver/releases/latest/download/MessageArchiver.dmg), open it, and drag **Message Archiver** to **Applications**.
2. Open it from Applications and follow the setup. The [guide](docs/Guide.md) explains each step.
3. **Save the recovery key somewhere other than this Mac.** Nobody can recover it for you.

The app is signed with a Developer ID and checked by Apple's notary service, so it opens normally. That is a check for malware, not an App Store review.

## Why isn't it on the Mac App Store?
App Store apps must run in Apple's sandbox, which keeps them away from the Messages database. Reading that database is the whole point of this app, so it is released here instead, free, with its source code public.

## Privacy
No account, no analytics and no ads. The app makes no network connections of its own, unless you turn on the daily look for new versions. The archive is encrypted on disk. [What it reads and stores](docs/Privacy.md).

## Build it yourself
```bash
swift test          # made-up data only, never your own messages
./build-app.sh      # makes build/Message Archiver.app
```
Needs Xcode 16 or later. [How it works inside](docs/Architecture.md).

To look around with made-up chats instead of your own:
```bash
swift run make-fixture /tmp/demo demo-short
"build/Message Archiver.app/Contents/MacOS/MessageArchiver" --home /tmp/demo --archive /tmp/demo-archive --key-file /tmp/demo.key
```

## License
[MIT](LICENSE) © 2026 AxialForge. Includes [SQLCipher](Sources/CSQLCipher/LICENSE.md) and uses Apple's [Swift Crypto](https://github.com/apple/swift-crypto).

Message Archiver is not made by, or connected to, Apple. Messages, iMessage, FaceTime, iCloud and Touch ID are trademarks of Apple Inc.
