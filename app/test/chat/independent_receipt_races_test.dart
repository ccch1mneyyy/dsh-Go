import 'dart:async';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/session_sync_host.dart';

// Accelerate only receipt-check grace/backoff. Real HTTP, RPC, WebSocket and
// controller ownership remain unchanged.
Future<T> _fastWatch<T>(Future<T> Function() body) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) => parent.createTimer(
      zone,
      duration == const Duration(seconds: 5)
          ? const Duration(milliseconds: 120)
          : [15, 45, 60].contains(duration.inSeconds) &&
                duration.inMilliseconds % 1000 == 0
          ? const Duration(milliseconds: 250)
          : duration,
      callback,
    ),
  ),
);

Map<String, Object?> _echo(String id, int seq) => {
  'type': 'event',
  'event': {
    'seq': seq,
    'type': 'user/message',
    'time': 1792700000000 + seq,
    'data': {
      ...syncItem('durable-A'),
      'source': {'kind': 'user', 'rpcId': id},
    },
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final failingEndpoint in ['session/projections', 'session/page']) {
    test(
      'silent follow repair retries transient gateway/timeout in $failingEndpoint',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final h = await SyncHarness.start(initialSnapshot: false);
          final old = h.follows.single;
          final records = <Map<String, Object?>>[];
          final didFail = Completer<void>();
          String? requestId;
          int transient = 0;
          int accepts = 0;
          Map<String, Object?> projection() => {
            'asOfSeq': records.length - 1,
            'values': {
              'inbox': {'next-turn': <Object?>[], 'next-step': <Object?>[]},
            },
          };
          Map<String, Object?> snapshot() => {
            ...syncSnapshot(1),
            'cursor': records.length - 1,
            'records': records,
            'projections': projection(),
          };
          Map<String, Object?> result(String endpoint, Object value) {
            if (requestId != null &&
                endpoint == failingEndpoint &&
                transient == 0) {
              transient++;
              didFail.complete();
              return {
                'ok': false,
                'error': {
                  'code': 'gateway/timeout',
                  'message': 'synthetic transient',
                  'details': {},
                },
              };
            }
            return {'ok': true, 'value': value};
          }

          try {
            final original = h.host.onOpen!;
            h.host.onOpen = (socket, id, endpoint, payload) {
              original(socket, id, endpoint, payload);
              if (endpoint == 'session/follow') socket.item(id, snapshot());
            };
            h.host.handlers['session/projections'] = (_) =>
                result('session/projections', projection());
            h.host.handlers['session/page'] = (_) =>
                result('session/page', {'records': records, 'hasMore': false});
            h.host.handlers['session/prompt'] = (args) {
              requestId = (args['request']! as Map)['requestId']! as String;
              accepts++;
              records.addAll([
                syncEvent('turn/start', 0, 1),
                _echo(requestId!, 1),
              ]);
              return {'ok': true};
            };
            old.socket.item(old.id, snapshot());
            await waitSync(() => h.state.controlReady, 'old baseline');
            final generation = h.client.mux.generation;
            expect(await _fastWatch(() => h.chat.send('A')), isTrue);
            await didFail.future.timeout(const Duration(seconds: 4));
            await waitSync(
              () => h.follows.length == 2 && h.state.pending.isEmpty,
              'transient read has recovered',
            );
            expect(accepts, 1, reason: 'read repair cannot re-send A');
            expect(h.client.mux.generation, same(generation));
            expect(
              h.chat.events.whereType<UserMessageEvent>().single.requestId,
              requestId,
            );
          } finally {
            await h.close();
          }
        }, RealSyncHttp());
      },
    );
  }

  test('receipt repair must not retire a successful queued withdrawal before the composer gets its draft', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final hold = ReplyHold();
      final h = await SyncHarness.start(initialSnapshot: false, hold: hold);
      final old = h.follows.single;
      final records = <Map<String, Object?>>[syncEvent('turn/start', 0, 1)];
      bool queuePresent = true;
      int accepted = 0, removed = 0;
      String? requestId;
      Map<String, Object?> projection() => {
        'asOfSeq': records.length - 1,
        'values': {
          'inbox': {
            'next-turn': [if (queuePresent) syncItem('queue-run-1')],
            'next-step': <Object?>[],
          },
        },
      };
      Map<String, Object?> snapshot() => {
        ...syncSnapshot(1),
        'cursor': records.length - 1,
        'records': records,
        'projections': projection(),
      };
      try {
        final original = h.host.onOpen!;
        h.host.onOpen = (socket, id, endpoint, payload) {
          original(socket, id, endpoint, payload);
          if (endpoint == 'session/follow') socket.item(id, snapshot());
        };
        h.host.handlers['session/projections'] = (_) => {
          'ok': true,
          'value': projection(),
        };
        h.host.handlers['session/page'] = (_) => {
          'ok': true,
          'value': {'records': records, 'hasMore': false},
        };
        h.host.handlers['session/prompt'] = (args) {
          requestId = (args['request']! as Map)['requestId']! as String;
          accepted++;
          records.add(_echo(requestId!, 1));
          return {'ok': true};
        };
        h.host.handlers['session/updateQueue'] = (_) {
          queuePresent = false;
          removed++;
          return {'ok': true};
        };
        old.socket.item(old.id, snapshot());
        await waitSync(() => h.state.controlReady, 'old baseline with queue B');
        final queued = h.state.pending.singleWhere(
          (p) => p.inboxId == 'queue-run-1',
        );
        expect(await _fastWatch(() => h.chat.send('A')), isTrue);
        hold.arm('session/updateQueue');
        final withdrawal = h.chat.withdrawQueued(queued);
        await hold.received!.future.timeout(const Duration(seconds: 4));
        expect(
          queuePresent,
          isFalse,
          reason: 'Host already removed B, only its reply is delayed',
        );
        // The ordinary repair grace has elapsed while the real updateQueue
        // acknowledgement is held. A fresh automatic follow cannot retire
        // the user action which returns B to the composer.
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(
          h.follows,
          hasLength(1),
          reason: 'automatic repair must wait for withdraw acknowledgment',
        );
        hold.finish();
        expect(
          await withdrawal,
          isTrue,
          reason: 'ChatScreen._withdraw restores B only when this returns true',
        );
        await waitSync(
          () => h.follows.length == 2 && h.state.pending.isEmpty,
          'A recovered after B returns',
        );
        expect(accepted, 1);
        expect(removed, 1);
        expect(
          h.chat.events.whereType<UserMessageEvent>().single.requestId,
          requestId,
        );
      } finally {
        hold.finish();
        await h.close();
      }
    }, RealSyncHttp());
  });
}
