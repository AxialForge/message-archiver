# Guide

![Home](images/home.jpg)

*The pictures show made-up people and messages.*

## Setting up
1. **Turn on Messages in iCloud**, on your iPhone (Settings > your name > iCloud > Messages) and on this Mac (Messages > Settings > iMessage). Without it, the Mac only has the messages it received itself. The first sync can take hours.
2. **Allow Full Disk Access.** Click **Open System Settings** on the setup screen and turn on Message Archiver. If it is not in the list, click **+** and pick it from Applications. Then reopen the app.
3. **Choose a folder** on this Mac or an attached drive. Network and cloud folders are for backups only: a live database can break there.
4. **Save the recovery key** in a password manager or on paper. It is the only way to open your archive or a backup if this Mac or its Keychain is lost. The app can show it again under Settings > Security, as long as this Mac works.

On your iPhone, set Settings > Apps > Messages > Audio Messages > Expire to **Never**. Otherwise voice messages can disappear two minutes after you play them, before a check sees them.

## Before you delete anything
Open the chat in Message Archiver and click the **shield** in the toolbar. It turns green only when all of this is true:

1. **Messages archived:** a check in the last day finished well, and nothing in the chat is newer than it.
2. **Files saved:** no photo, video or file is missing. Files that are "not on this Mac" exist only in iCloud. Open the chat in Messages and scroll through it to download them, then click **Check Now**.
3. **In a verified backup:** a backup on another disk was made after the last change to the chat, and you clicked **Verify** in the last 30 days.

Also look at the chat yourself. The shield can only judge what has reached this Mac. If Messages is still syncing, it cannot know what is missing.

Deleting a chat in Messages deletes it on your iPhone and other devices too. It cannot be put back into Messages.

## Checks
The app checks every 15 minutes, after sleep and at login. You can change this in Settings, or pause it from the menu bar. Closing the window does not stop it. **Quit** does.

- Files over 50 MB wait until the Mac is on power, unless you change that.
- If no check has run for 3 days, you get a reminder.
- A message deleted on another device while this Mac was off may never be seen. Home shows such gaps.

## Categories and spam
Contacts and people you have replied to go to **Personal**. Companies, short codes and toll-free numbers go to **Services**, and login codes to **Security**. Everything the app is unsure about is under **Uncategorized**. Right-click a chat or call to move it. Your choice wins, and covers both texts and calls from that sender.

**Spam** starts with what Messages, your iPhone or your carrier flagged. Contacts and people you have written to or called are never put there by the app.

## Finding things
Type in the search field to search every chat. The **filter** button next to it narrows the search to photos, videos, voice messages, files or links, to one sender, or to certain days. It also works without any words. **Media** in the sidebar shows the photos and files of all chats together, without spam.

## Getting everything out
**File > Export Everything** writes each chat into its own folder, with the call log as a table. You do not need this app to read it. It is not encrypted.

## New versions
The app does not look for new versions unless you turn that on in Settings. Then it asks GitHub once a day and tells you on Home. It never downloads or installs anything by itself.

## Backups
Add a drive, network share or iCloud Drive under **Backup**. Backups run by themselves when the Mac is on power and the place can be reached.

- Everything in a backup is encrypted. Your recovery key opens it.
- It keeps 7 daily, 4 weekly and 12 monthly restore points.
- **Verify** reads the whole backup to prove it can be restored. Do this once for each new place, and now and then after that.
- A backup on the same disk as the archive does not help if that disk fails.

## Restoring, or moving to a new Mac
Click **Restore…** under Backup, or **Restore from a backup instead…** on the setup screen of a new Mac. Pick the backup, a restore point and a folder. On a new Mac, type the recovery key. The app restores into a new folder and never changes an existing archive.

Only one Mac should write to an archive.

## If something goes wrong
| What you see | What to do |
| --- | --- |
| "Cannot read … Turn on Full Disk Access" | Turn it on in System Settings > Privacy & Security, then reopen the app. If it is already on, turn it off and on again. |
| "a layout this version does not know" | A macOS update changed the Messages database. Your archive was not touched. Look for a new version, or [report it](https://github.com/AxialForge/message-archiver/issues). |
| "This archive's key was not found" | Enter your recovery key. |
| Numbers instead of names | Allow Contacts in System Settings > Privacy & Security. |
| Some files are "not on this Mac" | Open those chats in Messages so the files download, then check again. |

**When you report a problem, never attach your archive, a recovery key, or screenshots of real chats.**

## Removing the app
Turn off **Start at login** in Settings, quit from the menu bar, and move the app to the Trash. Your archive folder and backups stay until you delete them. The key is in Keychain Access, as "Message Archiver key". **Without that key or your recovery key, nothing can open the archive again.**
