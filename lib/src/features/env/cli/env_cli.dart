import 'dart:io';

import 'dart:convert';

import 'package:args/args.dart';

import '../build/secure_bundle.dart' show EnvServerSeal;
import '../domain/env_exception.dart';
import '../remote/env_transport.dart';

import '../remote/env_protocol.dart' show envHex;
import '../remote/env_server_keys.dart';
import 'commands.dart';
import 'console.dart';
import 'env_project.dart';

const _usage = '''
Env config tools for device_safety_info.

Usage: dart run device_safety_info:env <command> [options]

Commands:
  init       Set up env config (asks 3 questions, or use --secure/--plain --yes).
  doctor     Check the setup and explain every problem with its fix.
  validate   Parse env files strictly and check them against the schema.
  gen        Write lib/env_keys.g.dart: key-name constants (never values).
  audit      Search a built app (.apk/.aab/.ipa/folder) for secret values. Use it in CI.
  scan       Search source files (or --staged changes) for secrets; used by the git hook.
  keys       Make server keys: a key-encryption key and a refresh signing key pair.
  seal       In CI: get this build's server part from your env server (no KEK in CI).
  rotate     Make a new key-encryption key and print the rotation steps.
  use        Pick a flavor's secure env file and lock the build to it
             (use <flavor> [--environment <env>]).

Run `dart run device_safety_info:env <command> --help` for a command's options.''';

