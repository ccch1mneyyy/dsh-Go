// The Timeline sheet: the task tree the agent keeps (DSH 0.3 `dsh-timeline`),
// each task with its status, weighted progress and note, and the timed
// reports. It follows the session live; editing the plan stays with the agent.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../l10n/l10n.dart';
import '../../../state/session_detail_state.dart';
import '../../../state/timeline_state.dart';
import '../../common/app_sheet.dart';
import '../../common/segmented_pill.dart';
import '../../common/sheet_title_bar.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import 'timeline_bar.dart';

Future<void> showTimelineSheet(BuildContext context, String sessionId) =>
    showAppSheet<void>(context, heightFactor: 0.85, builder: (_) => TimelineSheet(sessionId: sessionId));

enum _Tab { tasks, reports }

class TimelineSheet extends ConsumerStatefulWidget {
  const TimelineSheet({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<TimelineSheet> createState() => _TimelineSheetState();
}

class _TimelineSheetState extends ConsumerState<TimelineSheet> {
  _Tab _tab = _Tab.tasks;
  final _open = <String>{};

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final view = ref.watch(sessionPanelsProvider(widget.sessionId).select((p) => p.timeline));
    final tree = view?.shown;
    final reports = [...?view?.reports]..sort((a, b) => b.end.compareTo(a.end));
    final measures = tree == null ? const <String?, TimelineMeasure>{} : measureTimeline(tree);
    final tab = reports.isEmpty ? _Tab.tasks : _tab;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetTitleBar(l10n.chatTimeline),
        if (reports.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
            child: SegmentedPill<_Tab>(
              segments: [
                PillSegment(_Tab.tasks, l10n.chatTimelineTasks),
                PillSegment(_Tab.reports, l10n.chatTimelineReports),
              ],
              selected: tab,
              onChanged: (value) => setState(() => _tab = value),
            ),
          ),
        Expanded(
          child: switch (tab) {
            _Tab.tasks when tree == null => Center(child: Text(l10n.chatTimelineEmpty)),
            _Tab.tasks => _TaskTree(
              tree: tree!,
              measures: measures,
              open: _open,
              onToggle: (id) => setState(() => _open.contains(id) ? _open.remove(id) : _open.add(id)),
            ),
            _Tab.reports => _Reports(reports: reports),
          },
        ),
      ],
    );
  }
}

class _TaskTree extends StatelessWidget {
  const _TaskTree({required this.tree, required this.measures, required this.open, required this.onToggle});

  final TimelineTree tree;
  final Map<String?, TimelineMeasure> measures;
  final Set<String> open;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final whole = measures[null];
    final rows = <(TimelineTask, int)>[];
    void walk(String? parent, int depth) {
      for (final task in tree.childrenOf(parent)) {
        rows.add((task, depth));
        walk(task.id, depth + 1);
      }
    }

    walk(null, 0);
    return ListView(
      padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 24),
      children: [
        Text(tree.title, style: theme.textTheme.titleMedium),
        if (tree.description.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(tree.description, style: theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary)),
        ],
        if (whole != null) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: TimelineSegments(parts: whole.parts, height: 6)),
              const SizedBox(width: 10),
              Text(timelinePercent(whole.progress), style: AppType.tabular(theme.textTheme.labelMedium!)),
            ],
          ),
        ],
        const SizedBox(height: 12),
        for (final (task, depth) in rows)
          _TaskRow(
            task: task,
            depth: depth,
            measure: measures[task.id],
            open: open.contains(task.id),
            onTap: () => onToggle(task.id),
          ),
      ],
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    required this.task,
    required this.depth,
    required this.measure,
    required this.open,
    required this.onTap,
  });

  final TimelineTask task;
  final int depth;
  final TimelineMeasure? measure;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final status = measure?.status ?? task.status;
    final finished = status == 'done';
    final (icon, color) = switch (status) {
      'done' => (AppIcons.done, dsh.success),
      'active' => (AppIcons.running, colors.primary),
      'paused' => (AppIcons.paused, dsh.textTertiary),
      'blocked' => (AppIcons.error, dsh.warning),
      _ => (AppIcons.pending, dsh.textTertiary),
    };
    final small = theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary);
    final extra = [
      if (task.description.isNotEmpty) task.description,
      if (task.note.isNotEmpty) task.note,
      if (task.details.isNotEmpty) task.details,
    ];
    return InkWell(
      onTap: extra.isEmpty ? null : onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: EdgeInsets.fromLTRB(depth * 18.0, 8, 0, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 16, color: color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          task.title,
                          style: theme.textTheme.bodyMedium!.copyWith(
                            color: finished ? dsh.textTertiary : null,
                            fontWeight: status == 'active' ? FontWeight.w600 : null,
                          ),
                        ),
                      ),
                      if (task.priority case final priority?) ...[
                        const SizedBox(width: 6),
                        Text(priority, style: small.copyWith(color: priority == 'P0' ? dsh.warning : null)),
                      ],
                      if (measure != null && !finished) ...[
                        const SizedBox(width: 8),
                        Text(timelinePercent(measure!.progress), style: AppType.tabular(small)),
                      ],
                    ],
                  ),
                  if (status == 'blocked' && task.note.isNotEmpty && !open)
                    Text(l10n.chatTimelineBlockedBy(task.note), style: small.copyWith(color: dsh.warning)),
                  if (open)
                    for (final line in extra)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: SelectableText(line, style: small),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Reports extends StatelessWidget {
  const _Reports({required this.reports});

  final List<TimelineReport> reports;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final small = theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary);
    final time = DateFormat.Md(l10n.localeName).add_Hm();
    final clock = DateFormat.Hm(l10n.localeName);
    String span(TimelineReport r) {
      final start = DateTime.fromMillisecondsSinceEpoch(r.start);
      final end = DateTime.fromMillisecondsSinceEpoch(r.end);
      final sameDay = start.year == end.year && start.month == end.month && start.day == end.day;
      return '${time.format(start)} – ${sameDay ? clock.format(end) : time.format(end)}';
    }

    Widget bullets(String? heading, List<String> lines) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(heading, style: small),
          ),
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('· $line', style: theme.textTheme.bodyMedium),
          ),
      ],
    );

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 24),
      itemCount: reports.length,
      separatorBuilder: (_, _) => const Divider(height: 28),
      itemBuilder: (context, i) {
        final r = reports[i];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${l10n.chatTimelineReportLevel(r.level + 1)} · ${span(r)}', style: small),
            bullets(null, r.progress),
            if (r.uncertainties.isNotEmpty) bullets(l10n.chatTimelineUncertain, r.uncertainties),
            if (r.userActions.isNotEmpty) bullets(l10n.chatTimelineForYou, r.userActions),
          ],
        );
      },
    );
  }
}
