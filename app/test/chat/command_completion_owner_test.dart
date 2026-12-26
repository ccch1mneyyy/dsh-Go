import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../../packages/dsh_client/test/support/fake_dsh.dart';
import 'support/session_sync_host.dart';

enum _Outcome { success, syntax, rpcError }

const _commandRequest = {'agentId': 'S', 'line': '/probe', 'submittedAttachments': <Object?>[]};

Map<String, Object?> _commandEvent(String label, int seq, bool done) => {
  'type': 'event',
  'event': {
    'type': done ? 'command/done' : 'command/run',
    'seq': seq,
    'time': 1792700000000 + seq,
    'data': {
      'commandId': 'present-$label',
      'name': 'probe',
      if (done) 'kind': 'success',
      if (done) 'text': '$label-visible',
    },
  },
};

class _Peer {
  _Peer(this.label, this.host, this.client, this.hold);
  final String label;
  final FakeDsh host;
  final DshClient client;
  final ReplyHold hold;
  final follows = <({FakeMuxSocket socket, String id})>[];
  _Outcome outcome = _Outcome.success;
  bool snapshots = true;
  int executions = 0;
  final requests = <Map<String, Object?>>[];
  final prompts = <Map<String, Object?>>[];
  final uploads = <Map<String, Object?>>[];
  Map<String, Object?>? promptError;
  Map<String, Object?>? uploadError;
  bool rejectImages = false;

  static Future<_Peer> start(String label) async {
    final host = await FakeDsh.start();
    final connection = DshConnection(host.baseUri);
    await connection.login(FakeDsh.token);
    final hold = ReplyHold();
    final client = DshClient.withCarrier(
      HeldReplyCarrier(DshHttpCarrier(connection), hold),
      muxOptions: const MuxOptions(readyTimeout: Duration(seconds: 2), retryCaps: [Duration(milliseconds: 20)]),
    );
    final peer = _Peer(label, host, client, hold);
    host.handlers['commands/execute'] = (args) {
      peer.requests.add(args);
      peer.executions++;
      if (peer.outcome == _Outcome.rpcError) {
        return {
          'ok': false,
          'error': {'code': 'probe/failed', 'message': '$label-transport-error'},
        };
      }
      return {
        'ok': true,
        'value': {
          'commandId': peer.outcome == _Outcome.syntax ? null : 'reply-$label',
          'result': {'kind': peer.outcome == _Outcome.success ? 'success' : 'error', 'text': '$label-result'},
        },
      };
    };
    host.handlers['session/prompt'] = (args) {
      final request = Map<String, Object?>.from(args['request']! as Map);
      peer.prompts.add(request);
      if (peer.promptError case final error?) return {'ok': false, 'error': error};
      final content = request['content']! as List;
      if (peer.rejectImages && content.any((part) => (part as Map)['type'] == 'image')) {
        return {
          'ok': false,
          'error': {
            'code': 'session/attachment-invalid',
            'message': 'synthetic image refusal',
            'details': {'reason': 'MODEL_DOES_NOT_SUPPORT_IMAGES'},
          },
        };
      }
      return {
        'ok': true,
        'value': {'accepted': true},
      };
    };
    host.handlers['fileUploads/upload'] = (args) {
      peer.uploads.add(args);
      if (peer.uploadError case final error?) return {'ok': false, 'error': error};
      return {
        'ok': true,
        'value': {
          'receiptId': 'fixture-receipt',
          'file': {'name': 'fixture.png', 'bytes': 4},
        },
      };
    };
    host.onOpen = (socket, id, endpoint, _) {
      // The chat's panels follow session/control too; this host sends none.
      if (endpoint == 'session/control') return;
      if (endpoint != 'session/follow') throw StateError(endpoint);
      peer.follows.add((socket: socket, id: id));
      if (peer.snapshots) {
        socket.item(id, {
          ...syncSnapshot(1),
          'cursor': 2,
          'records': [syncEvent('turn/start', 0, 1), _commandEvent(label, 1, false), _commandEvent(label, 2, true)],
        });
      }
    };
    await client.mux.ready();
    return peer;
  }

  void publishFirstSnapshot() {
    final follow = follows.last;
    follow.socket.item(follow.id, {
      ...syncSnapshot(1),
      'cursor': 2,
      'records': [syncEvent('turn/start', 0, 1), _commandEvent(label, 1, false), _commandEvent(label, 2, true)],
    });
  }

