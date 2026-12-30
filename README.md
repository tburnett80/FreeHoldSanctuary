# FreeHold Sanctuary

The iPhone app for [FreeHold](https://github.com/tburnett80/FreeHold): backs up your phone to a server you or someone you trust runs.

So far it signs in, backs up your photos and videos while it is open, and restores them to Photos by month. It only keeps a download that is identical to the original. There is no encryption yet, so whoever runs the server can read what you upload.

## Run it on an iPhone

You need a Mac with Xcode 26 and an iPhone with iOS 18 or later.

1. Open `FreeHoldSanctuary.xcodeproj`.
2. Select the FreeHoldSanctuary target, then **Signing & Capabilities**, and choose your team. A free Apple account works; the app then stops opening after 7 days until you run it again.
3. Connect the iPhone and choose it at the top of the window. The first time, turn on **Settings > Privacy & Security > Developer Mode** on the phone.
4. Press Run. With a free account, also trust yourself under **Settings > General > VPN & Device Management**.

## Connect it to a development server

The phone and the server's computer must be on the same Wi-Fi. This uses plain HTTP and a known test account, so use a network you trust and test data only.

1. In the FreeHold repository, start the server on that computer's own address:

   ```bash
   FREEHOLD_LAN_ADDRESS=192.168.1.20 dotnet run --project src/FreeHold.AppHost
   ```

2. If that computer has a firewall, allow ports 5191 (server) and 8081 (sign-in) from your network.
3. In the app, enter `http://192.168.1.20:5191`. Include `http://`, because the app assumes HTTPS.
4. Sign in with the test user from `dev/keycloak/freehold-realm.json` in the FreeHold repository.

Only debug builds, which is what Run makes, accept HTTP, and only to local addresses. Release builds always need HTTPS.

## Develop

- `./scripts/test.sh` tests everything that does not need a Mac. It only needs Docker.
- [Architecture](docs/ARCHITECTURE.md): where code lives and what may call what.
- [Standards](docs/STANDARDS.md): rules for any change.
- [Testing](docs/TESTING.md): what is tested, where and how.
