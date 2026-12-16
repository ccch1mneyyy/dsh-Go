// Who is at work in a room right now, and on what: a line each under the talk, alive while
// they are. Agents say nothing while they work, so this is what tells the person that
// something is happening, and what.
//
// ```
//  (◌✳) Codex  补登录测试  ▰▰▰▱▱                 19 分钟 ›
//       ✎ 编辑 login_test.dart                    (a light runs over it)
//       ▸ 运行 flutter test   ◉ 读取 auth.dart    (what it did just before, fainter)
// ```

import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../chat/agent/agent_mark.dart';
import '../common/pressable.dart';
import '../common/text_shimmer.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_doing.dart';
import 'hive_map.dart' show HiveTint;

/// "12 分钟", "1 小时 5 分": how long something has been going on.
String roomSpan(L10n l10n, int from, int to) {
  final minutes = (to - from) ~/ 60_000;
  return minutes < 60 ? l10n.roomSpanMinutes(minutes) : l10n.roomSpanHours(minutes ~/ 60, minutes % 60);
}

/// Something an agent did or does: its sign and its words.
typedef _Deed = ({IconData icon, String text});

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

class _RoomLiveState extends State<RoomLive> with SingleTickerProviderStateMixin {
  /// What each seat does now, what it did just before (the latest last), and since when it is at it.
  final _doing = <String, _Deed>{}, _before = <String, List<_Deed>>{}, _since = <String, int>{};

  /// One turn of the light round whoever works.
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void initState() {
    super.initState();
    _note();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(RoomLive old) {
    super.didUpdateWidget(old);
    _note();
    _run();
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  HiveCell? _cell(String seat) => widget.model.cells[widget.room.cells[seat]];

  /// The light turns only while somebody it is for can be seen at work.
  void _run() {
    final alive =
        !AppMotion.reduced(context) &&
        widget.room.view.seats.keys.any((seat) {
          final cell = _cell(seat);
          return cell != null && cell.busy && cell.still == null && !cell.waiting;
        });
    if (alive == _turn.isAnimating) return;
    alive ? _turn.repeat() : _turn.stop();
  }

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
      final doing = cell.doing;
      if (doing == null) continue;
      final deed = (icon: hiveDoingIcon(doing), text: hiveDoingText(doing));
      if (deed.text == _doing[seat]?.text) continue;
      if (_doing[seat] case final was?) {
        final before = _before.putIfAbsent(seat, () => [])..add(was);
        if (before.length > 2) before.removeAt(0);
      }
      _doing[seat] = deed;
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = widget.room, theme = Theme.of(context);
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
              // One quiet pane for all of them: it is the room's pulse, not more talk.
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: theme.colorScheme.onSurface.withValues(
                    alpha: theme.brightness == Brightness.dark ? 0.05 : 0.035,
                  ),
                  shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusMd),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, (:seat, :cell)) in busy.indexed) ...[
                      if (index > 0)
                        Divider(
                          height: 1,
                          thickness: 0.5,
                          indent: 46,
                          endIndent: 12,
                          color: DshColors.of(context).textTertiary.withValues(alpha: 0.22),
                        ),
                      _Line(
                        key: ValueKey(seat.id),
                        cell: cell,
                        task: room.view.held(seat.id),
                        doing: _doing[seat.id],
                        before: _before[seat.id] ?? const [],
                        since: room.view.held(seat.id)?.since ?? _since[seat.id] ?? widget.now,
                        now: widget.now,
                        turn: _turn,
                        onTap: () => widget.onOpen(cell),
                      ),
                    ],
                  ],
                ),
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
    required this.turn,
    required this.onTap,
  });

  final HiveCell cell;
  final RoomTask? task;
  final _Deed? doing;
  final List<_Deed> before;
  final int since;
  final int now;
  final Animation<double> turn;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant), tint = HiveTint.of(context);
    final task = this.task, still = cell.still;
    // What it is at: waiting for the person, silent for long, a call it makes, or thinking.
    final (icon, words, alive) = cell.waiting
        ? (null, l10n.hiveWaitsForYou, false)
        : still != null
        ? (null, l10n.hiveStill(hiveStillMinutes(still, now)), false)
        : (doing?.icon, doing?.text ?? l10n.roomLiveThinking, true);
    return Semantics(
      button: true,
      label: '${cell.name}，$words',
      excludeSemantics: true,
      onTap: onTap,
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              // Its mark in a ring; a light goes round while it works.
              SizedBox.square(
                dimension: 26,
                child: CustomPaint(
                  painter: _Ring(
                    turn: alive ? turn : null,
                    track: colors.textTertiary.withValues(alpha: 0.3),
                    light: tint.honey,
                  ),
                  child: Center(
                    child: AgentGlyph(id: cell.agent, label: cell.name, size: 14),
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 4,
                  children: [
                    Row(
                      spacing: 7,
                      children: [
                        Text(cell.name, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600)),
                        Expanded(
                          child: Row(
                            spacing: 7,
                            children: [
                              Flexible(
                                child: Text(
                                  task?.title ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: quiet,
                                ),
                              ),
                              // How far its task is, a bar a step.
                              if (task != null && task.steps.length > 1 && task.steps.length <= 8)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 2.5,
                                  children: [
                                    for (var i = 0; i < task.steps.length; i++)
                                      AnimatedContainer(
                                        duration: AppMotion.of(context, AppMotion.slow),
                                        width: 9,
                                        height: 3.5,
                                        decoration: ShapeDecoration(
                                          shape: const StadiumBorder(),
                                          color: i < task.step
                                              ? tint.honey
                                              : colors.textTertiary.withValues(alpha: 0.3),
                                        ),
                                      ),
                                  ],
                                ),
                            ],
                          ),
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
                      child: Row(
                        key: ValueKey(words),
                        spacing: 6,
                        children: [
                          if (icon != null) Icon(icon, size: 14, color: scheme.primary.withValues(alpha: 0.9)),
                          Expanded(
                            child: TextShimmer(
                              words,
                              active: alive,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: cell.waiting
                                    ? scheme.primary
                                    : scheme.onSurface.withValues(alpha: alive ? 0.88 : 0.6),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // What it did just before, the latest first, fading as it gets older.
                    if (before.isNotEmpty && alive)
                      Row(
                        spacing: 10,
                        children: [
                          for (final (index, deed) in before.reversed.indexed)
                            Flexible(
                              child: Opacity(
                                opacity: index == 0 ? 0.78 : 0.5,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 4,
                                  children: [
                                    Icon(deed.icon, size: 11.5, color: colors.textTertiary),
                                    Flexible(
                                      child: Text(
                                        deed.text,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: quiet?.copyWith(color: colors.textTertiary),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A thin ring, and while [turn] runs a short light going round it.
class _Ring extends CustomPainter {
  _Ring({required this.turn, required this.track, required this.light}) : super(repaint: turn);

  final Animation<double>? turn;
  final Color track;
  final Color light;

  @override
  void paint(Canvas canvas, Size size) {
    final ring = Rect.fromCircle(center: size.center(Offset.zero), radius: size.width / 2 - 0.75);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    canvas.drawOval(ring, line..color = track);
    if (turn case final turn?) {
      final at = turn.value * math.pi * 2 - math.pi / 2;
      canvas.drawArc(ring, at, math.pi * 0.55, false, line..color = light);
    }
  }

  @override
  bool shouldRepaint(_Ring old) => old.turn != turn || old.track != track || old.light != light;
}
