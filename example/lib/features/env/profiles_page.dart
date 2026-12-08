import 'package:device_safety_info/env.dart';
import 'package:material_ui/material_ui.dart';

import '../../common/demo_scaffold.dart';
import 'env_demo.dart';

/// Layered config: base < profile < overrides < mergeWith, and where each value came from.
class ProfilesPage extends StatefulWidget {
  const ProfilesPage({super.key});

  @override
  State<ProfilesPage> createState() => _ProfilesPageState();
}

class _ProfilesPageState extends State<ProfilesPage> with StatusMessage {
  String _profile = 'none';
  bool _runtime = false;
  List<(String, String)> rows = const [];

  Future<void> _load() => run(
    () => guarded(() async {
      final env = await Env.load(
        profile: _profile == 'none' ? '' : _profile,
        mergeWith: {
          if (_runtime) 'FEATURE_CHAT': 'yes',
          // Values from --dart-define (empty when not given):
          'BUILD_LABEL': const String.fromEnvironment(
            'BUILD_LABEL',
            defaultValue: 'local',
          ),
        },
      );
      setState(
        () => rows = [
          for (final key in [
            'API_URL',
            'TIMEOUT_SECONDS',
            'FEATURE_CHAT',
            'BUILD_LABEL',
          ])
            (key, '${env.maybe(key)}   ← ${env.originOf(key)}'),
        ],
      );
      return 'Loaded from ${env.sourceLabel}.';
    }),
  );

  @override
  Widget build(BuildContext context) {
    return DemoScaffold(
      title: 'Profiles & layers',
      about:
          'config.env, then config.<profile>.env, then overrides, then values you merge at '
          'runtime. Later layers win, and every value knows which file it came from.',
      platforms: 'Everywhere (plain mode)',
      code: '''
// profile defaults to the Flutter flavor: flutter run --flavor staging
final env = await Env.load(
  profile: 'staging',                                 // config.staging.env
  mergeWith: {'BUILD_LABEL': const String.fromEnvironment('BUILD_LABEL')},
);
env.originOf('API_URL');                              // "config.staging.env:2"''',
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'none', label: Text('Base')),
            ButtonSegment(value: 'staging', label: Text('Staging')),
            ButtonSegment(value: 'prod', label: Text('Prod')),
          ],
          selected: {_profile},
          onSelectionChanged: (s) => setState(() => _profile = s.single),
        ),
        SwitchListTile(
          title: const Text('mergeWith FEATURE_CHAT=yes'),
          value: _runtime,
          onChanged: (v) => setState(() => _runtime = v),
        ),
        FilledButton(
          key: const ValueKey('env_profiles_load'),
          onPressed: _load,
          child: const Text('Load'),
        ),
        const SizedBox(height: 12),
        statusText(),
        if (rows.isNotEmpty) EnvTable(rows),
      ],
    );
  }
}
