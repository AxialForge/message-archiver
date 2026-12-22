# Privacy

Message Archiver has no account, no analytics and no ads. The authors never see your data.

**Network:** the app makes no connections of its own, with one exception that is off until you turn it on. **Look for new versions** asks GitHub once a day for the latest version number. GitHub sees your internet address and that the request comes from this app, as with any website. Nothing about you, your Mac or your archive is sent.

## What it reads
| What | Why |
| --- | --- |
| The Messages database and attachments in `~/Library/Messages` | To archive them. Opened read-only. |
| The call log in `~/Library/Application Support/CallHistoryDB` | To archive who called, when and for how long. Opened read-only. |
| Contacts, if you allow it | To show names instead of numbers, and to suggest merges. Names are not copied into the archive. They are in an export if you make one. |

**Full Disk Access** lets an app read far more than this. macOS has no smaller permission that covers Messages. The source code is public so anyone can check what is read.

## What it stores
- **The archive**, in the folder you choose. The database is encrypted with SQLCipher (AES-256), each photo and file with AES-256-GCM.
- **The key**, in your login Keychain. The recovery key is the same key in readable form.
- **Settings**, such as the schedule and backup locations, in the app's preferences. They hold no messages or contacts.
- **Backups**, where you put them. Encrypted with the same key. File names, sizes, dates, and the number of messages and calls can be seen without it.

## What is not encrypted
- **Exports.** Anyone who can open the folder can read them.
- **Voice messages** play from memory and are not written to disk.
- **Files you open** from a chat are decrypted to a private temporary folder. It is emptied when the app locks, when you close the window and when you quit.
- **Messages itself.** The app does not change how Apple stores your messages. Turn on FileVault to protect them.

## What the lock does
Touch ID or your Mac password guards the window, and locking clears what was loaded. Checks go on while it is locked. It does not protect against software that runs as you with full access to this Mac.

## iCloud Drive
If you add iCloud Drive as a backup place, the app writes encrypted files into it, and macOS uploads them to Apple. Apple cannot read them without your key.

## Other people
Your archive holds messages that others wrote to you. Think of them before you share an export, and follow the law where you live.
