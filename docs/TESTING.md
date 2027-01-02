# Testing

Read when writing, running or reviewing tests.

`./scripts/test.sh` runs in the official Swift container, so it needs Docker but no Mac. It checks:

| What | How |
|---|---|
| Package: unit tests | Swift Testing, with fakes for everything outside the app |
| Package: integration tests | the real code against a real FreeHold server and Keycloak, including its sign-in page |
| Package: coverage | at least 80% of lines |
| App target | syntax only |

It cannot compile the app target, or test the views, Keychain, sign-in sheet or photo picker. That takes Xcode and an iPhone. Keep that code thin.

## CI

GitHub Actions (`.github/workflows/ci.yml`) runs on every pull request and push to `main`: the package tests and a simulator build of the app on macOS, and `./scripts/test.sh --unit`, with the coverage gate, on Linux. No integration tests, signing or publishing. A second workflow, `testflight.yml`, signs and uploads `main` to TestFlight; see the README.

## Integration tests

Start the services first. In the FreeHold repository:

```bash
docker compose -f compose.test.yaml up -d --wait
```

Then here:

```bash
docker compose -f compose.test.yaml up -d
```

This uses the image `freehold:local` and fails if it does not exist. Build it in the FreeHold repository with `docker build -t freehold:local .`, and again after changing the server.

Without the services, the integration tests are skipped, and `./scripts/test.sh` says so. With `CI` set, that fails the run. `./scripts/test.sh --unit` never uses them.

Builds go in the `sanctuary-build` volume, which each run makes anew: one left from an earlier version of the code can crash the tests.

## How to write them

- Name tests `method_Condition_Result`, with one behaviour each.
- Inject the clock. Never wait for a fixed time to pass.
- Use made-up data only.
- Linux has no built-in SHA-256, so tests use the one in `TestSha256.swift`. On a Mac, `swift test` in `SanctuaryCore/` also compares it with Apple's.
- Linux cannot fake a download, so downloads are covered by the integration tests.
- Linux has no CryptoKit. The `age` format and everything that uses it is tested there with `ToyCrypto`, and on a Mac or simulator also with Apple's. The encryption and approval integration tests need a Mac or simulator.
- `SANCTUARY_TEST_SERVER=http://… swift test` runs the integration tests from a Mac. They sign in as `test-user` and `test-user-2`, who must be approved on a server that asks for it. `SANCTUARY_TEST_UNAPPROVED=1` runs the check for before that.
- `SANCTUARY_TRIAL_MB=2048 swift test -c release -Xswiftc -enable-testing --filter EncryptionTrial` measures encryption speed and memory.

## On an iPhone

Check these by hand after changing the app target. For sync, with made-up contacts and events only: turn it on with a near match, change and delete on each side, and restore a deleted one. For encryption: create a key, save it, back up, delete the app, sign in, paste the key and restore; open a downloaded file with `age`; and check the waiting screen of an unapproved account.

1. Sign in, and cancel a sign-in.
2. Back up a photo and a large video, then download each. Save it and compare it with the original.
3. Delete the app and install it again. It must ask to sign in, and then restore the same files.
4. Turn off Wi-Fi during an upload, turn it on again and choose Try again.
5. Back up a file larger than the server's limit.
6. Turn backup on, once with all photos allowed and once with a selection. Include a Live Photo, a video and a photo that is only in iCloud.
7. Close and open the app: nothing is sent twice. Take a photo: only it is sent.
8. Delete some of the backed up photos from Photos, restore them, and check their dates and that the Live Photo plays.
9. Turn Wi-Fi off with "Wi-Fi only" on: backup waits.
10. Stop the server during a backup: it tries again, then says why. Start it and choose Try again.
11. With thousands of items, scroll the Backup lists and a large folder in the Library.
12. **With throwaway photos only**, remove a selection from the device. Refuse once at iOS's question. Include an edited photo: it must come back looking edited, and "Revert" in Photos must give the original. Then restore what was removed. With iCloud Photos on, removing deletes from iCloud too.
13. With a server that can continue uploads, back up a large video, turn Wi-Fi off half way, turn it on again and choose Try again: progress carries on from about where it was. Repeat, closing the app instead.
14. In My files, upload one photo with "+", renamed and into a new folder, then one file from Files. A PDF from Files shows its first page in the Library. Upload the file again, changed, under the same name: it asks, and "Replace" leaves the old one in Recently deleted while "Keep both" numbers the new one. The tab starts at "My files": open Contacts and Calendar, search, and come back; open Library. Tap an item and open it in another app from the share sheet. Make a folder with "+", rename and move it and a file in it, onto a taken name too, then delete the folder and recover a file. "Select" two items and share, move and delete them. Use "Save or share a copy" on a Live Photo. In Settings, check the server and name, change "Wi-Fi only", and sign out.
15. With "Wi-Fi only" on and Wi-Fi off, try "+", Restore and "Save or share a copy": "+" waits and goes on when Wi-Fi returns, and the others say why.
16. Sign in on a new installation: Setup counts three steps, and closing the app returns to the step left. Sign out and in again: Setup again.
17. Back up a photo, edit it in Photos, back up, revert it and back up: the Library shows the original, and the edit is in Recently deleted.
18. With "Wi-Fi only" on, turn Wi-Fi off during a backup and on again: it says it waits for Wi-Fi at once and carries on by itself.
19. Set up, with "Wi-Fi only" on: turn Wi-Fi off, close the app and open it. The tabs show at once and Backup says it waits for Wi-Fi. Repeat in airplane mode, and on 5G with "Allow More Data on 5G" on.
20. With limited photo access, add a photo that is not allowed with "+": it asks, and uploads nothing until the photo is chosen. Cancel once. Add it again after it was backed up: one copy, under its original name.
21. Open My files and its Library, then close the app, turn on airplane mode and open it again: the list shows at once with its date, restore and delete are unavailable, and folders still open, empty ones included. Turn airplane mode off and pull down: the date goes.
22. Against a server with many files, sign in and open Library: a count shows while the list is first read and folders appear. Close the app during the read and open it again: it carries on.
23. Delete and recover an item from another device, pull down in My files, and check that its folder and the count follow.
