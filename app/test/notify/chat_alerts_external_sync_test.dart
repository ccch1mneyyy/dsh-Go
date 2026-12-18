import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/notify_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

SessionSummary externalColdSession(String id, {DateTime? updatedAt}) => SessionSummary.fromJson({
  'sessionId': id,
  'updatedAt': (updatedAt ?? DateTime.utc(2026, 12, 18, 9, 12, 47)).millisecondsSinceEpoch,
  'running': false,
  'blank': false,
  'agentAvailable': false,
  'cwd': r'D:\code\workspace-a',
});

void main() {
  test('computer host polls and alerts for external Desktop turn completions even with frozen updatedAt', () async {
    final source = FakeAlertSource();
    final alerts = <ChatAlert>[];
    final createdAt = DateTime.utc(2026, 12, 18, 9, 12, 47);

    // Pre-existing external session already completed turn 1 before connect: initial seed must not alert.
    source.sessions = [
      session('normal-1', title: 'Normal'),
      externalColdSession('ext-1', updatedAt: createdAt),
    ];
    source.outcomes['ext-1'] = outcome(10, 'completed', reply: 'Earlier desktop turn', title: 'Desktop Chat');

    final tracker = HostAlertTracker(
      host: const HostRef.computer('pc-win'),
      source: source,
      onAlert: alerts.add,
      onWithdraw: (_, _, _) {},
      onSessionGone: (_, _) {},
      announceDelay: Duration.zero,
      externalPollInterval: const Duration(milliseconds: 80),
    )..start();
    addTearDown(tracker.dispose);

    await settle();
    expect(alerts, isEmpty, reason: 'initial seed records turn 1 seq without false-alerting');
    expect(source.lastTurnCalls.toSet(), {'ext-1'}, reason: 'normal indexed session is never probed');

    // User sends turn 2 in DSH Desktop: updatedAt stays frozen at createdAt and no SessionStatusEvent arrives.
    source.outcomes['ext-1'] = outcome(22, 'completed', reply: 'Second turn finished in Desktop', title: 'Desktop Chat');
    for (var i = 0; i < 20 && alerts.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    await settle();

    expect(alerts, hasLength(1));
    expect(alerts.single.sessionId, 'ext-1');
    expect(alerts.single.kind, AlertKind.done);
    expect(alerts.single.text, '已完成 · Second turn finished in Desktop');

    // Further polls without a new turn seq must not emit duplicate alerts.
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await settle();
    expect(alerts, hasLength(1));
  });

  test('new external Desktop session alerts once turn/end lands after starting in-progress', () async {
    final source = FakeAlertSource()..sessions = [session('normal-1', title: 'Normal')];
    final alerts = <ChatAlert>[];
    final tracker = HostAlertTracker(
      host: const HostRef.computer('pc-win'),
      source: source,
      onAlert: alerts.add,
      onWithdraw: (_, _, _) {},
      onSessionGone: (_, _) {},
      announceDelay: Duration.zero,
      externalPollInterval: const Duration(milliseconds: 50),
    )..start();
    addTearDown(tracker.dispose);

    await settle();
    expect(alerts, isEmpty);

    // Session appears while turn 1 is still running (no turn/end yet -> lastTurn returns null).
    source.sessions = [
      session('normal-1', title: 'Normal'),
      externalColdSession('ext-new', updatedAt: DateTime.utc(2026, 12, 18, 9, 20)),
    ];
    source.outcomes['ext-new'] = null;
    for (var i = 0; i < 20 && !source.lastTurnCalls.contains('ext-new'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    await settle();
    expect(alerts, isEmpty);

    // Turn 1 completes while updatedAt stays frozen at 09:20.
    source.outcomes['ext-new'] = outcome(15, 'completed', reply: 'All set', title: 'New Desktop Chat');
    for (var i = 0; i < 20 && alerts.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    await settle();
    expect(alerts, hasLength(1));
    expect(alerts.single.sessionId, 'ext-new');
    expect(alerts.single.endSeq, 15);
  });

  test('external cold probes are capped to the 5 newest sessions', () async {
    final source = FakeAlertSource()
      ..sessions = [
        for (var i = 0; i < 8; i++)
          externalColdSession('ext-$i', updatedAt: DateTime.utc(2026, 12, 18, 9, i)),
      ];
    final alerts = <ChatAlert>[];
    final tracker = HostAlertTracker(
      host: const HostRef.computer('pc-win'),
      source: source,
      onAlert: alerts.add,
      onWithdraw: (_, _, _) {},
      onSessionGone: (_, _) {},
      announceDelay: Duration.zero,
      externalPollInterval: Duration.zero,
    )..start();
    addTearDown(tracker.dispose);

    await settle();
    expect(source.lastTurnCalls.toSet(), {'ext-7', 'ext-6', 'ext-5', 'ext-4', 'ext-3'});
    expect(alerts, isEmpty);
  });
}
