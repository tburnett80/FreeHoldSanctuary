# FreeHold Sanctuary

The iPhone app for [FreeHold](https://github.com/tburnett80/FreeHold): backs up your phone to a server you or someone you trust runs. On the phone the app is called FreeHold.

So far it signs in, backs up your photos and videos, also now and then while it is not open, and restores them to Photos, browsed, renamed, moved and deleted by folder as in the web app. It only keeps a download that is identical to the original. It can also keep contacts and calendars the same across your devices; this is new and only tested against made-up data. A new account can turn on encryption: photos and videos are then encrypted on the phone in the [`age`](https://age-encryption.org) format, and the server cannot read them. Without it, whoever runs the server can.

The first sign-in walks you through a three-step Setup. After that, every backup switch is in the app's Settings, the Backup tab shows how the backup is going, and "Wi-Fi only" keeps photos and videos off mobile data.

This version needs a server that can list what changed (`GET /api/v1/files/changes`), so update the server first.

## Run it on an iPhone

You need a Mac with Xcode 26 and an iPhone with iOS 18 or later.

1. Open `FreeHoldSanctuary.xcodeproj`.
2. Select the FreeHoldSanctuary target, then **Signing & Capabilities**, and choose your team. A free Apple account works; the app then stops opening after 7 days until you run it again.
3. Connect the iPhone and choose it at the top of the window. The first time, turn on **Settings > Privacy & Security > Developer Mode** on the phone.
4. Press Run. With a free account, also trust yourself under **Settings > General > VPN & Device Management**.

## Connect it to a development server

The phone and the server's computer must be on the same network. This uses plain HTTP and a known test account, so use a network you trust and test data only.

1. In the FreeHold repository, start the server on that computer's own address:

   ```bash
   FREEHOLD_LAN_ADDRESS=192.168.1.20 dotnet run --project src/FreeHold.AppHost
   ```

2. If that computer has a firewall, allow ports 5191 (server) and 8081 (sign-in) from your network.
3. In the app, Setup asks for the server: enter `http://192.168.1.20:5191`. Include `http://`, because the app assumes HTTPS.
4. Sign in with the test user from `dev/keycloak/freehold-realm.json` in the FreeHold repository.
5. Go through the rest of Setup: choose whether to encrypt, then what to back up. You can change what is backed up later in the app's Settings.

Only debug builds, which is what Run makes, accept HTTP, and only to local addresses. Release builds always need HTTPS.

## Publish to TestFlight

The TestFlight workflow (`.github/workflows/testflight.yml`) builds, signs and uploads the app after every merge to `main`. It can also be started by hand: **Actions**, **TestFlight**, **Run workflow**. It never runs for a pull request.

Once, in App Store Connect, under **Users and Access**, **Integrations**, **App Store Connect API**, **Team Keys**: generate a key with the **Admin** role, which signing in the cloud needs, and download its `.p8` file. Apple offers it once.

Then in this repository on GitHub, under **Settings**, **Environments**, make an environment called `testflight`, allow only the `main` branch to deploy to it, and add:

| Kind | Name | Value |
|---|---|---|
| Secret | `ASC_KEY_P8` | the whole text of the `.p8` file |
| Secret | `ASC_KEY_ID` | the key's ID |
| Secret | `ASC_ISSUER_ID` | the issuer ID shown above the list of keys |
| Variable | `APPLE_TEAM_ID` | the Team ID, under Membership details on developer.apple.com |

Release builds accept only HTTPS, so testers need a server with a certificate their phone trusts.

The app declares that it uses only exempt encryption (`ITSAppUsesNonExemptEncryption`). It includes its own copy of the standard scrypt algorithm, so Apple asks for a French encryption declaration before the app is on the App Store in France.

## Develop

- `./scripts/test.sh` tests everything that does not need a Mac. It only needs Docker.
- Every pull request is tested and built by GitHub Actions; see [Testing](docs/TESTING.md).
- [Architecture](docs/ARCHITECTURE.md): where code lives and what may call what.
- [Standards](docs/STANDARDS.md): rules for any change.
- [Testing](docs/TESTING.md): what is tested, where and how.
