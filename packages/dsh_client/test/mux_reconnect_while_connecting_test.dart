import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

class _GatedCarrier extends DshCarrier {
  final List<Completer<DshMuxLink>> openGates = [];
  final List<_TestLink> links = [];
  int openAttempts = 0;
  int closedLinks = 0;

  @override
  String get kind => 'gated';

  @override
  DshTracer? get tracer => null;

  @override
  bool get supportsUplink => true;

  @override
  bool allowsEndpoint(String endpoint) => true;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      const RpcError(DshRemoteException('NOT_FOUND', 'unused'));

  @override
  Future<DshMuxLink> openLink(MuxOptions options) {
    openAttempts++;
    final gate = Completer<DshMuxLink>();
    openGates.add(gate);
    return gate.future;
  }

  _TestLink createLink() {
    final link = _TestLink(this);
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

class _TestLink implements DshMuxLink {
  _TestLink(this.carrier);
  final _GatedCarrier carrier;
  late DshMuxFrameHandler onFrame;
  late DshMuxLossHandler onLost;
  bool closed = false;

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    this.onFrame = onFrame;
    this.onLost = onLost;
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      scheduleMicrotask(
        () => onFrame({
          'type': 'item',
          'streamId': streamId,
          'value': {'type': 'ready', 'clientId': 'c-${carrier.openAttempts}'},
        }),
      );
    }
  }

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}

  @override
  void cancel(String streamId) {}

  @override
  Future<void> close(int code, String reason) async {
    if (!closed) {
      closed = true;
      carrier.closedLinks++;
    }
  }
}

void main() {
  test('DshMux.reconnect called while openLink is in flight closes stale link and dials immediately', () async {
    final carrier = _GatedCarrier();
    final mux = DshMux(
      carrier,
      options: const MuxOptions(
        readyTimeout: Duration(seconds: 2),
        // Intentionally long retry cap: verify reconnect bypasses backoff!
        retryCaps: [Duration(seconds: 30)],
      ),
    );
    addTearDown(mux.close);

    final readyFuture = mux.ready(timeout: const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(carrier.openAttempts, 1);

    // Network switch / manual reconnect happens while attempt 1 is stuck dialing.
    mux.reconnect();

    // Attempt 1 resolves with a stale link from the old network -> must be closed
    // immediately and attempt 2 must launch without waiting for 30s backoff.
    final staleLink = carrier.createLink();
    carrier.openGates[0].complete(staleLink);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(staleLink.closed, isTrue);
    expect(carrier.openAttempts, 2);

    final freshLink = carrier.createLink();
    carrier.openGates[1].complete(freshLink);
    final gen = await readyFuture;
    expect(gen.clientId, 'c-2');
    expect(mux.state, DshConnectionState.connected);
  });
}
