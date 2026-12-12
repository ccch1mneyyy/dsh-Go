// The Timeline sheet: the task tree the agent keeps (DSH 0.3 `dsh-timeline`)
// under an overview of the plan, and the timed reports on a rail. It follows
// the session live; editing the plan stays with the agent.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../state/session_detail_state.dart';
import '../../../state/timeline_state.dart';
import '../../common/app_sheet.dart';
import '../../common/expand_reveal.dart';
import '../../common/fade_in.dart';
import '../../common/segmented_pill.dart';
import '../../common/sheet_title_bar.dart';
import '../../forum/forum_widgets.dart' show forumAgo;
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import 'timeline_bar.dart';

Future<void> showTimelineSheet(BuildContext context, String sessionId) =>
    showAppSheet<void>(context, heightFactor: 0.88, builder: (_) => TimelineSheet(sessionId: sessionId));

enum _Tab { tasks, reports }

const _inset = SheetTitleBar.inset;

/// How far each level of the tree steps in.
const _indent = 22.0;

/// Where a row's status glyph is centred: from the row's top, and from the
/// left of its own level (the row's inset of 4, then half the 18 glyph slot).
const _glyphY = 19.0;
const _glyphX = 13.0;

String _ago(int millis) => millis <= 0 ? '' : forumAgo(DateTime.fromMillisecondsSinceEpoch(millis));

String _count(double value) => value == value.roundToDouble() ? '${value.round()}' : value.toStringAsFixed(1);

class TimelineSheet extends ConsumerStatefulWidget {
  const TimelineSheet({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<TimelineSheet> createState() => _TimelineSheetState();
}

class _TimelineSheetState extends ConsumerState<TimelineSheet> {
  _Tab _tab = _Tab.tasks;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final view = ref.watch(sessionPanelsProvider(widget.sessionId).select((p) => p.timeline));
    final tree = view?.shown;
    final reports = [...?view?.reports]..sort((a, b) => b.end.compareTo(a.end));
    final tab = reports.isEmpty ? _Tab.tasks : _tab;
    final leaves = tree == null ? 0 : (measureTimeline(tree)[null]?.leaves.values.fold(0, (a, b) => a + b) ?? 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetTitleBar(l10n.chatTimeline),
        if (reports.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, 0, _inset, 10),
            child: SegmentedPill<_Tab>(
              segments: [
                PillSegment(_Tab.tasks, leaves > 0 ? '${l10n.chatTimelineTasks} $leaves' : l10n.chatTimelineTasks),
                PillSegment(_Tab.reports, '${l10n.chatTimelineReports} ${reports.length}'),
              ],
              selected: tab,
              onChanged: (value) {
                Feel.tick();
                setState(() => _tab = value);
              },
            ),
          ),
        Expanded(
          child: AnimatedSwitcher(
            duration: AppMotion.of(context, AppMotion.standard),
            switchInCurve: AppMotion.enter,
            switchOutCurve: AppMotion.exit,
            transitionBuilder: (child, animation) {
              // Tasks come in from the left, reports from the right.
              final from = child.key == const ValueKey(_Tab.tasks) ? -0.04 : 0.04;
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween(begin: Offset(from, 0), end: Offset.zero).animate(animation),
                  child: child,
                ),
              );
            },
            child: switch (tab) {
              _Tab.tasks when tree == null => Center(
                key: const ValueKey(_Tab.tasks),
                child: Text(l10n.chatTimelineEmpty, style: TextStyle(color: DshColors.of(context).textTertiary)),
              ),
              _Tab.tasks => _TaskTree(
                key: const ValueKey(_Tab.tasks),
                tree: tree!,
                asks: reports.firstOrNull?.userActions ?? const [],
              ),
              _Tab.reports => _Reports(key: const ValueKey(_Tab.reports), reports: reports),
            },
          ),
        ),
      ],
    );
  }
}

// ── Tasks ────────────────────────────────────────────────────────────────────

/// A row of the flattened tree and what its connectors need to know.
typedef _Line = ({
  TimelineTask task,
  int depth,

  /// For each level above the parent's, whether that branch carries on below this row.
  List<bool> trail,

  /// The last of its siblings: its elbow ends here.
  bool last,
  bool group,

  /// Under a folded group.
  bool hidden,
});

