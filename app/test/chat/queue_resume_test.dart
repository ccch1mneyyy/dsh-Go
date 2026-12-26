import 'dart:io';

import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/session_sync_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> scenario(Future<void> Function(SyncHarness) run) => HttpOverrides.runWithHttpOverrides(() async {
    final h = await SyncHarness.start();
    h.host.indexHtml =
        '<script>globalThis["__DSH_BOOT__"] = {"rev":"r","entries":[],"release":{"version":"0.4.0-rc.1"}}</script>';
    h.host.handlers['session/resumeQueue'] = (args) {
      expect(args, {
        'request': {'sessionId': 'S'},
      });
      return {
        'ok': true,
        'value': {'accepted': true},
      };
    };
    try {
      await run(h);
    } finally {
      await h.close();
    }
  }, RealSyncHttp());

  void finish(SyncHarness h) {
    final follow = h.follows.last;
    follow.socket.item(follow.id, syncEvent('turn/end', 1, 1));
  }

  test(
    'stopping preserves the queue until the user explicitly resumes it',
    () => scenario((h) async {
      final waiting = h.state.pending.single;
      expect(await h.chat.cancel(), isEmpty);
      expect(h.methods, ['session/cancel']);
      finish(h);
      await waitSync(() => !h.state.running, 'end');
      expect(h.state.pending.single.requestId, waiting.requestId);
      expect(await h.chat.sendNow(waiting), isEmpty);
      expect(h.methods, ['session/cancel', 'session/resumeQueue']);
    }),
  );

  test(
    'send now does not remove or reissue queued input while the interrupted turn settles',
    () => scenario((h) async {
      final result = h.chat.sendNow(h.state.pending.single);
      await waitSync(() => h.methods.contains('session/cancel'), 'cancel');
      expect(h.methods, ['session/cancel']);
      finish(h);
      expect(await result, isEmpty);
      expect(h.methods, ['session/cancel', 'session/resumeQueue']);
    }),
  );

  test(
    'an unavailable resume operation cannot drop the queue or fall back to resending',
    () => scenario((h) async {
      finish(h);
      await waitSync(() => !h.state.running, 'end');
      h.host.handlers['session/resumeQueue'] = (_) => {
        'ok': false,
        'error': {'code': 'session/agent-busy', 'message': 'busy'},
      };
      final waiting = h.state.pending.single;
      expect(await h.chat.sendNow(waiting), isEmpty);
      expect(h.state.error, isNotNull);
      expect(h.state.pending.single.requestId, waiting.requestId);
      expect(h.methods, ['session/resumeQueue']);
    }),
  );

  testWidgets('empty composer resumes without a prompt, text still sends normally', (tester) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    final actions = <String>[];
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Composer(
            controller: text,
            connected: true,
            running: false,
            onSend: () => actions.add('send'),
            onStop: () => actions.add('stop'),
            onResumeQueue: () => actions.add('resume'),
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(AppIcons.play));
    expect(actions, ['resume']);
    text.text = 'hello';
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.send));
    expect(actions, ['resume', 'send']);
  });
}
