import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

void main() {
  late FakeDsh host;
  late DshClient client;

  setUp(() async {
    host = await FakeDsh.start();
    client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token);
  });
  tearDown(() async {
    await client.close();
    await host.close();
  });
  Map<String, Object?> ok(Object? value) => {'ok': true, 'value': value};

  test('0.4 preset lookup is agent-scoped and translation preserves the new llm provider', () async {
    host.handlers['agentPresets/label'] = (args) {
      expect(args, {'agentId': 's'});
      return ok({'id': 'custom', 'name': 'Review'});
    };
    expect((await client.agentPresetLabel('s'))?.name, 'Review');
    host.handlers['cotTranslation/limits'] = (_) => ok({
      'maxTextChars': 8000,
      'preferences': {'targetLanguage': 'auto', 'provider': 'llm'},
      'availableProviders': ['google', 'bing', 'llm'],
    });
    host.handlers['cotTranslation/translate'] = (args) {
      expect(args['request'], {'provider': 'llm', 'text': 'Hello', 'targetLanguage': 'zh', 'sessionId': 's'});
      return ok('你好');
    };
    final limits = await client.cotTranslationLimits();
    expect(limits.usable, isTrue);
    expect(
      await client.translateReasoning(
        'Hello',
        targetLanguage: limits.targetFor('zh'),
        provider: limits.provider,
        sessionId: 's',
      ),
      '你好',
    );
  });

  test('follow and revisit share the same checkout and waiting state', () async {
    const snapshot = {
      'directory': '/repo',
      'checkout': {
        'state': 'ready',
        'checkout': {'branch': 'main', 'commit': 'abc'},
      },
      'worktree': {
        'editable': true,
        'blocker': null,
        'request': {'from': 'refs/remotes/origin/main', 'name': 'feature/a'},
        'failure': {'phase': 'fetch', 'message': 'offline', 'exists': false},
        'waiting': 'creation',
      },
    };
    host.onOpen = (socket, id, endpoint, payload) {
      if (endpoint != 'worktreeUi/follow') return;
      expect(payload['args'], {'sessionId': 's'});
      socket.item(id, snapshot);
    };
    host.handlers['worktreeUi/revisit'] = (args) {
      expect(args, {'sessionId': 's'});
      return ok(snapshot);
    };
    final state = await client.watchWorktree('s').first;
    expect(state.waiting && state.fetchFailed && state.requested, isTrue);
    expect(state.name, 'feature/a');
    expect((await client.revisitWorktree('s'))?.currentBranch, 'main');
    expect(
      WorktreeSnapshot.fromJson({
        'worktree': {'editable': true, 'blocker': 'read-only'},
        'checkout': snapshot['checkout'],
      }).editable,
      isFalse,
    );
  });

  test('worktree refs, explicit nulls, retry policy and archive revision use the 0.4 wire shape', () async {
    host.handlers['worktreeUi/worktreeBases'] = (args) {
      expect(args, {'sessionId': 's', 'query': 'main'});
      return ok({
        'current': {'ref': 'refs/heads/main', 'name': 'main'},
        'defaults': [
          {'remote': 'origin', 'ref': 'refs/remotes/origin/main', 'name': 'origin/main'},
        ],
        'remotes': [
          {
            'name': 'other',
            'branches': [
              {'ref': 'refs/remotes/other/main', 'name': 'other/main'},
            ],
          },
        ],
      });
    };
    final bases = await client.worktreeBases('s', query: 'main');
    expect(bases.map((e) => e.name), ['main', 'origin/main', 'other/main']);
    for (final action in [
      'requestWorktree',
      'cancelWorktree',
      'retryWorktree',
      'stopCreation',
      'restoreWorktree',
      'continueInProject',
    ]) {
      host.handlers['worktreeUi/$action'] = (_) => ok(null);
    }
    await client.requestWorktree('s');
    await client.requestWorktree('s', from: bases.last.ref, name: 'feature/ui');
    await client.stopWorktreeCreation('s');
    await client.retryWorktree('s', fetch: false);
    await client.cancelWorktree('s');
    await client.restoreWorktree('s');
    await client.continueInProject('s');
    host.handlers['worktreeUi/worktreeCleanup'] = (args) =>
        ok({'revision': 7, 'status': args['revision'] == null ? 'scheduled' : 'retained'});
    final scheduled = await client.worktreeCleanup('s');
    expect((await client.worktreeCleanup('s', revision: scheduled!.revision))?.status, 'retained');
    expect(host.rpcCalls.skip(1).map((e) => (e['payload'] as Map)['args']), [
      {'sessionId': 's', 'from': null, 'name': null},
      {'sessionId': 's', 'from': 'refs/remotes/other/main', 'name': 'feature/ui'},
      {'sessionId': 's'},
      {'sessionId': 's', 'fetch': false},
      {'sessionId': 's'},
      {'sessionId': 's'},
      {'sessionId': 's'},
      {'sessionId': 's', 'revision': null},
      {'sessionId': 's', 'revision': 7},
    ]);
  });
}
