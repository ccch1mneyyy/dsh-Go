import 'dart:async';
import 'dart:io';

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/notify_state.dart' show appForegroundProvider;
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/session_sync_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final fate in [
    'queued-then-echo',
    'claimed-then-echo',
    'hook-completed',
    'hook-error',
    'unchanged-queue',
    'background',
    'bounded-transient',
    'permanent-refusal',
    'rewind-then-new-cut',
  ]) {
    test(
      'logical follow goes silent at a different point in the prompt lifecycle: $fate',
      () => runZoned(
        () => HttpOverrides.runWithHttpOverrides(() async {
          final h = await SyncHarness.start(initialSnapshot: false);
          final old = h.follows.single;
          final records = <Map<String, Object?>>[syncEvent('turn/start', 0, 1)];
          var queued = false;
          String? id;
          var accepts = 0, reads = 0, pages = 0;
          Map<String, Object?> item() => {
            ...syncItem('queued-A'),
            'source': {'kind': 'user', 'rpcId': id},
          };
          Map<String, Object?> projection() => {
            'asOfSeq': records.length - 1,
            'values': {
              'inbox': {
                'next-turn': [if (queued) item()],
                'next-step': <Object?>[],
              },
            },
          };
          Map<String, Object?> snapshot() => {
            ...syncSnapshot(1),
            'records': records,
            'cursor': records.length - 1,
            'projections': projection(),
          };
          void append(String type, Map<String, Object?> data, {bool live = false}) {
            final seq = records.length;
            final r = <String, Object?>{
              'type': 'event',
              'event': {'seq': seq, 'time': 1792700000000 + seq, 'type': type, 'data': data},
            };
            records.add(r);
            if (live) old.socket.item(old.id, r);
          }

          try {
            final orig = h.host.onOpen!;
            h.host.onOpen = (socket, sid, ep, p) {
              orig(socket, sid, ep, p);
              if (ep == 'session/follow') {
                socket.item(
                  sid,
                  fate == 'rewind-then-new-cut' && h.follows.length == 2
                      ? {
                          ...snapshot(),
                          'cursor': -1,
                          'records': [],
                          'projections': {
                            'asOfSeq': -1,
                            'values': {
                              'inbox': {'next-turn': [], 'next-step': []},
                            },
                          },
                        }
                      : snapshot(),
                );
              }
            };
            h.host.handlers['session/projections'] = (_) {
              if (id != null) {
                reads++;
                if (fate == 'bounded-transient' || fate == 'permanent-refusal') {
                  return {
                    'ok': false,
                    'error': {
                      'code': fate == 'bounded-transient' ? 'gateway/timeout' : 'session/permission-denied',
                      'message': 'synthetic',
                      'details': {},
                    },
                  };
                }
              }
              return {'ok': true, 'value': projection()};
            };
            h.host.handlers['session/page'] = (_) {
              pages++;
              return {
                'ok': true,
                'value': {'records': records, 'hasMore': false},
              };
            };
            h.host.handlers['session/prompt'] = (args) {
              accepts++;
              id = (args['request'] as Map)['requestId'] as String;
              return {'ok': true};
            };
            old.socket.item(old.id, snapshot());
            await waitSync(() => h.state.controlReady, 'initial snapshot');
            final generation = h.client.mux.generation;
            expect(await h.chat.send('A', mode: SendMode.queue), isTrue);
            queued = true;
            append('agent/inbox/spliced', {
              'target': 'next-turn',
              'start': 0,
              'removedCount': 0,
              'inserted': [item()],
            }, live: true);
            await waitSync(() => h.state.pending.single.inboxId == 'queued-A', 'live queue receipt');
            if (fate == 'bounded-transient' || fate == 'permanent-refusal') {
              final limit = fate == 'bounded-transient' ? 6 : 1;
              await waitSync(() => reads == limit, 'read limit');
              await Future<void>.delayed(const Duration(milliseconds: 600));
              expect(reads, limit);
              expect(pages, 0);
              expect(h.follows, hasLength(1));
              expect(h.state.pending.single.requestId, id);
              expect(h.state.pending.single.failed, isFalse);
            } else if (fate == 'unchanged-queue') {
              // An unrelated new durable event does not change our queue placement.
              append('turn/start', {'turn': 2});
              await waitSync(() => reads > 0, 'read-only projection');
              await Future<void>.delayed(const Duration(milliseconds: 350));
              expect(pages, 0);
              expect(h.follows, hasLength(1));
              expect(h.state.pending.single.inboxId, 'queued-A');
            } else {
              final fg = h.container.read(appForegroundProvider.notifier);
              if (fate == 'background') fg.set(false);
              queued = false;
              final sawClaim = fate != 'queued-then-echo';
              append('agent/inbox/spliced', {
                'target': 'next-turn',
                'start': 0,
                'removedCount': 1,
                'inserted': <Object?>[],
              }, live: sawClaim);
              if (sawClaim) await waitSync(() => h.state.pending.single.inboxId == null, 'live claim');
              if (fate.startsWith('hook-')) {
                append('turn/end', {
                  'turn': 1,
                  'reason': {'kind': fate == 'hook-error' ? 'error' : 'completed'},
                });
              } else {
                append('user/message', item());
              }
              if (fate == 'background') {
                await Future<void>.delayed(const Duration(milliseconds: 350));
                expect(reads, 0);
                expect(h.follows, hasLength(1));
                fg.set(true);
              }
              if (fate == 'rewind-then-new-cut') {
                await waitSync(() => h.follows.length == 2 && h.state.controlReady, 'rewound baseline');
                await Future<void>.delayed(const Duration(milliseconds: 450));
                expect(h.state.pending.single.requestId, id);
                expect(h.state.pending.single.failed, isFalse);
                expect(h.follows, hasLength(2));
                append('turn/end', {
                  'turn': 1,
                  'reason': {'kind': 'completed'},
                });
              }
              await waitSync(
                () =>
                    h.follows.length == (fate == 'rewind-then-new-cut' ? 3 : 2) &&
                    (fate == 'hook-error' ? h.state.pending.singleOrNull?.failed == true : h.state.pending.isEmpty),
                'authoritative recovery: $fate',
              );
              if (fate.startsWith('hook-')) {
                expect(h.chat.events.whereType<UserMessageEvent>(), isEmpty);
                if (fate == 'hook-error') expect(h.state.pending.single.requestId, id);
              } else {
                expect(h.chat.events.whereType<UserMessageEvent>().single.requestId, id);
              }
            }
            expect(accepts, 1);
            expect(h.client.mux.generation, same(generation));
          } finally {
            await h.close();
          }
        }, RealSyncHttp()),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, d, cb) => parent.createTimer(
            zone,
            d == const Duration(seconds: 5)
                ? const Duration(milliseconds: 120)
                : [15, 45, 60].contains(d.inSeconds) && d.inMilliseconds % 1000 == 0
                ? const Duration(milliseconds: 250)
                : d,
            cb,
          ),
        ),
      ),
    );
  }
}
