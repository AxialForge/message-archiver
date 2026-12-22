# Changelog

## 0.10.3, beta
Fixes for backups and restores.

- A restore stops if the backup drive disappears halfway. Before, it finished as if all was well, with the remaining media files missing
- A damaged file in the archive no longer replaces the good copy in a backup
- A damaged newest restore point no longer looks like a wrong recovery key, so older restore points can be used
- A folder left behind by an interrupted restore no longer blocks the next one

## 0.10.2, beta
- Fix: in rare cases the app could not open the archive at startup ("SQLite error 1"). No data was affected

## 0.10.1, beta
- Build details that the app does not need are no longer in the download. Nothing else changed

## 0.10.0, beta
- A shield on each chat shows if it is safe to delete from Messages, and what is missing if not
- Calls appear between the messages of a chat, and voice messages play in place
- Search by person, date and type, and a gallery of all media
- Export everything at once, with the call log as a table
- An optional daily look for new versions, off by default
- When people without a name are exported together, each keeps one number everywhere

## 0.9.0, beta
First public release.

- Archives iMessage, SMS and RCS chats, media and the call log, encrypted, from the menu bar
- Search, media, edit history, and deleted messages kept
- Categories and spam separation for texts and calls
- Call list with columns you can choose, including every field macOS stores
- Merge suggestions, with undo
- Export to web page, PDF or JSON
- Encrypted backups to a drive, network share or iCloud Drive, and restore with the recovery key
- Touch ID lock
