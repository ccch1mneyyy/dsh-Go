import 'dart:async';
import 'dart:io';

import 'package:dsh_app/pets/pet_signals.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/features_state.dart' show skillsProvider;
import 'package:dsh_app/state/plugins_state.dart' show pluginHostProvider;
import 'package:dsh_app/state/notify_state.dart' show appForegroundProvider;
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'session_sync_draft_test.dart' as screen;
import 'support/harness.dart';
import 'support/session_sync_host.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('the phone send button recovers a muted native conversation in place', (tester) async {
    usePhoneView(tester);
    mockClipboard(tester);
    final ui = ChatHarness(session: 'S');
    late SyncHarness h;
    await tester.runAsync(
      () => HttpOverrides.runWithHttpOverrides(() async {
        h = await SyncHarness.start(
          initialSnapshot: false,
          wrapTransport: _DrainTestReads.new,
          overrides: [
            // No installed-plugin catalogue is used by this chat fixture.
            pluginHostProvider.overrideWithValue(null),
            skillsProvider.overrideWith((ref, sessionId) async => const []),
            petScopedStateProvider.overrideWith((ref, scope) => const PetState()),
            for (final o in ui.overrides)
              if (o.origin != activeConnectionProvider && o.origin != chatProvider) o,
          ],
        );
      }, RealSyncHttp()),
    );
    final records = <Map<String, Object?>>[];
    var writes = 0;
    Map<String, Object?> event(int seq, String kind, Map<String, Object?> data) => {
      'type': 'event',
      'event': {'seq': seq, 'time': 1792700000000 + seq, 'type': kind, 'data': data},
    };
    Map<String, Object?> proj() => {
      'asOfSeq': records.length - 1,
      'values': {
        'inbox': {'next-turn': <Object?>[], 'next-step': <Object?>[]},
      },
    };
    Map<String, Object?> snap() => {
      ...syncSnapshot(1),
      'cursor': records.length - 1,
      'records': records,
      'projections': proj(),
    };
    try {
      final old = h.follows.single;
      final orig = h.host.onOpen!;
      h.host.onOpen = (socket, id, endpoint, payload) {
        orig(socket, id, endpoint, payload);
        if (endpoint == 'session/follow') socket.item(id, snap());
      };
      h.host.handlers['settings/describe'] = (_) => {
        'ok': true,
        'value': {'namespaces': <Object?>[]},
      };
      h.host.handlers['pluginManager/listBundles'] = (_) => {'ok': true, 'value': <Object?>[]};
      h.host.handlers['session/projections'] = (_) => {'ok': true, 'value': proj()};
      h.host.handlers['session/page'] = (_) => {
        'ok': true,
        'value': {'records': records, 'hasMore': false},
      };
      h.host.handlers['session/prompt'] = (args) {
        ++writes;
        final req = args['request']! as Map;
        records.addAll([
          event(0, 'turn/start', {'turn': 1}),
          event(1, 'user/message', {
            'id': 'u',
            'role': 'user',
            'source': {'kind': 'user', 'rpcId': req['requestId']},
            'content': req['content'],
          }),
          event(2, 'assistant/message', {
            'turn': 1,
            'step': 1,
            'message': {
              'id': 'a',
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': '原生回复已恢复'},
              ],
              'source': {'kind': 'model'},
            },
          }),
          event(3, 'turn/end', {
            'turn': 1,
            'reason': {'kind': 'completed'},
          }),
        ]);
        return {'ok': true}; // The original logical stream stays silent.
      };
      await tester.runAsync(() async {
        old.socket.item(old.id, snap());
      });
      await screen.settleIo(tester, () => h.state.controlReady);
      await screen.mount(tester, h);
      await pumpFrames(tester);
      for (final lifecycle in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
      }
      h.container.read(appForegroundProvider.notifier).set(false); // Set by ChatAlertHost in the full app.
      // The logical follow is explicitly held by the host. Do not jump a
      // virtual two minutes while real, unrelated HTTP reads are in flight:
      // that would expire their request deadlines before a real packet arrives.
      await tester.pump();
      for (final lifecycle in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(lifecycle);
      }
      h.container.read(appForegroundProvider.notifier).set(true);
      await pumpFrames(tester);
      await tester.enterText(find.byType(TextField), '来自手机的消息');
      await tester.pump();
      await tester.tap(find.byIcon(AppIcons.send));
      await screen.settleIo(tester, () => writes == 1 && h.state.pending.isNotEmpty);
      expect(find.text('原生回复已恢复', findRichText: true), findsNothing);
      // Keep virtual UI time and real socket time moving together; neither
      // an artificially early timeout nor a missing socket turn is a fix.
      final end = DateTime.now().add(const Duration(seconds: 12));
      while (h.state.pending.isNotEmpty && DateTime.now().isBefore(end)) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await pumpFrames(tester);
      expect(h.state.pending, isEmpty);
      expect(find.text('原生回复已恢复', findRichText: true), findsOneWidget);
      expect(writes, 1);
      expect(h.host.sockets, hasLength(1));
      expect(h.follows, hasLength(2));
      expect(tester.takeException(), isNull);
    } finally {
      await screen.disposeHarness(tester, h);
    }
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
}

// ChatScreen may also read a host setting/catalogue without blocking the
// send button. Keep the real carrier, but never destroy it mid-request when
// unmounting this widget. The original call still returns its value/error.
class _DrainTestReads extends DshCarrier {
  _DrainTestReads(this.inner);
  final DshCarrier inner;
  final _pending = <Completer<void>>{};
  @override
  String get kind => inner.kind;
  @override
  DshTracer? get tracer => inner.tracer;
  @override
  Future<DshMuxLink> openLink(MuxOptions options) => inner.openLink(options);
  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    final settled = Completer<void>();
    _pending.add(settled);
    try {
      return await inner.call(endpoint, args, timeout: timeout);
    } finally {
      _pending.remove(settled);
      settled.complete();
    }
  }

  @override
  Future<void> close() async {
    try {
      while (_pending.isNotEmpty) {
        await Future.wait(_pending.map((p) => p.future).toList()).timeout(const Duration(seconds: 5));
      }
    } finally {
      await inner.close();
    }
  }
}
