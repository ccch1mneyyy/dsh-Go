import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'chat_state.dart';
import 'connection_state.dart';
import 'plugins_state.dart';
import 'sessions_state.dart';

/// Older Forge bundles have a different, incompatible worktree owner.
final worktreeClientProvider = Provider.autoDispose<DshClient?>((ref) {
  final connection = ref.watch(activeConnectionProvider).value;
  if (connection == null || !connection.hasDsh || !connection.client.supportsEndpoint('worktreeUi/follow')) return null;
  final enabled = ref.watch(
    installedPluginsProvider.select(
      (plugins) =>
          plugins.value?.any(
            (bundle) =>
                bundle.enabled &&
                bundle.error == null &&
                bundle.rows.any((row) => row.moduleName == '@deepseek-ai/dsh-client-ui-worktree'),
          ) ==
          true,
    ),
  );
  return enabled ? connection.client : null;
});

/// Opening the worktree stream resumes the agent. Let history open it first
/// and share one subscription between the dock and the sheet.
final sessionWorktreeProvider = StreamProvider.autoDispose.family<WorktreeSnapshot, String>((ref, id) {
  final client = ref.watch(worktreeClientProvider);
  if (client == null ||
      ref.watch(currentSessionProvider) != id ||
      !ref.watch(chatProvider(id).select((chat) => chat.controlReady))) {
    return const Stream.empty();
  }
  // A terminal may switch branches or remove a worktree while the app is
  // in the background. The dock still needs updates with its sheet closed.
  final listener = AppLifecycleListener(
    onResume: () async {
      try {
        await client.revisitWorktree(id);
      } on DshException {
        if (ref.mounted) ref.invalidateSelf();
      }
    },
  );
  ref.onDispose(listener.dispose);
  return client.watchWorktree(id);
}, retry: (_, _) => null);

final worktreeBasesProvider = FutureProvider.autoDispose.family<List<WorktreeBase>, (String, String)>((ref, key) async {
  final (id, query) = key;
  final client = ref.watch(worktreeClientProvider);
  if (client == null || ref.watch(currentSessionProvider) != id) return const [];
  return client.worktreeBases(id, query: query);
}, retry: (_, _) => null);
