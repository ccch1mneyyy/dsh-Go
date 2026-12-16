// Deleting an external agent's saved session: the Host owns the store, so the
// row goes only after the Host confirms.
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/agent_backend_state.dart';
import '../../common/app_dialog.dart';
import 'agent_session_list.dart' show AgentSessionRow, agentSessionsProvider;

/// Confirms and deletes [row]'s saved session on the Host. [cwd] names the
/// list showing it (null: every folder). Returns whether it was deleted.
Future<bool> deleteAgentSessionFlow(
  BuildContext context,
  WidgetRef ref,
  AgentSessionRow row, {
  required String? cwd,
  required String backendLabel,
}) async {
  final l10n = context.l10n;
  final title = row.session.title.isEmpty ? l10n.commonNewChat : row.session.title;
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      key: const ValueKey('agent-session-delete-confirmation'),
      title: Text(l10n.agentSessionDeleteTitle(title)),
      content: SingleChildScrollView(
        child: Text(
          [l10n.agentSessionDeleteWarning(backendLabel), if (row.running) l10n.agentSessionDeleteRunning].join('\n\n'),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
        FilledButton(
          key: const ValueKey('agent-session-delete-confirm'),
          style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
          onPressed: row.running ? null : () => Navigator.pop(dialog, true),
          child: Text(l10n.commonDelete),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return false;
  Feel.thud();
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await ref.read(agentChatProvider.notifier).deleteSession(row.session);
    if (!context.mounted) return true;
    await ref.read(agentSessionsProvider(cwd).notifier).remove(row.session.id);
    return true;
  } catch (error) {
    final detail = switch (error) {
      DshRemoteException(:final message) when message.isNotEmpty => message,
      _ => '$error',
    };
    if (context.mounted) {
      messenger?.showSnackBar(SnackBar(content: Text(l10n.agentSessionDeleteFailed(detail))));
    }
    return false;
  }
}
