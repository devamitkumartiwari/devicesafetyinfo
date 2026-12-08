# device_safety_info_lints

Analyzer rules for the secure env in `package:device_safety_info/env.dart`. They run in your IDE and in `dart analyze` / `flutter analyze`, and need Dart 3.10 (Flutter 3.38) or later.

| Rule | Default | Catches |
|---|---|---|
| `env_secret_in_log` | on (warning) | `print`, `debugPrint` or `log` calls given `secret.unsafeString()` or the raw bytes inside `secret.use(...)`. Logging the `SecretValue` itself is fine: it prints `SecretValue(***)`. Reading only `.length` or `.isEmpty` is fine too. |
| `env_secret_not_disposed` | on (warning) | A local `SecretValue` with no `dispose()` call. Returning it or passing it to other code counts as handing it off. |
| `env_unsafe_secret_string` | off (info) | Every `unsafeString()` call. The string it returns can't be wiped from memory. Turn this on for code that handles your most valuable keys. |

## Enable

In your app's `analysis_options.yaml`:

```yaml
plugins:
  device_safety_info_lints:
    path: <path to this folder>          # or `version:` once published
    diagnostics:
      env_unsafe_secret_string: true      # optional, off by default
```

To silence one line: `// ignore: device_safety_info_lints/env_unsafe_secret_string`.

## Tests

```sh
dart test
```
