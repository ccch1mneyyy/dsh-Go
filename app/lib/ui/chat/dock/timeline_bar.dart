// The Timeline bar above the composer, after DSH 0.3's experimental
// `dsh-timeline` progress bar: the plan the agent keeps for a long task, how
// far it has got, and a tap for the task tree and the timed reports.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/session_detail_state.dart';
import '../../../state/timeline_state.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import 'dock_pill.dart';
import 'timeline_sheet.dart';

/// The Timeline bar's slot: 0 high while the session has no task tree.
class TimelineDockSlot extends ConsumerWidget {
  const TimelineDockSlot({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tree = ref.watch(sessionPanelsProvider(sessionId).select((p) => p.timeline?.shown));
    return DockSlot(
      key: const ValueKey('timeline'),
      child: tree == null ? null : TimelineBar(tree: tree, onTap: () => showTimelineSheet(context, sessionId)),
    );
  }
}

/// 「⌥ 时间线 迁移登录接口 42% ▰▰▱▱ ⋯」: the shown tree's title, its weighted
/// completion and the four-part bar.
class TimelineBar extends StatelessWidget {
  const TimelineBar({super.key, required this.tree, this.onTap});

  final TimelineTree tree;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final dsh = DshColors.of(context);
    final measure = measureTimeline(tree)[null];
    final percent = timelinePercent(measure?.progress ?? 0);
    return Semantics(
      button: onTap != null,
      label: l10n.chatTimelineSemantics(tree.title, percent),
      excludeSemantics: true,
      onTap: onTap,
      child: GlassSurface(
        tier: GlassTier.chrome,
        borderRadius: DockMetrics.shape,
        grouped: true,
        onTap: onTap,
        child: DockRow(
          leading: DockGlyph.icon(AppIcons.timeline, color: colors.onSurfaceVariant),
          content: Row(
            children: [
              Text(l10n.chatTimeline, style: DockText.title(context)),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  tree.title,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: DockText.detail(context),
                ),
              ),
            ],
          ),
          accessory: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(percent, style: AppType.tabular(DockText.detail(context, color: dsh.textTertiary))),
              const SizedBox(width: 6),
              TimelineSegments(parts: measure?.parts ?? const {'pending': 1}, width: 36),
            ],
          ),
          trailing: DockGlyph(
            child: Icon(AppIcons.more, size: DockGlyph.iconSize, color: dsh.textTertiary),
          ),
        ),
      ),
    );
  }
}

/// 「42%」, a whole percent; under 1% of real work still reads 1%, and only a
/// finished plan reads 100%.
String timelinePercent(double progress) {
  if (progress >= 1) return '100%';
  if (progress <= 0) return '0%';
  return '${(progress * 100).floor().clamp(1, 99)}%';
}

/// The four-part bar: done, in progress, not started, blocked.
class TimelineSegments extends StatelessWidget {
  const TimelineSegments({super.key, required this.parts, this.width, this.height = DockProgressLine.thickness});

  final Map<String, double> parts;

  /// Null fills the width given.
  final double? width;
  final double height;

  static Color colorOf(BuildContext context, String part, {required bool finished}) {
    final colors = Theme.of(context).colorScheme;
    final dsh = DshColors.of(context);
    return switch (part) {
      'done' => finished ? dsh.success : colors.primary,
      'active' => colors.primary.withValues(alpha: 0.4),
      'blocked' => dsh.warning,
      _ => colors.onSurface.withValues(alpha: 0.10),
    };
  }

  @override
  Widget build(BuildContext context) {
    final finished = (parts['done'] ?? 0) >= 1;
    final track = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.10);
    return SizedBox(
      width: width,
      height: height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(height / 2),
        child: ColoredBox(
          color: track,
          child: Row(
            children: [
              for (final part in timelineSegments)
                if ((parts[part] ?? 0) > 0)
                  Flexible(
                    flex: ((parts[part]! * 1000).round()).clamp(1, 1000),
                    child: ColoredBox(color: colorOf(context, part, finished: finished)),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
