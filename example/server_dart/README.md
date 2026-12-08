# Env key server (sample)

A small server for device_safety_info's **secure env server tier**:

- **Key release (L3).** The app's encrypted config can only be opened with a key part that this server hands out. It does so only after the device proves, through Play Integrity or App Attest, that it is running your untouched app.
- **Signed refresh.** It pushes new or rotated values to apps. Each bundle is signed with your Ed25519 key, works for one request only, and is refused if its version is not newer than the one the app has.

The server is built on `EnvKeyServer` from `package:device_safety_info/env_server.dart`. You can copy the wiring in [lib/env_server_app.dart](lib/env_server_app.dart) into your own backend.

## 1. Make keys

```sh
dart run device_safety_info:env keys
```

This prints three values:

| Value | Secret? | Where it goes |
|---|---|---|
| `ENV_KEK` | yes | This server, plus the CI job that builds the app (written to a temp file) |
| `ENV_REFRESH_SEED` | yes | This server only |
| `ENV_REFRESH_PUBLIC_KEY` | no | The app's `pubspec.yaml` |

## 2. Configure the app

```yaml
hooks:
  user_defines:
    device_safety_info:
      secure_env:
        file: secrets/app.env
        remote:
          kek_file: /tmp/ci/env.kek          # CI writes ENV_KEK here before building
          refresh_public_key: <ENV_REFRESH_PUBLIC_KEY>
```

```dart
await AppEnv.init(
  remote: RemoteKeyConfig(
    server: Uri.parse('https://api.example.com/env'),
    attestor: Platform.isAndroid
        ? EnvAttestor.playIntegrity(DeviceSafety.integrity, cloudProjectNumber: 123)
        : EnvAttestor.appAttest(DeviceSafety.integrity),
  ),
);
await AppEnv.refresh();   // later: fetch newer values
```

## 3. Run

```sh
cd example/server_dart
flutter pub get
ENV_KEK=<hex> ENV_REFRESH_SEED=<hex> \
ENV_VERIFY_URL=http://localhost:5080/env/verify ENV_VERIFY_KEY=<shared key> \
ENV_REFRESH_FILE=refresh.env ENV_REFRESH_VERSION=2 \
dart run bin/server.dart
```

Settings come from environment variables:

| Variable | Meaning |
|---|---|
| `ENV_KEK` | One or more key-encryption keys (hex), separated by commas, newest first. Keep an old key listed while builds sealed with it are still in use. Remove it to cut those builds off. |
| `ENV_REFRESH_SEED` | The Ed25519 seed (hex). Without it, refresh is off. |
| `ENV_REFRESH_FILE`, `ENV_REFRESH_VERSION` | The values to push and their version. Raise the version on every change. In this sample, keys ending in `_KEY` or `_SECRET` are sent as secret. |
| `ENV_VERIFY_URL`, `ENV_VERIFY_KEY` | The attestation verifier: [../server_dotnet](../server_dotnet) `/env/verify` (set `Integrity:EnvVerifyKey` there to the same value). |
| `ENV_REVOKED_BUILDS` | Build ids (hex) to refuse, separated by commas. Use this for a leaked or retired build. |
| `DSI_ENV_DEMO=1` | Accepts the fake token `demo:<requestHash>` from any caller. **Use it for local demos only.** |
| `ENV_SEAL_TOKEN` | Turns on `POST /env/seal`: CI sends this token and gets a fresh build seal, so CI never holds the KEK. Use a short-lived CI identity token (OIDC) in production; the sample compares a shared token. |
| `ENV_VAULT_FILE`, `ENV_VAULT_SECRETS_FILE` | Turn on the L4 vault proxy (`POST /env/call`). The JSON file lists routes; the `.env` file holds the server-only secrets they use. See below. |
| `PORT` | The port to listen on. Default: 8787. |

Endpoints:

- `GET /env/nonce` returns a single-use nonce that expires after 60 s.
- `POST /env/key` and `POST /env/refresh` accept a JSON body: `request`, `nonce`, `platform`, `token`, and optionally `keyId` and `have`.
- `POST /env/call` (L4 vault) accepts `route`, `method`, `path`, `body` (base64), `nonce`, `platform`, `token`. The attestation is bound to all of them.
- `POST /env/seal` (CI) accepts `{"ciToken": "..."}` and returns `{buildId, serverPart, wrapped}`.

### CI without the KEK

Instead of writing `ENV_KEK` to a file in CI, ask the server for a seal:

```sh
dart run device_safety_info:env seal --server https://api.example.com/env \
  --token "$CI_TOKEN" --out "$RUNNER_TEMP/env.seal"
```

and point the app at it with `remote: { seal_file: $RUNNER_TEMP/env.seal }` instead of `kek_file`.

### Rotating the KEK

`dart run device_safety_info:env rotate` prints a new key and the steps: list it first in `ENV_KEK` (`new,old`), ship builds sealed with it, then retire the old key (`server.retireKek(old, after: date)`) so old builds get HTTP 410 `retired` after that date.

### L4 vault routes

`vault.json`:

```json
{
  "PAYMENTS": {
    "upstream": "https://api.payments.example",
    "headers": { "Authorization": "Bearer {{PAY_SECRET}}" },
    "methods": ["POST"],
    "paths": ["/v1/charges"]
  }
}
```

`vault.env` holds `PAY_SECRET=...`. The app calls `AppEnv.call('PAYMENTS', path: '/v1/charges', body: ...)`. The server checks the attestation, adds the secret, calls the provider and returns only the response, so the secret is never on the device.

Requests are rate-limited per client IP. Run the server behind TLS; the app refuses plain `http` except to localhost.

## Tests

```sh
dart test
```

The tests start the server and run the protocol over real HTTP. One test opens the released key the same way the app's native code does.
