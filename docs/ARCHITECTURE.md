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
| `Sanctuary/Accessors/` | Accessors that need an iPhone framework: Keychain, sign-in sheet, photo picker | no |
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

1. The picker's file is copied to a temporary folder, unconverted.
2. The copy's size and SHA-256 are computed while reading it in pieces.
3. The file is sent with its checksum and an ID chosen by the app.
4. The server's record is compared with the checksum. Only then is the copy removed.

After an error the copy and its ID are kept, so trying again never stores a file twice. Closing the app drops them.

## Downloading a file

The file goes to a temporary folder and its size and SHA-256 are compared with the server's list. A file that is not identical is removed and never shown.

## Not settled yet

- Uploading while the app is in the background. Today the app has to stay open.
- How the phone reacts when the server refuses a large file before all of it was sent.
