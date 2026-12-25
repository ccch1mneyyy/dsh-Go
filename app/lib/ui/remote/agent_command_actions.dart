import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../providers/provider_widgets.dart' show FormSmallButton;
import '../terminal/terminal_open.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Installation hints are host-authored instructions, not shell input. Only
/// these built-in manual installs get a terminal action; other backends keep
/// their instructions (including custom or localized text) selectable.
class AgentManualInstallHelp extends StatelessWidget {
  const AgentManualInstallHelp({super.key, required this.backend});

  final AgentBackendInfo backend;

  static const _npmPackages = {
    'acp:gemini': '@google/gemini-cli',
    'acp:opencode': 'opencode-ai',
    'acp:qwen': '@qwen-code/qwen-code',
    'acp:dsh': '@deepseek-ai/dsh',
  };

  @override
  Widget build(BuildContext context) {
    final package = _npmPackages[backend.id];
    final hint = backend.hint;
    if (package == null && (hint == null || hint.isEmpty)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hint != null && hint.isNotEmpty) SelectableText(hint),
          if (package != null) ...[
            if (hint != null && hint.isNotEmpty) const SizedBox(height: 8),
            AgentCommandActions._manualInstall('npm i -g $package'),
          ],
        ],
      ),
    );
  }
}

/// An actual Host-side command, shared by copy and terminal prefill.
class AgentCommandActions extends ConsumerWidget {
  const AgentCommandActions.signIn({super.key, required this.command});
  const AgentCommandActions._manualInstall(this.command);

  final String command;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
          shape: AppShape.card,
          child: InkWell(
            customBorder: AppShape.card,
            onTap: () {
              Feel.tick();
              unawaited(Clipboard.setData(ClipboardData(text: command)));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(context.l10n.commonCopied)));
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(
                children: [
                  Expanded(child: SelectableText(command, style: AppType.monoSmall())),
                  const SizedBox(width: 8),
                  Icon(AppIcons.copy, size: 18, color: DshColors.of(context).textTertiary),
                ],
              ),
            ),
          ),
        ),
        // Typed into the terminal for them; Enter is theirs to press.
        FormSmallButton(
          label: context.l10n.terminalRunThere,
          onPressed: () => unawaited(openTerminal(context, ref, command: command)),
        ),
      ],
    );
  }
}