  Future<void> close() async {
    hold.finish();
    await client.close();
    await host.close();
  }
}

class _Probe {
  _Probe(this.a, this.b, this.container);
  final _Peer a;
  final _Peer b;
  final ProviderContainer container;
  bool disposed = false;

  ChatController get chat => container.read(chatProvider('S').notifier);
  ChatState get state => container.read(chatProvider('S'));
  List<Map<String, Object?>> get notices => [
    for (final c in state.commands)
      {'id': c.id, 'name': c.name, 'args': c.args, 'seq': c.seq, 'done': c.done, 'success': c.success, 'text': c.text},
  ];
  static Override connection(_Peer? p) => activeConnectionProvider.overrideWithValue(
    AsyncData<HostConnection?>(p == null ? null : HostConnection(client: p.client, label: p.label, isLocal: false)),
  );

  static Future<_Probe> start({bool snapshots = true}) async {
    final a = await _Peer.start('A');
    final b = await _Peer.start('B');
    a.snapshots = snapshots;
    final container = ProviderContainer(overrides: [connection(a)]);
    final p = _Probe(a, b, container);
    container.listen(chatProvider('S'), (_, _) {});
    if (snapshots) {
      await p.waitFor(a);
    } else {
      await waitSync(() => a.follows.isNotEmpty, 'held initial follow');
    }
    return p;
  }

  Future<void> waitFor(_Peer p) =>
      waitSync(() => state.commands.any((c) => c.text == '${p.label}-visible'), '${p.label} real command snapshot');

  Future<void> select(_Peer? p) async {
    final controller = chat;
    container.updateOverrides([connection(p)]);
    await container.pump();
    expect(chat, same(controller), reason: 'The Notifier survives its dependency rebuild');
    if (p != null) await waitFor(p);
  }

  Future<Future<bool> Function()> startHeld(_Outcome outcome) async {
    a.outcome = outcome;
    a.hold.arm('commands/execute');
    final completion = chat.runCommand('/probe');
    await a.hold.received!.future.timeout(const Duration(seconds: 4));
    expect(a.executions, 1);
    expect(a.requests.single, _commandRequest);
    // Return a thunk rather than an async Future<bool>: do not flatten the
    // held command's result while preparing the scenario.
    return () => completion;
  }

  Future<void> close() async {
    a.hold.finish();
    b.hold.finish();
    if (!disposed) container.dispose();
    await a.close();
    await b.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  syncTrace('command-owner-fixture', {'version': 'flat-args-v2'});
  Future<void> scenario(Future<void> Function(_Probe) body, {bool snapshots = true}) =>
      HttpOverrides.runWithHttpOverrides(() async {
        final p = await _Probe.start(snapshots: snapshots);
        try {
          await body(p);
        } finally {
          await p.close();
        }
      }, RealSyncHttp());

  for (final outcome in _Outcome.values) {
    test(
      'current command retains its $outcome completion',
      () => scenario((p) async {
        p.a.outcome = outcome;
        final result = await p.chat.runCommand('/probe');
        expect(result, outcome == _Outcome.success);
        expect(p.state.commands, hasLength(2));
        expect(p.state.commands.last.done, isTrue);
        expect(p.state.commands.last.success, outcome == _Outcome.success);
        expect(p.a.executions, 1);
        expect(p.a.requests.single, _commandRequest);
        expect(p.b.executions, 0);
      }),
    );

    test(
      'old A $outcome cannot publish into current B',
      () => scenario((p) async {
        final completion = await p.startHeld(outcome);
        await p.select(p.b);
        final before = p.notices;
        expect(before.map((c) => c['text']), ['B-visible']);
        p.a.hold.finish();
        final result = await completion();
        expect(p.notices, before);
        expect(result, isFalse);
        expect(p.b.executions, 0, reason: 'The old command was sent only to A');
      }),
    );
  }

  test(
    'an ordinary new prompt retires an unlogged command failure, but preserves genuine history',
    () => scenario((p) async {
      p.a.outcome = _Outcome.rpcError;
      expect(await p.chat.runCommand('/compact'), isFalse);
      expect(p.state.commands.where((c) => c.seq == null), hasLength(1));
      p.a.host.handlers['session/prompt'] = (_) => {'ok': true, 'value': {'accepted': true}};
      expect(await p.chat.send('Continue'), isTrue);
      expect(p.state.commands.map((c) => c.text), ['A-visible']);
    }),
  );

  test(
    'selecting the other Host retires a previously displayed unlogged command failure',
    () => scenario((p) async {
      p.a.outcome = _Outcome.rpcError;
      expect(await p.chat.runCommand('/compact'), isFalse);
      expect(p.state.commands.where((c) => c.seq == null), hasLength(1));
      await p.select(p.b);
      expect(p.state.commands.map((c) => c.text), ['B-visible']);
    }),
  );

  Future<void> localFailure(_Probe p, {_Peer? peer}) async {
    (peer ?? p.a).outcome = _Outcome.syntax;
    expect(await p.chat.runCommand('/probe'), isFalse);
    expect(p.state.commands.where((c) => c.seq == null), hasLength(1));
  }

  DraftAttachment image() => DraftAttachment.sniff(
    'fixture.png',
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAEklEQVR4nGPwTt/yHxkzkC4AAAPnJlH/osXzAAAAAElFTkSuQmCC',
    ),
  );