class _TaskTree extends StatefulWidget {
  const _TaskTree({super.key, required this.tree, required this.asks});

  final TimelineTree tree;

  /// What the latest report asks of the person.
  final List<String> asks;

  @override
  State<_TaskTree> createState() => _TaskTreeState();
}

class _TaskTreeState extends State<_TaskTree> {
  /// Details open on these leaves.
  final _open = <String>{};

  /// Groups folded shut; finished groups start that way.
  late final Set<String> _folded = {
    for (final MapEntry(:key, :value) in measureTimeline(widget.tree).entries)
      if (key != null && value.status == 'done' && widget.tree.childrenOf(key).isNotEmpty) key,
  };

  final _current = GlobalKey();

  @override
  void initState() {
    super.initState();
    // Bring the task being worked on into view, if the tree runs past the screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _current.currentContext;
      if (!mounted || row == null || !row.mounted) return;
      Scrollable.ensureVisible(
        row,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: AppMotion.of(context, AppMotion.slow),
        curve: AppMotion.glide,
      );
    });
  }

  void _toggle(Set<String> set, String id) {
    Feel.tick();
    setState(() => set.contains(id) ? set.remove(id) : set.add(id));
  }

  @override
  Widget build(BuildContext context) {
    final tree = widget.tree;
    final measures = measureTimeline(tree);
    final lines = <_Line>[];
    void walk(String? parent, int depth, List<bool> trail, bool hidden) {
      final children = tree.childrenOf(parent);
      for (final (i, task) in children.indexed) {
        final last = i == children.length - 1;
        final group = tree.childrenOf(task.id).isNotEmpty;
        lines.add((task: task, depth: depth, trail: trail, last: last, group: group, hidden: hidden));
        walk(task.id, depth + 1, [...trail, !last], hidden || _folded.contains(task.id));
      }
    }

    walk(null, 0, const [], false);
    final working = tree.working;
    final current = working.firstOrNull?.id;
    final shares = <String, double>{};
    for (final parent in {null, ...tree.tasks.map((t) => t.id)}) {
      final siblings = tree.childrenOf(parent);
      final sum = siblings.fold(0.0, (a, t) => a + t.timeShare);
      for (final task in siblings) {
        shares[task.id] = sum > 0 ? task.timeShare / sum : 0;
      }
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(_inset, 4, _inset, 40),
      children: [
        FadeSlideIn(
          child: _Overview(tree: tree, measure: measures[null], working: working, asks: widget.asks),
        ),
        const SizedBox(height: 18),
        for (final (i, line) in lines.indexed)
          FadeSlideIn(
            key: ValueKey(line.task.id),
            index: i + 1,
            child: ExpandReveal(
              open: !line.hidden,
              child: _TaskRow(
                key: line.task.id == current ? _current : null,
                line: line,
                measure: measures[line.task.id],
                share: shares[line.task.id] ?? 0,
                current: line.task.id == current,
                open: line.group ? !_folded.contains(line.task.id) : _open.contains(line.task.id),
                onTap: () => _toggle(line.group ? _folded : _open, line.task.id),
              ),
            ),
          ),
      ],
    );
  }
}

/// The plan at a glance: a ring of the four parts round the percentage, the
/// title and description, the bar with a legend of counts, then what is
/// being worked on and what is stuck. A faint glow sits behind the ring.
class _Overview extends StatelessWidget {
  const _Overview({required this.tree, required this.measure, required this.working, required this.asks});

