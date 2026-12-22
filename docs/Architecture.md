# How it works

```
Messages chat.db ----\
Attachments folder ---> Importer --> Archive (archive.db + media/) --> app
Call history --------/                    |
                                          +--> BackupRunner --> drive, share, iCloud Drive
```

| Part | What it is |
| --- | --- |
| `Sources/ArchiveCore` | The engine: import, encryption, queries, export, backup, restore |
| `Sources/MessageArchiverApp` | The SwiftUI app |
| `Sources/message-archiver` | A command line tool over the engine |
| `Sources/make-fixture` | Makes a made-up Messages database of any size |
| `Sources/CSQLCipher` | SQLCipher, as one C file |

## Promises, each with a test
1. **A crash loses nothing.** Messages land in one transaction. A media file is on disk before its row is written.
2. **Nothing is duplicated.** Messages are keyed by GUID, media by SHA-256.
3. **Nothing archived is deleted.** Database triggers refuse it.
4. **Edits keep the old text**, and an unsent message keeps its text.
5. **Merging can be undone.** A merge moves addresses, not messages.
6. **An unknown database layout stops the check** before the archive is touched.
7. **Every original field is kept** in `raw`, so a parsing mistake can be repaired later.
8. **A restore point counts only when it is complete.** Its description is written last.

## Apple's formats are undocumented
These rest on observation and can change with any macOS update: `attributedBody`, `chat_recoverable_message_join`, reaction types, `ZCALLTYPE`, and the spam markers (`is_filtered`, `is_blackholed`, `is_spam`, `ZJUNKCONFIDENCE`). Fixes are welcome, with a made-up test for each.

## Rules for contributors
- **Never commit a real `chat.db`, archive, key or screenshot of real chats.** Use `make-fixture`.
- Never edit a released schema step in `Archive.swift`. Add a new one and raise `schemaVersion`.
- Never import Apple's `SQLite3` next to `CSQLCipher`. The names collide.
- Do not copy code from projects whose license does not fit MIT.
- For sheets and popovers that show loaded text, use `item:`. With `isPresented:` they can show an old, empty value.

## Testing the app without your own messages
`--home <folder>` reads a made-up home folder, `--archive` and `--key-file` keep the archive and its key apart from yours, and `--background` starts without a window. `--fake-unlock` skips Touch ID, but only together with `--key-file`: whoever has that file can open the archive anyway.

## Releasing
`./release.sh` builds for Apple silicon and Intel, signs, has Apple notarize the disk image, and writes checksums. It publishes nothing.
