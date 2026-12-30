# age fixtures

Files encrypted by the app's own code, and the throwaway key that opens them (`test-key.txt`). The key exists only for these files.

`age --decrypt --identity test-key.txt <file>` gives the content below: byte `i` is `(i * 31 + (i >> 9)) mod 256`.

`AgeFixtureTests` checks on a Mac that the app still makes the same bytes. `WRITE_FIXTURES=1 swift test --filter AgeFixtureTests` rewrites them.

| File | Plaintext bytes | SHA-256 of the plaintext |
|---|---|---|
| `0.age` | 0 | `e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855` |
| `1.age` | 1 | `6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d` |
| `65535.age` | 65535 | `fdff896c5bc20c2c61e952a5918523cf00162ac7646c3e3e275efb975eb7771c` |
| `65536.age` | 65536 | `b20e6d48d6817e3408a38784e5d6e0306cd9e273be973eda172eff4b03a8aabf` |
| `65537.age` | 65537 | `d8f84ddf093e97f91564b0afed5da55b045ee896b06acee759929e2cc485990b` |
| `131072.age` | 131072 | `8cb8d5caaf9abd6083f3f761196e30a81485a77b3755635a58efc07ed965eb01` |
