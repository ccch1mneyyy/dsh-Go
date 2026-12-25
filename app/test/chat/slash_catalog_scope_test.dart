import 'dart:async';

import 'package:dsh_app/state/commands_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/usage_state.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/slash_palette.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../plugins/support/fake_plugin_host.dart';
import 'support/harness.dart';

class _CommandClient extends DshClient {
  _CommandClient(super.carrier) : super.withCarrier();
  final changes = StreamController<HostEvent>.broadcast();

  @override
  Stream<HostEvent> get hostEvents => changes.stream;
}

void main() {
  setUpAll(loadTestFonts);
  testWidgets('a full ordinary chat keeps its own /compact after another preset and a failed catalog refresh', (
    tester,
  ) async {
    usePhoneView(tester);
    final carrier = FakePluginCarrier(), client = _CommandClient(carrier);
    addTearDown(() async {
      await client.changes.close();
      await client.close();
    });
    var busy = false;
    carrier.handlers['commands/list'] = (args) {
      if (args['agentId'] == 'other') {
        return [
          {'name': 'other-preset'},
        ];
      }
      if (busy) throw DshRemoteException('TIMEOUT', 'fixture read timeout');
      return [
        {'name': 'compact', 'definitionId': '@deepseek-ai/dsh-command-compact'},
      ];
    };
    final harness = ChatHarness(
      session: 'long',
      usage: const {'long': SessionUsage(pressureTokens: 100, contextWindow: 100)},
    );
    await tester.pumpWidget(
      testApp(
        const ChatScreen(),
        overrides: [
          for (final override in harness.overrides)
            if (override.origin != hostCommandsProvider && override.origin != activeConnectionProvider) override,
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: client, isLocal: true))),
        ],
      ),
    );
    await pumpFrames(tester, 6);
    final scope = ProviderScope.containerOf(tester.element(find.byType(ChatScreen)));
    final field = find.byType(TextField).last;
    await tester.enterText(field, '/com');
    await pumpFrames(tester, 3);
    List<String> matches() => (tester.widget<SlashPalette>(find.byType(SlashPalette)).content as PaletteMatches)
        .commands
        .map((c) => c.name)
        .toList();
    expect(matches(), contains('compact'), reason: 'reaching the token limit is not itself a capability change');
    final other = hostCommandsProvider('other');
    final lease = scope.listen(other, (_, _) {});
    await pumpFrames(tester, 3);
    expect(scope.read(other).requireValue.single.name, 'other-preset');
    lease.close();
    await pumpFrames(tester, 2);
    busy = true;
    client.changes.add(const UnknownHostEvent('commands/change', {}));
    await pumpFrames(tester, 5);
    expect(matches(), contains('compact'));
    await tester.enterText(field, '/compact');
    await pumpFrames(tester, 2);
    await tester.tap(find.byIcon(AppIcons.send));
    await pumpFrames(tester, 4);
    expect(harness.controllers['long']!.commandLines, ['/compact']);
    expect(harness.controllers['long']!.sent, isEmpty);
  });
}
