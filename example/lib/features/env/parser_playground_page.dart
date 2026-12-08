import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

const _sample = r'''# Comments and blank lines are fine
export API_URL=https://api.demo.example
NAME='single quotes: literal $HOME'
GREETING="double quotes: escapes\tand ${NAME}"
MULTI="line one
line two"
TAG=a#b          # no space before #, so it's part of the value
HOST=${DB_HOST:-localhost}
EMPTY=""
''';

/// Type env text and see the parsed values, or an error that says where and how to fix it.
class ParserPlaygroundPage extends StatefulWidget {
  const ParserPlaygroundPage({super.key});

  @override
  State<ParserPlaygroundPage> createState() => _ParserPlaygroundPageState();
}

class _ParserPlaygroundPageState extends State<ParserPlaygroundPage> {
  final _text = TextEditingController(text: _sample);
  bool _strict = true;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Widget _result() {
    try {
      final env = Env.fromString(
        _text.text,
        label: 'playground',
        strict: _strict,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EnvTable([
            for (final MapEntry(:key, :value) in env.toMap().entries)
              (key, value.replaceAll('\n', '⏎').replaceAll('\t', '⇥')),
          ]),
          for (final issue in env.issues)
            Text(
              '⚠ $issue',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      );
    } on EnvException catch (e) {
      return Card(
        color: Theme.of(context).colorScheme.errorContainer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            describeEnvError(e),
            key: const ValueKey('env_parse_error'),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Parser playground',
      about:
          'Edit the text: quotes, multiline values, escapes, \${VAR:-default}, comments. '
          'Try a duplicate key, \${A} where A uses \${B} and B uses \${A}, or a line with no "=".',
      platforms: 'Everywhere (pure Dart)',
      code: '''
final env = Env.fromString(text, strict: true);   // strict: errors throw, with file:line
print(env.toMap());''',
      children: [
        SwitchListTile(
          title: const Text('Strict (throw on any problem)'),
          subtitle: const Text(
            'Off: bad lines are skipped and listed as issues',
          ),
          value: _strict,
          onChanged: (v) => setState(() => _strict = v),
        ),
        TextField(
          key: const ValueKey('env_playground_text'),
          controller: _text,
          maxLines: null,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: const InputDecoration(border: OutlineInputBorder()),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        _result(),
      ],
    );
  }
}
