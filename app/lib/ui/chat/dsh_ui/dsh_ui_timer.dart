// `timer` / `countdown` of a live card on the phone. A timer keeps counting
// while its card is scrolled away or rebuilt (its start is remembered per
// message and card), the ring sweeps smoothly while the digits change once a
// second (a stopwatch: ten times), and nothing ticks while nothing runs: a
// countdown wakes once a second, not every frame.

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../common/pressable.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import 'dsh_ui_model.dart';
import 'dsh_ui_style.dart';
import 'dsh_ui_widgets.dart' show dshUiCardMemoryKey;

/// A timer's running state, kept across rebuilds and scrolling.
final class _Clock {
  Duration banked = Duration.zero;
  DateTime? startedAt;
  bool finished = false;

  bool get running => startedAt != null;

  Duration elapsed(DateTime now) => banked + (startedAt == null ? Duration.zero : now.difference(startedAt!));
}

/// Clocks of timers in a card with a memory key ([dshUiCardMemoryKey]).
final _clocks = <String, _Clock>{};

/// The clock remembered under [key]; [current] when there is none yet (a
/// timer started while its card was still being written keeps going).
_Clock _remembered(String key, _Clock current) {
  final hit = _clocks.remove(key) ?? current;
  _clocks[key] = hit;
  if (_clocks.length > 64) _clocks.remove(_clocks.keys.first);
  return hit;
}

/// Forgets every timer (tests).
@visibleForTesting
void resetDshUiTimers() => _clocks.clear();

String _two(int n) => n.toString().padLeft(2, '0');

/// `25:00`, `1:05:09`.
String dshUiClockText(Duration d) {
  final s = d.inSeconds.abs();
  final h = s ~/ 3600;
  return h > 0 ? '$h:${_two(s ~/ 60 % 60)}:${_two(s % 60)}' : '${_two(s ~/ 60)}:${_two(s % 60)}';
}

class DshUiTimerView extends StatefulWidget {
  const DshUiTimerView({super.key, required this.node});

  final DshUiTimer node;

  @override
  State<DshUiTimerView> createState() => _DshUiTimerViewState();
}

