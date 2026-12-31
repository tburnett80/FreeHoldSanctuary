# Architecture

Read when you need to know where code lives or how something flows.

The app has the same three layers as the FreeHold server: Managers call Engines and Accessors, Engines call Accessors, and Accessors only call something outside the app. Managers never call Managers, Engines never call Engines, and Accessors never call Accessors.

```
Screen (SwiftUI) -> Screen model -> Manager -> Engine
                                       \        /
                                        Accessor -> server, sign-in provider, Keychain, files
```

## Where code lives

| Folder | Holds | Runs on Linux |
|---|---|---|
| `SanctuaryCore/Sources/SanctuaryCore/` | Managers, Engines, Accessors and models | yes |
| `SanctuaryCore/Sources/SanctuaryScreenModels/` | what each screen shows and does, without SwiftUI | yes |
| `Sanctuary/Screens/` | SwiftUI views, with no logic of their own | no |
| `Sanctuary/Accessors/` | Accessors that need an iPhone framework: Keychain, sign-in sheet, photo picker, photo library, network | no |
| `Sanctuary/Setup/` | the configuration, and `AppSetup`, which builds everything from it | no |
| `Config/` | settings for debug builds | |

- Code goes in the package unless it needs an iPhone framework, so it can be tested without a Mac.
- Every Manager, Engine and Accessor has a protocol. Only `AppSetup` names the concrete types.
- `AppConfiguration` holds the choices, and `AppSetup` reads them once at startup. Nothing else checks for a debug build.
- Files in `Sanctuary/` belong to the app automatically. The Xcode project does not list them.

## Signing in

1. The user enters the server's address. HTTPS is assumed.
2. The server's `GET /api/v1/connection` returns the sign-in provider's address and the app's client ID.
3. The app reads the provider's endpoints and opens its sign-in page in the system's browser sheet.
4. The provider sends the user back to `freehold://signin` with a code, which the app redeems for tokens.
5. The account is saved in the Keychain. Access tokens are renewed when they are about to expire.

## Setup

