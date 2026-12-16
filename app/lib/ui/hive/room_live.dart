// Who is at work in a room right now, and on what: a line each under the talk, alive while
// they are. Agents say nothing while they work, so this is what tells the person that
// something is happening, and what.
//
// ```
//  ◉ Codex  补登录测试 · 2/5                    3 分钟 ›
//     编辑 login_test.dart                       (a light runs over it)
//     刚才：运行 flutter test · 读取 auth.dart
// ```

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/pressable.dart';
import '../common/text_shimmer.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_doing.dart';

/// "12 分钟", "1 小时 5 分": how long something has been going on.
String roomSpan(L10n l10n, int from, int to) {
  final minutes = (to - from) ~/ 60_000;
  return minutes < 60 ? l10n.roomSpanMinutes(minutes) : l10n.roomSpanHours(minutes ~/ 60, minutes % 60);
}

class RoomLive extends StatefulWidget {
  const RoomLive({super.key, required this.room, required this.model, required this.now, required this.onOpen});

  final HiveRoom room;
  final HiveModel model;
  final int now;

  /// Into that one's own conversation, where all of it is.
  final ValueChanged<HiveCell> onOpen;

  @override
  State<RoomLive> createState() => _RoomLiveState();
}

class _RoomLiveState extends State<RoomLive> {
  /// What each seat does now, what it did just before (the latest last), and since when it is at it.
  final _doing = <String, String>{}, _before = <String, List<String>>{}, _since = <String, int>{};

  @override
  void initState() {
    super.initState();
    _note();
  }

  @override
  void didUpdateWidget(RoomLive old) {
    super.didUpdateWidget(old);
    _note();
  }

  HiveCell? _cell(String seat) => widget.model.cells[widget.room.cells[seat]];

  /// The Host tells only what goes on now; what went before is what was seen here.
  void _note() {
    for (final seat in widget.room.view.seats.keys) {
      final cell = _cell(seat);
      if (cell == null || !cell.busy) {
        _doing.remove(seat);
        _before.remove(seat);
        _since.remove(seat);
        continue;
      }
      _since.putIfAbsent(seat, () => widget.now);
      final doing = cell.doing == null ? null : hiveDoingText(cell.doing!);
      if (doing == null || doing == _doing[seat]) continue;
      if (_doing[seat] case final was?) {
        final before = _before.putIfAbsent(seat, () => [])..add(was);
        if (before.length > 2) before.removeAt(0);
      }
      _doing[seat] = doing;
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = widget.room;
    final busy = [
      for (final seat in room.view.seats.values)
        if (_cell(seat.id) case final cell? when cell.busy) (seat: seat, cell: cell),
    ];
    return AnimatedSize(
      duration: AppMotion.of(context, AppMotion.collapse),
      curve: AppMotion.collapseCurve,
      alignment: Alignment.bottomCenter,
      child: busy.isEmpty
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  for (final (:seat, :cell) in busy)
                    _Line(
                      key: ValueKey(seat.id),
                      cell: cell,
                      task: room.view.held(seat.id),
                      doing: _doing[seat.id],
                      before: _before[seat.id] ?? const [],
                      since: room.view.held(seat.id)?.since ?? _since[seat.id] ?? widget.now,
                      now: widget.now,
                      onTap: () => widget.onOpen(cell),
                    ),
                ],
              ),
            ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({
    super.key,
    required this.cell,
    required this.task,
    required this.doing,
    required this.before,
    required this.since,
    required this.now,
    required this.onTap,
  });

  final HiveCell cell;
  final RoomTask? task;
  final String? doing;
  final List<String> before;
  final int since;
  final int now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final task = this.task, still = cell.still;
    final about = [
      if (task != null) task.title,
      if (task != null && task.step > 0) '${task.step}/${task.steps.length}',
    ].join(' · ');
    // What it is at: waiting for the person, silent for long, a call it makes, or thinking.
    final (now_, alive) = cell.waiting
        ? (l10n.hiveWaitsForYou, false)
        : still != null
        ? (l10n.hiveStill(hiveStillMinutes(still, now)), false)
        : (doing ?? l10n.roomLiveThinking, true);
    return Semantics(
      button: true,
      label: '${cell.name}，$now_',
      excludeSemantics: true,
      onTap: onTap,
      child: Pressable(
        onTap: onTap,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: scheme.onSurface.withValues(alpha: theme.brightness == Brightness.dark ? 0.05 : 0.035),
            shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusMd),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 9,
              children: [
                Padding(padding: const EdgeInsets.only(top: 1), child: HiveMark.of(cell, size: 20)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 3,
                    children: [
                      Row(
                        spacing: 7,
                        children: [
                          Text(cell.name, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600)),
                          Expanded(
                            child: Text(about, maxLines: 1, overflow: TextOverflow.ellipsis, style: quiet),
                          ),
                          if (now - since >= 60_000)
                            Text(
                              roomSpan(l10n, since, now),
                              style: AppType.tabular(quiet!.copyWith(color: colors.textTertiary)),
                            ),
                          Icon(AppIcons.disclosure, size: 11, color: colors.textTertiary),
                        ],
                      ),
                      // A new call comes up from below as the one before it leaves.
                      AnimatedSwitcher(
                        duration: AppMotion.of(context, AppMotion.standard),
                        switchInCurve: AppMotion.enter,
                        switchOutCurve: AppMotion.exit,
                        layoutBuilder: (current, previous) =>
                            Stack(alignment: AlignmentDirectional.centerStart, children: [...previous, ?current]),
                        transitionBuilder: (child, animation) => FadeTransition(
                          opacity: animation,
                          child: SlideTransition(
                            position: Tween(begin: const Offset(0, 0.5), end: Offset.zero).animate(animation),
                            child: child,
                          ),
                        ),
                        child: SizedBox(
                          key: ValueKey(now_),
                          width: double.infinity,
                          child: TextShimmer(
                            now_,
                            active: alive,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cell.waiting
                                  ? scheme.primary
                                  : scheme.onSurface.withValues(alpha: alive ? 0.86 : 0.6),
                            ),
                          ),
                        ),
                      ),
                      if (before.isNotEmpty && alive)
                        Text(
                          l10n.roomLiveBefore(before.reversed.join(' · ')),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: quiet?.copyWith(color: colors.textTertiary),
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
