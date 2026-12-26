import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/plugins_state.dart';
import 'package:dsh_app/ui/providers/auxiliary_models_page.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../plugins/seats/support.dart' show FixedInstalled;
import 'support.dart';

const _slot = 'auxiliary-model-session-title';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a plugin sees its own active auxiliary tasks without the shared default', (tester) async {
    const bundle = PluginBundle(
      name: 'demo',
      enabled: true,
      rows: [
        PluginBundleRow(rowId: 'active', moduleName: 'one', entryId: 'live'),
        PluginBundleRow(rowId: 'disabled', moduleName: 'two'),
      ],
    );
    final host =
        FakeSettingsHost(
            describe: {
              'namespaces': [
                for (final ns in [
                  'auxiliary-model',
                  'auxiliary-model-active',
                  'auxiliary-model-other',
                  'auxiliary-model-disabled',
                ])
                  {
                    'ns': ns,
                    'schema': {
                      'type': 'object',
                      'dict': {
                        'model': {'type': 'any'},
                      },
                    },
                    'base': <String, Object?>{},
                    'revision': 1,
                  },
              ],
            },
          )
          ..modelCatalog = {
            ...sampleCatalog,
            'auxiliarySlots': [
              for (final id in ['active', 'other', 'disabled'])
                {
                  'id': id,
                  'rowId': id,
                  'settingsNs': 'auxiliary-model-$id',
                  'label': {'zh': 'task-$id'},
                },
            ],
          };
    final client = DshClient.withCarrier(host);
    addTearDown(client.close);
    await pumpPage(
      tester,
      const AuxiliaryModelsPage(bundleName: 'demo'),
      overrides: [
        ...engineOverrides(client),
        installedPluginsProvider.overrideWith(() => FixedInstalled([bundle])),
      ],
    );
    expect(find.text('task-active'), findsOneWidget);
    expect(find.text('task-disabled'), findsNothing);
    expect(find.text('task-other'), findsNothing);
    expect(host.mutates(), isEmpty);
  });

  testWidgets('auxiliary preferences preserve task policies and clear effort on model changes', (tester) async {
    final host =
        FakeSettingsHost(
            describe: {
              'namespaces': [
                for (final ns in ['auxiliary-model', _slot])
                  {
                    'ns': ns,
                    'schema': {
                      'type': 'object',
                      'dict': {
                        'model': {'type': 'any'},
                        'reasoningEffort': {'type': 'string'},
                      },
                    },
                    'base': <String, Object?>{if (ns == 'auxiliary-model') 'model': 'automatic'},
                    'revision': 6,
                  },
              ],
            },
          )
          ..modelCatalog = {
            ...sampleCatalog,
            'auxiliarySlots': [
              {
                'id': 'session-title',
                'label': {'en': 'Titles', 'zh': '会话标题'},
                'settingsNs': _slot,
                'notice': 'sessionLog',
                'defaultModel': 'auxiliary',
                'defaultEffort': 'lowest',
              },
            ],
            'auxiliaryAutomatic': {'provider': 'route', 'model': 'm'},
            'groups': [
              {
                'id': 'route',
                'name': 'Provider',
                'models': [
                  {
                    'id': 'm',
                    'name': 'Model',
                    'reasoning': {
                      'efforts': [
                        {'id': 'low', 'name': 'Low'},
                        {'id': 'high', 'name': 'High'},
                      ],
                    },
                  },
                ],
              },
            ],
          };
    final client = DshClient.withCarrier(host);
    addTearDown(client.close);
    await pumpPage(tester, const AuxiliaryModelsPage(), overrides: engineOverrides(client));
    expect(find.text('会话标题'), findsOneWidget);
    expect(find.text(appL10n.auxiliarySessionLog), findsOneWidget);
    expect(find.text('默认 · Low'), findsOneWidget);
    await tester.tap(find.text(appL10n.engineFieldReasoningEffort).last);
    await settle(tester);
    await tester.tap(find.text('High'));
    await flush(tester);
    expect(host.mutates().single, {
      'ns': _slot,
      'expectedRevision': 6,
      'ops': [
        {
          'op': 'set',
          'path': ['reasoningEffort'],
          'value': 'high',
        },
      ],
    });
    await tester.tap(find.text(appL10n.auxiliaryShared));
    await settle(tester);
    await tester.tap(find.text('Model · Provider'));
    await flush(tester);
    expect(host.mutates().last, {
      'ns': _slot,
      'expectedRevision': 7,
      'ops': [
        {
          'op': 'set',
          'path': ['model'],
          'value': {'provider': 'route', 'model': 'm'},
        },
        {
          'op': 'unset',
          'path': ['reasoningEffort'],
        },
      ],
    });
    expect(host.namespaces[_slot]!.value.containsKey('reasoningEffort'), isFalse);
    expect(host.namespaces['auxiliary-model']!.value['model'], 'automatic');
  });
}
