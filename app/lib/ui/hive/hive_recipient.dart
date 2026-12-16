// Whom the next words are for, in one key at the composer's edge instead of a row of chips.
//
// The key shows who it is. Held, a strip of everybody opens out of it and the finger slides
// along: whoever is under it rises and grows, its name over it, a tick in the hand; lifting
// the finger picks. Tapped, the strip stays open to be tapped. It takes no line of its own.
//
// ```
//            ╭ Codex ╮
//   ╭ ◌  ✳  (◉)  ◌ ╮          held: under the finger it grows
//   (✳) 对 Claude 说…      ↑
// ```

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../chat/empty_actions.dart' show quietCardRim;
import 'hive_bits.dart';
import 'hive_map.dart' show HiveTint;

/// One who can be spoken to; [id] null is everybody.
typedef HiveRecipient = ({String? id, String agent, String name});

class HiveRecipientKey extends StatefulWidget {
  const HiveRecipientKey({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.size = 36,
  });

  /// Everybody first, then each member.
  final List<HiveRecipient> options;
  final String? selected;
  final ValueChanged<String?> onChanged;
  final double size;

  @override
  State<HiveRecipientKey> createState() => _HiveRecipientKeyState();
}

class _HiveRecipientKeyState extends State<HiveRecipientKey> with SingleTickerProviderStateMixin {
  static const _item = 44.0;
  static const _gap = 4.0;
  static const _pad = 8.0;

  /// How long a press is a tap; after it the finger is choosing.
  static const _hold = Duration(milliseconds: 170);

  final _portal = OverlayPortalController();
  late final _open = AnimationController(vsync: this, duration: AppMotion.standard);

  /// Where the finger is, for the strip to answer; null while it only stays open.
  final _finger = ValueNotifier<Offset?>(null);
  Timer? _holding;
  bool _down = false;
  bool _sliding = false;
  int? _over;

  @override
  void dispose() {
    _holding?.cancel();
    _open.dispose();
    _finger.dispose();
    super.dispose();
  }

  double get _width => widget.options.length * _item + (widget.options.length - 1) * _gap + 2 * _pad;

  /// The strip's left edge in the window: over the key, pulled in from the window's right edge.
  double _left() {
    final box = context.findRenderObject()! as RenderBox, at = box.localToGlobal(Offset.zero).dx - 6;
    return math.max(8, math.min(at, MediaQuery.sizeOf(context).width - _width - 8));
  }

  double _centre(int index) => _left() + _pad + index * (_item + _gap) + _item / 2;

