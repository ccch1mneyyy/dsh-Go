import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/features_state.dart';
import 'package:dsh_app/state/session_detail_state.dart';
import 'package:dsh_app/ui/common/list_page_row.dart';
import 'package:dsh_app/ui/session/conversation_overview.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/composer_fakes.dart';
import '../chat/support/harness.dart';

class _Panels extends SessionPanelsController {
  _Panels(super.sessionId, this.initial);
  final SessionPanels initial;

  @override
  SessionPanels build() => initial;

  void publish(SessionPanels next) => state = next;
}

void main() {
  setUpAll(loadTestFonts);
  const offered = SessionPanels(agentPresetSelectable: true);
  const locked = SessionPanels(agentPreset: 'custom');
  final presetRow = find.byKey(const ValueKey('overview-preset'));

  test('both projections must agree that an already started session still has a choice', () {
    for (final blank in [null, true, false]) {
      for (final selectable in [null, true, false]) {
        final panels = SessionPanels.fromProjections({
          if (blank != null) 'sessionListMetadata': {'blank': blank},
          'agentPresetSelectable': ?selectable,
          'agentPreset': 'custom',
        });
        expect(panels.agentPreset, 'custom');
        expect(panels.agentPresetSelectable, blank == false && selectable == true);
      }
    }
  });

  Future<(FakeRpcCarrier, _Panels)> open(WidgetTester tester, SessionPanels initial, {bool running = false}) async {
    final host = FakeRpcCarrier({
      'agentPresets/composed': (_) => 'custom',
      'agentPresets/select': (args) => args['agentPreset'],
    });
    final client = DshClient.withCarrier(host);
    addTearDown(client.close);
    late _Panels panels;
    final harness = ChatHarness(
      session: 's',
      states: {'s': ChatState(loading: false, running: running)},
      newChatCatalogs: true,
      extra: [
        sessionPanelsProvider.overrideWith2((id) => panels = _Panels(id, initial)),
        agentPresetsProvider.overrideWith(
          (ref) async => const [
            AgentPresetInfo(id: 'custom', name: 'Composed'),
            AgentPresetInfo(id: 'review', name: 'Review'),
            AgentPresetInfo(id: 'dsh-go-diagnostics', name: 'Internal'),
          ],
        ),
        permissionStateProvider.overrideWith((ref, sessionId) async => null),
      ],
    );
    await tester.pumpWidget(
      testApp(
        const Scaffold(body: ConversationOverview(sessionId: 's')),
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: client, isLocal: true))),
          ...harness.overrides.skip(1),
        ],
      ),
    );
    await pumpFrames(tester);
    return (host, panels);
  }

  for (final lock in [false, true]) {
    testWidgets('a started session selects its own preset unless a turn locked it during the pick (lock=$lock)', (
      tester,
    ) async {
      final (host, panels) = await open(tester, offered);
      expect(host.argsOf('agentPresets/composed'), [
        {'agentId': 's'},
      ]);
      expect(find.text('Composed'), findsOneWidget);
      await tester.ensureVisible(presetRow);
      await tester.tap(presetRow);
      await pumpFrames(tester);
      expect(find.text('Internal'), findsNothing);
      if (lock) {
        panels.publish(locked);
        await tester.pump();
      }
      await tester.tap(find.text('Review'));
      await pumpFrames(tester);
      expect(host.argsOf('agentPresets/select'), [
        if (!lock) {'agentId': 's', 'agentPreset': 'review'},
      ]);
      if (!lock) {
        panels.publish(const SessionPanels(agentPreset: 'review', agentPresetSelectable: true));
        await tester.pump();
        expect(find.text('Review'), findsOneWidget);
      }
    });
  }

  for (final running in [false, true]) {
    testWidgets('a recorded preset is read-only on an old Host or during a running turn (running=$running)', (
      tester,
    ) async {
      final (host, _) = await open(
        tester,
        SessionPanels(agentPreset: 'custom', agentPresetSelectable: running),
        running: running,
      );
      expect(tester.widget<ListPageRow>(presetRow).onTap, isNull);
      expect(host.argsOf('agentPresets/composed'), isEmpty);
    });
  }
}
