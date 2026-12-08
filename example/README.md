# device_safety_info example

One small page per feature. Open a page to see the feature working on your device, and the
code to copy into your app.

```sh
flutter run
```

## Where things are

| File | What it shows |
|---|---|
| [lib/main.dart](lib/main.dart) | `DeviceSafety.initialize` with a few settings (optional) |
| [lib/home_page.dart](lib/home_page.dart) | The list of features |
| [lib/features/](lib/features) | One file per feature, e.g. [root_page.dart](lib/features/root_page.dart), [clipboard_page.dart](lib/features/clipboard_page.dart) |
| [lib/common/](lib/common) | The shared page layout and the result card |

Each file in `lib/features/` starts with a comment containing the code to copy.

## Optional settings

| Flag | Used by |
|---|---|
| `--dart-define=EXPECTED_SIGNING_CERT=<sha-256>` | Tampering page (the page shows the value to use) |
| `--dart-define=PLAY_CLOUD_PROJECT_NUMBER=<number>` | App integrity page (Android) |
| `--dart-define=INTEGRITY_SERVER_URL=http://<ip>:5080` | App integrity page: verify tokens with [server_dotnet](server_dotnet) |

## Env demo (App config → Env config)

Thirteen pages under [lib/features/env/](lib/features/env), with a mode switch at the top:

| Mode | Reads | Needs |
|---|---|---|
| Plain | [config.env](config.env) (+ `config.staging.env`, `config.prod.env`) | nothing |
| Secure | [secrets/app.env](secrets/app.env), encrypted at build time (see `hooks:` in [pubspec.yaml](pubspec.yaml)) | Android or iOS |
| Secure + server | the same, with the key released by [server_dart](server_dart) | the server, plus `--dart-define=ENV_SERVER=http://10.0.2.2:8787/env` |

All values are fake demo values. [env.schema.yaml](env.schema.yaml) shows one key per level, a biometric key and an L4 key that only the server has.

To try the server pages:

```sh
cd server_dart
dart run device_safety_info:env keys                    # ENV_KEK, ENV_REFRESH_SEED, ...
ENV_KEK=<hex> ENV_REFRESH_SEED=<hex> DSI_ENV_DEMO=1 dart run bin/server.dart
```

To check a build for readable secrets, run `dart run device_safety_info:env audit build/app/outputs/flutter-apk/app-release.apk`. This example ships both modes, so the audit fails on purpose:

- It reports `DEMO_PAYMENT_KEY` from the plain `config.env` asset (a `secret: true` key in readable config).
- It reports `API_URL`, whose value is the same in both files.

The secure value from `secrets/app.env` (`sk_demo_DSI_SENTINEL_9f3c71ab`) is not found. In an app that uses only secure mode the audit passes.

## Tests

```sh
flutter test          # widget tests: every page renders
patrol test           # on a device: real native checks (see patrol_test/)
```
