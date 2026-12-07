import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/pets/pet_mood.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/live_activity_state.dart';
import 'package:dsh_app/state/notify_state.dart';
import 'package:dsh_app/ui/chat/run_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 1, 1, 12);
  const a = HostRef.ssh('a'), b = HostRef.ssh('b');
  const focus = PetFocus(host: a, sessionId: 'same', title: 'Refactor', activity: PetActivity.working);
  test('the expanded step contains a task category and the capsule keeps a compact state', () {
    const activity = RunActivity(
      kind: ActivityKind.tool,
      title: 'Run',
      toolName: 'bash',
      detail: 'flutter test /private/project',
    );
    final step = harmonyTaskStep(activity);
    expect(step, appL10n.harmonyLiveTesting);
    final live = harmonyTaskActivity(
      PetSignals(
        lastInteraction: now,
        runs: [PetRun(a, 'same', since: now)],
        focus: focus,
      ),
      step,
    )!;
    expect(live.title, 'Refactor');
    expect(live.text, appL10n.harmonyLiveTesting);
    expect(live.chip, appL10n.commonRunning);
    expect(live.since, now);
    expect(live.target, const PetTarget(a, 'same'));
  });
  test('a background approval on another host owns the card and tap target', () {
    final live = harmonyTaskActivity(
      PetSignals(
        lastInteraction: now,
        runs: [
          PetRun(a, 'same', since: now),
          PetRun(b, 'same', title: 'Other host'),
        ],
        pending: const [PetPending(host: b, sessionId: 'same', key: 'approval')],
        focus: focus,
      ),
      'private step',
    )!;
    expect(live.target, const PetTarget(b, 'same'));
    expect(live.title, 'Other host');
    expect(live.text, appL10n.commonWaitingApproval);
    expect(live.kind, LiveKind.waiting);
    expect(live.eventId, isNull);
    expect(live.since, isNull);
  });
  test('idle removes the card regardless of the previous foreground state', () {
    expect(harmonyTaskActivity(PetSignals(lastInteraction: now, focus: focus), 'previous step'), isNull);
  });
  test('status distinguishes the actual selected native backend from ordinary fallback', () {
    final status = LiveSystemStatus.fromMap({
      'supported': true,
      'allowed': true,
      'backend': 'liveView',
      'ordinaryFallback': true,
    });
    expect(status.backend, 'liveView');
    expect(status.allowed, isTrue);
    expect(status.ordinaryFallback, isTrue);
  });
}
