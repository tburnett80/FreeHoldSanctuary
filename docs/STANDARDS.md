# Standards

Rules for any change to the app. The principles in the FreeHold repository's `docs/STANDARDS.md` also apply here.

## Swift

- SwiftUI, iOS 18 or later. The package uses Swift 6 and compiles without warnings.
- The app target uses Swift 5 with full concurrency checking, which gives warnings instead of errors. Move it to Swift 6 once it builds without them.
- No third-party packages. Prefer Apple's frameworks, and ask before adding a dependency.
- Name types by layer: `*Manager`, `*Engine`, `*Accessor`. A concrete type says what it uses (`KeychainAccountAccessor`), or starts with `Default` when there is only one way.

## Data

- Never load a whole file into memory. Read and send it in pieces.
- Never report a file as backed up or restored without comparing its checksum.
- Remove temporary copies as soon as they are no longer needed.
- Treat names from the server as untrusted.

## Security

- Standard OpenID Connect only: authorization code flow with PKCE, in the system's browser sheet. The app never sees a password.
- Tokens are stored only in the Keychain, on this device only.
- Plain HTTP is only for debug builds and local addresses. `ServerAddressEngine` checks every address that gets a sign-in or a file, and iOS enforces it as well.
- No tokens, file names or other personal data in logs. No analytics.

## Errors

- Accessors turn system errors into `SanctuaryError`. Nothing above them sees a system error type.
- Every error has its own message in `ErrorText.swift`, saying what the user can do.