  final TimelineTree tree;
  final TimelineMeasure? measure;
  final List<TimelineTask> working;
  final List<String> asks;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final m = measure;
    final parts = m?.parts ?? const <String, double>{};
    final progress = m?.progress ?? 0;
    final finished = progress >= 1;
    final total = m?.leaves.values.fold(0, (a, b) => a + b) ?? 0;
    final small = theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary);
    final labels = {
      'done': l10n.chatTimelineDone,
      'active': l10n.chatTimelineActive,
      'pending': l10n.chatTimelinePending,
      'blocked': l10n.chatTimelineBlocked,
    };
    final blocked = [
      for (final task in tree.tasks)
        if (task.status == 'blocked') task,
    ];
    final updated = _ago(tree.updatedAt);
    final accent = finished ? dsh.success : colors.primary;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.45), width: 0.6),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
            // The glow behind the ring: one soft wash of the accent, no more.
            Positioned(
              left: -60,
              top: -70,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: AppMotion.of(context, AppMotion.slow),
                  width: 230,
                  height: 230,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(colors: [accent.withValues(alpha: 0.14), accent.withValues(alpha: 0)]),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      TimelineRing(
                        parts: parts,
                        size: 72,
                        stroke: 6,
                        reveal: true,
                        child: TimelinePercent(
                          progress: progress,
                          signScale: 0.55,
                          style: AppType.tabular(
                            theme.textTheme.titleLarge!.copyWith(
                              fontWeight: FontWeight.w600,
                              color: finished ? dsh.success : colors.onSurface,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tree.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium!.copyWith(fontWeight: FontWeight.w600, height: 1.3),
                            ),
                            if (tree.description.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                tree.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary, height: 1.4),
                              ),
                            ],
                            const SizedBox(height: 6),
                            Text(
                              [
                                l10n.chatTimelineTaskCount(total),
                                if (updated.isNotEmpty) l10n.chatTimelineUpdated(updated),
                              ].join(' · '),
                              style: AppType.tabular(small),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TimelineSegments(parts: parts, height: 6, breathe: true),
                  const SizedBox(height: 9),
                  Wrap(
                    spacing: 14,
                    runSpacing: 4,
                    children: [
                      for (final part in timelineSegments)
                        if ((m?.leaves[part] ?? 0) > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(2),
                                  color: timelinePartColor(context, part, finished: finished),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(labels[part]!, style: small),
                              const SizedBox(width: 3),
                              Text(
                                '${m!.leaves[part]}',
                                style: AppType.tabular(
                                  small.copyWith(color: colors.onSurfaceVariant, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                    ],
                  ),
                  if (working.isNotEmpty || blocked.isNotEmpty || asks.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Divider(height: 1, thickness: 0.6, color: colors.outlineVariant.withValues(alpha: 0.5)),
                    const SizedBox(height: 10),
                    if (working.isNotEmpty)
                      _Fact(
                        glyph: const _Pulse(size: 8),
                        label: l10n.chatTimelineNow,
                        text: working.first.title,
                        extra: [
                          if (working.first.total > 1) '${_count(working.first.done)}/${_count(working.first.total)}',
                          if (working.length > 1) '+${working.length - 1}',
                        ].join('  '),
                      ),
                    if (working.isNotEmpty && blocked.isNotEmpty) const SizedBox(height: 6),
                    if (blocked.isNotEmpty)
                      _Fact(
                        glyph: Icon(AppIcons.error, size: 12, color: dsh.warning),
                        label: l10n.chatTimelineBlocked,
                        labelColor: dsh.warning,
                        text: blocked.first.note.isEmpty
                            ? blocked.first.title
                            : '${blocked.first.title} · ${blocked.first.note}',
                        extra: blocked.length > 1 ? '+${blocked.length - 1}' : '',
                      ),
                    if (asks.isNotEmpty && (working.isNotEmpty || blocked.isNotEmpty)) const SizedBox(height: 6),
                    if (asks.isNotEmpty)
                      _Fact(
                        glyph: Icon(AppIcons.info, size: 12, color: colors.primary),
                        label: l10n.chatTimelineAsk,
                        labelColor: colors.primary,
                        text: asks.first,
                        extra: asks.length > 1 ? '+${asks.length - 1}' : '',
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「● 正在做  错误码映射        2/5」 in the overview.
class _Fact extends StatelessWidget {
  const _Fact({required this.glyph, required this.label, required this.text, this.extra = '', this.labelColor});

  final Widget glyph;
  final String label;
  final String text;
  final String extra;
  final Color? labelColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    return Row(
      children: [
        SizedBox(width: 14, child: Center(child: glyph)),
        const SizedBox(width: 6),
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: theme.textTheme.labelSmall!.copyWith(
              color: labelColor ?? dsh.textTertiary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: AppMotion.of(context, AppMotion.standard),
            layoutBuilder: (current, previous) =>
                Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
            child: Text(
              text,
              key: ValueKey(text),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurface),
            ),
          ),
        ),
        if (extra.isNotEmpty) ...[
          const SizedBox(width: 8),
          Text(extra, style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary))),
        ],
      ],
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.line,
    required this.measure,
    required this.share,
    required this.current,
    required this.open,
    required this.onTap,
  });

  final _Line line;
  final TimelineMeasure? measure;

  /// Its part of the parent's weight, 0–1.
  final double share;

  /// The task being worked on right now.
  final bool current;

  /// A group unfolded, or a leaf's details shown.
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final task = line.task;
    final group = line.group;
    final status = measure?.status ?? task.status;
    final finished = status == 'done';
    final progress = measure?.progress ?? 0;
    final small = theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary, height: 1.45);
    final tiny = AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary));
    final extra = [
      if (task.description.isNotEmpty && !group) task.description,
      if (task.note.isNotEmpty && status != 'blocked') task.note,
      if (task.details.isNotEmpty) task.details,
    ];
    final meta = [
      if (share > 0 && share < 1) l10n.chatTimelineShare('${(share * 100).round()}%'),
      if (task.updatedAt > 0) l10n.chatTimelineUpdated(_ago(task.updatedAt)),
    ].join(' · ');
    final tappable = group || extra.isNotEmpty || meta.isNotEmpty;
    // The caret marks what folds or has more to read; the time and share alone show on a tap.
    final caret = group || extra.isNotEmpty;
    final duration = AppMotion.of(context, AppMotion.standard);
    return CustomPaint(
      painter: _Connectors(
        depth: line.depth,
        trail: line.trail,
        last: line.last,
        trunk: group && open,
        color: colors.outlineVariant.withValues(alpha: 0.7),
      ),
      child: Padding(
        padding: EdgeInsets.only(left: line.depth * _indent),
        child: InkWell(
          onTap: tappable ? onTap : null,
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.std,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: current ? 0.07 : 0),
              borderRadius: BorderRadius.circular(12),
            ),
            padding: const EdgeInsets.fromLTRB(4, 9, 8, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 18,
                  height: 20,
                  child: Center(
                    child: _StatusGlyph(status: status, progress: progress, current: current),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: AnimatedDefaultTextStyle(
                              duration: duration,
                              style: theme.textTheme.bodyMedium!.copyWith(
                                color: finished ? dsh.textTertiary : colors.onSurface,
                                fontWeight: current || group ? FontWeight.w600 : FontWeight.w400,
                                height: 1.35,
                              ),
                              child: Text(task.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                          if (task.priority case final priority?) ...[
                            const SizedBox(width: 6),
                            Padding(padding: const EdgeInsets.only(top: 1), child: _PriorityTag(priority)),
                          ],
                          const SizedBox(width: 8),
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: group
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (!finished) ...[
                                        TimelineSegments(parts: measure?.parts ?? const {}, width: 34, height: 4),
                                        const SizedBox(width: 6),
                                      ],
                                      if (!finished) TimelinePercent(progress: progress, style: tiny),
                                    ],
                                  )
                                : task.total > 1 && !finished
                                ? Text('${_count(task.done)}/${_count(task.total)}', style: tiny)
                                : const SizedBox.shrink(),
                          ),
                          if (caret) ...[
                            const SizedBox(width: 4),
                            AnimatedRotation(
                              turns: open ? 0.5 : 0,
                              duration: duration,
                              curve: AppMotion.glide,
                              child: Icon(AppIcons.expand, size: 12, color: dsh.textTertiary.withValues(alpha: 0.75)),
                            ),
                          ],
                        ],
                      ),
                      if (group && task.description.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(task.description, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                        ),
                      if (status == 'blocked' && task.note.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(l10n.chatTimelineBlockedBy(task.note), style: small.copyWith(color: dsh.warning)),
                        ),
                      if (!group)
                        ExpandReveal(
                          open: open,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 6,
                              children: [
                                for (final text in extra) SelectableText(text, style: small),
                                if (meta.isNotEmpty) Text(meta, style: tiny),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The task's state as a glyph that turns over when it changes (a finished
/// one pops in). Work in progress, a task or a whole group, is a thin ring
/// that fills; the task being worked on sends out a slow ripple.
class _StatusGlyph extends StatelessWidget {
  const _StatusGlyph({required this.status, required this.progress, required this.current});

  final String status;
  final double progress;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dsh = DshColors.of(context);
    final Widget glyph = switch (status) {
      'done' => Icon(AppIcons.done, size: 15, color: dsh.success),
      'active' => Stack(
        alignment: Alignment.center,
        children: [
          if (current) const _Pulse(size: 14, ripple: true),
          TweenAnimationBuilder<double>(
            tween: Tween(end: progress),
            duration: AppMotion.of(context, AppMotion.emphasized),
            curve: AppMotion.glide,
            builder: (context, value, _) => CustomPaint(
              size: const Size.square(14),
              painter: _Ring(value: value, color: colors.primary),
            ),
          ),
        ],
      ),
      'paused' => Icon(AppIcons.paused, size: 15, color: dsh.textTertiary),
      'blocked' => Icon(AppIcons.error, size: 15, color: dsh.warning),
      _ => CustomPaint(
        size: const Size.square(14),
        painter: _Ring(value: 0, color: dsh.textTertiary.withValues(alpha: 0.8)),
      ),
    };
    return AnimatedSwitcher(
      duration: AppMotion.of(context, AppMotion.emphasized),
      transitionBuilder: (child, animation) => ScaleTransition(
        scale: Tween(begin: 0.3, end: 1.0).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutBack)),
        child: FadeTransition(opacity: animation, child: child),
      ),
      child: KeyedSubtree(key: ValueKey(status), child: glyph),
    );
  }
}

/// A primary dot that breathes, or (as [ripple]) a ring that spreads and
/// fades behind a glyph. Still when animations are off.
class _Pulse extends StatefulWidget {
  const _Pulse({required this.size, this.ripple = false});

  final double size;
  final bool ripple;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final AnimationController _t = AnimationController(vsync: this, duration: AppMotion.breath);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _t.stop();
    } else if (!_t.isAnimating) {
      widget.ripple ? _t.repeat() : _t.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: _t,
      builder: (context, _) {
        final t = Curves.easeOut.transform(_t.value);
        if (widget.ripple) {
          return Transform.scale(
            scale: 1 + 0.9 * t,
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: primary.withValues(alpha: 0.22 * (1 - t)),
              ),
            ),
          );
        }
        return Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: primary,
            boxShadow: [
              BoxShadow(
                color: primary.withValues(alpha: 0.18 + 0.3 * t),
                blurRadius: 2 + 5 * t,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A hairline track with a round-capped arc from twelve o'clock.
class _Ring extends CustomPainter {
  const _Ring({required this.value, required this.color});

  final double value;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 1.6;
    const turn = 6.283185307179586;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawOval(rect, paint..color = color.withValues(alpha: value > 0 ? 0.22 : color.a));
    if (value <= 0) return;
    // A sliver is still a visible start.
    canvas.drawArc(rect, -turn / 4, value.clamp(0.06, 1.0) * turn, false, paint..color = color);
  }

  @override
  bool shouldRepaint(_Ring old) => old.value != value || old.color != color;
}

class _PriorityTag extends StatelessWidget {
  const _PriorityTag(this.priority);

  final String priority;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final urgent = priority == 'P0';
    final color = urgent ? dsh.warning : dsh.textTertiary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: urgent ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        priority,
        style: theme.textTheme.labelSmall!.copyWith(color: color, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// The tree's lines: a rounded elbow into each row from its parent's trunk,
/// the trunk carrying on past rows that have later siblings, the trunks of
/// higher levels passing by, and a new trunk dropping from an open group.
class _Connectors extends CustomPainter {
  const _Connectors({
    required this.depth,
    required this.trail,
    required this.last,
    required this.trunk,
    required this.color,
  });

  final int depth;
  final List<bool> trail;
  final bool last;
  final bool trunk;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.1
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    double x(int level) => level * _indent + _glyphX;
    // Higher trunks run straight through while their branch has more to come.
    for (var level = 0; level < depth - 1; level++) {
      if (trail[level + 1]) canvas.drawLine(Offset(x(level), 0), Offset(x(level), size.height), paint);
    }
    if (depth > 0) {
      const r = 6.0;
      final trunkX = x(depth - 1);
      final end = depth * _indent + 4 - 1;
      canvas.drawPath(
        Path()
          ..moveTo(trunkX, 0)
          ..lineTo(trunkX, _glyphY - r)
          ..quadraticBezierTo(trunkX, _glyphY, trunkX + r, _glyphY)
          ..lineTo(end, _glyphY),
        paint,
      );
      if (!last) canvas.drawLine(Offset(trunkX, _glyphY - r), Offset(trunkX, size.height), paint);
    }
    if (trunk) {
      final own = x(depth);
      canvas.drawLine(Offset(own, _glyphY + 10), Offset(own, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_Connectors old) =>
      old.depth != depth || old.last != last || old.trunk != trunk || old.color != color || old.trail != trail;
}

// ── Reports ──────────────────────────────────────────────────────────────────

class _Reports extends StatelessWidget {
  const _Reports({super.key, required this.reports});

  /// Newest first.
  final List<TimelineReport> reports;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(_inset, 8, _inset, 40),
      children: [
        for (final (i, r) in reports.indexed)
          FadeSlideIn(
            key: ValueKey(r.id),
            index: i,
            child: _ReportEntry(report: r, first: i == 0, last: i == reports.length - 1),
          ),
      ],
    );
  }
}

/// One report on the rail: a dot (filled and haloed for the latest), the
/// period it covers, then what moved, what is unsure and what needs you.
class _ReportEntry extends StatelessWidget {
  const _ReportEntry({required this.report, required this.first, required this.last});

  final TimelineReport report;
  final bool first;
  final bool last;

  static const _rail = 22.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final small = theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary);
    final body = theme.textTheme.bodyMedium!.copyWith(height: 1.5);
    final start = DateTime.fromMillisecondsSinceEpoch(report.start);
    final end = DateTime.fromMillisecondsSinceEpoch(report.end);
    final sameDay = start.year == end.year && start.month == end.month && start.day == end.day;
    final clock = DateFormat.Hm(l10n.localeName);
    final day = DateFormat.Md(l10n.localeName);
    final when = sameDay
        ? '${day.format(start)} ${clock.format(start)} – ${clock.format(end)}'
        : '${day.format(start)} ${clock.format(start)} – ${day.format(end)} ${clock.format(end)}';
    final minutes = ((report.end - report.start) / 60000).round();
    final period = minutes >= 60 && minutes % 60 == 0
        ? l10n.chatTimelineReportHours(minutes ~/ 60)
        : l10n.chatTimelineReportMinutes(minutes);
    final line = colors.outlineVariant.withValues(alpha: 0.6);
    // Summaries of longer periods carry a larger dot.
    final dot = report.level > 0 ? 11.0 : 9.0;

    Widget lines(List<String> items, Color mark) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        for (final text in items)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 9, right: 10),
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: mark),
                ),
              ),
              Expanded(child: SelectableText(text, style: body)),
            ],
          ),
      ],
    );

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _rail,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                // The rail runs through the dots and stops at the oldest.
                Positioned(
                  top: first ? 7 : 0,
                  bottom: last ? null : 0,
                  height: last ? 7 : null,
                  child: Container(width: 1, color: line),
                ),
                if (first) const Positioned(top: 0, child: _Pulse(size: 14, ripple: true)),
                Positioned(
                  top: 7 - dot / 2,
                  child: Container(
                    width: dot,
                    height: dot,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: first ? colors.primary : theme.scaffoldBackgroundColor,
                      border: Border.all(color: first ? colors.primary : line, width: 1.5),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        period,
                        style: small.copyWith(
                          color: first ? colors.primary : dsh.textTertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(when, style: AppType.tabular(small))),
                    ],
                  ),
                  const SizedBox(height: 8),
                  lines(report.progress, colors.onSurfaceVariant.withValues(alpha: 0.45)),
                  if (report.uncertainties.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(l10n.chatTimelineUncertain, style: small),
                    const SizedBox(height: 4),
                    lines(report.uncertainties, dsh.textTertiary),
                  ],
                  if (report.userActions.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                      decoration: BoxDecoration(
                        color: dsh.warningContainer.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: dsh.warning.withValues(alpha: 0.2), width: 0.6),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.chatTimelineForYou,
                            style: small.copyWith(color: dsh.warning, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          lines(report.userActions, dsh.warning),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
