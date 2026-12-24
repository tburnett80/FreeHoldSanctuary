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

## How to write them

- Name tests `method_Condition_Result`, with one behaviour each.
- Inject the clock. Never wait for a fixed time to pass.
- Use made-up data only.
- Linux has no built-in SHA-256, so tests use the one in `TestSha256.swift`. On a Mac, `swift test` in `SanctuaryCore/` also compares it with Apple's.
- Linux cannot fake a download, so downloads are covered by the integration tests.

## On an iPhone

Check these by hand after changing the app target:

1. Sign in, and cancel a sign-in.
2. Back up a photo and a large video, then download each. Save it and compare it with the original.
3. Delete the app and install it again. It must ask to sign in, and then restore the same files.
4. Turn off Wi-Fi during an upload, turn it on again and choose Try again.
5. Back up a file larger than the server's limit.
