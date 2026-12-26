import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

// Only the transport is controlled. Logical end and loss pass through the real
// mux before reaching watchWorkspace, as they do when a Host service unloads.
class _Carrier extends DshCarrier {
  final links = <_Link>[];
  RpcResult Function(String, Map<String, Object?>)? respond;
  @override
  String? hostVersion;
  var closed = false;

  @override
  String get kind => 'memory';
  @override
  DshTracer? get tracer => null;
  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      respond?.call(endpoint, args) ?? (throw StateError('unexpected RPC: $endpoint'));
  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    final link = _Link();
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async => closed = true;
}

class _Link implements DshMuxLink {
  late DshMuxFrameHandler frame;
  late DshMuxLossHandler lost;
  final opened = <(String, String)>[];
  final cancelled = <String>[];
  var closed = false;

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    frame = onFrame;
    lost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    opened.add((streamId, endpoint));
    requests[streamId] = payload['args'];
  }

  final requests = <String, Object?>{};
  String idOf(String endpoint) => opened.lastWhere((entry) => entry.$2 == endpoint).$1;
  void ready() => item(idOf(r'$events'), {
    'type': 'ready',
    'clientId': 'memory-client',
    'host': {'home': '/memory'},
  });
  void item(String id, Object? value) => frame({'type': 'item', 'streamId': id, 'value': value});
  void end(String id) => frame({'type': 'end', 'streamId': id});
  void refuse(String id) => frame({
    'type': 'error',
    'streamId': id,
    'error': {'code': 'workspace-file/watch-unsupported', 'message': 'watch unavailable'},
  });
  void lose() => lost(const DshCarrierLostException('memory link lost'), null);
  @override
  void cancel(String streamId) => cancelled.add(streamId);
  @override
  void sendItem(String streamId, Object? value) => throw StateError('unexpected uplink');
  @override
  void endUplink(String streamId) => throw StateError('unexpected half-close');
  @override
  Future<void> close(int code, String reason) async => closed = true;
}

Future<void> _drain() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Future<_Link> _connect(DshClient client, _Carrier carrier) async {
  final ready = client.mux.ready();
  await _drain();
  final link = carrier.links.single;
  link.ready();
  await ready;
  await _drain();
  return link;
}