class _DshUiTimerViewState extends State<DshUiTimerView> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  _Clock _clock = _Clock();

  /// A countdown's wake-up at the next change of its digits.
  Timer? _second;

  /// How far round the ring is (0–1), repainted without a rebuild.
  final _sweep = ValueNotifier<double>(0);

  /// What the digits say now; a rebuild happens only when it changes.
  String _shown = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (dshUiCardMemoryKey(context) case final key?) _clock = _remembered('$key/${widget.node.path}', _clock);
    // Ran out while the card was away: done, without a late buzz.
    _settle(clock.now(), quietly: true);
    _sync(clock.now());
    _schedule();
  }

  @override
  void didUpdateWidget(DshUiTimerView old) {
    super.didUpdateWidget(old);
    if (old.node.seconds != widget.node.seconds && !_clock.running) {
      // A new length from the card's data: start over from it.
      _clock
        ..banked = Duration.zero
        ..finished = false;
    }
    _sync(clock.now());
    _schedule();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _second?.cancel();
    _sweep.dispose();
    super.dispose();
  }

  void _schedule() {
    final running = widget.node.mode != DshUiTimerMode.until && _clock.running;
    if (running && !_ticker.isActive) {
      _ticker.start();
    } else if (!running && _ticker.isActive) {
      _ticker.stop();
    }
    _second?.cancel();
    _second = null;
    if (widget.node.mode == DshUiTimerMode.until) {
      // The digits change when the time left crosses a whole second.
      final left = widget.node.until!.difference(clock.now()).inMilliseconds;
      final wait = left >= 0 ? left % 1000 : 1000 - (-left % 1000);
      _second = Timer(Duration(milliseconds: wait + 1), () {
        if (!mounted) return;
        setState(() => _sync(clock.now()));
        _schedule();
      });
    }
  }

  /// A down timer whose time has run out is done: stopped at zero, and (not
  /// [quietly]) a buzz to say so. True when it just finished.
  bool _settle(DateTime now, {required bool quietly}) {
    final node = widget.node;
    if (node.mode != DshUiTimerMode.down || !_clock.running) return false;
    if (_clock.elapsed(now).inSeconds < node.seconds) return false;
    _clock
      ..banked = Duration(seconds: node.seconds)
      ..startedAt = null
      ..finished = true;
    if (!quietly) Feel.moment(Haptic.success);
    return true;
  }

  void _tick(Duration _) {
    if (!mounted) return;
    final now = clock.now();
    if (_settle(now, quietly: false)) {
      _ticker.stop();
      setState(() => _sync(now));
      return;
    }
    final before = _shown;
    _sync(now);
    if (_shown != before) setState(() {});
  }

  /// Sets [_shown] and the ring for [now].
  void _sync(DateTime now) {
    final node = widget.node;
    switch (node.mode) {
      case DshUiTimerMode.down:
        final elapsed = _clock.elapsed(now);
        final total = node.seconds * 1000;
        final left = Duration(milliseconds: math.max(0, total - elapsed.inMilliseconds));
        // Ceil: 24:59.4 left shows 25:00 until a whole second has gone.
        _shown = dshUiClockText(Duration(seconds: (left.inMilliseconds / 1000).ceil()));
        _sweep.value = total == 0 ? 0 : (1 - left.inMilliseconds / total).clamp(0.0, 1.0);
      case DshUiTimerMode.up:
        final elapsed = _clock.elapsed(now);
        _shown = '${dshUiClockText(elapsed)}.${elapsed.inMilliseconds % 1000 ~/ 100}';
        _sweep.value = (elapsed.inMilliseconds % 60000) / 60000;
      case DshUiTimerMode.until:
        final left = node.until!.difference(now);
        _shown =
            '${left.isNegative ? '-' : ''}${left.inDays.abs()} ${dshUiClockText(left - Duration(days: left.inDays))}';
    }
  }

  void _toggle() {
    final now = clock.now();
    Feel.tap();
    setState(() {
      if (_clock.running) {
        _clock
          ..banked = _clock.elapsed(now)
          ..startedAt = null;
      } else {
        if (_clock.finished) {
          _clock
            ..banked = Duration.zero
            ..finished = false;
        }
        _clock.startedAt = now;
      }
      _sync(now);
    });
    _schedule();
  }

  void _reset() {
    Feel.tap();
    setState(() {
      _clock
        ..banked = Duration.zero
        ..startedAt = null
        ..finished = false;
      _sync(clock.now());
    });
    _schedule();
  }

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    return node.mode == DshUiTimerMode.until ? _until(context) : _dial(context);
  }

  Widget _dial(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final l10n = context.l10n;
    final node = widget.node;
    final running = _clock.running;
    final finished = _clock.finished;
    final status = finished
        ? l10n.viewUiTimerDone
        : running
        ? null
        : (_clock.banked > Duration.zero ? l10n.viewUiTimerPaused : null);
    final accent = finished ? dsh.success : colors.primary;
    return Semantics(
      container: true,
      label: [?node.label, _shown, ?status].join(', '),
      child: Column(
        children: [
          if (node.label case final label?) ...[
            Text(label, style: theme.textTheme.labelLarge?.copyWith(color: colors.onSurfaceVariant)),
            const SizedBox(height: 12),
          ],
          SizedBox.square(
            dimension: 148,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _Ring(
                        sweep: _sweep,
                        track: context.dshUiWell,
                        color: accent,
                        lap: node.mode == DshUiTimerMode.up,
                      ),
                    ),
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ExcludeSemantics(
                      child: Text(
                        _shown,
                        maxLines: 1,
                        style: AppType.tabular(
                          AppType.display(size: _shown.length > 7 ? 26 : 32, color: colors.onSurface),
                        ),
                      ),
                    ),
                    AnimatedSwitcher(
                      duration: AppMotion.of(context, AppMotion.quick),
                      child: Text(
                        status ?? '',
                        key: ValueKey(status),
                        style: theme.textTheme.labelSmall?.copyWith(color: finished ? dsh.success : dsh.textTertiary),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _RoundAction(
                icon: AppIcons.restart,
                label: l10n.viewUiTimerReset,
                onTap: _clock.banked > Duration.zero || running ? _reset : null,
              ),
              const SizedBox(width: 16),
              _MainAction(
                icon: running ? AppIcons.pause : AppIcons.play,
                label: running
                    ? l10n.viewUiTimerPause
                    : (_clock.banked > Duration.zero && !finished ? l10n.viewUiTimerResume : l10n.viewUiTimerStart),
                onTap: _toggle,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _until(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final l10n = context.l10n;
    final node = widget.node;
    final until = node.until!;
    final left = until.difference(clock.now());
    final passed = left.isNegative;
    final days = left.inDays.abs();
    final rest = dshUiClockText(left - Duration(days: left.inDays));
    final local = until.toLocal();
    final when = '${local.year}-${_two(local.month)}-${_two(local.day)} ${_two(local.hour)}:${_two(local.minute)}'; // l10n:keep date
    final number = AppType.tabular(
      AppType.display(size: 40, color: passed ? colors.onSurfaceVariant : colors.onSurface),
    );
    return Semantics(
      container: true,
      label: [?node.label, passed ? l10n.viewUiTimerSince(days, rest) : l10n.viewUiTimerLeft(days, rest)].join(', '),
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          decoration: ShapeDecoration(color: context.dshUiWell, shape: Squircle.border(DshUiMetrics.wellRadius)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      node.label ?? (passed ? l10n.viewUiTimerSinceTitle : l10n.viewUiTimerLeftTitle),
                      style: theme.textTheme.labelLarge?.copyWith(color: colors.onSurfaceVariant),
                    ),
                  ),
                  Text(when, style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary))),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text('$days', style: number),
                  const SizedBox(width: 4),
                  Text(
                    l10n.viewUiTimerDays(days),
                    style: theme.textTheme.titleSmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    rest,
                    style: AppType.tabular(theme.textTheme.titleLarge!.copyWith(color: colors.onSurfaceVariant)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The ring round a timer: a soft track, and the time gone as an arc from
/// the top. A stopwatch's arc is the current minute.
class _Ring extends CustomPainter {
  _Ring({required this.sweep, required this.track, required this.color, required this.lap}) : super(repaint: sweep);

  final ValueNotifier<double> sweep;
  final Color track;
  final Color color;
  final bool lap;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 8.0;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: size.shortestSide / 2 - stroke / 2);
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    final t = sweep.value;
    if (t <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * t,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_Ring old) => old.track != track || old.color != color || old.lap != lap || old.sweep != sweep;
}

class _MainAction extends StatelessWidget {
  const _MainAction({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Pressable(
      onTap: onTap,
      haptic: false,
      semanticLabel: label,
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppMotion.quick),
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        decoration: ShapeDecoration(color: colors.primary, shape: const StadiumBorder()),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: colors.onPrimary),
            const SizedBox(width: 8),
            Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: colors.onPrimary)),
          ],
        ),
      ),
    );
  }
}

class _RoundAction extends StatelessWidget {
  const _RoundAction({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final on = onTap != null;
    return Pressable(
      enabled: on,
      onTap: onTap,
      haptic: false,
      semanticLabel: label,
      child: Container(
        width: 44,
        height: 44,
        decoration: ShapeDecoration(color: context.dshUiWell, shape: const CircleBorder()),
        child: Icon(icon, size: 18, color: on ? colors.onSurface : colors.onSurface.withValues(alpha: 0.28)),
      ),
    );
  }
}
