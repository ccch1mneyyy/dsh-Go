import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_remote/src/carrier/tunnel_carrier.dart';
import 'package:dsh_remote/src/channel/rpc_client.dart';
import 'package:dsh_remote/src/channel/secure_channel.dart';
import 'package:test/test.dart';

RemoteTunnelCarrier _carrier(_Rpc host) {
  final carrier = RemoteTunnelCarrier(
    hostId: 'host',
    open: (_) async => RemoteHostSession(rpc: host, capabilities: [], harnessVersion: '0.3.0-alpha.1'),
  );
  addTearDown(carrier.close);
  return carrier;
}

void main() {
  for (final (endpoint, args) in [
    ('deviceHub/list', <String, Object?>{}),
    ('deviceHub/requestLogout', <String, Object?>{'deviceId': 'target'}),
  ]) {
    test('$endpoint reaches the Host with its original arguments', () async {
      final host = _Rpc({endpoint});
      await DshRpc(_carrier(host)).call(endpoint, args);
      expect(host.calls, hasLength(1));
      expect(host.calls.single.$1, 'harness.remote.call');
      expect(host.calls.single.$2, {
        'endpoint': endpoint,
        'payload': {'args': args},
      });
    });
  }

  test('presence open and cancel use the existing remote stream protocol', () async {
    final host = _Rpc({'deviceHub/presence'});
    final link = await _carrier(host).openLink(const MuxOptions());
    final frames = <Map<String, Object?>>[];
    link.start(onFrame: frames.add, onLost: (_, _) {});
    link.open('presence', 'deviceHub/presence', {'args': <String, Object?>{}});
    await pumpEventQueue();
    expect(host.calls, hasLength(1));
    expect(host.calls.single.$1, 'harness.remote.stream.open');
    expect(host.calls.single.$2, {
      'streamId': 'presence',
      'endpoint': 'deviceHub/presence',
      'payload': {'args': <String, Object?>{}},
    });
    expect(frames, isEmpty);
    link.cancel('presence');
    await pumpEventQueue();
    expect(host.calls, hasLength(2));
    expect(host.calls.last.$1, 'harness.remote.stream.close');
    expect(host.calls.last.$2, {'streamId': 'presence'});
    await link.close(1000, 'test finished');
  });

  test('Host allowlist refusal stays visible without a retry', () async {
    final host = _Rpc({});
    await expectLater(
      DshRpc(_carrier(host)).call('deviceHub/requestLogout', {'deviceId': 'target'}),
      throwsA(isA<DshRemoteException>().having((error) => error.code, 'code', 'METHOD_NOT_ALLOWED')),
    );
    expect(host.calls, hasLength(1));
  });
}

class _Rpc implements RemoteRpcClient {
  _Rpc(this.allowed);
  final Set<String> allowed;
  final calls = <(String, Map<String, Object?>)>[];
  final _done = Completer<SecureChannelClosed>();
  final _events = StreamController<RemoteEvent>.broadcast();

  @override
  Future<SecureChannelClosed> get done => _done.future;
  @override
  Stream<RemoteEvent> get events => _events.stream;
  @override
  bool get isClosed => _done.isCompleted;

  @override
  Future<Object?> call(String method, Object? params, {Duration? timeout}) async {
    final request = params! as Map<String, Object?>;
    calls.add((method, request));
    if (method == 'harness.remote.stream.close') return null;
    if (!allowed.contains(request['endpoint'])) {
      throw const RemoteRpcException('METHOD_NOT_ALLOWED', 'This Host does not expose the endpoint.');
    }
    return {'ok': true, 'value': <String, Object?>{}};
  }

  @override
  Future<void> close() async {
    if (isClosed) return;
    _done.complete(const SecureChannelClosed('CLIENT_CLOSED', 'test finished', retryable: false));
    await _events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