void main() {
  const projections = RpcOk({
    'values': {
      'workingDirectory': '/local',
      'workingDirectoryHost': {'id': 'remote', 'cwd': '/project'},
    },
  });

  test('search negotiates location without a legacy path and preserves partial results', () async {
    final carrier = _Carrier();
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    var count = 0;
    carrier.respond = (endpoint, args) {
      if (endpoint == 'session/projections') return projections;
      expect(endpoint, 'workspaceFiles/search');
      expect(args['request'], {
        'query': 'src',
        'excludedPaths': ['vendor'],
        'includeHidden': false,
        'respectGitignore': true,
      });
      expect(args, isNot(contains('path')));
      if (count++ == 0) {
        return RpcError(
          DshRemoteException(
            'gateway/arguments-invalid',
            'args fields do not match the descriptor: missing "location"',
            {'endpoint': endpoint},
          ),
        );
      }
      expect(args['location'], {'path': '/project', 'hostId': 'remote'});
      return const RpcOk({
        'matches': [
          {'path': 'src', 'type': 'directory'},
          {'path': 'lib/src.dart', 'type': 'file'},
        ],
        'truncated': true,
        'incomplete': true,
      });
    };
    final result = await client.searchWorkspace('s', 'src', excludedPaths: ['vendor']);
    expect(result.matches.map((m) => m.isDirectory), [true, false]);
    expect(result.truncated && result.incomplete, isTrue);
    expect(count, 2);
  });

  test('search keeps legacy shape and never falls back to references on a denial', () async {
    final carrier = _Carrier()..hostVersion = '0.3.0-rc.2';
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    carrier.respond = (endpoint, args) {
      expect(endpoint, 'workspaceFiles/search');
      expect(args.keys, unorderedEquals(['workspaceFileScopeId', 'request']));
      return const RpcError(DshRemoteException('workspace-file/host-not-authorized', 'denied'));
    };
    await expectLater(client.workspaceFileCandidates('s', 'src'), throwsA(isA<DshRemoteException>()));
  });

  test('0.4 pins byte windows to the execution host and preserves absolute paths', () async {
    final carrier = _Carrier()..hostVersion = '0.4.0-rc.1';
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final calls = <String>[];
    carrier.respond = (endpoint, args) {
      calls.add(endpoint);
      if (endpoint == 'session/projections') {
        expect(args['request'], {'sessionId': 's'});
        return projections;
      }
      expect(args['workspaceFileScopeId'], 's');
      expect(args.containsKey('path'), isFalse);
      expect(args['location'], {'path': '/project/file', 'hostId': 'remote'});
      if (endpoint == 'workspaceFiles/stat') return const RpcOk({'bytes': 2});
      final offset = ((args['options'] as Map)['range'] as Map)['offset'];
      return RpcOk({
        'data': [offset],
        'eof': offset == 1,
      });
    };
    expect(await client.readFileBytes('s', 'file'), [0, 1]);
    expect(calls, [
      'session/projections',
      'workspaceFiles/stat',
      'workspaceFiles/readBytes',
      'workspaceFiles/readBytes',
    ]);
    expect((await client.readWorkspaceWindow('s', '/project/file', length: 1)).data, [0]);
  });

  test('unknown release learns location only from the descriptor and refreshes cwd', () async {
    final carrier = _Carrier();
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    var legacy = 0;
    var cwd = '/local/';
    carrier.respond = (endpoint, args) {
      if (endpoint == 'session/projections') {
        return RpcOk({
          'values': {'workingDirectory': cwd},
        });
      }
      if (args.containsKey('path')) {
        legacy++;
        return RpcError(
          DshRemoteException(
            'gateway/arguments-invalid',
            'args fields do not match the descriptor: missing "location"; unexpected "path"',
            {'endpoint': endpoint},
          ),
        );
      }
      expect(args['location'], {'path': endpoint == 'workspaceFiles/list' ? '/local/' : r'C:\repo\dir\file'});
      return const RpcOk({'text': 'ok'});
    };
    await client.listWorkspace('s', '');
    cwd = r'C:\repo';
    expect((await client.readWorkspaceText('s', 'dir/file')).text, 'ok');
    expect(legacy, 1);
  });

  test('an unverifiable host or an authorization refusal never falls back to local paths', () async {
    final carrier = _Carrier()..hostVersion = '0.4.0-rc.1';
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    var invalid = true;
    var reads = 0;
    carrier.respond = (endpoint, args) {
      if (endpoint == 'session/projections') {
        return invalid
            ? const RpcOk({
                'values': {'workingDirectory': '/local', 'workingDirectoryHost': {}},
              })
            : projections;
      }
      reads++;
      return const RpcError(DshRemoteException('workspace-file/host-not-authorized', 'refused'));
    };
    await expectLater(
      client.listWorkspace('s', ''),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'workspace-file/host-unavailable')),
    );
    expect(reads, 0);
    invalid = false;
    await expectLater(
      client.listWorkspace('s', ''),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'workspace-file/host-not-authorized')),
    );
    expect(reads, 1);
  });

  test('a watch can negotiate an absolute location before the first unary read', () async {
    final carrier = _Carrier()..respond = (endpoint, args) => projections;
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final link = await _connect(client, carrier);
    final ready = client.watchWorkspace('s', '').first;
    const endpoint = 'workspaceFiles/changes';
    final id = link.idOf(endpoint);
    link.frame({
      'type': 'error',
      'streamId': id,
      'error': {
        'code': 'gateway/arguments-invalid',
        'message': 'args fields do not match the descriptor: missing "location"; unexpected "path"',
        'details': {'endpoint': endpoint},
      },
    });
    await _drain();
    final current = link.idOf(endpoint);
    expect(current, isNot(id));
    expect(link.requests[current], {
      'workspaceFileScopeId': 's',
      'location': {'path': '/project', 'hostId': 'remote'},
    });
    link.item(current, {'kind': 'ready'});
    expect(await ready, isA<DshWorkspaceWatchReady>());
  });

  test('normal workspace end completes its owner without closing the shared mux', () async {
    final carrier = _Carrier();
    final client = DshClient.withCarrier(carrier);
    final frames = <DshWorkspaceWatchFrame>[];
    final errors = <Object>[];
    var done = 0;
    StreamSubscription<DshWorkspaceWatchFrame>? watch;
    StreamSubscription<DshWorkspaceWatchFrame>? next;
    try {
      final link = await _connect(client, carrier);
      watch = client.watchWorkspace('session-1', '').listen(frames.add, onError: errors.add, onDone: () => done++);
      final id = link.idOf('workspaceFiles/changes');
      link.item(id, {'kind': 'ready'});
      link.end(id);
      await _drain();
      print('normal end: frames=${frames.length}, errors=${errors.length}, done=$done');
      expect(frames, [isA<DshWorkspaceWatchReady>()]);
      expect(errors, isEmpty);
      expect(done, 1, reason: 'the App owner needs done to start its existing polling fallback');
      expect(client.mux.state, DshConnectionState.connected);
      expect(link.closed, isFalse);
      expect(carrier.closed, isFalse);

      final nextFrames = <DshWorkspaceWatchFrame>[];
      next = client.watchWorkspace('session-1', 'next').listen(nextFrames.add, onError: errors.add);
      final nextId = link.idOf('workspaceFiles/changes');
      expect(nextId, isNot(id));
      link.item(nextId, {'kind': 'ready'});
      await _drain();
      expect(nextFrames, [isA<DshWorkspaceWatchReady>()]);
      expect(errors, isEmpty);
      expect(link.cancelled, isEmpty);
    } finally {
      await next?.cancel();
      await watch?.cancel();
      await client.close();
      await _drain();
    }
  });

  test('loss reopens on the next generation and closed keeps its existing error path', () async {
    final carrier = _Carrier();
    final client = DshClient.withCarrier(carrier, muxOptions: const MuxOptions(retryCaps: [Duration.zero]));
    final frames = <DshWorkspaceWatchFrame>[];
    final errors = <Object>[];
    var done = 0;
    StreamSubscription<DshWorkspaceWatchFrame>? watch;
    try {
      final link = await _connect(client, carrier);
      watch = client.watchWorkspace('session-1', '.').listen(frames.add, onError: errors.add, onDone: () => done++);
      link.item(link.idOf('workspaceFiles/changes'), {'kind': 'ready'});
      await _drain();
      link.lose();
      await _drain();
      expect(done, 0);
      expect(errors, isEmpty);
      expect(carrier.links, hasLength(2));
      final successor = carrier.links.last;
      successor.ready();
      await _drain();
      successor.item(successor.idOf('workspaceFiles/changes'), {'kind': 'ready'});
      await _drain();
      expect(frames, [isA<DshWorkspaceWatchReady>(), isA<DshWorkspaceWatchReady>()]);
      expect(done, 0);
      expect(errors, isEmpty);
      await client.close();
      await _drain();
      print('loss/closed: frames=${frames.length}, errors=${errors.length}, done=$done, links=${carrier.links.length}');
      expect(done, 0, reason: 'DshClosedException must not be treated as a normal logical end');
      expect(errors, isEmpty);
    } finally {
      await watch?.cancel();
      await client.close();
      await _drain();
    }
  });

  test('Host refusal still forwards its error and completes the workspace watch', () async {
    final carrier = _Carrier();
    final client = DshClient.withCarrier(carrier);
    final errors = <Object>[];
    var done = 0;
    StreamSubscription<DshWorkspaceWatchFrame>? watch;
    try {
      final link = await _connect(client, carrier);
      watch = client.watchWorkspace('session-1', '.').listen((_) {}, onError: errors.add, onDone: () => done++);
      link.refuse(link.idOf('workspaceFiles/changes'));
      await _drain();
      print('Host refusal: errors=${errors.length}, done=$done');
      expect(
        errors.single,
        isA<DshRemoteException>().having((e) => e.code, 'code', 'workspace-file/watch-unsupported'),
      );
      expect(done, 1);
      expect(client.mux.state, DshConnectionState.connected);
    } finally {
      await watch?.cancel();
      await client.close();
      await _drain();
    }
  });
}
