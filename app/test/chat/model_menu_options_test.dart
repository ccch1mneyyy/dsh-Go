import 'package:dsh_app/plugins/seams/seams.dart';
import 'package:dsh_app/state/agents_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/chat/model_sheet.dart';
import 'package:dsh_app/ui/plugins/seats/plugin_web_places.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../agents/support.dart';
import '../engine_settings/support.dart' show FakeSettingsHost;
import '../plugins/seats/support.dart';
import '../plugins/support/fake_plugin_host.dart' show fakeHost;
import 'support/harness.dart';

class _Host extends FakeSettingsHost {
  _Host({this.enabled = false, this.used = false, this.modelProjection = true})
    : super(
        describe: {
          'namespaces': [
            {
              'ns': 'agent-team',
              'base': {'defaultEnabled': false},
              'schema': {
                'type': 'object',
                'dict': {
                  'defaultEnabled': {'type': 'boolean'},
                },
              },
            },
          ],
        },
      );

  bool enabled;
  final bool used;
  final bool modelProjection;
  final changes = <Map<String, Object?>>[];

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    if (endpoint == 'agentTeams/setEnabled') {
      changes.add(args);
      enabled = args['enabled'] as bool;
      return const RpcOk(null);
    }
    if (endpoint == 'session/projections') {
      return RpcOk({
        'asOfSeq': 1,
        'values': {
          'agentTeam': {'enabled': enabled},
          if (modelProjection)
            'modelSelection': {
              'lastUsed': used ? {'provider': 'p', 'model': 'm'} : null,
            },
        },
      });
    }
    return super.call(endpoint, args, timeout: timeout);
  }
}

const teamRow = ValueKey('model-team-option');
const teamSwitch = ValueKey('model-team-switch');

Future<void> _open(WidgetTester tester, _Host host, {String? id = parentId, SeatInventory? inventory}) async {
  usePhoneView(tester);
  final client = DshClient.withCarrier(host);
  addTearDown(client.close);
  await tester.pumpWidget(
    testApp(
      Scaffold(
        body: Center(
          child: ComposerModelPill(sessionId: id, selection: null, onSelected: (_) {}),
        ),
      ),
      overrides: [
        activeConnectionProvider.overrideWithValue(AsyncData(fakeHost(client))),
        currentSessionProvider.overrideWith(() => FixedSession(id)),
        hostSessionsProvider.overrideWithValue(sampleAgentSessions()),
        teamProvider.overrideWith2((lead) => FakeTeam(lead, TeamSnapshot(enabled: host.enabled))),
        modelCatalogProvider.overrideWith((ref) async => testCatalog),
        ...seatOverrides(inventory: inventory, engineSettings: false),
      ],
    ),
  );
  await pumpFrames(tester);
  final pill = find.byKey(const ValueKey('composer-model'));
  expect(
    find.descendant(of: pill, matching: find.byIcon(AppIcons.team)),
    id == parentId && host.enabled ? findsOneWidget : findsNothing,
  );
  await tester.tap(pill);
  await pumpFrames(tester);
}

Future<void> _toggle(WidgetTester tester) async {
  await tester.tap(find.byKey(teamRow));
  await pumpFrames(tester);
  await tester.tap(find.byKey(teamSwitch));
  await pumpFrames(tester);
}

void main() {
  testWidgets('the native team pane saves the root first and then the default', (tester) async {
    final host = _Host();
    await _open(tester, host);
    expect(find.byType(FakeIsland), findsNothing);
    expect(host.changes, isEmpty);
    await _toggle(tester);
    expect(host.changes, [
      {'agentId': parentId, 'enabled': true},
    ]);
    expect(host.namespaces['agent-team']!.user, {'defaultEnabled': true});
  });

  testWidgets('disabling after a model was used needs confirmation and cancel writes nothing', (tester) async {
    final host = _Host(enabled: true, used: true);
    await _open(tester, host);
    expect(find.byIcon(AppIcons.team), findsWidgets);
    await _toggle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('取消'));
    await pumpFrames(tester);
    expect(host.changes, isEmpty);
    await tester.tap(find.byKey(teamSwitch));
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(FilledButton, '关闭团队模式'));
    await pumpFrames(tester);
    expect(host.changes, [
      {'agentId': parentId, 'enabled': false},
    ]);
  });

  testWidgets('changing sessions while the warning is open cancels the write', (tester) async {
    final host = _Host(enabled: true, used: true);
    await _open(tester, host);
    await _toggle(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(AlertDialog)), listen: false);
    container.read(currentSessionProvider.notifier).select(null);
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(FilledButton, '关闭团队模式'));
    await pumpFrames(tester);
    expect(host.changes, isEmpty);
    expect(find.byKey(teamSwitch), findsNothing);
  });

  testWidgets('missing projection cannot trigger a write', (tester) async {
    final host = _Host(modelProjection: false);
    await _open(tester, host);
    await tester.tap(find.byKey(teamRow));
    await pumpFrames(tester);
    expect(tester.widget<SwitchListTile>(find.byKey(teamSwitch)).onChanged, isNull);
    expect(host.changes, isEmpty);
  });

  testWidgets('default write failure leaves the accepted session choice in place', (tester) async {
    final host = _Host()..writable = false;
    await _open(tester, host);
    await _toggle(tester);
    expect(host.changes, hasLength(1));
    expect(host.enabled, isTrue);
    expect(find.textContaining('无法确认新对话'), findsOneWidget);
  });

  for (final id in [null, reviewerId]) {
    testWidgets('no team setting for new or child conversation ($id)', (tester) async {
      await _open(tester, _Host(enabled: true), id: id);
      expect(find.byKey(teamRow), findsNothing);
    });
  }

  testWidgets('a plugin entry opens one session-bound island, its pane has no duplicate link', (tester) async {
    final inventory = seatInventory(
      occupancy: {
        Slots.modelOptions: [occupant(Slots.modelOptions, probe, 'open', label: '分组')],
        Slots.modelPane: [occupant(Slots.modelPane, probe, 'level')],
      },
    );
    expect(pluginWebPlaces(inventory, probe), isEmpty);
    await _open(tester, _Host(), inventory: inventory);
    expect(find.byType(FakeIsland), findsNothing);
    await tester.tap(find.text('分组'));
    await pumpFrames(tester);
    final spec = tester.widget<FakeIsland>(find.byType(FakeIsland)).spec;
    expect((spec.slot, spec.cell, spec.package, spec.sessionId), (Slots.modelOptions, 'open', probe, parentId));
  });

  test('shadowed options stay hidden, pane-only packages keep the Web fallback', () {
    final bridge = BridgeInventory.fromJson({
      'bootRev': 'test',
      'slots': {
        Slots.modelOptions: [
          {'package': probe, 'cell': 'open', 'active': false},
        ],
        Slots.modelPane: [
          {'package': probe, 'cell': 'level', 'active': true},
        ],
      },
      'packages': [
        {'name': probe, 'hasClient': true},
      ],
    });
    final inventory = SeatInventory.from(
      ClientInventory.combine(bundles: [probeBundle], bridge: bridge),
      webReachable: true,
    );
    expect(inventory.occupantsFor(Slots.modelOptions), isEmpty);
    expect(pluginWebPlaces(inventory, probe), [WebPlace.besideComposer]);
  });
}
