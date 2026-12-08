// `dart run device_safety_info:env <command>`: set up, check and audit env config.
import 'dart:io';

import 'package:device_safety_info/src/features/env/cli/env_cli.dart';

Future<void> main(List<String> args) async {
  exitCode = await runEnvCli(args);
}
