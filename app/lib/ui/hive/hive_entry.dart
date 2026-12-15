// The way into the hive from the list of agents: what they are up to together, in a line.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_map.dart' show HiveTint;
import 'hive_page.dart';

class HiveEntry extends ConsumerWidget {
  const HiveEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, model = ref.watch(hiveProvider);
    // With nobody to see there is nothing to enter.
    if (model.agents == 0) return const SizedBox.shrink();
    final room = model.rooms.where((room) => room.question != null).firstOrNull ?? model.rooms.firstOrNull;
    final (status, mine) = room == null
        ? (l10n.hiveSubtitle, false)
        : roomStatus(l10n, room, model, DateTime.now().millisecondsSinceEpoch);
    final marks = [
      for (final cell in model.cells.values)
        if (!cell.isYou) (agent: cell.agent, name: cell.name),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: HivePane(
        onTap: () => unawaited(Navigator.of(context).push(HivePage.route())),
        label: '${l10n.hiveTitle}，$status',
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 13, 14, 13),
          child: Row(
            spacing: 12,
            children: [
              Icon(AppIcons.hive, size: 24, color: HiveTint.of(context).honey),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.hiveTitle, style: theme.textTheme.titleMedium),
                    Text(
                      status,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: mine ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              HiveMarkStack(marks, size: 22),
              Icon(AppIcons.disclosure, size: 15, color: DshColors.of(context).textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}