/// Runs the CLI. Returns the exit code.
Future<int> runEnvCli(
  List<String> args, {
  Directory? cwd,
  StringSink? out,
  Stdin? input,
}) async {
  final sink = out ?? stdout;
  final parser = ArgParser()..addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('init')
    ..addFlag(
      'secure',
      help: 'Encrypted config (default asks).',
      defaultsTo: null,
    )
    ..addFlag('plain', negatable: false, help: 'Readable config.')
    ..addFlag('schema', defaultsTo: true, help: 'Create env.schema.yaml.')
    ..addFlag(
      'git-hook',
      negatable: false,
      help: 'Install the pre-commit secret scan.',
    )
    ..addFlag(
      'force',
      negatable: false,
      help: 'Overwrite an existing pre-commit hook.',
    )
    ..addFlag(
      'yes',
      abbr: 'y',
      negatable: false,
      help: 'Accept defaults; no questions.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('doctor').addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('validate').addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('gen')
    ..addOption('output', abbr: 'o', defaultsTo: 'lib/env_keys.g.dart')
    ..addOption('class', defaultsTo: 'EnvKeys')
    ..addFlag(
      'check',
      negatable: false,
      help: 'Fail if the file is out of date (CI).',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('audit')
    ..addOption(
      'min-length',
      defaultsTo: '6',
      help: 'Shorter values are not searched.',
    )
    ..addMultiOption('value', help: 'Extra value to search for (repeatable).')
    ..addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('scan')
    ..addFlag(
      'staged',
      negatable: false,
      help: 'Scan the files staged for commit.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);

  parser.addCommand('keys')
    ..addOption(
      'out',
      help:
          'Write env.kek, refresh.seed and refresh.pub (owner-only) to this folder '
          'instead of printing them. Keep it outside your repository.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);

  parser.addCommand('seal')
    ..addOption(
      'server',
      help: 'Your env server base URL, e.g. https://api.example.com/env.',
    )
    ..addOption(
      'token',
      help: 'CI identity token for the server (default: \$DSI_ENV_SEAL_TOKEN).',
    )
    ..addOption(
      'out',
      help: 'Where to write the seal (CI temp folder, not the repo).',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('rotate').addFlag('help', abbr: 'h', negatable: false);
  parser.addCommand('use')
    ..addOption(
      'file',
      help:
          "The flavor's env file (default: the current file name with the flavor "
          'swapped in, e.g. config.clientB.env).',
    )
    ..addOption(
      'environment',
      help:
          'Also lock to this environment (e.g. uat, prod); fills {environment} in the '
          'secure_env file.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);

  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    sink.writeln('${e.message}\n\n$_usage');
    return 64;
  }
  final command = results.command;
  if (command == null || results['help'] == true) {
    sink.writeln(_usage);
    return command == null && results['help'] != true ? 64 : 0;
  }
  if (command['help'] == true) {
    sink.writeln(
      'Options for ${command.name}:\n${parser.commands[command.name]!.usage}',
    );
    return 0;
  }

  if (command.name == 'seal') {
    return _seal(
      sink,
      cwd ?? Directory.current,
      server: command['server'] as String?,
      token:
          command['token'] as String? ??
          Platform.environment['DSI_ENV_SEAL_TOKEN'],
      out: command['out'] as String?,
    );
  }
  if (command.name == 'rotate') {
    final kek = envHex(envRandomKey());
    sink
      ..writeln('ENV_KEK_NEW=$kek')
      ..writeln()
      ..writeln('# Rotation steps:')
      ..writeln(
        '# 1. Server: ENV_KEK=<new>,<old> (newest first) and restart. Old builds keep',
      )
      ..writeln('#    working; new builds are sealed with the new key.')
      ..writeln(
        '# 2. CI: write the new key to kek_file (or keep using `env seal`).',
      )
      ..writeln(
        '# 3. Ship the update. When few users are left on old builds, call',
      )
      ..writeln(
        '#    server.retireKek(old, after: <date>) so old builds get "retired",',
      )
      ..writeln('#    then remove the old key from ENV_KEK.');
    return 0;
  }
  if (command.name == 'keys') {
    return _keys(sink, command['out'] as String?, cwd ?? Directory.current);
  }

  final project = EnvProject.find(cwd ?? Directory.current);
  if (project == null) {
    sink.writeln(
      'No pubspec.yaml found here or above. Run this from your app folder.',
    );
    return 66;
  }
  final c = Console(sink);
  final base = (cwd ?? Directory.current).absolute.path;
  // Paths on the command line are relative to where the CLI was started.
  String resolve(String path) =>
      File(path).isAbsolute ? path : '$base${Platform.pathSeparator}$path';
  switch (command.name) {
    case 'init':
      var secure = command['secure'] as bool?;
      if (command['plain'] == true) secure = false;
      var schema = command['schema'] as bool;
      var hook = command['git-hook'] as bool;
      final interactive =
          command['yes'] != true && (input ?? stdin).hasTerminal;
      if (interactive) {
        String ask(String q, String def) {
          sink.write('$q ');
          final a = (input ?? stdin).readLineSync()?.trim().toLowerCase() ?? '';
          return a.isEmpty ? def : a;
        }

        secure ??= ask(
          'Mode: [p]lain (readable, no secrets) or [s]ecure (encrypted)? [p]',
          'p',
        ).startsWith('s');
        schema = ask(
          'Create a schema (types, required, secret keys)? [Y/n]',
          'y',
        ).startsWith('y');
        if (!hook) {
          hook = ask(
            'Install a pre-commit hook that blocks secrets? [Y/n]',
            'y',
          ).startsWith('y');
        }
      }
      return initCommand(
        project,
        c,
        InitOptions(
          secure: secure ?? false,
          schema: schema,
          gitHook: hook,
          force: command['force'] as bool,
        ),
      );
    case 'doctor':
      return doctorCommand(project, c);
    case 'validate':
      return validateCommand(project, c, files: command.rest);
    case 'gen':
      return genCommand(
        project,
        c,
        output: command['output'] as String,
        className: command['class'] as String,
        check: command['check'] as bool,
      );
    case 'audit':
      if (command.rest.length != 1) {
        sink.writeln(
          'Usage: dart run device_safety_info:env audit <app.apk|app.ipa|folder>',
        );
        return 64;
      }
      return auditCommand(
        project,
        c,
        command.rest.single,
        path: resolve(command.rest.single),
        minLength: int.tryParse(command['min-length'] as String) ?? 6,
        extraValues: command['value'] as List<String>,
      );
    case 'use':
      if (command.rest.length != 1) {
        sink.writeln(
          'Usage: dart run device_safety_info:env use <flavor> [--environment <env>] '
          '[--file <path>]',
        );
        return 64;
      }
      return useCommand(
        project,
        c,
        command.rest.single,
        file: command['file'] as String?,
        environment: command['environment'] as String?,
      );
    case 'scan':
      return scanCommand(
        project,
        c,
        paths: [for (final p in command.rest) resolve(p)],
        staged: command['staged'] as bool,
      );
  }
  return 64;
}

Future<int> _keys(StringSink sink, String? out, Directory cwd) async {
  final kek = envRandomKey();
  final seed = envRandomKey();
  final signer = await SeedEnvRefreshSigner.fromSeed(seed);
  final pub = envHex(signer.publicKey);
  const usage = '''
Server: keep env.kek and refresh.seed in your secret store (never in git or the app).
App pubspec.yaml:
  hooks:
    user_defines:
      device_safety_info:
        secure_env:
          remote:
            kek_file: <path CI writes env.kek to>
            refresh_public_key: ''';
  if (out == null) {
    sink
      ..writeln('# Key-encryption key (secret: server + CI build only)')
      ..writeln('ENV_KEK=${envHex(kek)}')
      ..writeln('# Refresh signing seed (secret: server only)')
      ..writeln('ENV_REFRESH_SEED=${envHex(seed)}')
      ..writeln('# Refresh public key (public: goes in the app pubspec)')
      ..writeln('ENV_REFRESH_PUBLIC_KEY=$pub')
      ..writeln()
      ..writeln(usage.split('\n').map((l) => '# $l').join('\n') + pub);
    return 0;
  }
  final dir = Directory(
    File(out).isAbsolute
        ? out
        : '${cwd.absolute.path}${Platform.pathSeparator}$out',
  )..createSync(recursive: true);
  if (Directory('${dir.path}/.git').existsSync() || _inGitRepo(dir)) {
    sink.writeln(
      'Refusing to write secret keys inside a git repository (${dir.path}). '
      'Choose a folder outside it, or print them and put them in your secret store.',
    );
    return 1;
  }
  for (final (name, text) in [
    ('env.kek', envHex(kek)),
    ('refresh.seed', envHex(seed)),
    ('refresh.pub', pub),
  ]) {
    final f = File('${dir.path}${Platform.pathSeparator}$name');
    if (f.existsSync()) {
      sink.writeln('${f.path} exists; not overwriting keys. Remove it first.');
      return 1;
    }
    f.writeAsStringSync('$text\n');
    if (!Platform.isWindows) Process.runSync('chmod', ['600', f.path]);
  }
  sink
    ..writeln('Wrote env.kek, refresh.seed and refresh.pub to ${dir.path}.')
    ..writeln(usage + pub);
  return 0;
}

bool _inGitRepo(Directory dir) {
  try {
    final r = Process.runSync('git', [
      'rev-parse',
      '--is-inside-work-tree',
    ], workingDirectory: dir.path);
    return r.exitCode == 0 && '${r.stdout}'.trim() == 'true';
  } on ProcessException {
    return false;
  }
}

Future<int> _seal(
  StringSink sink,
  Directory cwd, {
  required String? server,
  required String? token,
  required String? out,
}) async {
  if (server == null || out == null) {
    sink.writeln(
      'Usage: dart run device_safety_info:env seal --server <url> --out <file> [--token <t>]',
    );
    return 64;
  }
  final file = File(File(out).isAbsolute ? out : '${cwd.absolute.path}/$out');
  if (_inGitRepo(file.parent..createSync(recursive: true))) {
    sink.writeln(
      'Refusing to write the seal inside a git repository (${file.parent.path}): it holds this '
      "build's key part. Write it to the CI temp folder, e.g. \$RUNNER_TEMP/env.seal.",
    );
    return 1;
  }
  final base = Uri.parse(server.endsWith('/') ? server : '$server/');
  final transport = EnvTransport.http();
  try {
    final (status, body) = await transport.send(base.resolve('seal'), {
      'ciToken': ?token,
    });
    final seal = status == 200
        ? EnvServerSeal.tryParse(jsonEncode(body))
        : null;
    if (seal == null) {
      sink.writeln(
        'The server refused to seal (HTTP $status${body['error'] == null ? '' : ', ${body['error']}'}).',
      );
      return 1;
    }
    file.writeAsStringSync(seal.toJson());
    if (!Platform.isWindows) Process.runSync('chmod', ['600', file.path]);
    sink.writeln(
      'Wrote the seal for build ${envHex(seal.buildId)} to ${file.path}. '
      'Point remote: seal_file: at it and build.',
    );
    return 0;
  } on EnvRemoteException catch (e) {
    sink.writeln(e.message);
    return 1;
  }
}