A new sign-in is walked through Setup: connecting (step 1), encryption (step 2, which includes waiting for an admin's approval and adding a key on a second device) and choosing what to back up (step 3). That it is not finished is kept on the device (`SetupAccessor`), so closing the app returns to the step left. Signing in again as the same user after access ran out is not Setup. Signing in after signing out is, also to the same account, because signing out forgets the encryption choice and contact and calendar sync. Nothing is backed up in the background until it is finished.

## Encryption

Settled once per account, right after signing in, and nothing is sent before it is (`EncryptionManager`). Later starts open the app at once from what was settled, and ask the server meanwhile. Nothing is sent until it has answered, at each start and each return to the app (`EncryptionModel.confirm`). The server holds the public key only. A device that lacks the private key asks for it, and takes it only when it gives the server's public key. An account that has files and no key stays unencrypted until the user turns encryption on in Settings, and one this device encrypts is never sent to in the clear, whatever the server says.

`AgeFormat` writes and reads the `age` v1 format with X25519 keys, in pieces of 64 KB, on Apple's CryptoKit. `Vault` is what the Managers use:

- A file is encrypted into a temporary copy before it is sent. The random values are derived from the private key and the content, so the same content gives the same bytes: an upload can be continued, and is never stored twice.
- The server cannot match encrypted files with originals, so each carries a content tag, an HMAC of the original's checksum and size. Managers recognise content by `Vault.mark`.
- A download is checked against the server's checksum, decrypted, and checked against the tag.
- Thumbnails, contacts and events are encrypted too. So are a file's name, type, date, folder, and the checksum and size of the original: they go in a small encrypted details file (`FileDetails`) sent with it, and the app does the sorting, months and folders itself. The number of files, their approximate sizes and when they were sent stay readable.
- The server holds the public key, so it could encrypt something of its own. Thumbnails, contacts, events and deletes therefore carry a code made with a key from the private key, kept beside the content: a thumbnail's covers its file id and encrypted content, a record's its kind, id, edit time and encrypted content, a delete's its kind, id and time. An unsigned delete is ignored, and so is a version older than the one the device has.

### Turning it on later, and replacing the key

`KeyChangeManager` does both without a file passing through the device. To turn encryption on, it sends a content tag for each stored file and the server encrypts what it has. The server cannot make codes, so the app then puts them on the thumbnails and records the server made. It does that only for a conversion it asked for itself, once; asked at any other time, it signs nothing unless the user says they turned encryption on themselves. To replace the key, the app re-locks each item's file key to the new key (`RekeyEngine`), after checking it against the old one. What does not check out is left as it is and shown to the user, who alone can delete it. The old key is kept until the swap is done, and the swap can be cancelled until then.

The private key is in the Keychain, on this device only, and stays there after signing out. The public key each signed-in user last used is noted beside it, so that when a server has no key for that user's empty account, the app can offer it. It is used only when chosen. The user's backup of it is a text file `age` reads: `age --decrypt --identity key.txt`.

## Contacts and calendar

`SyncManager` handles one kind; there is one each for contacts and events, differing in their `RecordStoreAccessor` (Contacts, EventKit) and `RecordEngine`. A record is `ContactCard` or `EventEntry` as JSON, encrypted like files when the account is.

- Turning on looks first: identical records are linked, near matches are merged only if the user says so, and the rest are copied both ways.
- A state file links server records with local ones and remembers each local record's hash, which is how a change here is seen. iOS does not say when a contact changed, so a change counts as made when it is sent.
- Changed on both sides: the last to sync wins, and the version it replaced goes to Recently deleted. Changed on one side and deleted on the other: it is kept.
- Sync needs full access, and many deletes at once are held until the user agrees, so lost access or an emptied store does not delete everything.
- The position is kept with the ID of the server's list. When the server answers `list_reset`, because it lost its data or was restored from a backup, or when links are kept without an ID, the whole list is read and each pair is checked: what the server lacks, or has an older version of, is sent again under the same ID. Nothing on the device is removed or put back to an older version. A record deleted on the device after the backup was made comes back.
- A record without content, or with content that does not pass its check, never changes or removes anything on the device. When the server says it has lost the content of one that is not deleted, the device sends its own copy again. An erased delete has no content and is still carried out.
- It runs when the app comes to the front. Signing out forgets the state.

The server gives a SHA-256 of each unencrypted record's content. A record that does not match it arrived damaged: it is counted as failed, not saved, and asked for again at the next sync. An encrypted record's code already covers its content. Every record written is sent with the SHA-256 of its bytes, encrypted or not; when the server answers that they arrived damaged, they are sent again, up to three times.

## The calendar

A record holds what iOS lets an app read of an event, including its calendar, alarms, place and the single dates of a repeating event that were moved or cancelled. iOS does not say which dates were cancelled, so `RepeatDates` works out what the rule gives and compares. An event with invited people is restored with their names in its notes and invites nobody, and is never changed or removed on the phone it is on. iOS gives apps no travel time or attachments of an event.

## While the app is not in front

Files are sent through a background URL session (`BackgroundUploads`), so what is being sent goes on after the app is left or closed, and iOS wakes the app when it is done. The app also asks to be woken now and then (`BGAppRefreshTask` and `BGProcessingTask`), and then backs up what is new with the same run the screen shows. iOS picks the times, and may wake an app it sees little of only rarely, or not after the user swipes it away. "Wi-Fi only" is set on each request, so a send waits for Wi-Fi. Exporting, encrypting and listing only happen while the app is awake.

## Uploading a file

"+" in the My files tab uploads one photo or video from Photos, or any file from Files. The user is asked for its name and folder (see Folders).

1. The item's originals are exported from Photos, or the picked file is copied, to a temporary folder.
2. The copy's size and SHA-256 are computed while reading it in pieces.
3. The file is sent with its checksum and an ID chosen by the app.
4. The server's record is compared with the checksum. Only then is the copy removed.

After an error the copy and its ID are kept, so trying again never stores a file twice. Closing the app drops the copy.

## Automatic backup

1. The server's whole list is read, and each original's checksum is compared with it.
2. An original not on the server is copied out of the photo library, sent with the date it was taken, and the copy removed. The photo and video of a Live Photo share a group ID.
3. Checksums are kept on the device, so each original is read once. Whether it is backed up is always decided by the server's list, so reinstalling never stores anything twice.

It runs while the app is open, and when iOS wakes the app (see above).

The Backup tab shows the count and the last complete run, and lists the items by Failed, Waiting, Uploading and Backed up. It has no switches; they are in Settings.

## Edited photos and videos

An edited item is sent as its original and, marked as the edit of it (`FreeHold-Edit-Of`), the finished edited version Photos made. A Live Photo has both for the photo and for the video. The server keeps one edit per original: a newer one moves the one before to Recently deleted. The original is never replaced. An edit is not sent when its original is not on the server.

On restore both go in as one item, with a note of who edited it, so "Revert" in Photos gives the original back. Photos' own record of the separate adjustments is not kept, so they cannot be changed one by one on a restored item. When an edit is undone on the device, the next backup moves the server's edit to Recently deleted and sends the original's picture again. It does so only when the device holds the item, Photos says it has no adjustments, and the edit is one this device recorded for that item, so a photo that is missing, not allowed or edited on another device is left alone. An edit this installation did not record, such as one sent before a reinstall, stays.

## Retrying

A temporary problem (no connection, a transfer damaged on the way, a photo that could not be had, or the server answering 408, 429 or 5xx) is tried again after 2, 8 and 30 seconds. A server still unreachable is said so, without an alert, and tried again every minute while the app is open. A run that stopped waiting for Wi-Fi or for the server starts again when `NetworkAccessor` reports a usable connection. Small requests give up after 15 seconds. Anything else is not. A file is sent again with the same ID, and continues where it stopped (see below).

A problem with one item is shown on that item and the run goes on; three server errors in a row, or a problem that affects everything, stop it. A file the server refused as too large is remembered and not sent again until "Retry failed".

## Continuing an upload

The ID of each backup upload is kept on the device, by the file's checksum, so closing the app does not lose it. Before a try with an ID used before, the app asks the server how much it has (`HEAD /api/v1/files/{id}/upload`) and sends only the rest, from a temporary copy made in pieces. The checksum is always that of the whole file. If there is no room for the copy, or the server cannot continue uploads (0.2.0 and earlier), the whole file is sent.

## Restoring

The My files tab shows one folder at a time (see Folders). A selection, a folder with what is below it, or everything not on the device can be restored. Files that are not photos or videos are never added to Photos; "Save or share a copy" gets them. Each file is downloaded and compared with its checksum, and the item is added to Photos with its original date. Items still on the device are passed over.

"On the device" is judged by the checksums a backup has kept. An original not read yet is not recognised, so restoring it makes a second copy; the app warns before restoring everything when that can happen.

## Removing from the device

Only when the user asks, for a selection:

1. Every original of a matching photo is read again, and the server's list is fetched. A photo is kept if any original is not listed or is in Recently deleted, if it has a RAW file or is a burst, or an edit with no finished version, or if it cannot be read.
2. The app says what will happen, including that iCloud Photos removes it everywhere.
3. After the user agrees, the server's list and the photo's date of change are checked once more.
4. iOS asks for its own confirmation, and keeps what it removes in Recently Deleted for a while.

Albums and favourites are not backed up.

## Pictures in the My files tab

The phone makes a small picture of each item it holds, keeps it, and gives it to the server after the file itself (`ThumbnailEngine`, 256 KB at most). The phone shows an edited item as edited, so such a picture is never kept or sent as the original's: it belongs to the edit. A backup also sends the ones the server is missing. A failure never counts against the backup, and the next run tries again.

A PDF uploaded with "+" gets the picture of its first page (`DocumentPictureAccessor`): JPEG at quality 0.7 on white, turned as the page says, short side 320 px, long side 1280 px at most. The web app draws by the same rules, and the Library shows either. A PDF that cannot be drawn keeps its icon.

For an item that is not on the device, such as after a reinstall, the Library loads the server's picture and keeps it. "Wi-Fi only" holds for these too, so on mobile data such items show their name. Servers before 0.2.3 keep no pictures.

## The list of files on the device

The app keeps the server's list of files and asks only for what changed (`GET /api/v1/files/changes`, `LibraryEngine`). Each file on the server has a change number; the app sends the number it is up to and gets what was added, changed, deleted or erased since. The Library, backup, restore, "+" and "Remove from iPhone" all work from this list. A server without it has to be updated first.

The first time, the whole list is read, 500 files at a time, and the Library fills as they arrive. An interrupted read carries on where it was written last. Changes are written every ten pages, months first and the index last, so reading the same change twice does no harm. The list is read again from the start when the server answers `list_reset` (its database was rebuilt), when the count of files it holds differs from the server's, or when it cannot be read. A backup woken by iOS waits until the first read has finished with the app in front.

It is kept in `LibraryStoreAccessor` as an index (counts and folders for each month), the folders the server keeps, and two files for each month: a full one for the Library, and a short one without names and keys for comparing with the device. Encrypted details are read once, as they arrive. Each file is encrypted (ChaCha20-Poly1305) with a key of its own in the Keychain, is left out of iCloud and computer backups, and is removed on signing out.

Opening the Library reads the index, and the months with something directly in the folder shown; the top of a library of only backed-up photos reads none. They are let go on leaving the folder. "Not on phone" is one list for the whole library, and reads the months that have something missing. Until the server has answered, the list shows its date and nothing that changes or fetches a file is offered.

## Thumbnails kept on the device

They are kept in a folder for each month. Past 10,000 pictures or 500 MB, whole months are removed, the one shown longest ago first, until half of that is left (`ThumbnailCapEngine`). The months on the screen stay. A month that is too large by itself keeps its most recently shown pictures once it has left the screen. A removed picture comes from the device or the server again when it is next shown, under "Wi-Fi only" as before.

## Folders

"+" starts in the folder that is open, or else at the root, which is written `/` (`FreeHold-Folder`, and `folder` in encrypted details), and the user can pick or type another. A typed folder is made by uploading into it. The server decides which names it accepts. Content the server already has is not sent and not moved, and the app says where it is. Automatic backup never names a folder, so its files go by month.

A file's name can be changed before it is sent. When the folder has that name, whatever its case, the app asks: replace, which moves every file of the old item to Recently deleted after the new one is stored, or keep both, numbered like `report (1).pdf`.

The folders offered include the empty ones made in the web app (`GET /api/v1/folders`). On an encrypted account their names are encrypted, and a key replacement moves them to the new key with everything else.

The Library browses folders as the web app does: tiles for the folders directly in the one shown, with the same drawing, and below them only the files directly in it. Named folders come first, then years and months newest first, then `Undated`; the folder of a month is named after the month. The folders come from the path each listed file has, plus those the server keeps (`GET /api/v1/files/folders`, or `GET /api/v1/folders` when encrypted), which are saved on the device so that empty ones show offline. The root, "My files", shows Contacts, Calendar and Library, then the user's own folders and any file left loose at the top. This is only how things are shown: nothing on the server moves. The Library holds what photo backup makes, the folders of the years and `Undated`. Contacts and Calendar are searchable, read-only lists of what the server holds, a name and a summary line each (`SyncManager.entries`), whether or not sync is on.

Folders and files are changed as in the web app (`FolderManager`). "+" makes a new folder, and touch and hold on a tile renames, moves or deletes it. Renaming or moving a folder changes its files one at a time (`PUT /api/v1/files/{id}/details`), so the app has to stay open, and what has gone over stays there if it stops. An encrypted account encrypts each file's details anew. Deleting a folder moves its files to Recently deleted, item by item, so that automatic backup does not send them again. A folder that is emptied by moving or deleting its files stays (`PUT /api/v1/folders/{id}`), except those of the years and months. Files can be renamed, moved, shared and deleted, one or several. Where a name is taken, the app asks: "Keep both" numbers the moved one, "Replace" moves the other to Recently deleted once the moved one is in place.

Tapping an item downloads and checks it, then offers it to the share sheet, where an app on the phone can open it; the app has no viewer of its own. "Select" turns tapping into selecting.

## Deleting from the server

Touching and holding an item in the My files tab moves it to Recently deleted, after asking. The server keeps it there until it is recovered, deleted for good from that screen, or erased by the server after its retention time. Until then it counts towards the user's limit. A Live Photo's two files are changed one after the other; if that stops half way, doing it again finishes it.

A copy on the device stays. A backup sends nothing that is in Recently deleted, also after a reinstall, and nothing this installation deleted, even once erased. A reinstall forgets the latter.

## Downloading a file

Touching and holding an item in the My files tab offers "Save or share a copy", which leaves Photos alone.

The file goes to a temporary folder and its size and SHA-256 are compared with the server's list. A file that is not identical is removed and never shown.

## Settings

Every backup switch is in Settings: photos, videos, "Wi-Fi only", contacts and calendar. Setup's last step shows the same ones.

"Wi-Fi only" covers every transfer of a photo or video (`NetworkRuleEngine`): requests are refused mobile data and hotspots, also on 5G that iOS does not count as expensive, nothing is tried with no connection, "+" waits for Wi-Fi, and restoring or saving a copy says why it cannot. Signing in, listing and deleting work on any connection.

From Photos, "+" sends only originals (automatic backup adds the edited versions), with their names and dates, as automatic backup does. The picker is used for the item's ID alone, because the copy it gives can be re-saved. When the app may not see the item, the user is asked to add it to the allowed photos, and nothing is uploaded without that.

The server matches files by upload id only, so before "+" sends one the app looks for the same content in the library and in Recently deleted. "+" and automatic backup also share upload ids by checksum.

The Settings tab shows the server and who is signed in (the name in the provider's ID token, for showing only), whether the backup is encrypted, the key to back up, signs out, shows how much is used and how long deleted items are kept, and holds the backup switches.

## Not settled yet

- Uploading a whole library while the app is not open. Only what is already being sent goes on, and iOS picks when the app is woken.
- How the phone reacts when the server refuses a large file before all of it was sent.