  test(
    'refused beforeDeliver preserves the local failure and never invokes prompt',
    () => scenario((p) async {
      await localFailure(p);
      final before = p.notices;
      String? requestId;
      expect(
        await p.chat.send(
          'Refused',
          beforeDeliver: (id) async {
            requestId = id;
            return false;
          },
        ),
        isFalse,
      );
      expect(requestId, isNotNull);
      expect(p.a.prompts, isEmpty);
      expect(p.state.pending.where((item) => item.requestId == requestId), isEmpty);
      expect(p.notices, before);
    }),
  );

  test(
    'throwing beforeDeliver leaves the command failure until an actual prompt',
    () => scenario((p) async {
      await localFailure(p);
      final before = p.notices;
      expect(
        await p.chat.send('Preflight exception', beforeDeliver: (_) async => throw StateError('fixture refused')),
        isFalse,
      );
      expect(p.a.prompts, isEmpty);
      expect(p.notices, before);
    }),
  );

  test(
    'final deliveryAllowed veto checks once and preserves the command notices',
    () => scenario((p) async {
      await localFailure(p);
      final before = p.notices;
      var checks = 0;
      expect(
        await p.chat.send(
          'Revoked',
          mode: SendMode.queue,
          beforeDeliver: (_) async => true,
          deliveryAllowed: () {
            checks++;
            return false;
          },
        ),
        isFalse,
      );
      expect(checks, 1);
      expect(p.a.prompts, isEmpty);
      expect(p.notices, before);
    }),
  );

  test(
    'refused send does not invalidate an in-flight id-less command result',
    () => scenario((p) async {
      final completion = await p.startHeld(_Outcome.syntax);
      expect(await p.chat.send('Declined', beforeDeliver: (_) async => false), isFalse);
      expect(p.a.prompts, isEmpty);
      p.a.hold.finish();
      expect(await completion(), isFalse);
      expect(p.state.commands.map((c) => c.text), ['A-visible', 'A-result']);
      expect(p.state.commands.last.seq, isNull);
    }),
  );

  test(
    'older prepared send cannot clear a command started during its wait',
    () => scenario((p) async {
      final entered = Completer<void>();
      final release = Completer<bool>();
      final sending = p.chat.send(
        'Await approval',
        beforeDeliver: (_) {
          entered.complete();
          return release.future;
        },
      );
      try {
        await entered.future.timeout(const Duration(seconds: 4));
        await localFailure(p);
        final before = p.notices;
        release.complete(true);
        expect(await sending, isTrue);
        expect(p.a.prompts, hasLength(1));
        expect(p.notices, before);
      } finally {
        if (!release.isCompleted) release.complete(false);
      }
    }),
  );

  test(
    'older send waiting for sync preserves the newer command failure',
    () => scenario((p) async {
      final sending = p.chat.send('Waiting for the first snapshot');
      await localFailure(p);
      expect(p.a.prompts, isEmpty);
      p.a.publishFirstSnapshot();
      expect(await sending, isTrue);
      expect(p.a.prompts, hasLength(1));
      expect(p.state.commands.map((c) => c.text), ['A-visible', 'A-result']);
    }, snapshots: false),
  );

