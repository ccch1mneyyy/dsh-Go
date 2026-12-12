// After the Host restarts, the sessions that were mid-turn (DSH 0.3
// `dsh-session-auto-resume`): which can be picked up, which are coming back,
// and how earlier restarts went.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart' show activeConnectionProvider;

/// The active Host's recovery view; null when it has none to show or does
/// not offer one (an older Host, a tunnel without the endpoint).
final sessionAutoResumeProvider = StreamProvider.autoDispose<SessionAutoResumeView?>((ref) {
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  if (client == null) return Stream.value(null);
  return client.watchSessionAutoResume();
});

/// Whether [view] has anything worth a word in the drawer.
bool autoResumeWorthShowing(SessionAutoResumeView? view) =>
    view != null && (view.items.isNotEmpty || view.earlierRuns.any((run) => run.items.isNotEmpty));

const autoResumeAwaiting = 'awaiting-decision';
