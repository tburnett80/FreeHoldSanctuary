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

## Backing up a file

"+" in the Library tab backs up one picked photo or video. It goes under the month it was taken, or "No date" when that is not known, unless a folder is chosen (see Folders).

1. The item's originals are exported from Photos to a temporary folder.
2. The copy's size and SHA-256 are computed while reading it in pieces.
3. The file is sent with its checksum and an ID chosen by the app.
4. The server's record is compared with the checksum. Only then is the copy removed.

After an error the copy and its ID are kept, so trying again never stores a file twice. Closing the app drops the copy.

## Automatic backup

1. The server's whole list is read, and each original's checksum is compared with it.
2. An original not on the server is copied out of the photo library, sent with the date it was taken, and the copy removed. The photo and video of a Live Photo share a group ID.
3. Checksums are kept on the device, so each original is read once. Whether it is backed up is always decided by the server's list, so reinstalling never stores anything twice.

It runs only while the app is open. Edited versions are not backed up yet.

The Backup tab shows the count and the last complete run, and lists the items by Failed, Waiting, Uploading and Backed up.

## Retrying

A temporary problem (no connection, a transfer damaged on the way, a photo that could not be had, or the server answering 408, 429 or 5xx) is tried again after 2, 8 and 30 seconds. Anything else is not. A file is sent again with the same ID, and continues where it stopped (see below).

A problem with one item is shown on that item and the run goes on; three server errors in a row, or a problem that affects everything, stop it. A file the server refused as too large is remembered and not sent again until "Retry failed".

## Continuing an upload

The ID of each backup upload is kept on the device, by the file's checksum, so closing the app does not lose it. Before a try with an ID used before, the app asks the server how much it has (`HEAD /api/v1/files/{id}/upload`) and sends only the rest, from a temporary copy made in pieces. The checksum is always that of the whole file. If there is no room for the copy, or the server cannot continue uploads (0.2.0 and earlier), the whole file is sent.

## Restoring

The Library tab is a grid by month. A selection, a month or everything not on the device can be restored. Each file is downloaded and compared with its checksum, and the item is added to Photos with its original date. Items still on the device are passed over.

"On the device" is judged by the checksums a backup has kept. An original not read yet is not recognised, so restoring it makes a second copy; the app warns before restoring everything when that can happen.

## Removing from the device

Only when the user asks, for a selection:

1. Every original of a matching photo is read again, and the server's list is fetched. A photo is kept if any original is not listed or is in Recently deleted, if it has an edit, a RAW file or is a burst, or if it cannot be read.
2. The app says what will happen, including that iCloud Photos removes it everywhere.
3. After the user agrees, the server's list and the photo's date of change are checked once more.
4. iOS asks for its own confirmation, and keeps what it removes in Recently Deleted for a while.

Albums and favourites are not backed up.

## Pictures in the Library tab

The phone makes a small picture of each item it holds, keeps it, and gives it to the server after the file itself (`ThumbnailEngine`, 256 KB at most). A backup also sends the ones the server is missing. A failure never counts against the backup, and the next run tries again.

For an item that is not on the device, such as after a reinstall, the Library loads the server's picture and keeps it. "Wi-Fi only" holds for these too, so on mobile data such items show their name. Servers before 0.2.3 keep no pictures.

## Folders

From server 0.2.4 on, "+" asks where a new item goes: by month, a folder of the user's that already holds files, or a new one (`FreeHold-Folder`). The server decides which names it accepts. Content the server already has is not sent and not moved, and the app says where it is. Automatic backup never names a folder.

The Library's "Folders" menu shows only what is in one folder, going by the folder each listed file has.

## Deleting from the server

Touching and holding an item in the Library tab moves it to Recently deleted, after asking. The server keeps it there until it is recovered, deleted for good from that screen, or erased by the server after its retention time. Until then it counts towards the user's limit. A Live Photo's two files are changed one after the other; if that stops half way, doing it again finishes it.

A copy on the device stays. A backup sends nothing that is in Recently deleted, also after a reinstall, and nothing this installation deleted, even once erased. A reinstall forgets the latter.

## Downloading a file

Touching and holding an item in the Library tab offers "Save or share a copy", which leaves Photos alone.

The file goes to a temporary folder and its size and SHA-256 are compared with the server's list. A file that is not identical is removed and never shown.

## Settings

"Wi-Fi only" covers every transfer of a photo or video (`NetworkRuleEngine`): requests are refused mobile data and hotspots, "+" waits for Wi-Fi, and restoring or saving a copy says why it cannot. Signing in, listing and deleting work on any connection.

"+" sends only originals from Photos, with their names and dates, as automatic backup does. The picker is used for the item's ID alone, because the copy it gives can be re-saved. When the app may not see the item, the user is asked to add it to the allowed photos, and nothing is uploaded without that.

The server matches files by upload id only, so before "+" sends one the app looks for the same content in the library and in Recently deleted. "+" and automatic backup also share upload ids by checksum.

The Settings tab shows the server and who is signed in (the name in the provider's ID token, for showing only), signs out, and holds "Wi-Fi only" and "Include videos".

## Not settled yet

- Uploading while the app is in the background. Today the app has to stay open.
- How the phone reacts when the server refuses a large file before all of it was sent.