  test(
    'accepted prepared prompt retires the matching failure and preserves durable sequence',
    () => scenario((p) async {
      await localFailure(p);
      final durable = p.notices.where((c) => c['seq'] != null).toList();
      var checks = 0;
      expect(
        await p.chat.send(
          'Accepted',
          beforeDeliver: (_) async => true,
          deliveryAllowed: () {
            checks++;
            return true;
          },
        ),
        isTrue,
      );
      expect(checks, 1);
      expect(p.a.prompts, hasLength(1));
      expect(p.notices, durable);
    }),
  );

  test(
    'retired prepared send cannot dispatch or affect replacement Host failure',
    () => scenario((p) async {
      final entered = Completer<void>();
      final release = Completer<bool>();
      final sending = p.chat.send(
        'Old Host',
        beforeDeliver: (_) {
          entered.complete();
          return release.future;
        },
      );
      try {
        await entered.future.timeout(const Duration(seconds: 4));
        await p.select(p.b);
        await localFailure(p, peer: p.b);
        final before = p.notices;
        release.complete(true);
        expect(await sending, isFalse);
        expect(p.a.prompts, isEmpty);
        expect(p.b.prompts, isEmpty);
        expect(p.notices, before);
      } finally {
        if (!release.isCompleted) release.complete(false);
      }
    }),
  );

  test(
    'synchronously reentered delivery guard cannot invoke a retired Host',
    () => scenario((p) async {
      var checks = 0;
      final sending = p.chat.send(
        'Retired by guard',
        mode: SendMode.queue,
        deliveryAllowed: () {
          checks++;
          p.container.updateOverrides([_Probe.connection(p.b)]);
          p.container.read(chatProvider('S'));
          return true;
        },
      );
      expect(await sending, isFalse);
      await p.container.pump();
      await p.waitFor(p.b);
      expect(checks, 1);
      expect(p.a.prompts, isEmpty);
      expect(p.b.prompts, isEmpty);
      expect(p.state.commands.map((c) => c.text), ['B-visible']);
    }),
  );

  test(
    'late prompt response cannot retire a command started after the actual invocation',
    () => scenario((p) async {
      await localFailure(p);
      p.a.hold.arm('session/prompt');
      final sending = p.chat.send('Held prompt response');
      try {
        await p.a.hold.received!.future.timeout(const Duration(seconds: 4));
        expect(p.a.prompts, hasLength(1));
        expect(p.state.commands.map((c) => c.text), ['A-visible']);
        await localFailure(p);
        final before = p.notices;
        p.a.hold.finish();
        expect(await sending, isTrue);
        expect(p.notices, before);
      } finally {
        p.a.hold.finish();
      }
    }),
  );

  test(
    'actual first invocation after uncertain preflight still retires matching failure',
    () => scenario((p) async {
      await localFailure(p);
      final before = p.notices;
      String? firstId;
      expect(
        await p.chat.send(
          'Retry after preflight',
          beforeDeliver: (id) async {
            firstId = id;
            throw const DshTransportException('fixture preflight outcome unknown');
          },
        ),
        isFalse,
      );
      expect(firstId, isNotNull);
      expect(p.chat.awaitingPromptOutcome(firstId!), isTrue);
      expect(p.a.prompts, isEmpty);
      expect(p.notices, before);
      String? retryId;
      expect(
        await p.chat.send(
          'Retry after preflight',
          beforeDeliver: (id) async {
            retryId = id;
            return true;
          },
        ),
        isTrue,
      );
      expect(retryId, firstId);
      expect(p.a.prompts, hasLength(1));
      expect(p.a.prompts.single['requestId'], firstId);
      expect(p.state.commands.map((c) => c.text), ['A-visible']);
    }),
  );

  test(
    'retry after uncertain preflight cannot retire a newer command failure',
    () => scenario((p) async {
      String? firstId;
      expect(
        await p.chat.send(
          'Uncertain preflight',
          beforeDeliver: (id) async {
            firstId = id;
            throw const DshTransportException('fixture preflight outcome unknown');
          },
        ),
        isFalse,
      );
      expect(firstId, isNotNull);
      expect(p.a.prompts, isEmpty);
      expect(p.chat.awaitingPromptOutcome(firstId!), isTrue);
      await localFailure(p);
      final before = p.notices;
      expect(await p.chat.send('Uncertain preflight'), isTrue);
      expect(p.a.prompts, hasLength(1));
      expect(p.a.prompts.single['requestId'], firstId);
      expect(p.notices, before);
    }),
  );

