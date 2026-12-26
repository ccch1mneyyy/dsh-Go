import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/plugins_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/worktree_state.dart';
import 'package:dsh_app/ui/chat/dock/worktree.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../plugins/seats/support.dart' show FixedInstalled;
import '../plugins/support/fake_plugin_host.dart';
import 'support/harness.dart';

void main() {
  const forge = PluginBundle(
    name: '@deepseek-ai/dsh-experimental-forge-bundle',
    enabled: true,
    rows: [PluginBundleRow(rowId: 'worktree-ui', moduleName: '@deepseek-ai/dsh-client-ui-worktree')],
  );

  Future<FakePluginCarrier> open(WidgetTester tester, Map<String, Object?> tree) async {
    usePhoneView(tester);
    final host = FakePluginCarrier();
    final client = DshClient.withCarrier(host);
    addTearDown(client.close);
    host.handlers['worktreeUi/worktreeBases'] = (_) => {
      'local': [
        {'ref': 'refs/heads/dev', 'name': 'dev'},
      ],
    };
    for (final op in [
      'revisit',
      'requestWorktree',
      'restoreWorktree',
      'continueInProject',
      'cancelWorktree',
      'stopCreation',
      'retryWorktree',
    ]) {
      host.handlers['worktreeUi/$op'] = (_) => null;
    }
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () => showWorktreeSheet(context, 's'), child: const Text('open')),
          ),
        ),
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(fakeHost(client))),
          installedPluginsProvider.overrideWith(() => FixedInstalled([forge])),
          currentSessionProvider.overrideWith(() => FixedSession('s')),
          sessionWorktreeProvider.overrideWith(
            (ref, id) => Stream.value(
              WorktreeSnapshot.fromJson({
                'directory': '/repo',
                'checkout': {
                  'state': 'ready',
                  'checkout': {'branch': 'main'},
                },
                'worktree': tree,
              }),
            ),
          ),
        ],
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.text('open'));
    await pumpFrames(tester);
    return host;
  }

  testWidgets('creates only on explicit confirmation with full base ref and entered name', (tester) async {
    final host = await open(tester, {'editable': true});
    expect(host.argsOf('worktreeUi/requestWorktree'), isEmpty);
    await tester.tap(find.text('HEAD · main').first);
    await pumpFrames(tester);
    await tester.enterText(find.byType(TextField).first, 'dev');
    await tester.pump(const Duration(milliseconds: 250));
    await pumpFrames(tester);
    expect(host.argsOf('worktreeUi/worktreeBases').last, {'sessionId': 's', 'query': 'dev'});
    await tester.tap(find.text('dev').last);
    await pumpFrames(tester);
    await tester.enterText(find.byType(TextField), 'feature/task');
    await tester.tap(find.text('在工作树中开始'));
    await pumpFrames(tester);
    expect(host.argsOf('worktreeUi/requestWorktree'), [
      {'sessionId': 's', 'from': 'refs/heads/dev', 'name': 'feature/task'},
    ]);
  });

  testWidgets('waiting fetch can be retried with the fetched ref without cancelling the message', (tester) async {
    final host = await open(tester, {
      'waiting': 'creation',
      'failure': {'phase': 'fetch', 'message': 'offline'},
    });
    await tester.tap(find.text('使用已获取的分支'));
    await pumpFrames(tester);
    expect(host.argsOf('worktreeUi/retryWorktree'), [
      {'sessionId': 's', 'fetch': false},
    ]);
    expect(host.argsOf('worktreeUi/cancelWorktree'), isEmpty);
  });

  testWidgets('missing worktree offers restore and leave, changing sessions disables both', (tester) async {
    final host = await open(tester, {
      'missing': {'branchExists': true},
      'created': {'branch': 'dev', 'path': '/repo/dev'},
    });
    expect(find.text('恢复工作树'), findsOneWidget);
    expect(find.text('回到原项目继续'), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(find.byType(WorktreeSheet)), listen: false);
    container.read(currentSessionProvider.notifier).select(null);
    await pumpFrames(tester);
    expect(find.text('恢复工作树'), findsNothing);
    expect(host.argsOf('worktreeUi/restoreWorktree'), isEmpty);
  });

  testWidgets('a created checkout retains its origin but cannot be cancelled', (tester) async {
    final host = await open(tester, {
      'editable': false,
      'request': {'from': 'refs/heads/main', 'name': 'feature/test'},
      'created': {'branch': 'feature/test', 'path': '/repo/feature'},
    });
    expect(find.text('/repo/feature'), findsOneWidget);
    expect(find.text('下一轮使用工作树'), findsNothing);
    expect(find.textContaining('取消工作树请求'), findsNothing);
    expect(host.argsOf('worktreeUi/cancelWorktree'), isEmpty);
  });

  testWidgets('blocked worktree stays read-only', (tester) async {
    final host = await open(tester, {'editable': true, 'blocker': 'outside-writable-root'});
    expect(find.text('当前权限不允许在这里创建工作树'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(host.argsOf('worktreeUi/requestWorktree'), isEmpty);
  });
}
