import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/model_channels_state.dart';
import 'package:dsh_app/state/terminal_state.dart';
import 'package:dsh_app/ui/remote/agent_command_actions.dart';
import 'package:dsh_app/ui/remote/agent_settings_page.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import '../terminal/support.dart';

Future<FakeTerminalBackend> openSettings(WidgetTester tester, String id, String hint, {bool stale = false}) async {
  usePhoneSurface(tester);
  final terminal = FakeTerminalBackend();
  final snapshot = AgentBackendsSnapshot.fromJson({
    'backends': [
      {
        'id': id,
        'label': id,
        'kind': 'acp',
        'installed': false,
        'stale': stale,
        'status': 'not-installed',
        'hint': hint,
      },
    ],
  });
  await tester.pumpWidget(
    goldenApp(
      brightness: Brightness.light,
      home: AgentSettingsPage(backendId: id),
      overrides: [
        agentBackendsProvider.overrideWith((ref) async => snapshot),
        modelChannelsProvider.overrideWith((ref) async => null),
        hostTerminalsProvider.overrideWith((ref) async => true),
        ...terminalOverrides(terminal),
      ],
    ),
  );
  await tester.pumpAndSettle();
  return terminal;
}

void main() {
  setUp(() {
    AppLocale.use(AppLocale.zhCN);
    SharedPreferences.setMockInitialValues({});
  });

  final run = find.text(lookupL10n(AppLocale.zhCN).terminalRunThere);
  for (final (id, hint, command, stale) in [
    ('acp:gemini', 'Install Gemini CLI: npm i -g @google/gemini-cli', 'npm i -g @google/gemini-cli', false),
    ('acp:qwen', 'Install Qwen Code: npm i -g @qwen-code/qwen-code', 'npm i -g @qwen-code/qwen-code', false),
    ('acp:opencode', 'Install OpenCode: npm i -g opencode-ai', 'npm i -g opencode-ai', false),
    ('acp:dsh', 'Install DSH: npm i -g @deepseek-ai/dsh', 'npm i -g @deepseek-ai/dsh', false),
    ('acp:gemini', '版本较旧。按主机说明更新后，再刷新列表。', 'npm i -g @google/gemini-cli', true),
  ]) {
    testWidgets('$id (stale=$stale): Run in terminal prefills only the install command without Enter', (tester) async {
      final terminal = await openSettings(tester, id, hint, stale: stale);
      await tester.ensureVisible(run);
      await tester.tap(run);
      await tester.pumpAndSettle();
      await settleTerminal(tester);
      expect(terminal.attaches.single.written, command);
    });
  }

  testWidgets('copy uses the same clean command without opening a terminal', (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final terminal = await openSettings(tester, 'acp:gemini', 'Install Gemini CLI: npm i -g @google/gemini-cli');
    final copy = find.byIcon(AppIcons.copy).first;
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pump();
    expect(clipboard, 'npm i -g @google/gemini-cli');
    expect(terminal.attaches, isEmpty);
  });

  testWidgets('a dedicated sign-in command is still prefilled unchanged without Enter', (tester) async {
    usePhoneSurface(tester);
    final terminal = FakeTerminalBackend();
    const command = 'example auth login --profile home';
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const Scaffold(body: AgentCommandActions.signIn(command: command)),
        overrides: [hostTerminalsProvider.overrideWith((ref) async => true), ...terminalOverrides(terminal)],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(run);
    await tester.pumpAndSettle();
    await settleTerminal(tester);
    expect(terminal.attaches.single.written, command);
  });

  testWidgets('an unknown backend keeps its instructions, without offering them as terminal input', (tester) async {
    const hint = 'To install this tool, follow the instructions from your administrator.';
    final terminal = await openSettings(tester, 'acp:custom-example', hint);
    expect(find.text(hint), findsOneWidget);
    expect(run, findsNothing);
    expect(terminal.attaches, isEmpty);
  });
}