  test(
    'explicit duplicate request id cannot retire a newer command failure',
    () => scenario((p) async {
      expect(await p.chat.send('Logical retry'), isTrue);
      final id = p.a.prompts.single['requestId'] as String;
      await localFailure(p);
      final before = p.notices;
      expect(await p.chat.send('Logical retry', originalRequestId: id), isTrue);
      expect(p.a.prompts.map((request) => request['requestId']), [id, id]);
      expect(p.notices, before);
    }),
  );

  test(
    'uncertain actual prompt retry never retires a later command failure again',
    () => scenario((p) async {
      final attachment = image();
      p.a.promptError = {'code': 'RESPONSE_TOO_LARGE', 'message': 'fixture unclear response'};
      expect(await p.chat.send('Uncertain prompt', attachments: [attachment]), isFalse);
      final id = p.a.prompts.single['requestId'] as String;
      expect(p.chat.awaitingPromptOutcome(id), isTrue);
      await localFailure(p);
      final before = p.notices;
      p.a.promptError = null;
      expect(await p.chat.send('Uncertain prompt', attachments: [attachment]), isTrue);
      expect(p.a.prompts.map((request) => request['requestId']), [id, id]);
      expect(p.notices, before);
    }),
  );

  test(
    'upload failure before prompt does not retire the local command failure',
    () => scenario((p) async {
      await localFailure(p);
      final before = p.notices;
      p.a.uploadError = {'code': 'UPLOAD_LIMIT', 'message': 'fixture upload failure'};
      final attachment = DraftAttachment.sniff('fixture.txt', Uint8List.fromList([65, 66, 67, 68]));
      expect(await p.chat.send('Upload first', attachments: [attachment]), isFalse);
      expect(p.a.uploads, hasLength(1));
      expect(p.a.prompts, isEmpty);
      expect(p.notices, before);
    }),
  );

  test(
    'same-id image fallback does not retire the newer command during upload',
    () => scenario((p) async {
      p.a.rejectImages = true;
      p.a.hold.arm('fileUploads/upload');
      final sending = p.chat.send('Image fallback', attachments: [image()]);
      try {
        await p.a.hold.received!.future.timeout(const Duration(seconds: 4));
        expect(p.a.prompts, hasLength(1));
        await localFailure(p);
        final before = p.notices;
        p.a.hold.finish();
        expect(await sending, isTrue);
        expect(p.a.prompts, hasLength(2));
        expect(p.a.prompts.last['requestId'], p.a.prompts.first['requestId']);
        expect(p.a.uploads, hasLength(1));
        expect(p.notices, before);
      } finally {
        p.a.hold.finish();
      }
    }),
  );

  for (final outcome in [_Outcome.success, _Outcome.rpcError]) {
    test(
      'disconnect retires the $outcome command completion',
      () => scenario((p) async {
        final completion = await p.startHeld(outcome);
        await p.select(null);
        final before = p.notices;
        p.a.hold.finish();
        final result = await completion();
        expect(p.notices, before);
        expect(result, isFalse);
      }),
    );
  }

  test(
    'A to B to A does not revive a retired command result',
    () => scenario((p) async {
      final completion = await p.startHeld(_Outcome.success);
      await p.select(p.b);
      await p.select(p.a);
      final before = p.notices;
      expect(before.map((c) => c['text']), ['A-visible']);
      p.a.hold.finish();
      final result = await completion();
      expect(p.notices, before);
      expect(result, isFalse);
    }),
  );

  test(
    'disposed provider ignores a late successful command',
    () => scenario((p) async {
      final completion = await p.startHeld(_Outcome.success);
      p.container.dispose();
      p.disposed = true;
      p.a.hold.finish();
      expect(await completion(), isFalse);
    }),
  );

  test(
    'current syntax result remains available before the first follow snapshot',
    () => scenario((p) async {
      expect(p.state.syncing, isTrue);
      p.a.outcome = _Outcome.syntax;
      expect(await p.chat.runCommand('/probe'), isFalse);
      expect(p.state.commands.single.text, 'A-result');
      expect(p.a.executions, 1);
    }, snapshots: false),
  );
}