  void _show() {
    if (_portal.isShowing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _portal.show();
    _open.forward(from: 0);
  }

  Future<void> _hide() async {
    _finger.value = null;
    _over = null;
    _sliding = false;
    if (!_portal.isShowing) return;
    await _open.reverse();
    if (mounted && _open.isDismissed) _portal.hide();
  }

  void _pick(int index) {
    final id = widget.options[index].id;
    if (id != widget.selected) {
      Feel.tap();
      widget.onChanged(id);
    }
    unawaited(_hide());
  }

  void _pointerDown(PointerDownEvent event) {
    setState(() => _down = true);
    _holding?.cancel();
    // Open already: this finger is choosing at once.
    if (_portal.isShowing) return _slide(event.position);
    _holding = Timer(_hold, () {
      _holding = null;
      if (!mounted || !_down) return;
      Feel.press();
      _show();
      _slide(event.position);
    });
  }

  void _slide(Offset at) {
    _sliding = true;
    _finger.value = at;
    // Whoever is nearest along the strip, while the finger keeps near it.
    final box = context.findRenderObject()! as RenderBox, top = box.localToGlobal(Offset.zero).dy;
    final near = (top - at.dy).abs() < 150;
    int? over;
    if (near) {
      over = (((at.dx - _left() - _pad) / (_item + _gap)).floor()).clamp(0, widget.options.length - 1);
    }
    if (over != _over) {
      _over = over;
      if (over != null) Feel.tick();
    }
  }

  void _pointerMove(PointerMoveEvent event) {
    if (_sliding) _slide(event.position);
  }

  void _pointerUp(PointerUpEvent event) {
    setState(() => _down = false);
    if (_holding != null) {
      // Let go before it opened: a tap, which opens it to be tapped.
      _holding!.cancel();
      _holding = null;
      Feel.tick();
      _portal.isShowing ? unawaited(_hide()) : _show();
      return;
    }
    if (!_sliding) return;
    final over = _over;
    over == null ? unawaited(_hide()) : _pick(over);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme;
    final current = widget.options.firstWhere(
      (option) => option.id == widget.selected,
      orElse: () => widget.options.first,
    );
    return Semantics(
      button: true,
      label: l10n.hiveRecipientKey(current.name),
      onTap: () => _portal.isShowing ? unawaited(_hide()) : _show(),
      excludeSemantics: true,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _strip,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _pointerDown,
          onPointerMove: _pointerMove,
          onPointerUp: _pointerUp,
          onPointerCancel: (_) {
            _holding?.cancel();
            _holding = null;
            setState(() => _down = false);
            unawaited(_hide());
          },
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: AnimatedScale(
              scale: _down ? 0.9 : 1,
              duration: AppMotion.of(context, AppMotion.press),
              curve: AppMotion.std,
              child: SizedBox.square(
                dimension: widget.size,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: const CircleBorder(),
                    color: scheme.onSurface.withValues(alpha: 0.06),
                  ),
                  // Who it is now: the next one turns in as the last one turns out.
                  child: AnimatedSwitcher(
                    duration: AppMotion.of(context, AppMotion.standard),
                    switchInCurve: AppMotion.enter,
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: Tween(begin: 0.6, end: 1.0).animate(animation),
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: KeyedSubtree(
                      key: ValueKey(current.id),
                      child: Center(child: _Face(current, size: widget.size * 0.68)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _strip(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, tint = HiveTint.of(context);
    final left = _left();
    final keyBox = this.context.findRenderObject()! as RenderBox, keyAt = keyBox.localToGlobal(Offset.zero);
    final curve = CurvedAnimation(parent: _open, curve: AppMotion.enter, reverseCurve: AppMotion.exit);
    return Stack(
      children: [
        // A tap beside it puts it away.
        Positioned.fill(
          child: GestureDetector(behavior: HitTestBehavior.translucent, onTap: () => unawaited(_hide())),
        ),
        Positioned(
          left: left,
          top: keyAt.dy - _item - 2 * _pad - 8,
          child: AnimatedBuilder(
            animation: curve,
            builder: (context, child) => Opacity(
              opacity: curve.value.clamp(0.0, 1.0),
              child: Transform.scale(
                // Out of the key it came from.
                alignment: Alignment((keyAt.dx + widget.size / 2 - left) / _width * 2 - 1, 1.6),
                scale: 0.6 + 0.4 * curve.value,
                child: child,
              ),
            ),
            // The shadow under the strip, the strip on it.
            child: DecoratedBox(
              decoration: const ShapeDecoration(
                shape: StadiumBorder(),
                shadows: [BoxShadow(color: Color(0x29000000), blurRadius: 28, offset: Offset(0, 10))],
              ),
              child: Material(
                color: tint.dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest,
                shape: StadiumBorder(side: BorderSide(color: quietCardRim(theme), width: 0.5)),
                child: Padding(
                  padding: const EdgeInsets.all(_pad),
                  child: ValueListenableBuilder(
                    valueListenable: _finger,
                    builder: (context, finger, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: _gap,
                      children: [
                        for (final (index, option) in widget.options.indexed)
                          _Choice(
                            option: option,
                            size: _item,
                            // Near the finger it grows; next to it, a little.
                            near: finger == null || _over == null
                                ? 0
                                : math.exp(-math.pow((finger.dx - _centre(index)) / (_item * 0.9), 2).toDouble()),
                            over: _over == index,
                            selected: option.id == widget.selected,
                            // Each comes a moment after the one before.
                            arrive: CurvedAnimation(
                              parent: _open,
                              curve: Interval(
                                math.min(0.5, index * 0.07),
                                math.min(1, 0.55 + index * 0.07),
                                curve: AppMotion.enter,
                              ),
                            ),
                            onTap: () => _pick(index),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Everybody, or one agent's mark.
class _Face extends StatelessWidget {
  const _Face(this.who, {required this.size});

  final HiveRecipient who;
  final double size;

  @override
  Widget build(BuildContext context) => who.id == null
      ? Icon(AppIcons.team, size: size * 0.86, color: Theme.of(context).colorScheme.onSurfaceVariant)
      : HiveMark(who.agent, name: who.name, size: size);
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.option,
    required this.size,
    required this.near,
    required this.over,
    required this.selected,
    required this.arrive,
    required this.onTap,
  });

  final HiveRecipient option;
  final double size;

  /// How near the finger is, from 0 to 1.
  final double near;
  final bool over;
  final bool selected;
  final Animation<double> arrive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: option.name,
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedBuilder(
          animation: arrive,
          builder: (context, child) => Opacity(
            opacity: arrive.value.clamp(0.0, 1.0),
            child: Transform.translate(offset: Offset(0, 10 * (1 - arrive.value)), child: child),
          ),
          child: SizedBox.square(
            dimension: size,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                // The name over whoever the finger is on.
                Positioned(
                  bottom: size + 16,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: over ? 1 : 0,
                      duration: AppMotion.of(context, AppMotion.quick),
                      child: DecoratedBox(
                        decoration: ShapeDecoration(color: scheme.inverseSurface, shape: const StadiumBorder()),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          child: Text(
                            option.name,
                            maxLines: 1,
                            softWrap: false,
                            style: theme.textTheme.labelMedium?.copyWith(color: scheme.onInverseSurface),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                AnimatedContainer(
                  duration: AppMotion.of(context, AppMotion.quick),
                  curve: AppMotion.std,
                  transformAlignment: Alignment.bottomCenter,
                  transform: Matrix4.translationValues(0, -8 * near, 0)
                    ..scaleByDouble(1 + 0.34 * near, 1 + 0.34 * near, 1, 1),
                  decoration: ShapeDecoration(
                    shape: const CircleBorder(),
                    color: selected ? scheme.primary.withValues(alpha: 0.14) : Colors.transparent,
                  ),
                  width: size,
                  height: size,
                  alignment: Alignment.center,
                  child: _Face(option, size: size * 0.72),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
