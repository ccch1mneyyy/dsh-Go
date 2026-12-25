import 'dart:async';
import 'dart:io';

import 'package:dsh_app/state/notify_state.dart' show appForegroundProvider;
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/session_sync_host.dart';

// An already accepted prompt is durable on the Host. Only the original
// logical feed is silent: HTTP, the mux handshake, and new feeds still work.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final stale in [false, true]) {
    test(
      'resume then send recovers the accepted reply: silent follow=$stale',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final h = await SyncHarness.start(initialSnapshot: false);
        final old = h.follows.single;
        final history = <Map<String, Object?>>[];
        final prompts = <String>[];
        Map<String, Object?> event(String type, Map<String, Object?> data, int seq) => {
          'type': 'event',
          'event': {'seq': seq, 'type': type, 'time': 1792700000000 + seq, 'data': data},
        };
        Map<String, Object?> projection() => {
          'asOfSeq': history.length - 1,
          'values': {
            'inbox': {'next-turn': <Object?>[], 'next-step': <Object?>[]},
          },
        };
        Map<String, Object?> snapshot() => {
          ...syncSnapshot(1),
          'cursor': history.length - 1,
          'records': history,
          'projections': projection(),
        };
        try {
          final original = h.host.onOpen!;
          h.host.onOpen = (socket, id, endpoint, payload) {
            original(socket, id, endpoint, payload);
            if (endpoint == 'session/follow') socket.item(id, snapshot());
          };
          h.host.handlers['session/projections'] = (_) => {'ok': true, 'value': projection()};
          h.host.handlers['session/page'] = (_) => {
            'ok': true,
            'value': {'records': history, 'hasMore': false},
          };
          h.host.handlers['session/prompt'] = (args) {
            final request = args['request']! as Map;
            final id = request['requestId']! as String;
            prompts.add(id);
            history.addAll([
              event('turn/start', {'turn': 1}, 0),
              event('user/message', {
                'id': 'u',
                'role': 'user',
                'source': {'kind': 'user', 'rpcId': id},
                'content': request['content'],
              }, 1),
              event('assistant/message', {
                'turn': 1,
                'step': 1,
                'message': {
                  'id': 'a',
                  'role': 'assistant',
                  'source': {'kind': 'model'},
                  'content': [
                    {'type': 'text', 'text': 'completed answer'},
                  ],
                },
              }, 2),
              event('turn/end', {
                'turn': 1,
                'reason': {'kind': 'completed'},
              }, 3),
            ]);
            for (final sub in h.follows.where((s) => !stale || s.id != old.id)) {
              for (final item in history) {
                sub.socket.item(sub.id, item);
              }
            }
            return {'ok': true};
          };
          old.socket.item(old.id, snapshot());
          await waitSync(() => h.state.controlReady, 'native baseline');
          final generation = h.client.mux.generation;
          final foreground = h.container.read(appForegroundProvider.notifier);
          foreground.set(false);
          foreground.set(true);
          expect(await h.chat.send('from native'), isTrue);
          final other = await h.client.history('S', throughSeq: 3);
          expect(other.events.whereType<UserMessageEvent>().single.requestId, prompts.single);
          expect(other.events.whereType<AssistantMessageEvent>(), hasLength(1));
          if (stale) {
            expect(h.state.pending.single.requestId, prompts.single);
            expect(h.state.items.whereType<AssistantChatItem>(), isEmpty);
          }
          final deadline = DateTime.now().add(const Duration(seconds: 13));
          while ((h.state.pending.isNotEmpty || h.state.items.whereType<AssistantChatItem>().isEmpty) &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          expect(h.state.pending, isEmpty, reason: 'durable user echo must replace the pending bubble');
          expect(h.state.items.whereType<AssistantChatItem>().single.text, 'completed answer');
          expect(h.client.mux.generation, same(generation), reason: 'do not restart the shared mux');
          expect(h.follows, hasLength(stale ? 2 : 1));
          expect(prompts, hasLength(1), reason: 'a read repair must never submit again');
        } finally {
          await h.close();
        }
      }, RealSyncHttp()),
    );
  }
  for (final outcome in [
    'no-record',
    'other-id',
    'non-human',
    'already-queued',
    'late-queue',
    'coincident',
    'rewound',
    'second-page',
    'stalled-page',
    'superseded',
  ]) {
    test(
      'read repair needs current, matching durable evidence: $outcome',
      () => HttpOverrides.runWithHttpOverrides(() async {
        final h = await SyncHarness.start(initialSnapshot: false);
        final old = h.follows.single;
        final readStarted = Completer<void>(), release = Completer<void>();
        final projectionsRead = Completer<void>();
        String? sentId, secondId;
        var available = outcome != 'no-record' && outcome != 'late-queue';
        var pageReads = 0;
        final paged = outcome == 'second-page' || outcome == 'stalled-page';
        final before = <Object?>[];
        Map<String, Object?> message(String id, String kind) => {
          'id': 'server-id',
          'role': 'user',
          'source': {'kind': kind, 'rpcId': id},
          'content': [
            {'type': 'text', 'text': 'original'},
          ],
        };
        Map<String, Object?> projection() => {
          'asOfSeq': sentId == null || !available
              ? -1
              : paged
              ? 40
              : outcome == 'coincident'
              ? 1
              : 0,
          'values': {
            'inbox': {
              'next-turn': [
                if (sentId != null && (outcome == 'already-queued' || outcome == 'late-queue' && available))
                  message(sentId!, 'user'),
              ],
              'next-step': <Object?>[],
            },
          },
        };
        Map<String, Object?> snap() => {
          ...syncSnapshot(1),
          'cursor': sentId == null || !available || outcome == 'rewound'
              ? -1
              : paged
              ? 40
              : outcome == 'coincident'
              ? 1
              : 0,
          'records': <Object?>[
            if ((outcome == 'coincident' || outcome == 'second-page') && sentId != null)
              {
                'type': 'event',
                'event': {
                  'seq': 1,
                  'time': 1792700000002,
                  'type': 'turn/end',
                  'data': {'turn': 1, 'reason': 'completed'},
                },
              },
          ],
          'hasMore': (outcome == 'coincident' || outcome == 'second-page') && sentId != null,
          'projections': projection(),
        };
        try {
          final orig = h.host.onOpen!;
          h.host.onOpen = (socket, id, endpoint, payload) {
            orig(socket, id, endpoint, payload);
            if (endpoint == 'session/follow') socket.item(id, snap());
          };
          h.host.handlers['session/prompt'] = (args) {
            final id = (args['request']! as Map)['requestId']! as String;
            if (sentId == null) {
              sentId = id;
            } else {
              secondId = id;
            }
            return {'ok': true};
          };
          h.host.handlers['session/projections'] = (_) {
            if (sentId != null && !projectionsRead.isCompleted) projectionsRead.complete();
            return {'ok': true, 'value': projection()};
          };
          h.host.handlers['session/page'] = (args) {
            pageReads++;
            before.add((args['request']! as Map)['beforeSeq']);
            if (paged && (before.last == null || outcome == 'stalled-page')) {
              return {
                'ok': true,
                'value': {
                  'hasMore': true,
                  'records': [
                    {
                      'type': 'event',
                      'event': {
                        'seq': 9,
                        'time': 1792700000001,
                        'type': 'user/message',
                        'data': message('another', 'user'),
                      },
                    },
                  ],
                },
              };
            }
            return {
              'ok': true,
              'value': {
                'hasMore': false,
                'records': [
                  {
                    'type': 'event',
                    'event': {
                      'seq': 0,
                      'time': 1792700000001,
                      'type': 'user/message',
                      'data': message(
                        outcome == 'other-id' ? 'different' : sentId!,
                        outcome == 'non-human' ? 'runtime-context' : 'user',
                      ),
                    },
                  },
                ],
              },
            };
          };
          h.host.beforeRpc = (name, args) async {
            if (outcome == 'superseded' && name == 'session/page') {
              if (!readStarted.isCompleted) readStarted.complete();
              await release.future;
            }
          };
          old.socket.item(old.id, snap());
          await waitSync(() => h.state.controlReady, 'baseline');
          // Only the grace before a receipt check is accelerated here. Socket I/O
          // and request/response framing are real.
          final sent = await runZoned(
            () async {
              final accepted = await h.chat.send('original');
              if (outcome == 'coincident') expect(await h.chat.send('second not durable yet'), isTrue);
              return accepted;
            },
            zoneSpecification: ZoneSpecification(
              createTimer: (self, parent, zone, d, cb) => parent.createTimer(
                zone,
                d == const Duration(seconds: 5)
                    ? const Duration(milliseconds: 120)
                    : d == const Duration(seconds: 15)
                    ? const Duration(milliseconds: 450)
                    : d,
                cb,
              ),
            ),
          );
          expect(sent, isTrue);
          await projectionsRead.future.timeout(const Duration(seconds: 3));
          if (paged) {
            await waitSync(() => pageReads >= 2, 'second history page');
            expect(before, [null, 9]);
          }
          if (outcome == 'late-queue') {
            expect(h.state.pending.single.inboxId, isNull);
            expect(h.state.pending.single.failed, isFalse);
            available = true;
            await waitSync(() => h.state.pending.single.inboxId == 'server-id', 'later durable receipt');
          }
          if (outcome == 'superseded') {
            await readStarted.future.timeout(const Duration(seconds: 3));
            expect(await h.chat.resync(), isTrue);
            release.complete();
          }
          await Future<void>.delayed(const Duration(milliseconds: 160));
          expect(h.methods.where((m) => m == 'session/prompt'), hasLength(outcome == 'coincident' ? 2 : 1));
          expect(
            h.follows,
            hasLength(
              outcome == 'already-queued' ||
                      outcome == 'late-queue' ||
                      outcome == 'coincident' ||
                      outcome == 'rewound' ||
                      outcome == 'second-page' ||
                      outcome == 'superseded'
                  ? 2
                  : 1,
            ),
          );
          if (outcome == 'rewound') {
            expect(h.state.pending.single.requestId, sentId);
            expect(
              h.state.pending.single.failed,
              isFalse,
              reason: 'an old HTTP record cannot overwrite a rewound fresh cut',
            );
            await Future<void>.delayed(const Duration(milliseconds: 520));
            expect(pageReads, 1);
            expect(h.follows, hasLength(2), reason: 'same contradicted cut cannot loop');
          } else if (outcome == 'second-page') {
            expect(h.state.pending, isEmpty);
            expect(pageReads, 2);
          } else if (outcome == 'stalled-page') {
            expect(h.state.pending.single.requestId, sentId);
            expect(h.state.pending.single.failed, isFalse);
            await Future<void>.delayed(const Duration(milliseconds: 550));
            expect(pageReads, 2, reason: 'a bad repeated cursor must not loop');
          } else if (outcome == 'coincident') {
            expect(secondId, isNotNull);
            expect(h.state.pending.single.requestId, secondId);
            expect(h.state.pending.single.failed, isFalse, reason: 'a read proof for message A must not reject B');
          } else if (outcome == 'already-queued' || outcome == 'late-queue') {
            expect(h.state.pending.single.requestId, sentId);
            expect(h.state.pending.single.inboxId, 'server-id');
            expect(h.state.pending.single.failed, isFalse);
            expect(pageReads, 0);
          } else if (outcome != 'superseded') {
            expect(h.state.pending.single.requestId, sentId);
            expect(h.state.pending.single.failed, isFalse, reason: 'absence is not rejection');
            expect(pageReads, available ? 1 : 0);
          }
        } finally {
          if (!release.isCompleted) release.complete();
          await h.close();
        }
      }, RealSyncHttp()),
    );
  }
}
